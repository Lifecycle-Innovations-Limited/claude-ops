#!/usr/bin/env bash
# ops-rules-context.sh: duplicate calls give identical output; a wrong event is rejected before any output.
set -euo pipefail
H="$(cd "$(dirname "$0")/.." && pwd)/hooks/ops-rules-context.sh"
fail=0; ok(){ echo "  PASS: $1"; }; bad(){ echo "  FAIL: $1"; fail=1; }
a=$(bash "$H" SubagentStart); b=$(bash "$H" SubagentStart)
[[ "$a" == "$b" ]] && ok "duplicate call, identical output" || bad "duplicate differs"
[[ "$(jq -r .hookSpecificOutput.hookEventName <<<"$a")" == SubagentStart ]] && ok "event name echoed for a valid event" || bad "event name"
[[ "$(bash "$H" | jq -r .hookSpecificOutput.hookEventName)" == SessionStart ]] && ok "default is SessionStart" || bad "default"
set +e; out=$(bash "$H" NotAnEvent 2>/dev/null); rc=$?; set -e
[[ $rc -eq 64 && -z "$out" ]] && ok "wrong event rejected with no output" || bad "wrong event rc=$rc out=$out"
set +e; out=$(bash "$H" "" 2>/dev/null); rc=$?; set -e
[[ $rc -eq 64 && -z "$out" ]] && ok "empty event rejected with no output" || bad "empty event rc=$rc out=$out"
exit $fail
