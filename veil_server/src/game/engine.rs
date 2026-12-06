use std::collections::{HashMap, HashSet};

use chrono::Utc;
use rand::seq::SliceRandom;
use serde::Serialize;
use thiserror::Error;

use super::{
    deck::{Card, Rank, new_shuffled_deck},
    player::Player,
};

pub const MIN_CARDS_PER_PLAY: usize = 1;
pub const MAX_CARDS_PER_PLAY: usize = 4;
pub const DECK_SIZE: usize = 52;
pub const MIN_PLAYERS: usize = 2;
pub const ABSOLUTE_MAX_PLAYERS: usize = 10;

#[derive(Debug, Error)]
pub enum GameError {
    #[error("cannot join active game")]
    CannotJoinActiveGame,
    #[error("game full")]
    GameFull,
    #[error("player already in game")]
    PlayerAlreadyInGame,
    #[error("not enough players")]
    NotEnoughPlayers,
    #[error("not thinking phase")]
    NotThinkingPhase,
    #[error("not your turn")]
    NotYourTurn,
    #[error("invalid card count (must be 1-4)")]
    InvalidCardCount,
    #[error("you don't possess these cards")]
    CardsNotPossessed,
    #[error("must play current round rank")]
    WrongRoundRank,
    #[error("cannot challenge now")]
    CannotChallengeNow,
    #[error("not your turn to challenge")]
    NotYourTurnToChallenge,
    #[error("nothing to challenge")]
    NothingToChallenge,
    #[error("cannot pass now")]
    CannotPassNow,
    #[error("deck inconsistency: {0}")]
    DeckInconsistency(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Phase {
    Lobby,
    Starting,
    Thinking,
    Challenging,
    Revealing,
    Finished,
}

impl Phase {
    pub const fn as_str(self) -> &'static str {
        match self {
            Phase::Lobby => "lobby",
            Phase::Starting => "starting",
            Phase::Thinking => "thinking",
            Phase::Challenging => "challenging",
            Phase::Revealing => "revealing",
            Phase::Finished => "finished",
        }
    }
}

#[derive(Debug, Clone)]
pub struct LastMove {
    pub player_id: String,
    pub declared_rank: Rank,
    pub actual_cards: Vec<Card>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PublicParticipant {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    pub session_id: String,
    pub name: String,
    pub avatar_url: String,
    pub rank: String,
    pub is_disconnected: bool,
    pub card_count: usize,
    pub is_active: bool,
}

#[derive(Debug)]
pub struct Game {
    pub phase: Phase,
    pub players: Vec<Player>,
    pub turn_order: Vec<String>,
    pub active_idx: usize,
    pub current_player_id: String,
    pub start_time: i64,
    pub turn_start_time: i64,
    pub pile: Vec<Card>,
    pub discarded_count: usize,
    pub last_move: Option<LastMove>,
    pub declared_rank: Option<Rank>,
    pub last_event: Option<String>,
    pub last_event_id: Option<String>,
    pub last_event_actor_id: Option<String>,
    pub last_event_card_count: usize,
    pub last_bluff_winner_id: Option<String>,
    pub last_bluff_loser_id: Option<String>,
    pub pending_challenger_id: Option<String>,
    pub is_bluff_successful: bool,
    pub winner_id: Option<String>,
    pub game_log: Vec<String>,
    pub max_players: usize,
    event_counter: u64,
    next_session_num: usize,
}

impl Default for Game {
    fn default() -> Self {
        Self::new(ABSOLUTE_MAX_PLAYERS)
    }
}

impl Game {
    pub fn new(max_players: usize) -> Self {
        Self {
            phase: Phase::Lobby,
            players: Vec::new(),
            turn_order: Vec::new(),
            active_idx: 0,
            current_player_id: String::new(),
            start_time: 0,
            turn_start_time: 0,
            pile: Vec::new(),
            discarded_count: 0,
            last_move: None,
            declared_rank: None,
            last_event: None,
            last_event_id: None,
            last_event_actor_id: None,
            last_event_card_count: 0,
            last_bluff_winner_id: None,
            last_bluff_loser_id: None,
            pending_challenger_id: None,
            is_bluff_successful: false,
            winner_id: None,
            game_log: Vec::new(),
            max_players: max_players.clamp(MIN_PLAYERS, ABSOLUTE_MAX_PLAYERS),
            event_counter: 0,
            next_session_num: 1,
        }
    }

    pub fn session_id_for(&self, player_id: &str) -> Option<&str> {
        self.player(player_id).map(|p| p.session_id.as_str())
    }

    pub fn player(&self, id: &str) -> Option<&Player> {
        self.players.iter().find(|p| p.id == id)
    }

    pub fn player_mut(&mut self, id: &str) -> Option<&mut Player> {
        self.players.iter_mut().find(|p| p.id == id)
    }

    pub fn active_player_id(&self) -> &str {
        self.turn_order
            .get(self.active_idx)
            .map(String::as_str)
            .unwrap_or("")
    }

    pub fn is_active(&self) -> bool {
        matches!(
            self.phase,
            Phase::Thinking | Phase::Challenging | Phase::Revealing
        )
    }

    pub fn is_in_lobby_phase(&self) -> bool {
        matches!(self.phase, Phase::Lobby | Phase::Starting)
    }

    pub fn add_player(
        &mut self,
        id: impl Into<String>,
        name: impl Into<String>,
        avatar: impl Into<String>,
    ) -> Result<(), GameError> {
        self.add_player_with_wins(id, name, avatar, 0)
    }

    pub fn add_player_with_wins(
        &mut self,
        id: impl Into<String>,
        name: impl Into<String>,
        avatar: impl Into<String>,
        wins: i64,
    ) -> Result<(), GameError> {
        let id = id.into();
        if self.phase != Phase::Lobby {
            return Err(GameError::CannotJoinActiveGame);
        }
        if self.players.len() >= self.max_players {
            return Err(GameError::GameFull);
        }
        if self.player(&id).is_some() {
            return Err(GameError::PlayerAlreadyInGame);
        }
        let mut player = Player::new(id, name, avatar);
        player.wins = wins;
        player.session_id = format!("p{}", self.next_session_num);
        self.next_session_num += 1;
        self.players.push(player);
        Ok(())
    }

    pub fn remove_player(&mut self, id: &str) {
        if let Some(pos) = self.players.iter().position(|p| p.id == id) {
            let removed = self.players.remove(pos);
            if !removed.hand.is_empty() {
                self.pile.extend(removed.hand);
            }
        } else {
            return;
        }

        let mut removed_before_active = false;
        let mut new_turn_order = Vec::with_capacity(self.turn_order.len());
        for (idx, pid) in self.turn_order.iter().enumerate() {
            if pid == id {
                if idx < self.active_idx {
                    removed_before_active = true;
                }
            } else {
                new_turn_order.push(pid.clone());
            }
        }
        self.turn_order = new_turn_order;

        if removed_before_active && self.active_idx > 0 {
            self.active_idx -= 1;
        }
        if !self.turn_order.is_empty() && self.active_idx >= self.turn_order.len() {
            self.active_idx = 0;
        }
        self.current_player_id = self.active_player_id().to_string();
        if !self.turn_order.is_empty()
            && self
                .player(&self.current_player_id)
                .is_some_and(|p| p.is_disconnected)
        {
            self.advance_turn();
        }
        if self.phase == Phase::Challenging
            && self.last_move.is_some()
            && !self.turn_order.is_empty()
            && (self.check_all_passed()
                || self
                    .last_move
                    .as_ref()
                    .is_some_and(|m| m.player_id == self.active_player_id()))
        {
            self.resolve_all_passed();
        }
    }

    pub fn start(&mut self) -> Result<(), GameError> {
        if self.players.len() < MIN_PLAYERS {
            return Err(GameError::NotEnoughPlayers);
        }

        // Reset round state in case of restart
        self.pile.clear();
        self.discarded_count = 0;
        self.last_move = None;
        self.declared_rank = None;
        self.last_bluff_winner_id = None;
        self.last_bluff_loser_id = None;
        self.pending_challenger_id = None;
        self.winner_id = None;
        self.is_bluff_successful = false;
        self.game_log.clear();

        for p in &mut self.players {
            p.hand.clear();
            p.has_passed = false;
            if p.session_id.is_empty() {
                p.session_id = format!("p{}", self.next_session_num);
                self.next_session_num += 1;
            }
        }

        // 1. Shuffle turn order
        let mut rng = rand::rng();
        let mut order: Vec<String> = self.players.iter().map(|p| p.id.clone()).collect();
        order.shuffle(&mut rng);
        self.turn_order = order;
        self.active_idx = 0;

        // 2. Fair round-robin card distribution (all 52 cards)
        let deck = new_shuffled_deck();
        let n = self.players.len();
        let cards_per_player = deck.len() / n;
        let remainder = deck.len() % n;
        let mut cursor = 0;

        for (i, p) in self.players.iter_mut().enumerate() {
            let count = cards_per_player + usize::from(i < remainder);
            let end = (cursor + count).min(deck.len());
            p.add_cards(deck[cursor..end].iter().cloned());
            cursor = end;
        }

        self.phase = Phase::Thinking;
        self.set_event("shuffling", None, 0);
        self.turn_start_time = Utc::now().timestamp();
        self.current_player_id = self.active_player_id().to_string();
        Ok(())
    }

    pub fn play_cards(
        &mut self,
        player_id: &str,
        card_ids: &[String],
        declared_rank: Rank,
    ) -> Result<(), GameError> {
        if !matches!(self.phase, Phase::Thinking | Phase::Challenging) {
            return Err(GameError::NotThinkingPhase);
        }
        if self.active_player_id() != player_id {
            return Err(GameError::NotYourTurn);
        }
        if card_ids.len() < MIN_CARDS_PER_PLAY || card_ids.len() > MAX_CARDS_PER_PLAY {
            return Err(GameError::InvalidCardCount);
        }

        let has_all = self
            .player(player_id)
            .map(|p| p.has_cards(card_ids))
            .unwrap_or(false);
        if !has_all {
            return Err(GameError::CardsNotPossessed);
        }

        if let Some(round_rank) = self.declared_rank
            && round_rank != declared_rank
        {
            return Err(GameError::WrongRoundRank);
        }

        // If playing over a previous move, that previous bluff survived unchallenged.
        self.record_previous_bluff_success();
        if let Some(prev_id) = self.last_move.as_ref().map(|m| m.player_id.clone())
            && prev_id != player_id
            && self.player(&prev_id).is_some_and(|p| p.hand.is_empty())
        {
            self.finish_game(&prev_id);
            return Ok(());
        }

        let (removed, player_name) = {
            let p = self
                .player_mut(player_id)
                .ok_or(GameError::CardsNotPossessed)?;
            let removed = p.remove_cards(card_ids);
            p.stats.turns_played += 1;
            p.stats.total_cards_played += card_ids.len() as i64;
            (removed, p.name.clone())
        };

        self.pile.extend(removed.iter().cloned());
        self.last_move = Some(LastMove {
            player_id: player_id.to_string(),
            declared_rank,
            actual_cards: removed,
        });

        if self.declared_rank.is_none() {
            self.declared_rank = Some(declared_rank);
        }

        self.last_bluff_winner_id = None;
        self.last_bluff_loser_id = None;
        self.reset_pass_flags();
        self.advance_turn();
        self.phase = Phase::Challenging;

        self.set_event("cardsPlayed", Some(player_id), card_ids.len());
        self.add_to_log(format!(
            "{player_name} claimed {} {}(s)",
            card_ids.len(),
            declared_rank.as_str()
        ));

        // NOTE (#40 fix): Do NOT set Phase::Finished here when p.hand.is_empty()!
        // Opponents must get a chance to challenge the final play first.
        Ok(())
    }

    pub fn challenge(&mut self, challenger_id: &str) -> Result<bool, GameError> {
        if self.phase != Phase::Challenging {
            return Err(GameError::CannotChallengeNow);
        }
        if self.active_player_id() != challenger_id {
            return Err(GameError::NotYourTurnToChallenge);
        }
        let last = self
            .last_move
            .as_ref()
            .ok_or(GameError::NothingToChallenge)?;
        if last.player_id == challenger_id {
            return Err(GameError::CannotChallengeNow);
        }

        let is_bluff = last
            .actual_cards
            .iter()
            .any(|c| c.rank != last.declared_rank);

        self.phase = Phase::Revealing;
        self.is_bluff_successful = is_bluff;
        self.pending_challenger_id = Some(challenger_id.to_string());
        self.set_event("bluffCalled", Some(challenger_id), 0);

        Ok(is_bluff)
    }

    pub fn resolve_challenge(&mut self, fallback_challenger_id: &str) -> Option<String> {
        if self.phase != Phase::Revealing {
            return None;
        }
        let challenger_id = self
            .pending_challenger_id
            .take()
            .unwrap_or_else(|| fallback_challenger_id.to_string());
        let last = self.last_move.clone()?;
        let bluffer_id = last.player_id;

        let (loser_id, winner_id) = if self.is_bluff_successful {
            if let Some(c) = self.player_mut(&challenger_id) {
                c.stats.bluffs_caught += 1;
            }
            if let Some(b) = self.player_mut(&bluffer_id) {
                b.stats.bluffs_caught_by_others += 1;
            }
            (bluffer_id.clone(), challenger_id.clone())
        } else {
            if let Some(c) = self.player_mut(&challenger_id) {
                c.stats.false_alarms += 1;
            }
            (challenger_id.clone(), bluffer_id.clone())
        };

        let pile_count = self.pile.len();
        self.give_pile_to(&loser_id);
        self.reset_round();
        self.last_bluff_winner_id = Some(winner_id.clone());
        self.last_bluff_loser_id = Some(loser_id.clone());
        self.set_event("cardsPickedUp", Some(&loser_id), pile_count);

        let bluffer_name = self
            .player(&bluffer_id)
            .map(|p| p.name.clone())
            .unwrap_or_else(|| bluffer_id.clone());
        let challenger_name = self
            .player(&challenger_id)
            .map(|p| p.name.clone())
            .unwrap_or_else(|| challenger_id.clone());
        let loser_name = self
            .player(&loser_id)
            .map(|p| p.name.clone())
            .unwrap_or_else(|| loser_id.clone());

        let result_label = if self.is_bluff_successful {
            "BLUFF CAUGHT!"
        } else {
            "FALSE ALARM!"
        };
        self.add_to_log(format!(
            "{result_label} on {bluffer_name} by {challenger_name}. {loser_name} picks up {pile_count} cards."
        ));

        // Deferred win check (#40 fix): if bluffer had 0 cards and it was a false alarm,
        // bluffer now wins!
        if !self.is_bluff_successful && self.player(&bluffer_id).is_some_and(|p| p.hand.is_empty())
        {
            self.finish_game(&bluffer_id);
            return Some(format!("{loser_id} lost the challenge!"));
        }

        self.set_turn(&winner_id);
        Some(format!("{loser_id} lost the challenge!"))
    }

    pub fn pass(&mut self, player_id: &str) -> Result<(), GameError> {
        // #40 fix: Pass is only valid during PhaseChallenging when there is a LastMove.
        if self.phase != Phase::Challenging || self.last_move.is_none() {
            return Err(GameError::CannotPassNow);
        }
        if self.active_player_id() != player_id {
            return Err(GameError::NotYourTurn);
        }

        let player_name = {
            let p = self.player_mut(player_id).ok_or(GameError::NotYourTurn)?;
            p.has_passed = true;
            p.name.clone()
        };

        if self.check_all_passed() {
            self.resolve_all_passed();
        } else {
            self.set_event("passed", Some(player_id), 0);
            self.add_to_log(format!("{player_name} passed"));
            self.advance_turn();
        }

        Ok(())
    }

    fn resolve_all_passed(&mut self) {
        let last_mover_id = self.last_move.as_ref().map(|m| m.player_id.clone());
        self.record_previous_bluff_success();

        // Pile is discarded when everyone passes
        self.discarded_count += self.pile.len();
        self.reset_round();
        self.set_event("pileDiscarded", None, 0);
        self.add_to_log("Everyone passed. Pile discarded.");

        if let Some(mover_id) = last_mover_id {
            // Deferred win check (#40 fix): if last mover reached 0 cards and everyone passed
            if self.player(&mover_id).is_some_and(|p| p.hand.is_empty()) {
                self.finish_game(&mover_id);
                return;
            }
            self.set_turn(&mover_id);
        }
    }

    pub fn handle_turn_timeout(&mut self) -> bool {
        let active_id = self.active_player_id().to_string();
        if active_id.is_empty() {
            return false;
        }
        match self.phase {
            Phase::Challenging => self.pass(&active_id).is_ok(),
            Phase::Thinking => {
                // Auto-play 1 card so the game never stalls
                let card = self
                    .player(&active_id)
                    .and_then(|p| p.hand.first().cloned());
                if let Some(c) = card {
                    let rank = self.declared_rank.unwrap_or(c.rank);
                    self.play_cards(&active_id, &[c.id], rank).is_ok()
                } else {
                    false
                }
            }
            _ => false,
        }
    }

    pub fn verify_deck_consistency(&self) -> Result<(), GameError> {
        let mut seen = HashSet::with_capacity(DECK_SIZE);
        let mut total = self.discarded_count;

        for c in &self.pile {
            if !seen.insert(c.id.as_str()) {
                return Err(GameError::DeckInconsistency(format!(
                    "duplicate card in pile: {}",
                    c.id
                )));
            }
            total += 1;
        }

        for p in &self.players {
            for c in &p.hand {
                if !seen.insert(c.id.as_str()) {
                    return Err(GameError::DeckInconsistency(format!(
                        "duplicate card in player {} hand: {}",
                        p.id, c.id
                    )));
                }
                total += 1;
            }
        }

        if self.is_active() && total != DECK_SIZE {
            return Err(GameError::DeckInconsistency(format!(
                "expected {DECK_SIZE} cards, found {total}"
            )));
        }

        Ok(())
    }

    pub fn participants_view(&self, owner_id: &str) -> Vec<PublicParticipant> {
        let active_id = self.active_player_id();
        let player_map: HashMap<&str, &Player> =
            self.players.iter().map(|p| (p.id.as_str(), p)).collect();

        if !self.turn_order.is_empty() {
            self.turn_order
                .iter()
                .filter_map(|pid| player_map.get(pid.as_str()).copied())
                .map(|p| self.to_public_participant(p, owner_id, active_id))
                .collect()
        } else {
            self.players
                .iter()
                .map(|p| self.to_public_participant(p, owner_id, active_id))
                .collect()
        }
    }

    fn to_public_participant(
        &self,
        p: &Player,
        owner_id: &str,
        active_id: &str,
    ) -> PublicParticipant {
        PublicParticipant {
            id: (p.id == owner_id).then(|| p.id.clone()),
            session_id: p.session_id.clone(),
            name: p.name.clone(),
            avatar_url: p.avatar_url.clone(),
            rank: calculate_rank(p.wins).to_string(),
            is_disconnected: p.is_disconnected,
            card_count: p.hand.len(),
            is_active: p.id == active_id && self.phase != Phase::Finished,
        }
    }

    pub fn finish_game(&mut self, winner_id: &str) {
        self.phase = Phase::Finished;
        self.winner_id = Some(winner_id.to_string());
        self.set_event("gameOver", Some(winner_id), 0);
        let winner_name = self
            .player(winner_id)
            .map(|p| p.name.clone())
            .unwrap_or_else(|| winner_id.to_string());
        self.add_to_log(format!("{winner_name} won the game!"));
    }

    fn record_previous_bluff_success(&mut self) {
        let Some(last) = &self.last_move else {
            return;
        };
        let was_bluff = last
            .actual_cards
            .iter()
            .any(|c| c.rank != last.declared_rank);
        if was_bluff {
            let pid = last.player_id.clone();
            if let Some(p) = self.player_mut(&pid) {
                p.stats.successful_bluffs += 1;
            }
        }
    }

    fn advance_turn(&mut self) {
        if self.turn_order.is_empty() {
            return;
        }
        let len = self.turn_order.len();
        for _ in 0..len {
            self.active_idx = (self.active_idx + 1) % len;
            let pid = &self.turn_order[self.active_idx];
            if self
                .players
                .iter()
                .find(|p| &p.id == pid)
                .is_some_and(|p| !p.is_disconnected)
            {
                self.turn_start_time = Utc::now().timestamp();
                self.current_player_id = pid.clone();
                return;
            }
        }
        self.turn_start_time = Utc::now().timestamp();
        self.current_player_id = self.active_player_id().to_string();
    }

    fn set_turn(&mut self, player_id: &str) {
        if let Some(pos) = self.turn_order.iter().position(|id| id == player_id) {
            self.active_idx = pos;
            self.current_player_id = player_id.to_string();
            self.turn_start_time = Utc::now().timestamp();
            if self.player(player_id).is_some_and(|p| p.is_disconnected) {
                self.advance_turn();
            }
        } else if !self.turn_order.is_empty() {
            self.advance_turn();
        }
    }

    fn give_pile_to(&mut self, player_id: &str) {
        let pile = std::mem::take(&mut self.pile);
        if let Some(p) = self.player_mut(player_id) {
            p.add_cards(pile);
        } else {
            // Player was removed during reveal; treat orphaned pile cards as discarded
            self.discarded_count += pile.len();
        }
    }

    fn reset_round(&mut self) {
        self.pile.clear();
        self.declared_rank = None;
        self.last_move = None;
        self.last_bluff_winner_id = None;
        self.last_bluff_loser_id = None;
        self.reset_pass_flags();
        self.phase = Phase::Thinking;
    }

    fn reset_pass_flags(&mut self) {
        for p in &mut self.players {
            p.has_passed = false;
        }
    }

    fn check_all_passed(&self) -> bool {
        let mover_id = self.last_move.as_ref().map(|m| m.player_id.as_str());
        let required_passers = self
            .players
            .iter()
            .filter(|p| !p.is_disconnected && Some(p.id.as_str()) != mover_id)
            .count();
        if required_passers == 0 {
            return true;
        }
        let pass_count = self
            .players
            .iter()
            .filter(|p| !p.is_disconnected && Some(p.id.as_str()) != mover_id && p.has_passed)
            .count();
        pass_count >= required_passers
    }

    fn set_event(&mut self, event: &str, actor_id: Option<&str>, card_count: usize) {
        self.event_counter += 1;
        self.last_event = Some(event.to_string());
        self.last_event_id = Some(format!(
            "{}_{}",
            Utc::now().timestamp_millis(),
            self.event_counter
        ));
        self.last_event_actor_id = actor_id.map(ToOwned::to_owned);
        self.last_event_card_count = card_count;
    }

    fn add_to_log(&mut self, msg: impl Into<String>) {
        self.game_log.insert(0, msg.into());
        self.game_log.truncate(15);
    }
}

pub const fn calculate_rank(wins: i64) -> &'static str {
    match wins {
        ..=4 => "Novice",
        5..=19 => "Apprentice",
        20..=49 => "Adept",
        50..=99 => "Expert",
        100..=199 => "Master",
        _ => "Legend",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::game::deck::Suit;

    fn card(id: &str, rank: Rank) -> Card {
        Card {
            id: id.to_string(),
            suit: Suit::Spades,
            rank,
        }
    }

    #[test]
    fn deal_distributes_52_cards_fairly() {
        for n in [2, 3, 5, 7, 10] {
            let mut g = Game::new(10);
            for i in 0..n {
                g.add_player(format!("p{i}"), format!("P{i}"), "").unwrap();
            }
            g.start().unwrap();
            g.verify_deck_consistency().unwrap();
            let min = g.players.iter().map(|p| p.hand.len()).min().unwrap();
            let max = g.players.iter().map(|p| p.hand.len()).max().unwrap();
            assert!(
                max - min <= 1,
                "unfair deal for {n} players: min={min}, max={max}"
            );
        }
    }

    #[test]
    fn pass_rejected_in_thinking_phase() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.start().unwrap();
        let active = g.active_player_id().to_string();
        let err = g.pass(&active).unwrap_err();
        assert!(matches!(err, GameError::CannotPassNow));
    }

    #[test]
    fn last_card_allows_challenge_and_caught_bluff_continues() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.start().unwrap();
        g.set_turn("p1");
        g.player_mut("p1").unwrap().hand = vec![card("c1", Rank::Two)];
        g.player_mut("p2").unwrap().hand = vec![card("c2", Rank::Ace)];

        g.play_cards("p1", &["c1".into()], Rank::Ace).unwrap();
        // Must still be challenging, not finished!
        assert_eq!(g.phase, Phase::Challenging);
        assert!(g.winner_id.is_none());

        let is_bluff = g.challenge("p2").unwrap();
        assert!(is_bluff);
        g.resolve_challenge("p2").unwrap();

        assert_eq!(g.phase, Phase::Thinking);
        assert!(g.winner_id.is_none());
        assert_eq!(g.player("p1").unwrap().hand.len(), 1);
        assert_eq!(g.active_player_id(), "p2");
    }

    #[test]
    fn last_card_false_alarm_grants_win_to_bluffer() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.start().unwrap();
        g.set_turn("p1");
        g.player_mut("p1").unwrap().hand = vec![card("c1", Rank::Ace)];
        g.player_mut("p2").unwrap().hand = vec![card("c2", Rank::Two)];

        g.play_cards("p1", &["c1".into()], Rank::Ace).unwrap();
        let is_bluff = g.challenge("p2").unwrap();
        assert!(!is_bluff);
        g.resolve_challenge("p2").unwrap();

        assert_eq!(g.phase, Phase::Finished);
        assert_eq!(g.winner_id.as_deref(), Some("p1"));
    }

    #[test]
    fn last_card_all_pass_grants_win_to_mover() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.start().unwrap();
        g.set_turn("p1");
        g.player_mut("p1").unwrap().hand = vec![card("c1", Rank::Two)];
        g.player_mut("p2").unwrap().hand = vec![card("c2", Rank::Three)];

        g.play_cards("p1", &["c1".into()], Rank::Ace).unwrap();
        g.pass("p2").unwrap();

        assert_eq!(g.phase, Phase::Finished);
        assert_eq!(g.winner_id.as_deref(), Some("p1"));
    }

    #[test]
    fn pass_cycle_discard_gives_turn_to_last_mover_and_keeps_deck_consistent() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.add_player("p3", "P3", "").unwrap();
        g.start().unwrap();
        g.set_turn("p1");

        let c1 = g.player("p1").unwrap().hand[0].id.clone();
        g.play_cards("p1", &[c1], Rank::King).unwrap();

        let next1 = g.active_player_id().to_string();
        g.pass(&next1).unwrap();
        let next2 = g.active_player_id().to_string();
        g.pass(&next2).unwrap();

        assert_eq!(g.phase, Phase::Thinking);
        assert_eq!(g.pile.len(), 0);
        assert_eq!(g.active_player_id(), "p1");
        g.verify_deck_consistency().unwrap();
    }

    #[test]
    fn resolve_challenge_handles_removed_player_safely() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.add_player("p3", "P3", "").unwrap();
        g.start().unwrap();
        g.set_turn("p1");
        let c1 = g.player("p1").unwrap().hand[0].id.clone();
        g.play_cards("p1", &[c1], Rank::Ace).unwrap();
        let challenger = g.active_player_id().to_string();
        g.challenge(&challenger).unwrap();
        g.remove_player(&challenger);
        // Should not panic
        g.resolve_challenge(&challenger);
    }

    #[test]
    fn session_ids_assigned_in_lobby_and_preserved_on_start() {
        let mut g = Game::new(5);
        g.add_player_with_wins("uid_a", "Alice", "", 25).unwrap();
        g.add_player_with_wins("uid_b", "Bob", "", 0).unwrap();

        let s_a = g.player("uid_a").unwrap().session_id.clone();
        let s_b = g.player("uid_b").unwrap().session_id.clone();
        assert_eq!(s_a, "p1");
        assert_eq!(s_b, "p2");

        // Participants view hides opponent UID and uses session_id
        let view_a = g.participants_view("uid_a");
        assert_eq!(view_a[0].id.as_deref(), Some("uid_a"));
        assert_eq!(view_a[1].id, None);
        assert_eq!(view_a[1].session_id, "p2");
        assert_eq!(view_a[0].rank, "Adept");
        assert_eq!(view_a[1].rank, "Novice");

        g.start().unwrap();
        assert_eq!(g.player("uid_a").unwrap().session_id, s_a);
        assert_eq!(g.player("uid_b").unwrap().session_id, s_b);
    }

    #[test]
    fn revealing_resolves_using_pending_challenger_and_emits_cards_picked_up() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.add_player("p3", "P3", "").unwrap();
        g.start().unwrap();
        g.set_turn("p1");
        g.player_mut("p1").unwrap().hand = vec![card("c1", Rank::Ace), card("c4", Rank::Four)];
        g.player_mut("p2").unwrap().hand = vec![card("c2", Rank::Two)];
        g.player_mut("p3").unwrap().hand = vec![card("c3", Rank::Three)];

        g.play_cards("p1", &["c1".into()], Rank::Ace).unwrap();
        let challenger = g.active_player_id().to_string();
        assert_ne!(challenger, "p1");
        g.challenge(&challenger).unwrap();
        assert_eq!(
            g.pending_challenger_id.as_deref(),
            Some(challenger.as_str())
        );

        // Even if active_idx shifts or fallback differs, pending_challenger_id determines loser
        g.resolve_challenge("wrong_fallback");
        assert_eq!(g.last_event.as_deref(), Some("cardsPickedUp"));
        assert_eq!(g.last_event_actor_id.as_deref(), Some(challenger.as_str()));
        assert_eq!(g.last_event_card_count, 1);
        assert_eq!(g.last_bluff_winner_id.as_deref(), Some("p1"));
        assert_eq!(g.last_bluff_loser_id.as_deref(), Some(challenger.as_str()));
        assert_eq!(g.player(&challenger).unwrap().hand.len(), 2);
    }

    #[test]
    fn check_all_passed_handles_disconnected_mover_and_set_turn_skips_disconnected() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.add_player("p3", "P3", "").unwrap();
        g.start().unwrap();
        g.turn_order = vec!["p1".into(), "p2".into(), "p3".into()];
        g.set_turn("p1");
        let c1 = g.player("p1").unwrap().hand[0].id.clone();
        g.play_cards("p1", &[c1], Rank::King).unwrap();

        // Mover p1 disconnects; p2 and p3 are still connected and must both pass
        g.player_mut("p1").unwrap().is_disconnected = true;
        g.pass("p2").unwrap();
        assert_eq!(g.phase, Phase::Challenging); // p3 has not passed yet!
        g.pass("p3").unwrap();
        assert_eq!(g.phase, Phase::Thinking);
        // set_turn("p1") should skip disconnected p1 and land on p2
        assert_ne!(g.active_player_id(), "p1");
    }

    #[test]
    fn challenge_rejects_self_challenge() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.start().unwrap();
        g.turn_order = vec!["p1".into(), "p2".into()];
        g.set_turn("p1");
        let c1 = g.player("p1").unwrap().hand[0].id.clone();
        g.play_cards("p1", &[c1], Rank::Ace).unwrap();

        // Force active turn back onto mover p1 while still in Challenging
        g.set_turn("p1");
        let res = g.challenge("p1");
        assert!(matches!(res, Err(GameError::CannotChallengeNow)));
    }

    #[test]
    fn remove_player_resolves_pass_cycle_when_remaining_opponents_passed() {
        let mut g = Game::new(5);
        g.add_player("p1", "P1", "").unwrap();
        g.add_player("p2", "P2", "").unwrap();
        g.add_player("p3", "P3", "").unwrap();
        g.start().unwrap();
        g.turn_order = vec!["p1".into(), "p2".into(), "p3".into()];
        g.set_turn("p1");
        let c1 = g.player("p1").unwrap().hand[0].id.clone();
        g.play_cards("p1", &[c1], Rank::King).unwrap();

        // p2 passes, leaving p3 as the only remaining opponent
        g.pass("p2").unwrap();
        assert_eq!(g.phase, Phase::Challenging);
        assert_eq!(g.active_player_id(), "p3");

        // p3 is removed -> all remaining opponents passed -> pile discarded, p1 starts Thinking
        g.remove_player("p3");
        assert_eq!(g.phase, Phase::Thinking);
        assert_eq!(g.active_player_id(), "p1");
        assert!(g.pile.is_empty());
        assert!(g.last_move.is_none());
    }
}
