use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::Instant,
};

use chrono::Utc;
use serde_json::{Value, json};

use crate::{
    game::{Game, Phase, Rank, VoiceRelay, VoiceState},
    protocol::{BaseMessage, ChatMessage, EmojiMessage, PlayCardsMessage, TypingMessage, msg_type},
};

#[derive(Debug, Clone)]
pub struct RoomSettings {
    pub name: String,
    pub code: String,
    pub password: String,
    pub is_private: bool,
    pub is_bot_match: bool,
    pub host_id: String,
    pub max_players: usize,
    pub boot_amount: i64,
    pub voice_chat: bool,
    pub spectator_mode: bool,
    pub turn_timeout_secs: Option<i64>,
}

impl RoomSettings {
    pub fn public_lobby(max_players: usize, boot_amount: i64) -> Self {
        Self {
            name: String::new(),
            code: String::new(),
            password: String::new(),
            is_private: false,
            is_bot_match: false,
            host_id: String::new(),
            max_players: max_players.clamp(2, 10),
            boot_amount: boot_amount.max(0),
            voice_chat: false,
            spectator_mode: false,
            turn_timeout_secs: None,
        }
    }

    pub fn bot_match(host_id: String, max_players: usize, turn_timeout_secs: i64) -> Self {
        Self {
            name: "Bot Match".to_string(),
            code: String::new(),
            password: String::new(),
            is_private: true,
            is_bot_match: true,
            host_id,
            max_players: max_players.clamp(2, 10),
            boot_amount: 0,
            voice_chat: false,
            spectator_mode: false,
            turn_timeout_secs: Some(turn_timeout_secs.clamp(1, 60)),
        }
    }
}

pub struct BroadcastEvent {
    pub event_type: String,
    pub payload: Value,
}

#[derive(Default)]
pub struct ActionResult {
    pub broadcast_state: bool,
    pub broadcast_event: Option<BroadcastEvent>,
    pub error: Option<String>,
}

pub struct Session {
    pub id: String,
    pub game: Game,
    pub settings: RoomSettings,
    pub voice: VoiceState,
    pub voice_relay: Arc<dyn VoiceRelay>,
    pub disconnect_times: HashMap<String, Instant>,
    pub ready_clients: HashSet<String>,
    pub created_at: i64,
    pub last_full_sync: Instant,
}

impl Session {
    pub fn new(
        id: impl Into<String>,
        settings: RoomSettings,
        voice_relay: Arc<dyn VoiceRelay>,
    ) -> Self {
        let max_players = settings.max_players;
        Self {
            id: id.into(),
            game: Game::new(max_players),
            settings,
            voice: VoiceState::new(),
            voice_relay,
            disconnect_times: HashMap::new(),
            ready_clients: HashSet::new(),
            created_at: Utc::now().timestamp(),
            last_full_sync: Instant::now(),
        }
    }

    pub fn is_full(&self) -> bool {
        self.game.players.len() >= self.settings.max_players
    }

    pub fn remove_player(&mut self, id: &str) {
        self.game.remove_player(id);
        self.disconnect_times.remove(id);
        self.ready_clients.remove(id);
        self.voice.release_mic(id);
    }

    pub fn handle_action(&mut self, player_id: &str, msg: &BaseMessage) -> ActionResult {
        let data = msg.data.clone().unwrap_or(Value::Null);

        match msg.msg_type.as_str() {
            msg_type::PLAY_CARDS => {
                let Ok(payload) = serde_json::from_value::<PlayCardsMessage>(data) else {
                    return ActionResult {
                        error: Some("invalid playCards payload".to_string()),
                        ..Default::default()
                    };
                };
                let Some(rank) = Rank::parse(&payload.declared_rank) else {
                    return ActionResult {
                        error: Some("invalid rank".to_string()),
                        ..Default::default()
                    };
                };
                let count = payload.card_ids.len();
                if let Err(e) = self.game.play_cards(player_id, &payload.card_ids, rank) {
                    return ActionResult {
                        error: Some(e.to_string()),
                        ..Default::default()
                    };
                }
                let player_new_count = self
                    .game
                    .player(player_id)
                    .map(|p| p.hand.len())
                    .unwrap_or(0);

                ActionResult {
                    broadcast_state: true,
                    broadcast_event: Some(BroadcastEvent {
                        event_type: "PLAY_CARDS".to_string(),
                        payload: json!({
                            "playerId": player_id,
                            "count": count,
                            "declaredRank": payload.declared_rank,
                            "newPileCount": self.game.pile.len(),
                            "nextPlayerId": self.game.active_player_id(),
                            "playerNewCardCount": player_new_count,
                            "turnStartTime": self.game.turn_start_time,
                        }),
                    }),
                    error: None,
                }
            }

            msg_type::PASS => {
                if let Err(e) = self.game.pass(player_id) {
                    return ActionResult {
                        error: Some(e.to_string()),
                        ..Default::default()
                    };
                }
                if self.game.last_event.as_deref() == Some("pileDiscarded")
                    || self.game.phase == Phase::Finished
                {
                    return ActionResult {
                        broadcast_state: true,
                        ..Default::default()
                    };
                }
                ActionResult {
                    broadcast_state: true,
                    broadcast_event: Some(BroadcastEvent {
                        event_type: "PASS".to_string(),
                        payload: json!({
                            "playerId": player_id,
                            "nextPlayerId": self.game.active_player_id(),
                            "turnStartTime": self.game.turn_start_time,
                        }),
                    }),
                    error: None,
                }
            }

            msg_type::CHALLENGE => match self.game.challenge(player_id) {
                Ok(_) => ActionResult {
                    broadcast_state: true,
                    ..Default::default()
                },
                Err(e) => ActionResult {
                    error: Some(e.to_string()),
                    ..Default::default()
                },
            },

            msg_type::CHAT => {
                let Ok(payload) = serde_json::from_value::<ChatMessage>(data) else {
                    return ActionResult::default();
                };
                let name = self
                    .game
                    .player(player_id)
                    .map(|p| p.name.clone())
                    .unwrap_or_else(|| format!("Player {player_id}"));
                ActionResult {
                    broadcast_event: Some(BroadcastEvent {
                        event_type: msg_type::CHAT.to_string(),
                        payload: json!({
                            "senderId": player_id,
                            "senderName": name,
                            "message": payload.message,
                            "time": Utc::now().timestamp(),
                        }),
                    }),
                    ..Default::default()
                }
            }

            msg_type::EMOJI => {
                let Ok(payload) = serde_json::from_value::<EmojiMessage>(data) else {
                    return ActionResult::default();
                };
                ActionResult {
                    broadcast_event: Some(BroadcastEvent {
                        event_type: msg_type::EMOJI.to_string(),
                        payload: json!({
                            "senderId": player_id,
                            "emojiId": payload.emoji_id,
                        }),
                    }),
                    ..Default::default()
                }
            }

            msg_type::TYPING => {
                let Ok(payload) = serde_json::from_value::<TypingMessage>(data) else {
                    return ActionResult::default();
                };
                ActionResult {
                    broadcast_event: Some(BroadcastEvent {
                        event_type: msg_type::TYPING.to_string(),
                        payload: json!({
                            "senderId": player_id,
                            "isTyping": payload.is_typing,
                        }),
                    }),
                    ..Default::default()
                }
            }

            msg_type::LEAVE_ROOM => {
                self.remove_player(player_id);
                ActionResult {
                    broadcast_state: true,
                    ..Default::default()
                }
            }

            msg_type::START_GAME | msg_type::START_PRIVATE_GAME => {
                if self.game.phase == Phase::Lobby {
                    if self.settings.is_private && player_id != self.settings.host_id {
                        return ActionResult {
                            error: Some("only host can start the game".to_string()),
                            ..Default::default()
                        };
                    }
                    if let Err(e) = self.game.start() {
                        return ActionResult {
                            error: Some(e.to_string()),
                            ..Default::default()
                        };
                    }
                    return ActionResult {
                        broadcast_state: true,
                        ..Default::default()
                    };
                }
                ActionResult::default()
            }

            _ => ActionResult::default(),
        }
    }
}
