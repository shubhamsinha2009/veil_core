use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::{Duration, Instant},
};

use chrono::Utc;
use rand::Rng;
use serde_json::{Value, json};
use tokio::sync::{mpsc, oneshot};
use tracing::{error, info, warn};

use crate::{
    config::ServerConfig,
    db::{Database, MatchResultInput},
    game::{Phase, VoiceRelay, default_player_name},
    protocol::{
        BaseMessage, envelope, err_code, error_envelope, is_valid_game_message_type, msg_type,
    },
};

use super::session::{RoomSettings, Session};

#[derive(Debug, Clone)]
pub struct RoomInfo {
    pub id: String,
    pub room_code: String,
    pub room_name: String,
    pub host_id: String,
    pub host_session_id: String,
    pub max_players: usize,
    pub boot_amount: i64,
    pub player_count: usize,
    pub client_count: usize,
    pub is_private: bool,
    pub spectator_mode: bool,
    pub phase: String,
    pub player_ids: Vec<String>,
    pub created_at: i64,
}

#[derive(Clone)]
pub struct RoomClient {
    pub conn_id: u64,
    pub user_id: String,
    pub name: String,
    pub avatar_url: String,
    pub wins: i64,
    pub is_spectator: bool,
    pub blocked_users: Vec<String>,
    pub tx: mpsc::Sender<String>,
}

pub enum RoomCommand {
    Join {
        client: RoomClient,
        reply: oneshot::Sender<Result<(), String>>,
    },
    Disconnect {
        user_id: String,
        conn_id: u64,
    },
    Action {
        user_id: String,
        msg: BaseMessage,
    },
    ForceBroadcast,
    ForceClose {
        reason: String,
    },
    LobbyTimeout,
    GetInfo {
        reply: oneshot::Sender<RoomInfo>,
    },
    CheckPassword {
        password: String,
        reply: oneshot::Sender<bool>,
    },
    ResolveTarget {
        target: String,
        reply: oneshot::Sender<Option<String>>,
    },
    UpdateBlock {
        blocker_id: String,
        blocked_id: String,
    },
    FillBotsAndStart,
    Stop,
}

#[derive(Clone)]
pub struct RoomHandle {
    pub id: String,
    pub is_private: bool,
    pub tx: mpsc::Sender<RoomCommand>,
}

impl RoomHandle {
    pub async fn send_action(&self, user_id: String, msg: BaseMessage) {
        let _ = self.tx.send(RoomCommand::Action { user_id, msg }).await;
    }

    pub async fn get_info(&self) -> Option<RoomInfo> {
        let (reply, rx) = oneshot::channel();
        self.tx.send(RoomCommand::GetInfo { reply }).await.ok()?;
        rx.await.ok()
    }

    pub async fn check_password(&self, password: String) -> bool {
        let (reply, rx) = oneshot::channel();
        if self
            .tx
            .send(RoomCommand::CheckPassword { password, reply })
            .await
            .is_err()
        {
            return false;
        }
        rx.await.unwrap_or(false)
    }

    pub async fn join(&self, client: RoomClient) -> Result<(), String> {
        let (reply, rx) = oneshot::channel();
        self.tx
            .send(RoomCommand::Join { client, reply })
            .await
            .map_err(|_| "room closed".to_string())?;
        rx.await.map_err(|_| "room closed".to_string())?
    }

    pub async fn disconnect(&self, user_id: String, conn_id: u64) {
        let _ = self
            .tx
            .send(RoomCommand::Disconnect { user_id, conn_id })
            .await;
    }

    pub async fn force_broadcast(&self) {
        let _ = self.tx.send(RoomCommand::ForceBroadcast).await;
    }

    pub async fn force_close(&self, reason: impl Into<String>) {
        let _ = self
            .tx
            .send(RoomCommand::ForceClose {
                reason: reason.into(),
            })
            .await;
    }

    pub async fn resolve_target(&self, target: String) -> Option<String> {
        let (reply, rx) = oneshot::channel();
        self.tx
            .send(RoomCommand::ResolveTarget { target, reply })
            .await
            .ok()?;
        rx.await.ok().flatten()
    }

    pub async fn update_block(&self, blocker_id: String, blocked_id: String) {
        let _ = self
            .tx
            .send(RoomCommand::UpdateBlock {
                blocker_id,
                blocked_id,
            })
            .await;
    }

    pub async fn stop(&self) {
        let _ = self.tx.send(RoomCommand::Stop).await;
    }
}

pub fn spawn_room(
    id: String,
    settings: RoomSettings,
    config: Arc<ServerConfig>,
    db: Database,
    voice_relay: Arc<dyn VoiceRelay>,
    on_stop: mpsc::Sender<String>,
    expired_sessions: mpsc::Sender<String>,
) -> RoomHandle {
    let is_private = settings.is_private;
    let (tx, rx) = mpsc::channel(256);
    let room_id = id.clone();

    tokio::spawn(async move {
        let actor = RoomActor {
            session: Session::new(room_id.clone(), settings, voice_relay),
            clients: HashMap::new(),
            blocked_map: HashMap::new(),
            config,
            db,
            on_stop,
            expired_sessions,
            event_sequence: 0,
            challenge_reveal_deadline: None,
            client_ready_deadline: None,
            bot_action_ready_at: None,
            match_recorded: false,
            tick_count: 0,
        };
        actor.run(rx).await;
    });

    RoomHandle { id, is_private, tx }
}

struct RoomActor {
    session: Session,
    clients: HashMap<String, RoomClient>,
    blocked_map: HashMap<String, HashSet<String>>,
    config: Arc<ServerConfig>,
    db: Database,
    on_stop: mpsc::Sender<String>,
    expired_sessions: mpsc::Sender<String>,
    event_sequence: i64,
    challenge_reveal_deadline: Option<Instant>,
    client_ready_deadline: Option<Instant>,
    bot_action_ready_at: Option<(String, Phase, Instant)>,
    match_recorded: bool,
    tick_count: u8,
}

impl RoomActor {
    async fn run(mut self, mut rx: mpsc::Receiver<RoomCommand>) {
        let mut ticker = tokio::time::interval(Duration::from_millis(200));
        ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

        loop {
            tokio::select! {
                Some(cmd) = rx.recv() => {
                    match cmd {
                        RoomCommand::Join { client, reply } => {
                            let res = self.handle_join(client).await;
                            let _ = reply.send(res);
                        }
                        RoomCommand::Disconnect { user_id, conn_id } => {
                            self.handle_disconnect(&user_id, conn_id).await;
                        }
                        RoomCommand::Action { user_id, msg } => {
                            self.handle_action(&user_id, msg).await;
                        }
                        RoomCommand::ForceBroadcast => {
                            self.broadcast_state();
                        }
                        RoomCommand::ForceClose { reason } => {
                            let alert = envelope(msg_type::SYSTEM_ALERT, json!({ "message": reason }));
                            for c in self.clients.values() {
                                let _ = c.tx.try_send(alert.clone());
                            }
                            break;
                        }
                        RoomCommand::LobbyTimeout => {
                            if self.session.game.phase == Phase::Lobby
                                && self.session.game.players.len() < 2
                            {
                                let timeout_msg = error_envelope(
                                    err_code::LOBBY_TIMEOUT,
                                    "No opponents found. Please try again.",
                                );
                                let uids: Vec<String> = self.clients.keys().cloned().collect();
                                for c in self.clients.values() {
                                    let _ = c.tx.try_send(timeout_msg.clone());
                                }
                                for uid in uids {
                                    let _ = self.expired_sessions.try_send(uid);
                                }
                                self.clients.clear();
                                self.session.disconnect_times.clear();
                                break;
                            }
                        }
                        RoomCommand::GetInfo { reply } => {
                            let _ = reply.send(self.room_info());
                        }
                        RoomCommand::CheckPassword { password, reply } => {
                            let ok = self.session.settings.password.is_empty()
                                || self.session.settings.password == password;
                            let _ = reply.send(ok);
                        }
                        RoomCommand::ResolveTarget { target, reply } => {
                            let resolved = self
                                .session
                                .game
                                .players
                                .iter()
                                .find(|p| p.session_id == target || p.id == target)
                                .map(|p| p.id.clone());
                            let _ = reply.send(resolved);
                        }
                        RoomCommand::UpdateBlock {
                            blocker_id,
                            blocked_id,
                        } => {
                            self.blocked_map
                                .entry(blocker_id)
                                .or_default()
                                .insert(blocked_id);
                        }
                        RoomCommand::FillBotsAndStart => {
                            self.handle_bot_backfill().await;
                        }
                        RoomCommand::Stop => {
                            break;
                        }
                    }
                }
                _ = ticker.tick() => {
                    if !self.handle_tick().await {
                        break;
                    }
                }
                else => break,
            }
        }

        let closed = error_envelope(err_code::ROOM_CLOSED, "The game room has been closed.");
        for (uid, c) in &self.clients {
            let _ = c.tx.try_send(closed.clone());
            let _ = self.expired_sessions.try_send(uid.clone());
        }
        for uid in self.session.disconnect_times.keys() {
            let _ = self.expired_sessions.try_send(uid.clone());
        }
        let _ = self.on_stop.send(self.session.id.clone()).await;
        info!("Room {} actor stopped", self.session.id);
    }

    async fn handle_join(&mut self, client: RoomClient) -> Result<(), String> {
        let is_rejoining = self
            .session
            .disconnect_times
            .remove(&client.user_id)
            .is_some();

        if !is_rejoining && !client.is_spectator && self.session.is_full() {
            return Err("Room is full".to_string());
        }
        if !is_rejoining && client.is_spectator && !self.session.settings.spectator_mode {
            return Err("Spectators are not allowed in this room".to_string());
        }

        let uid = client.user_id.clone();
        let is_spectator = client.is_spectator;
        let player_name = default_player_name(&uid, &client.name);
        let avatar_url = client.avatar_url.clone();
        let wins = client.wins;
        let blocked: HashSet<String> = client.blocked_users.iter().cloned().collect();

        self.blocked_map.insert(uid.clone(), blocked);
        self.clients.insert(uid.clone(), client);

        if !is_spectator {
            if is_rejoining {
                if let Some(p) = self.session.game.player_mut(&uid) {
                    p.is_disconnected = false;
                    p.is_connected = true;
                }
                info!(
                    "Client {} rejoined room {} within grace period",
                    uid, self.session.id
                );
            } else if let Err(e) =
                self.session
                    .game
                    .add_player_with_wins(uid.clone(), player_name, avatar_url, wins)
            {
                warn!(
                    "Error adding player {} to room {}: {}",
                    uid, self.session.id, e
                );
                self.clients.remove(&uid);
                return Err(e.to_string());
            }

            if !self.session.settings.is_private
                && self.session.game.players.len() >= self.session.settings.max_players
                && self.session.game.phase == Phase::Lobby
            {
                self.session.game.phase = Phase::Starting;
                self.session.game.start_time =
                    Utc::now().timestamp() + self.config.start_game_delay_secs;
                self.check_all_players_ready().await;
            }
        }

        if self.session.settings.is_private {
            self.broadcast_room_info();
        }
        self.broadcast_state();
        Ok(())
    }

    async fn handle_disconnect(&mut self, user_id: &str, conn_id: u64) {
        let should_remove = self
            .clients
            .get(user_id)
            .is_some_and(|c| c.conn_id == conn_id);
        if !should_remove {
            return;
        }

        self.clients.remove(user_id);
        self.session.voice.release_mic(user_id);

        if self.session.game.is_active() {
            self.session
                .disconnect_times
                .insert(user_id.to_string(), Instant::now());
            if let Some(p) = self.session.game.player_mut(user_id) {
                p.is_disconnected = true;
                p.is_connected = false;
            }
            info!(
                "Player {} disconnected during active game in {}; grace period started",
                user_id, self.session.id
            );
        } else {
            self.session.remove_player(user_id);
            let _ = self.expired_sessions.try_send(user_id.to_string());
        }

        if self.session.settings.is_private
            && self.session.settings.host_id == user_id
            && let Some(first) = self.session.game.players.first()
        {
            self.session.settings.host_id = first.id.clone();
        }

        if self.session.settings.is_private {
            self.broadcast_room_info();
        } else {
            self.broadcast_state();
        }
    }

    async fn handle_action(&mut self, user_id: &str, msg: BaseMessage) {
        if !self.clients.contains_key(user_id) {
            return;
        }
        if !is_valid_game_message_type(&msg.msg_type) {
            self.send_error(user_id, err_code::INVALID_MSG, "Invalid message type");
            return;
        }

        match msg.msg_type.as_str() {
            msg_type::VOICE_RAISE_HAND | msg_type::VOICE_SDP | msg_type::VOICE_ICE => {
                if !self.config.feature_flags.enable_voice_chat {
                    return;
                }
                match msg.msg_type.as_str() {
                    msg_type::VOICE_RAISE_HAND => {
                        let queued = self.session.voice.queue.iter().any(|id| id == user_id);
                        if self.session.voice.current_speaker_id == user_id || queued {
                            self.session.voice.release_mic(user_id);
                        } else {
                            self.session.voice.request_mic(user_id);
                        }
                        self.broadcast_voice_state();
                    }
                    msg_type::VOICE_SDP => {
                        if let Some(offer) = msg.data
                            && let Some(answer) =
                                self.session.voice_relay.handle_offer(user_id, offer)
                            && let Some(c) = self.clients.get(user_id)
                        {
                            let _ = c.tx.try_send(envelope(msg_type::VOICE_SDP, answer));
                        }
                    }
                    msg_type::VOICE_ICE => {
                        if let Some(cand) = msg.data {
                            self.session.voice_relay.handle_ice(user_id, cand);
                        }
                    }
                    _ => {}
                }
                return;
            }
            msg_type::CLIENT_READY => {
                self.session.ready_clients.insert(user_id.to_string());
                if self.session.game.phase == Phase::Starting {
                    self.check_all_players_ready().await;
                } else if self.client_ready_deadline.is_some()
                    && self.session.game.is_active()
                    && self
                        .session
                        .game
                        .players
                        .iter()
                        .all(|p| p.is_bot || self.session.ready_clients.contains(&p.id))
                {
                    self.client_ready_deadline = None;
                    if self.session.game.turn_start_time == 0 {
                        self.session.game.turn_start_time = Utc::now().timestamp();
                    }
                    self.broadcast_state();
                }
                return;
            }
            msg_type::START_GAME | msg_type::START_PRIVATE_GAME => {
                if self.session.game.phase == Phase::Lobby {
                    if self.session.settings.is_private && user_id != self.session.settings.host_id
                    {
                        self.send_error(
                            user_id,
                            err_code::ACCESS_DENIED,
                            "only host can start the game",
                        );
                        return;
                    }
                    match self.start_game_with_boots().await {
                        Ok(()) => {
                            self.broadcast_state();
                            if self.session.settings.is_private {
                                self.broadcast_room_info();
                            }
                        }
                        Err(e) => {
                            self.send_error(user_id, err_code::GAME_ERROR, &e);
                        }
                    }
                }
                return;
            }
            _ => {}
        }

        let was_active = self.session.game.is_active();
        let is_bot_leaver = self.session.game.player(user_id).is_some_and(|p| p.is_bot);
        let result = self.session.handle_action(user_id, &msg);
        if let Some(err) = result.error {
            self.send_error(user_id, err_code::GAME_ERROR, &err);
            return;
        }

        if msg.msg_type == msg_type::CHALLENGE && result.broadcast_state {
            self.bot_action_ready_at = None;
            self.broadcast_state();
            self.challenge_reveal_deadline =
                Some(Instant::now() + self.config.challenge_reveal_delay);
            return;
        }

        if msg.msg_type == msg_type::LEAVE_ROOM {
            let _ = self.expired_sessions.try_send(user_id.to_string());
            self.clients.remove(user_id);

            if was_active {
                if !is_bot_leaver
                    && !self
                        .session
                        .forfeited_players
                        .iter()
                        .any(|id| id == user_id)
                {
                    self.session.forfeited_players.push(user_id.to_string());
                }
                if self.session.game.players.len() == 1 {
                    let survivor_id = self.session.game.players[0].id.clone();
                    self.session.game.finish_game(&survivor_id);
                }
            } else if self.session.settings.is_private
                && self.session.settings.host_id == user_id
                && let Some(first) = self.session.game.players.first()
            {
                self.session.settings.host_id = first.id.clone();
            }
        }

        if msg.msg_type == msg_type::PLAY_CARDS
            && let Err(e) = self.session.game.verify_deck_consistency()
        {
            error!("CRITICAL ANTI-CHEAT in room {}: {}", self.session.id, e);
        }

        if let Some(evt) = result.broadcast_event {
            self.broadcast_action(&evt.event_type, evt.payload);
        }

        if self.session.game.phase == Phase::Finished {
            self.finalize_and_record_match().await;
            if result.broadcast_state {
                self.broadcast_state();
            }
            self.broadcast_stats().await;
        } else if result.broadcast_state {
            self.broadcast_state();
        }

        if self.session.settings.is_private && msg.msg_type == msg_type::LEAVE_ROOM {
            self.broadcast_room_info();
        }
    }

    async fn handle_tick(&mut self) -> bool {
        self.tick_count = (self.tick_count + 1) % 5;

        // 1. Challenge reveal timer
        if let Some(deadline) = self.challenge_reveal_deadline
            && Instant::now() >= deadline
        {
            self.challenge_reveal_deadline = None;
            if self.session.game.phase == Phase::Revealing && !self.session.game.players.is_empty()
            {
                let fallback_id = self.session.game.active_player_id().to_string();
                self.session.game.resolve_challenge(&fallback_id);
                if let Err(e) = self.session.game.verify_deck_consistency() {
                    error!("CRITICAL ANTI-CHEAT in room {}: {}", self.session.id, e);
                }
                if self.session.game.phase == Phase::Finished {
                    self.finalize_and_record_match().await;
                    self.broadcast_state();
                    self.broadcast_stats().await;
                } else {
                    self.broadcast_state();
                }
            }
        }

        // 1b. Client-ready fallback ceiling (5s) for starting turn countdown
        if let Some(deadline) = self.client_ready_deadline
            && Instant::now() >= deadline
        {
            self.client_ready_deadline = None;
            if self.session.game.is_active() && self.session.game.turn_start_time == 0 {
                self.session.game.turn_start_time = Utc::now().timestamp();
                self.broadcast_state();
            }
        }

        // 2. Voice rotation
        if self.session.voice.tick() {
            self.session
                .voice_relay
                .set_speaker(&self.session.voice.current_speaker_id);
            self.broadcast_voice_state();
        }

        // 3. Countdown start
        if self.session.game.phase == Phase::Starting
            && Utc::now().timestamp() >= self.session.game.start_time
        {
            if let Err(e) = self.start_game_with_boots().await {
                warn!(
                    "Failed to start game after countdown in {}: {}",
                    self.session.id, e
                );
                self.session.game.phase = Phase::Lobby;
            }
            self.broadcast_state();
        }

        // 4. Turn timeout check (every 1s)
        if self.tick_count == 0
            && matches!(
                self.session.game.phase,
                Phase::Thinking | Phase::Challenging
            )
            && self.session.game.turn_start_time > 0
        {
            let elapsed = Utc::now().timestamp() - self.session.game.turn_start_time;
            if elapsed > self.config.turn_timeout_secs && self.session.game.handle_turn_timeout() {
                if self.session.game.phase == Phase::Finished {
                    self.finalize_and_record_match().await;
                    self.broadcast_state();
                    self.broadcast_stats().await;
                } else {
                    self.broadcast_state();
                }
            }
        }

        // 5. Optional bot turn execution (200ms resolution for realistic 1.2s-2.5s delay)
        if self.config.enable_bot_players || self.session.settings.is_bot_match {
            self.maybe_execute_bot_turn().await;
        }

        // 6. Stop ghost rooms with 0 humans
        let human_count = self.clients.len() + self.session.disconnect_times.len();
        if human_count == 0 && self.session.game.phase != Phase::Lobby {
            info!("Room {}: no humans left, stopping", self.session.id);
            return false;
        }

        // 7. Grace period expiry
        let now = Instant::now();
        let expired: Vec<String> = self
            .session
            .disconnect_times
            .iter()
            .filter(|&(_pid, t)| now.duration_since(*t) > self.config.grace_period)
            .map(|(pid, _t)| pid.clone())
            .collect();

        for pid in expired {
            info!("Player {} grace period expired in {}", pid, self.session.id);
            let was_active = self.session.game.is_active();
            let is_bot = self.session.game.player(&pid).is_some_and(|p| p.is_bot);
            self.session.remove_player(&pid);
            let _ = self.expired_sessions.try_send(pid.clone());

            if was_active {
                if !is_bot && !self.session.forfeited_players.iter().any(|id| id == &pid) {
                    self.session.forfeited_players.push(pid);
                }
                if self.session.game.players.len() == 1 {
                    let survivor_id = self.session.game.players[0].id.clone();
                    self.session.game.finish_game(&survivor_id);
                    self.finalize_and_record_match().await;
                    self.broadcast_state();
                    self.broadcast_stats().await;
                    continue;
                }
            }

            if self.session.settings.is_private {
                self.broadcast_room_info();
            } else {
                self.broadcast_state();
            }
        }

        // 8. Periodic full state sync (every 30s during active game)
        if self.session.game.phase != Phase::Lobby
            && self.session.game.phase != Phase::Finished
            && now.duration_since(self.session.last_full_sync) >= self.config.periodic_sync_interval
        {
            self.session.last_full_sync = now;
            if let Err(e) = self.session.game.verify_deck_consistency() {
                error!("CRITICAL ANTI-CHEAT in room {}: {}", self.session.id, e);
            }
            self.broadcast_state();
        }

        true
    }

    async fn check_all_players_ready(&mut self) {
        if self.session.game.phase != Phase::Starting {
            return;
        }
        let all_ready = self
            .session
            .game
            .players
            .iter()
            .all(|p| p.is_bot || self.session.ready_clients.contains(&p.id));
        if all_ready {
            if let Err(e) = self.start_game_with_boots().await {
                warn!(
                    "Failed to start game on all-ready in {}: {}",
                    self.session.id, e
                );
                self.session.game.phase = Phase::Lobby;
            }
            self.broadcast_state();
        }
    }

    async fn start_game_with_boots(&mut self) -> Result<(), String> {
        loop {
            if self.session.game.players.len() < 2 {
                self.session.game.phase = Phase::Lobby;
                self.session.game.start_time = 0;
                return Err("not enough players".to_string());
            }

            let human_uids: Vec<String> = self
                .session
                .game
                .players
                .iter()
                .filter(|p| !p.is_bot)
                .map(|p| p.id.clone())
                .collect();
            let boot = self.session.settings.boot_amount;

            self.session.paid_boots.clear();
            self.session.total_paid_pot = 0;
            self.session.coin_deltas.clear();
            self.session.forfeited_players.clear();

            if boot > 0 && human_uids.len() >= 2 {
                let broke = self
                    .db
                    .charge_match_boots(&human_uids, boot)
                    .await
                    .map_err(|e| format!("Failed to charge match boots: {e}"))?;
                if !broke.is_empty() {
                    let msg =
                        error_envelope(err_code::LOW_BALANCE, "Insufficient coins to start match");
                    for uid in broke {
                        if let Some(c) = self.clients.remove(&uid) {
                            let _ = c.tx.try_send(msg.clone());
                        }
                        self.session.remove_player(&uid);
                        let _ = self.expired_sessions.try_send(uid.clone());
                        if self.session.settings.is_private
                            && self.session.settings.host_id == uid
                            && let Some(first) = self.session.game.players.first()
                        {
                            self.session.settings.host_id = first.id.clone();
                        }
                    }
                    if self.session.game.players.len() < 2 {
                        self.session.game.phase = Phase::Lobby;
                        self.session.game.start_time = 0;
                        if self.session.settings.is_private {
                            self.broadcast_room_info();
                        }
                        return Err("Not enough funded players".to_string());
                    }
                    continue;
                }
                for uid in &human_uids {
                    self.session.paid_boots.insert(uid.clone(), boot);
                    self.session.coin_deltas.insert(uid.clone(), -boot);
                }
                self.session.total_paid_pot = boot * (human_uids.len() as i64);
            }

            if let Err(e) = self.session.game.start() {
                if !self.session.paid_boots.is_empty() {
                    let _ = self.db.refund_match_boots(&self.session.paid_boots).await;
                }
                self.session.paid_boots.clear();
                self.session.total_paid_pot = 0;
                self.session.coin_deltas.clear();
                self.session.game.phase = Phase::Lobby;
                return Err(e.to_string());
            }

            self.session.match_started_at = Some(Utc::now().timestamp());
            self.match_recorded = false;
            self.bot_action_ready_at = None;

            let all_ready = self
                .session
                .game
                .players
                .iter()
                .all(|p| p.is_bot || self.session.ready_clients.contains(&p.id));
            if all_ready {
                self.client_ready_deadline = None;
            } else {
                self.session.game.turn_start_time = 0;
                self.client_ready_deadline = Some(Instant::now() + Duration::from_secs(5));
            }
            return Ok(());
        }
    }

    async fn handle_bot_backfill(&mut self) {
        if (!self.config.enable_bot_players && !self.session.settings.is_bot_match)
            || self.session.game.phase != Phase::Lobby
        {
            return;
        }
        let mut idx = 1;
        while self.session.game.players.len() < self.session.settings.max_players {
            let bot_id = format!("bot_{}_{}", self.session.id, idx);
            let bot_name = format!("[BOT] VeilBot {idx}");
            if self
                .session
                .game
                .add_player(bot_id.clone(), bot_name, "")
                .is_ok()
            {
                if let Some(p) = self.session.game.player_mut(&bot_id) {
                    p.is_bot = true;
                }
                self.session.ready_clients.insert(bot_id);
            }
            idx += 1;
            if idx > 10 {
                break;
            }
        }
        if self.session.game.players.len() >= 2 && self.start_game_with_boots().await.is_ok() {
            self.broadcast_state();
        }
    }

    async fn maybe_execute_bot_turn(&mut self) {
        if !matches!(
            self.session.game.phase,
            Phase::Thinking | Phase::Challenging
        ) {
            self.bot_action_ready_at = None;
            return;
        }
        if self.client_ready_deadline.is_some() {
            return;
        }
        let active_id = self.session.game.active_player_id().to_string();
        let phase = self.session.game.phase;
        let is_bot = self
            .session
            .game
            .player(&active_id)
            .is_some_and(|p| p.is_bot);
        if !is_bot {
            self.bot_action_ready_at = None;
            return;
        }

        let now = Instant::now();
        match &self.bot_action_ready_at {
            Some((id, p, ready_at)) if id == &active_id && *p == phase => {
                if now < *ready_at {
                    return;
                }
            }
            _ => {
                let delay_ms = rand::rng().random_range(1200_u64..=2500_u64);
                self.bot_action_ready_at =
                    Some((active_id, phase, now + Duration::from_millis(delay_ms)));
                return;
            }
        }
        self.bot_action_ready_at = None;

        if phase == Phase::Challenging {
            let challenge_prob: u8 = {
                let mover_cards = self
                    .session
                    .game
                    .last_move
                    .as_ref()
                    .and_then(|m| self.session.game.player(&m.player_id))
                    .map(|p| p.hand.len())
                    .unwrap_or(10);
                let claim_count = self
                    .session
                    .game
                    .last_move
                    .as_ref()
                    .map(|m| m.actual_cards.len())
                    .unwrap_or(1);
                if mover_cards == 0 {
                    45
                } else if mover_cards <= 2 || claim_count >= 3 {
                    32
                } else {
                    22
                }
            };
            let roll = rand::rng().random_range(0_u8..100_u8);
            if roll < challenge_prob && self.session.game.challenge(&active_id).is_ok() {
                self.broadcast_state();
                self.challenge_reveal_deadline =
                    Some(Instant::now() + self.config.challenge_reveal_delay);
                return;
            }
            let _ = self.session.game.pass(&active_id);
        } else if let Some(hand) = self.session.game.player(&active_id).map(|p| p.hand.clone())
            && !hand.is_empty()
        {
            let target_rank = self.session.game.declared_rank;
            if let Some(rank) = target_rank {
                let matching: Vec<String> = hand
                    .iter()
                    .filter(|c| c.rank == rank)
                    .take(2)
                    .map(|c| c.id.clone())
                    .collect();
                let cards_to_play = if !matching.is_empty() {
                    matching
                } else {
                    vec![hand[0].id.clone()]
                };
                let _ = self
                    .session
                    .game
                    .play_cards(&active_id, &cards_to_play, rank);
            } else {
                let card = &hand[0];
                let matching: Vec<String> = hand
                    .iter()
                    .filter(|c| c.rank == card.rank)
                    .take(2)
                    .map(|c| c.id.clone())
                    .collect();
                let _ = self
                    .session
                    .game
                    .play_cards(&active_id, &matching, card.rank);
            }
        }

        if self.session.game.phase == Phase::Finished {
            self.finalize_and_record_match().await;
            self.broadcast_state();
            self.broadcast_stats().await;
        } else {
            self.broadcast_state();
        }
    }

    async fn finalize_and_record_match(&mut self) {
        if self.match_recorded || self.session.game.phase != Phase::Finished {
            return;
        }
        self.match_recorded = true;
        if self.session.settings.is_bot_match {
            return;
        }

        let winner_id = self.session.game.winner_id.clone().unwrap_or_default();
        let pot = self.session.total_paid_pot;

        let mut player_ids: Vec<String> = self
            .session
            .game
            .players
            .iter()
            .filter(|p| !p.is_bot)
            .map(|p| p.id.clone())
            .collect();
        for fid in &self.session.forfeited_players {
            if !player_ids.iter().any(|id| id == fid) {
                player_ids.push(fid.clone());
            }
        }

        if pot > 0 && player_ids.iter().any(|id| id == &winner_id) {
            *self
                .session
                .coin_deltas
                .entry(winner_id.clone())
                .or_insert(0) += pot;
        }

        let mut stats_map = serde_json::Map::new();
        for p in &self.session.game.players {
            stats_map.insert(
                p.id.clone(),
                serde_json::to_value(&p.stats).unwrap_or(Value::Null),
            );
        }

        let duration_sec = match self.session.match_started_at {
            Some(started) if started > 0 => (Utc::now().timestamp() - started).max(0),
            _ => 0,
        };

        let match_id = format!("{}_{}", self.session.id, Utc::now().timestamp());
        let input = MatchResultInput {
            match_id,
            player_ids,
            winner_id,
            duration_sec,
            pot_amount: pot,
            ended_at: Utc::now(),
            metadata: Value::Object(stats_map),
        };

        if let Err(e) = self.db.save_match_result(input).await {
            error!("Failed to record match result: {}", e);
        }
    }

    fn translate_id(&self, raw_id: &str, owner_id: &str) -> String {
        if raw_id.is_empty() {
            return String::new();
        }
        if raw_id == owner_id {
            return owner_id.to_string();
        }
        if let Some(sid) = self.session.game.session_id_for(raw_id) {
            return sid.to_string();
        }
        raw_id.to_string()
    }

    fn broadcast_action(&mut self, action: &str, data: Value) {
        self.event_sequence += 1;
        let raw_sender = data
            .get("senderId")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        let is_ugc = matches!(action, msg_type::CHAT | msg_type::EMOJI);

        for c in self.clients.values() {
            if is_ugc
                && let Some(sender) = raw_sender.as_deref()
                && self
                    .blocked_map
                    .get(&c.user_id)
                    .is_some_and(|set| set.contains(sender))
            {
                continue;
            }
            let mut per_client_data = data.clone();
            if let Some(obj) = per_client_data.as_object_mut() {
                for key in ["playerId", "nextPlayerId", "senderId"] {
                    if let Some(raw_val) = obj.get(key).and_then(Value::as_str) {
                        let translated = self.translate_id(raw_val, &c.user_id);
                        obj.insert(key.to_string(), json!(translated));
                    }
                }
            }
            let payload = envelope(
                msg_type::GAME_ACTION,
                json!({
                    "action": action,
                    "data": per_client_data,
                    "timestamp": Utc::now().timestamp(),
                    "sequence": self.event_sequence,
                }),
            );
            let _ = c.tx.try_send(payload);
        }
    }

    async fn broadcast_stats(&self) {
        for (uid, c) in &self.clients {
            if let Ok(u) = self.db.get_or_create_user(uid, "").await {
                let _ =
                    c.tx.try_send(envelope(msg_type::STATS_UPDATE, u.to_stats_dto()));
            }
        }
    }

    fn broadcast_voice_state(&self) {
        let payload = envelope(msg_type::VOICE_STATE, &self.session.voice);
        for c in self.clients.values() {
            let _ = c.tx.try_send(payload.clone());
        }
    }

    fn broadcast_state(&self) {
        let g = &self.session.game;
        let mut base = serde_json::Map::new();
        base.insert("roomId".to_string(), json!(self.session.id));
        base.insert("phase".to_string(), json!(g.phase.as_str()));
        base.insert("startTime".to_string(), json!(g.start_time));
        base.insert("turnStartTime".to_string(), json!(g.turn_start_time));
        base.insert(
            "turnTimeoutSecs".to_string(),
            json!(self.config.turn_timeout_secs),
        );
        base.insert("pileCount".to_string(), json!(g.pile.len()));
        base.insert("declaredRank".to_string(), json!(g.declared_rank));
        base.insert("lastEvent".to_string(), json!(g.last_event));
        base.insert("lastEventId".to_string(), json!(g.last_event_id));
        base.insert(
            "lastEventCardCount".to_string(),
            json!(g.last_event_card_count),
        );
        base.insert("gameLog".to_string(), json!(g.game_log));
        base.insert("createdAt".to_string(), json!(self.session.created_at));

        if matches!(g.phase, Phase::Revealing | Phase::Finished) {
            base.insert(
                "isBluffSuccessful".to_string(),
                json!(g.is_bluff_successful),
            );
        }
        if g.phase == Phase::Finished {
            base.insert("potAmount".to_string(), json!(self.session.total_paid_pot));
        }

        for client in self.clients.values() {
            let participants = g.participants_view(&client.user_id);
            let mut view = base.clone();
            view.insert("participants".to_string(), json!(participants));
            view.insert(
                "activePlayerId".to_string(),
                json!(self.translate_id(g.active_player_id(), &client.user_id)),
            );
            view.insert(
                "winnerId".to_string(),
                json!(
                    g.winner_id
                        .as_deref()
                        .map(|id| self.translate_id(id, &client.user_id))
                ),
            );
            view.insert(
                "lastEventActorId".to_string(),
                json!(
                    g.last_event_actor_id
                        .as_deref()
                        .map(|id| self.translate_id(id, &client.user_id))
                ),
            );
            if let Some(bw) = g.last_bluff_winner_id.as_deref() {
                view.insert(
                    "lastBluffWinnerId".to_string(),
                    json!(self.translate_id(bw, &client.user_id)),
                );
            }
            if let Some(bl) = g.last_bluff_loser_id.as_deref() {
                view.insert(
                    "lastBluffLoserId".to_string(),
                    json!(self.translate_id(bl, &client.user_id)),
                );
            }

            if let Some(last) = &g.last_move {
                let mut move_obj = serde_json::Map::new();
                move_obj.insert(
                    "playerId".to_string(),
                    json!(self.translate_id(&last.player_id, &client.user_id)),
                );
                move_obj.insert("declaredRank".to_string(), json!(last.declared_rank));
                if matches!(g.phase, Phase::Revealing | Phase::Finished) {
                    move_obj.insert("actualCards".to_string(), json!(last.actual_cards));
                }
                view.insert("lastMove".to_string(), Value::Object(move_obj));
            }

            if g.phase == Phase::Finished {
                let mut deltas = serde_json::Map::new();
                for (uid, delta) in &self.session.coin_deltas {
                    deltas.insert(self.translate_id(uid, &client.user_id), json!(*delta));
                }
                view.insert("coinDeltas".to_string(), Value::Object(deltas));
            }

            if client.is_spectator {
                view.insert("myHand".to_string(), json!([]));
                view.insert("isSpectator".to_string(), json!(true));
            } else if let Some(player) = g.player(&client.user_id) {
                view.insert("myHand".to_string(), json!(player.hand));
                view.insert("isSpectator".to_string(), json!(false));
            } else {
                continue;
            }

            let _ = client
                .tx
                .try_send(envelope(msg_type::GAME_STATE, Value::Object(view)));
        }
    }

    fn broadcast_room_info(&self) {
        let s = &self.session;
        let is_started = s.game.phase != Phase::Lobby;
        for client in self.clients.values() {
            let participants = s.game.participants_view(&client.user_id);
            let translated_host = self.translate_id(&s.settings.host_id, &client.user_id);
            let info = json!({
                "roomCode": s.settings.code,
                "roomName": s.settings.name,
                "hostId": translated_host,
                "maxPlayers": s.settings.max_players,
                "bootAmount": s.settings.boot_amount,
                "playerCount": participants.len(),
                "isGameStarted": is_started,
                "participants": participants,
                "phase": s.game.phase.as_str(),
                "createdAt": s.created_at,
            });
            let _ = client.tx.try_send(envelope(msg_type::ROOM_UPDATE, info));
        }
    }

    fn send_error(&self, user_id: &str, code: &str, message: &str) {
        if let Some(c) = self.clients.get(user_id) {
            let _ = c.tx.try_send(error_envelope(code, message));
        }
    }

    fn room_info(&self) -> RoomInfo {
        let host_session_id = self
            .session
            .game
            .session_id_for(&self.session.settings.host_id)
            .unwrap_or(&self.session.settings.host_id)
            .to_string();
        RoomInfo {
            id: self.session.id.clone(),
            room_code: self.session.settings.code.clone(),
            room_name: self.session.settings.name.clone(),
            host_id: self.session.settings.host_id.clone(),
            host_session_id,
            max_players: self.session.settings.max_players,
            boot_amount: self.session.settings.boot_amount,
            player_count: self.session.game.players.len(),
            client_count: self.clients.len(),
            is_private: self.session.settings.is_private,
            spectator_mode: self.session.settings.spectator_mode,
            phase: self.session.game.phase.as_str().to_string(),
            player_ids: self.clients.keys().cloned().collect(),
            created_at: self.session.created_at,
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;
    use crate::game::{NoopVoiceRelay, Rank, voice::MAX_TALK_TIME};

    struct MockVoiceRelay {
        offers: Mutex<Vec<(String, Value)>>,
        ices: Mutex<Vec<(String, Value)>>,
        speakers: Mutex<Vec<String>>,
        answer: Option<Value>,
    }

    impl MockVoiceRelay {
        fn with_answer(answer: Option<Value>) -> Self {
            Self {
                offers: Mutex::new(Vec::new()),
                ices: Mutex::new(Vec::new()),
                speakers: Mutex::new(Vec::new()),
                answer,
            }
        }
    }

    impl VoiceRelay for MockVoiceRelay {
        fn handle_offer(&self, user_id: &str, offer: Value) -> Option<Value> {
            self.offers
                .lock()
                .unwrap()
                .push((user_id.to_string(), offer));
            self.answer.clone()
        }

        fn handle_ice(&self, user_id: &str, candidate: Value) {
            self.ices
                .lock()
                .unwrap()
                .push((user_id.to_string(), candidate));
        }

        fn set_speaker(&self, speaker_id: &str) {
            self.speakers.lock().unwrap().push(speaker_id.to_string());
        }

        fn ice_servers(&self) -> Vec<Value> {
            vec![]
        }
    }

    fn test_config() -> ServerConfig {
        let mut cfg = ServerConfig::from_env();
        cfg.allow_mock_auth = true;
        cfg.enable_bot_players = true;
        cfg.turn_timeout_secs = 5;
        cfg.start_game_delay_secs = 1;
        cfg.challenge_reveal_delay = Duration::from_millis(50);
        cfg.grace_period = Duration::from_millis(50);
        cfg
    }

    async fn make_actor(
        id: &str,
        settings: RoomSettings,
        cfg: ServerConfig,
        voice_relay: Arc<dyn VoiceRelay>,
    ) -> (RoomActor, mpsc::Receiver<String>, mpsc::Receiver<String>) {
        let db = Database::connect(":memory:").await.unwrap();
        let (on_stop_tx, on_stop_rx) = mpsc::channel(8);
        let (exp_tx, exp_rx) = mpsc::channel(16);
        let actor = RoomActor {
            session: Session::new(id, settings, voice_relay),
            clients: HashMap::new(),
            config: Arc::new(cfg),
            db,
            on_stop: on_stop_tx,
            expired_sessions: exp_tx,
            event_sequence: 0,
            challenge_reveal_deadline: None,
            match_recorded: false,
            tick_count: 0,
        };
        (actor, on_stop_rx, exp_rx)
    }

    fn make_client(
        conn_id: u64,
        uid: &str,
        is_spectator: bool,
    ) -> (RoomClient, mpsc::Receiver<String>) {
        let (tx, rx) = mpsc::channel(64);
        (
            RoomClient {
                conn_id,
                user_id: uid.to_string(),
                name: format!("Name_{uid}"),
                avatar_url: String::new(),
                is_spectator,
                tx,
            },
            rx,
        )
    }

    fn drain_messages(rx: &mut mpsc::Receiver<String>) -> Vec<Value> {
        let mut out = Vec::new();
        while let Ok(raw) = rx.try_recv() {
            out.push(serde_json::from_str(&raw).unwrap());
        }
        out
    }

    #[tokio::test]
    async fn handle_tick_executes_turn_timeout_in_thinking_and_challenging() {
        let cfg = test_config();
        let relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(cfg.turn.clone()));
        let (mut actor, _stop_rx, _exp_rx) =
            make_actor("r_timeout", RoomSettings::public_lobby(3, 0), cfg, relay).await;

        let (c1, mut rx1) = make_client(1, "p1", false);
        let (c2, mut rx2) = make_client(2, "p2", false);
        actor.handle_join(c1).await.unwrap();
        actor.handle_join(c2).await.unwrap();
        actor.session.game.start().unwrap();
        let _ = drain_messages(&mut rx1);
        let _ = drain_messages(&mut rx2);

        // Phase::Thinking timeout -> auto-plays 1 card
        assert_eq!(actor.session.game.phase, Phase::Thinking);
        let first_active = actor.session.game.active_player_id().to_string();
        let first_hand_before = actor.session.game.player(&first_active).unwrap().hand.len();
        actor.session.game.turn_start_time =
            Utc::now().timestamp() - actor.config.turn_timeout_secs - 5;
        actor.tick_count = 4; // Next handle_tick makes tick_count == 0
        assert!(actor.handle_tick().await);
        assert_eq!(actor.session.game.phase, Phase::Challenging);
        assert_eq!(actor.session.game.pile.len(), 1);
        assert_eq!(
            actor.session.game.player(&first_active).unwrap().hand.len(),
            first_hand_before - 1
        );
        assert!(
            drain_messages(&mut rx1)
                .iter()
                .any(|m| m["type"] == msg_type::GAME_STATE && m["data"]["phase"] == "challenging")
        );

        // Phase::Challenging timeout -> auto-passes (in 2-player game, pile discarded -> Thinking)
        actor.session.game.turn_start_time =
            Utc::now().timestamp() - actor.config.turn_timeout_secs - 5;
        actor.tick_count = 4;
        assert!(actor.handle_tick().await);
        assert_eq!(actor.session.game.phase, Phase::Thinking);
        assert_eq!(actor.session.game.pile.len(), 0);
        assert_eq!(actor.session.game.discarded_count, 1);
        actor.session.game.verify_deck_consistency().unwrap();
    }

    #[tokio::test]
    async fn spawn_room_runs_turn_timeout_across_200ms_ticks() {
        let mut cfg = test_config();
        cfg.turn_timeout_secs = 0; // immediate timeout once tick_count == 0
        let cfg = Arc::new(cfg);
        let relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(cfg.turn.clone()));
        let db = Database::connect(":memory:").await.unwrap();
        let (stop_tx, _stop_rx) = mpsc::channel(4);
        let (exp_tx, _exp_rx) = mpsc::channel(8);

        let settings = RoomSettings {
            name: "TimeoutRoom".to_string(),
            code: "TMO123".to_string(),
            password: String::new(),
            is_private: true,
            host_id: "p1".to_string(),
            max_players: 2,
            boot_amount: 0,
            voice_chat: false,
            spectator_mode: false,
        };
        let handle = spawn_room(
            "r_spawn_tmo".to_string(),
            settings,
            cfg,
            db,
            relay,
            stop_tx,
            exp_tx,
        );

        let (c1, mut rx1) = make_client(1, "p1", false);
        let (c2, _rx2) = make_client(2, "p2", false);
        handle.join(c1).await.unwrap();
        handle.join(c2).await.unwrap();
        handle
            .send_action(
                "p1".to_string(),
                BaseMessage {
                    msg_type: msg_type::START_PRIVATE_GAME.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;

        // Wait up to 2.5s for 5x200ms ticks + 1s elapsed check to auto-play into challenging
        let saw_challenging = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                if let Some(raw) = rx1.recv().await {
                    let v: Value = serde_json::from_str(&raw).unwrap();
                    if v["type"] == msg_type::GAME_STATE && v["data"]["phase"] == "challenging" {
                        return true;
                    }
                }
            }
        })
        .await
        .unwrap_or(false);
        assert!(
            saw_challenging,
            "spawn_room tick should trigger turn timeout"
        );

        handle.stop().await;
    }

    #[tokio::test]
    async fn bot_backfill_and_bot_turns_execute_thinking_and_challenging() {
        let cfg = test_config();
        let relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(cfg.turn.clone()));
        let (mut actor, _stop_rx, _exp_rx) =
            make_actor("r_bots", RoomSettings::public_lobby(4, 0), cfg, relay).await;

        let (c1, mut rx1) = make_client(1, "human1", false);
        actor.handle_join(c1).await.unwrap();
        let _ = drain_messages(&mut rx1);

        actor.handle_bot_backfill();
        assert_eq!(actor.session.game.players.len(), 4);
        assert_eq!(
            actor
                .session
                .game
                .players
                .iter()
                .filter(|p| p.is_bot)
                .count(),
            3
        );
        assert_eq!(actor.session.game.phase, Phase::Thinking);

        let msgs = drain_messages(&mut rx1);
        assert!(
            msgs.iter()
                .any(|m| m["type"] == msg_type::GAME_STATE && m["data"]["phase"] == "thinking")
        );

        // Force active player to a bot in Thinking -> maybe_execute_bot_turn plays a card
        let bot_id = actor
            .session
            .game
            .players
            .iter()
            .find(|p| p.is_bot)
            .unwrap()
            .id
            .clone();
        let bot_idx = actor
            .session
            .game
            .turn_order
            .iter()
            .position(|id| id == &bot_id)
            .unwrap();
        actor.session.game.active_idx = bot_idx;
        actor.session.game.current_player_id = bot_id.clone();
        actor.maybe_execute_bot_turn().await;
        assert_eq!(actor.session.game.phase, Phase::Challenging);
        assert_eq!(actor.session.game.pile.len(), 1);

        // Set next active player to another bot in Challenging -> passes
        let bot2_id = actor
            .session
            .game
            .players
            .iter()
            .find(|p| p.is_bot && p.id != bot_id)
            .unwrap()
            .id
            .clone();
        let bot2_idx = actor
            .session
            .game
            .turn_order
            .iter()
            .position(|id| id == &bot2_id)
            .unwrap();
        actor.session.game.active_idx = bot2_idx;
        actor.session.game.current_player_id = bot2_id.clone();
        actor.maybe_execute_bot_turn().await;
        assert!(actor.session.game.player(&bot2_id).unwrap().has_passed);
    }

    #[tokio::test]
    async fn fill_bots_and_start_command_via_spawn_room() {
        let cfg = Arc::new(test_config());
        let relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(cfg.turn.clone()));
        let db = Database::connect(":memory:").await.unwrap();
        let (stop_tx, _stop_rx) = mpsc::channel(4);
        let (exp_tx, _exp_rx) = mpsc::channel(8);

        let handle = spawn_room(
            "r_fill_cmd".to_string(),
            RoomSettings::public_lobby(3, 0),
            cfg,
            db,
            relay,
            stop_tx,
            exp_tx,
        );

        let (c1, mut rx1) = make_client(1, "human1", false);
        handle.join(c1).await.unwrap();
        handle.tx.send(RoomCommand::FillBotsAndStart).await.unwrap();

        let started = tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                if let Some(raw) = rx1.recv().await {
                    let v: Value = serde_json::from_str(&raw).unwrap();
                    if v["type"] == msg_type::GAME_STATE && v["data"]["phase"] == "thinking" {
                        return v;
                    }
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(started["data"]["participants"].as_array().unwrap().len(), 3);
        let info = handle.get_info().await.unwrap();
        assert_eq!(info.player_count, 3);
        assert_eq!(info.phase, "thinking");

        handle.stop().await;
    }

    #[tokio::test]
    async fn voice_signaling_is_gated_by_feature_flag_and_rotates_on_tick() {
        // 1. Gated when enable_voice_chat == false
        let mut cfg_off = test_config();
        cfg_off.feature_flags.enable_voice_chat = false;
        let relay_off = Arc::new(MockVoiceRelay::with_answer(Some(json!({"sdp": "ans"}))));
        let (mut actor_off, _s1, _e1) = make_actor(
            "r_voff",
            RoomSettings::public_lobby(2, 0),
            cfg_off,
            relay_off.clone(),
        )
        .await;
        let (c1, mut rx1) = make_client(1, "u1", false);
        actor_off.handle_join(c1).await.unwrap();
        let _ = drain_messages(&mut rx1);

        for t in [
            msg_type::VOICE_RAISE_HAND,
            msg_type::VOICE_SDP,
            msg_type::VOICE_ICE,
        ] {
            actor_off
                .handle_action(
                    "u1",
                    BaseMessage {
                        msg_type: t.to_string(),
                        seq: None,
                        data: Some(json!({"dummy": 1})),
                    },
                )
                .await;
        }
        assert!(drain_messages(&mut rx1).is_empty());
        assert!(relay_off.offers.lock().unwrap().is_empty());
        assert!(relay_off.ices.lock().unwrap().is_empty());

        // 2. Enabled when enable_voice_chat == true
        let mut cfg_on = test_config();
        cfg_on.feature_flags.enable_voice_chat = true;
        let relay_on = Arc::new(MockVoiceRelay::with_answer(Some(
            json!({"sdp": "v=0 answer", "type": "answer"}),
        )));
        let (mut actor_on, _s2, _e2) = make_actor(
            "r_von",
            RoomSettings::public_lobby(3, 0),
            cfg_on,
            relay_on.clone(),
        )
        .await;
        let (c1, mut rx1) = make_client(1, "u1", false);
        let (c2, mut rx2) = make_client(2, "u2", false);
        actor_on.handle_join(c1).await.unwrap();
        actor_on.handle_join(c2).await.unwrap();
        let _ = drain_messages(&mut rx1);
        let _ = drain_messages(&mut rx2);

        // VOICE_SDP returns answer to sender
        actor_on
            .handle_action(
                "u1",
                BaseMessage {
                    msg_type: msg_type::VOICE_SDP.to_string(),
                    seq: None,
                    data: Some(json!({"sdp": "v=0 offer", "type": "offer"})),
                },
            )
            .await;
        assert_eq!(relay_on.offers.lock().unwrap().len(), 1);
        let msgs = drain_messages(&mut rx1);
        assert!(
            msgs.iter()
                .any(|m| m["type"] == msg_type::VOICE_SDP && m["data"]["type"] == "answer")
        );

        // VOICE_ICE forwards candidate
        actor_on
            .handle_action(
                "u1",
                BaseMessage {
                    msg_type: msg_type::VOICE_ICE.to_string(),
                    seq: None,
                    data: Some(json!({"candidate": "ice1"})),
                },
            )
            .await;
        assert_eq!(relay_on.ices.lock().unwrap().len(), 1);

        // VOICE_RAISE_HAND queues u1 and u2, then tick promotes u1 and rotates to u2
        actor_on
            .handle_action(
                "u1",
                BaseMessage {
                    msg_type: msg_type::VOICE_RAISE_HAND.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        actor_on
            .handle_action(
                "u2",
                BaseMessage {
                    msg_type: msg_type::VOICE_RAISE_HAND.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        let _ = drain_messages(&mut rx1);
        let _ = drain_messages(&mut rx2);

        // Tick promotes u1 to current_speaker_id and notifies relay + broadcasts VOICE_STATE
        assert!(actor_on.handle_tick().await);
        assert_eq!(actor_on.session.voice.current_speaker_id, "u1");
        assert_eq!(
            relay_on.speakers.lock().unwrap().last().map(String::as_str),
            Some("u1")
        );
        assert!(
            drain_messages(&mut rx2).iter().any(
                |m| m["type"] == msg_type::VOICE_STATE && m["data"]["currentSpeakerId"] == "u1"
            )
        );

        // Backdate speaker_start past MAX_TALK_TIME -> tick rotates to u2
        actor_on.session.voice.speaker_start =
            Some(Instant::now() - MAX_TALK_TIME - Duration::from_millis(10));
        assert!(actor_on.handle_tick().await);
        assert_eq!(actor_on.session.voice.current_speaker_id, "u2");
        assert_eq!(
            relay_on.speakers.lock().unwrap().last().map(String::as_str),
            Some("u2")
        );
        assert!(
            drain_messages(&mut rx1).iter().any(
                |m| m["type"] == msg_type::VOICE_STATE && m["data"]["currentSpeakerId"] == "u2"
            )
        );
    }

    #[tokio::test]
    async fn three_player_flow_disconnect_deck_consistency_and_win() {
        let cfg = test_config();
        let relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(cfg.turn.clone()));
        let (mut actor, _stop_rx, _exp_rx) =
            make_actor("r_3p", RoomSettings::public_lobby(3, 0), cfg, relay).await;

        let (c1, mut rx1) = make_client(1, "p1", false);
        let (c2, mut rx2) = make_client(2, "p2", false);
        let (c3, mut rx3) = make_client(3, "p3", false);
        actor.handle_join(c1).await.unwrap();
        actor.handle_join(c2).await.unwrap();
        actor.handle_join(c3).await.unwrap();
        assert_eq!(actor.session.game.phase, Phase::Starting);

        // All 3 ready -> starts immediately
        for uid in ["p1", "p2", "p3"] {
            actor
                .handle_action(
                    uid,
                    BaseMessage {
                        msg_type: msg_type::CLIENT_READY.to_string(),
                        seq: None,
                        data: None,
                    },
                )
                .await;
        }
        assert_eq!(actor.session.game.phase, Phase::Thinking);
        actor.session.game.verify_deck_consistency().unwrap();

        // Play -> Pass -> Pass across 3 players discards pile and returns turn to mover
        let order = actor.session.game.turn_order.clone();
        let mover = order[0].clone();
        let p_second = order[1].clone();
        let p_third = order[2].clone();

        let card_id = actor.session.game.player(&mover).unwrap().hand[0]
            .id
            .clone();
        actor
            .handle_action(
                &mover,
                BaseMessage {
                    msg_type: msg_type::PLAY_CARDS.to_string(),
                    seq: None,
                    data: Some(json!({"cardIds": [card_id], "declaredRank": "ace"})),
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Challenging);
        assert_eq!(actor.session.game.active_player_id(), p_second);

        actor
            .handle_action(
                &p_second,
                BaseMessage {
                    msg_type: msg_type::PASS.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Challenging);
        assert_eq!(actor.session.game.active_player_id(), p_third);

        actor
            .handle_action(
                &p_third,
                BaseMessage {
                    msg_type: msg_type::PASS.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Thinking);
        assert_eq!(actor.session.game.pile.len(), 0);
        assert_eq!(actor.session.game.discarded_count, 1);
        assert_eq!(actor.session.game.active_player_id(), mover);
        actor.session.game.verify_deck_consistency().unwrap();

        // Play -> Challenge -> Revealing -> handle_tick resolves challenge cleanly in 3-player flow
        let challenge_card = actor.session.game.player(&mover).unwrap().hand[0].clone();
        actor
            .handle_action(
                &mover,
                BaseMessage {
                    msg_type: msg_type::PLAY_CARDS.to_string(),
                    seq: None,
                    data: Some(json!({
                        "cardIds": [challenge_card.id],
                        "declaredRank": challenge_card.rank.as_str()
                    })),
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Challenging);
        assert_eq!(actor.session.game.active_player_id(), p_second);

        actor
            .handle_action(
                &p_second,
                BaseMessage {
                    msg_type: msg_type::CHALLENGE.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Revealing);
        assert!(actor.challenge_reveal_deadline.is_some());

        actor.challenge_reveal_deadline = Some(Instant::now() - Duration::from_millis(10));
        assert!(actor.handle_tick().await);
        assert_eq!(actor.session.game.phase, Phase::Thinking);
        assert!(actor.challenge_reveal_deadline.is_none());
        assert_eq!(actor.session.game.active_player_id(), mover);
        actor.session.game.verify_deck_consistency().unwrap();

        // Discard/clear pile residue before disconnect test by checking current pile len
        let pile_before_disconnect = actor.session.game.pile.len();

        // Mid-game disconnect + grace period expiry removes player and moves hand to pile
        let third_conn_id = actor.clients.get(&p_third).unwrap().conn_id;
        let third_hand_len = actor.session.game.player(&p_third).unwrap().hand.len();
        actor.handle_disconnect(&p_third, third_conn_id).await;
        assert!(actor.session.game.player(&p_third).unwrap().is_disconnected);

        // Backdate disconnect_times past grace_period -> handle_tick removes p_third
        actor
            .session
            .disconnect_times
            .insert(p_third.clone(), Instant::now() - Duration::from_secs(5));
        assert!(actor.handle_tick().await);
        assert!(actor.session.game.player(&p_third).is_none());
        assert_eq!(
            actor.session.game.pile.len(),
            pile_before_disconnect + third_hand_len
        );
        actor.session.game.verify_deck_consistency().unwrap();

        // Now 2 players remain (mover & p_second); keep deck consistent when setting up final win
        let mover_card = actor
            .session
            .game
            .player_mut(&mover)
            .unwrap()
            .hand
            .remove(0);
        let extra = std::mem::take(&mut actor.session.game.player_mut(&mover).unwrap().hand);
        actor.session.game.pile.extend(extra);
        actor
            .session
            .game
            .player_mut(&mover)
            .unwrap()
            .hand
            .push(mover_card.clone());
        actor.session.game.verify_deck_consistency().unwrap();

        actor
            .handle_action(
                &mover,
                BaseMessage {
                    msg_type: msg_type::PLAY_CARDS.to_string(),
                    seq: None,
                    data: Some(json!({
                        "cardIds": [mover_card.id],
                        "declaredRank": mover_card.rank.as_str()
                    })),
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Challenging);

        actor
            .handle_action(
                &p_second,
                BaseMessage {
                    msg_type: msg_type::PASS.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        assert_eq!(actor.session.game.phase, Phase::Finished);
        assert_eq!(
            actor.session.game.winner_id.as_deref(),
            Some(mover.as_str())
        );

        let _ = (
            drain_messages(&mut rx1),
            drain_messages(&mut rx2),
            drain_messages(&mut rx3),
        );
    }

    #[tokio::test]
    async fn private_room_host_enforcement_reassignment_and_force_close() {
        let cfg = Arc::new(test_config());
        let relay: Arc<dyn VoiceRelay> = Arc::new(NoopVoiceRelay::new(cfg.turn.clone()));
        let db = Database::connect(":memory:").await.unwrap();
        let (stop_tx, mut stop_rx) = mpsc::channel(4);
        let (exp_tx, _exp_rx) = mpsc::channel(8);

        let settings = RoomSettings {
            name: "PrivateCourt".to_string(),
            code: "PRIV01".to_string(),
            password: "secret".to_string(),
            is_private: true,
            host_id: "host1".to_string(),
            max_players: 4,
            boot_amount: 0,
            voice_chat: false,
            spectator_mode: false,
        };
        let handle = spawn_room(
            "r_priv".to_string(),
            settings,
            cfg,
            db,
            relay,
            stop_tx,
            exp_tx,
        );

        assert!(handle.check_password("secret".to_string()).await);
        assert!(!handle.check_password("wrong".to_string()).await);

        let (c_host, mut rx_host) = make_client(1, "host1", false);
        let (c_guest, mut rx_guest) = make_client(2, "guest1", false);
        handle.join(c_host).await.unwrap();
        handle.join(c_guest).await.unwrap();

        // Non-host START_PRIVATE_GAME must be rejected
        handle
            .send_action(
                "guest1".to_string(),
                BaseMessage {
                    msg_type: msg_type::START_PRIVATE_GAME.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;
        let err = tokio::time::timeout(Duration::from_secs(1), async {
            loop {
                let raw = rx_guest.recv().await.unwrap();
                let v: Value = serde_json::from_str(&raw).unwrap();
                if v["type"] == msg_type::ERROR {
                    return v;
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(err["data"]["code"], err_code::GAME_ERROR);
        assert_eq!(handle.get_info().await.unwrap().phase, "lobby");

        // Host disconnects in lobby -> host reassigned to guest1
        handle.disconnect("host1".to_string(), 1).await;
        let updated_info = tokio::time::timeout(Duration::from_secs(1), async {
            loop {
                let raw = rx_guest.recv().await.unwrap();
                let v: Value = serde_json::from_str(&raw).unwrap();
                if v["type"] == msg_type::ROOM_UPDATE && v["data"]["hostId"] == "guest1" {
                    return v;
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(updated_info["data"]["hostId"], "guest1");
        assert_eq!(handle.get_info().await.unwrap().host_id, "guest1");

        // Rejoin host1 as non-host, new host (guest1) starts private game
        let (c_host2, mut rx_host2) = make_client(3, "host1", false);
        handle.join(c_host2).await.unwrap();
        handle
            .send_action(
                "guest1".to_string(),
                BaseMessage {
                    msg_type: msg_type::START_PRIVATE_GAME.to_string(),
                    seq: None,
                    data: None,
                },
            )
            .await;

        let started = tokio::time::timeout(Duration::from_secs(1), async {
            loop {
                let raw = rx_guest.recv().await.unwrap();
                let v: Value = serde_json::from_str(&raw).unwrap();
                if v["type"] == msg_type::GAME_STATE && v["data"]["phase"] == "thinking" {
                    return v;
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(started["data"]["phase"], "thinking");

        // ForceClose notifies clients with SYSTEM_ALERT + ROOM_CLOSED and stops actor
        handle.force_close("Room terminated by test").await;

        let mut got_alert = false;
        let mut got_closed = false;
        let _ = tokio::time::timeout(Duration::from_secs(1), async {
            while !(got_alert && got_closed) {
                if let Some(raw) = rx_host2.recv().await {
                    let v: Value = serde_json::from_str(&raw).unwrap();
                    if v["type"] == msg_type::SYSTEM_ALERT
                        && v["data"]["message"] == "Room terminated by test"
                    {
                        got_alert = true;
                    }
                    if v["type"] == msg_type::ERROR && v["data"]["code"] == err_code::ROOM_CLOSED {
                        got_closed = true;
                    }
                } else {
                    break;
                }
            }
        })
        .await;
        assert!(got_alert);
        assert!(got_closed);

        let stopped_id = tokio::time::timeout(Duration::from_secs(1), stop_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(stopped_id, "r_priv");
        let _ = drain_messages(&mut rx_host);
    }

    #[test]
    fn rank_parse_helper_sanity() {
        assert_eq!(Rank::parse("ace"), Some(Rank::Ace));
        assert_eq!(Rank::parse("ACE"), Some(Rank::Ace));
        assert_eq!(Rank::parse("two"), Some(Rank::Two));
        assert_eq!(Rank::parse("king"), Some(Rank::King));
        assert_eq!(Rank::parse("A"), None);
    }
}
