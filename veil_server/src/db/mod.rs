use std::{collections::HashMap, path::Path, str::FromStr, sync::Arc, time::Duration};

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
use tokio::sync::Mutex;

use crate::{game::calculate_rank, protocol::UserStatsDto};

#[derive(Debug, Error)]
pub enum DbError {
    #[error("sqlx error: {0}")]
    Sqlx(#[from] sqlx::Error),
    #[error("migration error: {0}")]
    Migrate(#[from] sqlx::migrate::MigrateError),
    #[error("user is banned")]
    UserBanned,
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
    pool: SqlitePool,
    coin_buffer: Arc<Mutex<HashMap<String, i64>>>,
}

impl Database {
    pub async fn connect(db_path: &str) -> Result<Self, DbError> {
        let url = if db_path == ":memory:" {
            "sqlite::memory:".to_string()
        } else {
            if let Some(parent) = Path::new(db_path).parent()
                && !parent.as_os_str().is_empty()
            {
                let _ = std::fs::create_dir_all(parent);
            }
            format!("sqlite://{db_path}")
        };

        let opts = SqliteConnectOptions::from_str(&url)?
            .create_if_missing(true)
            .journal_mode(SqliteJournalMode::Wal)
            .synchronous(SqliteSynchronous::Normal)
            .busy_timeout(Duration::from_secs(5));

        // Serialize SQLite writes via max_connections(1) (#39 fix for SQLITE_BUSY).
        let pool = SqlitePoolOptions::new()
            .max_connections(1)
            .connect_with(opts)
            .await?;

        sqlx::migrate!("./migrations").run(&pool).await?;

        let db = Self {
            pool,
            coin_buffer: Arc::new(Mutex::new(HashMap::new())),
        };
        db.seed_challenges().await?;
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
            .execute(&self.pool)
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
        .fetch_optional(&self.pool)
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
                    .execute(&self.pool)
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
                .execute(&self.pool)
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
        .fetch_optional(&self.pool)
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
                .execute(&self.pool)
                .await?;
        }
        if let Some(a) = avatar.filter(|s| !s.trim().is_empty()) {
            sqlx::query("UPDATE users SET avatar = ? WHERE user_id = ?")
                .bind(a.trim())
                .bind(id)
                .execute(&self.pool)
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
        let mut tx = self.pool.begin().await?;
        if amount < 0 {
            let current: i64 = sqlx::query_scalar("SELECT coins FROM users WHERE user_id = ?")
                .bind(id)
                .fetch_one(&mut *tx)
                .await?;
            if current + amount < 0 {
                return Err(DbError::InsufficientFunds);
            }
        }
        sqlx::query("UPDATE users SET coins = coins + ? WHERE user_id = ?")
            .bind(amount)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }

    pub async fn buffer_coin_update(&self, user_id: &str, amount: i64) {
        if amount == 0 {
            return;
        }
        let mut guard = self.coin_buffer.lock().await;
        *guard.entry(user_id.to_string()).or_insert(0) += amount;
    }

    pub async fn flush_coins(&self) -> Result<(), DbError> {
        let updates = {
            let mut guard = self.coin_buffer.lock().await;
            if guard.is_empty() {
                return Ok(());
            }
            std::mem::take(&mut *guard)
        };

        let mut tx = match self.pool.begin().await {
            Ok(tx) => tx,
            Err(e) => {
                self.restore_coin_buffer(updates).await;
                return Err(e.into());
            }
        };

        for (uid, amount) in &updates {
            if *amount == 0 {
                continue;
            }
            if let Err(e) = sqlx::query("UPDATE users SET coins = coins + ? WHERE user_id = ?")
                .bind(*amount)
                .bind(uid)
                .execute(&mut *tx)
                .await
            {
                let _ = tx.rollback().await;
                self.restore_coin_buffer(updates).await;
                return Err(e.into());
            }
        }

        if let Err(e) = tx.commit().await {
            self.restore_coin_buffer(updates).await;
            return Err(e.into());
        }

        Ok(())
    }

    async fn restore_coin_buffer(&self, updates: HashMap<String, i64>) {
        let mut guard = self.coin_buffer.lock().await;
        for (uid, amount) in updates {
            *guard.entry(uid).or_insert(0) += amount;
        }
    }

    pub async fn get_leaderboard(&self, limit: i64) -> Result<Vec<UserStatsDto>, DbError> {
        let rows = sqlx::query(
            "SELECT user_id, name, nickname, avatar, games_played, wins, losses, coins
             FROM users WHERE is_banned = 0 ORDER BY wins DESC LIMIT ?",
        )
        .bind(limit.clamp(1, 100))
        .fetch_all(&self.pool)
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
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn delete_user(&self, id: &str) -> Result<(), DbError> {
        let mut tx = self.pool.begin().await?;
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

        let mut tx = self.pool.begin().await?;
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
        tx.commit().await?;

        // Post-match rewards & challenge progress
        for pid in &input.player_ids {
            let is_winner = pid == &input.winner_id;
            if is_winner && input.pot_amount > 0 {
                self.buffer_coin_update(pid, input.pot_amount).await;
            }
            let _ = self.update_challenge_progress(pid, "games_played", 1).await;
            if is_winner {
                let _ = self.update_challenge_progress(pid, "wins", 1).await;
                if input.pot_amount > 0 {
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
        let pattern = format!("%\"{user_id}\"%");
        let rows = sqlx::query(
            "SELECT match_id, created_at, ended_at, players_json, winner_id, metadata
             FROM matches WHERE players_json LIKE ? ORDER BY ended_at DESC LIMIT ?",
        )
        .bind(pattern)
        .bind(limit.clamp(1, 50))
        .fetch_all(&self.pool)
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
        if user_id == friend_id || friend_id.trim().is_empty() {
            return Ok(());
        }
        sqlx::query(
            "INSERT INTO friends (user_id, friend_id, status, created_at)
             VALUES (?, ?, 'pending', ?) ON CONFLICT DO NOTHING",
        )
        .bind(user_id)
        .bind(friend_id)
        .bind(Utc::now())
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn accept_friend_request(
        &self,
        user_id: &str,
        friend_id: &str,
    ) -> Result<(), DbError> {
        let now = Utc::now();
        let mut tx = self.pool.begin().await?;
        sqlx::query("UPDATE friends SET status = 'accepted' WHERE user_id = ? AND friend_id = ?")
            .bind(friend_id)
            .bind(user_id)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO friends (user_id, friend_id, status, created_at)
             VALUES (?, ?, 'accepted', ?)
             ON CONFLICT(user_id, friend_id) DO UPDATE SET status = 'accepted'",
        )
        .bind(user_id)
        .bind(friend_id)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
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
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn get_friends(&self, user_id: &str) -> Result<Vec<FriendRecord>, DbError> {
        let rows = sqlx::query(
            "SELECT f.friend_id, f.status, f.created_at, u.name, u.nickname, u.avatar, u.wins, u.last_seen
             FROM friends f
             JOIN users u ON f.friend_id = u.user_id
             WHERE f.user_id = ?",
        )
        .bind(user_id)
        .fetch_all(&self.pool)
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
                    friend_id: r.try_get("friend_id").unwrap_or_default(),
                    status: r
                        .try_get("status")
                        .unwrap_or_else(|_| "pending".to_string()),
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

    pub async fn get_daily_challenges(
        &self,
        user_id: &str,
    ) -> Result<Vec<DailyChallengeRecord>, DbError> {
        let rows = sqlx::query(
            "SELECT c.id, c.title, c.description, c.goal, c.reward, c.type,
                    COALESCE(uc.current, 0) AS current,
                    COALESCE(uc.is_claimed, 0) AS is_claimed
             FROM challenges c
             LEFT JOIN user_challenges uc ON c.id = uc.challenge_id AND uc.user_id = ?",
        )
        .bind(user_id)
        .fetch_all(&self.pool)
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
        let ids: Vec<String> = sqlx::query_scalar("SELECT id FROM challenges WHERE type = ?")
            .bind(challenge_type)
            .fetch_all(&self.pool)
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
            .execute(&self.pool)
            .await?;
        }
        Ok(())
    }

    pub async fn claim_challenge_reward(
        &self,
        user_id: &str,
        challenge_id: &str,
    ) -> Result<i64, DbError> {
        let mut tx = self.pool.begin().await?;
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
        sqlx::query("DELETE FROM user_challenges")
            .execute(&self.pool)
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
}
