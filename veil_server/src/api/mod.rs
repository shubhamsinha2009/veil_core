use std::{
    path::PathBuf,
    sync::Arc,
    time::{Duration, Instant},
};

use axum::{
    Json, Router,
    extract::{
        DefaultBodyLimit, Multipart, Path, State,
        ws::{Message, WebSocket, WebSocketUpgrade},
    },
    http::{HeaderMap, HeaderValue, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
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

use crate::{config::ServerConfig, room::Manager};

const WS_READ_TIMEOUT: Duration = Duration::from_secs(30);
const WS_PING_INTERVAL: Duration = Duration::from_secs(27);
const MAX_AVATAR_BYTES: usize = 100 * 1024;
const MAX_WS_FRAME_BYTES: usize = 8192;

#[derive(Clone)]
pub struct AppState {
    pub config: Arc<ServerConfig>,
    pub manager: Manager,
    pub started_at: Instant,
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

    let allowed_origins: Vec<HeaderValue> = state
        .config
        .allowed_origins
        .iter()
        .filter_map(|origin| match HeaderValue::from_str(origin) {
            Ok(val) => Some(val),
            Err(err) => {
                warn!(origin = %origin, error = %err, "Ignoring invalid ALLOWED_ORIGINS entry");
                None
            }
        })
        .collect();

    let cors = CorsLayer::new()
        .allow_origin(AllowOrigin::list(allowed_origins))
        .allow_methods(Any)
        .allow_headers(Any);

    Router::new()
        .route("/health", get(health))
        .route("/ws", get(ws_handler))
        .route("/api/config", get(get_config))
        .route("/api/version", get(get_version))
        .route("/api/users/{id}", get(get_user_profile))
        .route(
            "/api/user/avatar",
            post(upload_avatar).layer(DefaultBodyLimit::max(MAX_AVATAR_BYTES + 4096)),
        )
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

async fn get_config(State(state): State<AppState>) -> Json<Value> {
    Json(serde_json::to_value(&state.config.feature_flags).unwrap_or(Value::Null))
}

async fn get_version(State(state): State<AppState>) -> Json<Value> {
    Json(json!({ "version": state.config.version }))
}

async fn get_user_profile(State(state): State<AppState>, Path(user_id): Path<String>) -> Response {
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

async fn upload_avatar(
    State(state): State<AppState>,
    headers: HeaderMap,
    mut multipart: Multipart,
) -> Response {
    let Some(token) = extract_bearer_token(&headers) else {
        return (StatusCode::UNAUTHORIZED, "Unauthorized: Missing token").into_response();
    };

    let Ok(identity) = state.manager.auth.verify_token(&token).await else {
        return (StatusCode::UNAUTHORIZED, "Unauthorized: Invalid token").into_response();
    };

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

        let safe_uid: String = identity
            .uid
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
            .collect();
        let filename = format!("{safe_uid}_{}.{ext}", Utc::now().timestamp());
        let file_path = avatars_dir.join(&filename);

        if tokio::fs::write(&file_path, &bytes).await.is_err() {
            return (StatusCode::INTERNAL_SERVER_ERROR, "Failed to save file").into_response();
        }

        let relative_url = format!("/uploads/avatars/{filename}");
        if let Err(e) = state
            .manager
            .db
            .update_profile(&identity.uid, None, Some(&relative_url))
            .await
        {
            warn!(
                "Failed updating avatar URL in DB for {}: {}",
                identity.uid, e
            );
        }

        return Json(json!({
            "url": relative_url,
            "filename": filename,
        }))
        .into_response();
    }

    (StatusCode::BAD_REQUEST, "Missing file field").into_response()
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
    Json(json!({
        "goroutines": tokio::runtime::Handle::current().metrics().num_alive_tasks(),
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

async fn ws_handler(ws: WebSocketUpgrade, State(state): State<AppState>) -> impl IntoResponse {
    ws.max_message_size(MAX_WS_FRAME_BYTES)
        .on_upgrade(move |socket| handle_socket(socket, state.manager))
}

async fn handle_socket(socket: WebSocket, manager: Manager) {
    let (mut ws_sender, mut ws_receiver) = socket.split();
    let (tx, mut rx) = mpsc::channel::<String>(1024);
    let client = manager.register_client(tx).await;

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
                else => break,
            }
        }
    });

    loop {
        match tokio::time::timeout(WS_READ_TIMEOUT, ws_receiver.next()).await {
            Ok(Some(Ok(Message::Text(text)))) => {
                manager.handle_raw_message(&client, text.as_str()).await;
            }
            Ok(Some(Ok(Message::Pong(_)))) | Ok(Some(Ok(Message::Ping(_)))) => {}
            Ok(Some(Ok(Message::Close(_)))) | Ok(None) | Ok(Some(Err(_))) | Err(_) => {
                break;
            }
            Ok(Some(Ok(Message::Binary(_)))) => {}
        }
    }

    writer.abort();
    manager.unregister_client(&client).await;
}
