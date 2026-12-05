# System Architecture & CI/CD Documentation

This document outlines the infrastructure, deployment pipelines, and core systems implemented for the Veil (Bluff) project.

---

## 1. CI/CD Workflows (GitHub Actions)

All pipelines live in `.github/workflows/`:

### Continuous Integration (`ci.yml`)
- **Triggers**: `push` on `dev` and `main`, `pull_request` on `dev` and `main`, and `workflow_dispatch`.
- **Jobs**:
  - `flutter`: Runs `flutter analyze` and `flutter test`.
  - `rust-server`: Runs `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and `cargo test` inside `veil_server/`.

### Production App CD (`cd-prod-app.yml`)
- **Triggers**: Version tags matching `app_prod_v*` (e.g. `app_prod_v1.0.7`).
- **Build & Delivery**:
  - Builds release Android AAB and APK (`--flavor prod -t lib/main_prod.dart`) with `--dart-define=ENV=production`, `SERVER_URL`, `API_URL`, `ADMIN_UIDS`, and `ENABLE_GAME_CHAT`.
  - Uploads the AAB to Google Play Console (`internal` track, `draft` status) using `distribution/whatsnew`.
  - Creates a GitHub Release attaching the AAB and APK artifacts.

### Production Server CD (`cd-prod-server.yml`)
- **Triggers**: Version tags matching `server_prod_v*` or `workflow_dispatch`.
- **Pipeline**:
  1. Runs Rust formatting, Clippy, and `cargo test --locked`.
  2. Builds the multi-stage container from `veil_server/Dockerfile` (`--locked`) and extracts `/usr/local/bin/veil_server`.
  3. Deploys the binary, `deploy/veil_server.service`, `deploy/veil-backup.service`, `deploy/veil-backup.timer`, and `backup_db.sh` over SSH to the VPS, restarts `veil_server.service`, and verifies `GET /health`.

### Database & Uploads Backup (`backup-db.yml`)
- **Triggers**: Scheduled daily at `03:00 UTC` (`cron: "0 3 * * *"`) or `workflow_dispatch`.
- **Execution**: Connects to the VPS over SSH and runs `backup_db.sh`, performing hot SQLite `.backup` snapshots (`.timeout 5000`), gzipped avatar upload archives, retention pruning, and optional `rclone` upload to R2/S3.

### Required GitHub Secrets (`prod` Environment)
- **App**: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, `ANDROID_KEY_ALIAS`, `GOOGLE_SERVICES_JSON_BASE64`, `PLAY_STORE_SERVICE_ACCOUNT_JSON`, `SERVER_URL`, `API_URL`, `ADMIN_UIDS`.
- **Server & Backups**: `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY`.

---

## 2. Production Infrastructure & Reverse Proxy

### Server Runtime (`veil_server`)
- **Containerized**: `veil_server/Dockerfile` (multi-stage `rust:1-slim-bookworm` builder + `debian:bookworm-slim` runtime running as unprivileged user `veil`).
- **Systemd**: `deploy/veil_server.service` runs `/usr/local/bin/veil_server` with `/etc/veil/prod.env`.
- **Persistence**: Local SQLite database (`DB_PATH`, WAL mode) and uploaded avatar assets (`UPLOAD_DIR`).

### Nginx (`nginx_production.conf`)
- Terminates TLS for `bluffzone.duckdns.org` and proxies:
  - Production (`127.0.0.1:8081`): `/health`, `/api/`, `/ws`, and `/uploads/` (with `X-Content-Type-Options: nosniff`).
  - Development (`127.0.0.1:8080`): `/dev/health`, `/dev/api/`, `/dev/ws`, and `/dev/uploads/`.
  - Android App Links (`/.well-known/assetlinks.json`): Serves Digital Asset Links JSON from `/var/www/veil/.well-known/assetlinks.json`.

### Automated Backups (`deploy/veil-backup.timer` & `backup_db.sh`)
- `veil-backup.timer` runs `veil-backup.service` (`/usr/local/bin/veil-backup.sh`) daily at `03:00 UTC`.
- Uses `sqlite3 -cmd ".timeout 5000" ... ".backup ..."` for lock-safe snapshots of both dev and prod SQLite DBs, archives upload directories, prunes files older than `RETENTION_DAYS` (default `7`), and uploads to `rclone` remote `r2:veil-backups` if configured.

---

## 3. Firebase & Environment Management

The app maintains separation between **Development** and **Production** environments via `lib/config/firebase_options_dev.dart` and `lib/config/firebase_options_prod.dart`:

- **Firebase Auth**: Issues ID tokens verified server-side by `veil_server` (`src/auth/mod.rs`) against Google JWKS certificates.
- **Firebase Crashlytics / Analytics / Messaging / Remote Config**: Integrated in the Flutter client; game state, user stats, friends, challenges, and match history are stored in `veil_server`'s SQLite database rather than Firestore.

---

## 4. Fingerprint Management (Android)

For Google Sign-In and verified Android App Links to work on Android, register SHA-1 / SHA-256 fingerprints in Firebase Console and `/.well-known/assetlinks.json`:

1. **Debug**: Obtain from local debug keystore via `keytool -list -v`.
2. **Release / Upload**: Obtain from your `upload-keystore.jks`.
3. **Production**: Obtain from **Google Play Console** > **App Integrity** > **App Signing Key**.

---

## 5. Post-Login Flow

- **SplashScreen**: Gold pulsing shield & startup initialization.
- **Intro Flow**: Onboarding flow & EULA acceptance.
- **Court Entry**: Authentication & server WebSocket handshake (`AUTH` -> `AUTH_OK` / `STATS_UPDATE`).
- **Main Lobby**: High-contrast gold/black dashboard prioritizing online matchmaking, bot practice, and private rooms.
- **Profile Setup**: Display name selection and custom avatar support.
