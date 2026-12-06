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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn voice_state_defaults_are_idle() {
        let state = VoiceState::default();
        assert!(state.current_speaker_id.is_empty());
        assert!(state.queue.is_empty());
        assert!(state.speaker_start.is_none());
        assert_eq!(state.time_remaining_s, 0);
        assert!(!state.is_premium);
        assert_eq!(state.version, 1);
    }

    #[test]
    fn request_mic_enforces_fifo_and_deduplicates() {
        let mut state = VoiceState::new();

        state.request_mic("u1");
        assert_eq!(state.queue, VecDeque::from(["u1".to_string()]));
        assert_eq!(state.version, 2);

        // Duplicate in queue is ignored
        state.request_mic("u1");
        assert_eq!(state.queue, VecDeque::from(["u1".to_string()]));
        assert_eq!(state.version, 2);

        state.request_mic("u2");
        assert_eq!(
            state.queue,
            VecDeque::from(["u1".to_string(), "u2".to_string()])
        );
        assert_eq!(state.version, 3);

        // Promote u1 to active speaker via tick
        assert!(state.tick());
        assert_eq!(state.current_speaker_id, "u1");
        assert_eq!(state.queue, VecDeque::from(["u2".to_string()]));
        assert_eq!(state.version, 4);

        // Request by current speaker is ignored
        state.request_mic("u1");
        assert_eq!(state.queue, VecDeque::from(["u2".to_string()]));
        assert_eq!(state.version, 4);
    }

    #[test]
    fn release_mic_removes_queued_or_rotates_speaker_and_clears_when_empty() {
        let mut state = VoiceState::new();
        state.request_mic("u1");
        state.request_mic("u2");
        state.request_mic("u3");
        assert!(state.tick());
        assert_eq!(state.current_speaker_id, "u1");

        // Releasing queued user u2 removes only u2
        let v_before = state.version;
        state.release_mic("u2");
        assert_eq!(state.current_speaker_id, "u1");
        assert_eq!(state.queue, VecDeque::from(["u3".to_string()]));
        assert_eq!(state.version, v_before + 1);

        // Releasing unknown user does not change version
        state.release_mic("unknown");
        assert_eq!(state.version, v_before + 1);

        // Releasing active speaker rotates to u3
        state.release_mic("u1");
        assert_eq!(state.current_speaker_id, "u3");
        assert!(state.queue.is_empty());
        assert!(state.speaker_start.is_some());
        assert_eq!(state.time_remaining_s, MAX_TALK_TIME.as_secs() as i64);
        assert_eq!(state.version, v_before + 2);

        // Releasing last speaker clears active state
        state.release_mic("u3");
        assert!(state.current_speaker_id.is_empty());
        assert!(state.speaker_start.is_none());
        assert_eq!(state.time_remaining_s, 0);
        assert_eq!(state.version, v_before + 3);
    }

    #[test]
    fn tick_promotes_idle_decrements_time_and_rotates_after_max_talk_time() {
        let mut state = VoiceState::new();
        // Idle with empty queue -> false
        assert!(!state.tick());
        assert_eq!(state.version, 1);

        state.request_mic("u1");
        state.request_mic("u2");
        assert!(state.tick());
        assert_eq!(state.current_speaker_id, "u1");
        assert_eq!(state.time_remaining_s, MAX_TALK_TIME.as_secs() as i64);

        // Backdate speaker_start by 2s to test countdown decrement deterministically
        state.speaker_start = Some(Instant::now() - Duration::from_secs(2));
        let v_before = state.version;
        assert!(state.tick());
        assert!(state.time_remaining_s < MAX_TALK_TIME.as_secs() as i64);
        assert!(state.time_remaining_s >= 2);
        assert_eq!(state.version, v_before + 1);

        // Immediate second tick within the same second returns false
        assert!(!state.tick());
        assert_eq!(state.version, v_before + 1);

        // Backdate past MAX_TALK_TIME to trigger auto-rotation to u2
        state.speaker_start = Some(Instant::now() - MAX_TALK_TIME - Duration::from_millis(10));
        assert!(state.tick());
        assert_eq!(state.current_speaker_id, "u2");
        assert!(state.queue.is_empty());
        assert_eq!(state.time_remaining_s, MAX_TALK_TIME.as_secs() as i64);
        assert_eq!(state.version, v_before + 2);

        // Backdate u2 past MAX_TALK_TIME -> clears speaker when queue is empty
        state.speaker_start = Some(Instant::now() - MAX_TALK_TIME - Duration::from_millis(10));
        assert!(state.tick());
        assert!(state.current_speaker_id.is_empty());
        assert!(state.speaker_start.is_none());
        assert_eq!(state.time_remaining_s, 0);
    }

    #[test]
    fn noop_voice_relay_handles_signals_and_ice_servers() {
        let stun_only = NoopVoiceRelay::new(TurnConfig {
            stun_url: "stun:stun.example.com:3478".to_string(),
            turn_url: None,
            turn_username: None,
            turn_credential: None,
        });
        assert!(
            stun_only
                .handle_offer("u1", serde_json::json!({ "sdp": "v=0", "type": "offer" }))
                .is_none()
        );
        stun_only.handle_ice("u1", serde_json::json!({ "candidate": "cand" }));
        stun_only.set_speaker("u1");

        let stun_servers = stun_only.ice_servers();
        assert_eq!(stun_servers.len(), 1);
        assert_eq!(stun_servers[0]["urls"], "stun:stun.example.com:3478");

        let with_turn = NoopVoiceRelay::new(TurnConfig {
            stun_url: "stun:stun.example.com:3478".to_string(),
            turn_url: Some("turn:turn.example.com:3478".to_string()),
            turn_username: Some("alice".to_string()),
            turn_credential: Some("secret".to_string()),
        });
        let turn_servers = with_turn.ice_servers();
        assert_eq!(turn_servers.len(), 2);
        assert_eq!(turn_servers[0]["urls"], "stun:stun.example.com:3478");
        assert_eq!(turn_servers[1]["urls"], "turn:turn.example.com:3478");
        assert_eq!(turn_servers[1]["username"], "alice");
        assert_eq!(turn_servers[1]["credential"], "secret");
    }
}
