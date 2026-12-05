use std::{collections::HashMap, net::SocketAddr, sync::Arc};

use axum::{
    Json, Router,
    extract::{
        State,
        ws::{Message, WebSocket, WebSocketUpgrade},
    },
    response::IntoResponse,
    routing::get,
};
use serde::{Deserialize, Serialize};
use tokio::sync::{RwLock, broadcast};
use tracing::info;

#[derive(Clone, Default)]
struct AppState {
    rooms: Arc<RwLock<HashMap<String, Room>>>,
}

struct Room {
    code: String,
    tx: broadcast::Sender<String>,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ClientMessage {
    Ping,
    JoinRoom { room_code: String, player_id: String },
    LeaveRoom { room_code: String, player_id: String },
}

#[derive(Debug, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ServerMessage {
    Pong,
    RoomJoined { room_code: String, player_id: String },
    RoomLeft { room_code: String, player_id: String },
    Error { message: String },
}

#[derive(Serialize)]
struct HealthResponse {
    status: &'static str,
    service: &'static str,
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "veil_server=info".into()),
        )
        .init();

    let state = AppState::default();

    let app = Router::new()
        .route("/health", get(health))
        .route("/ws", get(ws_handler))
        .with_state(state);

    let addr = SocketAddr::from(([0, 0, 0, 0], 8080));
    info!("veil_server listening on {addr}");

    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .expect("failed to bind TCP listener");
    axum::serve(listener, app).await.expect("server error");
}

async fn health() -> Json<HealthResponse> {
    Json(HealthResponse {
        status: "ok",
        service: "veil_server",
    })
}

async fn ws_handler(
    ws: WebSocketUpgrade,
    State(state): State<AppState>,
) -> impl IntoResponse {
    ws.on_upgrade(move |socket| handle_socket(socket, state))
}

async fn handle_socket(mut socket: WebSocket, state: AppState) {
    while let Some(Ok(msg)) = socket.recv().await {
        let Message::Text(text) = msg else {
            continue;
        };

        let response = match serde_json::from_str::<ClientMessage>(&text) {
            Ok(ClientMessage::Ping) => ServerMessage::Pong,
            Ok(ClientMessage::JoinRoom {
                room_code,
                player_id,
            }) => {
                let mut rooms = state.rooms.write().await;
                let room = rooms.entry(room_code.clone()).or_insert_with(|| {
                    let (tx, _) = broadcast::channel(64);
                    Room {
                        code: room_code.clone(),
                        tx,
                    }
                });
                let _ = room.tx.send(format!("{player_id} joined {}", room.code));
                ServerMessage::RoomJoined {
                    room_code,
                    player_id,
                }
            }
            Ok(ClientMessage::LeaveRoom {
                room_code,
                player_id,
            }) => ServerMessage::RoomLeft {
                room_code,
                player_id,
            },
            Err(err) => ServerMessage::Error {
                message: format!("invalid message: {err}"),
            },
        };

        if let Ok(payload) = serde_json::to_string(&response) {
            if socket.send(Message::Text(payload.into())).await.is_err() {
                break;
            }
        }
    }
}
