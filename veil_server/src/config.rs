use std::{collections::HashSet, env, path::PathBuf, time::Duration};

use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FeatureFlags {
    pub enable_daily_challenges: bool,
    pub enable_tournaments: bool,
    pub enable_admin_dashboard: bool,
    pub enable_voice_chat: bool,
    pub enable_game_chat: bool,
    pub enable_private_rooms: bool,
    pub enable_friends_match: bool,
    pub enable_bot_players: bool,
    pub enable_inner_circle: bool,
    pub enable_global_rankings: bool,
    pub enable_elite_decks: bool,
}

impl Default for FeatureFlags {
    fn default() -> Self {
        Self {
            enable_daily_challenges: false,
            enable_tournaments: false,
            enable_admin_dashboard: false,
            enable_voice_chat: false,
            enable_game_chat: false,
            enable_private_rooms: true,
            enable_friends_match: false,
            enable_bot_players: false,
            enable_inner_circle: false,
            enable_global_rankings: true,
            enable_elite_decks: false,
        }
    }
}

impl FeatureFlags {
    pub fn from_env() -> Self {
        Self {
            enable_daily_challenges: env_bool("ENABLE_DAILY_CHALLENGES", false),
            enable_tournaments: env_bool("ENABLE_TOURNAMENTS", false),
            enable_admin_dashboard: env_bool("ENABLE_ADMIN_DASHBOARD", false),
            enable_voice_chat: env_bool("ENABLE_VOICE_CHAT", false),
            enable_game_chat: env_bool("ENABLE_GAME_CHAT", false),
            enable_private_rooms: env_bool("ENABLE_PRIVATE_ROOMS", true),
            enable_friends_match: env_bool("ENABLE_FRIENDS_MATCH", false),
            enable_bot_players: env_bool("ENABLE_BOT_PLAYERS", false),
            enable_inner_circle: env_bool("ENABLE_INNER_CIRCLE", false),
            enable_global_rankings: env_bool("ENABLE_GLOBAL_RANKINGS", true),
            enable_elite_decks: env_bool("ENABLE_ELITE_DECKS", false),
        }
    }
}

#[derive(Debug, Clone)]
pub struct TurnConfig {
    pub stun_url: String,
    pub turn_url: Option<String>,
    pub turn_username: Option<String>,
    pub turn_credential: Option<String>,
}

impl TurnConfig {
    pub fn from_env() -> Self {
        Self {
            stun_url: env::var("STUN_URL")
                .unwrap_or_else(|_| "stun:stun.l.google.com:19302".to_string()),
            turn_url: env::var("TURN_URL").ok().filter(|s| !s.is_empty()),
            turn_username: env::var("TURN_USERNAME").ok().filter(|s| !s.is_empty()),
            turn_credential: env::var("TURN_CREDENTIAL").ok().filter(|s| !s.is_empty()),
        }
    }
}

#[derive(Debug, Clone)]
pub struct ServerConfig {
    pub port: u16,
    pub db_path: String,
    pub upload_dir: PathBuf,
    pub version: String,
    pub admin_uids: HashSet<String>,
    pub allow_mock_auth: bool,
    pub firebase_project_id: Option<String>,
    pub enable_bot_players: bool,
    pub lobby_timeout: Duration,
    pub start_game_delay_secs: i64,
    pub turn_timeout_secs: i64,
    pub grace_period: Duration,
    pub periodic_sync_interval: Duration,
    pub challenge_reveal_delay: Duration,
    pub target_players: usize,
    pub default_boot_amount: i64,
    pub allowed_origins: Vec<String>,
    pub public_base_url: Option<String>,
    pub max_ws_connections: usize,
    pub max_conns_per_ip: usize,
    pub feature_flags: FeatureFlags,
    pub turn: TurnConfig,
}

impl ServerConfig {
    pub fn from_env() -> Self {
        let port = env::var("PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .unwrap_or(8080);

        let db_path = env::var("DB_PATH").unwrap_or_else(|_| {
            if PathBuf::from("/app/data").exists() {
                "/app/data/veil.db".to_string()
            } else {
                "./veil.db".to_string()
            }
        });

        let upload_dir =
            PathBuf::from(env::var("UPLOAD_DIR").unwrap_or_else(|_| "./uploads".to_string()));

        let version = env::var("VERSION")
            .ok()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| env!("CARGO_PKG_VERSION").to_string());

        let admin_uids = env::var("ADMIN_UIDS")
            .unwrap_or_default()
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .collect();

        let firebase_project_id = env::var("FIREBASE_PROJECT_ID")
            .ok()
            .filter(|s| !s.is_empty())
            .or_else(Self::read_project_id_from_credentials);

        let target_players = env::var("MAX_PLAYERS")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .unwrap_or(5)
            .clamp(2, 10);

        let lobby_timeout_s = env::var("LOBBY_TIMEOUT_S")
            .ok()
            .and_then(|v| v.parse::<u64>().ok())
            .unwrap_or(50);

        let start_game_delay_secs = env::var("START_GAME_DELAY")
            .ok()
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(10);

        let turn_timeout_secs = env::var("TURN_TIMEOUT_S")
            .ok()
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(30);

        let allowed_origins = env::var("ALLOWED_ORIGINS")
            .unwrap_or_default()
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .collect();

        let public_base_url = env::var("PUBLIC_BASE_URL")
            .ok()
            .map(|s| s.trim().trim_end_matches('/').to_string())
            .filter(|s| !s.is_empty());

        let max_ws_connections = env::var("MAX_WS_CONNECTIONS")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .filter(|&v| v > 0)
            .unwrap_or(2000);

        let max_conns_per_ip = env::var("MAX_CONNS_PER_IP")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .filter(|&v| v > 0)
            .unwrap_or(20);

        Self {
            port,
            db_path,
            upload_dir,
            version,
            admin_uids,
            allow_mock_auth: env_bool("ALLOW_MOCK_AUTH", false),
            firebase_project_id,
            enable_bot_players: env_bool("ENABLE_BOT_PLAYERS", false),
            lobby_timeout: Duration::from_secs(lobby_timeout_s),
            start_game_delay_secs,
            turn_timeout_secs,
            grace_period: Duration::from_secs(60),
            periodic_sync_interval: Duration::from_secs(30),
            challenge_reveal_delay: Duration::from_secs(2),
            target_players,
            default_boot_amount: 100,
            allowed_origins,
            public_base_url,
            max_ws_connections,
            max_conns_per_ip,
            feature_flags: FeatureFlags::from_env(),
            turn: TurnConfig::from_env(),
        }
    }

    fn read_project_id_from_credentials() -> Option<String> {
        if let Ok(raw) = env::var("FIREBASE_CREDENTIALS_JSON")
            && let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw)
            && let Some(pid) = val.get("project_id").and_then(|v| v.as_str())
            && !pid.is_empty()
        {
            return Some(pid.to_string());
        }
        if let Ok(path) = env::var("GOOGLE_APPLICATION_CREDENTIALS")
            && let Ok(raw) = std::fs::read_to_string(path)
            && let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw)
            && let Some(pid) = val.get("project_id").and_then(|v| v.as_str())
            && !pid.is_empty()
        {
            return Some(pid.to_string());
        }
        None
    }
}

fn env_bool(key: &str, default: bool) -> bool {
    match env::var(key) {
        Ok(val) => matches!(val.to_ascii_lowercase().as_str(), "true" | "1" | "yes"),
        Err(_) => default,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_config_and_feature_flags_have_safe_values() {
        let cfg = ServerConfig::from_env();
        assert!(cfg.target_players >= 2 && cfg.target_players <= 10);
        assert!(cfg.port > 0);
        assert!(!cfg.version.is_empty());
        assert!(!cfg.turn.stun_url.is_empty());
    }

    #[test]
    fn env_bool_returns_default_for_unset_key() {
        let missing_key = "VEIL_TEST_UNSET_BOOL_FLAG_XYZ";
        assert!(env_bool(missing_key, true));
        assert!(!env_bool(missing_key, false));
    }
}
