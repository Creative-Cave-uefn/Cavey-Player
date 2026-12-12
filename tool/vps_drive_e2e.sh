#!/usr/bin/env bash
# Поднимает временный сервер Cavey и гоняет test/vps_drive_test.dart против него.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
port="${PORT:-18095}"
cleanup() { kill "${pid:-0}" 2>/dev/null || true; wait "${pid:-0}" 2>/dev/null || true; rm -rf "$work" 2>/dev/null || true; }
trap cleanup EXIT
(cd "$root/server" && go build -o "$work/cavey" .)
export CAVEY_DATA="$work/data" CAVEY_LISTEN="127.0.0.1:$port" CAVEY_TRUST_PROXY=false
printf '%s\n' 'e2e-only-long-password' | "$work/cavey" user-create e2e e2e@example.com owner
printf '%s\n' 'e2e-only-long-password' | "$work/cavey" user-create friend friend@example.com member
"$work/cavey" serve > "$work/server.log" 2>&1 &
pid=$!
for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$port/healthz" >/dev/null 2>&1 && break; sleep 0.2; done
cd "$root"
CAVEY_TEST_SERVER="http://127.0.0.1:$port" CAVEY_TEST_LOGIN=e2e CAVEY_TEST_PASSWORD='e2e-only-long-password' \
  flutter test "${@:-test/vps_drive_test.dart}"
