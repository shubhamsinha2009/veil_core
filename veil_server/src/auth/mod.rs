use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::{Duration, Instant},
};

use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header};
use serde::Deserialize;
use thiserror::Error;
use tokio::sync::RwLock;

const FIREBASE_CERTS_URL: &str =
    "https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com";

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
    cert_cache: Arc<RwLock<Option<CachedCerts>>>,
}

impl AuthService {
    pub fn new(
        project_id: Option<String>,
        allow_mock_auth: bool,
        admin_uids: HashSet<String>,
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
            cert_cache: Arc::new(RwLock::new(None)),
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
        {
            let guard = self.cert_cache.read().await;
            if let Some(cached) = guard.as_ref()
                && Instant::now() < cached.expires_at
                && let Some(pem) = cached.certs.get(kid)
            {
                return Ok(pem.clone());
            }
        }

        let resp = self
            .http
            .get(FIREBASE_CERTS_URL)
            .send()
            .await
            .map_err(|e| {
                if e.is_timeout() {
                    AuthError::Timeout
                } else {
                    AuthError::InvalidToken
                }
            })?;

        let max_age_secs = resp
            .headers()
            .get(reqwest::header::CACHE_CONTROL)
            .and_then(|v| v.to_str().ok())
            .and_then(parse_max_age)
            .unwrap_or(3600);

        let certs: HashMap<String, String> = resp
            .json()
            .await
            .map_err(|_| AuthError::InvalidToken)?;

        let pem = certs.get(kid).cloned().ok_or(AuthError::InvalidToken)?;
        let mut guard = self.cert_cache.write().await;
        *guard = Some(CachedCerts {
            certs,
            expires_at: Instant::now() + Duration::from_secs(max_age_secs),
        });

        Ok(pem)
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
    use super::*;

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
}
