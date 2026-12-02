#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

node "$ROOT/scripts/account-rotation/__tests__/refresh-pacing.test.mjs"
node "$ROOT/scripts/account-rotation/__tests__/refresh-lock.test.mjs"
node "$ROOT/scripts/account-rotation/__tests__/refresh-guard-contention.test.mjs"
node "$ROOT/scripts/account-rotation/__tests__/production-recovery.test.mjs"
node "$ROOT/scripts/account-rotation/__tests__/loop-session-respawn.test.mjs"
node "$ROOT/scripts/account-rotation/__tests__/inject-continuation.test.mjs"
