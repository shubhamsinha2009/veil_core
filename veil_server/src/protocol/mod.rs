use serde::{Deserialize, Serialize};
use serde_json::Value;

pub mod msg_type {
    // Client -> Server
    pub const AUTH: &str = "AUTH";
    pub const PLAY_CARDS: &str = "PLAY_CARDS";
    pub const PASS: &str = "PASS";
    pub const CHALLENGE: &str = "CHALLENGE";
    pub const START_GAME: &str = "START_GAME";
    pub const UPDATE_NAME: &str = "UPDATE_NAME";
    pub const UPDATE_AVATAR: &str = "UPDATE_AVATAR";
    pub const REFILL_COINS: &str = "REFILL_COINS";
    pub const DELETE_ACCOUNT: &str = "DELETE_ACCOUNT";
    pub const JOIN_ROOM: &str = "JOIN_ROOM";
    pub const START_BOT_MATCH: &str = "START_BOT_MATCH";
    pub const CANCEL_MATCHMAKING: &str = "CANCEL_MATCHMAKING";

    // Private Room (Client -> Server)
    pub const CREATE_PRIVATE_ROOM: &str = "CREATE_PRIVATE_ROOM";
    pub const JOIN_PRIVATE_ROOM: &str = "JOIN_PRIVATE_ROOM";
    pub const START_PRIVATE_GAME: &str = "START_PRIVATE_GAME";
    pub const LEAVE_ROOM: &str = "LEAVE_ROOM";
    pub const CLIENT_READY: &str = "CLIENT_READY";

    // Server -> Client
    pub const AUTH_OK: &str = "AUTH_OK";
    pub const AUTH_FAIL: &str = "AUTH_FAIL";
    pub const STATS_UPDATE: &str = "STATS_UPDATE";
    pub const GAME_STATE: &str = "GAME_STATE";
    pub const GAME_ACTION: &str = "GAME_ACTION";
    pub const SYSTEM_ALERT: &str = "SYSTEM_ALERT";
    pub const ERROR: &str = "ERROR";

    // Private Room (Server -> Client)
    pub const ROOM_CREATED: &str = "ROOM_CREATED";
    pub const ROOM_JOINED: &str = "ROOM_JOINED";
    pub const ROOM_UPDATE: &str = "ROOM_UPDATE";

    // Leaderboard
    pub const LEADERBOARD_GET: &str = "LEADERBOARD_GET";
    pub const LEADERBOARD_DATA: &str = "LEADERBOARD_DATA";
    pub const LEADERBOARD_MY_RANK: &str = "LEADERBOARD_MY_RANK";

    // Social / Friends
    pub const FRIEND_REQUEST: &str = "FRIEND_REQUEST";
    pub const FRIEND_ACCEPT: &str = "FRIEND_ACCEPT";
    pub const FRIEND_DECLINE: &str = "FRIEND_DECLINE";
    pub const FRIEND_REMOVE: &str = "FRIEND_REMOVE";
    pub const FRIEND_LIST: &str = "FRIEND_LIST";

    // Voice
    pub const VOICE_RAISE_HAND: &str = "VOICE_RAISE_HAND";
    pub const VOICE_STATE: &str = "VOICE_STATE";
    pub const VOICE_SDP: &str = "VOICE_SDP";
    pub const VOICE_ICE: &str = "VOICE_ICE";

    // Daily Challenges
    pub const CHALLENGES_GET: &str = "CHALLENGES_GET";
    pub const CHALLENGES_DATA: &str = "CHALLENGES_DATA";
    pub const CHALLENGE_CLAIM: &str = "CHALLENGE_CLAIM";
    pub const CHALLENGE_CLAIM_OK: &str = "CHALLENGE_CLAIM_OK";

    // Social / Chat / Misc
    pub const CHAT: &str = "CHAT";
    pub const EMOJI: &str = "EMOJI";
    pub const TYPING: &str = "TYPING";
    pub const REPORT_USER: &str = "REPORT_USER";
    pub const BLOCK_USER: &str = "BLOCK_USER";
    pub const UPDATE_FCM: &str = "UPDATE_FCM";
    pub const PING: &str = "PING";
    pub const PONG: &str = "PONG";

    // Match History
    pub const MATCH_HISTORY_GET: &str = "MATCH_HISTORY_GET";
    pub const MATCH_HISTORY_DATA: &str = "MATCH_HISTORY_DATA";
}

pub mod err_code {
    pub const AUTH_FAILED: &str = "AUTH_FAILED";
    pub const AUTH_TIMEOUT: &str = "AUTH_TIMEOUT";
    pub const GAME_ERROR: &str = "GAME_ERROR";
    pub const INVALID_MSG: &str = "INVALID_MESSAGE";
    pub const RATE_LIMITED: &str = "RATE_LIMITED";
    pub const REFILL_DENIED: &str = "REFILL_DENIED";
    pub const DELETE_FAILED: &str = "DELETE_FAILED";
    pub const ROOM_NOT_FOUND: &str = "ROOM_NOT_FOUND";
    pub const ACCESS_DENIED: &str = "ACCESS_DENIED";
    pub const USER_BANNED: &str = "USER_BANNED";
    pub const ACCOUNT_DELETED: &str = "ACCOUNT_DELETED";
    pub const NO_ROOM: &str = "NO_ROOM";
    pub const ALREADY_IN_ROOM: &str = "ALREADY_IN_ROOM";
    pub const INVALID_PASS: &str = "INVALID_PASSWORD";
    pub const ROOM_FULL: &str = "ROOM_FULL";
    pub const FEATURE_OFF: &str = "FEATURE_DISABLED";
    pub const CHALLENGE_ERR: &str = "CHALLENGE_ERROR";
    pub const CLAIM_ERR: &str = "CLAIM_ERROR";
    pub const LOW_BALANCE: &str = "INSUFFICIENT_FUNDS";
    pub const KICKED: &str = "KICKED";
    pub const ROOM_CLOSED: &str = "ROOM_CLOSED";
    pub const LOBBY_TIMEOUT: &str = "LOBBY_TIMEOUT";
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct BaseMessage {
    #[serde(rename = "type")]
    pub msg_type: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seq: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct AuthMessage {
    pub token: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub avatar_url: String,
    #[serde(default, alias = "fcmToken")]
    pub fcm_token: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct UpdateNameMessage {
    pub name: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct UpdateAvatarMessage {
    pub avatar_url: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlayCardsMessage {
    pub card_ids: Vec<String>,
    pub declared_rank: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ChatMessage {
    pub message: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EmojiMessage {
    pub emoji_id: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TypingMessage {
    pub is_typing: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReportUserMessage {
    #[serde(alias = "target_id")]
    pub target_id: String,
    #[serde(default)]
    pub reason: String,
    #[serde(default, alias = "room_id")]
    pub room_id: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BlockUserMessage {
    #[serde(alias = "target_id")]
    pub target_id: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreatePrivateRoomMessage {
    pub room_name: String,
    #[serde(default)]
    pub password: String,
    #[serde(default = "default_max_players")]
    pub max_players: usize,
    #[serde(default)]
    pub boot_amount: f64,
    #[serde(default)]
    pub voice_chat: bool,
    #[serde(default)]
    pub spectator_mode: bool,
}

fn default_max_players() -> usize {
    5
}

fn default_bot_thinking_time() -> i64 {
    10
}

#[derive(Debug, Clone, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct StartBotMatchMessage {
    #[serde(default = "default_max_players")]
    pub player_count: usize,
    #[serde(default = "default_bot_thinking_time")]
    pub thinking_time_s: i64,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JoinPrivateRoomMessage {
    pub room_code: String,
    #[serde(default)]
    pub password: String,
    #[serde(default)]
    pub is_spectator: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct ErrorPayload {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UserStatsDto {
    pub user_id: String,
    pub name: String,
    pub avatar_url: String,
    pub rank: String,
    pub coins: i64,
    pub games_played: i64,
    pub wins: i64,
    pub losses: i64,
}

pub fn envelope<T: Serialize>(msg_type: &str, payload: T) -> String {
    serde_json::json!({
        "type": msg_type,
        "data": payload,
    })
    .to_string()
}

pub fn envelope_empty(msg_type: &str) -> String {
    serde_json::json!({
        "type": msg_type,
    })
    .to_string()
}

pub fn error_envelope(code: &str, message: &str) -> String {
    envelope(
        msg_type::ERROR,
        ErrorPayload {
            code: code.to_string(),
            message: message.to_string(),
        },
    )
}

pub fn is_valid_game_message_type(msg_type: &str) -> bool {
    matches!(
        msg_type,
        msg_type::PLAY_CARDS
            | msg_type::PASS
            | msg_type::CHALLENGE
            | msg_type::VOICE_RAISE_HAND
            | msg_type::VOICE_SDP
            | msg_type::VOICE_ICE
            | msg_type::START_GAME
            | msg_type::START_PRIVATE_GAME
            | msg_type::CHAT
            | msg_type::EMOJI
            | msg_type::TYPING
            | msg_type::LEAVE_ROOM
            | msg_type::CLIENT_READY
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn envelope_helpers_serialize_expected_shape() {
        let env_json: Value = serde_json::from_str(&envelope(
            msg_type::AUTH_OK,
            serde_json::json!({"id": "u1"}),
        ))
        .unwrap();
        assert_eq!(env_json["type"], msg_type::AUTH_OK);
        assert_eq!(env_json["data"]["id"], "u1");

        let empty_json: Value = serde_json::from_str(&envelope_empty(msg_type::PONG)).unwrap();
        assert_eq!(empty_json["type"], msg_type::PONG);
        assert!(empty_json.get("data").is_none());

        let err_json: Value =
            serde_json::from_str(&error_envelope(err_code::ACCESS_DENIED, "Denied")).unwrap();
        assert_eq!(err_json["type"], msg_type::ERROR);
        assert_eq!(err_json["data"]["code"], err_code::ACCESS_DENIED);
        assert_eq!(err_json["data"]["message"], "Denied");
    }

    #[test]
    fn create_and_join_private_room_defaults_and_camel_case() {
        let create: CreatePrivateRoomMessage =
            serde_json::from_str(r#"{"roomName":"VIP","bootAmount":50.0}"#).unwrap();
        assert_eq!(create.room_name, "VIP");
        assert_eq!(create.max_players, 5);
        assert_eq!(create.password, "");
        assert!(!create.voice_chat);
        assert!(!create.spectator_mode);

        let join: JoinPrivateRoomMessage = serde_json::from_str(r#"{"roomCode":"ABCD"}"#).unwrap();
        assert_eq!(join.room_code, "ABCD");
        assert!(!join.is_spectator);
    }

    #[test]
    fn play_cards_requires_camel_case_fields_and_rejects_missing() {
        let parsed: PlayCardsMessage =
            serde_json::from_str(r#"{"cardIds":["ace_of_spades"],"declaredRank":"ace"}"#).unwrap();
        assert_eq!(parsed.card_ids, vec!["ace_of_spades"]);
        assert_eq!(parsed.declared_rank, "ace");

        assert!(serde_json::from_str::<PlayCardsMessage>(r#"{"cardIds":[]}"#).is_err());
    }

    #[test]
    fn is_valid_game_message_type_filters_non_game_types() {
        assert!(is_valid_game_message_type(msg_type::PLAY_CARDS));
        assert!(is_valid_game_message_type(msg_type::CHALLENGE));
        assert!(is_valid_game_message_type(msg_type::VOICE_SDP));
        assert!(!is_valid_game_message_type(msg_type::AUTH));
        assert!(!is_valid_game_message_type(msg_type::PING));
        assert!(!is_valid_game_message_type("UNKNOWN_MSG"));
    }
}
