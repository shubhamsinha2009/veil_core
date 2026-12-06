# Veil Core Architecture

## Project Overview

Veil Core is a server-authoritative digital implementation of the Indian Bluff (Cheat) card game, consisting of:
- **Flutter Client (`lib/`)**: Android & Web client using `flutter_bloc` for state management and `get_it` (`lib/core/di/service_locator.dart`) for dependency injection.
- **Rust Game Server (`veil_server/`)**: Authoritative WebSocket and REST backend built with **Axum**, **Tokio**, and **SQLite** (`sqlx`).

## Client Structure (`lib/`)

- `lib/core/`: Foundation utilities, configuration, navigation, and shared services.
  - `config/`: `AppConfig` and `FeatureFlags` (synced with `/api/config` and Firebase Remote Config).
  - `di/`: `service_locator.dart` registering repositories, BLoCs, audio, notification, and session handlers.
  - `engine/`: `GameSessionHandler` abstraction and `WebSocketSessionHandler` (`ws`/`wss` + mixins for connection, messages, rooms, actions, social).
  - `error/`: `GlobalErrorHandler` and `Failure` types.
  - `navigation/`: `AppRouter` and `NavigationService`.
- `lib/features/`: Feature-based modular architecture:
  - `auth/`: Splash, intro, court entry, Google/Firebase authentication (`AuthBloc`).
  - `home/`: Main dashboard, top bar, matchmaking entry (`HomeBloc`).
  - `matchmaking/` & `lobby/`: Public matchmaking and private room create/join/lobby flows.
  - `session/`: Main card table UI, animations, rank selector, challenge/reveal overlays (`SessionBloc`).
  - `profile/`, `social/`, `challenges/`, `admin/`, `rules/`, `settings/`: Progression, friends, leaderboard, daily challenges, admin tools, and rules.
- `lib/shared/`: Reusable UI components (`ErrorBoundary`, shared buttons/dialogs).

## Server Structure (`veil_server/`)

- `src/main.rs`: Server entrypoint, tracing initialization, SQLite startup, Axum server binding, and graceful shutdown.
- `src/config.rs`: `ServerConfig`, `FeatureFlags`, and `TurnConfig` loaded from environment variables.
- `src/auth/mod.rs`: Firebase RS256 JWT verification via Google public JWKS certificates (with optional `ALLOW_MOCK_AUTH` for local testing).
- `src/db/mod.rs` & `migrations/`: SQLite connection management, migrations, user records, coin transactions, match history, friends, and daily challenges.
- `src/game/`: Authoritative Bluff game engine (`engine.rs`, `deck.rs`, `player.rs`, `voice.rs`).
- `src/protocol/mod.rs`: JSON WebSocket message envelopes and error codes.
- `src/room/`: Room registry (`manager.rs`), per-room Tokio actor loop (`actor.rs`), and authenticated client session handling (`session.rs`).
- `src/api/mod.rs`: HTTP REST endpoints (`/health`, `/api/config`, `/api/version`, `/api/users/{id}`, `/api/user/avatar`, `/api/admin/*`), `/ws` WebSocket upgrade, and `/uploads` static serving.

## Key Gameplay & UI Features

- **Dynamic Fan UI**: Responsive card fan arc supporting up to 52 cards.
- **Staging Area**: Clean card selection and rank declaration flow.
- **Multiplayer Support**: 2–10 players per table with AI bot backfill support and spectator/reconnect handling.
- **Authoritative State**: All card dealing, turn timers, bluff validation, and coin payouts are enforced on `veil_server`.
