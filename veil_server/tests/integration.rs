use std::{
    collections::HashSet,
    sync::Arc,
    time::{Duration, Instant},
};

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::net::TcpListener;
use tokio_tungstenite::{connect_async, tungstenite::Message};
use veil_server::{
    api::{AppState, build_router},
    auth::AuthService,
    config::ServerConfig,
    db::Database,
    room::Manager,
};

type WsStream =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

async fn spawn_test_server(allow_mock_auth: bool) -> (String, String, Manager) {
    let mut cfg = ServerConfig::from_env();
    cfg.allow_mock_auth = allow_mock_auth;
    cfg.target_players = 2;
    cfg.start_game_delay_secs = 1;
    cfg.challenge_reveal_delay = Duration::from_millis(100);
    cfg.upload_dir = tempfile::tempdir().unwrap().keep();

    let cfg = Arc::new(cfg);
    let db = Database::connect(":memory:").await.unwrap();
    let auth = AuthService::new(
        Some("test-proj".to_string()),
        allow_mock_auth,
        HashSet::new(),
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

    (format!("http://{addr}"), format!("ws://{addr}/ws"), manager)
}

async fn send_ws(ws: &mut WsStream, msg_type: &str, data: Value) {
    let payload = if data.is_null() {
        json!({ "type": msg_type })
    } else {
        json!({ "type": msg_type, "data": data })
    };
    ws.send(Message::Text(payload.to_string().into()))
        .await
        .unwrap();
}

async fn recv_until(ws: &mut WsStream, target_type: &str) -> Value {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let msg = ws.next().await.unwrap().unwrap();
            if let Message::Text(txt) = msg {
                let v: Value = serde_json::from_str(&txt).unwrap();
                if v.get("type").and_then(Value::as_str) == Some(target_type) {
                    return v;
                }
            }
        }
    })
    .await
    .expect("timed out waiting for message type")
}

async fn recv_game_phase(ws: &mut WsStream, phase: &str) -> Value {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let msg = ws.next().await.unwrap().unwrap();
            if let Message::Text(txt) = msg {
                let v: Value = serde_json::from_str(&txt).unwrap();
                if v.get("type").and_then(Value::as_str) == Some("GAME_STATE")
                    && v.pointer("/data/phase").and_then(Value::as_str) == Some(phase)
                {
                    return v["data"].clone();
                }
            }
        }
    })
    .await
    .expect("timed out waiting for game phase")
}

#[tokio::test]
async fn unauthenticated_commands_and_mock_bypass_blocked_when_disabled() {
    let (http_url, ws_url, _mgr) = spawn_test_server(false).await;

    // HTTP health & config checks
    let client = reqwest::Client::new();
    let health: Value = client
        .get(format!("{http_url}/health"))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(health["status"], "ok");

    let (mut ws, _) = connect_async(&ws_url).await.unwrap();

    // Unauthenticated JOIN_ROOM must be rejected
    send_ws(&mut ws, "JOIN_ROOM", Value::Null).await;
    let err = recv_until(&mut ws, "ERROR").await;
    assert_eq!(err["data"]["code"], "ACCESS_DENIED");

    // mock_ token must fail when ALLOW_MOCK_AUTH=false
    send_ws(&mut ws, "AUTH", json!({ "token": "mock_hacker" })).await;
    let err = recv_until(&mut ws, "ERROR").await;
    assert_eq!(err["data"]["code"], "AUTH_FAILED");

    // PING still works
    send_ws(&mut ws, "PING", Value::Null).await;
    let pong = recv_until(&mut ws, "PONG").await;
    assert_eq!(pong["type"], "PONG");
}

#[tokio::test]
async fn full_matchmaking_play_challenge_and_persistence() {
    let (http_url, ws_url, mgr) = spawn_test_server(true).await;

    let (mut ws_a, _) = connect_async(&ws_url).await.unwrap();
    let (mut ws_b, _) = connect_async(&ws_url).await.unwrap();

    send_ws(
        &mut ws_a,
        "AUTH",
        json!({ "token": "mock_a", "name": "Alice" }),
    )
    .await;
    recv_until(&mut ws_a, "AUTH_OK").await;
    send_ws(
        &mut ws_b,
        "AUTH",
        json!({ "token": "mock_b", "name": "Bob" }),
    )
    .await;
    recv_until(&mut ws_b, "AUTH_OK").await;

    send_ws(&mut ws_a, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_a, "lobby").await;
    send_ws(&mut ws_a, "CLIENT_READY", Value::Null).await;

    send_ws(&mut ws_b, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_b, "starting").await;
    send_ws(&mut ws_b, "CLIENT_READY", Value::Null).await;

    let state_a = recv_game_phase(&mut ws_a, "thinking").await;
    let state_b = recv_game_phase(&mut ws_b, "thinking").await;
    let active_id = state_a["activePlayerId"].as_str().unwrap().to_string();

    let (active_ws, passive_ws, active_hand) = if active_id == "mock_a" {
        (&mut ws_a, &mut ws_b, state_a["myHand"].as_array().unwrap())
    } else {
        (&mut ws_b, &mut ws_a, state_b["myHand"].as_array().unwrap())
    };

    let card_id = active_hand[0]["id"].as_str().unwrap();
    let card_rank = active_hand[0]["rank"].as_str().unwrap();

    send_ws(
        active_ws,
        "PLAY_CARDS",
        json!({ "cardIds": [card_id], "declaredRank": card_rank }),
    )
    .await;

    let ch_state = recv_game_phase(passive_ws, "challenging").await;
    assert_eq!(ch_state["pileCount"], 1);

    send_ws(passive_ws, "CHALLENGE", Value::Null).await;
    recv_game_phase(passive_ws, "revealing").await;
    let resolved_state = recv_game_phase(passive_ws, "thinking").await;
    assert_eq!(resolved_state["pileCount"], 0);

    // Verify user HTTP profile endpoint
    let profile: Value = reqwest::get(format!("{http_url}/api/users/mock_a"))
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(profile["id"], "mock_a");

    mgr.shutdown().await;
}

#[tokio::test]
async fn private_room_rejects_negative_boot_and_supports_reconnect() {
    let (_http_url, ws_url, _mgr) = spawn_test_server(true).await;

    let (mut ws_a, _) = connect_async(&ws_url).await.unwrap();
    send_ws(
        &mut ws_a,
        "AUTH",
        json!({ "token": "mock_host", "name": "Host" }),
    )
    .await;
    recv_until(&mut ws_a, "AUTH_OK").await;

    // Negative bootAmount must be rejected (#38 fix)
    send_ws(
        &mut ws_a,
        "CREATE_PRIVATE_ROOM",
        json!({
            "roomName": "Bad Room",
            "maxPlayers": 2,
            "bootAmount": -500
        }),
    )
    .await;
    let err = recv_until(&mut ws_a, "ERROR").await;
    assert_eq!(err["data"]["code"], "INVALID_MESSAGE");

    // Valid private room
    send_ws(
        &mut ws_a,
        "CREATE_PRIVATE_ROOM",
        json!({
            "roomName": "Valid Room",
            "maxPlayers": 2,
            "bootAmount": 50
        }),
    )
    .await;
    let created = recv_until(&mut ws_a, "ROOM_CREATED").await;
    let code = created["data"]["roomCode"].as_str().unwrap().to_string();

    let (mut ws_b, _) = connect_async(&ws_url).await.unwrap();
    send_ws(
        &mut ws_b,
        "AUTH",
        json!({ "token": "mock_guest", "name": "Guest" }),
    )
    .await;
    recv_until(&mut ws_b, "AUTH_OK").await;
    send_ws(&mut ws_b, "JOIN_PRIVATE_ROOM", json!({ "roomCode": code })).await;
    recv_until(&mut ws_b, "ROOM_JOINED").await;

    send_ws(&mut ws_a, "START_PRIVATE_GAME", json!({ "roomCode": code })).await;
    let state1 = recv_game_phase(&mut ws_a, "thinking").await;
    let room_id = state1["roomId"].as_str().unwrap().to_string();

    // Disconnect host & reconnect
    drop(ws_a);
    tokio::time::sleep(Duration::from_millis(150)).await;

    let (mut ws_a2, _) = connect_async(&ws_url).await.unwrap();
    send_ws(
        &mut ws_a2,
        "AUTH",
        json!({ "token": "mock_host", "name": "Host" }),
    )
    .await;
    recv_until(&mut ws_a2, "AUTH_OK").await;
    let restored = recv_game_phase(&mut ws_a2, "thinking").await;
    assert_eq!(restored["roomId"].as_str().unwrap(), room_id);
}
