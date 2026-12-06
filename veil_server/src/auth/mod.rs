use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::{Duration, Instant},
};

use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header};
use serde::Deserialize;
use thiserror::Error;
use tokio::sync::{Mutex, RwLock};

const FIREBASE_CERTS_URL: &str =
    "https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com";
const NEGATIVE_KID_TTL: Duration = Duration::from_secs(300);
const MAX_NEGATIVE_KIDS: usize = 1024;
const CERT_FETCH_COOLDOWN: Duration = Duration::from_secs(30);

#[derive(Debug, Error)]
pub enum AuthError {
    #[error("AUTH_TIMEOUT")]
    Timeout,
    #[error("AUTH_FAILED")]
    InvalidToken,
    #[error("firebase project id not configured")]
    Misconfigured,
}

#[derive(Debug, Clone)]
pub struct VerifiedIdentity {
    pub uid: String,
    pub name: Option<String>,
    pub picture: Option<String>,
}

#[derive(Debug, Deserialize)]
struct FirebaseClaims {
    sub: String,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    picture: Option<String>,
    #[serde(default)]
    auth_time: Option<i64>,
}

struct CachedCerts {
    certs: HashMap<String, String>,
    expires_at: Instant,
}

#[derive(Clone)]
pub struct AuthService {
    project_id: Option<String>,
    allow_mock_auth: bool,
    admin_uids: HashSet<String>,
    http: reqwest::Client,
    certs_url: String,
    cert_cache: Arc<RwLock<Option<CachedCerts>>>,
    negative_kids: Arc<RwLock<HashMap<String, Instant>>>,
    refresh_lock: Arc<Mutex<()>>,
    last_fetch_failure: Arc<RwLock<Option<Instant>>>,
}

impl AuthService {
    pub fn new(
        project_id: Option<String>,
        allow_mock_auth: bool,
        admin_uids: HashSet<String>,
    ) -> Self {
        Self::with_certs_url(
            project_id,
            allow_mock_auth,
            admin_uids,
            FIREBASE_CERTS_URL.to_string(),
        )
    }

    pub fn with_certs_url(
        project_id: Option<String>,
        allow_mock_auth: bool,
        admin_uids: HashSet<String>,
        certs_url: String,
    ) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(5))
            .build()
            .unwrap_or_default();

        Self {
            project_id,
            allow_mock_auth,
            admin_uids,
            http,
            certs_url,
            cert_cache: Arc::new(RwLock::new(None)),
            negative_kids: Arc::new(RwLock::new(HashMap::new())),
            refresh_lock: Arc::new(Mutex::new(())),
            last_fetch_failure: Arc::new(RwLock::new(None)),
        }
    }

    pub fn is_admin(&self, uid: &str) -> bool {
        self.admin_uids.contains(uid.trim())
    }

    pub async fn verify_token(&self, token: &str) -> Result<VerifiedIdentity, AuthError> {
        let token = token.trim();
        if token.is_empty() {
            return Err(AuthError::InvalidToken);
        }

        // #38 fix: Gate mock_ bypass strictly behind ALLOW_MOCK_AUTH=true.
        if token.starts_with("mock_") {
            if self.allow_mock_auth {
                return Ok(VerifiedIdentity {
                    uid: token.to_string(),
                    name: None,
                    picture: None,
                });
            }
            return Err(AuthError::InvalidToken);
        }

        let Some(project_id) = &self.project_id else {
            return Err(AuthError::Misconfigured);
        };

        let header = decode_header(token).map_err(|_| AuthError::InvalidToken)?;
        let kid = header.kid.ok_or(AuthError::InvalidToken)?;

        let pem = self.get_cert_pem(&kid).await?;
        let decoding_key =
            DecodingKey::from_rsa_pem(pem.as_bytes()).map_err(|_| AuthError::InvalidToken)?;

        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_audience(&[project_id]);
        validation.set_issuer(&[format!("https://securetoken.google.com/{project_id}")]);
        validation.validate_exp = true;

        let token_data = decode::<FirebaseClaims>(token, &decoding_key, &validation)
            .map_err(|_| AuthError::InvalidToken)?;

        if token_data.claims.sub.is_empty() {
            return Err(AuthError::InvalidToken);
        }
        if let Some(auth_time) = token_data.claims.auth_time
            && auth_time > chrono::Utc::now().timestamp() + 60
        {
            return Err(AuthError::InvalidToken);
        }

        Ok(VerifiedIdentity {
            uid: token_data.claims.sub,
            name: token_data.claims.name,
            picture: token_data.claims.picture,
        })
    }

    async fn get_cert_pem(&self, kid: &str) -> Result<String, AuthError> {
        let now = Instant::now();
        {
            let guard = self.cert_cache.read().await;
            if let Some(cached) = guard.as_ref()
                && now < cached.expires_at
                && let Some(pem) = cached.certs.get(kid)
            {
                return Ok(pem.clone());
            }
        }

        if self.is_kid_negatively_cached(kid, now).await {
            return Err(AuthError::InvalidToken);
        }

        let _refresh_guard = self.refresh_lock.lock().await;
        let now = Instant::now();

        // Double-check caches after acquiring singleflight lock
        {
            let guard = self.cert_cache.read().await;
            if let Some(cached) = guard.as_ref()
                && now < cached.expires_at
                && let Some(pem) = cached.certs.get(kid)
            {
                return Ok(pem.clone());
            }
        }
        if self.is_kid_negatively_cached(kid, now).await {
            return Err(AuthError::InvalidToken);
        }

        if let Some(failed_at) = *self.last_fetch_failure.read().await
            && now.duration_since(failed_at) < CERT_FETCH_COOLDOWN
        {
            return Err(AuthError::Timeout);
        }

        let resp = match self.http.get(&self.certs_url).send().await {
            Ok(r) if r.status().is_success() => r,
            Ok(_) => {
                *self.last_fetch_failure.write().await = Some(Instant::now());
                return Err(AuthError::InvalidToken);
            }
            Err(e) => {
                *self.last_fetch_failure.write().await = Some(Instant::now());
                return Err(if e.is_timeout() {
                    AuthError::Timeout
                } else {
                    AuthError::InvalidToken
                });
            }
        };

        let max_age_secs = resp
            .headers()
            .get(reqwest::header::CACHE_CONTROL)
            .and_then(|v| v.to_str().ok())
            .and_then(parse_max_age)
            .unwrap_or(3600);

        let certs: HashMap<String, String> = match resp.json().await {
            Ok(c) => c,
            Err(_) => {
                *self.last_fetch_failure.write().await = Some(Instant::now());
                return Err(AuthError::InvalidToken);
            }
        };

        *self.last_fetch_failure.write().await = None;

        let found = certs.get(kid).cloned();
        {
            let mut guard = self.cert_cache.write().await;
            *guard = Some(CachedCerts {
                certs,
                expires_at: Instant::now() + Duration::from_secs(max_age_secs),
            });
        }

        if let Some(pem) = found {
            self.negative_kids.write().await.remove(kid);
            Ok(pem)
        } else {
            self.record_negative_kid(kid).await;
            Err(AuthError::InvalidToken)
        }
    }

    async fn is_kid_negatively_cached(&self, kid: &str, now: Instant) -> bool {
        let guard = self.negative_kids.read().await;
        guard
            .get(kid)
            .is_some_and(|cached_at| now.duration_since(*cached_at) < NEGATIVE_KID_TTL)
    }

    async fn record_negative_kid(&self, kid: &str) {
        let now = Instant::now();
        let mut guard = self.negative_kids.write().await;
        if guard.len() >= MAX_NEGATIVE_KIDS {
            guard.retain(|_, ts| now.duration_since(*ts) < NEGATIVE_KID_TTL);
            if guard.len() >= MAX_NEGATIVE_KIDS {
                guard.clear();
            }
        }
        guard.insert(kid.to_string(), now);
    }
}

fn parse_max_age(header: &str) -> Option<u64> {
    header.split(',').find_map(|part| {
        let trimmed = part.trim();
        trimmed
            .strip_prefix("max-age=")
            .and_then(|n| n.parse::<u64>().ok())
    })
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
    };

    use super::*;

    async fn spawn_mock_certs_server() -> (String, Arc<AtomicUsize>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_c = hits.clone();

        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let hits_req = hits_c.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 1024];
                    let _ = stream.read(&mut buf).await;
                    hits_req.fetch_add(1, Ordering::SeqCst);
                    let body = r#"{"known-kid":"-----BEGIN CERTIFICATE-----\nFAKE\n-----END CERTIFICATE-----"}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: max-age=3600\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes()).await;
                });
            }
        });

        (format!("http://{addr}/certs"), hits)
    }

    #[tokio::test]
    async fn mock_auth_is_rejected_by_default() {
        let auth = AuthService::new(Some("demo-proj".to_string()), false, HashSet::new());
        let res = auth.verify_token("mock_player1").await;
        assert!(matches!(res, Err(AuthError::InvalidToken)));
    }

    #[tokio::test]
    async fn mock_auth_allowed_only_when_explicitly_enabled() {
        let auth = AuthService::new(None, true, HashSet::new());
        let res = auth.verify_token("mock_player1").await.unwrap();
        assert_eq!(res.uid, "mock_player1");
    }

    #[tokio::test]
    async fn unknown_kid_is_negatively_cached_and_coalesced() {
        let (url, hits) = spawn_mock_certs_server().await;
        let auth =
            AuthService::with_certs_url(Some("demo-proj".to_string()), false, HashSet::new(), url);

        // Concurrent requests for the same unknown kid should coalesce into 1 fetch
        let mut tasks = Vec::new();
        for _ in 0..8 {
            let a = auth.clone();
            tasks.push(tokio::spawn(
                async move { a.get_cert_pem("evil-kid").await },
            ));
        }
        for t in tasks {
            assert!(matches!(t.await.unwrap(), Err(AuthError::InvalidToken)));
        }
        assert_eq!(hits.load(Ordering::SeqCst), 1);

        // Subsequent requests for the same unknown kid must hit negative cache (0 extra fetches)
        for _ in 0..5 {
            let res = auth.get_cert_pem("evil-kid").await;
            assert!(matches!(res, Err(AuthError::InvalidToken)));
        }
        assert_eq!(hits.load(Ordering::SeqCst), 1);

        // Known kid present in fetched certs should also hit cert_cache (0 extra fetches)
        let pem = auth.get_cert_pem("known-kid").await.unwrap();
        assert!(pem.contains("BEGIN CERTIFICATE"));
        assert_eq!(hits.load(Ordering::SeqCst), 1);
    }
}
