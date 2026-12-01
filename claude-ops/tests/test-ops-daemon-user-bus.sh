#!/usr/bin/env bash
# test-ops-daemon-user-bus.sh — the daemon's self-healing pass must survive a
# Linux host with systemctl but no reachable systemd user manager.
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON="$PLUGIN_ROOT/scripts/ops-daemon.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fn=$(awk '/^_ensure_all_services_systemd\(\) \{/ {on=1} on {print} on && /^}/ {exit}' "$DAEMON")

# $1 = exit code of `systemctl --user show-environment`. Every other call fails,
# as for an inactive timer that cannot be restarted.
run_pass() {
  : > "$TMP/calls"
  BUS_RC="$1" CALLS="$TMP/calls" FN="$fn" bash -c '
    set -euo pipefail
    eval "$FN"
    systemctl() { if [[ "$2" == show-environment ]]; then return "$BUS_RC"; fi; return 1; }
    log() { :; }
    install_daemon_systemd() { echo install >> "$CALLS"; }
    _ensure_all_services_systemd
    echo survived >> "$CALLS"
  '
}

run_pass 1
[[ "$(cat "$TMP/calls")" == survived ]] || { echo "  FAIL: no user bus: $(cat "$TMP/calls")"; exit 1; }
echo "  PASS: no user bus skips the timer check"

run_pass 0
[[ "$(tr '\n' ' ' < "$TMP/calls")" == "install survived " ]] || { echo "  FAIL: with bus: $(cat "$TMP/calls")"; exit 1; }
echo "  PASS: with a user bus a dead timer is still repaired"
