-- Match players join table for indexed match history queries (#87)
CREATE TABLE IF NOT EXISTS match_players (
    match_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    PRIMARY KEY (match_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_match_players_user ON match_players (user_id);

-- UGC safety: reports and user blocks (#61)
CREATE TABLE IF NOT EXISTS user_reports (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    reporter_id TEXT NOT NULL,
    target_id TEXT NOT NULL,
    reason TEXT NOT NULL,
    room_id TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMP NOT NULL
);

CREATE TABLE IF NOT EXISTS user_blocks (
    blocker_id TEXT NOT NULL,
    blocked_id TEXT NOT NULL,
    created_at TIMESTAMP NOT NULL,
    PRIMARY KEY (blocker_id, blocked_id)
);

-- Persistent server state (e.g. last_daily_reset_utc) (#108)
CREATE TABLE IF NOT EXISTS server_state (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

-- Persist FCM token on users (#112)
ALTER TABLE users ADD COLUMN fcm_token TEXT DEFAULT '';
