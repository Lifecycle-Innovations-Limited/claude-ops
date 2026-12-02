#!/usr/bin/env bash
# ops-daemon.sh — Unified background process manager for claude-ops
# Manages: wacli sync, memory extraction, health monitors
# daemon registration: launchd on macOS, systemd on Linux, Task Scheduler on Windows
set -euo pipefail

# ── Bash version guard ───────────────────────────────────────────────────
# This script uses associative arrays (`declare -A`) which require bash 4+.
# macOS ships bash 3.2 at /bin/bash; callers must use a newer bash (e.g.
# `/opt/homebrew/bin/bash` on Apple Silicon, `/usr/local/bin/bash` on Intel).
# Fail loud with a clear message instead of the cryptic `declare -A` error.
if (( BASH_VERSINFO[0] < 4 )); then
  echo "ERROR: ops-daemon.sh requires bash 4 or newer (current: $BASH_VERSION)" >&2
  echo "       macOS ships /bin/bash 3.2 — install GNU bash via Homebrew:" >&2
  echo "         brew install bash" >&2
  echo "       then invoke with /opt/homebrew/bin/bash (or /usr/local/bin/bash)." >&2
  exit 78  # EX_CONFIG
fi

# Monitor-only dispatch must precede sourcing helpers and all legacy effects.
# Scan every argument so an earlier --install cannot bypass this boundary.
for arg in "$@"; do
  if [[ "$arg" == "--monitor-only" ]]; then
    exec python3 -I -c '
import os, runpy, sys
helper = os.path.join(os.path.dirname(os.path.realpath(sys.argv[1])), "ops-daemon-monitor.py")
sys.argv = sys.argv[1:]
runpy.run_path(helper, run_name="__main__")
' "$0" "$@"
  fi
done

# ── OS detection (sourced) ────────────────────────────────────────────────
# Resolves to the claude-ops plugin root (parent of scripts/).
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Default CLAUDE_PLUGIN_ROOT so service `command` strings that reference
# `${CLAUDE_PLUGIN_ROOT}/...` (expanded via `eval echo` in start_service /
# run_cron_service below) don't trip `set -u` when this daemon runs outside
# a plugin context (e.g. directly via launchd/systemd on the host).
export CLAUDE_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$SCRIPT_DIR}"
# shellcheck disable=SC1091
[ -r "$SCRIPT_DIR/lib/os-detect.sh" ] && . "$SCRIPT_DIR/lib/os-detect.sh"

DATA_DIR="${OPS_DATA_DIR:-$HOME/.claude/plugins/data/ops-ops-marketplace}"
# Ops plugin cache: semver version dirs live here; must match ops-daemon-launcher.sh default.
OPS_PLUGIN_CACHE_ROOT="${CLAUDE_PLUGIN_CACHE_ROOT:-$HOME/.claude/plugins/cache/ops-marketplace/ops}"
OPS_DAEMON_LAUNCHER_STABLE="$OPS_PLUGIN_CACHE_ROOT/ops-daemon-launcher.sh"
LOG_DIR="$DATA_DIR/logs"
LOG="$LOG_DIR/ops-daemon.log"
SERVICES_CONFIG="$DATA_DIR/daemon-services.json"
HEALTH_FILE="$DATA_DIR/daemon-health.json"
MAX_LOG_SIZE=2097152  # 2MB
DAEMON_START=$(date +%s)
# Stderr capture files for the external `gog` calls in prefetch_briefing_cache
# and prefetch_calendar. These exist so a hard failure from gog lands in the log
# instead of /dev/null; removed by cleanup() on shutdown.
TMP_GOG_EMAIL_ERR="$DATA_DIR/cache/.gog_email.err"
TMP_GOG_CAL_ERR="$DATA_DIR/cache/.gog_calendar.err"

mkdir -p "$LOG_DIR"
mkdir -p "$DATA_DIR/cache"

# ── Portable shim helpers (GNU vs BSD) ───────────────────────────────────
# _file_size: echoes byte size of a file. GNU `stat -c%s` vs BSD `stat -f%z`.
_file_size() {
  if stat --version >/dev/null 2>&1; then
    stat -c%s "$1"  # GNU (Linux, Cygwin, busybox w/ coreutils)
  else
    stat -f%z "$1"  # BSD (macOS, *BSD)
  fi
}

# _date_days_ago: echoes a date N days before now in the given format.
#   $1 = days (positive integer)
#   $2 = date format string (default: +%Y-%m-%d)
_date_days_ago() {
  local days="$1"
  local fmt="${2:-+%Y-%m-%d}"
  if date -d "1 day ago" >/dev/null 2>&1; then
    date -d "$days days ago" "$fmt"         # GNU
  else
    date -v-"${days}"d "$fmt"                # BSD
  fi
}

# _date_from_epoch: echoes ISO-8601 UTC for an epoch timestamp.
#   $1 = epoch seconds
_date_from_epoch() {
  local epoch="$1"
  if date --version >/dev/null 2>&1; then
    date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ    # GNU
  else
    date -u -r "$epoch" +%Y-%m-%dT%H:%M:%SZ     # BSD
  fi
}

# ── Logging ──────────────────────────────────────────────────────────────
log() { printf '%s [ops-daemon] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$LOG"; }

rotate_log() {
  if [[ -f "$LOG" ]] && [[ $(_file_size "$LOG" 2>/dev/null || echo 0) -gt $MAX_LOG_SIZE ]]; then
    mv "$LOG" "$LOG.old"
    log "LOG: rotated (exceeded 2MB)"
  fi
}

# Rotate per-service log when it exceeds MAX_LOG_SIZE.
# Without this, long-running services (briefing-pre-warm, memory-extractor) accumulate
# unbounded — observed 118MB briefing-pre-warm.log in production.
rotate_service_log() {
  local svc_log="$1"
  [[ -f "$svc_log" ]] || return 0
  if [[ $(_file_size "$svc_log" 2>/dev/null || echo 0) -gt $MAX_LOG_SIZE ]]; then
    mv "$svc_log" "$svc_log.old"
    log "LOG: rotated $svc_log (exceeded 2MB)"
  fi
}

# ── State tracking ────────────────────────────────────────────────────────
declare -A SERVICE_PIDS        # service name → pid
declare -A SERVICE_RESTARTS    # service name → restart count
declare -A SERVICE_NEXT_RUN    # service name → next run epoch (cron services)
declare -A SERVICE_LAST_RUN    # service name → last run epoch (cron services)
declare -A SERVICE_STATUS      # service name → status string
declare -A SERVICE_LAST_HEALTH # service name → last health string
declare -A SERVICE_LAST_RESTART_EPOCH  # service name → epoch of last restart attempt
declare -A SERVICE_LATENCY_MS     # service name → last run latency in ms (warm/cron services)
declare -A SERVICE_LAST_SUCCESS   # service name → ISO-8601 UTC of last clean run
declare -A SERVICE_ERROR_COUNT    # service name → cumulative errors since daemon start
declare -A SERVICE_LAST_ERROR     # service name → last error message (truncated)
declare -A SERVICE_NOTIFIED_CRASH # service name → set to 1 after persistent-failure notify (deduped)
declare -A SERVICE_HEALTHCHECK_CMD # service name → cached config `health_check` liveness probe
MEM_RUN_PID=""         # early-triggered memory extraction awaiting its exit code
MEM_RUN_STARTED=0
MEM_RUN_OFFSET=0
RESTART_COOLDOWN=1800  # Reset restart counter after 30 min of stability
ACTION_NEEDED="null"

# ── Config loading ────────────────────────────────────────────────────────
load_services_config() {
  if [[ ! -f "$SERVICES_CONFIG" ]]; then
    log "CONFIG: $SERVICES_CONFIG not found — nothing to manage"
    return 1
  fi
  log "CONFIG: loaded $SERVICES_CONFIG"
  return 0
}

# Parse a value from the JSON config for a given service + key.
# Uses python3 for reliable JSON parsing.
get_service_field() {
  local service="$1" field="$2"
  python3 -c "
import json, sys
data = json.load(open('$SERVICES_CONFIG'))
svc = data.get('services', {}).get('$service', {})
val = svc.get('$field', '')
print(val if val is not None else '')
" 2>/dev/null || true
}

# Emit a service's `args` array as one shell-quoted string ("" when absent).
# Env vars inside each arg are expanded the same way `command` is, so entries
# like "${CLAUDE_PLUGIN_ROOT}/scripts/foo.mjs" resolve.
get_service_args() {
  local service="$1"
  python3 -c "
import json, os, shlex
data = json.load(open('$SERVICES_CONFIG'))
svc = data.get('services', {}).get('$service', {})
args = svc.get('args') or []
if isinstance(args, str):
    args = [args]
print(' '.join(shlex.quote(os.path.expandvars(str(a))) for a in args))
" 2>/dev/null || true
}

get_enabled_services() {
  python3 -c "
import json
data = json.load(open('$SERVICES_CONFIG'))
for name, cfg in data.get('services', {}).items():
    if cfg.get('enabled', False):
        print(name)
" 2>/dev/null || true
}

# Return the configured command-based liveness probe for a service, if any
# (cached for the daemon's lifetime — the config is static at runtime).
# When a service defines `health_check`, that probe — not the tracked PID —
# is authoritative for liveness. This matters for services whose `command` is
# an ephemeral launcher wrapper that exits the moment the real, externally
# supervised process is confirmed up: e.g. whatsapp-bridge-up.sh returns as
# soon as :8080 is LISTENing under whatsapp-bridge.service. Tracking that
# already-exited wrapper PID otherwise caused a perpetual false dead→restart
# churn (HEALTH: ... is dead → RESTART attempt N/10) for a perfectly healthy
# systemd-owned bridge, eventually tripping max_restarts + a false crash alert.
_service_health_cmd() {
  local name="$1"
  if [[ -z "${SERVICE_HEALTHCHECK_CMD[$name]+set}" ]]; then
    # Probe the config directly (not via get_service_field, whose `|| true`
    # masks parse failure). Cache ONLY on a clean parse: a transient python3
    # spawn / JSON-decode failure (e.g. config mid-rewrite) must not get cached
    # as "no health_check" — that would permanently disable the probe and
    # silently revert the service to the churny PID-liveness path. A genuine
    # empty result (service has no health_check) parses cleanly and is cached.
    local val
    if val=$(python3 -c "
import json, sys
data = json.load(open('$SERVICES_CONFIG'))
v = data.get('services', {}).get('$name', {}).get('health_check', '')
sys.stdout.write(v if v is not None else '')
" 2>/dev/null); then
      SERVICE_HEALTHCHECK_CMD[$name]="$val"
    else
      # Transient failure — return empty for this round WITHOUT caching; retry
      # on the next loop so the probe self-heals once the config is readable.
      printf ''
      return 0
    fi
  fi
  printf '%s' "${SERVICE_HEALTHCHECK_CMD[$name]}"
}

# ── Cron helpers ─────────────────────────────────────────────────────────
# Parse a simple cron expression (*/N * * * *) and return next epoch.
# Only supports */N minute fields — sufficient for daemon use cases.
calc_next_run() {
  local cron="$1"
  local interval_min
  interval_min=$(echo "$cron" | python3 -c "
import sys, re
expr = sys.stdin.read().strip()
# */N * * * * → every N minutes
m = re.match(r'^\*/(\d+)\s+\*\s+\*\s+\*\s+\*$', expr)
if m:
    print(int(m.group(1)) * 60)
elif re.match(r'^\*\s+\*\s+\*\s+\*\s+\*$', expr):
    # * * * * * → every minute
    print(60)
else:
    print(3600)
" 2>/dev/null || echo 3600)
  echo $(( $(date +%s) + interval_min ))
}

# ── Launchd ownership check ──────────────────────────────────────────────
# Returns 0 if the launchd keepalive service for wacli is loaded and has a
# live process.  When true, the daemon must NOT start wacli-sync itself —
# launchd is the sole owner and handles restarts via KeepAlive=true.
_wacli_owned_by_launchd() {
  command -v launchctl >/dev/null 2>&1 || return 1
  local pid_str
  pid_str=$(launchctl list 2>/dev/null \
    | awk '$3=="com.claude-ops.wacli-keepalive" {print $1}' || true)
  # Service must be registered AND have a live PID (not "-")
  if [[ -n "$pid_str" ]] && [[ "$pid_str" != "-" ]] && kill -0 "$pid_str" 2>/dev/null; then
    return 0
  fi
  return 1
}

# ── Service lifecycle ─────────────────────────────────────────────────────
start_service() {
  local name="$1"

  # ── Race-condition guard: wacli-sync ownership ──────────────────────────
  # The launchd keepalive service (com.claude-ops.wacli-keepalive) is the
  # sole owner of the wacli sync process.  If it is loaded and running, the
  # daemon must not spawn a competing wacli-sync — doing so causes store-lock
  # errors and WhatsApp disconnections.  Instead we mark the service as
  # "delegated" and monitor health passively via the health file.
  if [[ "$name" == "wacli-sync" ]] && _wacli_owned_by_launchd; then
    log "START: $name — launchd keepalive is running, deferring ownership (no duplicate spawn)"
    SERVICE_STATUS["$name"]="delegated"
    SERVICE_LAST_HEALTH["$name"]="launchd-owned"
    return 0
  fi

  local cmd
  cmd=$(get_service_field "$name" "command")
  if [[ -z "$cmd" ]]; then
    log "START: $name — no command configured, skipping"
    return 1
  fi

  # Expand env vars in command path (e.g. ${CLAUDE_PLUGIN_ROOT}/scripts/...)
  cmd=$(eval echo "$cmd")

  # Append the optional `args` array, shell-quoted. Services that run through
  # an interpreter (command "node" + args ["…/daemon.mjs"]) carry the script
  # path here; without this the args were silently dropped.
  local args
  args=$(get_service_args "$name")
  [[ -n "$args" ]] && cmd="$cmd $args"

  log "START: launching $name — $cmd"
  # Export daemon identity so child scripts can detect they're managed
  export OPS_DAEMON_PID=$$
  export OPS_DAEMON_MANAGED=1

  rotate_service_log "$LOG_DIR/${name}.log"
  # Use `bash -c`, like run_cron_service, so cmd can contain inline env vars
  # and multi-word args. Plain `bash "$cmd"` treats the whole string as a
  # single file path, which makes a binary interpreter such as `node` fail
  # with "cannot execute binary file".
  bash -c "$cmd" >> "$LOG_DIR/${name}.log" 2>&1 &
  local pid=$!
  SERVICE_PIDS["$name"]=$pid
  SERVICE_STATUS["$name"]="running"
  SERVICE_LAST_HEALTH["$name"]="starting"
  log "START: $name launched pid=$pid"
}

stop_service() {
  local name="$1"
  local pid="${SERVICE_PIDS[$name]:-}"
  if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
    SERVICE_PIDS["$name"]=""
    return 0
  fi
  log "STOP: sending SIGTERM to $name pid=$pid"
  kill -TERM "$pid" 2>/dev/null || true
  local waited=0
  while kill -0 "$pid" 2>/dev/null && [[ $waited -lt 5 ]]; do
    sleep 1
    (( waited++ )) || true
  done
  if kill -0 "$pid" 2>/dev/null; then
    log "STOP: $name pid=$pid did not exit — sending SIGKILL"
    kill -KILL "$pid" 2>/dev/null || true
  fi
  SERVICE_PIDS["$name"]=""
  SERVICE_STATUS["$name"]="stopped"
  log "STOP: $name stopped"
}

check_health() {
  local name="$1"
  local health_path
  health_path=$(get_service_field "$name" "health_file")
  health_path="${health_path/#\~/$HOME}"

  # Liveness check. A configured `health_check` command (e.g. probing :8080)
  # is authoritative and overrides PID tracking: services launched via an
  # ephemeral wrapper (whatsapp-bridge-up.sh) leave a PID that exits the moment
  # the real systemd/launchd-owned process is up, so tracking it would falsely
  # report "dead" on every loop and churn restarts.
  local health_cmd
  health_cmd=$(_service_health_cmd "$name")
  if [[ -n "$health_cmd" ]]; then
    if eval "$health_cmd" >/dev/null 2>&1; then
      # Real process is up; the ephemeral launcher PID is no longer meaningful.
      SERVICE_PIDS["$name"]=""
      SERVICE_STATUS["$name"]="running"
      SERVICE_LAST_HEALTH["$name"]="ok"
      if [[ -n "${SERVICE_NOTIFIED_CRASH[$name]:-}" ]]; then
        unset "SERVICE_NOTIFIED_CRASH[$name]"
      fi
    else
      log "HEALTH: $name health_check failed ($health_cmd) — treating as dead"
      SERVICE_STATUS["$name"]="dead"
      SERVICE_PIDS["$name"]=""
      return 1
    fi
  else
    # Legacy PID-liveness check (services with no health_check probe).
    local pid="${SERVICE_PIDS[$name]:-}"
    if [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
      log "HEALTH: $name pid=$pid is dead"
      SERVICE_STATUS["$name"]="dead"
      SERVICE_PIDS["$name"]=""
      return 1
    fi
  fi

  # Read health file if present
  if [[ -n "$health_path" ]] && [[ -f "$health_path" ]]; then
    local file_status
    file_status=$(grep -E '^status=' "$health_path" 2>/dev/null | cut -d= -f2- || echo "unknown")
    SERVICE_LAST_HEALTH["$name"]="$file_status"

    case "$file_status" in
      needs_reauth|needs_auth)
        ACTION_NEEDED="{\"service\": \"$name\", \"action\": \"reauth\"}"
        SERVICE_STATUS["$name"]="needs_reauth"
        log "HEALTH: $name needs reauth — action surfaced"
        return 1
        ;;
      connected|running|ok)
        SERVICE_STATUS["$name"]="running"
        # Phase 16 INFR-03: reset crash-notify dedup on recovery
        if [[ -n "${SERVICE_NOTIFIED_CRASH[$name]:-}" ]]; then
          unset "SERVICE_NOTIFIED_CRASH[$name]"
        fi
        ;;
      *)
        SERVICE_STATUS["$name"]="${file_status:-running}"
        ;;
    esac
  fi

  return 0
}

restart_service() {
  local name="$1"

  # ── Race-condition guard (mirrors start_service) ────────────────────────
  if [[ "$name" == "wacli-sync" ]] && _wacli_owned_by_launchd; then
    log "RESTART: $name — launchd keepalive owns this service, skipping daemon restart"
    SERVICE_STATUS["$name"]="delegated"
    return 0
  fi

  local restart_delay max_restarts
  restart_delay=$(get_service_field "$name" "restart_delay")
  restart_delay="${restart_delay:-60}"
  max_restarts=$(get_service_field "$name" "max_restarts")
  max_restarts="${max_restarts:-10}"

  local count="${SERVICE_RESTARTS[$name]:-0}"
  local now
  now=$(date +%s)

  # Cooldown: reset restart counter after RESTART_COOLDOWN seconds of stability
  local last_restart_epoch="${SERVICE_LAST_RESTART_EPOCH[$name]:-0}"
  if [[ $count -gt 0 ]] && (( now - last_restart_epoch > RESTART_COOLDOWN )); then
    log "RESTART: $name stable for ${RESTART_COOLDOWN}s — resetting restart counter (was $count)"
    count=0
    SERVICE_RESTARTS["$name"]=0
  fi

  if [[ $count -ge $max_restarts ]]; then
    log "RESTART: $name hit max_restarts=$max_restarts — not restarting (resets after ${RESTART_COOLDOWN}s cooldown)"
    SERVICE_STATUS["$name"]="max_restarts_exceeded"
    # Phase 16 INFR-03: notify on persistent failure (deduped)
    if [[ -z "${SERVICE_NOTIFIED_CRASH[$name]:-}" ]]; then
      local _notify_script="$SCRIPT_DIR/scripts/ops-notify.sh"
      if [[ -f "$_notify_script" ]]; then
        bash "$_notify_script" HIGH \
          "ops-daemon: $name crashed (persistent)" \
          "Service '$name' hit max_restarts=$max_restarts. Manual intervention required." \
          >/dev/null 2>&1 &
      fi
      SERVICE_NOTIFIED_CRASH["$name"]=1
    fi
    return
  fi

  SERVICE_RESTARTS["$name"]=$(( count + 1 ))
  SERVICE_LAST_RESTART_EPOCH["$name"]=$now
  log "RESTART: $name (attempt $((count+1))/$max_restarts) — waiting ${restart_delay}s before restart"
  stop_service "$name"
  # Apply configured backoff synchronously before re-launching
  sleep "$restart_delay"
  start_service "$name"
}

# ── Write aggregated health JSON ──────────────────────────────────────────
write_daemon_health() {
  local now
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  local uptime=$(( $(date +%s) - DAEMON_START ))

  # Build services JSON object
  local services_json="{"
  local first=1
  local name
  for name in "${!SERVICE_STATUS[@]}"; do
    local cron
    cron=$(get_service_field "$name" "cron")
    local status="${SERVICE_STATUS[$name]}"
    local pid="${SERVICE_PIDS[$name]:-null}"
    local restarts="${SERVICE_RESTARTS[$name]:-0}"
    local health="${SERVICE_LAST_HEALTH[$name]:-unknown}"
    local latency_ms="${SERVICE_LATENCY_MS[$name]:-0}"
    local last_success="${SERVICE_LAST_SUCCESS[$name]:-}"
    local error_count="${SERVICE_ERROR_COUNT[$name]:-0}"
    local last_error_raw="${SERVICE_LAST_ERROR[$name]:-}"
    local last_error_json="null"
    if [[ -n "$last_error_raw" ]]; then
      last_error_json=$(python3 -c "
import json, sys
print(json.dumps(sys.argv[1]))
" "$last_error_raw" 2>/dev/null || echo "null")
    fi

    [[ $first -eq 0 ]] && services_json+=","
    first=0

    if [[ -n "$cron" ]]; then
      local next_run="${SERVICE_NEXT_RUN[$name]:-}"
      local last_run="${SERVICE_LAST_RUN[$name]:-}"
      local next_iso="" last_iso=""
      [[ -n "$next_run" ]] && next_iso=$(_date_from_epoch "$next_run" 2>/dev/null || echo "")
      [[ -n "$last_run" ]] && last_iso=$(_date_from_epoch "$last_run" 2>/dev/null || echo "")
      services_json+="\"$name\": {\"status\": \"$status\", \"next_run\": \"$next_iso\", \"last_run\": \"$last_iso\", \"latency_ms\": $latency_ms, \"last_success\": \"$last_success\", \"error_count\": $error_count, \"last_error\": $last_error_json}"
    else
      local pid_val
      local hc_cmd
      hc_cmd=$(_service_health_cmd "$name")
      if [[ -n "$hc_cmd" ]]; then
        # Command-supervised service: liveness was already determined by
        # check_health via the configured probe. The tracked PID is an
        # ephemeral launcher and not meaningful — never use it for liveness or
        # downgrade running→dead on a dead wrapper PID.
        #
        # For OBSERVABILITY only, if the service registry defines a `pid_probe`
        # command, resolve the REAL externally-supervised PID (e.g. the process
        # LISTENing on the bridge port, owned by whatsapp-bridge.service) and
        # report it. This is strictly reporting — it is never fed back into the
        # restart/liveness path, so it cannot reintroduce the false-dead churn.
        pid_val="null"
        if [[ "$status" == "running" ]]; then
          local pid_probe_cmd real_pid
          pid_probe_cmd=$(get_service_field "$name" "pid_probe")
          if [[ -n "$pid_probe_cmd" ]]; then
            if real_pid=$(eval "$pid_probe_cmd" 2>/dev/null | head -1 | tr -dc '0-9' | head -c 12); then
              if [[ -n "$real_pid" ]] && kill -0 "$real_pid" 2>/dev/null; then
                pid_val="$real_pid"
              fi
            fi
          fi
        fi
      elif [[ "$pid" == "null" ]] || [[ -z "$pid" ]]; then
        pid_val="null"
        # No PID tracked — status cannot be "running"
        if [[ "$status" == "running" ]]; then
          status="dead"
          SERVICE_STATUS["$name"]="dead"
        fi
      elif ! kill -0 "$pid" 2>/dev/null; then
        # PID exists in our tracking but process is dead
        pid_val="null"
        status="dead"
        SERVICE_STATUS["$name"]="dead"
        SERVICE_PIDS["$name"]=""
      else
        pid_val="$pid"
      fi
      services_json+="\"$name\": {\"status\": \"$status\", \"pid\": $pid_val, \"last_health\": \"$health\", \"restarts\": $restarts, \"latency_ms\": $latency_ms, \"last_success\": \"$last_success\", \"error_count\": $error_count, \"last_error\": $last_error_json}"
    fi
  done
  services_json+="}"

  # Top-level credential_warnings + rate_limit_warnings (Phase 16)
  local cred_warn_json="[]"
  if [[ -f "$DATA_DIR/cache/cred-expiry-warnings.json" ]]; then
    cred_warn_json=$(python3 -c "
import json
try:
  d = json.load(open('$DATA_DIR/cache/cred-expiry-warnings.json'))
  print(json.dumps(d.get('warnings', [])))
except Exception:
  print('[]')
" 2>/dev/null || echo "[]")
  fi

  local rate_warn_json="[]"
  if [[ -f "$DATA_DIR/rate-limits.json" ]]; then
    rate_warn_json=$(python3 -c "
import json
warns = []
try:
  d = json.load(open('$DATA_DIR/rate-limits.json'))
  for integ, v in d.items():
    q = v.get('quota', 0)
    c = v.get('calls', 0)
    if q and (c / q) >= 0.8:
      warns.append(f\"{integ}: {c}/{q}\")
except Exception:
  pass
print(json.dumps(warns))
" 2>/dev/null || echo "[]")
  fi

  # Read brain cache metadata
  local brain_briefing_cached_at=""
  local brain_urgent_count=0
  local brain_last_memory_extraction=""

  if [[ -f "$DATA_DIR/cache/briefing.json" ]]; then
    brain_briefing_cached_at=$(python3 -c "
import json
try: print(json.load(open('$DATA_DIR/cache/briefing.json')).get('cached_at',''))
except: print('')
" 2>/dev/null || true)
  fi

  if [[ -f "$DATA_DIR/cache/urgent.json" ]]; then
    brain_urgent_count=$(python3 -c "
import json
try: print(json.load(open('$DATA_DIR/cache/urgent.json')).get('urgent_count',0))
except: print(0)
" 2>/dev/null || echo 0)
  fi

  if [[ -f "$DATA_DIR/memories/.health" ]]; then
    brain_last_memory_extraction=$(python3 -c "
import json
try: print(json.load(open('$DATA_DIR/memories/.health')).get('timestamp',''))
except: print('')
" 2>/dev/null || true)
  fi

  # Daemon version from package.json
  local daemon_version=""
  if [[ -f "$SCRIPT_DIR/package.json" ]]; then
    daemon_version=$(python3 -c "
import json
try: print(json.load(open('$SCRIPT_DIR/package.json')).get('version',''))
except: print('')
" 2>/dev/null || true)
  fi

  # Direct builtin write. `cat >file <<EOF` forks a heredoc pipe and
  # deadlocks once the payload hits bash's 16KiB pipe buffer (stdin is
  # /dev/null from launchd, so nothing drains the pipe before exec).
  local tmp="${HEALTH_FILE}.tmp.$$"
  builtin printf '%s\n' "{
  \"timestamp\": \"$now\",
  \"pid\": $$,
  \"uptime_seconds\": $uptime,
  \"version\": \"$daemon_version\",
  \"services\": $services_json,
  \"action_needed\": $ACTION_NEEDED,
  \"credential_warnings\": $cred_warn_json,
  \"rate_limit_warnings\": $rate_warn_json,
  \"brain\": {
    \"briefing_cached_at\": \"$brain_briefing_cached_at\",
    \"urgent_count\": $brain_urgent_count,
    \"last_memory_extraction\": \"$brain_last_memory_extraction\"
  }
}" >"$tmp" && mv -f "$tmp" "$HEALTH_FILE"
  rm -f "$tmp"
}

# ── Run results ──────────────────────────────────────────────────────────
# Records one finished run in the health state.
#   $1 = service, $2 = exit code, $3 = service log, $4 = log size before the run
record_run_result() {
  local name="$1" rc="$2" svc_log="$3" log_offset="$4"
  if (( rc == 0 )); then
    SERVICE_LAST_SUCCESS["$name"]=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  else
    # Never copy job output into the health file: jobs can print tokens or
    # message content. The exit code and the log location are enough to act on.
    SERVICE_ERROR_COUNT["$name"]=$(( ${SERVICE_ERROR_COUNT[$name]:-0} + 1 ))
    SERVICE_LAST_ERROR["$name"]="exit $rc (output in ${svc_log##*/})"
    log "RUN: $name failed with exit $rc"
  fi
}

# ── Cron service runner ───────────────────────────────────────────────────
run_cron_service() {
  local name="$1"
  local cmd
  cmd=$(get_service_field "$name" "command")
  if [[ -z "$cmd" ]]; then return; fi

  # Expand env vars in command path
  cmd=$(eval echo "$cmd")

  log "CRON: running $name"
  SERVICE_STATUS["$name"]="running"
  SERVICE_LAST_RUN["$name"]=$(date +%s)

  export OPS_DAEMON_PID=$$
  export OPS_DAEMON_MANAGED=1
  rotate_service_log "$LOG_DIR/${name}.log"
  # Use `bash -c` so cmd can contain inline env vars + multi-word args
  # (e.g. "/usr/bin/env FOO=bar /usr/bin/python3 script.py"). Plain
  # `bash "$cmd"` treats the whole string as a single file path.
  local svc_log="$LOG_DIR/${name}.log"
  local log_offset=0
  [[ -f "$svc_log" ]] && log_offset=$(_file_size "$svc_log")
  bash -c "$cmd" >> "$svc_log" 2>&1 &
  local pid=$!
  local rc=0
  wait "$pid" 2>/dev/null || rc=$?

  record_run_result "$name" "$rc" "$svc_log" "$log_offset"

  SERVICE_STATUS["$name"]="scheduled"
  local cron
  cron=$(get_service_field "$name" "cron")
  SERVICE_NEXT_RUN["$name"]=$(calc_next_run "$cron")
  log "CRON: $name completed — next run in $(( SERVICE_NEXT_RUN[$name] - $(date +%s) ))s"
}

# ── Intelligence functions (smart brain) ─────────────────────────────────

# Pre-compute morning briefing data so ops-go loads instantly.
prefetch_briefing_cache() {
  local CACHE_DIR="$DATA_DIR/cache"
  mkdir -p "$CACHE_DIR"
  local CACHE="$CACHE_DIR/briefing.json"
  local LAST_FETCH="$CACHE_DIR/.briefing_ts"

  # Throttle: only run every 5 min
  if [[ -f "$LAST_FETCH" ]]; then
    local last
    last=$(cat "$LAST_FETCH")
    local now
    now=$(date +%s)
    if (( now - last < 300 )); then return 0; fi
  fi

  log "BRAIN: refreshing briefing cache"

  local tmpdir
  tmpdir=$(mktemp -d)
  local -a _refresh_pids=()

  # Unread counts — read from keepalive cache to avoid store-lock contention
  local wacli_cache="$DATA_DIR/cache/wacli_chats.json"
  (if [[ -f "$wacli_cache" ]]; then
    python3 -c "
import json,datetime
data=json.load(open('$wacli_cache')).get('data',[]) or []
cutoff=(datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=7)).isoformat()
recent=[c for c in data if c.get('LastMessageTS','')>cutoff]
print(json.dumps({'total_chats':len(recent),'count':len(data)}))
" > "$tmpdir/wa.json" 2>/dev/null
  fi) &
  _refresh_pids+=($!)

  # Email count
  # Never swallow gog's stderr. This call used 2>/dev/null, so a hard error
  # ("missing --account", expired auth) came back as an empty result and got
  # logged as a quiet inbox — the same failure that kept the memory extractor
  # looking healthy while it extracted nothing. Capture stderr and surface it.
  (if command -v gog &>/dev/null; then
    local _email_raw=""
    _email_raw=$(gog gmail search -j --results-only --no-input --max 10 "in:inbox" 2>"$TMP_GOG_EMAIL_ERR" || true)
    if [[ -n "$_email_raw" ]]; then
      printf '%s' "$_email_raw" | python3 -c "
import json,sys
data=json.load(sys.stdin)
print(json.dumps({'unread_count':len(data)}))
" > "$tmpdir/email.json" 2>>"$TMP_GOG_EMAIL_ERR" || true
    fi
    if [[ ! -s "$tmpdir/email.json" ]]; then
      local _gog_err=""
      [[ -s "$TMP_GOG_EMAIL_ERR" ]] && _gog_err=$(tr '\n' ' ' < "$TMP_GOG_EMAIL_ERR" | cut -c1-300)
      log "BRAIN: gog gmail search returned no data${_gog_err:+ -- ${_gog_err}} (skipping email count)"
    fi
  fi) &
  _refresh_pids+=($!)

  # Open PRs
  (command -v gh &>/dev/null && gh pr list --json number,title,headRefName,createdAt --limit 20 2>/dev/null > "$tmpdir/prs.json") &
  _refresh_pids+=($!)

  # Projects placeholder with timestamp
  (python3 -c "
import json
print(json.dumps({'cached_at':'$(date -u +%Y-%m-%dT%H:%M:%SZ)'}))
" > "$tmpdir/projects.json" 2>/dev/null) &
  _refresh_pids+=($!)

  # Wait only on the 4 gather subshells above. Bare `wait` blocks on ALL
  # children — including long-lived services like message-listener — which
  # would freeze the monitor loop on the first refresh.
  wait "${_refresh_pids[@]}" 2>/dev/null || true

  # Merge all into briefing cache
  python3 -c "
import json, os, glob
result = {}
for f in glob.glob('$tmpdir/*.json'):
    try:
        with open(f) as fh:
            result[os.path.basename(f).replace('.json','')] = json.load(fh)
    except: pass
result['cached_at'] = '$(date -u +%Y-%m-%dT%H:%M:%SZ)'
with open('$CACHE', 'w') as fh:
    json.dump(result, fh, indent=2)
" 2>/dev/null || true

  rm -rf "$tmpdir"
  date +%s > "$LAST_FETCH"
  log "BRAIN: briefing cache updated"
}

# Check for messages that might need immediate attention.
detect_urgent_messages() {
  local URGENT_FILE="$DATA_DIR/cache/urgent.json"
  local LAST_CHECK="$DATA_DIR/cache/.urgent_ts"

  # Throttle: every 5 min
  if [[ -f "$LAST_CHECK" ]]; then
    local last
    last=$(cat "$LAST_CHECK")
    local now
    now=$(date +%s)
    if (( now - last < 300 )); then return 0; fi
  fi

  # Check WhatsApp urgent messages — read from keepalive cache (no store-lock contention)
  local urgent_cache="$DATA_DIR/cache/wacli_urgent.json"
  if [[ -f "$urgent_cache" ]]; then
    python3 -c "
import json,datetime
data=json.load(open('$urgent_cache'))
msgs=data.get('data',{}).get('messages',[]) or []
cutoff=(datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(hours=4)).isoformat()
urgent=[m for m in msgs if m.get('Timestamp','')>cutoff and not m.get('FromMe',True)]
if urgent:
    with open('$URGENT_FILE','w') as f:
        json.dump({'urgent_count':len(urgent),'messages':[{'from':m.get('ChatName',''),'text':m.get('Text','')[:100],'ts':m.get('Timestamp','')} for m in urgent[:5]]},f,indent=2)
" 2>/dev/null || true
  fi

  date +%s > "$LAST_CHECK"
}

# Collects the exit code of an early-triggered memory extraction.
#   $1 = 1 to wait for it to finish (--run-once, which exits right after), else
#        only collect when it has already ended.
collect_early_memory_run() {
  [[ -n "$MEM_RUN_PID" ]] || return 0
  if [[ "$1" != 1 ]] && kill -0 "$MEM_RUN_PID" 2>/dev/null; then
    # A finished child that bash has not reaped yet still answers kill -0.
    [[ "$(ps -o stat= -p "$MEM_RUN_PID" 2>/dev/null)" == Z* ]] || return 0
  fi
  local mem_rc=0
  wait "$MEM_RUN_PID" 2>/dev/null || mem_rc=$?
  local pid="$MEM_RUN_PID"
  MEM_RUN_PID=""
  # 127: the status is no longer known. Record nothing rather than a failure.
  if (( mem_rc == 127 )); then
    log "BRAIN: exit status of memory extraction pid=$pid is unavailable — not recorded"
    return 0
  fi
  # Never move last_run backwards past a cron run that started meanwhile.
  if (( MEM_RUN_STARTED > ${SERVICE_LAST_RUN[memory-extractor]:-0} )); then
    SERVICE_LAST_RUN["memory-extractor"]=$MEM_RUN_STARTED
  fi
  record_run_result memory-extractor "$mem_rc" "$LOG_DIR/memory-extractor.log" "$MEM_RUN_OFFSET"
}

# Trigger memory extraction early when new high-value messages arrive.
#
# This is an "run EARLIER than the next scheduled run", not a second schedule.
# It used to behave as the latter, for two compounding reasons:
#
#   1. It read the wrong key out of memories/.health. The extractor writes
#      "last_run"; this read "timestamp", which is never present, so last_ts was
#      always empty and the new-message test fell through to its `data[:5]`
#      fallback -- a constant 5, permanently above the >3 threshold. Every
#      10-minute check therefore fired, and the log shows the signature
#      plainly: 106 consecutive "5 new messages since last extraction" entries
#      on 2026-08-24, one per check, regardless of actual message activity.
#
#   2. Nothing related the trigger to the 30-minute cron entry, so its runs were
#      purely additive: 106 smart + 36 cron = 142 starts in 18 hours against a
#      documented schedule of 48/day.
#
# Fixes: read "last_run", and refuse to fire unless MIN_EXTRACTION_GAP has
# elapsed since the extractor last actually ran. That gap is measured from
# .health, which the extractor writes on every run whatever started it, so the
# floor applies across BOTH trigger paths rather than only to this one.
#
# The gap is 20 min against a 30-min cron period. That lets a genuine burst of
# messages pull the next extraction forward by up to 10 minutes while making it
# impossible for this path to add more than one run per cron period. A shorter
# gap would buy a little more responsiveness for a store that is only re-read
# every half hour anyway; 20 min is the conservative choice.
#
# Overlap itself is no longer this function's problem: ops-memory-extractor.sh
# now holds its own lock, so cron, this trigger and manual runs cannot collide
# whatever the timing. The PID check below is kept as a cheap early-out that
# avoids spawning a process only for it to exit on the lock.
trigger_smart_memory_extraction() {
  # This path runs the extractor in the background, so its exit code is
  # collected on a later pass. Must stay ahead of the throttles below.
  collect_early_memory_run 0

  local MEMORY_TRIGGER="$DATA_DIR/cache/.memory_trigger_ts"
  # Prefer the desk wrapper when it is installed. It runs the same extractor,
  # but with OPS_DATA_DIR pointed at a staging root that holds no contact_*.md,
  # so no contact list reaches the prompt, and it files the run's person output
  # in the relationship desk instead of in flat memory. Without this line the
  # cron path would go through the wrapper (see daemon-services.json) while
  # this 10-minute trigger kept writing contact_*.md straight into memories/.
  local MEM_SCRIPT="$DATA_DIR/bin/ops-memory-to-desk.sh"
  if [[ ! -x "$MEM_SCRIPT" ]]; then
    MEM_SCRIPT="${CLAUDE_PLUGIN_ROOT:-$(dirname "$0")}/scripts/ops-memory-extractor.sh"
  fi
  # Minimum seconds between any two extraction runs, whichever trigger starts
  # them. Must stay below the 30-min cron period or it would suppress the
  # scheduled run instead of merely rate-limiting the early one.
  local MIN_EXTRACTION_GAP=1200

  # Only check every 10 min
  if [[ -f "$MEMORY_TRIGGER" ]]; then
    local last
    last=$(cat "$MEMORY_TRIGGER")
    local now
    now=$(date +%s)
    if (( now - last < 600 )); then return 0; fi
  fi

  # Check if new messages arrived since last extraction
  local last_extraction="$DATA_DIR/memories/.health"
  if [[ -f "$last_extraction" ]]; then
    local last_ts last_epoch
    # "last_run" is the key the extractor actually writes; "timestamp" is
    # tolerated so a .health left by an older build still parses.
    last_ts=$(python3 -c "
import json
try:
    d=json.load(open('$last_extraction'))
    print(d.get('last_run') or d.get('timestamp') or '')
except: print('')
" 2>/dev/null)

    # Enforce the floor between runs. If we cannot establish when the extractor
    # last ran we do NOT fire: cron still covers the store on its own schedule,
    # so the safe failure mode is to skip the early run, not to add one. This is
    # what the old `data[:5]` fallback got backwards.
    if [[ -z "$last_ts" ]]; then
      log "BRAIN: no readable last_run in .health — leaving extraction to cron"
      date +%s > "$MEMORY_TRIGGER"
      return 0
    fi
    last_epoch=$(python3 -c "
import datetime,sys
try:
    print(int(datetime.datetime.strptime('$last_ts','%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc).timestamp()))
except Exception:
    print(0)
" 2>/dev/null || echo 0)
    if (( last_epoch <= 0 )); then
      log "BRAIN: could not parse last_run ('$last_ts') — leaving extraction to cron"
      date +%s > "$MEMORY_TRIGGER"
      return 0
    fi
    local since=$(( $(date +%s) - last_epoch ))
    if (( since < MIN_EXTRACTION_GAP )); then
      date +%s > "$MEMORY_TRIGGER"
      return 0
    fi

    # Read from keepalive cache to check for new messages (no store-lock contention)
    local wacli_chats_cache="$DATA_DIR/cache/wacli_chats.json"
    if [[ -f "$wacli_chats_cache" ]]; then
      local new_count
      new_count=$(python3 -c "
import json,datetime
data=json.load(open('$wacli_chats_cache')).get('data',[]) or []
last='${last_ts:-}'
recent=[c for c in data if c.get('LastMessageTS','')>last]
print(len(recent))
" 2>/dev/null || echo 0)

      if [[ "$new_count" -gt 3 ]] && [[ -f "$MEM_SCRIPT" ]]; then
        # Guard against duplicate extractors
        local extractor_pid_file="$DATA_DIR/memories/.extractor_pid"
        local should_run=1
        if [[ -f "$extractor_pid_file" ]]; then
          local existing_pid
          existing_pid=$(cat "$extractor_pid_file" 2>/dev/null || true)
          if [[ -n "$existing_pid" ]] && kill -0 "$existing_pid" 2>/dev/null; then
            log "BRAIN: memory extractor already running (pid=$existing_pid) — skipping"
            should_run=0
          fi
        fi
        if [[ $should_run -eq 1 ]]; then
          log "BRAIN: $new_count new messages since last extraction — triggering memory update"
          rotate_service_log "$LOG_DIR/memory-extractor.log"
          MEM_RUN_STARTED=$(date +%s)
          MEM_RUN_OFFSET=0
          [[ -f "$LOG_DIR/memory-extractor.log" ]] && MEM_RUN_OFFSET=$(_file_size "$LOG_DIR/memory-extractor.log")
          bash "$MEM_SCRIPT" >> "$LOG_DIR/memory-extractor.log" 2>&1 &
          MEM_RUN_PID=$!
          echo "$MEM_RUN_PID" > "$extractor_pid_file"
        fi
      fi
    fi
  fi

  date +%s > "$MEMORY_TRIGGER"
}

# Cross-channel contact activity — track who's active across WA + email + Slack
build_contact_activity_index() {
  local CONTACT_INDEX="$DATA_DIR/cache/contacts_active.json"
  local LAST_BUILD="$DATA_DIR/cache/.contacts_ts"

  # Every 15 min
  if [[ -f "$LAST_BUILD" ]]; then
    local last; last=$(cat "$LAST_BUILD")
    if (( $(date +%s) - last < 900 )); then return 0; fi
  fi

  log "BRAIN: building cross-channel contact activity index"

  python3 - "$DATA_DIR" <<'PYEOF' 2>/dev/null || true
import json, subprocess, sys, datetime, os, collections

data_dir = sys.argv[1]
contacts = collections.defaultdict(lambda: {"channels": [], "last_seen": "", "msg_count": 0, "needs_reply": False})

# WhatsApp contacts — read from keepalive cache (no store-lock contention)
try:
    cache_path = os.path.join(data_dir, "cache", "wacli_chats.json")
    if os.path.exists(cache_path):
        wa = json.load(open(cache_path))
    else:
        wa = {"data": []}
    cutoff = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=7)).isoformat()
    for chat in (wa.get("data") or []):
        if chat.get("LastMessageTS", "") < cutoff: continue
        name = chat.get("Name", "Unknown")
        contacts[name]["channels"].append("whatsapp")
        contacts[name]["last_seen"] = max(contacts[name]["last_seen"], chat.get("LastMessageTS", ""))
        contacts[name]["jid"] = chat.get("JID", "")
except: pass

# Email contacts (recent senders)
try:
    em = json.loads(subprocess.check_output(
        ["gog", "gmail", "search", "-j", "--results-only", "--no-input", "--max", "20", "in:inbox newer_than:3d"],
        timeout=15, stderr=subprocess.DEVNULL
    ))
    for thread in (em or []):
        sender = thread.get("from", "")
        name = sender.split("<")[0].strip().strip('"')
        if name:
            contacts[name]["channels"].append("email")
            contacts[name]["email"] = sender
            contacts[name]["last_seen"] = max(contacts[name]["last_seen"], thread.get("date", ""))
except: pass

# Merge with existing memories
mem_dir = os.path.join(data_dir, "memories")
if os.path.isdir(mem_dir):
    for f in os.listdir(mem_dir):
        if f.startswith("contact_") and f.endswith(".md"):
            name = f.replace("contact_", "").replace(".md", "").replace("_", " ").title()
            if name in contacts:
                contacts[name]["has_memory"] = True

# Score: multi-channel contacts rank higher
scored = []
for name, info in contacts.items():
    info["name"] = name
    info["channels"] = list(set(info["channels"]))
    info["score"] = len(info["channels"]) * 2 + info["msg_count"]
    scored.append(info)

scored.sort(key=lambda x: (len(x["channels"]), x["last_seen"]), reverse=True)

with open(os.path.join(data_dir, "cache", "contacts_active.json"), "w") as f:
    json.dump({"updated": datetime.datetime.now(datetime.timezone.utc).isoformat(), "contacts": scored[:50]}, f, indent=2)
PYEOF

  date +%s > "$LAST_BUILD"
  log "BRAIN: contact activity index built"
}

# Calendar context — pre-fetch today's meetings so skills know what's coming
prefetch_calendar() {
  local CAL_CACHE="$DATA_DIR/cache/calendar_today.json"
  local LAST_FETCH="$DATA_DIR/cache/.calendar_ts"

  # Every 15 min
  if [[ -f "$LAST_FETCH" ]]; then
    local last; last=$(cat "$LAST_FETCH")
    if (( $(date +%s) - last < 900 )); then return 0; fi
  fi

  if command -v gog &>/dev/null; then
    log "BRAIN: refreshing calendar cache"
    # Never swallow gog's stderr. With 2>/dev/null a hard error fell straight
    # through to the '[]' fallback and was indistinguishable from "no meetings
    # today", so a broken calendar fetch could run for weeks unnoticed.
    if ! gog calendar events primary --today --json > "$CAL_CACHE" 2>"$TMP_GOG_CAL_ERR" || [[ ! -s "$CAL_CACHE" ]]; then
      echo '[]' > "$CAL_CACHE"
      local _gog_err=""
      [[ -s "$TMP_GOG_CAL_ERR" ]] && _gog_err=$(tr '\n' ' ' < "$TMP_GOG_CAL_ERR" | cut -c1-300)
      log "BRAIN: gog calendar returned no data${_gog_err:+ -- ${_gog_err}} (cached empty)"
    fi
    date +%s > "$LAST_FETCH"
  fi
}

# Project health snapshot — git status + CI for registered repos
prefetch_project_health() {
  local PROJ_CACHE="$DATA_DIR/cache/projects_health.json"
  local LAST_FETCH="$DATA_DIR/cache/.projects_ts"
  local REGISTRY="${CLAUDE_PLUGIN_ROOT:-$(dirname "$0")/../}/scripts/registry.json"

  # Every 10 min
  if [[ -f "$LAST_FETCH" ]]; then
    local last; last=$(cat "$LAST_FETCH")
    if (( $(date +%s) - last < 600 )); then return 0; fi
  fi

  if [[ ! -f "$REGISTRY" ]]; then return 0; fi

  log "BRAIN: refreshing project health cache"

  python3 - "$REGISTRY" "$PROJ_CACHE" <<'PYEOF' 2>/dev/null || true
import json, subprocess, sys, os

registry_path, output_path = sys.argv[1], sys.argv[2]
try:
    registry = json.load(open(registry_path))
except: registry = {"projects": []}

results = []
for proj in (registry.get("projects") or [])[:10]:
    path = os.path.expanduser(proj.get("path", ""))
    name = proj.get("alias", proj.get("name", "unknown"))
    if not os.path.isdir(path): continue

    info = {"name": name, "path": path}

    # Git status
    try:
        status = subprocess.check_output(["git", "-C", path, "status", "--porcelain"], timeout=5, stderr=subprocess.DEVNULL).decode()
        info["uncommitted"] = len([l for l in status.strip().split("\n") if l.strip()])
    except: info["uncommitted"] = -1

    # Branch
    try:
        info["branch"] = subprocess.check_output(["git", "-C", path, "branch", "--show-current"], timeout=5, stderr=subprocess.DEVNULL).decode().strip()
    except: info["branch"] = "unknown"

    # Commits ahead of remote
    try:
        ahead = subprocess.check_output(["git", "-C", path, "rev-list", "--count", "@{u}..HEAD"], timeout=5, stderr=subprocess.DEVNULL).decode().strip()
        info["commits_ahead"] = int(ahead)
    except: info["commits_ahead"] = 0

    results.append(info)

import datetime
with open(output_path, "w") as f:
    json.dump({"updated": datetime.datetime.now(datetime.timezone.utc).isoformat(), "projects": results}, f, indent=2)
PYEOF

  date +%s > "$LAST_FETCH"
  log "BRAIN: project health cache updated"
}

# ── Phase 16: marketing pre-warm ─────────────────────────────────────────
# Fetches cross-platform marketing snapshot (Klaviyo, Meta Ads, GA4, GSC,
# Google Ads) via bin/ops-marketing-dash and caches to marketing.json so
# /ops:marketing loads instantly. Throttled to 15 min.
prefetch_marketing_cache() {
  local LAST_FETCH="$DATA_DIR/cache/.marketing_ts"
  local now; now=$(date +%s)
  local MARKETING_INTERVAL=900  # 15 min
  if [[ -f "$LAST_FETCH" ]]; then
    local last; last=$(cat "$LAST_FETCH" 2>/dev/null || echo 0)
    if (( now - last < MARKETING_INTERVAL )); then return 0; fi
  fi

  local marketing_bin="$SCRIPT_DIR/bin/ops-marketing-dash"
  [[ -x "$marketing_bin" ]] || return 0

  mkdir -p "$DATA_DIR/cache" 2>/dev/null || true
  local cache_file="$DATA_DIR/cache/marketing.json"
  local tmp_file="${cache_file}.tmp.$$"
  if "$marketing_bin" --json > "$tmp_file" 2>/dev/null; then
    python3 - "$tmp_file" <<'PY' 2>/dev/null || true
import json, sys, datetime
p = sys.argv[1]
try:
  d = json.load(open(p))
  d["cached_at"] = datetime.datetime.utcnow().isoformat() + "Z"
  json.dump(d, open(p, "w"))
except Exception:
  pass
PY
    mv "$tmp_file" "$cache_file"
    date +%s > "$LAST_FETCH"
    log "BRAIN: marketing cache updated"
  else
    rm -f "$tmp_file" 2>/dev/null || true
    return 1
  fi
}

# ── Phase 16: parallel warm wrapper ──────────────────────────────────────
# Runs all intelligence prefetch functions concurrently. Each subshell writes
# latency to a tmpdir file; parent merges into SERVICE_LATENCY_MS after wait.
# Source: extended from prefetch_briefing_cache PID-array pattern.
_run_parallel_warm() {
  local tmpdir
  tmpdir=$(mktemp -d 2>/dev/null) || return 0
  local _pids=()
  local _fn_names=(prefetch_briefing_cache prefetch_calendar prefetch_project_health build_contact_activity_index prefetch_marketing_cache)

  # Map function names → service config names used in SERVICE_STATUS / health JSON.
  # Functions without a 1:1 service entry are stored under the function name and
  # won't appear in per-service health (they are sub-components of the warm cycle).
  declare -A _fn_svc_map=(
    [prefetch_briefing_cache]="briefing-pre-warm"
    [prefetch_marketing_cache]="marketing-prewarm"
  )

  local fn
  for fn in "${_fn_names[@]}"; do
    if ! declare -F "$fn" >/dev/null 2>&1; then continue; fi
    (
      local _t0 _t1
      _t0=$(python3 -c 'import time;print(int(time.time()*1000))' 2>/dev/null || echo 0)
      local _err_file="$tmpdir/${fn}.err"
      if "$fn" 2>"$_err_file" >/dev/null; then
        _t1=$(python3 -c 'import time;print(int(time.time()*1000))' 2>/dev/null || echo 0)
        echo $(( _t1 - _t0 )) > "$tmpdir/${fn}.ms"
        date -u +"%Y-%m-%dT%H:%M:%SZ" > "$tmpdir/${fn}.ok"
      else
        tail -c 300 "$_err_file" 2>/dev/null | tr -d '\n' > "$tmpdir/${fn}.fail" 2>/dev/null || true
      fi
    ) &
    _pids+=($!)
  done

  wait "${_pids[@]}" 2>/dev/null || true

  for fn in "${_fn_names[@]}"; do
    local svc_key="${_fn_svc_map[$fn]:-$fn}"
    if [[ -f "$tmpdir/${fn}.ms" ]]; then
      SERVICE_LATENCY_MS["$svc_key"]=$(cat "$tmpdir/${fn}.ms")
    fi
    if [[ -f "$tmpdir/${fn}.ok" ]]; then
      SERVICE_LAST_SUCCESS["$svc_key"]=$(cat "$tmpdir/${fn}.ok")
    fi
    if [[ -f "$tmpdir/${fn}.fail" ]]; then
      SERVICE_ERROR_COUNT["$svc_key"]=$(( ${SERVICE_ERROR_COUNT[$svc_key]:-0} + 1 ))
      SERVICE_LAST_ERROR["$svc_key"]=$(cat "$tmpdir/${fn}.fail")
    fi
  done
  rm -rf "$tmpdir" 2>/dev/null || true
}

# ── Phase 16: rate-limit tracking ────────────────────────────────────────
# Counts API calls per integration, reads quotas from preferences.json (or
# bundled defaults), warns once per window at 80% via ops-notify.sh. Window
# resets reset warned_80pct too.
RATE_LIMITS_FILE="$DATA_DIR/rate-limits.json"

_seed_rate_limit_defaults() {
  [[ -f "$RATE_LIMITS_FILE" ]] && return 0
  mkdir -p "$(dirname "$RATE_LIMITS_FILE")" 2>/dev/null || true
  python3 - "$RATE_LIMITS_FILE" <<'PY' 2>/dev/null || true
import json, sys, datetime
now = datetime.datetime.utcnow().isoformat() + "Z"
defaults = {
  "meta_ads":    {"quota": 200,   "window_seconds": 3600, "calls": 0, "window_start": now, "warned_80pct": False},
  "klaviyo":     {"quota": 75,    "window_seconds": 60,   "calls": 0, "window_start": now, "warned_80pct": False},
  "google_ads":  {"quota": 1000,  "window_seconds": 60,   "calls": 0, "window_start": now, "warned_80pct": False},
  "ga4":         {"quota": 1000,  "window_seconds": 60,   "calls": 0, "window_start": now, "warned_80pct": False},
  "stripe":      {"quota": 100,   "window_seconds": 1,    "calls": 0, "window_start": now, "warned_80pct": False},
  "github":      {"quota": 5000,  "window_seconds": 3600, "calls": 0, "window_start": now, "warned_80pct": False}
}
json.dump(defaults, open(sys.argv[1], "w"), indent=2)
PY
}

track_api_call() {
  local integration="$1" count="${2:-1}"
  [[ -n "$integration" ]] || return 0
  _seed_rate_limit_defaults
  local notify_script="$SCRIPT_DIR/scripts/ops-notify.sh"
  python3 - "$RATE_LIMITS_FILE" "$integration" "$count" "$notify_script" <<'PY' 2>/dev/null || true
import json, sys, os, subprocess, datetime
path, integ, inc, notify = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
try:
  data = json.load(open(path))
except Exception:
  sys.exit(0)
entry = data.get(integ)
if entry is None:
  sys.exit(0)
now = datetime.datetime.utcnow()
try:
  ws = datetime.datetime.fromisoformat(entry["window_start"].replace("Z",""))
except Exception:
  ws = now
age = (now - ws).total_seconds()
if age >= entry.get("window_seconds", 60):
  entry["calls"] = 0
  entry["window_start"] = now.isoformat() + "Z"
  entry["warned_80pct"] = False
entry["calls"] = entry.get("calls", 0) + inc
quota = entry.get("quota", 0)
ratio = (entry["calls"] / quota) if quota else 0
if ratio >= 0.8 and not entry.get("warned_80pct") and os.path.isfile(notify):
  subprocess.Popen(["bash", notify, "MEDIUM",
    f"ops-daemon: {integ} rate limit 80%",
    f"{integ}: {entry['calls']}/{quota} ({ratio*100:.0f}%) in current window"],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
  entry["warned_80pct"] = True
data[integ] = entry
tmp = path + ".tmp." + str(os.getpid())
json.dump(data, open(tmp, "w"), indent=2)
os.replace(tmp, path)
PY
}

# Called every 5 min from monitor loop. Resets rollover windows so
# warned_80pct clears when the window advances without any new calls.
check_rate_limits() {
  local LAST_CHECK="$DATA_DIR/cache/.rate_limits_check_ts"
  local now; now=$(date +%s)
  mkdir -p "$DATA_DIR/cache" 2>/dev/null || true
  if [[ -f "$LAST_CHECK" ]]; then
    local last; last=$(cat "$LAST_CHECK" 2>/dev/null || echo 0)
    if (( now - last < 300 )); then return 0; fi
  fi
  _seed_rate_limit_defaults
  python3 - "$RATE_LIMITS_FILE" <<'PY' 2>/dev/null || true
import json, sys, os, datetime
path = sys.argv[1]
try:
  data = json.load(open(path))
except Exception:
  sys.exit(0)
now = datetime.datetime.utcnow()
changed = False
for k, v in data.items():
  try:
    ws = datetime.datetime.fromisoformat(v["window_start"].replace("Z",""))
  except Exception:
    continue
  if (now - ws).total_seconds() >= v.get("window_seconds", 60):
    v["calls"] = 0
    v["window_start"] = now.isoformat() + "Z"
    v["warned_80pct"] = False
    changed = True
if changed:
  tmp = path + ".tmp." + str(os.getpid())
  json.dump(data, open(tmp, "w"), indent=2)
  os.replace(tmp, path)
PY
  date +%s > "$LAST_CHECK"
}

# ── Phase 16: credential expiry (offline) ────────────────────────────────
# Reads *_expires_at / *_created_at from preferences.json and warns:
# ── Self-upgrade on plugin version drift ──────────────────────────────────
# Detects when a newer plugin cache version has been installed (e.g. via
# `/plugin upgrade`) but the running daemon is still on the old version.
# When drift is detected, calls ops-daemon-manager.sh upgrade — which rewrites
# the plist + reloads launchd, causing this daemon process to exit and a
# fresh one to start from the new cache. Idempotent. macOS-only.
#
# Runs every 5 minutes to keep cost low. Safe under SessionStart hook race
# (manager script's mac_unload/load are themselves idempotent).
check_self_upgrade() {
  [[ "$(uname -s)" == "Darwin" ]] || return 0
  local LAST_CHECK="$DATA_DIR/cache/.self_upgrade_ts"
  local now; now=$(date +%s)
  mkdir -p "$DATA_DIR/cache" 2>/dev/null || true
  if [[ -f "$LAST_CHECK" ]]; then
    local last; last=$(cat "$LAST_CHECK" 2>/dev/null || echo 0)
    if (( now - last < 300 )); then return 0; fi
  fi
  date +%s > "$LAST_CHECK"

  local cache_dir="$HOME/.claude/plugins/cache/ops-marketplace/ops"
  [[ -d "$cache_dir" ]] || return 0

  # Only semver dirs. `current` and sibling files (ops-daemon-launcher.sh)
  # sort after 3.x and would either no-op or reload onto the wrong copy.
  local newest
  newest=$(ls -1 "$cache_dir" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+' | sort -V | tail -1)
  [[ -n "$newest" ]] || return 0

  local newest_root="$cache_dir/$newest"
  local current_root="${CLAUDE_PLUGIN_ROOT:-}"
  [[ -d "$newest_root/scripts" ]] || return 0

  # No drift if we're already on newest
  if [[ "$current_root" == "$newest_root" ]]; then return 0; fi

  log "SELF-UPGRADE: drift detected — running=$current_root newest=$newest_root"
  local mgr="$newest_root/scripts/ops-daemon-manager.sh"
  if [[ -x "$mgr" ]]; then
    # Fire-and-forget — manager will SIGTERM us via mac_unload. We exit on
    # signal; launchd reloads us from the new plist path.
    CLAUDE_PLUGIN_ROOT="$newest_root" bash "$mgr" upgrade --plugin-root "$newest_root" >> "$LOG" 2>&1 &
    log "SELF-UPGRADE: triggered manager upgrade to $newest"
  else
    log "SELF-UPGRADE: manager not executable at $mgr — skipping"
  fi
}

# Credential expiry & rotation alerts. Warns when a stored key:
#   - expires within WARN_DAYS (7)
#   - keys older than MAX_KEY_AGE_DAYS (180) — rotation recommended
# Strictly offline — never makes a network call. Dedups per (credential, day).
check_credential_expiry() {
  local LAST_CHECK="$DATA_DIR/cache/.cred_expiry_ts"
  local now; now=$(date +%s)
  mkdir -p "$DATA_DIR/cache" 2>/dev/null || true
  if [[ -f "$LAST_CHECK" ]]; then
    local last; last=$(cat "$LAST_CHECK" 2>/dev/null || echo 0)
    if (( now - last < 3600 )); then return 0; fi
  fi

  local prefs="${PREFS_PATH:-$DATA_DIR/preferences.json}"
  local warn_file="$DATA_DIR/cache/cred-expiry-warnings.json"
  if [[ ! -f "$prefs" ]]; then
    date +%s > "$LAST_CHECK"
    return 0
  fi

  python3 - "$prefs" "$warn_file" <<'PY' 2>/dev/null || true
import json, sys, os, datetime
prefs_path, warn_path = sys.argv[1], sys.argv[2]
WARN_DAYS = 7
MAX_KEY_AGE_DAYS = 180
try:
  prefs = json.load(open(prefs_path))
except Exception:
  sys.exit(0)
now = datetime.datetime.now(datetime.timezone.utc)
warnings = []
for key, val in prefs.items():
  if not isinstance(val, str) or not val:
    continue
  if key.endswith("_expires_at") and val != "never":
    try:
      expiry = datetime.datetime.fromisoformat(val.replace("Z", "+00:00"))
      days_left = (expiry - now).days
      if days_left <= WARN_DAYS:
        cred_name = key[:-len("_expires_at")].replace("_", " ")
        warnings.append(f"{cred_name}: expires in {days_left}d")
    except Exception:
      pass
  if key.endswith("_created_at"):
    try:
      created = datetime.datetime.fromisoformat(val.replace("Z", "+00:00"))
      age_days = (now - created).days
      if age_days >= MAX_KEY_AGE_DAYS:
        cred_name = key[:-len("_created_at")].replace("_", " ")
        warnings.append(f"{cred_name}: {age_days}d old (rotate recommended)")
    except Exception:
      pass
os.makedirs(os.path.dirname(warn_path), exist_ok=True)
if warnings:
  out = {"checked_at": now.isoformat(), "warnings": warnings}
  tmp = warn_path + ".tmp." + str(os.getpid())
  json.dump(out, open(tmp, "w"), indent=2)
  os.replace(tmp, warn_path)
else:
  if os.path.exists(warn_path):
    os.remove(warn_path)
PY

  # Dispatch notifications (dedup per credential-line per day)
  local notify_script="$SCRIPT_DIR/scripts/ops-notify.sh"
  local dedup_dir="$DATA_DIR/cache/.cred_notify_sent"
  mkdir -p "$dedup_dir" 2>/dev/null || true
  if [[ -f "$warn_file" ]] && [[ -f "$notify_script" ]]; then
    local today
    today=$(date -u +%Y-%m-%d)
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      local dedup_key
      dedup_key=$(printf '%s' "$line" | python3 -c "import sys,re;print(re.sub(r'[^a-zA-Z0-9_-]+','_',sys.stdin.read().strip())[:80])" 2>/dev/null || echo "unknown")
      local sent_marker="$dedup_dir/${today}_${dedup_key}"
      if [[ ! -f "$sent_marker" ]]; then
        bash "$notify_script" MEDIUM "ops-daemon: credential expiry" "$line" >/dev/null 2>&1 &
        touch "$sent_marker"
      fi
    done < <(python3 -c "
import json
try:
  d = json.load(open('$warn_file'))
  for w in d.get('warnings', []):
    print(w)
except Exception:
  pass
" 2>/dev/null)
  fi

  date +%s > "$LAST_CHECK"
}

# ── Daemon registration (cross-OS) ────────────────────────────────────────
# On macOS we load a launchd agent; on Linux a systemd --user unit + timer;
# on Windows a Task Scheduler (schtasks) entry. Each path is best-effort and
# returns a non-zero exit if the host service manager isn't reachable — the
# caller (setup.sh / user) can decide how to surface the warning.

# Resolve plugin-root-relative paths for daemon scripts (so the unit files
# embed absolute paths that still work when invoked by another user context).
#
# Prefer ops-daemon-launcher.sh when present: it resolves the highest-installed
# ops plugin version at run time, so service configs survive plugin upgrades.
# Keep a copy at OPS_PLUGIN_CACHE_ROOT (outside semver dirs) so baked paths
# are not removed when an old version directory is pruned from the cache.
if [[ -x "$SCRIPT_DIR/scripts/ops-daemon-launcher.sh" ]]; then
  mkdir -p "$OPS_PLUGIN_CACHE_ROOT"
  cp -f "$SCRIPT_DIR/scripts/ops-daemon-launcher.sh" "$OPS_DAEMON_LAUNCHER_STABLE"
  chmod +x "$OPS_DAEMON_LAUNCHER_STABLE"
  OPS_DAEMON_SCRIPT="$OPS_DAEMON_LAUNCHER_STABLE"
else
  OPS_DAEMON_SCRIPT="$SCRIPT_DIR/scripts/ops-daemon.sh"
fi
OPS_KEEPALIVE_SCRIPT="$SCRIPT_DIR/scripts/wacli-keepalive.sh"

install_daemon_launchd() {
  command -v launchctl >/dev/null 2>&1 || {
    echo "install_daemon_launchd: launchctl not found on PATH" >&2
    return 1
  }
  local agents_dir="$HOME/Library/LaunchAgents"
  mkdir -p "$agents_dir"

  local daemon_plist_src="$SCRIPT_DIR/scripts/com.claude-ops.daemon.plist"
  local daemon_plist_dst="$agents_dir/com.claude-ops.daemon.plist"

  local bash_path
  bash_path="$(command -v bash)"
  if [[ -z "$bash_path" ]]; then
    echo "install_daemon_launchd: bash not found on PATH" >&2
    return 1
  fi
  local plugin_root="$SCRIPT_DIR"
  if [[ -z "$plugin_root" ]] || [[ ! -d "$plugin_root/scripts" ]]; then
    echo "install_daemon_launchd: invalid plugin root: $plugin_root" >&2
    return 1
  fi

  _install_launchd_plist "$daemon_plist_src" "$daemon_plist_dst" \
    "$bash_path" "$plugin_root" "com.claude-ops.daemon"
  # wacli-keepalive decommissioned in v2.0.3 — WhatsApp now uses Baileys MCP.
}

# Install a single launchd plist: substitute placeholders, copy, bootstrap.
# Args: $1=src $2=dst $3=bash_path $4=plugin_root $5=label
_install_launchd_plist() {
  local src="$1" dst="$2" bash_path="$3" plugin_root="$4" label="$5"
  if [[ ! -f "$src" ]]; then
    log "INSTALL(launchd): source plist not found: $src"
    return 1
  fi

  # Only skip reinstall if BOTH the destination plist file exists AND a live
  # PID is registered. If the file is missing, always proceed with a full
  # install so the plist is (re)copied — a live PID from a previous session
  # running an old plist would otherwise cause us to silently skip and leave
  # the service unregistered on next reboot.
  local existing_pid=""
  if [[ -f "$dst" ]]; then
    # Parse `launchctl list` (no label): format is "PID\tExitStatus\tLabel".
    # The labeled form `launchctl list <label>` outputs '"PID" = 12345;' which
    # yields '=' as $2 — never the PID — so we avoid it entirely.
    existing_pid=$(launchctl list 2>/dev/null \
      | awk -v lbl="$label" '$3==lbl && $1!="-" {print $1; exit}' || true)
    if [[ -n "$existing_pid" ]] && kill -0 "$existing_pid" 2>/dev/null; then
      log "INSTALL(launchd): $label already installed at $dst and running (pid=$existing_pid) — skipping"
      return 0
    fi
  fi

  # Substitute placeholders
  sed \
    -e "s|__BASH_PATH__|$bash_path|g" \
    -e "s|__PLUGIN_ROOT__|$plugin_root|g" \
    -e "s|__DAEMON_SCRIPT_PATH__|$OPS_DAEMON_SCRIPT|g" \
    -e "s|__KEEPALIVE_SCRIPT_PATH__|$OPS_KEEPALIVE_SCRIPT|g" \
    -e "s|__LOG_DIR__|$LOG_DIR|g" \
    -e "s|__HOME__|$HOME|g" \
    "$src" > "$dst"

  # Bootstrap: prefer modern launchctl bootstrap, fallback to legacy load
  local uid
  uid=$(id -u)
  local gui_domain="gui/$uid"

  # Bootout first to clear stale registrations
  launchctl bootout "$gui_domain/$label" 2>/dev/null || true
  if launchctl bootstrap "$gui_domain" "$dst" 2>/dev/null; then
    log "INSTALL(launchd): bootstrapped $label into $gui_domain"
  else
    # Fallback: legacy load (macOS <10.10 or restricted environments)
    launchctl unload -w "$dst" 2>/dev/null || true
    launchctl load -w "$dst"
    log "INSTALL(launchd): loaded $label via legacy launchctl load"
  fi
}

uninstall_daemon_launchd() {
  command -v launchctl >/dev/null 2>&1 || {
    echo "uninstall_daemon_launchd: launchctl not found on PATH" >&2
    return 1
  }
  local agents_dir="$HOME/Library/LaunchAgents"
  local f
  for f in com.claude-ops.daemon.plist com.claude-ops.wacli-keepalive.plist; do
    if [[ -f "$agents_dir/$f" ]]; then
      launchctl unload -w "$agents_dir/$f" 2>/dev/null || true
      rm -f "$agents_dir/$f"
      log "UNINSTALL(launchd): removed $agents_dir/$f"
    fi
  done
}

install_daemon_systemd() {
  command -v systemctl >/dev/null 2>&1 || {
    echo "install_daemon_systemd: systemctl not found on PATH" >&2
    return 1
  }
  local unit_dir="$HOME/.config/systemd/user"
  mkdir -p "$unit_dir"

  # Main daemon: a oneshot service triggered by a 5-minute timer that runs
  # ops-daemon.sh in single-pass mode (--run-once). This mirrors the
  # ThrottleInterval/KeepAlive behavior of the launchd plist without holding
  # a persistent bash process in user-session memory between firings.
  cat > "$unit_dir/claude-ops.service" <<EOF
[Unit]
Description=claude-ops background brain (ops-daemon single pass)
After=default.target

[Service]
Type=oneshot
ExecStart=/usr/bin/env bash $OPS_DAEMON_SCRIPT --run-once
StandardOutput=append:$LOG_DIR/ops-daemon-stdout.log
StandardError=append:$LOG_DIR/ops-daemon-stderr.log
Environment=HOME=$HOME
EOF

  cat > "$unit_dir/claude-ops.timer" <<EOF
[Unit]
Description=Fire claude-ops ops-daemon every 5 minutes
After=default.target

[Timer]
OnBootSec=30s
OnUnitActiveSec=5min
AccuracySec=30s
Unit=claude-ops.service

[Install]
WantedBy=timers.target
EOF

  # wacli-keepalive was decommissioned in v2.0.3 — on Linux the WhatsApp stream
  # is owned by whatsapp-bridge.service (whatsmeow/Baileys MCP). Do NOT write or
  # enable claude-ops-wacli-keepalive.service here: it is masked on existing
  # installs, and re-enabling a masked unit spams the journal with
  # "Failed to enable unit ... is masked" on every daemon tick.

  systemctl --user daemon-reload
  systemctl --user enable --now claude-ops.timer
  log "INSTALL(systemd): enabled claude-ops.timer"
}

uninstall_daemon_systemd() {
  command -v systemctl >/dev/null 2>&1 || {
    echo "uninstall_daemon_systemd: systemctl not found on PATH" >&2
    return 1
  }
  local unit_dir="$HOME/.config/systemd/user"
  systemctl --user disable --now claude-ops.timer 2>/dev/null || true
  systemctl --user disable --now claude-ops.service 2>/dev/null || true
  systemctl --user disable --now claude-ops-wacli-keepalive.service 2>/dev/null || true
  rm -f "$unit_dir/claude-ops.service" \
        "$unit_dir/claude-ops.timer" \
        "$unit_dir/claude-ops-wacli-keepalive.service"
  systemctl --user daemon-reload 2>/dev/null || true
  log "UNINSTALL(systemd): removed claude-ops units"
}

install_daemon_schtasks() {
  # Windows best-effort: prefer bash.exe (Git Bash / WSL bash) since the daemon
  # is a bash script. If unavailable, fall back to pwsh wrapper. Users on real
  # WSL should prefer install_daemon_systemd from inside the WSL shell — it
  # gives proper timer semantics instead of Task Scheduler's 5-minute floor.
  local schtasks_bin
  if command -v schtasks >/dev/null 2>&1; then
    schtasks_bin="schtasks"
  elif command -v schtasks.exe >/dev/null 2>&1; then
    schtasks_bin="schtasks.exe"
  else
    echo "install_daemon_schtasks: schtasks not found on PATH" >&2
    return 1
  fi

  local run_cmd
  if command -v bash.exe >/dev/null 2>&1 || command -v bash >/dev/null 2>&1; then
    run_cmd="bash.exe $OPS_DAEMON_SCRIPT --run-once"
  else
    # pwsh wrapper fallback — expects the user to have bash reachable inside
    # the invoked shell (WSL default, Git Bash, etc.).
    run_cmd="pwsh.exe -NoProfile -File $SCRIPT_DIR/scripts/ops-daemon-wrapper.ps1"
  fi

  "$schtasks_bin" /Create /F /SC MINUTE /MO 5 \
    /TN "ClaudeOpsDaemon" \
    /TR "$run_cmd" \
    || { echo "install_daemon_schtasks: schtasks /Create failed" >&2; return 1; }

  local keepalive_cmd="bash.exe $OPS_KEEPALIVE_SCRIPT"
  "$schtasks_bin" /Create /F /SC MINUTE /MO 1 \
    /TN "ClaudeOpsWacliKeepalive" \
    /TR "$keepalive_cmd" \
    || true
  log "INSTALL(schtasks): registered ClaudeOpsDaemon + ClaudeOpsWacliKeepalive"
}

uninstall_daemon_schtasks() {
  local schtasks_bin
  if command -v schtasks >/dev/null 2>&1; then
    schtasks_bin="schtasks"
  elif command -v schtasks.exe >/dev/null 2>&1; then
    schtasks_bin="schtasks.exe"
  else
    echo "uninstall_daemon_schtasks: schtasks not found on PATH" >&2
    return 1
  fi
  "$schtasks_bin" /Delete /F /TN "ClaudeOpsDaemon" 2>/dev/null || true
  "$schtasks_bin" /Delete /F /TN "ClaudeOpsWacliKeepalive" 2>/dev/null || true
  log "UNINSTALL(schtasks): removed ClaudeOpsDaemon + ClaudeOpsWacliKeepalive"
}

# ── General self-healing supervisor for all com.claude-ops.* services ─────
# Enumerates expected services, checks each is installed + alive, auto-repairs.
# Called at daemon startup and periodically during the monitor loop.
ENSURE_SERVICES_LAST_RUN=0
ENSURE_SERVICES_INTERVAL="${ENSURE_SERVICES_INTERVAL:-300}"  # every 5 min

# Expected launchd agents (macOS) / systemd units (Linux).
# Format: "label|plist_src_basename|description"
#
# IMPORTANT: do NOT include com.claude-ops.daemon here. The daemon must not
# monitor itself — launchd's KeepAlive=true already auto-restarts on crash.
# Self-monitoring causes the ENSURE loop to read its own stale launchctl
# exit=1 status during early init, call `launchctl kickstart` on itself,
# receive SIGTERM, and respawn every ~30s in a silent crash loop (no
# stderr/stdout, just rapid START log entries).
#
# wacli-keepalive was decommissioned in v2.0.3 — WhatsApp ops moved to the
# Baileys bridge (com.${USER}.whatsapp-bridge) and mcp__whatsapp__* tools.
# Including it caused noisy "cannot repair — missing bash or source plist"
# entries every monitor loop because its plist no longer ships in the package.
EXPECTED_SERVICES=()

ensure_all_services() {
  local now
  now=$(date +%s)
  # Throttle: skip if ran recently (unless force=1 passed)
  if [[ "${1:-}" != "force" ]] && (( now - ENSURE_SERVICES_LAST_RUN < ENSURE_SERVICES_INTERVAL )); then
    return 0
  fi
  ENSURE_SERVICES_LAST_RUN=$now

  local os
  os="$(ops_os 2>/dev/null || uname -s)"

  case "$os" in
    macos|Darwin*)  _ensure_all_services_launchd ;;
    debian|fedora|arch|suse|alpine|linux|wsl|Linux*)  _ensure_all_services_systemd ;;
    *)  return 0 ;;  # Windows/unsupported — skip
  esac
}

_ensure_all_services_launchd() {
  command -v launchctl >/dev/null 2>&1 || return 0
  local agents_dir="$HOME/Library/LaunchAgents"
  local entry label plist_base desc
  local repaired=0

  for entry in "${EXPECTED_SERVICES[@]}"; do
    IFS='|' read -r label plist_base desc <<< "$entry"
    local plist_dst="$agents_dir/$plist_base"
    local plist_src="$SCRIPT_DIR/scripts/$plist_base"

    # 1. Check if plist is installed
    if [[ ! -f "$plist_dst" ]]; then
      log "ENSURE: $label plist missing from $agents_dir — installing"
      _repair_launchd_service "$label" "$plist_src" "$plist_dst"
      (( repaired++ )) || true
      continue
    fi

    # 2. Check if service is registered and has a live PID
    local pid_str
    pid_str=$(launchctl list 2>/dev/null | awk -v lbl="$label" '$3==lbl {print $1}' || true)

    if [[ -z "$pid_str" ]]; then
      # Not registered at all — bootstrap it
      log "ENSURE: $label not registered in launchctl — bootstrapping"
      _repair_launchd_service "$label" "$plist_src" "$plist_dst"
      (( repaired++ )) || true
      continue
    fi

    if [[ "$pid_str" == "-" ]]; then
      # Registered but no PID — crashed or not started
      local exit_status
      exit_status=$(launchctl list 2>/dev/null | awk -v lbl="$label" '$3==lbl {print $2}' || true)
      if [[ "$exit_status" != "0" ]] && [[ -n "$exit_status" ]] && [[ "$exit_status" != "-" ]]; then
        log "ENSURE: $label crashed (exit=$exit_status) — kickstarting"
        launchctl kickstart "gui/$(id -u)/$label" 2>/dev/null || {
          # Fallback: full reinstall
          _repair_launchd_service "$label" "$plist_src" "$plist_dst"
        }
        (( repaired++ )) || true
      fi
      continue
    fi

    # 3. Has a PID — verify it's actually alive
    if ! kill -0 "$pid_str" 2>/dev/null; then
      log "ENSURE: $label has stale PID $pid_str — kickstarting"
      launchctl kickstart -k "gui/$(id -u)/$label" 2>/dev/null || {
        _repair_launchd_service "$label" "$plist_src" "$plist_dst"
      }
      (( repaired++ )) || true
    fi
  done

  if [[ $repaired -gt 0 ]]; then
    log "ENSURE: repaired $repaired service(s)"
  fi
}

_repair_launchd_service() {
  local label="$1" plist_src="$2" plist_dst="$3"
  local bash_path
  bash_path="$(command -v bash)"
  local plugin_root="$SCRIPT_DIR"
  if [[ -z "$bash_path" ]] || [[ ! -f "$plist_src" ]]; then
    log "ENSURE: cannot repair $label — missing bash or source plist"
    return 1
  fi
  _install_launchd_plist "$plist_src" "$plist_dst" "$bash_path" "$plugin_root" "$label"
}

_ensure_all_services_systemd() {
  command -v systemctl >/dev/null 2>&1 || return 0
  local repaired=0

  # wacli-keepalive intentionally omitted — decommissioned (see install_daemon_systemd).

  # Containers and SSH sessions without lingering have systemctl but no user
  # manager. Every --user call fails there, which under `set -e` killed the daemon.
  if ! systemctl --user show-environment &>/dev/null; then
    log "ENSURE: no systemd user manager reachable — skipping timer check"
    return 0
  fi

  # Check timer
  if ! systemctl --user is-active claude-ops.timer &>/dev/null; then
    log "ENSURE: claude-ops.timer not active — restarting"
    systemctl --user restart claude-ops.timer 2>/dev/null || {
      install_daemon_systemd
    }
    (( repaired++ )) || true
  fi

  if [[ $repaired -gt 0 ]]; then
    log "ENSURE: repaired $repaired systemd service(s)"
  fi
}

install_daemon() {
  local os
  os="$(ops_os 2>/dev/null || uname -s)"
  case "$os" in
    macos|Darwin*)                                        install_daemon_launchd ;;
    debian|fedora|arch|suse|alpine|linux|wsl|Linux*)      install_daemon_systemd ;;
    windows|MINGW*|MSYS*|CYGWIN*)                         install_daemon_schtasks ;;
    *) echo "install_daemon: unsupported OS '$os' for daemon registration" >&2; return 1 ;;
  esac
}

uninstall_daemon() {
  local os
  os="$(ops_os 2>/dev/null || uname -s)"
  case "$os" in
    macos|Darwin*)                                        uninstall_daemon_launchd ;;
    debian|fedora|arch|suse|alpine|linux|wsl|Linux*)      uninstall_daemon_systemd ;;
    windows|MINGW*|MSYS*|CYGWIN*)                         uninstall_daemon_schtasks ;;
    *) echo "uninstall_daemon: unsupported OS '$os' for daemon registration" >&2; return 1 ;;
  esac
}

# ── Graceful shutdown ─────────────────────────────────────────────────────
cleanup() {
  log "SHUTDOWN: SIGTERM received — stopping all services"
  local name
  for name in "${!SERVICE_PIDS[@]}"; do
    stop_service "$name"
  done
  rm -f "$TMP_GOG_EMAIL_ERR" "$TMP_GOG_CAL_ERR"
  write_daemon_health
  log "SHUTDOWN: all services stopped — exiting"
  exit 0
}

trap cleanup SIGTERM SIGINT

# ── CLI dispatch ──────────────────────────────────────────────────────────
# Flags are positional and mutually exclusive-ish. When none are given we
# fall through to the classic "enter monitor loop" behavior so the existing
# launchd plist (which invokes `bash ops-daemon.sh` with no arguments) keeps
# working unchanged.
OPS_RUN_ONCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --os)
      # Print the detected OS bucket (for setup scripts & debugging).
      ops_os 2>/dev/null || uname -s
      exit 0
      ;;
    --install)
      install_daemon
      exit $?
      ;;
    --uninstall)
      uninstall_daemon
      exit $?
      ;;
    --run-once)
      # Single-pass execution: for systemd timer / schtasks invocations that
      # fire the daemon periodically instead of keeping it resident.
      OPS_RUN_ONCE=1
      shift
      ;;
    -h|--help)
      cat <<EOF
Usage: $(basename "$0") [--os|--install|--uninstall|--run-once]
  (no args)    Start the resident daemon monitor loop (launchd-compatible).
  --os         Print the detected OS bucket and exit.
  --install    Register the daemon with the host service manager
               (launchd on macOS, systemd --user on Linux, schtasks on Windows).
  --uninstall  Remove the host service manager registration.
  --run-once   Run one intelligence + health pass and exit (for timer-based hosts).
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $1 (try --help)" >&2
      exit 2
      ;;
  esac
done

# ── Main ──────────────────────────────────────────────────────────────────
log "START: ops-daemon pid=$$ starting (run_once=$OPS_RUN_ONCE)"
rotate_log

# Ensure all com.claude-ops.* services are installed and healthy at startup
ensure_all_services "force"

if ! load_services_config; then
  log "FATAL: no services config — writing empty health and sleeping"
  builtin printf '%s\n' "{\"timestamp\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\", \"pid\": $$, \"uptime_seconds\": 0, \"services\": {}, \"action_needed\": null}" >"$HEALTH_FILE"
  # In --run-once mode we exit after writing the health file; otherwise
  # sleep forever until SIGTERM (launchd/systemd simple-mode keeps us alive).
  if [[ $OPS_RUN_ONCE -eq 1 ]]; then exit 0; fi
  while true; do sleep 30; done
fi

# Initialize + start all enabled services
while IFS= read -r svc; do
  SERVICE_RESTARTS["$svc"]=0
  SERVICE_STATUS["$svc"]="starting"
  SERVICE_LAST_HEALTH["$svc"]="unknown"

  local_cron=$(get_service_field "$svc" "cron")
  if [[ -n "$local_cron" ]]; then
    SERVICE_STATUS["$svc"]="scheduled"
    SERVICE_NEXT_RUN["$svc"]=$(calc_next_run "$local_cron")
    log "INIT: $svc is cron-scheduled (${local_cron})"
  else
    start_service "$svc"
  fi
done < <(get_enabled_services)

write_daemon_health
log "LOOP: entering monitor loop (30s interval)"

# ── Monitor loop ──────────────────────────────────────────────────────────
while true; do
  rotate_log
  ACTION_NEEDED="null"

  while IFS= read -r svc; do
    local_cron=$(get_service_field "$svc" "cron")

    if [[ -n "$local_cron" ]]; then
      # Cron service: check if it's time to run
      local_next="${SERVICE_NEXT_RUN[$svc]:-0}"
      if [[ $(date +%s) -ge $local_next ]]; then
        run_cron_service "$svc"
      fi
    else
      # Persistent service: check health + restart if needed
      # For wacli-sync delegated to launchd, re-check ownership each loop.
      # If launchd stopped unexpectedly, the daemon can take over.
      if [[ "$svc" == "wacli-sync" ]] && [[ "${SERVICE_STATUS[$svc]:-}" == "delegated" ]]; then
        if _wacli_owned_by_launchd; then
          # Still owned by launchd — just read the health file passively
          check_health "$svc" || true
          SERVICE_STATUS["$svc"]="delegated"
        else
          log "MONITOR: $svc — launchd keepalive no longer running, daemon taking ownership"
          SERVICE_STATUS["$svc"]="dead"
          start_service "$svc"
        fi
      elif ! check_health "$svc"; then
        local_status="${SERVICE_STATUS[$svc]}"
        if [[ "$local_status" != "needs_reauth" ]] && [[ "$local_status" != "max_restarts_exceeded" ]]; then
          restart_service "$svc"
        fi
      fi
    fi
  done < <(get_enabled_services)

  # ── Service self-healing pass ────────────────────────────────────────────
  ensure_all_services              # Every 5 min: verify all launchd/systemd services

  # ── Intelligence pass (smart brain) ──────────────────────────────────────
  # Parallel warm — all prefetch fns run concurrently via _run_parallel_warm
  # (Phase 16). detect_urgent_messages + trigger_smart_memory_extraction keep
  # their own internal throttles and run inline (not warm-parallel).
  _run_parallel_warm               # prefetch_briefing_cache + prefetch_calendar
                                   # + prefetch_project_health + build_contact_activity_index
                                   # + prefetch_marketing_cache (all parallel)
  detect_urgent_messages           # Every 5 min: keyword scan for time-sensitive msgs
  trigger_smart_memory_extraction  # Every 10 min: haiku extraction if new msgs arrived

  # ── Phase 16: infrastructure hardening ───────────────────────────────────
  check_rate_limits                # Every 5 min: reset rollover windows + warnings
  check_credential_expiry          # Hourly: offline check of *_expires_at / *_created_at
  check_self_upgrade               # Every 5 min: auto-upgrade plist on version drift

  write_daemon_health

  # In --run-once mode we return after a single intelligence + health pass
  # so timer-driven hosts (systemd .timer, Task Scheduler) don't accumulate
  # overlapping long-lived daemon processes.
  if [[ $OPS_RUN_ONCE -eq 1 ]]; then
    # The process ends here, so an extraction it started would lose its result.
    if [[ -n "$MEM_RUN_PID" ]]; then
      collect_early_memory_run 1
      write_daemon_health
    fi
    log "RUN-ONCE: single pass complete — exiting"
    exit 0
  fi

  sleep 30
done
