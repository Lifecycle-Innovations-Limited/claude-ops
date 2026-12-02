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
  eval "$(daemon_fn record_run_result)"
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
  check "last_error carries exit code and log name, not the output" \
    test "${SERVICE_LAST_ERROR[job]:-}" = "exit 3 (output in job.log)"
  check "failing job records no success" test -z "${SERVICE_LAST_SUCCESS[job]:-}"
  check "failing job stays scheduled" test "${SERVICE_STATUS[job]}" = scheduled

  JOB="true"
  run_cron_service job
  check "successful run sets last_success" test -n "${SERVICE_LAST_SUCCESS[job]:-}"
  check "successful run adds no error" test "${SERVICE_ERROR_COUNT[job]:-0}" = 2

  JOB="exit 7"
  run_cron_service silent
  check "failure without output is still reported" \
    test "${SERVICE_LAST_ERROR[silent]:-}" = "exit 7 (output in silent.log)"
  exit "$fail"
) || fail=$((fail+1))

# ── Early-triggered memory extraction records its exit code ───────────────
(
  eval "$(daemon_fn trigger_smart_memory_extraction)"
  eval "$(daemon_fn collect_early_memory_run)"
  eval "$(daemon_fn record_run_result)"
  eval "$(daemon_fn _file_size)"
  declare -A SERVICE_LAST_RUN SERVICE_LAST_SUCCESS SERVICE_ERROR_COUNT SERVICE_LAST_ERROR
  DATA_DIR="$TMP/mem" LOG_DIR="$TMP/mem/logs"
  MEM_RUN_PID="" MEM_RUN_STARTED=0 MEM_RUN_OFFSET=0
  log() { :; }
  rotate_service_log() { :; }
  pass=0; fail=0
  mkdir -p "$DATA_DIR/memories" "$DATA_DIR/cache" "$DATA_DIR/bin" "$LOG_DIR"
  echo '{"last_run":"2020-01-01T00:00:00Z"}' > "$DATA_DIR/memories/.health"
  chat='{"LastMessageTS":"2021-01-01T00:00:00Z"}'
  echo "{\"data\":[$chat,$chat,$chat,$chat]}" > "$DATA_DIR/cache/wacli_chats.json"
  printf '#!/usr/bin/env bash\nsleep 1\necho "no auth"\nexit 4\n' > "$DATA_DIR/bin/ops-memory-to-desk.sh"
  chmod +x "$DATA_DIR/bin/ops-memory-to-desk.sh"

  trigger_smart_memory_extraction
  started="$MEM_RUN_PID"
  check "new messages start an extraction" test -n "$started"
  # Not finished yet: nothing is recorded, and the run stays tracked.
  collect_early_memory_run 0
  check "unfinished extraction is not recorded" test "${SERVICE_ERROR_COUNT[memory-extractor]:-0}" = 0
  for _ in $(seq 50); do kill -0 "$started" 2>/dev/null || break; sleep 0.1; done
  # Inside the 10-minute throttle: the result must still be collected.
  trigger_smart_memory_extraction
  trigger_smart_memory_extraction
  check "early run failure is counted once" test "${SERVICE_ERROR_COUNT[memory-extractor]:-0}" = 1
  check "early run failure keeps its message" \
    test "${SERVICE_LAST_ERROR[memory-extractor]:-}" = "exit 4 (output in memory-extractor.log)"
  check "early run sets last_run" test -n "${SERVICE_LAST_RUN[memory-extractor]:-}"

  # --run-once exits right after: a blocking collect must wait and record.
  printf '#!/usr/bin/env bash\nsleep 1\nexit 5\n' > "$DATA_DIR/bin/ops-memory-to-desk.sh"
  rm -f "$DATA_DIR/cache/.memory_trigger_ts"
  SERVICE_ERROR_COUNT[memory-extractor]=0
  trigger_smart_memory_extraction
  check "second extraction is tracked" test -n "$MEM_RUN_PID"
  collect_early_memory_run 1
  check "blocking collect waits for the exit code" \
    test "${SERVICE_LAST_ERROR[memory-extractor]:-}" = "exit 5 (output in memory-extractor.log)"
  check "collected run is no longer tracked" test -z "$MEM_RUN_PID"
  MEM_RUN_PID=999999
  collect_early_memory_run 1
  check "an unknown child is not recorded as a failure" test "${SERVICE_ERROR_COUNT[memory-extractor]:-0}" = 1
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
