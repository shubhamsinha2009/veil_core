use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

use serde::Serialize;
use serde_json::Value;

use crate::config::TurnConfig;

pub const MAX_TALK_TIME: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceState {
    pub current_speaker_id: String,
    pub queue: VecDeque<String>,
    #[serde(skip)]
    pub speaker_start: Option<Instant>,
    pub time_remaining_s: i64,
    pub is_premium: bool,
    pub version: u64,
}

impl Default for VoiceState {
    fn default() -> Self {
        Self::new()
    }
}

impl VoiceState {
    pub fn new() -> Self {
        Self {
            current_speaker_id: String::new(),
            queue: VecDeque::new(),
            speaker_start: None,
            time_remaining_s: 0,
            is_premium: false,
            version: 1,
        }
    }

    pub fn request_mic(&mut self, client_id: &str) {
        if self.current_speaker_id == client_id || self.queue.iter().any(|id| id == client_id) {
            return;
        }
        self.queue.push_back(client_id.to_string());
        self.version += 1;
    }

    pub fn release_mic(&mut self, client_id: &str) {
        if self.current_speaker_id == client_id {
            self.next_speaker();
            self.version += 1;
            return;
        }
        let before = self.queue.len();
        self.queue.retain(|id| id != client_id);
        if self.queue.len() != before {
            self.version += 1;
        }
    }

    pub fn tick(&mut self) -> bool {
        if self.current_speaker_id.is_empty() && !self.queue.is_empty() {
            self.next_speaker();
            self.version += 1;
            return true;
        }

        if !self.current_speaker_id.is_empty()
            && let Some(start) = self.speaker_start
        {
            let elapsed = start.elapsed();
            if elapsed >= MAX_TALK_TIME {
                self.next_speaker();
                self.version += 1;
                return true;
            }
            let remaining_int = (MAX_TALK_TIME - elapsed).as_secs() as i64 + 1;
            if remaining_int != self.time_remaining_s {
                self.time_remaining_s = remaining_int;
                self.version += 1;
                return true;
            }
        }
        false
    }

    fn next_speaker(&mut self) {
        self.current_speaker_id.clear();
        self.time_remaining_s = 0;
        self.speaker_start = None;

        if let Some(next) = self.queue.pop_front() {
            self.current_speaker_id = next;
            self.speaker_start = Some(Instant::now());
            self.time_remaining_s = MAX_TALK_TIME.as_secs() as i64;
        }
    }
}

pub trait VoiceRelay: Send + Sync {
    fn handle_offer(&self, user_id: &str, offer: Value) -> Option<Value>;
    fn handle_ice(&self, user_id: &str, candidate: Value);
    fn set_speaker(&self, speaker_id: &str);
    fn ice_servers(&self) -> Vec<Value>;
}

pub struct NoopVoiceRelay {
    turn: TurnConfig,
}

impl NoopVoiceRelay {
    pub fn new(turn: TurnConfig) -> Self {
        Self { turn }
    }
}

impl VoiceRelay for NoopVoiceRelay {
    fn handle_offer(&self, _user_id: &str, _offer: Value) -> Option<Value> {
        None
    }

    fn handle_ice(&self, _user_id: &str, _candidate: Value) {}

    fn set_speaker(&self, _speaker_id: &str) {}

    fn ice_servers(&self) -> Vec<Value> {
        let mut servers = vec![serde_json::json!({ "urls": self.turn.stun_url })];
        if let Some(url) = &self.turn.turn_url {
            servers.push(serde_json::json!({
                "urls": url,
                "username": self.turn.turn_username,
                "credential": self.turn.turn_credential,
            }));
        }
        servers
    }
}
