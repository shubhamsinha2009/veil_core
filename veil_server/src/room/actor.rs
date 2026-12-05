use std::{
    collections::HashMap,
    sync::Arc,
    time::{Duration, Instant},
};

use chrono::Utc;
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
    pub max_players: usize,
    pub boot_amount: i64,
    pub player_count: usize,
    pub client_count: usize,
    pub is_private: bool,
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
    pub is_spectator: bool,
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
    GetInfo {
        reply: oneshot::Sender<RoomInfo>,
    },
    CheckPassword {
        password: String,
        reply: oneshot::Sender<bool>,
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
            config,
            db,
            on_stop,
            expired_sessions,
            event_sequence: 0,
            challenge_reveal_deadline: None,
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
    config: Arc<ServerConfig>,
    db: Database,
    on_stop: mpsc::Sender<String>,
    expired_sessions: mpsc::Sender<String>,
    event_sequence: i64,
    challenge_reveal_deadline: Option<Instant>,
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
                        RoomCommand::GetInfo { reply } => {
                            let _ = reply.send(self.room_info());
                        }
                        RoomCommand::CheckPassword { password, reply } => {
                            let ok = self.session.settings.password.is_empty()
                                || self.session.settings.password == password;
                            let _ = reply.send(ok);
                        }
                        RoomCommand::FillBotsAndStart => {
                            self.handle_bot_backfill();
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
        for c in self.clients.values() {
            let _ = c.tx.try_send(closed.clone());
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

        if !is_rejoining && !client.is_spectator {
            let boot = self.session.settings.boot_amount;
            if boot > 0 {
                self.db.buffer_coin_update(&client.user_id, -boot).await;
            }
        }

        let uid = client.user_id.clone();
        let is_spectator = client.is_spectator;
        let player_name = default_player_name(&uid, &client.name);
        let avatar_url = client.avatar_url.clone();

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
                    .add_player(uid.clone(), player_name, avatar_url)
            {
                let boot = self.session.settings.boot_amount;
                if boot > 0 {
                    self.db.buffer_coin_update(&uid, boot).await;
                }
                warn!(
                    "Error adding player {} to room {}: {}",
                    uid, self.session.id, e
                );
            }

            if !self.session.settings.is_private
                && self.session.game.players.len() >= self.session.settings.max_players
                && self.session.game.phase == Phase::Lobby
            {
                self.session.game.phase = Phase::Starting;
                self.session.game.start_time =
                    Utc::now().timestamp() + self.config.start_game_delay_secs;
                self.check_all_players_ready();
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
                self.check_all_players_ready();
                return;
            }
            _ => {}
        }

        let result = self.session.handle_action(user_id, &msg);
        if let Some(err) = result.error {
            self.send_error(user_id, err_code::GAME_ERROR, &err);
            return;
        }

        if msg.msg_type == msg_type::CHALLENGE && result.broadcast_state {
            self.broadcast_state();
            self.challenge_reveal_deadline =
                Some(Instant::now() + self.config.challenge_reveal_delay);
            return;
        }

        if msg.msg_type == msg_type::LEAVE_ROOM {
            let _ = self.expired_sessions.try_send(user_id.to_string());
            self.clients.remove(user_id);
        }

        if msg.msg_type == msg_type::PLAY_CARDS
            && let Err(e) = self.session.game.verify_deck_consistency()
        {
            error!("CRITICAL ANTI-CHEAT in room {}: {}", self.session.id, e);
        }

        if let Some(evt) = result.broadcast_event {
            self.broadcast_action(&evt.event_type, evt.payload);
        }
        if result.broadcast_state {
            self.broadcast_state();
        }
        if self.session.settings.is_private && msg.msg_type == msg_type::START_PRIVATE_GAME {
            self.broadcast_room_info();
        }

        self.maybe_record_finished_match().await;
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
                let challenger_id = self.session.game.active_player_id().to_string();
                self.session.game.resolve_challenge(&challenger_id);
                if let Err(e) = self.session.game.verify_deck_consistency() {
                    error!("CRITICAL ANTI-CHEAT in room {}: {}", self.session.id, e);
                }
                self.broadcast_state();
                self.maybe_record_finished_match().await;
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
            if let Err(e) = self.session.game.start() {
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
            let turn_timeout = self
                .session
                .settings
                .turn_timeout_secs
                .unwrap_or(self.config.turn_timeout_secs);
            let elapsed = Utc::now().timestamp() - self.session.game.turn_start_time;
            if elapsed > turn_timeout && self.session.game.handle_turn_timeout() {
                self.broadcast_state();
                self.maybe_record_finished_match().await;
            }
        }

        // 5. Optional bot turn execution
        if self.tick_count == 0
            && (self.config.enable_bot_players || self.session.settings.is_bot_match)
        {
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
            self.session.remove_player(&pid);
            let _ = self.expired_sessions.try_send(pid);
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

    fn check_all_players_ready(&mut self) {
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
            if let Err(e) = self.session.game.start() {
                warn!(
                    "Failed to start game on all-ready in {}: {}",
                    self.session.id, e
                );
                self.session.game.phase = Phase::Lobby;
            }
            self.broadcast_state();
        }
    }

    fn handle_bot_backfill(&mut self) {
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
        if self.session.game.players.len() >= 2 && self.session.game.start().is_ok() {
            self.broadcast_state();
        }
    }

    async fn maybe_execute_bot_turn(&mut self) {
        if !matches!(
            self.session.game.phase,
            Phase::Thinking | Phase::Challenging
        ) {
            return;
        }
        let active_id = self.session.game.active_player_id().to_string();
        let is_bot = self
            .session
            .game
            .player(&active_id)
            .is_some_and(|p| p.is_bot);
        if !is_bot {
            return;
        }
        if self.session.game.phase == Phase::Challenging {
            let _ = self.session.game.pass(&active_id);
        } else if let Some(card) = self
            .session
            .game
            .player(&active_id)
            .and_then(|p| p.hand.first().cloned())
        {
            let rank = self.session.game.declared_rank.unwrap_or(card.rank);
            let _ = self.session.game.play_cards(&active_id, &[card.id], rank);
        }
        self.broadcast_state();
        self.maybe_record_finished_match().await;
    }

    async fn maybe_record_finished_match(&mut self) {
        if self.match_recorded || self.session.game.phase != Phase::Finished {
            return;
        }
        self.match_recorded = true;
        if self.session.settings.is_bot_match {
            return;
        }

        let winner_id = self.session.game.winner_id.clone().unwrap_or_default();
        let boot = self.session.settings.boot_amount;
        let pot = boot * (self.session.game.players.len() as i64);
        let player_ids: Vec<String> = self
            .session
            .game
            .players
            .iter()
            .filter(|p| !p.is_bot)
            .map(|p| p.id.clone())
            .collect();

        let mut stats_map = serde_json::Map::new();
        for p in &self.session.game.players {
            stats_map.insert(
                p.id.clone(),
                serde_json::to_value(&p.stats).unwrap_or(Value::Null),
            );
        }

        let duration_sec = if self.session.game.start_time > 0 {
            (Utc::now().timestamp() - self.session.game.start_time).max(0)
        } else {
            0
        };

        let match_id = format!("{}_{}", self.session.id, Utc::now().timestamp());
        let db = self.db.clone();
        let input = MatchResultInput {
            match_id,
            player_ids: player_ids.clone(),
            winner_id,
            duration_sec,
            pot_amount: pot,
            ended_at: Utc::now(),
            metadata: Value::Object(stats_map),
        };

        tokio::spawn(async move {
            if let Err(e) = db.save_match_result(input).await {
                error!("Failed to record match result: {}", e);
            }
        });

        self.broadcast_stats().await;
    }

    fn broadcast_action(&mut self, action: &str, data: Value) {
        self.event_sequence += 1;
        let payload = envelope(
            msg_type::GAME_ACTION,
            json!({
                "action": action,
                "data": data,
                "timestamp": Utc::now().timestamp(),
                "sequence": self.event_sequence,
            }),
        );
        for c in self.clients.values() {
            let _ = c.tx.try_send(payload.clone());
        }
    }

    async fn broadcast_stats(&self) {
        let client_list: Vec<(String, mpsc::Sender<String>)> = self
            .clients
            .iter()
            .map(|(uid, c)| (uid.clone(), c.tx.clone()))
            .collect();
        let db = self.db.clone();
        tokio::spawn(async move {
            for (uid, tx) in client_list {
                if let Ok(u) = db.get_or_create_user(&uid, "").await {
                    let _ = tx.try_send(envelope(msg_type::STATS_UPDATE, u.to_stats_dto()));
                }
            }
        });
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
        base.insert("pileCount".to_string(), json!(g.pile.len()));
        base.insert("activePlayerId".to_string(), json!(g.active_player_id()));
        base.insert("declaredRank".to_string(), json!(g.declared_rank));
        base.insert("lastEvent".to_string(), json!(g.last_event));
        base.insert("lastEventId".to_string(), json!(g.last_event_id));
        base.insert("lastEventActorId".to_string(), json!(g.last_event_actor_id));
        base.insert(
            "lastEventCardCount".to_string(),
            json!(g.last_event_card_count),
        );
        base.insert("gameLog".to_string(), json!(g.game_log));
        base.insert("createdAt".to_string(), json!(self.session.created_at));
        base.insert("winnerId".to_string(), json!(g.winner_id));

        if matches!(g.phase, Phase::Revealing | Phase::Finished) {
            base.insert(
                "isBluffSuccessful".to_string(),
                json!(g.is_bluff_successful),
            );
        }

        if let Some(last) = &g.last_move {
            let mut move_obj = serde_json::Map::new();
            move_obj.insert("playerId".to_string(), json!(last.player_id));
            move_obj.insert("declaredRank".to_string(), json!(last.declared_rank));
            if matches!(g.phase, Phase::Revealing | Phase::Finished) {
                move_obj.insert("actualCards".to_string(), json!(last.actual_cards));
            }
            base.insert("lastMove".to_string(), Value::Object(move_obj));
        }

        for client in self.clients.values() {
            let participants = g.participants_view(&client.user_id);
            let mut view = base.clone();
            view.insert("participants".to_string(), json!(participants));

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
            let info = json!({
                "roomCode": s.settings.code,
                "roomName": s.settings.name,
                "hostId": s.settings.host_id,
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
        RoomInfo {
            id: self.session.id.clone(),
            room_code: self.session.settings.code.clone(),
            room_name: self.session.settings.name.clone(),
            host_id: self.session.settings.host_id.clone(),
            max_players: self.session.settings.max_players,
            boot_amount: self.session.settings.boot_amount,
            player_count: self.session.game.players.len(),
            client_count: self.clients.len(),
            is_private: self.session.settings.is_private,
            phase: self.session.game.phase.as_str().to_string(),
            player_ids: self.clients.keys().cloned().collect(),
            created_at: self.session.created_at,
        }
    }
}
