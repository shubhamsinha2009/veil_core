use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicI64, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use chrono::{Datelike, TimeZone, Utc};
use rand::Rng;
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::{Mutex, RwLock, mpsc, watch};
use tracing::{error, info, warn};

use crate::{
    auth::{AuthError, AuthService},
    config::ServerConfig,
    db::{Database, DbError},
    game::{NoopVoiceRelay, VoiceRelay, default_player_name},
    protocol::{
        AuthMessage, BaseMessage, BlockUserMessage, CreatePrivateRoomMessage,
        JoinPrivateRoomMessage, ReportUserMessage, StartBotMatchMessage, UpdateAvatarMessage,
        UpdateNameMessage, envelope, envelope_empty, err_code, error_envelope, msg_type,
    },
};

use super::{
    actor::{RoomClient, RoomCommand, RoomHandle, spawn_room},
    session::RoomSettings,
};

const ROOM_CODE_CHARS: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const MAX_ACTIONS_PER_SEC: u32 = 10;
const MAX_PINGS_PER_SEC: u32 = 2;
const MAX_RATE_VIOLATIONS: u32 = 5;
const MAX_NAME_CHARS: usize = 32;
const MAX_ROOM_NAME_CHARS: usize = 40;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveRoomInfo {
    pub id: String,
    pub player_count: usize,
    pub phase: String,
    pub player_ids: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ManagerStatus {
    pub total_clients: usize,
    pub total_rooms: usize,
    pub player_room_count: usize,
    pub active_lobby_count: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_lobby_id: Option<String>,
    pub loop_lag: i64,
    pub uptime: i64,
}

#[derive(Clone)]
pub struct ClientHandle {
    pub conn_id: u64,
    pub tx: mpsc::Sender<String>,
    pub state: Arc<Mutex<ClientState>>,
}

pub struct ClientState {
    pub user_id: Option<String>,
    pub name: String,
    pub avatar_url: String,
    pub wins: i64,
    pub blocked_users: Vec<String>,
    pub current_room: Option<RoomHandle>,
    pub is_spectator: bool,
    pub last_sequence: i64,
    pub window_start: Instant,
    pub action_count: u32,
    pub ping_window_start: Instant,
    pub ping_count: u32,
    pub rate_violations: u32,
}

impl ClientState {
    fn new() -> Self {
        let now = Instant::now();
        Self {
            user_id: None,
            name: String::new(),
            avatar_url: String::new(),
            wins: 0,
            blocked_users: Vec::new(),
            current_room: None,
            is_spectator: false,
            last_sequence: 0,
            window_start: now,
            action_count: 0,
            ping_window_start: now,
            ping_count: 0,
            rate_violations: 0,
        }
    }

    fn check_rate_limit(&mut self) -> bool {
        let now = Instant::now();
        if now.duration_since(self.window_start) >= Duration::from_secs(1) {
            self.window_start = now;
            self.action_count = 0;
        }
        if self.action_count >= MAX_ACTIONS_PER_SEC {
            self.rate_violations += 1;
            return false;
        }
        self.action_count += 1;
        true
    }

    fn check_ping_rate_limit(&mut self) -> bool {
        let now = Instant::now();
        if now.duration_since(self.ping_window_start) >= Duration::from_secs(1) {
            self.ping_window_start = now;
            self.ping_count = 0;
        }
        if self.ping_count >= MAX_PINGS_PER_SEC {
            self.rate_violations += 1;
            return false;
        }
        self.ping_count += 1;
        true
    }
}

struct ActiveLobbyState {
    room: RoomHandle,
    count: usize,
    started_at: Instant,
}

#[derive(Clone)]
pub struct Manager {
    pub config: Arc<ServerConfig>,
    pub db: Database,
    pub auth: AuthService,
    voice_relay: Arc<dyn VoiceRelay>,

    clients: Arc<RwLock<HashMap<u64, ClientHandle>>>,
    rooms: Arc<RwLock<HashMap<String, RoomHandle>>>,
    room_codes: Arc<RwLock<HashMap<String, String>>>,
    player_rooms: Arc<RwLock<HashMap<String, RoomHandle>>>,
    active_lobby: Arc<Mutex<Option<ActiveLobbyState>>>,

    room_stop_tx: mpsc::Sender<String>,
    expired_tx: mpsc::Sender<String>,
    shutdown_tx: watch::Sender<bool>,
    next_conn_id: Arc<AtomicU64>,
    ws_messages_total: Arc<AtomicU64>,
    last_loop_ts: Arc<AtomicI64>,
    created_at: Instant,
}

impl Manager {
    pub fn new(config: Arc<ServerConfig>, db: Database, auth: AuthService) -> Self {
        let (room_stop_tx, room_stop_rx) = mpsc::channel(256);
        let (expired_tx, expired_rx) = mpsc::channel(1024);
        let (shutdown_tx, _shutdown_rx) = watch::channel(false);
        let voice_relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(config.turn.clone()));

        let mgr = Self {
            config,
            db,
            auth,
            voice_relay,
            clients: Arc::new(RwLock::new(HashMap::new())),
            rooms: Arc::new(RwLock::new(HashMap::new())),
            room_codes: Arc::new(RwLock::new(HashMap::new())),
            player_rooms: Arc::new(RwLock::new(HashMap::new())),
            active_lobby: Arc::new(Mutex::new(None)),
            room_stop_tx,
            expired_tx,
            shutdown_tx,
            next_conn_id: Arc::new(AtomicU64::new(1)),
            ws_messages_total: Arc::new(AtomicU64::new(0)),
            last_loop_ts: Arc::new(AtomicI64::new(Utc::now().timestamp())),
            created_at: Instant::now(),
        };

        mgr.spawn_workers(room_stop_rx, expired_rx);
        mgr
    }

    pub fn subscribe_shutdown(&self) -> watch::Receiver<bool> {
        self.shutdown_tx.subscribe()
    }

    pub fn ws_messages_total(&self) -> u64 {
        self.ws_messages_total.load(Ordering::Relaxed)
    }

    pub async fn connected_client_count(&self) -> usize {
        self.clients.read().await.len()
    }

    pub async fn active_room_count(&self) -> usize {
        self.rooms.read().await.len()
    }

    pub async fn is_client_authenticated(&self, client: &ClientHandle) -> bool {
        client.state.lock().await.user_id.is_some()
    }

    /// Evicts a deleted user from any active room, lobby count, and live WS sessions.
    pub async fn evict_deleted_user(&self, uid: &str) {
        let removed_room = self.player_rooms.write().await.remove(uid);
        if let Some(room) = removed_room {
            {
                let mut lobby = self.active_lobby.lock().await;
                if let Some(l) = lobby.as_mut()
                    && l.room.id == room.id
                {
                    l.count = l.count.saturating_sub(1);
                    if l.count == 0 {
                        *lobby = None;
                    }
                }
            }
            room.disconnect(uid.to_string(), 0).await;
        }

        let clients: Vec<ClientHandle> = self.clients.read().await.values().cloned().collect();
        for c in clients {
            let mut st = c.state.lock().await;
            if st.user_id.as_deref() == Some(uid) {
                if let Some(room) = st.current_room.take() {
                    let conn_id = c.conn_id;
                    drop(st);
                    room.disconnect(uid.to_string(), conn_id).await;
                } else {
                    drop(st);
                }
                self.send_error(
                    &c,
                    err_code::ACCOUNT_DELETED,
                    "Your account has been permanently deleted",
                );
            }
        }
    }

    fn spawn_workers(
        &self,
        mut room_stop_rx: mpsc::Receiver<String>,
        mut expired_rx: mpsc::Receiver<String>,
    ) {
        // 1. Room cleanup & session expiry listener
        let mgr_events = self.clone();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    Some(room_id) = room_stop_rx.recv() => {
                        mgr_events.rooms.write().await.remove(&room_id);
                        mgr_events.room_codes.write().await.retain(|_, rid| rid != &room_id);
                        let mut lobby = mgr_events.active_lobby.lock().await;
                        if lobby.as_ref().is_some_and(|l| l.room.id == room_id) {
                            *lobby = None;
                        }
                    }
                    Some(player_id) = expired_rx.recv() => {
                        mgr_events.player_rooms.write().await.remove(&player_id);
                    }
                    else => break,
                }
            }
        });

        // 2. 1s housekeeping (lobby timeout + empty room cleanup)
        let mgr_housekeeping = self.clone();
        tokio::spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_secs(1));
            loop {
                ticker.tick().await;
                mgr_housekeeping
                    .last_loop_ts
                    .store(Utc::now().timestamp(), Ordering::Relaxed);
                mgr_housekeeping.check_lobby_timeout().await;
                mgr_housekeeping.cleanup_empty_rooms().await;
            }
        });

        // 3. Daily UTC midnight challenge reset
        let db_daily = self.db.clone();
        tokio::spawn(async move {
            loop {
                let now = Utc::now();
                let tomorrow = now.date_naive().succ_opt().unwrap_or(now.date_naive());
                let next_midnight = Utc
                    .with_ymd_and_hms(tomorrow.year(), tomorrow.month(), tomorrow.day(), 0, 0, 0)
                    .single()
                    .unwrap_or(now + chrono::Duration::hours(24));
                let wait = (next_midnight - now)
                    .to_std()
                    .unwrap_or(Duration::from_secs(3600));
                tokio::time::sleep(wait).await;
                if let Err(e) = db_daily.reset_daily_progress().await {
                    error!("Failed to reset daily challenges: {}", e);
                } else {
                    info!("Daily challenges reset at UTC midnight");
                }
            }
        });
    }

    pub async fn register_client(&self, tx: mpsc::Sender<String>) -> ClientHandle {
        let conn_id = self.next_conn_id.fetch_add(1, Ordering::Relaxed);
        let handle = ClientHandle {
            conn_id,
            tx,
            state: Arc::new(Mutex::new(ClientState::new())),
        };
        self.clients.write().await.insert(conn_id, handle.clone());
        handle
    }

    pub async fn unregister_client(&self, handle: &ClientHandle) {
        self.clients.write().await.remove(&handle.conn_id);

        let (user_id, current_room) = {
            let mut st = handle.state.lock().await;
            (st.user_id.clone(), st.current_room.take())
        };

        if let Some(room) = current_room {
            {
                let mut lobby = self.active_lobby.lock().await;
                if let Some(l) = lobby.as_mut()
                    && l.room.id == room.id
                {
                    l.count = l.count.saturating_sub(1);
                    if l.count == 0 {
                        *lobby = None;
                    }
                }
            }
            if let Some(uid) = user_id {
                room.disconnect(uid, handle.conn_id).await;
            }
        }
    }

    pub async fn handle_raw_message(&self, client: &ClientHandle, raw: &str) -> bool {
        self.ws_messages_total.fetch_add(1, Ordering::Relaxed);

        let Ok(base) = serde_json::from_str::<BaseMessage>(raw) else {
            let exceeded = {
                let mut st = client.state.lock().await;
                let _ = st.check_rate_limit();
                st.rate_violations += 1;
                st.rate_violations >= MAX_RATE_VIOLATIONS
            };
            self.send_error(client, err_code::INVALID_MSG, "Invalid JSON payload");
            if exceeded {
                self.send_error(client, err_code::RATE_LIMITED, "Too many invalid messages");
                return false;
            }
            return true;
        };

        // Sequence & rate limit check
        {
            let mut st = client.state.lock().await;
            if let Some(seq) = base.seq
                && seq > 0
            {
                if seq <= st.last_sequence {
                    return true;
                }
                st.last_sequence = seq;
            }
            if base.msg_type == msg_type::PING {
                if !st.check_ping_rate_limit() {
                    let exceeded = st.rate_violations >= MAX_RATE_VIOLATIONS;
                    drop(st);
                    self.send_error(client, err_code::RATE_LIMITED, "Too many pings");
                    return !exceeded;
                }
            } else if !st.check_rate_limit() {
                let exceeded = st.rate_violations >= MAX_RATE_VIOLATIONS;
                drop(st);
                self.send_error(client, err_code::RATE_LIMITED, "Too many actions");
                return !exceeded;
            }
        }

        // Unauthenticated clients may only send AUTH or PING (#38 fix)
        let (authed_uid, current_room) = {
            let st = client.state.lock().await;
            (st.user_id.clone(), st.current_room.clone())
        };

        if base.msg_type == msg_type::PING {
            let _ = client.tx.try_send(envelope_empty(msg_type::PONG));
            return true;
        }

        if base.msg_type == msg_type::AUTH {
            let Ok(auth_msg) =
                serde_json::from_value::<AuthMessage>(base.data.unwrap_or(Value::Null))
            else {
                self.send_error(client, err_code::AUTH_FAILED, "Invalid auth payload");
                return true;
            };
            self.handle_auth(client, auth_msg).await;
            return true;
        }

        let Some(uid) = authed_uid else {
            self.send_error(client, err_code::ACCESS_DENIED, "Authentication required");
            return true;
        };

        match base.msg_type.as_str() {
            msg_type::UPDATE_NAME => {
                if let Ok(payload) =
                    serde_json::from_value::<UpdateNameMessage>(base.data.unwrap_or(Value::Null))
                {
                    let bounded = truncate_chars(payload.name.trim(), MAX_NAME_CHARS);
                    if bounded.is_empty() {
                        self.send_error(client, err_code::INVALID_MSG, "Name cannot be empty");
                        return true;
                    }
                    if self
                        .db
                        .update_profile(&uid, Some(&bounded), None)
                        .await
                        .is_ok()
                    {
                        client.state.lock().await.name = bounded;
                        self.send_auth_ok_refresh(client, &uid).await;
                    }
                }
            }
            msg_type::UPDATE_AVATAR => {
                if let Ok(payload) =
                    serde_json::from_value::<UpdateAvatarMessage>(base.data.unwrap_or(Value::Null))
                {
                    let trimmed = payload.avatar_url.trim();
                    if !is_valid_avatar_url(trimmed) {
                        self.send_error(client, err_code::INVALID_MSG, "Invalid avatar URL");
                        return true;
                    }
                    if self
                        .db
                        .update_profile(&uid, None, Some(trimmed))
                        .await
                        .is_ok()
                    {
                        client.state.lock().await.avatar_url = trimmed.to_string();
                        self.send_auth_ok_refresh(client, &uid).await;
                    }
                }
            }
            msg_type::REFILL_COINS => match self.db.refill_coins(&uid).await {
                Ok(u) => self.send_auth_ok(client, &u).await,
                Err(_) => self.send_error(
                    client,
                    err_code::REFILL_DENIED,
                    "You have enough coins or error occurred",
                ),
            },
            msg_type::LEADERBOARD_GET => {
                if let Ok(lb) = self.db.get_leaderboard(50).await {
                    let _ = client.tx.try_send(envelope(msg_type::LEADERBOARD_DATA, lb));
                }
                let my_rank = self.db.get_user_rank(&uid).await.ok().flatten();
                let my_entry = self
                    .db
                    .get_user_by_id(&uid)
                    .await
                    .ok()
                    .flatten()
                    .map(|u| u.to_stats_dto());
                let _ = client.tx.try_send(envelope(
                    msg_type::LEADERBOARD_MY_RANK,
                    json!({ "myRank": my_rank, "myEntry": my_entry }),
                ));
            }
            msg_type::FRIEND_REQUEST => {
                if let Some(target) = base.data.as_ref().and_then(Value::as_str) {
                    let target = target.trim();
                    match self.db.add_friend_request(&uid, target).await {
                        Ok(()) => {
                            self.send_friend_list(client, &uid).await;
                            self.push_friend_list_to_user(target).await;
                        }
                        Err(e) => {
                            self.send_error(client, err_code::INVALID_MSG, &e.to_string());
                        }
                    }
                }
            }
            msg_type::FRIEND_ACCEPT => {
                if let Some(target) = base.data.as_ref().and_then(Value::as_str) {
                    let target = target.trim();
                    match self.db.accept_friend_request(&uid, target).await {
                        Ok(()) => {
                            self.send_friend_list(client, &uid).await;
                            self.push_friend_list_to_user(target).await;
                        }
                        Err(e) => {
                            self.send_error(client, err_code::INVALID_MSG, &e.to_string());
                        }
                    }
                }
            }
            msg_type::FRIEND_DECLINE => {
                if let Some(target) = base.data.as_ref().and_then(Value::as_str) {
                    let target = target.trim();
                    if self.db.decline_friend_request(&uid, target).await.is_ok() {
                        self.send_friend_list(client, &uid).await;
                        self.push_friend_list_to_user(target).await;
                    }
                }
            }
            msg_type::FRIEND_REMOVE => {
                if let Some(target) = base.data.as_ref().and_then(Value::as_str) {
                    let target = target.trim();
                    if self.db.remove_friend(&uid, target).await.is_ok() {
                        self.send_friend_list(client, &uid).await;
                        self.push_friend_list_to_user(target).await;
                    }
                }
            }
            msg_type::FRIEND_LIST => {
                self.send_friend_list(client, &uid).await;
            }
            msg_type::MATCH_HISTORY_GET => {
                if let Ok(hist) = self.db.get_match_history(&uid, 20).await {
                    let _ = client
                        .tx
                        .try_send(envelope(msg_type::MATCH_HISTORY_DATA, hist));
                }
            }
            msg_type::CHALLENGES_GET => {
                if !self.config.feature_flags.enable_daily_challenges {
                    self.send_error(
                        client,
                        err_code::FEATURE_OFF,
                        "Daily Challenges are currently disabled",
                    );
                    return true;
                }
                match self.db.get_daily_challenges(&uid).await {
                    Ok(list) => {
                        let _ = client
                            .tx
                            .try_send(envelope(msg_type::CHALLENGES_DATA, list));
                    }
                    Err(e) => {
                        warn!("Failed getting challenges for {}: {}", uid, e);
                        self.send_error(
                            client,
                            err_code::CHALLENGE_ERR,
                            "Failed to retrieve daily challenges",
                        );
                    }
                }
            }
            msg_type::CHALLENGE_CLAIM => {
                let Some(challenge_id) = base.data.as_ref().and_then(Value::as_str) else {
                    return true;
                };
                match self.db.claim_challenge_reward(&uid, challenge_id).await {
                    Ok(reward) => {
                        let _ = client.tx.try_send(envelope(
                            msg_type::CHALLENGE_CLAIM_OK,
                            json!({ "challengeId": challenge_id, "reward": reward }),
                        ));
                        self.send_auth_ok_refresh(client, &uid).await;
                        if let Ok(list) = self.db.get_daily_challenges(&uid).await {
                            let _ = client
                                .tx
                                .try_send(envelope(msg_type::CHALLENGES_DATA, list));
                        }
                    }
                    Err(e) => {
                        self.send_error(client, err_code::CLAIM_ERR, &e.to_string());
                    }
                }
            }
            msg_type::JOIN_ROOM => {
                self.handle_join_public(client, &uid, current_room).await;
            }
            msg_type::START_BOT_MATCH => {
                let payload = base
                    .data
                    .and_then(|d| serde_json::from_value::<StartBotMatchMessage>(d).ok())
                    .unwrap_or_default();
                self.start_bot_match(client, &uid, payload).await;
            }
            msg_type::CANCEL_MATCHMAKING => {
                if let Some(room) = current_room {
                    let is_active_lobby = {
                        let mut lobby = self.active_lobby.lock().await;
                        if let Some(l) = lobby.as_mut()
                            && l.room.id == room.id
                        {
                            l.count = l.count.saturating_sub(1);
                            if l.count == 0 {
                                *lobby = None;
                            }
                            true
                        } else {
                            false
                        }
                    };
                    if is_active_lobby {
                        room.disconnect(uid.clone(), client.conn_id).await;
                        client.state.lock().await.current_room = None;
                        self.player_rooms.write().await.remove(&uid);
                    }
                }
            }
            msg_type::CREATE_PRIVATE_ROOM => {
                if let Ok(payload) = serde_json::from_value::<CreatePrivateRoomMessage>(
                    base.data.unwrap_or(Value::Null),
                ) {
                    self.create_private_room(client, &uid, payload).await;
                }
            }
            msg_type::JOIN_PRIVATE_ROOM => {
                if let Ok(payload) = serde_json::from_value::<JoinPrivateRoomMessage>(
                    base.data.unwrap_or(Value::Null),
                ) {
                    self.join_private_room(client, &uid, payload).await;
                }
            }
            msg_type::LEAVE_ROOM => {
                if let Some(room) = current_room {
                    {
                        let mut lobby = self.active_lobby.lock().await;
                        if let Some(l) = lobby.as_mut()
                            && l.room.id == room.id
                        {
                            l.count = l.count.saturating_sub(1);
                            if l.count == 0 {
                                *lobby = None;
                            }
                        }
                    }
                    room.send_action(uid.clone(), base).await;
                    client.state.lock().await.current_room = None;
                    self.player_rooms.write().await.remove(&uid);
                }
            }
            msg_type::DELETE_ACCOUNT => {
                if let Err(e) = self.db.delete_user(&uid).await {
                    warn!("Delete account failed for {}: {}", uid, e);
                    self.send_error(
                        client,
                        err_code::DELETE_FAILED,
                        "Could not delete account data",
                    );
                    return true;
                }
                self.send_error(
                    client,
                    err_code::ACCOUNT_DELETED,
                    "Your account has been permanently deleted",
                );
                if let Some(room) = current_room {
                    room.disconnect(uid.clone(), client.conn_id).await;
                }
                client.state.lock().await.current_room = None;
                self.player_rooms.write().await.remove(&uid);
            }
            msg_type::REPORT_USER => {
                let Ok(payload) =
                    serde_json::from_value::<ReportUserMessage>(base.data.unwrap_or(Value::Null))
                else {
                    self.send_error(client, err_code::INVALID_MSG, "Invalid report payload");
                    return true;
                };
                let mut target_uid = payload.target_id.trim().to_string();
                let mut room_id = payload.room_id.trim().to_string();
                if let Some(room) = &current_room {
                    if room_id.is_empty() {
                        room_id = room.id.clone();
                    }
                    if let Some(resolved) = room.resolve_target(target_uid.clone()).await {
                        target_uid = resolved;
                    }
                }
                if let Err(e) = self
                    .db
                    .report_user(&uid, &target_uid, &payload.reason, &room_id)
                    .await
                {
                    warn!("Failed to record user report: {}", e);
                }
            }
            msg_type::BLOCK_USER => {
                let Ok(payload) =
                    serde_json::from_value::<BlockUserMessage>(base.data.unwrap_or(Value::Null))
                else {
                    self.send_error(client, err_code::INVALID_MSG, "Invalid block payload");
                    return true;
                };
                let mut target_uid = payload.target_id.trim().to_string();
                if let Some(room) = &current_room
                    && let Some(resolved) = room.resolve_target(target_uid.clone()).await
                {
                    target_uid = resolved;
                }
                if target_uid.is_empty() || target_uid == uid {
                    return true;
                }
                if let Err(e) = self.db.block_user(&uid, &target_uid).await {
                    warn!("Failed to record user block: {}", e);
                    return true;
                }
                {
                    let mut st = client.state.lock().await;
                    if !st.blocked_users.iter().any(|b| b == &target_uid) {
                        st.blocked_users.push(target_uid.clone());
                    }
                }
                if let Some(room) = &current_room {
                    room.update_block(uid, target_uid).await;
                }
            }
            msg_type::UPDATE_FCM => {
                if let Some(data) = base.data.as_ref() {
                    let token = data
                        .as_str()
                        .or_else(|| data.get("token").and_then(Value::as_str))
                        .or_else(|| data.get("fcmToken").and_then(Value::as_str))
                        .map(str::trim)
                        .unwrap_or("");
                    if !token.is_empty()
                        && let Err(e) = self.db.update_fcm_token(&uid, token).await
                    {
                        warn!("Failed to update FCM token for {}: {}", uid, e);
                    }
                }
            }
            _ => {
                if let Some(room) = current_room {
                    room.send_action(uid, base).await;
                } else {
                    self.send_error(client, err_code::NO_ROOM, "You must join a room first");
                }
            }
        }
        true
    }

    async fn handle_auth(&self, client: &ClientHandle, payload: AuthMessage) {
        let verified = match self.auth.verify_token(&payload.token).await {
            Ok(v) => v,
            Err(AuthError::Timeout) => {
                self.send_error(
                    client,
                    err_code::AUTH_TIMEOUT,
                    "Authentication service temporarily unavailable",
                );
                return;
            }
            Err(_) => {
                self.send_error(client, err_code::AUTH_FAILED, "Authentication failed");
                return;
            }
        };

        let raw_name = if !payload.name.trim().is_empty() {
            payload.name.trim().to_string()
        } else {
            verified.name.unwrap_or_else(|| "Player".to_string())
        };
        let name = truncate_chars(&raw_name, MAX_NAME_CHARS);

        let raw_avatar = if !payload.avatar_url.trim().is_empty() {
            payload.avatar_url.trim().to_string()
        } else {
            verified.picture.unwrap_or_default()
        };

        let mut user = match self.db.get_or_create_user(&verified.uid, &name).await {
            Ok(u) => u,
            Err(DbError::UserBanned) => {
                self.send_error(
                    client,
                    err_code::USER_BANNED,
                    "Your account has been banned.",
                );
                return;
            }
            Err(e) => {
                warn!("DB error during auth for {}: {}", verified.uid, e);
                self.send_error(client, err_code::AUTH_FAILED, "Authentication failed");
                return;
            }
        };

        // #84 fix: Do not overwrite an existing custom /uploads/avatars/ URL with Google photoURL.
        // #83 fix: Only accept valid https:// or /uploads/avatars/ URLs.
        let has_custom_upload = user.avatar_url.contains("/uploads/avatars/");
        if !raw_avatar.is_empty()
            && is_valid_avatar_url(&raw_avatar)
            && !has_custom_upload
            && raw_avatar != user.avatar_url
        {
            let _ = self
                .db
                .update_profile(&user.id, None, Some(&raw_avatar))
                .await;
            user.avatar_url = raw_avatar;
        }

        // #112 fix: Persist FCM token provided during AUTH.
        if !payload.fcm_token.trim().is_empty() {
            let _ = self
                .db
                .update_fcm_token(&user.id, payload.fcm_token.trim())
                .await;
        }

        let blocked_users = self
            .db
            .get_blocked_users(&user.id)
            .await
            .unwrap_or_default();

        {
            let mut st = client.state.lock().await;
            st.user_id = Some(user.id.clone());
            st.name = user.name.clone();
            st.avatar_url = user.avatar_url.clone();
            st.wins = user.wins;
            st.blocked_users = blocked_users;
        }

        self.send_auth_ok(client, &user).await;

        // Auto-restore active session if player was disconnected
        if let Some(room) = self.player_rooms.read().await.get(&user.id).cloned() {
            info!(
                "AUTH: Auto-restoring session for {} in {}",
                user.id, room.id
            );
            let rc = {
                let mut st = client.state.lock().await;
                st.current_room = Some(room.clone());
                RoomClient {
                    conn_id: client.conn_id,
                    user_id: user.id.clone(),
                    name: st.name.clone(),
                    avatar_url: st.avatar_url.clone(),
                    wins: st.wins,
                    is_spectator: false,
                    blocked_users: st.blocked_users.clone(),
                    tx: client.tx.clone(),
                }
            };
            if room.join(rc).await.is_err() {
                client.state.lock().await.current_room = None;
                self.player_rooms.write().await.remove(&user.id);
            }
        }
    }

    async fn is_in_live_room(&self, room: &RoomHandle, uid: &str) -> bool {
        room.get_info()
            .await
            .is_some_and(|info| info.player_ids.iter().any(|id| id == uid))
    }

    async fn handle_join_public(
        &self,
        client: &ClientHandle,
        uid: &str,
        current_room: Option<RoomHandle>,
    ) {
        if let Some(room) = current_room {
            if self.is_in_live_room(&room, uid).await {
                room.force_broadcast().await;
                return;
            }
            client.state.lock().await.current_room = None;
        }

        if let Some(room) = self.player_rooms.read().await.get(uid).cloned() {
            let rc = {
                let mut st = client.state.lock().await;
                st.current_room = Some(room.clone());
                st.is_spectator = false;
                RoomClient {
                    conn_id: client.conn_id,
                    user_id: uid.to_string(),
                    name: st.name.clone(),
                    avatar_url: st.avatar_url.clone(),
                    wins: st.wins,
                    is_spectator: false,
                    blocked_users: st.blocked_users.clone(),
                    tx: client.tx.clone(),
                }
            };
            if room.join(rc).await.is_ok() {
                return;
            }
            client.state.lock().await.current_room = None;
            self.player_rooms.write().await.remove(uid);
        }

        // Pre-check coins before reserving a lobby slot
        let Ok(user) = self.db.get_or_create_user(uid, "").await else {
            self.send_error(
                client,
                err_code::LOW_BALANCE,
                "You need 100 coins to play online",
            );
            return;
        };
        if user.coins < self.config.default_boot_amount {
            self.send_error(
                client,
                err_code::LOW_BALANCE,
                "You need 100 coins to play online",
            );
            return;
        }
        client.state.lock().await.wins = user.wins;

        let target = self.config.target_players;
        let room = {
            let mut lobby = self.active_lobby.lock().await;
            let need_new = match lobby.as_ref() {
                None => true,
                Some(l) if l.count >= target => true,
                Some(l) => match l.room.get_info().await {
                    Some(info) => info.phase != "lobby",
                    None => true,
                },
            };

            if need_new {
                let room_id = format!("match_{}", Utc::now().timestamp_nanos_opt().unwrap_or(0));
                let settings = RoomSettings::public_lobby(target, self.config.default_boot_amount);
                let new_room = spawn_room(
                    room_id.clone(),
                    settings,
                    self.config.clone(),
                    self.db.clone(),
                    self.voice_relay.clone(),
                    self.room_stop_tx.clone(),
                    self.expired_tx.clone(),
                );
                self.rooms.write().await.insert(room_id, new_room.clone());
                *lobby = Some(ActiveLobbyState {
                    room: new_room,
                    count: 0,
                    started_at: Instant::now(),
                });
            }

            let Some(l) = lobby.as_mut() else {
                self.send_error(client, err_code::GAME_ERROR, "Failed to allocate lobby");
                return;
            };
            l.count += 1;
            let assigned = l.room.clone();
            if l.count >= target {
                *lobby = None;
            }
            assigned
        };

        let rc = {
            let mut st = client.state.lock().await;
            st.current_room = Some(room.clone());
            st.is_spectator = false;
            RoomClient {
                conn_id: client.conn_id,
                user_id: uid.to_string(),
                name: default_player_name(uid, &st.name),
                avatar_url: st.avatar_url.clone(),
                wins: st.wins,
                is_spectator: false,
                blocked_users: st.blocked_users.clone(),
                tx: client.tx.clone(),
            }
        };

        self.player_rooms
            .write()
            .await
            .insert(uid.to_string(), room.clone());
        if let Err(e) = room.join(rc).await {
            client.state.lock().await.current_room = None;
            self.player_rooms.write().await.remove(uid);
            {
                let mut lobby = self.active_lobby.lock().await;
                if let Some(l) = lobby.as_mut()
                    && l.room.id == room.id
                {
                    l.count = l.count.saturating_sub(1);
                    if l.count == 0 {
                        *lobby = None;
                    }
                }
            }
            self.send_error(client, err_code::GAME_ERROR, &e);
        }
    }

    async fn start_bot_match(&self, client: &ClientHandle, uid: &str, data: StartBotMatchMessage) {
        let prev_room = client.state.lock().await.current_room.clone();
        if let Some(prev) = prev_room {
            if self.is_in_live_room(&prev, uid).await {
                self.send_error(
                    client,
                    err_code::ALREADY_IN_ROOM,
                    "You are already in an active match",
                );
                return;
            }
            client.state.lock().await.current_room = None;
            self.player_rooms.write().await.remove(uid);
        }

        let max_players = data.player_count.clamp(2, 10);
        let thinking_time_s = data.thinking_time_s.clamp(1, 60);
        let code = self.generate_room_code().await;
        let room_id = format!("bot_{code}_{}", Utc::now().timestamp());
        let mut settings = RoomSettings::bot_match(uid.to_string(), max_players, thinking_time_s);
        settings.code = code.clone();

        let room = spawn_room(
            room_id.clone(),
            settings,
            self.config.clone(),
            self.db.clone(),
            self.voice_relay.clone(),
            self.room_stop_tx.clone(),
            self.expired_tx.clone(),
        );
        self.rooms
            .write()
            .await
            .insert(room_id.clone(), room.clone());
        self.room_codes.write().await.insert(code, room_id);

        let rc = {
            let mut st = client.state.lock().await;
            st.current_room = Some(room.clone());
            st.is_spectator = false;
            RoomClient {
                conn_id: client.conn_id,
                user_id: uid.to_string(),
                name: default_player_name(uid, &st.name),
                avatar_url: st.avatar_url.clone(),
                wins: st.wins,
                is_spectator: false,
                blocked_users: st.blocked_users.clone(),
                tx: client.tx.clone(),
            }
        };
        self.player_rooms
            .write()
            .await
            .insert(uid.to_string(), room.clone());
        let _ = room.join(rc).await;
        let _ = room.tx.send(RoomCommand::FillBotsAndStart).await;
    }

    async fn create_private_room(
        &self,
        client: &ClientHandle,
        uid: &str,
        data: CreatePrivateRoomMessage,
    ) {
        let existing = client.state.lock().await.current_room.clone();
        if let Some(room) = existing {
            if self.is_in_live_room(&room, uid).await {
                self.send_error(
                    client,
                    err_code::ALREADY_IN_ROOM,
                    "You are already in a room",
                );
                return;
            }
            client.state.lock().await.current_room = None;
        }

        // #38 fix: Validate bootAmount & maxPlayers bounds
        if !data.boot_amount.is_finite() || data.boot_amount < 0.0 {
            self.send_error(
                client,
                err_code::INVALID_MSG,
                "bootAmount must be non-negative",
            );
            return;
        }
        let boot = data.boot_amount.round() as i64;
        let max_players = data.max_players.clamp(2, 10);
        let room_name = {
            let bounded = truncate_chars(data.room_name.trim(), MAX_ROOM_NAME_CHARS);
            if bounded.is_empty() {
                "Private Room".to_string()
            } else {
                bounded
            }
        };

        if boot > 0 {
            match self.db.get_or_create_user(uid, "").await {
                Ok(u) if u.coins >= boot => {
                    client.state.lock().await.wins = u.wins;
                }
                _ => {
                    self.send_error(
                        client,
                        err_code::LOW_BALANCE,
                        "Insufficient coins for room boot amount",
                    );
                    return;
                }
            }
        }

        let code = self.generate_room_code().await;
        let room_id = format!("private_{code}_{}", Utc::now().timestamp_millis());
        let settings = RoomSettings {
            name: room_name.clone(),
            code: code.clone(),
            password: data.password,
            is_private: true,
            is_bot_match: false,
            host_id: uid.to_string(),
            max_players,
            boot_amount: boot,
            voice_chat: data.voice_chat,
            spectator_mode: data.spectator_mode,
            turn_timeout_secs: None,
        };

        let room = spawn_room(
            room_id.clone(),
            settings,
            self.config.clone(),
            self.db.clone(),
            self.voice_relay.clone(),
            self.room_stop_tx.clone(),
            self.expired_tx.clone(),
        );
        self.rooms
            .write()
            .await
            .insert(room_id.clone(), room.clone());
        self.room_codes
            .write()
            .await
            .insert(code.clone(), room_id.clone());

        let created_at = Utc::now().timestamp();
        let _ = client.tx.try_send(envelope(
            msg_type::ROOM_CREATED,
            json!({
                "roomCode": code,
                "roomId": room_id,
                "roomName": room_name,
                "hostId": uid,
                "createdAt": created_at,
            }),
        ));

        let rc = {
            let mut st = client.state.lock().await;
            st.current_room = Some(room.clone());
            st.is_spectator = false;
            RoomClient {
                conn_id: client.conn_id,
                user_id: uid.to_string(),
                name: default_player_name(uid, &st.name),
                avatar_url: st.avatar_url.clone(),
                wins: st.wins,
                is_spectator: false,
                blocked_users: st.blocked_users.clone(),
                tx: client.tx.clone(),
            }
        };
        self.player_rooms
            .write()
            .await
            .insert(uid.to_string(), room.clone());
        if let Err(e) = room.join(rc).await {
            client.state.lock().await.current_room = None;
            self.player_rooms.write().await.remove(uid);
            self.rooms.write().await.remove(&room_id);
            self.room_codes.write().await.remove(&code);
            room.stop().await;
            self.send_error(client, err_code::GAME_ERROR, &e);
        }
    }

    async fn join_private_room(
        &self,
        client: &ClientHandle,
        uid: &str,
        data: JoinPrivateRoomMessage,
    ) {
        let existing = client.state.lock().await.current_room.clone();
        if let Some(room) = existing {
            if self.is_in_live_room(&room, uid).await {
                self.send_error(
                    client,
                    err_code::ALREADY_IN_ROOM,
                    "You are already in a room",
                );
                return;
            }
            client.state.lock().await.current_room = None;
        }

        let room_id = self
            .room_codes
            .read()
            .await
            .get(data.room_code.trim())
            .cloned();
        let Some(room) = (match room_id {
            Some(rid) => self.rooms.read().await.get(&rid).cloned(),
            None => None,
        }) else {
            self.send_error(client, err_code::ROOM_NOT_FOUND, "Room not found");
            return;
        };

        if !room.check_password(data.password).await {
            self.send_error(client, err_code::INVALID_PASS, "Incorrect password");
            return;
        }

        let Some(info) = room.get_info().await else {
            self.send_error(client, err_code::ROOM_NOT_FOUND, "Room not found");
            return;
        };

        if data.is_spectator && !info.spectator_mode {
            self.send_error(
                client,
                err_code::ACCESS_DENIED,
                "Spectators are not allowed in this room",
            );
            return;
        }

        if !data.is_spectator && info.player_count >= info.max_players {
            self.send_error(client, err_code::ROOM_FULL, "Room is full");
            return;
        }

        // #38 fix: Check coin balance on join too
        if !data.is_spectator && info.boot_amount > 0 {
            match self.db.get_or_create_user(uid, "").await {
                Ok(u) if u.coins >= info.boot_amount => {
                    client.state.lock().await.wins = u.wins;
                }
                _ => {
                    self.send_error(
                        client,
                        err_code::LOW_BALANCE,
                        "Insufficient coins to join this room",
                    );
                    return;
                }
            }
        }

        let rc = {
            let mut st = client.state.lock().await;
            st.current_room = Some(room.clone());
            st.is_spectator = data.is_spectator;
            RoomClient {
                conn_id: client.conn_id,
                user_id: uid.to_string(),
                name: default_player_name(uid, &st.name),
                avatar_url: st.avatar_url.clone(),
                wins: st.wins,
                is_spectator: data.is_spectator,
                blocked_users: st.blocked_users.clone(),
                tx: client.tx.clone(),
            }
        };

        self.player_rooms
            .write()
            .await
            .insert(uid.to_string(), room.clone());

        if let Err(e) = room.join(rc).await {
            client.state.lock().await.current_room = None;
            self.player_rooms.write().await.remove(uid);
            let code = if e.to_lowercase().contains("full") {
                err_code::ROOM_FULL
            } else {
                err_code::ACCESS_DENIED
            };
            self.send_error(client, code, &e);
            return;
        }

        let translated_host = if info.host_id == uid {
            uid.to_string()
        } else {
            info.host_session_id
        };

        let _ = client.tx.try_send(envelope(
            msg_type::ROOM_JOINED,
            json!({
                "roomCode": info.room_code,
                "roomName": info.room_name,
                "hostId": translated_host,
                "createdAt": info.created_at,
            }),
        ));
    }

    async fn generate_room_code(&self) -> String {
        loop {
            let code: String = {
                let mut rng = rand::rng();
                (0..6)
                    .map(|_| {
                        let idx = rng.random_range(0..ROOM_CODE_CHARS.len());
                        ROOM_CODE_CHARS[idx] as char
                    })
                    .collect()
            };
            if !self.room_codes.read().await.contains_key(&code) {
                return code;
            }
        }
    }

    async fn check_lobby_timeout(&self) {
        let mut lobby = self.active_lobby.lock().await;
        let Some(l) = lobby.as_ref() else {
            return;
        };
        if l.count >= self.config.target_players {
            *lobby = None;
            return;
        }
        if l.started_at.elapsed() > self.config.lobby_timeout {
            if self.config.enable_bot_players {
                let _ = l.room.tx.send(RoomCommand::FillBotsAndStart).await;
            } else {
                let _ = l.room.tx.send(RoomCommand::LobbyTimeout).await;
            }
            *lobby = None;
        }
    }

    async fn cleanup_empty_rooms(&self) {
        let active_id = self
            .active_lobby
            .lock()
            .await
            .as_ref()
            .map(|l| l.room.id.clone());

        let snapshot: Vec<(String, RoomHandle)> = self
            .rooms
            .read()
            .await
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();

        for (key, room) in snapshot {
            if active_id.as_deref() == Some(room.id.as_str()) {
                continue;
            }
            if let Some(info) = room.get_info().await
                && info.client_count == 0
                && info.phase == "lobby"
            {
                room.stop().await;
                self.rooms.write().await.remove(&key);
                self.room_codes
                    .write()
                    .await
                    .retain(|_, rid| rid != &room.id);
            }
        }
    }

    async fn send_auth_ok_refresh(&self, client: &ClientHandle, uid: &str) {
        if let Ok(u) = self.db.get_or_create_user(uid, "").await {
            self.send_auth_ok(client, &u).await;
        }
    }

    async fn send_auth_ok(&self, client: &ClientHandle, user: &crate::db::UserRecord) {
        let payload = json!({
            "playerId": user.id,
            "stats": user.to_stats_dto(),
            "serverTime": Utc::now().to_rfc3339(),
            "isAdmin": self.auth.is_admin(&user.id),
        });
        let _ = client.tx.try_send(envelope(msg_type::AUTH_OK, payload));
    }

    async fn send_friend_list(&self, client: &ClientHandle, uid: &str) {
        if let Ok(friends) = self.db.get_friends(uid).await {
            let _ = client.tx.try_send(envelope(msg_type::FRIEND_LIST, friends));
        }
    }

    async fn push_friend_list_to_user(&self, target_uid: &str) {
        let Ok(friends) = self.db.get_friends(target_uid).await else {
            return;
        };
        let msg = envelope(msg_type::FRIEND_LIST, friends);
        let clients: Vec<ClientHandle> = self.clients.read().await.values().cloned().collect();
        for c in clients {
            if c.state.lock().await.user_id.as_deref() == Some(target_uid) {
                let _ = c.tx.try_send(msg.clone());
            }
        }
    }

    fn send_error(&self, client: &ClientHandle, code: &str, message: &str) {
        let _ = client.tx.try_send(error_envelope(code, message));
    }

    // -- Admin & Lifecycle Methods --

    pub async fn get_status(&self) -> ManagerStatus {
        let total_clients = self.clients.read().await.len();
        let total_rooms = self.rooms.read().await.len();
        let player_room_count = self.player_rooms.read().await.len();
        let (active_lobby_count, active_lobby_id) = {
            let lobby = self.active_lobby.lock().await;
            match lobby.as_ref() {
                Some(l) => (l.count, Some(l.room.id.clone())),
                None => (0, None),
            }
        };
        let last = self.last_loop_ts.load(Ordering::Relaxed);
        let loop_lag = (Utc::now().timestamp() - last).max(0);

        ManagerStatus {
            total_clients,
            total_rooms,
            player_room_count,
            active_lobby_count,
            active_lobby_id,
            loop_lag,
            uptime: self.created_at.elapsed().as_secs() as i64,
        }
    }

    pub async fn get_active_rooms(&self) -> Vec<ActiveRoomInfo> {
        let snapshot: Vec<(String, RoomHandle)> = self
            .rooms
            .read()
            .await
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();

        let mut list = Vec::with_capacity(snapshot.len());
        for (id, room) in snapshot {
            if let Some(info) = room.get_info().await {
                list.push(ActiveRoomInfo {
                    id,
                    player_count: info.client_count,
                    phase: info.phase,
                    player_ids: info.player_ids,
                });
            }
        }
        list
    }

    pub async fn force_close_room(&self, room_id: &str) -> Result<(), String> {
        let room = self
            .rooms
            .read()
            .await
            .get(room_id)
            .cloned()
            .ok_or_else(|| format!("room not found: {room_id}"))?;
        room.force_close("This room has been closed by an administrator.")
            .await;
        Ok(())
    }

    pub async fn broadcast_system_message(&self, message: &str) {
        let msg = envelope(msg_type::SYSTEM_ALERT, json!({ "message": message }));
        let clients: Vec<ClientHandle> = self.clients.read().await.values().cloned().collect();
        for c in clients {
            let _ = c.tx.try_send(msg.clone());
        }
    }

    pub async fn kick_user(&self, user_id: &str, reason: &str) {
        let msg = error_envelope(err_code::KICKED, reason);
        let clients: Vec<ClientHandle> = self.clients.read().await.values().cloned().collect();
        for c in clients {
            let is_target = c.state.lock().await.user_id.as_deref() == Some(user_id);
            if is_target {
                let _ = c.tx.try_send(msg.clone());
                let mgr = self.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(Duration::from_millis(500)).await;
                    mgr.unregister_client(&c).await;
                });
            }
        }
    }

    pub async fn shutdown(&self) {
        let _ = self.shutdown_tx.send(true);
        let rooms: Vec<RoomHandle> = self.rooms.read().await.values().cloned().collect();
        info!("Manager shutting down {} rooms", rooms.len());
        for r in rooms {
            r.stop().await;
        }
        let deadline = Instant::now() + Duration::from_millis(1500);
        while Instant::now() < deadline {
            if self.clients.read().await.is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    }
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    s.chars().take(max_chars).collect()
}

pub fn is_valid_avatar_url(url: &str) -> bool {
    let trimmed = url.trim();
    if trimmed.is_empty() || trimmed.len() > 512 || trimmed.contains("..") {
        return false;
    }
    trimmed.starts_with("https://") || trimmed.starts_with("/uploads/avatars/")
}
