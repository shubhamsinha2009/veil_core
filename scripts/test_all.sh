#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_E2E=false

for arg in "$@"; do
  case "$arg" in
    --e2e) RUN_E2E=true ;;
    *)
      echo "Unknown option: $arg"
      echo "Usage: $0 [--e2e]"
      exit 1
      ;;
  esac
done

echo "==> [1/2] Running Rust server checks & tests (veil_server)"
pushd "$ROOT_DIR/veil_server" >/dev/null
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
popd >/dev/null

echo "==> [2/2] Running Flutter analyze & tests"
pushd "$ROOT_DIR" >/dev/null
if command -v flutter >/dev/null 2>&1; then
  flutter analyze
  flutter test
else
  echo "SKIPPED: 'flutter' not found on PATH."
fi

if [ "$RUN_E2E" = true ]; then
  echo "==> [E2E] Starting veil_server for client-server smoke test"
  pushd "$ROOT_DIR/veil_server" >/dev/null
  ALLOW_MOCK_AUTH=true TARGET_PLAYERS=2 PORT=8080 DATABASE_URL="sqlite::memory:" cargo run &
  SERVER_PID=$!
  trap 'kill "$SERVER_PID" 2>/dev/null || true' EXIT
  popd >/dev/null

  sleep 3
  if command -v flutter >/dev/null 2>&1; then
    flutter test test/integration/client_server_sync_test.dart -r expanded
  fi
fi
popd >/dev/null

echo "==> Done."
