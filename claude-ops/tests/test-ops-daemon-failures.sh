#!/usr/bin/env bash
# test-ops-daemon-failures.sh — daemon failures must be visible, and healthy
# paths must not crash under `set -u` (issue #1085).
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON="$PLUGIN_ROOT/scripts/ops-daemon.sh"

if (( BASH_VERSINFO[0] < 4 )); then
  echo "SKIP: ops-daemon.sh requires bash 4+"
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok()  { echo "  PASS: $1"; pass=$((pass+1)); }
err() { echo "  FAIL: $1"; fail=$((fail+1)); }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else err "$label"; fi; }

# The daemon has no source guard, so load single functions out of it.
daemon_fn() { awk -v start="^$1\\\\(\\\\) \\\\{" '$0 ~ start {on=1} on {print} on && /^}/ {exit}' "$DAEMON"; }

# ── Cron exit codes reach the health state ────────────────────────────────
(
  eval "$(daemon_fn run_cron_service)"
  eval "$(daemon_fn _file_size)"
  declare -A SERVICE_STATUS SERVICE_LAST_RUN SERVICE_NEXT_RUN
  declare -A SERVICE_LAST_SUCCESS SERVICE_ERROR_COUNT SERVICE_LAST_ERROR
  LOG_DIR="$TMP"
  JOB=""
  log() { :; }
  rotate_service_log() { :; }
  calc_next_run() { date +%s; }
  get_service_field() { if [[ "$2" == command ]]; then echo "$JOB"; else echo '*/5 * * * *'; fi; }
  pass=0; fail=0

  echo "output of an earlier run" > "$TMP/job.log"
  JOB="$TMP/broken.sh"
  printf 'echo "WA_COUNT: unbound variable" >&2\nexit 3\n' > "$JOB"
  JOB="bash $JOB"
  run_cron_service job
  run_cron_service job
  check "failing job counts every failed run" test "${SERVICE_ERROR_COUNT[job]:-0}" = 2
  check "last_error carries exit code and this run's output" \
    test "${SERVICE_LAST_ERROR[job]:-}" = "exit 3: WA_COUNT: unbound variable"
  check "failing job records no success" test -z "${SERVICE_LAST_SUCCESS[job]:-}"
  check "failing job stays scheduled" test "${SERVICE_STATUS[job]}" = scheduled

  JOB="true"
  run_cron_service job
  check "successful run sets last_success" test -n "${SERVICE_LAST_SUCCESS[job]:-}"
  check "successful run adds no error" test "${SERVICE_ERROR_COUNT[job]:-0}" = 2

  JOB="exit 7"
  run_cron_service silent
  check "failure without output is still reported" \
    test "${SERVICE_LAST_ERROR[silent]:-}" = "exit 7: no output"
  exit "$fail"
) || fail=$((fail+1))

# ── Self-upgrade on version drift ─────────────────────────────────────────
mkdir -p "$TMP/home/.claude/plugins/cache/ops-marketplace/ops/9.9.9/scripts"
mgr="$TMP/home/.claude/plugins/cache/ops-marketplace/ops/9.9.9/scripts/ops-daemon-manager.sh"
printf '#!/usr/bin/env bash\necho "manager ran: $1"\n' > "$mgr"
chmod +x "$mgr"
if (
  eval "$(daemon_fn check_self_upgrade)"
  HOME="$TMP/home" DATA_DIR="$TMP/data" LOG="$TMP/daemon.log" CLAUDE_PLUGIN_ROOT="$TMP/old"
  uname() { echo Darwin; }
  log() { :; }
  check_self_upgrade
  wait
) && grep -q "manager ran: upgrade" "$TMP/daemon.log"; then
  ok "self-upgrade runs the manager and logs to the daemon log"
else
  err "self-upgrade did not run the manager"
fi

# ── Inbox digest without a WhatsApp bridge ────────────────────────────────
mkdir -p "$TMP/bin"
printf '#!/usr/bin/env bash\necho %s\n' "'[{\"subject\":\"Invoice 42\"}]'" > "$TMP/bin/gog"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/doppler"
chmod +x "$TMP/bin/gog" "$TMP/bin/doppler"
if out=$(env -u TELEGRAM_BOT_TOKEN PATH="$TMP/bin:$PATH" OPS_DATA_DIR="$TMP/digest" \
    WHATSAPP_BRIDGE_DB="$TMP/missing.db" bash "$PLUGIN_ROOT/scripts/ops-cron-inbox-digest.sh" 2>&1) \
    && grep -q "Invoice 42" <<<"$out"; then
  ok "inbox digest sends the email part without a WhatsApp bridge"
else
  err "inbox digest failed without a WhatsApp bridge: ${out:-}"
fi

echo ""
echo "failed groups: $fail"
(( fail == 0 ))
