use std::{collections::HashSet, net::SocketAddr, sync::Arc, time::Duration};

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::net::TcpListener;
use tokio_tungstenite::{
    connect_async,
    tungstenite::{Message, client::IntoClientRequest, http::HeaderValue},
};
use veil_server::{
    api::{AppState, build_router},
    auth::AuthService,
    config::ServerConfig,
    db::Database,
    room::Manager,
};

type WsStream =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

async fn spawn_test_server(allow_mock_auth: bool) -> (String, String, Manager, Database) {
    let mut cfg = ServerConfig::from_env();
    cfg.allow_mock_auth = allow_mock_auth;
    cfg.target_players = 2;
    cfg.start_game_delay_secs = 1;
    cfg.challenge_reveal_delay = Duration::from_millis(100);
    cfg.upload_dir = tempfile::tempdir().unwrap().keep();
    spawn_custom_server(cfg, HashSet::new()).await
}

async fn spawn_custom_server(
    mut cfg: ServerConfig,
    admin_uids: HashSet<String>,
) -> (String, String, Manager, Database) {
    if cfg.upload_dir == std::path::Path::new("./uploads") {
        cfg.upload_dir = tempfile::tempdir().unwrap().keep();
    }
    let cfg = Arc::new(cfg);
    let db = Database::connect(":memory:").await.unwrap();
    let auth = AuthService::new(
        Some("test-proj".to_string()),
        cfg.allow_mock_auth,
        admin_uids,
    );
    let manager = Manager::new(cfg.clone(), db.clone(), auth);

    let app = build_router(AppState::new(cfg, manager.clone()));

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<SocketAddr>(),
        )
        .await
        .unwrap();
    });

    (
        format!("http://{addr}"),
        format!("ws://{addr}/ws"),
        manager,
        db,
    )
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

async fn auth_ws(ws_url: &str, token: &str, name: &str) -> WsStream {
    let (mut ws, _) = connect_async(ws_url).await.unwrap();
    send_ws(&mut ws, "AUTH", json!({ "token": token, "name": name })).await;
    recv_until(&mut ws, "AUTH_OK").await;
    ws
}

fn build_png_multipart(boundary: &str) -> Vec<u8> {
    let png_bytes: &[u8] = &[
        0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, b'I', b'H', b'D',
        b'R', 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00,
    ];
    let mut body = Vec::new();
    body.extend_from_slice(
        format!(
            "--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"avatar.png\"\r\nContent-Type: image/png\r\n\r\n"
        )
        .as_bytes(),
    );
    body.extend_from_slice(png_bytes);
    body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    body
}

#[tokio::test]
async fn unauthenticated_commands_and_mock_bypass_blocked_when_disabled() {
    let (http_url, ws_url, _mgr, _db) = spawn_test_server(false).await;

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
    let (http_url, ws_url, mgr, db) = spawn_test_server(true).await;

    // Seed mock_a with 25 wins so rank badge is Adept (#85)
    db.get_or_create_user("mock_a", "Alice").await.unwrap();
    db.save_match_result(veil_server::db::MatchResultInput {
        match_id: "seed_1".into(),
        player_ids: vec!["mock_a".into(), "seed_other".into()],
        winner_id: "mock_a".into(),
        duration_sec: 10,
        pot_amount: 100,
        ended_at: chrono::Utc::now(),
        metadata: json!({}),
    })
    .await
    .unwrap();
    // Give mock_a 24 more wins in DB directly via save_match_result? Faster: check 1 win -> Novice, or 5 wins -> Apprentice
    for i in 2..=5 {
        db.save_match_result(veil_server::db::MatchResultInput {
            match_id: format!("seed_{i}"),
            player_ids: vec!["mock_a".into(), "seed_other".into()],
            winner_id: "mock_a".into(),
            duration_sec: 10,
            pot_amount: 100,
            ended_at: chrono::Utc::now(),
            metadata: json!({}),
        })
        .await
        .unwrap();
    }

    let mut ws_a = auth_ws(&ws_url, "mock_a", "Alice").await;
    let mut ws_b = auth_ws(&ws_url, "mock_b", "Bob").await;

    send_ws(&mut ws_a, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_a, "lobby").await;
    send_ws(&mut ws_a, "CLIENT_READY", Value::Null).await;

    send_ws(&mut ws_b, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_b, "starting").await;
    send_ws(&mut ws_b, "CLIENT_READY", Value::Null).await;

    let state_a = recv_game_phase(&mut ws_a, "thinking").await;
    let state_b = recv_game_phase(&mut ws_b, "thinking").await;

    // #91: turnTimeoutSecs included
    assert_eq!(state_a["turnTimeoutSecs"], 30);

    // #76 & #85: UIDs hidden for opponents, sessionId present, rank reflects DB wins
    let parts_a = state_a["participants"].as_array().unwrap();
    let self_p = parts_a.iter().find(|p| p["id"] == "mock_a").unwrap();
    let opp_p = parts_a.iter().find(|p| p["id"].is_null()).unwrap();
    assert_eq!(self_p["rank"], "Apprentice");
    assert!(opp_p["sessionId"].as_str().unwrap().starts_with('p'));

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
    assert_eq!(resolved_state["lastEvent"], "cardsPickedUp");
    assert!(resolved_state["lastBluffWinnerId"].is_string());
    assert!(resolved_state["lastBluffLoserId"].is_string());

    // #83: /api/users/{id} requires Bearer auth
    let client = reqwest::Client::new();
    let unauth_resp = client
        .get(format!("{http_url}/api/users/mock_a"))
        .send()
        .await
        .unwrap();
    assert_eq!(unauth_resp.status(), 401);

    let profile: Value = client
        .get(format!("{http_url}/api/users/mock_a"))
        .bearer_auth("mock_a")
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(profile["id"], "mock_a");

    mgr.shutdown().await;
}

#[tokio::test]
async fn forfeit_awards_pot_and_updates_stats_and_cancel_does_not_charge_boot() {
    let (_http_url, ws_url, _mgr, db) = spawn_test_server(true).await;

    // 1. Join lobby then cancel -> zero coin deduction (#77)
    let mut ws_cancel = auth_ws(&ws_url, "mock_canceller", "Canceller").await;
    send_ws(&mut ws_cancel, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_cancel, "lobby").await;
    send_ws(&mut ws_cancel, "CANCEL_MATCHMAKING", Value::Null).await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    let u = db.get_user_by_id("mock_canceller").await.unwrap().unwrap();
    assert_eq!(u.coins, 1000);

    // 2. Two-player match starts -> boots deducted -> leaver forfeits -> survivor gets 200 pot (#78)
    let mut ws_a = auth_ws(&ws_url, "mock_fa", "FA").await;
    let mut ws_b = auth_ws(&ws_url, "mock_fb", "FB").await;

    send_ws(&mut ws_a, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_a, "lobby").await;
    send_ws(&mut ws_a, "CLIENT_READY", Value::Null).await;

    send_ws(&mut ws_b, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_b, "starting").await;
    send_ws(&mut ws_b, "CLIENT_READY", Value::Null).await;

    recv_game_phase(&mut ws_a, "thinking").await;
    recv_game_phase(&mut ws_b, "thinking").await;

    // B forfeits
    send_ws(&mut ws_b, "LEAVE_ROOM", Value::Null).await;
    let finished = recv_game_phase(&mut ws_a, "finished").await;
    assert_eq!(finished["winnerId"], "mock_fa");
    assert_eq!(finished["potAmount"], 200);
    assert_eq!(finished["coinDeltas"]["mock_fa"], 100);

    let stats_a = recv_until(&mut ws_a, "STATS_UPDATE").await;
    assert_eq!(stats_a["data"]["coins"], 1100);
    assert_eq!(stats_a["data"]["wins"], 1);

    let rec_b = db.get_user_by_id("mock_fb").await.unwrap().unwrap();
    assert_eq!(rec_b.coins, 900);
    assert_eq!(rec_b.losses, 1);
}

#[tokio::test]
async fn private_room_spectator_guard_negative_boot_and_reconnect() {
    let (_http_url, ws_url, mgr, _db) = spawn_test_server(true).await;

    let mut ws_a = auth_ws(&ws_url, "mock_host", "Host").await;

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

    // Valid private room with spectatorMode: false and oversized roomName (>40 chars bounded)
    send_ws(
        &mut ws_a,
        "CREATE_PRIVATE_ROOM",
        json!({
            "roomName": "A".repeat(80),
            "maxPlayers": 2,
            "bootAmount": 50,
            "spectatorMode": false
        }),
    )
    .await;
    let created = recv_until(&mut ws_a, "ROOM_CREATED").await;
    let code = created["data"]["roomCode"].as_str().unwrap().to_string();
    assert_eq!(
        created["data"]["roomName"]
            .as_str()
            .unwrap()
            .chars()
            .count(),
        40
    );

    // Spectator attempt must be rejected with ACCESS_DENIED (#81)
    let mut ws_spec = auth_ws(&ws_url, "mock_spec", "Spec").await;
    send_ws(
        &mut ws_spec,
        "JOIN_PRIVATE_ROOM",
        json!({ "roomCode": code, "isSpectator": true }),
    )
    .await;
    let err = recv_until(&mut ws_spec, "ERROR").await;
    assert_eq!(err["data"]["code"], "ACCESS_DENIED");

    // Player join succeeds and does NOT leak raw host UID (#76)
    let mut ws_b = auth_ws(&ws_url, "mock_guest", "Guest").await;
    send_ws(&mut ws_b, "JOIN_PRIVATE_ROOM", json!({ "roomCode": code })).await;
    let joined = recv_until(&mut ws_b, "ROOM_JOINED").await;
    assert_ne!(joined["data"]["hostId"], "mock_host");

    send_ws(&mut ws_a, "START_PRIVATE_GAME", json!({ "roomCode": code })).await;
    let state1 = recv_game_phase(&mut ws_a, "thinking").await;
    let room_id = state1["roomId"].as_str().unwrap().to_string();

    // Disconnect host & reconnect
    drop(ws_a);
    tokio::time::sleep(Duration::from_millis(150)).await;

    let mut ws_a2 = auth_ws(&ws_url, "mock_host", "Host").await;
    let restored = recv_game_phase(&mut ws_a2, "thinking").await;
    assert_eq!(restored["roomId"].as_str().unwrap(), room_id);

    // Force close cleans up room & room_codes (#81)
    mgr.force_close_room(&room_id).await.unwrap();
    tokio::time::sleep(Duration::from_millis(150)).await;
    assert_eq!(mgr.active_room_count().await, 0);
}

#[tokio::test]
async fn orphaned_lobby_times_out_when_bots_disabled() {
    let mut cfg = ServerConfig::from_env();
    cfg.allow_mock_auth = true;
    cfg.target_players = 2;
    cfg.enable_bot_players = false;
    cfg.lobby_timeout = Duration::from_millis(200);
    let (_http_url, ws_url, mgr, _db) = spawn_custom_server(cfg, HashSet::new()).await;

    let mut ws = auth_ws(&ws_url, "mock_lonely", "Lonely").await;
    send_ws(&mut ws, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws, "lobby").await;

    let err = recv_until(&mut ws, "ERROR").await;
    assert_eq!(err["data"]["code"], "LOBBY_TIMEOUT");

    tokio::time::sleep(Duration::from_millis(150)).await;
    assert_eq!(mgr.active_room_count().await, 0);
}

#[tokio::test]
async fn ws_hardening_origin_ip_cap_rate_limit_and_input_bounds() {
    let mut cfg = ServerConfig::from_env();
    cfg.allow_mock_auth = true;
    cfg.allowed_origins = vec!["https://bluffzone.duckdns.org".to_string()];
    cfg.max_conns_per_ip = 2;
    let (_http_url, ws_url, _mgr, _db) = spawn_custom_server(cfg, HashSet::new()).await;

    // Disallowed Origin rejected with 403
    let mut bad_req = ws_url.clone().into_client_request().unwrap();
    bad_req
        .headers_mut()
        .insert("Origin", HeaderValue::from_static("https://evil.example"));
    let err = connect_async(bad_req).await.unwrap_err();
    let tokio_tungstenite::tungstenite::Error::Http(resp) = err else {
        panic!("expected HTTP rejection for bad origin");
    };
    assert_eq!(resp.status(), 403);

    // Allowed Origin succeeds (conn 1 & 2)
    let mut good_req = ws_url.clone().into_client_request().unwrap();
    good_req.headers_mut().insert(
        "Origin",
        HeaderValue::from_static("https://bluffzone.duckdns.org"),
    );
    let (mut ws1, _) = connect_async(good_req).await.unwrap();
    let (ws2, _) = connect_async(&ws_url).await.unwrap();

    // 3rd concurrent connection from same IP exceeds max_conns_per_ip=2 -> 429
    let err3 = connect_async(&ws_url).await.unwrap_err();
    let tokio_tungstenite::tungstenite::Error::Http(resp3) = err3 else {
        panic!("expected HTTP 429 for per-IP connection cap");
    };
    assert_eq!(resp3.status(), 429);

    // Dropping ws2 frees a slot
    drop(ws2);
    tokio::time::sleep(Duration::from_millis(100)).await;
    let (_ws3, _) = connect_async(&ws_url).await.unwrap();

    // Input bounds & avatar validation on ws1
    send_ws(
        &mut ws1,
        "AUTH",
        json!({ "token": "mock_bound", "name": "B".repeat(50) }),
    )
    .await;
    let auth_ok = recv_until(&mut ws1, "AUTH_OK").await;
    assert_eq!(
        auth_ok["data"]["stats"]["name"]
            .as_str()
            .unwrap()
            .chars()
            .count(),
        32
    );

    send_ws(
        &mut ws1,
        "UPDATE_AVATAR",
        json!({ "avatar_url": "javascript:alert(1)" }),
    )
    .await;
    let err = recv_until(&mut ws1, "ERROR").await;
    assert_eq!(err["data"]["code"], "INVALID_MESSAGE");

    // Repeated invalid JSON triggers rate limit and disconnects abuser
    for _ in 0..6 {
        let _ = ws1.send(Message::Text("{not valid json".into())).await;
    }
    let mut saw_rate_limit = false;
    for _ in 0..10 {
        match tokio::time::timeout(Duration::from_secs(2), ws1.next()).await {
            Ok(Some(Ok(Message::Text(txt)))) => {
                if txt.contains("RATE_LIMITED") {
                    saw_rate_limit = true;
                }
            }
            Ok(Some(Ok(Message::Close(_)))) | Ok(None) | Ok(Some(Err(_))) => break,
            _ => break,
        }
    }
    assert!(saw_rate_limit);
}

#[tokio::test]
async fn avatar_upload_public_url_non_overwrite_and_rate_limit() {
    let mut cfg = ServerConfig::from_env();
    cfg.allow_mock_auth = true;
    cfg.public_base_url = Some("https://cdn.example.com".to_string());
    let (http_url, ws_url, _mgr, _db) = spawn_custom_server(cfg, HashSet::new()).await;

    let client = reqwest::Client::new();
    let boundary = "----veilboundary";
    let body = build_png_multipart(boundary);

    // Unauthenticated upload rejected
    let unauth = client
        .post(format!("{http_url}/api/user/avatar"))
        .header(
            "Content-Type",
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(body.clone())
        .send()
        .await
        .unwrap();
    assert_eq!(unauth.status(), 401);

    // Valid upload returns PUBLIC_BASE_URL-prefixed URL
    let resp1: Value = client
        .post(format!("{http_url}/api/user/avatar"))
        .bearer_auth("mock_av")
        .header(
            "Content-Type",
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(body.clone())
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let url1 = resp1["url"].as_str().unwrap().to_string();
    assert!(url1.starts_with("https://cdn.example.com/uploads/avatars/mock_av_"));

    // Second upload generates a distinct filename (non-overwrite)
    let resp2: Value = client
        .post(format!("{http_url}/api/user/avatar"))
        .bearer_auth("mock_av")
        .header(
            "Content-Type",
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(body.clone())
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let url2 = resp2["url"].as_str().unwrap().to_string();
    assert_ne!(url1, url2);

    // AUTH with Google photoURL must NOT overwrite custom /uploads/avatars/ URL (#84)
    let mut ws = connect_async(&ws_url).await.unwrap().0;
    send_ws(
        &mut ws,
        "AUTH",
        json!({
            "token": "mock_av",
            "name": "AvatarUser",
            "avatar_url": "https://lh3.googleusercontent.com/google-photo.jpg"
        }),
    )
    .await;
    let auth_ok = recv_until(&mut ws, "AUTH_OK").await;
    assert_eq!(auth_ok["data"]["stats"]["avatarUrl"], url2);

    // Exceeding 5 uploads/min returns 429
    for _ in 0..3 {
        let r = client
            .post(format!("{http_url}/api/user/avatar"))
            .bearer_auth("mock_av")
            .header(
                "Content-Type",
                format!("multipart/form-data; boundary={boundary}"),
            )
            .body(body.clone())
            .send()
            .await
            .unwrap();
        assert_eq!(r.status(), 200);
    }
    let limited = client
        .post(format!("{http_url}/api/user/avatar"))
        .bearer_auth("mock_av")
        .header(
            "Content-Type",
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(body)
        .send()
        .await
        .unwrap();
    assert_eq!(limited.status(), 429);
}

#[tokio::test]
async fn social_friends_search_leaderboard_and_fcm_persistence() {
    let (http_url, ws_url, _mgr, db) = spawn_test_server(true).await;

    let mut ws_a = auth_ws(&ws_url, "mock_alice", "Alice").await;
    let mut ws_b = auth_ws(&ws_url, "mock_bob", "Bob").await;

    // #112: UPDATE_FCM persists token
    send_ws(&mut ws_a, "UPDATE_FCM", json!({ "token": "fcm_tok_123" })).await;
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(
        db.get_fcm_token("mock_alice").await.unwrap().as_deref(),
        Some("fcm_tok_123")
    );

    // #105: GET /api/users/search?q= requires auth and excludes self
    let client = reqwest::Client::new();
    let unauth = client
        .get(format!("{http_url}/api/users/search?q=Bob"))
        .send()
        .await
        .unwrap();
    assert_eq!(unauth.status(), 401);

    let search: Value = client
        .get(format!("{http_url}/api/users/search?q=Bob"))
        .bearer_auth("mock_alice")
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let users = search["users"].as_array().unwrap();
    assert_eq!(users.len(), 1);
    assert_eq!(users[0]["userId"], "mock_bob");

    // #105: FRIEND_REQUEST pushes FRIEND_LIST to both Alice and online Bob
    send_ws(&mut ws_a, "FRIEND_REQUEST", json!("mock_bob")).await;
    let list_a = recv_until(&mut ws_a, "FRIEND_LIST").await;
    assert_eq!(list_a["data"][0]["direction"], "outgoing");
    let list_b = recv_until(&mut ws_b, "FRIEND_LIST").await;
    assert_eq!(list_b["data"][0]["direction"], "incoming");

    // Alice cannot self-accept
    send_ws(&mut ws_a, "FRIEND_ACCEPT", json!("mock_bob")).await;
    let err = recv_until(&mut ws_a, "ERROR").await;
    assert_eq!(err["data"]["code"], "INVALID_MESSAGE");

    // Bob declines -> both lists cleared
    send_ws(&mut ws_b, "FRIEND_DECLINE", json!("mock_alice")).await;
    let list_b2 = recv_until(&mut ws_b, "FRIEND_LIST").await;
    assert!(list_b2["data"].as_array().unwrap().is_empty());
    let list_a2 = recv_until(&mut ws_a, "FRIEND_LIST").await;
    assert!(list_a2["data"].as_array().unwrap().is_empty());

    // #106: GET /api/leaderboard returns {entries, myRank, myEntry}
    let lb: Value = client
        .get(format!("{http_url}/api/leaderboard"))
        .bearer_auth("mock_alice")
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(lb["entries"].as_array().unwrap().len() >= 2);
    assert!(lb["myRank"].as_i64().unwrap() >= 1);
    assert_eq!(lb["myEntry"]["userId"], "mock_alice");
}

#[tokio::test]
async fn chat_ugc_filter_report_block_and_delete_account() {
    let (_http_url, ws_url, _mgr, db) = spawn_test_server(true).await;

    let mut ws_a = auth_ws(&ws_url, "mock_ua", "Alice").await;
    let mut ws_b = auth_ws(&ws_url, "mock_ub", "Bob").await;

    send_ws(&mut ws_a, "JOIN_ROOM", Value::Null).await;
    recv_game_phase(&mut ws_a, "lobby").await;
    send_ws(&mut ws_b, "JOIN_ROOM", Value::Null).await;
    let state_b = recv_game_phase(&mut ws_b, "starting").await;

    // Alice's session_id from Bob's perspective
    let alice_sid = state_b["participants"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["id"].is_null())
        .unwrap()["sessionId"]
        .as_str()
        .unwrap()
        .to_string();

    // Profanity filtered & length bounded (#61)
    send_ws(
        &mut ws_a,
        "CHAT",
        json!({ "message": format!("what the shit {}", "x".repeat(250)) }),
    )
    .await;
    let _self_first = recv_until(&mut ws_a, "GAME_ACTION").await;
    let chat_evt = recv_until(&mut ws_b, "GAME_ACTION").await;
    let msg = chat_evt["data"]["data"]["message"].as_str().unwrap();
    assert!(msg.contains("***"));
    assert!(msg.chars().count() <= 200);

    // Bob reports & blocks Alice by sessionId
    send_ws(
        &mut ws_b,
        "REPORT_USER",
        json!({ "targetId": alice_sid, "reason": "abuse" }),
    )
    .await;
    send_ws(&mut ws_b, "BLOCK_USER", json!({ "targetId": alice_sid })).await;
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(
        db.get_blocked_users("mock_ub").await.unwrap(),
        vec!["mock_ua".to_string()]
    );

    // Subsequent chat from Alice is suppressed for Bob, while Bob still receives other events
    send_ws(&mut ws_a, "CHAT", json!({ "message": "hello after block" })).await;
    let self_echo = recv_until(&mut ws_a, "GAME_ACTION").await;
    assert_eq!(self_echo["data"]["data"]["message"], "hello after block");
    let blocked_recv = tokio::time::timeout(
        Duration::from_millis(200),
        recv_until(&mut ws_b, "GAME_ACTION"),
    )
    .await;
    assert!(blocked_recv.is_err());

    // Delete account
    send_ws(&mut ws_a, "DELETE_ACCOUNT", Value::Null).await;
    let del_err = recv_until(&mut ws_a, "ERROR").await;
    assert_eq!(del_err["data"]["code"], "ACCOUNT_DELETED");
    assert!(db.get_user_by_id("mock_ua").await.unwrap().is_none());
}

#[tokio::test]
async fn admin_endpoints_metrics_config_and_graceful_shutdown() {
    let mut cfg = ServerConfig::from_env();
    cfg.allow_mock_auth = true;
    cfg.feature_flags.enable_admin_dashboard = true;
    let mut admins = HashSet::new();
    admins.insert("mock_admin".to_string());
    let (http_url, ws_url, mgr, db) = spawn_custom_server(cfg, admins).await;

    let client = reqwest::Client::new();

    // #122: /api/admin/ping requires admin auth
    assert_eq!(
        client
            .get(format!("{http_url}/api/admin/ping"))
            .send()
            .await
            .unwrap()
            .status(),
        401
    );
    assert_eq!(
        client
            .get(format!("{http_url}/api/admin/ping"))
            .bearer_auth("mock_user")
            .send()
            .await
            .unwrap()
            .status(),
        403
    );
    assert_eq!(
        client
            .get(format!("{http_url}/api/admin/ping"))
            .bearer_auth("mock_admin")
            .send()
            .await
            .unwrap()
            .status(),
        200
    );

    // #117: /api/admin/stats emits BOTH alive_tasks and goroutines
    let stats: Value = client
        .get(format!("{http_url}/api/admin/stats"))
        .bearer_auth("mock_admin")
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(stats["alive_tasks"].is_u64());
    assert_eq!(stats["alive_tasks"], stats["goroutines"]);

    // #110: /api/config exposes expanded feature flags
    let flags: Value = client
        .get(format!("{http_url}/api/config"))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(flags.get("enablePrivateRooms").is_some());
    assert!(flags.get("enableInnerCircle").is_some());
    assert!(flags.get("enableGlobalRankings").is_some());
    assert!(flags.get("enableEliteDecks").is_some());

    // #86: Connected WS client closes cleanly on manager.shutdown()
    let mut ws = auth_ws(&ws_url, "mock_ws_shutdown", "Shut").await;

    // #117: /metrics Prometheus exposition
    let metrics_text = client
        .get(format!("{http_url}/metrics"))
        .send()
        .await
        .unwrap()
        .text()
        .await
        .unwrap();
    assert!(metrics_text.contains("veil_connected_clients 1"));
    assert!(metrics_text.contains("veil_active_rooms "));
    assert!(metrics_text.contains("veil_ws_messages_total "));
    assert!(metrics_text.contains("veil_uptime_seconds "));
    assert!(metrics_text.contains("veil_alive_tasks "));

    // Ban endpoint marks user banned in DB
    db.get_or_create_user("mock_to_ban", "BanTarget")
        .await
        .unwrap();
    let ban_resp = client
        .post(format!("{http_url}/api/admin/users/ban"))
        .bearer_auth("mock_admin")
        .json(&json!({ "userId": "mock_to_ban" }))
        .send()
        .await
        .unwrap();
    assert_eq!(ban_resp.status(), 200);
    assert!(
        db.get_user_by_id("mock_to_ban")
            .await
            .unwrap()
            .unwrap()
            .is_banned
    );

    let start = std::time::Instant::now();
    mgr.shutdown().await;
    assert!(start.elapsed() < Duration::from_secs(2));
    // Client stream terminates cleanly
    let next_msg = tokio::time::timeout(Duration::from_secs(1), ws.next()).await;
    assert!(next_msg.is_ok());
}
