# Client-Server & End-to-End Integration Tests

This guide explains how to run the Flutter client-server synchronization tests, full-app UI integration tests, and Rust `veil_server` integration tests.

## Prerequisites

1. **Flutter SDK** installed (`flutter pub get`)
2. **Rust toolchain** (`cargo`) installed if running `veil_server` locally or executing Rust server integration tests

## Running Tests

### 1. Client-Server Synchronization Tests (`client_server_sync_test.dart`)

`test/integration/client_server_sync_test.dart` runs **standalone** by default using an embedded in-process Dart WebSocket server implementing the `veil_server` JSON protocol (`AUTH`, `JOIN_ROOM`, `PLAY_CARDS`, `PASS`, `CHAT`). No external process is required for CI or local runs:

```bash
# Run client-server synchronization tests (embedded server)
flutter test test/integration/client_server_sync_test.dart

# Run with expanded output
flutter test test/integration/client_server_sync_test.dart -r expanded
```

To point the same test suite at a live `veil_server` instance instead of the embedded server, start `veil_server` with mock auth enabled and pass `VEIL_TEST_WS_URL`:

```bash
# Terminal 1: Start veil_server with mock auth enabled
cd veil_server
ALLOW_MOCK_AUTH=true cargo run

# Terminal 2: Run against live server
VEIL_TEST_WS_URL=ws://localhost:8080/ws flutter test test/integration/client_server_sync_test.dart
```

### 2. Full-App UI End-to-End Tests (`integration_test/app_e2e_test.dart`)

```bash
flutter test integration_test/app_e2e_test.dart
```

### 3. Rust Server Integration Tests (`veil_server`)

`veil_server/tests/integration.rs` tests real WebSocket and HTTP flows against an in-process Axum + SQLite `:memory:` server:

```bash
cd veil_server

# Run all Rust unit + integration tests
cargo test

# Run only the integration test suite
cargo test --test integration

# Run formatting and lint checks (matches CI)
cargo fmt --check
cargo clippy --all-targets -- -D warnings
```

## What These Tests Verify

### Rust Server Integration Tests (`veil_server/tests/integration.rs`)

1. **`unauthenticated_commands_and_mock_bypass_blocked_when_disabled`**
   - Verifies `/health` returns `{"status": "ok"}`
   - Ensures unauthenticated `JOIN_ROOM` returns `ACCESS_DENIED`
   - Ensures `mock_` tokens are rejected with `AUTH_FAILED` when `ALLOW_MOCK_AUTH=false`
   - Verifies `PING` / `PONG` heartbeat handling

2. **`full_matchmaking_play_challenge_and_persistence`**
   - Two clients authenticate and join matchmaking (`JOIN_ROOM` + `CLIENT_READY`)
   - Verifies synchronized `GAME_STATE` transition (`lobby` -> `starting` -> `thinking`)
   - Active player executes `PLAY_CARDS` and passive player sends `CHALLENGE`
   - Verifies challenge resolution and HTTP `/api/users/{id}` profile persistence

3. **`private_room_rejects_negative_boot_and_supports_reconnect`**
   - Verifies `CREATE_PRIVATE_ROOM` rejects negative `bootAmount` (`INVALID_MESSAGE`)
   - Creates a private room, joins guest, starts game (`START_PRIVATE_GAME`), disconnects host, and verifies state recovery on reconnect

### Client-Side Sync Tests (`test/integration/client_server_sync_test.dart`)

1. **Connection, Auth & Initial Room Sync**
   - Two `WebSocketSessionHandler` clients connect and authenticate (`AUTH` -> `AUTH_OK`)
   - Both join matchmaking (`JOIN_ROOM`) and receive synchronized initial `GAME_STATE` (`SessionPhase.thinking`, 2 participants, dealt `myHand`)

2. **Action & Chat Broadcast Synchronization**
   - Client 1 plays a card (`PLAY_CARDS`) and both clients receive synchronized `GAME_STATE` (`SessionPhase.challenging`, updated `pileCount` and participant `unitCount`)
   - Client 1 sends a chat message (`CHAT`) and both clients receive the broadcast on `chatStream`

### App UI E2E Tests (`integration_test/app_e2e_test.dart`)

1. **Splash -> CourtEntry -> Home -> Bot Match -> Gameplay -> Exit**
   - Navigates through `SplashScreen` and `CourtEntryScreen` into `HomeScreen`
   - Opens `BotSettingsScreen`, taps `START BATTLE` into `SessionScreen`, waits for deal, selects a card and rank, plays cards, and exits back to `HomeScreen`

2. **Home -> Matchmaking & CreateRoom -> Cancel back to Home**
   - Opens `MatchmakingScreen` from `HomeDashboard` and cancels back to `HomeScreen`
   - Opens `CreateRoomScreen` and navigates back to `HomeScreen`

## Troubleshooting

### "Connection refused" when testing against live `veil_server`
- Ensure `veil_server` is running on `localhost:8080` (`cd veil_server && ALLOW_MOCK_AUTH=true cargo run`)
- Check `curl http://localhost:8080/health` returns `200 OK`

### "AUTH_FAILED" during local manual testing
- `ALLOW_MOCK_AUTH=true` must be set on `veil_server` when authenticating with `mock_*` tokens
- Without `ALLOW_MOCK_AUTH=true`, `veil_server` requires valid Firebase ID tokens (`FIREBASE_PROJECT_ID`)

## CI/CD Integration

CI (`.github/workflows/ci.yml`) runs both suites independently:

```bash
# Flutter static analysis & tests
flutter analyze
flutter test
flutter test integration_test/app_e2e_test.dart

# Rust server lint & tests
cd veil_server
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
```
