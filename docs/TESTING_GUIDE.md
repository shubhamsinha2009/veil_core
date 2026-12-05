# Testing Guide — Rust Server (`veil_server`) & Flutter Client

## Prerequisites

- Rust toolchain (`stable`, `rustfmt`, `clippy`) — see `veil_server/rust-toolchain.toml`
- Flutter SDK (pinned in `.flutter-version`)
- Optional: `ngrok` for wireless physical-device testing, `sqlite3` CLI for inspecting `veil.db`

---

## Part 1: Automated Test Suites

### Rust Server Tests & Lints (`veil_server/`)
```bash
cd veil_server
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test --locked
```

This runs:
- Unit tests in `src/` (game engine rules, deck distribution, auth JWT / mock-auth gating, SQLite transaction durability).
- End-to-end WebSocket integration tests in `tests/integration.rs`.

### Flutter Client Tests & Static Analysis
```bash
flutter analyze
flutter test
```

---

## Part 2: Local Manual Server Testing

### Step 1: Start `veil_server`
```bash
cd veil_server
ALLOW_MOCK_AUTH=true RUST_LOG=veil_server=info,tower_http=info cargo run
```

**Expected Output:**
```text
INFO veil_server: Veil Rust Server v1.0.6 listening on 0.0.0.0:8080
```

Verify HTTP health:
```bash
curl -s http://127.0.0.1:8080/health
# {"service":"veil_server","status":"ok"}
```

### Step 2: Test WebSocket Auth & Flow
With `ALLOW_MOCK_AUTH=true`, you can connect from a WebSocket client (browser DevTools, `websocat`, or Postman) to `ws://127.0.0.1:8080/ws`:

```javascript
const ws = new WebSocket('ws://127.0.0.1:8080/ws');

ws.onopen = () => {
  console.log('Connected');
  ws.send(JSON.stringify({
    type: 'AUTH',
    data: { token: 'test_token_123', name: 'Tester' }
  }));
};

ws.onmessage = (event) => {
  console.log('Received:', JSON.parse(event.data));
};
```

**Expected Response:**
```json
{ "type": "AUTH_OK", "data": { "playerId": "test_token_123", "isAdmin": false } }
```

---

## Part 3: Flutter Client Testing

### Local Emulator / Desktop
```bash
flutter run --dart-define=ENV=development \
  --dart-define=SERVER_URL=ws://10.0.2.2:8080/ws \
  --dart-define=API_URL=http://10.0.2.2:8080/api
```

### Multi-Device Testing via ngrok
1. Start `veil_server` on port `8080`.
2. Start a tunnel: `ngrok http 8080`.
3. Pass the `wss://` and `https://` URLs via `--dart-define`:
   ```bash
   flutter run --dart-define=ENV=development \
     --dart-define=SERVER_URL=wss://<subdomain>.ngrok-free.app/ws \
     --dart-define=API_URL=https://<subdomain>.ngrok-free.app/api
   ```

---

## Part 4: Production Container & Systemd Verification

### Docker Build Smoke Test
```bash
docker build -t veil-server:local ./veil_server
docker run --rm -p 8080:8080 -e ALLOW_MOCK_AUTH=true veil-server:local
curl -fsS http://127.0.0.1:8080/health
```

### Systemd & Backup Dry Check (Linux VPS)
```bash
sudo systemd-analyze verify deploy/veil_server.service
sudo systemd-analyze verify deploy/veil-backup.service deploy/veil-backup.timer
bash -n backup_db.sh
```

---

## Part 5: End-to-End Gameplay Checklist

- [ ] **Auth Flow**: Client sends `AUTH` -> server responds `AUTH_OK` and `STATS_UPDATE`.
- [ ] **Matchmaking / Private Room**: Clients join via `JOIN_ROOM` or `CREATE_PRIVATE_ROOM` / `JOIN_PRIVATE_ROOM`; game starts when minimum players are ready.
- [ ] **Play Cards**: Active player sends `PLAY_CARDS`; server transitions phase to `challenging` and broadcasts `GAME_STATE` / `GAME_ACTION`.
- [ ] **Challenge / Pass**: Next player sends `CHALLENGE` (revealing cards and transferring pile to loser) or `PASS` (advancing challenge right, or discarding pile on full pass cycle).
- [ ] **Win & Payout**: Player reaching 0 cards (surviving any challenge) triggers `finished` phase, `winnerId`, and persistent SQLite stats/coin updates.
