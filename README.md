# Veil (Bluff)

Veil is a real-time online multiplayer implementation of the classic **Bluff** (Cheat / I Doubt It) card game, built with **Flutter** (Android / Web) and a server-authoritative **Rust** backend (`veil_server/`).

## Repository Layout

- `lib/` — Flutter client (`flutter_bloc`, `get_it`, WebSocket session handler, Firebase Auth/Crashlytics/Messaging).
- `veil_server/` — Authoritative Rust multiplayer server (Axum, Tokio WebSockets, SQLite via SQLx, Firebase JWT verification).
- `deploy/` — Systemd service and backup timer units (`veil_server.service`, `veil-backup.service`, `veil-backup.timer`).
- `nginx_production.conf` — Canonical Nginx reverse proxy configuration for production (`8081`) and dev (`8080`) backends, WebSockets, `/uploads/`, and `/.well-known/assetlinks.json`.
- `backup_db.sh` — SQLite `.backup` and avatar uploads backup script with retention cleanup and optional `rclone` upload.
- `docs/` — Architecture, gameplay rules, testing, and troubleshooting documentation.

## Quick Start

### 1. Rust Multiplayer Server (`veil_server/`)

```bash
cd veil_server

# Run formatting, lints, and locked tests
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test --locked

# Run locally (defaults to port 8080, SQLite ./veil.db)
ALLOW_MOCK_AUTH=true cargo run
```

See `veil_server/Dockerfile` and `deploy/veil_server.service` for containerized and systemd production deployments.

### 2. Flutter Client

```bash
flutter pub get
flutter analyze
flutter test

# Run against local dev server
flutter run --dart-define=ENV=development \
  --dart-define=SERVER_URL=ws://10.0.2.2:8080/ws \
  --dart-define=API_URL=http://10.0.2.2:8080/api
```

## Documentation

- [Architecture Overview](docs/architecture.md)
- [System Architecture & CI/CD](docs/SYSTEM_ARCHITECTURE.md)
- [Multiplayer Protocol & Architecture](docs/GO_MULTIPLAYER_PLAN.md)
- [Testing Guide](docs/TESTING_GUIDE.md)
- [Server Troubleshooting](docs/SERVER_TROUBLESHOOTING.md)
- [Game Rules](docs/GAME_RULES.md)
