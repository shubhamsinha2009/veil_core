use std::{collections::HashMap, path::Path, str::FromStr, time::Duration};

use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::Value;
use sqlx::{
    Row,
    sqlite::{
        SqliteConnectOptions, SqliteJournalMode, SqlitePool, SqlitePoolOptions, SqliteSynchronous,
    },
};
use thiserror::Error;

use crate::{game::calculate_rank, protocol::UserStatsDto};

#[derive(Debug, Error)]
pub enum DbError {
    #[error("sqlx error: {0}")]
    Sqlx(#[from] sqlx::Error),
    #[error("migration error: {0}")]
    Migrate(#[from] sqlx::migrate::MigrateError),
    #[error("user is banned")]
    UserBanned,
    #[error("user not found")]
    UserNotFound,
    #[error("insufficient funds")]
    InsufficientFunds,
    #[error("refill denied")]
    RefillDenied,
    #[error("challenge not found")]
    ChallengeNotFound,
    #[error("challenge not completed")]
    ChallengeNotCompleted,
    #[error("reward already claimed")]
    RewardAlreadyClaimed,
    #[error("{0}")]
    InvalidOperation(String),
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UserRecord {
    pub id: String,
    pub name: String,
    pub avatar_url: String,
    pub rank: String,
    pub coins: i64,
    pub games_played: i64,
    pub wins: i64,
    pub losses: i64,
    pub is_banned: bool,
    pub last_seen: DateTime<Utc>,
}

impl UserRecord {
    pub fn to_stats_dto(&self) -> UserStatsDto {
        UserStatsDto {
            user_id: self.id.clone(),
            name: self.name.clone(),
            avatar_url: self.avatar_url.clone(),
            rank: self.rank.clone(),
            coins: self.coins,
            games_played: self.games_played,
            wins: self.wins,
            losses: self.losses,
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FriendRecord {
    pub user_id: String,
    pub friend_id: String,
    pub status: String,
    pub direction: String,
    pub name: String,
    pub rank: String,
    pub avatar_url: String,
    pub last_seen: DateTime<Utc>,
    pub is_online: bool,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DailyChallengeRecord {
    pub id: String,
    pub title: String,
    pub description: String,
    pub goal: i64,
    pub reward: i64,
    #[serde(rename = "type")]
    pub challenge_type: String,
    pub current: i64,
    pub completed: bool,
    pub is_claimed: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MatchHistoryRecord {
    pub match_id: String,
    pub played_at: DateTime<Utc>,
    pub duration: i64,
    pub winner_id: String,
    pub pot_amount: i64,
    pub player_ids: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct MatchResultInput {
    pub match_id: String,
    pub player_ids: Vec<String>,
    pub winner_id: String,
    pub duration_sec: i64,
    pub pot_amount: i64,
    pub ended_at: DateTime<Utc>,
    pub metadata: Value,
}

#[derive(Clone)]
pub struct Database {
    read_pool: SqlitePool,
    write_pool: SqlitePool,
}

impl Database {
    pub async fn connect(db_path: &str) -> Result<Self, DbError> {
        let is_memory = db_path == ":memory:"
            || db_path == "sqlite::memory:"
            || (db_path.contains(":memory:") && !db_path.contains("cache=shared"))
            || (db_path.contains("mode=memory") && !db_path.contains("cache=shared"));

        let (read_pool, write_pool) = if is_memory {
            let url = if db_path == ":memory:" {
                "sqlite::memory:".to_string()
            } else {
                db_path.to_string()
            };
            let opts = SqliteConnectOptions::from_str(&url)?
                .journal_mode(SqliteJournalMode::Wal)
                .synchronous(SqliteSynchronous::Normal)
                .busy_timeout(Duration::from_secs(5));
            let pool = SqlitePoolOptions::new()
                .max_connections(1)
                .connect_with(opts)
                .await?;
            sqlx::migrate!("./migrations").run(&pool).await?;
            (pool.clone(), pool)
        } else {
            if !db_path.starts_with("sqlite:")
                && let Some(parent) = Path::new(db_path).parent()
                && !parent.as_os_str().is_empty()
            {
                let _ = std::fs::create_dir_all(parent);
            }
            let url = if db_path.starts_with("sqlite:") {
                db_path.to_string()
            } else {
                format!("sqlite://{db_path}")
            };

            let write_opts = SqliteConnectOptions::from_str(&url)?
                .create_if_missing(true)
                .journal_mode(SqliteJournalMode::Wal)
                .synchronous(SqliteSynchronous::Full)
                .busy_timeout(Duration::from_secs(5));
            let write_pool = SqlitePoolOptions::new()
                .max_connections(1)
                .connect_with(write_opts)
                .await?;
            sqlx::migrate!("./migrations").run(&write_pool).await?;

            let read_opts = SqliteConnectOptions::from_str(&url)?
                .read_only(true)
                .journal_mode(SqliteJournalMode::Wal)
                .synchronous(SqliteSynchronous::Normal)
                .busy_timeout(Duration::from_secs(5));
            let read_pool = SqlitePoolOptions::new()
                .max_connections(4)
                .connect_with(read_opts)
                .await?;
            (read_pool, write_pool)
        };

        let db = Self {
            read_pool,
            write_pool,
        };
        db.seed_challenges().await?;
        db.ensure_daily_reset().await?;
        Ok(db)
    }

    async fn seed_challenges(&self) -> Result<(), DbError> {
        let seeds = [
            (
                "win_3",
                "Victory Streak",
                "Win 3 matches today",
                3_i64,
                500_i64,
                "wins",
            ),
            (
                "play_5",
                "Card Shark",
                "Play 5 matches today",
                5_i64,
                200_i64,
                "games_played",
            ),
            (
                "win_1000_coins",
                "Gold Digger",
                "Win 1000 coins in matches",
                1000_i64,
                300_i64,
                "coins_won",
            ),
        ];

        for (id, title, desc, goal, reward, ctype) in seeds {
            sqlx::query(
                "INSERT INTO challenges (id, title, description, goal, reward, type)
                 VALUES (?, ?, ?, ?, ?, ?)
                 ON CONFLICT(id) DO UPDATE SET goal = excluded.goal, reward = excluded.reward",
            )
            .bind(id)
            .bind(title)
            .bind(desc)
            .bind(goal)
            .bind(reward)
            .bind(ctype)
            .execute(&self.write_pool)
            .await?;
        }
        Ok(())
    }

    pub async fn get_or_create_user(&self, id: &str, name: &str) -> Result<UserRecord, DbError> {
        let now = Utc::now();
        let row = sqlx::query(
            "SELECT user_id, name, nickname, avatar, games_played, wins, losses, coins, is_banned, last_seen
             FROM users WHERE user_id = ?",
        )
        .bind(id)
        .fetch_optional(&self.write_pool)
        .await?;

        match row {
            Some(r) => {
                let is_banned: bool = r.try_get("is_banned").unwrap_or(false);
                if is_banned {
                    return Err(DbError::UserBanned);
                }

                let db_name: Option<String> = r.try_get("name").ok();
                let db_nickname: Option<String> = r.try_get("nickname").ok();
                let avatar: Option<String> = r.try_get("avatar").ok();
                let games_played: i64 = r.try_get("games_played").unwrap_or(0);
                let wins: i64 = r.try_get("wins").unwrap_or(0);
                let losses: i64 = r.try_get("losses").unwrap_or(0);
                let coins: i64 = r.try_get("coins").unwrap_or(1000);
                let last_seen: DateTime<Utc> = r.try_get("last_seen").unwrap_or(now);

                let display_name = db_nickname
                    .filter(|s| !s.is_empty())
                    .or(db_name)
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| "Player".to_string());

                let _ = sqlx::query("UPDATE users SET last_seen = ? WHERE user_id = ?")
                    .bind(now)
                    .bind(id)
                    .execute(&self.write_pool)
                    .await;

                Ok(UserRecord {
                    id: id.to_string(),
                    name: display_name,
                    avatar_url: avatar.unwrap_or_default(),
                    rank: calculate_rank(wins).to_string(),
                    coins,
                    games_played,
                    wins,
                    losses,
                    is_banned,
                    last_seen,
                })
            }
            None => {
                let initial_name = if name.trim().is_empty() {
                    "Player"
                } else {
                    name.trim()
                };
                sqlx::query(
                    "INSERT INTO users (user_id, name, nickname, last_seen) VALUES (?, ?, ?, ?)",
                )
                .bind(id)
                .bind(initial_name)
                .bind(initial_name)
                .bind(now)
                .execute(&self.write_pool)
                .await?;

                Ok(UserRecord {
                    id: id.to_string(),
                    name: initial_name.to_string(),
                    avatar_url: String::new(),
                    rank: calculate_rank(0).to_string(),
                    coins: 1000,
                    games_played: 0,
                    wins: 0,
                    losses: 0,
                    is_banned: false,
                    last_seen: now,
                })
            }
        }
    }

    pub async fn get_user_by_id(&self, id: &str) -> Result<Option<UserRecord>, DbError> {
        let row = sqlx::query(
            "SELECT user_id, name, nickname, avatar, games_played, wins, losses, coins, is_banned, last_seen
             FROM users WHERE user_id = ?",
        )
        .bind(id)
        .fetch_optional(&self.read_pool)
        .await?;

        Ok(row.map(|r| {
            let db_name: Option<String> = r.try_get("name").ok();
            let db_nickname: Option<String> = r.try_get("nickname").ok();
            let avatar: Option<String> = r.try_get("avatar").ok();
            let wins: i64 = r.try_get("wins").unwrap_or(0);
            UserRecord {
                id: id.to_string(),
                name: db_nickname
                    .filter(|s| !s.is_empty())
                    .or(db_name)
                    .unwrap_or_else(|| "Player".to_string()),
                avatar_url: avatar.unwrap_or_default(),
                rank: calculate_rank(wins).to_string(),
                coins: r.try_get("coins").unwrap_or(1000),
                games_played: r.try_get("games_played").unwrap_or(0),
                wins,
                losses: r.try_get("losses").unwrap_or(0),
                is_banned: r.try_get("is_banned").unwrap_or(false),
                last_seen: r.try_get("last_seen").unwrap_or_else(|_| Utc::now()),
            }
        }))
    }

    pub async fn update_profile(
        &self,
        id: &str,
        name: Option<&str>,
        avatar: Option<&str>,
    ) -> Result<(), DbError> {
        if let Some(n) = name.filter(|s| !s.trim().is_empty()) {
            sqlx::query("UPDATE users SET nickname = ? WHERE user_id = ?")
                .bind(n.trim())
                .bind(id)
                .execute(&self.write_pool)
                .await?;
        }
        if let Some(a) = avatar.filter(|s| !s.trim().is_empty()) {
            sqlx::query("UPDATE users SET avatar = ? WHERE user_id = ?")
                .bind(a.trim())
                .bind(id)
                .execute(&self.write_pool)
                .await?;
        }
        Ok(())
    }

    pub async fn refill_coins(&self, id: &str) -> Result<UserRecord, DbError> {
        let user = self.get_or_create_user(id, "").await?;
        if user.coins >= 100 {
            return Err(DbError::RefillDenied);
        }
        let top_up = 1000 - user.coins;
        self.update_coins_directly(id, top_up).await?;
        let mut updated = user;
        updated.coins = 1000;
        Ok(updated)
    }

    pub async fn update_coins_directly(&self, id: &str, amount: i64) -> Result<(), DbError> {
        let mut tx = self.write_pool.begin().await?;
        if amount < 0 {
            let res = sqlx::query(
                "UPDATE users SET coins = coins + ? WHERE user_id = ? AND coins + ? >= 0",
            )
            .bind(amount)
            .bind(id)
            .bind(amount)
            .execute(&mut *tx)
            .await?;
            if res.rows_affected() == 0 {
                let exists: Option<i64> =
                    sqlx::query_scalar("SELECT coins FROM users WHERE user_id = ?")
                        .bind(id)
                        .fetch_optional(&mut *tx)
                        .await?;
                return match exists {
                    Some(_) => Err(DbError::InsufficientFunds),
                    None => Err(DbError::UserNotFound),
                };
            }
        } else if amount > 0 {
            sqlx::query("UPDATE users SET coins = coins + ? WHERE user_id = ?")
                .bind(amount)
                .bind(id)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Atomically charge `boot` coins from every human player in `user_ids`.
    /// Returns an empty `Vec` on success, or the list of user IDs lacking sufficient funds
    /// (with zero deductions applied).
    pub async fn charge_match_boots(
        &self,
        user_ids: &[String],
        boot: i64,
    ) -> Result<Vec<String>, DbError> {
        if boot <= 0 || user_ids.is_empty() {
            return Ok(Vec::new());
        }
        let mut tx = self.write_pool.begin().await?;
        let mut broke = Vec::new();
        for uid in user_ids {
            let coins: Option<i64> =
                sqlx::query_scalar("SELECT coins FROM users WHERE user_id = ?")
                    .bind(uid)
                    .fetch_optional(&mut *tx)
                    .await?;
            if coins.unwrap_or(0) < boot {
                broke.push(uid.clone());
            }
        }
        if !broke.is_empty() {
            tx.rollback().await?;
            return Ok(broke);
        }
        for uid in user_ids {
            let res =
                sqlx::query("UPDATE users SET coins = coins - ? WHERE user_id = ? AND coins >= ?")
                    .bind(boot)
                    .bind(uid)
                    .bind(boot)
                    .execute(&mut *tx)
                    .await?;
            if res.rows_affected() == 0 {
                tx.rollback().await?;
                return Err(DbError::InsufficientFunds);
            }
        }
        tx.commit().await?;
        Ok(Vec::new())
    }

    pub async fn refund_match_boots(
        &self,
        paid_boots: &HashMap<String, i64>,
    ) -> Result<(), DbError> {
        if paid_boots.is_empty() {
            return Ok(());
        }
        let mut tx = self.write_pool.begin().await?;
        for (uid, boot) in paid_boots {
            if *boot > 0 {
                sqlx::query("UPDATE users SET coins = coins + ? WHERE user_id = ?")
                    .bind(*boot)
                    .bind(uid)
                    .execute(&mut *tx)
                    .await?;
            }
        }
        tx.commit().await?;
        Ok(())
    }

    pub async fn get_leaderboard(&self, limit: i64) -> Result<Vec<UserStatsDto>, DbError> {
        let rows = sqlx::query(
            "SELECT user_id, name, nickname, avatar, games_played, wins, losses, coins
             FROM users WHERE is_banned = 0 ORDER BY wins DESC, user_id ASC LIMIT ?",
        )
        .bind(limit.clamp(1, 100))
        .fetch_all(&self.read_pool)
        .await?;

        Ok(rows
            .into_iter()
            .map(|r| {
                let db_name: Option<String> = r.try_get("name").ok();
                let db_nick: Option<String> = r.try_get("nickname").ok();
                let wins: i64 = r.try_get("wins").unwrap_or(0);
                UserStatsDto {
                    user_id: r.try_get("user_id").unwrap_or_default(),
                    name: db_nick
                        .filter(|s| !s.is_empty())
                        .or(db_name)
                        .unwrap_or_else(|| "Unknown".to_string()),
                    avatar_url: r
                        .try_get::<Option<String>, _>("avatar")
                        .ok()
                        .flatten()
                        .unwrap_or_default(),
                    rank: calculate_rank(wins).to_string(),
                    coins: r.try_get("coins").unwrap_or(1000),
                    games_played: r.try_get("games_played").unwrap_or(0),
                    wins,
                    losses: r.try_get("losses").unwrap_or(0),
                }
            })
            .collect())
    }

    pub async fn ban_user(&self, id: &str) -> Result<(), DbError> {
        sqlx::query("UPDATE users SET is_banned = 1 WHERE user_id = ?")
            .bind(id)
            .execute(&self.write_pool)
            .await?;
        Ok(())
    }

    pub async fn update_fcm_token(&self, id: &str, token: &str) -> Result<(), DbError> {
        sqlx::query("UPDATE users SET fcm_token = ? WHERE user_id = ?")
            .bind(token)
            .bind(id)
            .execute(&self.write_pool)
            .await?;
        Ok(())
    }

    pub async fn get_fcm_token(&self, id: &str) -> Result<Option<String>, DbError> {
        let token: Option<String> =
            sqlx::query_scalar("SELECT fcm_token FROM users WHERE user_id = ?")
                .bind(id)
                .fetch_optional(&self.read_pool)
                .await?;
        Ok(token)
    }

    pub async fn search_users(
        &self,
        query: &str,
        exclude_uid: &str,
        limit: i64,
    ) -> Result<Vec<UserStatsDto>, DbError> {
        let q = query.trim();
        if q.is_empty() {
            return Ok(Vec::new());
        }
        let escaped = q
            .replace('\\', "\\\\")
            .replace('%', "\\%")
            .replace('_', "\\_");
        let pattern = format!("%{escaped}%");
        let rows = sqlx::query(
            "SELECT user_id, name, nickname, avatar, games_played, wins, losses, coins
             FROM users
             WHERE is_banned = 0 AND user_id != ?
               AND (name LIKE ? ESCAPE '\\' OR nickname LIKE ? ESCAPE '\\' OR user_id = ?)
             ORDER BY wins DESC, user_id ASC
             LIMIT ?",
        )
        .bind(exclude_uid)
        .bind(&pattern)
        .bind(&pattern)
        .bind(q)
        .bind(limit.clamp(1, 50))
        .fetch_all(&self.read_pool)
        .await?;

        Ok(rows
            .into_iter()
            .map(|r| {
                let db_name: Option<String> = r.try_get("name").ok();
                let db_nick: Option<String> = r.try_get("nickname").ok();
                let wins: i64 = r.try_get("wins").unwrap_or(0);
                UserStatsDto {
                    user_id: r.try_get("user_id").unwrap_or_default(),
                    name: db_nick
                        .filter(|s| !s.is_empty())
                        .or(db_name)
                        .unwrap_or_else(|| "Player".to_string()),
                    avatar_url: r
                        .try_get::<Option<String>, _>("avatar")
                        .ok()
                        .flatten()
                        .unwrap_or_default(),
                    rank: calculate_rank(wins).to_string(),
                    coins: r.try_get("coins").unwrap_or(1000),
                    games_played: r.try_get("games_played").unwrap_or(0),
                    wins,
                    losses: r.try_get("losses").unwrap_or(0),
                }
            })
            .collect())
    }

    pub async fn get_user_rank(&self, user_id: &str) -> Result<Option<i64>, DbError> {
        let row = sqlx::query("SELECT wins, is_banned FROM users WHERE user_id = ?")
            .bind(user_id)
            .fetch_optional(&self.read_pool)
            .await?;
        let Some(r) = row else {
            return Ok(None);
        };
        let is_banned: bool = r.try_get("is_banned").unwrap_or(false);
        if is_banned {
            return Ok(None);
        }
        let wins: i64 = r.try_get("wins").unwrap_or(0);
        let ahead: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM users
             WHERE is_banned = 0 AND (wins > ? OR (wins = ? AND user_id < ?))",
        )
        .bind(wins)
        .bind(wins)
        .bind(user_id)
        .fetch_one(&self.read_pool)
        .await?;
        Ok(Some(ahead + 1))
    }

    pub async fn report_user(
        &self,
        reporter_id: &str,
        target_id: &str,
        reason: &str,
        room_id: &str,
    ) -> Result<(), DbError> {
        if reporter_id == target_id || target_id.trim().is_empty() {
            return Ok(());
        }
        sqlx::query(
            "INSERT INTO user_reports (reporter_id, target_id, reason, room_id, created_at)
             VALUES (?, ?, ?, ?, ?)",
        )
        .bind(reporter_id)
        .bind(target_id.trim())
        .bind(reason.trim().chars().take(200).collect::<String>())
        .bind(room_id.trim())
        .bind(Utc::now())
        .execute(&self.write_pool)
        .await?;
        Ok(())
    }

    pub async fn block_user(&self, blocker_id: &str, blocked_id: &str) -> Result<(), DbError> {
        if blocker_id == blocked_id || blocked_id.trim().is_empty() {
            return Ok(());
        }
        sqlx::query(
            "INSERT INTO user_blocks (blocker_id, blocked_id, created_at)
             VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(blocker_id)
        .bind(blocked_id.trim())
        .bind(Utc::now())
        .execute(&self.write_pool)
        .await?;
        Ok(())
    }

    pub async fn get_blocked_users(&self, blocker_id: &str) -> Result<Vec<String>, DbError> {
        let rows = sqlx::query_scalar("SELECT blocked_id FROM user_blocks WHERE blocker_id = ?")
            .bind(blocker_id)
            .fetch_all(&self.read_pool)
            .await?;
        Ok(rows)
    }

    pub async fn delete_user(&self, id: &str) -> Result<(), DbError> {
        let mut tx = self.write_pool.begin().await?;
        sqlx::query("DELETE FROM users WHERE user_id = ?")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("DELETE FROM friends WHERE user_id = ? OR friend_id = ?")
            .bind(id)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("DELETE FROM user_challenges WHERE user_id = ?")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("DELETE FROM user_blocks WHERE blocker_id = ? OR blocked_id = ?")
            .bind(id)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("DELETE FROM match_players WHERE user_id = ?")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }

    pub async fn save_match_result(&self, input: MatchResultInput) -> Result<(), DbError> {
        let players_json =
            serde_json::to_string(&input.player_ids).unwrap_or_else(|_| "[]".to_string());
        let mut meta = input.metadata;
        if let Some(obj) = meta.as_object_mut() {
            obj.insert("potAmount".to_string(), serde_json::json!(input.pot_amount));
        }
        let metadata_json = serde_json::to_string(&meta).unwrap_or_else(|_| "{}".to_string());
        let started_at = input.ended_at - chrono::Duration::seconds(input.duration_sec.max(0));
        let now = Utc::now();

        let mut tx = self.write_pool.begin().await?;
        sqlx::query(
            "INSERT INTO matches (match_id, created_at, ended_at, players_json, winner_id, metadata)
             VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(&input.match_id)
        .bind(started_at)
        .bind(input.ended_at)
        .bind(&players_json)
        .bind(&input.winner_id)
        .bind(&metadata_json)
        .execute(&mut *tx)
        .await?;

        for pid in &input.player_ids {
            sqlx::query(
                "INSERT INTO match_players (match_id, user_id) VALUES (?, ?) ON CONFLICT DO NOTHING",
            )
            .bind(&input.match_id)
            .bind(pid)
            .execute(&mut *tx)
            .await?;
        }

        // #77 fix: Only count wins/losses/games_played/coins when pot_amount > 0 (prevents 0-boot farming).
        if input.pot_amount > 0 {
            for pid in &input.player_ids {
                let is_winner = pid == &input.winner_id;
                let win_inc = i64::from(is_winner);
                let loss_inc = i64::from(!is_winner);
                sqlx::query(
                    "INSERT INTO users (user_id, name, games_played, wins, losses, last_seen)
                     VALUES (?, ?, 1, ?, ?, ?)
                     ON CONFLICT(user_id) DO UPDATE SET
                        games_played = games_played + 1,
                        wins = wins + excluded.wins,
                        losses = losses + excluded.losses,
                        last_seen = excluded.last_seen",
                )
                .bind(pid)
                .bind("Unknown")
                .bind(win_inc)
                .bind(loss_inc)
                .bind(now)
                .execute(&mut *tx)
                .await?;
            }

            if input.player_ids.iter().any(|pid| pid == &input.winner_id) {
                sqlx::query("UPDATE users SET coins = coins + ? WHERE user_id = ?")
                    .bind(input.pot_amount)
                    .bind(&input.winner_id)
                    .execute(&mut *tx)
                    .await?;
            }
        }
        tx.commit().await?;

        // Post-match challenge progress (only for paid matches)
        if input.pot_amount > 0 {
            for pid in &input.player_ids {
                let is_winner = pid == &input.winner_id;
                let _ = self.update_challenge_progress(pid, "games_played", 1).await;
                if is_winner {
                    let _ = self.update_challenge_progress(pid, "wins", 1).await;
                    let _ = self
                        .update_challenge_progress(pid, "coins_won", input.pot_amount)
                        .await;
                }
            }
        }
        Ok(())
    }

    pub async fn get_match_history(
        &self,
        user_id: &str,
        limit: i64,
    ) -> Result<Vec<MatchHistoryRecord>, DbError> {
        let rows = sqlx::query(
            "SELECT m.match_id, m.created_at, m.ended_at, m.players_json, m.winner_id, m.metadata
             FROM matches m
             INNER JOIN match_players mp ON m.match_id = mp.match_id
             WHERE mp.user_id = ?
             ORDER BY m.ended_at DESC
             LIMIT ?",
        )
        .bind(user_id)
        .bind(limit.clamp(1, 50))
        .fetch_all(&self.read_pool)
        .await?;

        Ok(rows
            .into_iter()
            .map(|r| {
                let created_at: DateTime<Utc> =
                    r.try_get("created_at").unwrap_or_else(|_| Utc::now());
                let ended_at: DateTime<Utc> = r.try_get("ended_at").unwrap_or(created_at);
                let players_json: String = r.try_get("players_json").unwrap_or_default();
                let metadata_json: String = r.try_get("metadata").unwrap_or_default();
                let player_ids: Vec<String> =
                    serde_json::from_str(&players_json).unwrap_or_default();
                let pot_amount = serde_json::from_str::<Value>(&metadata_json)
                    .ok()
                    .and_then(|v| v.get("potAmount").and_then(Value::as_i64))
                    .unwrap_or(0);

                MatchHistoryRecord {
                    match_id: r.try_get("match_id").unwrap_or_default(),
                    played_at: ended_at,
                    duration: (ended_at - created_at).num_seconds().max(0),
                    winner_id: r.try_get("winner_id").unwrap_or_default(),
                    pot_amount,
                    player_ids,
                }
            })
            .collect())
    }

    pub async fn add_friend_request(&self, user_id: &str, friend_id: &str) -> Result<(), DbError> {
        let target = friend_id.trim();
        if user_id == target || target.is_empty() {
            return Err(DbError::InvalidOperation(
                "Invalid friend target".to_string(),
            ));
        }

        let exists: Option<bool> =
            sqlx::query_scalar("SELECT is_banned FROM users WHERE user_id = ?")
                .bind(target)
                .fetch_optional(&self.read_pool)
                .await?;
        match exists {
            None => return Err(DbError::UserNotFound),
            Some(true) => return Err(DbError::UserBanned),
            Some(false) => {}
        }

        sqlx::query(
            "INSERT INTO friends (user_id, friend_id, status, created_at)
             VALUES (?, ?, 'pending', ?) ON CONFLICT DO NOTHING",
        )
        .bind(user_id)
        .bind(target)
        .bind(Utc::now())
        .execute(&self.write_pool)
        .await?;
        Ok(())
    }

    pub async fn accept_friend_request(
        &self,
        user_id: &str,
        friend_id: &str,
    ) -> Result<(), DbError> {
        let requester = friend_id.trim();
        if user_id == requester || requester.is_empty() {
            return Err(DbError::InvalidOperation(
                "Cannot accept self or empty friend request".to_string(),
            ));
        }
        let now = Utc::now();
        let mut tx = self.write_pool.begin().await?;
        let res = sqlx::query(
            "UPDATE friends SET status = 'accepted'
             WHERE user_id = ? AND friend_id = ? AND status = 'pending'",
        )
        .bind(requester)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
        if res.rows_affected() == 0 {
            return Err(DbError::InvalidOperation(
                "No pending friend request found".to_string(),
            ));
        }
        sqlx::query(
            "INSERT INTO friends (user_id, friend_id, status, created_at)
             VALUES (?, ?, 'accepted', ?)
             ON CONFLICT(user_id, friend_id) DO UPDATE SET status = 'accepted'",
        )
        .bind(user_id)
        .bind(requester)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    pub async fn decline_friend_request(
        &self,
        user_id: &str,
        friend_id: &str,
    ) -> Result<(), DbError> {
        let requester = friend_id.trim();
        if requester.is_empty() {
            return Ok(());
        }
        sqlx::query(
            "DELETE FROM friends WHERE user_id = ? AND friend_id = ? AND status = 'pending'",
        )
        .bind(requester)
        .bind(user_id)
        .execute(&self.write_pool)
        .await?;
        Ok(())
    }

    pub async fn remove_friend(&self, user_id: &str, friend_id: &str) -> Result<(), DbError> {
        sqlx::query(
            "DELETE FROM friends WHERE (user_id = ? AND friend_id = ?) OR (user_id = ? AND friend_id = ?)",
        )
        .bind(user_id)
        .bind(friend_id)
        .bind(friend_id)
        .bind(user_id)
        .execute(&self.write_pool)
        .await?;
        Ok(())
    }

    pub async fn get_friends(&self, user_id: &str) -> Result<Vec<FriendRecord>, DbError> {
        let rows = sqlx::query(
            "SELECT f.friend_id AS other_id, f.status,
                    CASE WHEN f.status = 'accepted' THEN 'accepted' ELSE 'outgoing' END AS direction,
                    f.created_at, u.name, u.nickname, u.avatar, u.wins, u.last_seen
             FROM friends f
             JOIN users u ON f.friend_id = u.user_id
             WHERE f.user_id = ? AND u.is_banned = 0
             UNION ALL
             SELECT f.user_id AS other_id, f.status, 'incoming' AS direction,
                    f.created_at, u.name, u.nickname, u.avatar, u.wins, u.last_seen
             FROM friends f
             JOIN users u ON f.user_id = u.user_id
             WHERE f.friend_id = ? AND f.status = 'pending' AND u.is_banned = 0
             ORDER BY created_at DESC",
        )
        .bind(user_id)
        .bind(user_id)
        .fetch_all(&self.read_pool)
        .await?;

        let now = Utc::now();
        Ok(rows
            .into_iter()
            .map(|r| {
                let wins: i64 = r.try_get("wins").unwrap_or(0);
                let last_seen: DateTime<Utc> = r.try_get("last_seen").unwrap_or(now);
                let created_at: DateTime<Utc> = r.try_get("created_at").unwrap_or(now);
                let db_name: Option<String> = r.try_get("name").ok();
                let db_nick: Option<String> = r.try_get("nickname").ok();
                let avatar: Option<String> = r.try_get("avatar").ok();

                FriendRecord {
                    user_id: user_id.to_string(),
                    friend_id: r.try_get("other_id").unwrap_or_default(),
                    status: r
                        .try_get("status")
                        .unwrap_or_else(|_| "pending".to_string()),
                    direction: r
                        .try_get("direction")
                        .unwrap_or_else(|_| "outgoing".to_string()),
                    name: db_nick
                        .filter(|s| !s.is_empty())
                        .or(db_name)
                        .unwrap_or_else(|| "Player".to_string()),
                    rank: calculate_rank(wins).to_string(),
                    avatar_url: avatar.unwrap_or_default(),
                    last_seen,
                    is_online: (now - last_seen) < chrono::Duration::minutes(5),
                    created_at,
                }
            })
            .collect())
    }

    pub async fn ensure_daily_reset(&self) -> Result<(), DbError> {
        let today = Utc::now().date_naive().format("%Y-%m-%d").to_string();
        let last_reset: Option<String> =
            sqlx::query_scalar("SELECT value FROM server_state WHERE key = 'last_daily_reset_utc'")
                .fetch_optional(&self.read_pool)
                .await?;
        if last_reset.as_deref() == Some(today.as_str()) {
            return Ok(());
        }

        let mut tx = self.write_pool.begin().await?;
        let current: Option<String> =
            sqlx::query_scalar("SELECT value FROM server_state WHERE key = 'last_daily_reset_utc'")
                .fetch_optional(&mut *tx)
                .await?;
        if current.as_deref() != Some(today.as_str()) {
            sqlx::query("DELETE FROM user_challenges")
                .execute(&mut *tx)
                .await?;
            sqlx::query(
                "INSERT INTO server_state (key, value) VALUES ('last_daily_reset_utc', ?)
                 ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            )
            .bind(&today)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    pub async fn get_daily_challenges(
        &self,
        user_id: &str,
    ) -> Result<Vec<DailyChallengeRecord>, DbError> {
        self.ensure_daily_reset().await?;
        let rows = sqlx::query(
            "SELECT c.id, c.title, c.description, c.goal, c.reward, c.type,
                    COALESCE(uc.current, 0) AS current,
                    COALESCE(uc.is_claimed, 0) AS is_claimed
             FROM challenges c
             LEFT JOIN user_challenges uc ON c.id = uc.challenge_id AND uc.user_id = ?",
        )
        .bind(user_id)
        .fetch_all(&self.read_pool)
        .await?;

        Ok(rows
            .into_iter()
            .map(|r| {
                let goal: i64 = r.try_get("goal").unwrap_or(1);
                let current: i64 = r.try_get("current").unwrap_or(0);
                let is_claimed: bool = r.try_get("is_claimed").unwrap_or(false);
                DailyChallengeRecord {
                    id: r.try_get("id").unwrap_or_default(),
                    title: r.try_get("title").unwrap_or_default(),
                    description: r.try_get("description").unwrap_or_default(),
                    goal,
                    reward: r.try_get("reward").unwrap_or(0),
                    challenge_type: r.try_get("type").unwrap_or_default(),
                    current,
                    completed: current >= goal,
                    is_claimed,
                }
            })
            .collect())
    }

    pub async fn update_challenge_progress(
        &self,
        user_id: &str,
        challenge_type: &str,
        delta: i64,
    ) -> Result<(), DbError> {
        self.ensure_daily_reset().await?;
        let ids: Vec<String> = sqlx::query_scalar("SELECT id FROM challenges WHERE type = ?")
            .bind(challenge_type)
            .fetch_all(&self.read_pool)
            .await?;

        let now = Utc::now();
        for cid in ids {
            sqlx::query(
                "INSERT INTO user_challenges (user_id, challenge_id, current, updated_at)
                 VALUES (?, ?, ?, ?)
                 ON CONFLICT(user_id, challenge_id) DO UPDATE SET
                    current = current + excluded.current,
                    updated_at = excluded.updated_at",
            )
            .bind(user_id)
            .bind(&cid)
            .bind(delta)
            .bind(now)
            .execute(&self.write_pool)
            .await?;
        }
        Ok(())
    }

    pub async fn claim_challenge_reward(
        &self,
        user_id: &str,
        challenge_id: &str,
    ) -> Result<i64, DbError> {
        self.ensure_daily_reset().await?;
        let mut tx = self.write_pool.begin().await?;
        let row = sqlx::query(
            "SELECT c.reward, c.goal, COALESCE(uc.current, 0) AS current, COALESCE(uc.is_claimed, 0) AS is_claimed
             FROM challenges c
             LEFT JOIN user_challenges uc ON c.id = uc.challenge_id AND uc.user_id = ?
             WHERE c.id = ?",
        )
        .bind(user_id)
        .bind(challenge_id)
        .fetch_optional(&mut *tx)
        .await?;

        let Some(r) = row else {
            return Err(DbError::ChallengeNotFound);
        };

        let reward: i64 = r.try_get("reward").unwrap_or(0);
        let goal: i64 = r.try_get("goal").unwrap_or(0);
        let current: i64 = r.try_get("current").unwrap_or(0);
        let is_claimed: bool = r.try_get("is_claimed").unwrap_or(false);

        if current < goal {
            return Err(DbError::ChallengeNotCompleted);
        }
        if is_claimed {
            return Err(DbError::RewardAlreadyClaimed);
        }

        // Credit reward once atomically (fixes Go double-credit bug).
        sqlx::query("UPDATE users SET coins = coins + ? WHERE user_id = ?")
            .bind(reward)
            .bind(user_id)
            .execute(&mut *tx)
            .await?;

        sqlx::query(
            "UPDATE user_challenges SET is_claimed = 1 WHERE user_id = ? AND challenge_id = ?",
        )
        .bind(user_id)
        .bind(challenge_id)
        .execute(&mut *tx)
        .await?;

        tx.commit().await?;
        Ok(reward)
    }

    pub async fn reset_daily_progress(&self) -> Result<(), DbError> {
        let today = Utc::now().date_naive().format("%Y-%m-%d").to_string();
        let mut tx = self.write_pool.begin().await?;
        sqlx::query("DELETE FROM user_challenges")
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO server_state (key, value) VALUES ('last_daily_reset_utc', ?)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        )
        .bind(today)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    #[cfg(test)]
    pub async fn set_last_daily_reset_for_test(&self, date_str: &str) -> Result<(), DbError> {
        sqlx::query(
            "INSERT INTO server_state (key, value) VALUES ('last_daily_reset_utc', ?)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        )
        .bind(date_str)
        .execute(&self.write_pool)
        .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn concurrent_writes_never_hit_sqlite_busy() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("u1", "Tester").await.unwrap();

        let mut handles = Vec::new();
        for i in 0..25 {
            let db_c = db.clone();
            handles.push(tokio::spawn(async move {
                db_c.update_coins_directly("u1", 10).await.unwrap();
                db_c.update_profile("u1", Some(&format!("Name{i}")), None)
                    .await
                    .unwrap();
            }));
        }
        for h in handles {
            h.await.unwrap();
        }
        let u = db.get_or_create_user("u1", "").await.unwrap();
        assert_eq!(u.coins, 1250);
    }

    #[tokio::test]
    async fn challenge_claim_credits_once_and_prevents_double_claim() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("u1", "Player1").await.unwrap();
        db.update_challenge_progress("u1", "wins", 3).await.unwrap();

        let reward = db.claim_challenge_reward("u1", "win_3").await.unwrap();
        assert_eq!(reward, 500);

        let u = db.get_or_create_user("u1", "").await.unwrap();
        assert_eq!(u.coins, 1500);

        let err = db.claim_challenge_reward("u1", "win_3").await.unwrap_err();
        assert!(matches!(err, DbError::RewardAlreadyClaimed));
    }

    #[tokio::test]
    async fn friends_bidirectional_and_self_accept_rejected() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("alice", "Alice").await.unwrap();
        db.get_or_create_user("bob", "Bob").await.unwrap();

        // Missing target rejected
        let missing = db.add_friend_request("alice", "ghost").await;
        assert!(matches!(missing, Err(DbError::UserNotFound)));

        db.add_friend_request("alice", "bob").await.unwrap();

        // Alice sees outgoing, Bob sees incoming
        let alice_friends = db.get_friends("alice").await.unwrap();
        assert_eq!(alice_friends.len(), 1);
        assert_eq!(alice_friends[0].friend_id, "bob");
        assert_eq!(alice_friends[0].direction, "outgoing");

        let bob_friends = db.get_friends("bob").await.unwrap();
        assert_eq!(bob_friends.len(), 1);
        assert_eq!(bob_friends[0].friend_id, "alice");
        assert_eq!(bob_friends[0].direction, "incoming");

        // Alice cannot self-accept her own outgoing request
        let self_acc = db.accept_friend_request("alice", "bob").await;
        assert!(self_acc.is_err());

        // Bob accepts Alice's request
        db.accept_friend_request("bob", "alice").await.unwrap();
        let alice_after = db.get_friends("alice").await.unwrap();
        assert_eq!(alice_after[0].status, "accepted");
        assert_eq!(alice_after[0].direction, "accepted");
        let bob_after = db.get_friends("bob").await.unwrap();
        assert_eq!(bob_after[0].status, "accepted");
        assert_eq!(bob_after[0].direction, "accepted");
    }

    #[tokio::test]
    async fn daily_challenges_reset_when_utc_date_changes() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("u1", "Player1").await.unwrap();
        db.update_challenge_progress("u1", "wins", 2).await.unwrap();

        let before = db.get_daily_challenges("u1").await.unwrap();
        assert_eq!(before.iter().find(|c| c.id == "win_3").unwrap().current, 2);

        // Simulate stale reset date from yesterday
        db.set_last_daily_reset_for_test("1999-01-01")
            .await
            .unwrap();
        let after = db.get_daily_challenges("u1").await.unwrap();
        assert_eq!(after.iter().find(|c| c.id == "win_3").unwrap().current, 0);
    }

    #[tokio::test]
    async fn zero_boot_match_does_not_farm_wins_or_challenges() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("u1", "U1").await.unwrap();
        db.get_or_create_user("u2", "U2").await.unwrap();

        db.save_match_result(MatchResultInput {
            match_id: "m_free".to_string(),
            player_ids: vec!["u1".to_string(), "u2".to_string()],
            winner_id: "u1".to_string(),
            duration_sec: 15,
            pot_amount: 0,
            ended_at: Utc::now(),
            metadata: Value::Object(Default::default()),
        })
        .await
        .unwrap();

        let u1 = db.get_user_by_id("u1").await.unwrap().unwrap();
        assert_eq!(u1.wins, 0);
        assert_eq!(u1.games_played, 0);
        let hist = db.get_match_history("u1", 10).await.unwrap();
        assert_eq!(hist.len(), 1);
    }

    #[tokio::test]
    async fn atomic_boot_charge_prevents_negative_balance() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("rich", "Rich").await.unwrap();
        db.get_or_create_user("poor", "Poor").await.unwrap();
        db.update_coins_directly("poor", -950).await.unwrap(); // 50 left

        let broke = db
            .charge_match_boots(&["rich".to_string(), "poor".to_string()], 100)
            .await
            .unwrap();
        assert_eq!(broke, vec!["poor".to_string()]);
        // Rich must NOT have been charged when transaction aborted
        assert_eq!(
            db.get_user_by_id("rich").await.unwrap().unwrap().coins,
            1000
        );
        assert_eq!(db.get_user_by_id("poor").await.unwrap().unwrap().coins, 50);

        // Cannot go negative directly
        let err = db.update_coins_directly("poor", -100).await.unwrap_err();
        assert!(matches!(err, DbError::InsufficientFunds));
    }

    #[tokio::test]
    async fn delete_user_removes_user_rows() {
        let db = Database::connect(":memory:").await.unwrap();
        db.get_or_create_user("u1", "Player1").await.unwrap();
        db.update_challenge_progress("u1", "wins", 1).await.unwrap();

        db.delete_user("u1").await.unwrap();

        assert!(db.get_user_by_id("u1").await.unwrap().is_none());
    }
}
