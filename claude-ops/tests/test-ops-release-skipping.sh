#!/usr/bin/env bash
# A skipped optional check must not stall ops-release; a skipped required check still blocks.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
ok() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }
line=$(grep -m1 'all_finished="\$(jq' "$ROOT/bin/ops-release")
run() { # $1 = checks json -> prints all_finished
  bash -c "required_checks='[\"req\"]'; checks_json='$1'; $line; echo \$all_finished"
}
[[ "$(run '[{"name":"req","bucket":"pass"},{"name":"claude","bucket":"skipping"}]')" == true ]] && ok "optional skipped check finishes" || bad "optional skipping"
[[ "$(run '[{"name":"req","bucket":"skipping"}]')" == false ]] && ok "required skipped check blocks" || bad "required skipping"
[[ "$(run '[{"name":"req","bucket":"pass"},{"name":"x","bucket":"pending"}]')" == false ]] && ok "pending still waits" || bad "pending"
[[ "$(run '[{"name":"req","bucket":"pass"},{"name":"x","bucket":"fail"}]')" == false ]] && ok "fail still blocks" || bad "fail"
exit $fail
