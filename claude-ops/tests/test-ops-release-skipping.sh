#!/usr/bin/env bash
# A skipped check (bucket "skipping") must not stop ops-release from merging.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REL="$ROOT/bin/ops-release"
fail=0
ok() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }
n=$(grep -c 'all(.\[\]; .bucket == "pass" or .bucket == "skipping")' "$REL")
[[ "$n" == 2 ]] && ok "both CI gates accept skipping" || bad "expected 2 gates accepting skipping, found $n"
expr='length > 0 and all(.[]; .bucket == "pass" or .bucket == "skipping")'
[[ "$(jq -n "[{bucket:\"pass\"},{bucket:\"skipping\"}] | $expr")" == true ]] && ok "pass+skipping finishes" || bad "pass+skipping"
[[ "$(jq -n "[{bucket:\"pass\"},{bucket:\"pending\"}] | $expr")" == false ]] && ok "pending still waits" || bad "pending"
[[ "$(jq -n "[{bucket:\"pass\"},{bucket:\"fail\"}] | $expr")" == false ]] && ok "fail still blocks" || bad "fail"
exit $fail
