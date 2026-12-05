# Online Multiplayer — Rust (`veil_server`) WebSocket + Firebase Auth

## Architecture

```mermaid
flowchart LR
    subgraph Flutter["Flutter Client"]
        UI[Session UI]
        SB[SessionBloc]
        WSH[WebSocketSessionHandler]
        FA[Firebase Auth]
    end

    subgraph Server["Rust Server (veil_server — Axum + Tokio + SQLite)"]
        API[HTTP / WS Router]
        TV[Firebase JWT Verifier]
        RM[Room Manager]
        RA[Room Actor + Game Engine]
        DB[(SQLite / SQLx)]
    end

    FA -->|ID Token| WSH
    WSH <-->|WebSocket / JSON| API
    API --> TV -->|JWKS Verify| FA
    API --> RM --> RA
    RM --> DB
    RA --> DB
```

---

## Server Implementation (`veil_server/`)

The authoritative multiplayer server is written in **Rust** using **Axum**, **Tokio**, and **SQLite** (`sqlx`):

```text
veil_server/
├── Cargo.toml                  # Crate dependencies & metadata
├── Cargo.lock                  # Locked dependency graph for reproducible builds
├── Dockerfile                  # Multi-stage container build (rust -> bookworm-slim)
├── migrations/                 # Embedded SQLx SQLite migrations
├── src/
│   ├── main.rs                 # Entrypoint, HTTP/WS server, graceful shutdown
│   ├── lib.rs                  # Library root for integration tests
│   ├── config.rs               # Environment config, feature flags, TURN config
│   ├── auth/mod.rs             # Firebase RS256 JWT verification + mock auth toggle
│   ├── db/mod.rs               # SQLite persistence (users, coins, matches, friends, challenges)
│   ├── api/mod.rs              # REST endpoints, WS upgrade, avatar upload & static serving
│   ├── protocol/mod.rs         # WebSocket message types, payloads, and error codes
│   ├── game/                   # Core Bluff engine (deck, player hands, rules, voice state)
│   └── room/                   # RoomManager, per-room RoomActor loop, Client Session
└── tests/
    └── integration.rs          # End-to-end WebSocket & SQLite integration tests
```

---

## Message Protocol (JSON over WebSocket)

Every message uses the `BaseMessage` envelope:

```json
{ "type": "<MESSAGE_TYPE>", "seq": 1, "data": { ... } }
```

### Client → Server

```json
// Auth (first message after connect)
{ "type": "AUTH", "data": { "token": "<firebase_id_token>", "name": "Player", "avatar_url": "" } }

// Matchmaking & Private Rooms
{ "type": "JOIN_ROOM", "data": { "roomId": "public", "bootAmount": 100 } }
{ "type": "CREATE_PRIVATE_ROOM", "data": { "roomName": "Table 1", "bootAmount": 100, "maxPlayers": 5 } }
{ "type": "JOIN_PRIVATE_ROOM", "data": { "roomCode": "ABC123" } }
{ "type": "START_PRIVATE_GAME" }
{ "type": "CLIENT_READY" }

// Game Actions
{ "type": "PLAY_CARDS", "data": { "cardIds": ["c1", "c2"], "declaredRank": "seven" } }
{ "type": "PASS" }
{ "type": "CHALLENGE" }
```

### Server → Client

```json
// Auth Response
{ "type": "AUTH_OK", "data": { "playerId": "uid123", "isAdmin": false } }
{ "type": "AUTH_FAIL", "data": { "reason": "invalid_token" } }

// Room & Game State
{ "type": "ROOM_CREATED", "data": { "roomId": "...", "roomCode": "ABC123" } }
{ "type": "ROOM_UPDATE", "data": { "roomId": "...", "participants": [ ... ] } }
{ "type": "GAME_STATE", "data": { /* authoritative room/table state */ } }
{ "type": "GAME_ACTION", "data": { /* incremental move/chat/event delta */ } }

// Error
{ "type": "ERROR", "data": { "code": "NOT_YOUR_TURN", "message": "..." } }
```

---

## Reference Commands

```bash
cd veil_server

# Run formatting, lints, and tests
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test --locked

# Run locally with mock auth enabled for development
ALLOW_MOCK_AUTH=true cargo run
```
