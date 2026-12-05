use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use super::deck::Card;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MatchStats {
    pub successful_bluffs: i64,
    pub bluffs_caught: i64,
    pub bluffs_caught_by_others: i64,
    pub false_alarms: i64,
    pub turns_played: i64,
    pub total_cards_played: i64,
}

#[derive(Debug, Clone)]
pub struct Player {
    pub id: String,
    pub name: String,
    pub avatar_url: String,
    pub session_id: String,
    pub hand: Vec<Card>,
    pub is_connected: bool,
    pub wins: i64,
    pub has_passed: bool,
    pub is_disconnected: bool,
    pub is_bot: bool,
    pub stats: MatchStats,
}

impl Player {
    pub fn new(
        id: impl Into<String>,
        name: impl Into<String>,
        avatar_url: impl Into<String>,
    ) -> Self {
        Self {
            id: id.into(),
            name: name.into(),
            avatar_url: avatar_url.into(),
            session_id: String::new(),
            hand: Vec::new(),
            is_connected: true,
            wins: 0,
            has_passed: false,
            is_disconnected: false,
            is_bot: false,
            stats: MatchStats::default(),
        }
    }

    pub fn has_cards(&self, card_ids: &[String]) -> bool {
        let mut seen = HashSet::with_capacity(card_ids.len());
        for id in card_ids {
            if !seen.insert(id.as_str()) {
                return false;
            }
            if !self.hand.iter().any(|c| &c.id == id) {
                return false;
            }
        }
        true
    }

    pub fn remove_cards(&mut self, card_ids: &[String]) -> Vec<Card> {
        let id_set: HashSet<&str> = card_ids.iter().map(String::as_str).collect();
        let mut removed = Vec::with_capacity(card_ids.len());
        let mut remaining = Vec::with_capacity(self.hand.len());

        for card in self.hand.drain(..) {
            if id_set.contains(card.id.as_str()) {
                removed.push(card);
            } else {
                remaining.push(card);
            }
        }
        self.hand = remaining;
        removed
    }

    pub fn add_cards(&mut self, cards: impl IntoIterator<Item = Card>) {
        self.hand.extend(cards);
    }
}

pub fn default_player_name(player_id: &str, name: &str) -> String {
    if !name.trim().is_empty() {
        name.to_string()
    } else {
        format!("Player {player_id}")
    }
}
