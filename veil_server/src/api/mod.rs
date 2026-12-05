use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use axum::{
    Json, Router,
    extract::{
        ConnectInfo, DefaultBodyLimit, Multipart, Path, Query, State,
        ws::{Message, WebSocket, WebSocketUpgrade},
    },
    http::{HeaderMap, HeaderValue, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{delete, get, post},
};
use chrono::Utc;
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::mpsc;
use tower_http::{
    cors::{AllowOrigin, Any, CorsLayer},
    services::ServeDir,
};
use tracing::warn;

use crate::{
    config::ServerConfig,
    db::DbError,
    protocol::{err_code, error_envelope},
    room::Manager,
};

const WS_READ_TIMEOUT: Duration = Duration::from_secs(50);
const WS_PING_INTERVAL: Duration = Duration::from_secs(20);
const WS_AUTH_DEADLINE: Duration = Duration::from_secs(10);
const MAX_AVATAR_BYTES: usize = 100 * 1024;
const MAX_WS_FRAME_BYTES: usize = 8192;
const AVATAR_UPLOAD_WINDOW: Duration = Duration::from_secs(60);
const AVATAR_MAX_UPLOADS_PER_WINDOW: usize = 5;

static AVATAR_SEQ: AtomicU64 = AtomicU64::new(1);

#[derive(Default)]
struct WsConnTracker {
    total: usize,
    per_ip: HashMap<IpAddr, usize>,
}

impl WsConnTracker {
    fn try_acquire(&mut self, ip: IpAddr, max_total: usize, max_per_ip: usize) -> bool {
        if self.total >= max_total {
            return false;
        }
        let ip_count = self.per_ip.get(&ip).copied().unwrap_or(0);
        if ip_count >= max_per_ip {
            return false;
        }
        self.total += 1;
        *self.per_ip.entry(ip).or_insert(0) += 1;
        true
    }

    fn release(&mut self, ip: IpAddr) {
        self.total = self.total.saturating_sub(1);
        if let Some(count) = self.per_ip.get_mut(&ip) {
            *count = count.saturating_sub(1);
            if *count == 0 {
                self.per_ip.remove(&ip);
            }
        }
    }
}

struct WsConnGuard {
    tracker: Arc<Mutex<WsConnTracker>>,
    ip: IpAddr,
}

impl Drop for WsConnGuard {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.tracker.lock() {
            guard.release(self.ip);
        }
    }
}

#[derive(Clone)]
pub struct AppState {
    pub config: Arc<ServerConfig>,
    pub manager: Manager,
    pub started_at: Instant,
    ws_tracker: Arc<Mutex<WsConnTracker>>,
    avatar_rate_limits: Arc<Mutex<HashMap<String, Vec<Instant>>>>,
}

impl AppState {
    pub fn new(config: Arc<ServerConfig>, manager: Manager) -> Self {
        Self {
            config,
            manager,
            started_at: Instant::now(),
            ws_tracker: Arc::new(Mutex::new(WsConnTracker::default())),
            avatar_rate_limits: Arc::new(Mutex::new(HashMap::new())),
        }
    }
}

pub fn build_router(state: AppState) -> Router {
    let upload_dir = state.config.upload_dir.clone();
    let _ = std::fs::create_dir_all(upload_dir.join("avatars"));

    let admin_routes = Router::new()
        .route("/ping", get(admin_ping))
        .route("/stats", get(admin_stats))
        .route("/rooms", get(admin_rooms))
        .route("/rooms/close", post(admin_close_room))
        .route("/broadcast", post(admin_broadcast))
        .route("/users/ban", post(admin_ban_user))
        .layer(middleware::from_fn_with_state(
            state.clone(),
            admin_auth_middleware,
        ));

    let cors = if state.config.allowed_origins.is_empty() {
        CorsLayer::new()
            .allow_origin(Any)
            .allow_methods(Any)
            .allow_headers(Any)
    } else {
        let origins: Vec<HeaderValue> = state
            .config
            .allowed_origins
            .iter()
            .filter_map(|o| HeaderValue::from_str(o).ok())
            .collect();
        CorsLayer::new()
            .allow_origin(AllowOrigin::list(origins))
            .allow_methods(Any)
            .allow_headers(Any)
    };

    Router::new()
        .route("/health", get(health))
        .route("/metrics", get(metrics))
        .route("/ws", get(ws_handler))
        .route("/api/config", get(get_config))
        .route("/api/version", get(get_version))
        .route("/api/users/search", get(search_users))
        .route("/api/users/{id}", get(get_user_profile))
        .route("/api/leaderboard", get(get_leaderboard))
        .route(
            "/api/user/avatar",
            post(upload_avatar).layer(DefaultBodyLimit::max(MAX_AVATAR_BYTES + 4096)),
        )
        .route("/api/user", delete(delete_user_account))
        .nest("/api/admin", admin_routes)
        .nest_service("/uploads", ServeDir::new(upload_dir))
        .layer(middleware::from_fn(nosniff_uploads))
        .layer(cors)
        .with_state(state)
}

async fn nosniff_uploads(req: axum::extract::Request, next: Next) -> Response {
    let is_upload = req.uri().path().starts_with("/uploads/");
    let mut resp = next.run(req).await;
    if is_upload {
        resp.headers_mut().insert(
            header::X_CONTENT_TYPE_OPTIONS,
            HeaderValue::from_static("nosniff"),
        );
    }
    resp
}

async fn health() -> Json<Value> {
    Json(json!({ "status": "ok", "service": "veil_server" }))
}

async fn metrics(State(state): State<AppState>) -> Response {
    let connected_clients = state.manager.connected_client_count().await;
    let active_rooms = state.manager.active_room_count().await;
    let ws_messages_total = state.manager.ws_messages_total();
    let uptime_seconds = state.started_at.elapsed().as_secs();
    let alive_tasks = tokio::runtime::Handle::current()
        .metrics()
        .num_alive_tasks();

    let body = format!(
        "# HELP veil_connected_clients Number of currently connected WebSocket clients\n\
         # TYPE veil_connected_clients gauge\n\
         veil_connected_clients {connected_clients}\n\
         # HELP veil_active_rooms Number of currently active game rooms\n\
         # TYPE veil_active_rooms gauge\n\
         veil_active_rooms {active_rooms}\n\
         # HELP veil_ws_messages_total Total WebSocket messages received\n\
         # TYPE veil_ws_messages_total counter\n\
         veil_ws_messages_total {ws_messages_total}\n\
         # HELP veil_uptime_seconds Server uptime in seconds\n\
         # TYPE veil_uptime_seconds counter\n\
         veil_uptime_seconds {uptime_seconds}\n\
         # HELP veil_alive_tasks Number of alive Tokio runtime tasks\n\
         # TYPE veil_alive_tasks gauge\n\
         veil_alive_tasks {alive_tasks}\n"
    );

    (
        [(
            header::CONTENT_TYPE,
            "text/plain; version=0.0.4; charset=utf-8",
        )],
        body,
    )
        .into_response()
}

async fn get_config(State(state): State<AppState>) -> Json<Value> {
    Json(serde_json::to_value(&state.config.feature_flags).unwrap_or(Value::Null))
}

async fn get_version(State(state): State<AppState>) -> Json<Value> {
    Json(json!({ "version": state.config.version }))
}

async fn verify_bearer_user(state: &AppState, headers: &HeaderMap) -> Result<String, Response> {
    let Some(token) = extract_bearer_token(headers) else {
        return Err((StatusCode::UNAUTHORIZED, "Unauthorized: Missing token").into_response());
    };
    match state.manager.auth.verify_token(&token).await {
        Ok(identity) => Ok(identity.uid),
        Err(_) => Err((StatusCode::UNAUTHORIZED, "Unauthorized: Invalid token").into_response()),
    }
}

async fn get_user_profile(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<String>,
) -> Response {
    if let Err(resp) = verify_bearer_user(&state, &headers).await {
        return resp;
    }

    match state.manager.db.get_user_by_id(&user_id).await {
        Ok(Some(u)) => {
            let is_online = (Utc::now() - u.last_seen) < chrono::Duration::minutes(5);
            Json(json!({
                "id": u.id,
                "name": u.name,
                "photoUrl": u.avatar_url,
                "isOnline": is_online,
                "createdAt": u.last_seen.to_rfc3339(),
                "stats": u.to_stats_dto(),
            }))
            .into_response()
        }
        Ok(None) => (StatusCode::NOT_FOUND, "User not found").into_response(),
        Err(_) => (StatusCode::INTERNAL_SERVER_ERROR, "Database error").into_response(),
    }
}

#[derive(Deserialize)]
struct SearchQuery {
    #[serde(default)]
    q: String,
}

async fn search_users(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<SearchQuery>,
) -> Response {
    let uid = match verify_bearer_user(&state, &headers).await {
        Ok(uid) => uid,
        Err(resp) => return resp,
    };

    match state.manager.db.search_users(&query.q, &uid, 20).await {
        Ok(users) => Json(json!({ "users": users })).into_response(),
        Err(_) => (StatusCode::INTERNAL_SERVER_ERROR, "Database error").into_response(),
    }
}

async fn get_leaderboard(State(state): State<AppState>, headers: HeaderMap) -> Response {
    let uid = match verify_bearer_user(&state, &headers).await {
        Ok(uid) => uid,
        Err(resp) => return resp,
    };

    let Ok(entries) = state.manager.db.get_leaderboard(50).await else {
        return (StatusCode::INTERNAL_SERVER_ERROR, "Database error").into_response();
    };
    let my_rank = state.manager.db.get_user_rank(&uid).await.ok().flatten();
    let my_entry = state
        .manager
        .db
        .get_user_by_id(&uid)
        .await
        .ok()
        .flatten()
        .map(|u| u.to_stats_dto());

    Json(json!({
        "entries": entries,
        "myRank": my_rank,
        "myEntry": my_entry,
    }))
    .into_response()
}

fn check_avatar_rate_limit(state: &AppState, uid: &str) -> bool {
    let now = Instant::now();
    let Ok(mut map) = state.avatar_rate_limits.lock() else {
        return false;
    };
    if map.len() > 10_000 {
        map.retain(|_, times| {
            times.retain(|t| now.duration_since(*t) < AVATAR_UPLOAD_WINDOW);
            !times.is_empty()
        });
    }
    let timestamps = map.entry(uid.to_string()).or_default();
    timestamps.retain(|t| now.duration_since(*t) < AVATAR_UPLOAD_WINDOW);
    if timestamps.len() >= AVATAR_MAX_UPLOADS_PER_WINDOW {
        return false;
    }
    timestamps.push(now);
    true
}

async fn upload_avatar(
    State(state): State<AppState>,
    headers: HeaderMap,
    mut multipart: Multipart,
) -> Response {
    let uid = match verify_bearer_user(&state, &headers).await {
        Ok(uid) => uid,
        Err(resp) => return resp,
    };

    match state.manager.db.get_or_create_user(&uid, "").await {
        Ok(_) => {}
        Err(DbError::UserBanned) => {
            return (StatusCode::FORBIDDEN, "Your account has been banned.").into_response();
        }
        Err(_) => {
            return (StatusCode::INTERNAL_SERVER_ERROR, "Database error").into_response();
        }
    }

    if !check_avatar_rate_limit(&state, &uid) {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            "Too many avatar uploads. Please try again later.",
        )
            .into_response();
    }

    while let Ok(Some(field)) = multipart.next_field().await {
        if field.name() != Some("file") {
            continue;
        }
        let content_type = field.content_type().unwrap_or("").to_ascii_lowercase();
        let Ok(bytes) = field.bytes().await else {
            return (StatusCode::BAD_REQUEST, "Failed to read file").into_response();
        };
        if bytes.len() > MAX_AVATAR_BYTES {
            return (
                StatusCode::PAYLOAD_TOO_LARGE,
                "File too large. Max 100KB allowed.",
            )
                .into_response();
        }

        // #38 fix: Derive extension strictly from validated MIME + magic bytes
        let Some(ext) = validated_image_ext(&content_type, &bytes) else {
            return (
                StatusCode::BAD_REQUEST,
                "Invalid file type. Only JPG, PNG, and WEBP allowed.",
            )
                .into_response();
        };

        let avatars_dir: PathBuf = state.config.upload_dir.join("avatars");
        if tokio::fs::create_dir_all(&avatars_dir).await.is_err() {
            return (StatusCode::INTERNAL_SERVER_ERROR, "Storage error").into_response();
        }

        let safe_uid = sanitize_uid(&uid);
        let seq = AVATAR_SEQ.fetch_add(1, Ordering::Relaxed);
        let filename = format!("{safe_uid}_{}_{seq}.{ext}", Utc::now().timestamp_millis());
        let file_path = avatars_dir.join(&filename);

        if tokio::fs::write(&file_path, &bytes).await.is_err() {
            return (StatusCode::INTERNAL_SERVER_ERROR, "Failed to save file").into_response();
        }

        let relative_url = format!("/uploads/avatars/{filename}");
        let returned_url = match &state.config.public_base_url {
            Some(base) => format!("{base}{relative_url}"),
            None => relative_url,
        };
        if let Err(e) = state
            .manager
            .db
            .update_profile(&uid, None, Some(&returned_url))
            .await
        {
            warn!("Failed updating avatar URL in DB for {}: {}", uid, e);
        }

        return Json(json!({
            "url": returned_url,
            "filename": filename,
        }))
        .into_response();
    }

    (StatusCode::BAD_REQUEST, "Missing file field").into_response()
}

fn sanitize_uid(uid: &str) -> String {
    uid.chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
        .collect()
}

async fn delete_user_account(State(state): State<AppState>, headers: HeaderMap) -> Response {
    let uid = match verify_bearer_user(&state, &headers).await {
        Ok(uid) => uid,
        Err(resp) => return resp,
    };

    if let Err(e) = state.manager.db.delete_user(&uid).await {
        warn!("Delete account failed for {}: {}", uid, e);
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            "Failed to delete account data",
        )
            .into_response();
    }

    state.manager.evict_deleted_user(&uid).await;

    // Best-effort cleanup of uploaded avatar files for this user
    let safe_uid = sanitize_uid(&uid);
    let prefix = format!("{safe_uid}_");
    let avatars_dir = state.config.upload_dir.join("avatars");
    if let Ok(mut entries) = tokio::fs::read_dir(&avatars_dir).await {
        while let Ok(Some(entry)) = entries.next_entry().await {
            if let Some(name) = entry.file_name().to_str()
                && let Some(rest) = name.strip_prefix(&prefix)
                && rest.chars().next().is_some_and(|c| c.is_ascii_digit())
            {
                let _ = tokio::fs::remove_file(entry.path()).await;
            }
        }
    }

    Json(json!({ "status": "deleted" })).into_response()
}

fn validated_image_ext(content_type: &str, bytes: &[u8]) -> Option<&'static str> {
    match content_type {
        "image/jpeg" | "image/jpg" if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) => Some("jpg"),
        "image/png" if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) => {
            Some("png")
        }
        "image/webp"
            if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" =>
        {
            Some("webp")
        }
        _ => None,
    }
}

async fn admin_ping() -> Json<Value> {
    Json(json!({
        "status": "pong",
        "time": Utc::now().to_rfc3339(),
    }))
}

async fn admin_auth_middleware(
    State(state): State<AppState>,
    headers: HeaderMap,
    req: axum::extract::Request,
    next: Next,
) -> Response {
    if !state.config.feature_flags.enable_admin_dashboard {
        return (
            StatusCode::FORBIDDEN,
            "Forbidden: Admin Dashboard is disabled",
        )
            .into_response();
    }
    let Some(token) = extract_bearer_token(&headers) else {
        return (StatusCode::UNAUTHORIZED, "Unauthorized: Missing token").into_response();
    };
    let Ok(identity) = state.manager.auth.verify_token(&token).await else {
        return (StatusCode::UNAUTHORIZED, "Unauthorized: Invalid token").into_response();
    };
    if !state.manager.auth.is_admin(&identity.uid) {
        return (StatusCode::FORBIDDEN, "Forbidden: Not an admin").into_response();
    }
    next.run(req).await
}

async fn admin_stats(State(state): State<AppState>) -> Json<Value> {
    let mgr_status = state.manager.get_status().await;
    let alive_tasks = tokio::runtime::Handle::current()
        .metrics()
        .num_alive_tasks();
    Json(json!({
        "alive_tasks": alive_tasks,
        "goroutines": alive_tasks,
        "uptime_sec": state.started_at.elapsed().as_secs() as i64,
        "manager": mgr_status,
    }))
}

async fn admin_rooms(State(state): State<AppState>) -> Json<Value> {
    let rooms = state.manager.get_active_rooms().await;
    Json(serde_json::to_value(rooms).unwrap_or(Value::Array(vec![])))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CloseRoomReq {
    room_id: String,
}

async fn admin_close_room(
    State(state): State<AppState>,
    Json(payload): Json<CloseRoomReq>,
) -> Response {
    match state.manager.force_close_room(&payload.room_id).await {
        Ok(()) => {
            Json(json!({ "status": "ok", "message": "Room closed successfully" })).into_response()
        }
        Err(e) => (StatusCode::NOT_FOUND, e).into_response(),
    }
}

#[derive(Deserialize)]
struct BroadcastReq {
    message: String,
}

async fn admin_broadcast(
    State(state): State<AppState>,
    Json(payload): Json<BroadcastReq>,
) -> Json<Value> {
    state
        .manager
        .broadcast_system_message(&payload.message)
        .await;
    Json(json!({ "status": "ok" }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BanUserReq {
    user_id: String,
}

async fn admin_ban_user(
    State(state): State<AppState>,
    Json(payload): Json<BanUserReq>,
) -> Json<Value> {
    if let Err(e) = state.manager.db.ban_user(&payload.user_id).await {
        warn!("Failed to ban user {} in DB: {}", payload.user_id, e);
    }
    state
        .manager
        .kick_user(
            &payload.user_id,
            "You have been banned by an administrator.",
        )
        .await;
    Json(json!({ "status": "ok" }))
}

fn extract_bearer_token(headers: &HeaderMap) -> Option<String> {
    let raw = headers.get(header::AUTHORIZATION)?.to_str().ok()?;
    let token = raw.strip_prefix("Bearer ")?.trim();
    (!token.is_empty()).then(|| token.to_string())
}

fn resolve_client_ip(
    headers: &HeaderMap,
    connect_info: Option<axum::Extension<ConnectInfo<SocketAddr>>>,
) -> IpAddr {
    let peer_ip = connect_info
        .map(|axum::Extension(c)| c.0.ip())
        .unwrap_or(IpAddr::V4(Ipv4Addr::LOCALHOST));
    if peer_ip.is_loopback() {
        if let Some(real_ip) = headers
            .get("x-real-ip")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.trim().parse::<IpAddr>().ok())
        {
            return real_ip;
        }
        if let Some(xff) = headers
            .get("x-forwarded-for")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.split(',').next())
            .and_then(|s| s.trim().parse::<IpAddr>().ok())
        {
            return xff;
        }
    }
    peer_ip
}

async fn ws_handler(
    ws: WebSocketUpgrade,
    State(state): State<AppState>,
    headers: HeaderMap,
    connect_info: Option<axum::Extension<ConnectInfo<SocketAddr>>>,
) -> Response {
    if !state.config.allowed_origins.is_empty()
        && let Some(origin_hdr) = headers.get(header::ORIGIN)
    {
        let allowed = origin_hdr.to_str().ok().is_some_and(|origin| {
            let trimmed = origin.trim();
            state
                .config
                .allowed_origins
                .iter()
                .any(|o| o.eq_ignore_ascii_case(trimmed))
        });
        if !allowed {
            return (StatusCode::FORBIDDEN, "Origin not allowed").into_response();
        }
    }

    let ip = resolve_client_ip(&headers, connect_info);
    let acquired = state.ws_tracker.lock().is_ok_and(|mut t| {
        t.try_acquire(
            ip,
            state.config.max_ws_connections,
            state.config.max_conns_per_ip,
        )
    });
    if !acquired {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            "WebSocket connection limit reached",
        )
            .into_response();
    }

    let guard = WsConnGuard {
        tracker: state.ws_tracker.clone(),
        ip,
    };

    ws.max_message_size(MAX_WS_FRAME_BYTES)
        .on_upgrade(move |socket| handle_socket(socket, state.manager, guard))
}

async fn handle_socket(socket: WebSocket, manager: Manager, _conn_guard: WsConnGuard) {
    let mut shutdown_rx = manager.subscribe_shutdown();
    if *shutdown_rx.borrow() {
        return;
    }

    let (mut ws_sender, mut ws_receiver) = socket.split();
    let (tx, mut rx) = mpsc::channel::<String>(1024);
    let client = manager.register_client(tx.clone()).await;
    let mut writer_shutdown_rx = shutdown_rx.clone();

    let writer = tokio::spawn(async move {
        let mut ping_ticker = tokio::time::interval(WS_PING_INTERVAL);
        loop {
            tokio::select! {
                Some(msg) = rx.recv() => {
                    if ws_sender.send(Message::Text(msg.into())).await.is_err() {
                        break;
                    }
                }
                _ = ping_ticker.tick() => {
                    if ws_sender.send(Message::Ping(vec![].into())).await.is_err() {
                        break;
                    }
                }
                Ok(()) = writer_shutdown_rx.changed() => {
                    if *writer_shutdown_rx.borrow() {
                        let _ = ws_sender.send(Message::Close(None)).await;
                        break;
                    }
                }
                else => break,
            }
        }
    });

    let auth_deadline = tokio::time::sleep(WS_AUTH_DEADLINE);
    tokio::pin!(auth_deadline);
    let mut auth_checked = false;

    loop {
        tokio::select! {
            _ = &mut auth_deadline, if !auth_checked => {
                auth_checked = true;
                if !manager.is_client_authenticated(&client).await {
                    let _ = tx.try_send(error_envelope(
                        err_code::AUTH_TIMEOUT,
                        "Authentication deadline exceeded",
                    ));
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    break;
                }
            }
            Ok(()) = shutdown_rx.changed() => {
                if *shutdown_rx.borrow() {
                    break;
                }
            }
            recv = tokio::time::timeout(WS_READ_TIMEOUT, ws_receiver.next()) => {
                match recv {
                    Ok(Some(Ok(Message::Text(text)))) => {
                        if !manager.handle_raw_message(&client, text.as_str()).await {
                            tokio::time::sleep(Duration::from_millis(50)).await;
                            break;
                        }
                    }
                    Ok(Some(Ok(Message::Pong(_))))
                    | Ok(Some(Ok(Message::Ping(_))))
                    | Ok(Some(Ok(Message::Binary(_)))) => {}
                    Ok(Some(Ok(Message::Close(_)))) | Ok(None) | Ok(Some(Err(_))) | Err(_) => {
                        break;
                    }
                }
            }
        }
    }

    drop(tx);
    if !*shutdown_rx.borrow() {
        writer.abort();
    } else {
        let _ = tokio::time::timeout(Duration::from_millis(250), writer).await;
    }
    manager.unregister_client(&client).await;
}

#[cfg(test)]
mod tests {
    use tempfile::TempDir;
    use tokio::net::TcpListener;

    use super::*;
    use crate::{
        auth::AuthService,
        config::ServerConfig,
        db::Database,
        protocol::{err_code, msg_type},
    };

    async fn spawn_api_test_server(
        enable_admin_dashboard: bool,
        admin_uids: Vec<&str>,
    ) -> (String, Manager, TempDir) {
        let tmp = tempfile::tempdir().unwrap();
        let mut cfg = ServerConfig::from_env();
        cfg.allow_mock_auth = true;
        cfg.upload_dir = tmp.path().to_path_buf();
        cfg.version = "9.9.9-test".to_string();
        cfg.feature_flags.enable_admin_dashboard = enable_admin_dashboard;
        cfg.admin_uids = admin_uids.into_iter().map(str::to_string).collect();

        let cfg = Arc::new(cfg);
        let db = Database::connect(":memory:").await.unwrap();
        let auth = AuthService::new(
            Some("test-proj".to_string()),
            cfg.allow_mock_auth,
            cfg.admin_uids.clone(),
        );
        let manager = Manager::new(cfg.clone(), db, auth);

        let app = build_router(AppState {
            config: cfg,
            manager: manager.clone(),
            started_at: Instant::now(),
        });

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            axum::serve(listener, app).await.unwrap();
        });

        (format!("http://{addr}"), manager, tmp)
    }

    fn build_multipart_body(
        boundary: &str,
        field_name: &str,
        filename: &str,
        content_type: &str,
        bytes: &[u8],
    ) -> Vec<u8> {
        let mut body = Vec::new();
        body.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"{field_name}\"; filename=\"{filename}\"\r\nContent-Type: {content_type}\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(bytes);
        body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
        body
    }

    #[tokio::test]
    async fn public_endpoints_health_config_version_ping_and_users() {
        let (base_url, mgr, _tmp) = spawn_api_test_server(true, vec!["mock_admin"]).await;
        let client = reqwest::Client::new();

        let health: Value = client
            .get(format!("{base_url}/health"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(health["status"], "ok");
        assert_eq!(health["service"], "veil_server");

        let cfg: Value = client
            .get(format!("{base_url}/api/config"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert!(cfg.get("enableAdminDashboard").is_some());
        assert!(cfg.get("enableDailyChallenges").is_some());

        let ver: Value = client
            .get(format!("{base_url}/api/version"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(ver["version"], "9.9.9-test");

        let ping: Value = client
            .get(format!("{base_url}/api/admin/ping"))
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(ping["status"], "pong");
        assert!(ping["time"].as_str().is_some());

        // Unknown user -> 404
        let missing = client
            .get(format!("{base_url}/api/users/does_not_exist"))
            .send()
            .await
            .unwrap();
        assert_eq!(missing.status(), reqwest::StatusCode::NOT_FOUND);

        // Existing user -> 200 with stats DTO
        mgr.db.get_or_create_user("u_alice", "Alice").await.unwrap();
        let found = client
            .get(format!("{base_url}/api/users/u_alice"))
            .send()
            .await
            .unwrap();
        assert_eq!(found.status(), reqwest::StatusCode::OK);
        let dto: Value = found.json().await.unwrap();
        assert_eq!(dto["id"], "u_alice");
        assert_eq!(dto["name"], "Alice");
        assert_eq!(dto["isOnline"], true);
        assert_eq!(dto["stats"]["userId"], "u_alice");
        assert_eq!(dto["stats"]["coins"], 1000);

        mgr.shutdown().await;
    }

    #[tokio::test]
    async fn upload_avatar_auth_validation_size_and_static_serving() {
        let (base_url, mgr, _tmp) = spawn_api_test_server(true, vec![]).await;
        mgr.db
            .get_or_create_user("mock_avatar_user", "AvatarUser")
            .await
            .unwrap();

        let client = reqwest::Client::new();
        let url = format!("{base_url}/api/user/avatar");
        let boundary = "VEILTESTBOUNDARY";

        // 401 missing token
        let png_bytes = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];
        let body = build_multipart_body(boundary, "file", "a.png", "image/png", &png_bytes);
        let resp = client
            .post(&url)
            .header(
                reqwest::header::CONTENT_TYPE,
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(body.clone())
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::UNAUTHORIZED);

        // 401 invalid token
        let resp = client
            .post(&url)
            .bearer_auth("bad_token")
            .header(
                reqwest::header::CONTENT_TYPE,
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(body)
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::UNAUTHORIZED);

        // 400 missing "file" field
        let wrong_field = build_multipart_body(boundary, "other", "a.png", "image/png", &png_bytes);
        let resp = client
            .post(&url)
            .bearer_auth("mock_avatar_user")
            .header(
                reqwest::header::CONTENT_TYPE,
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(wrong_field)
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::BAD_REQUEST);

        // 400 MIME / magic bytes mismatch (PNG bytes declared as image/jpeg)
        let mismatch = build_multipart_body(boundary, "file", "a.jpg", "image/jpeg", &png_bytes);
        let resp = client
            .post(&url)
            .bearer_auth("mock_avatar_user")
            .header(
                reqwest::header::CONTENT_TYPE,
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(mismatch)
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::BAD_REQUEST);

        // 400 invalid random bytes
        let garbage = build_multipart_body(boundary, "file", "bad.png", "image/png", b"notanimage");
        let resp = client
            .post(&url)
            .bearer_auth("mock_avatar_user")
            .header(
                reqwest::header::CONTENT_TYPE,
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(garbage)
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::BAD_REQUEST);

        // 413 > MAX_AVATAR_BYTES (100KB)
        let mut oversized = vec![0xFF, 0xD8, 0xFF, 0xE0];
        oversized.resize(MAX_AVATAR_BYTES + 1, 0xAA);
        let oversized_body =
            build_multipart_body(boundary, "file", "big.jpg", "image/jpeg", &oversized);
        let resp = client
            .post(&url)
            .bearer_auth("mock_avatar_user")
            .header(
                reqwest::header::CONTENT_TYPE,
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(oversized_body)
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::PAYLOAD_TOO_LARGE);

        // 200 valid JPEG, PNG, and WEBP
        let jpeg_bytes = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
        let webp_bytes = b"RIFF\x24\x00\x00\x00WEBPVP8 ";

        for (filename, ctype, raw, expected_ext) in [
            ("avatar.jpg", "image/jpeg", jpeg_bytes.as_slice(), ".jpg"),
            ("avatar.png", "image/png", png_bytes.as_slice(), ".png"),
            ("avatar.webp", "image/webp", webp_bytes.as_slice(), ".webp"),
        ] {
            let valid_body = build_multipart_body(boundary, "file", filename, ctype, raw);
            let resp = client
                .post(&url)
                .bearer_auth("mock_avatar_user")
                .header(
                    reqwest::header::CONTENT_TYPE,
                    format!("multipart/form-data; boundary={boundary}"),
                )
                .body(valid_body)
                .send()
                .await
                .unwrap();
            assert_eq!(resp.status(), reqwest::StatusCode::OK);
            let payload: Value = resp.json().await.unwrap();
            let rel_url = payload["url"].as_str().unwrap().to_string();
            let saved_name = payload["filename"].as_str().unwrap();
            assert!(rel_url.starts_with("/uploads/avatars/"));
            assert!(saved_name.ends_with(expected_ext));

            // DB updated
            let db_user = mgr
                .db
                .get_user_by_id("mock_avatar_user")
                .await
                .unwrap()
                .unwrap();
            assert_eq!(db_user.avatar_url, rel_url);

            // Served with X-Content-Type-Options: nosniff
            let fetched = client
                .get(format!("{base_url}{rel_url}"))
                .send()
                .await
                .unwrap();
            assert_eq!(fetched.status(), reqwest::StatusCode::OK);
            assert_eq!(
                fetched
                    .headers()
                    .get("x-content-type-options")
                    .and_then(|v| v.to_str().ok()),
                Some("nosniff")
            );
            assert_eq!(fetched.bytes().await.unwrap().as_ref(), raw);
        }

        mgr.shutdown().await;
    }

    #[tokio::test]
    async fn admin_middleware_blocks_disabled_dashboard_missing_token_and_non_admin() {
        let client = reqwest::Client::new();

        // 1. Admin dashboard disabled -> 403
        let (disabled_url, mgr1, _tmp1) = spawn_api_test_server(false, vec!["mock_admin"]).await;
        let resp = client
            .get(format!("{disabled_url}/api/admin/stats"))
            .bearer_auth("mock_admin")
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::FORBIDDEN);
        mgr1.shutdown().await;

        // 2. Enabled dashboard: missing token -> 401, invalid token -> 401, non-admin -> 403
        let (base_url, mgr2, _tmp2) = spawn_api_test_server(true, vec!["mock_admin"]).await;

        let resp = client
            .get(format!("{base_url}/api/admin/stats"))
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::UNAUTHORIZED);

        let resp = client
            .get(format!("{base_url}/api/admin/stats"))
            .bearer_auth("not_a_mock_token")
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::UNAUTHORIZED);

        let resp = client
            .get(format!("{base_url}/api/admin/stats"))
            .bearer_auth("mock_regular_user")
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status(), reqwest::StatusCode::FORBIDDEN);

        mgr2.shutdown().await;
    }

    #[tokio::test]
    async fn admin_endpoints_stats_rooms_close_broadcast_and_ban_user() {
        let (base_url, mgr, _tmp) = spawn_api_test_server(true, vec!["mock_admin"]).await;
        let client = reqwest::Client::new();

        // Register and authenticate a player via Manager so we have an active room & client channel
        let (tx, mut rx) = mpsc::channel::<String>(32);
        let handle = mgr.register_client(tx).await;
        mgr.handle_raw_message(
            &handle,
            r#"{"type":"AUTH","data":{"token":"mock_target","name":"Target"}}"#,
        )
        .await;
        let auth_ok: Value = serde_json::from_str(&rx.recv().await.unwrap()).unwrap();
        assert_eq!(auth_ok["type"], msg_type::AUTH_OK);

        mgr.handle_raw_message(
            &handle,
            r#"{"type":"CREATE_PRIVATE_ROOM","data":{"roomName":"AdminTestRoom","maxPlayers":4,"bootAmount":0}}"#,
        )
        .await;
        let created: Value = serde_json::from_str(&rx.recv().await.unwrap()).unwrap();
        assert_eq!(created["type"], msg_type::ROOM_CREATED);
        let room_code = created["data"]["roomCode"].as_str().unwrap().to_string();

        // GET /api/admin/stats
        let stats_resp = client
            .get(format!("{base_url}/api/admin/stats"))
            .bearer_auth("mock_admin")
            .send()
            .await
            .unwrap();
        assert_eq!(stats_resp.status(), reqwest::StatusCode::OK);
        let stats_json: Value = stats_resp.json().await.unwrap();
        assert!(stats_json.get("goroutines").is_some());
        assert!(stats_json.get("uptime_sec").is_some());
        assert_eq!(stats_json["manager"]["totalClients"], 1);
        assert_eq!(stats_json["manager"]["totalRooms"], 1);

        // GET /api/admin/rooms
        let rooms_resp = client
            .get(format!("{base_url}/api/admin/rooms"))
            .bearer_auth("mock_admin")
            .send()
            .await
            .unwrap();
        assert_eq!(rooms_resp.status(), reqwest::StatusCode::OK);
        let rooms_json: Value = rooms_resp.json().await.unwrap();
        let rooms = rooms_json.as_array().unwrap();
        assert_eq!(rooms.len(), 1);
        assert_eq!(rooms[0]["id"], room_code);

        // POST /api/admin/broadcast
        let bcast_resp = client
            .post(format!("{base_url}/api/admin/broadcast"))
            .bearer_auth("mock_admin")
            .json(&json!({ "message": "Maintenance soon" }))
            .send()
            .await
            .unwrap();
        assert_eq!(bcast_resp.status(), reqwest::StatusCode::OK);

        let mut saw_alert = false;
        while let Ok(raw) = tokio::time::timeout(Duration::from_millis(200), rx.recv()).await {
            if let Some(txt) = raw {
                let v: Value = serde_json::from_str(&txt).unwrap();
                if v["type"] == msg_type::SYSTEM_ALERT && v["data"]["message"] == "Maintenance soon"
                {
                    saw_alert = true;
                    break;
                }
            } else {
                break;
            }
        }
        assert!(saw_alert, "connected client should receive SYSTEM_ALERT");

        // POST /api/admin/rooms/close (404 on unknown, 200 on existing)
        let close_404 = client
            .post(format!("{base_url}/api/admin/rooms/close"))
            .bearer_auth("mock_admin")
            .json(&json!({ "roomId": "NOPE" }))
            .send()
            .await
            .unwrap();
        assert_eq!(close_404.status(), reqwest::StatusCode::NOT_FOUND);

        let close_200 = client
            .post(format!("{base_url}/api/admin/rooms/close"))
            .bearer_auth("mock_admin")
            .json(&json!({ "roomId": room_code }))
            .send()
            .await
            .unwrap();
        assert_eq!(close_200.status(), reqwest::StatusCode::OK);

        // POST /api/admin/users/ban -> sets is_banned in DB and kicks connected user
        let ban_resp = client
            .post(format!("{base_url}/api/admin/users/ban"))
            .bearer_auth("mock_admin")
            .json(&json!({ "userId": "mock_target" }))
            .send()
            .await
            .unwrap();
        assert_eq!(ban_resp.status(), reqwest::StatusCode::OK);

        let banned_user = mgr.db.get_user_by_id("mock_target").await.unwrap().unwrap();
        assert!(banned_user.is_banned);

        let mut saw_kicked = false;
        while let Ok(raw) = tokio::time::timeout(Duration::from_millis(200), rx.recv()).await {
            if let Some(txt) = raw {
                let v: Value = serde_json::from_str(&txt).unwrap();
                if v["type"] == msg_type::ERROR && v["data"]["code"] == err_code::KICKED {
                    saw_kicked = true;
                    break;
                }
            } else {
                break;
            }
        }
        assert!(saw_kicked, "banned user should receive KICKED error");

        // Wait for kick_user's 500ms delayed unregister task
        tokio::time::sleep(Duration::from_millis(600)).await;
        assert_eq!(mgr.get_status().await.total_clients, 0);

        mgr.shutdown().await;
    }
}
