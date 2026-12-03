#!/usr/bin/env bash
# test-ops-revenue-baseline.sh — bin/ops-revenue-baseline reads revenue minus
# agent cost from a project baseline file without ever turning a private,
# UNKNOWN or unavailable input into a number.
#
# Fixtures are invented and written to a temp checkout. Expected values are
# worked out by hand in the comments next to each case.
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$PLUGIN_ROOT/bin/ops-revenue-baseline"

pass=0; fail=0
ok()  { echo "  PASS: $1"; pass=$((pass+1)); }
err() { echo "  FAIL: $1 — $2"; fail=$((fail+1)); }

echo "Testing $BIN"
echo ""

[ -x "$BIN" ] && ok "script exists and is executable" || { err "script missing" "$BIN"; exit 1; }

ROOT="$(mktemp -d -t ops-rev-baseline.XXXXXX)"
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/.planning/evidence"

# fixture <project> <revenue-cell> <cost-cell>...  (one reading per cost cell, in read order)
fixture() {
  local proj="$1" rev="$2"; shift 2
  local f="$ROOT/.planning/evidence/BASELINE-${proj}.md" day=1 c
  {
    echo "# Cost and decision baseline: ${proj}"
    echo ""
    echo "## Agent cost per period"
    echo ""
    echo "| Read (UTC)       | Coverage | Agent cost | Requests | Runtime |"
    echo "| ---------------- | -------- | ---------- | -------- | ------- |"
    for c in "$@"; do
      echo "| 2030-01-0${day} 09:00 | cohort   | ${c} | UNKNOWN | UNKNOWN |"
      day=$((day+1))
    done
    echo ""
    echo "## Not covered"
    echo ""
    echo "| Field               | Value   |"
    echo "| ------------------- | ------- |"
    echo "| Contribution margin | 999     |"
    echo "| Revenue             | ${rev} |"
    echo "| First euro          | UNKNOWN |"
  } >"$f"
}

run() { "$BIN" "$1" "$ROOT"; }

# expect <label> <project> <jq-filter> <expected>
expect() {
  local got
  got="$(run "$2" | jq -r "$3")"
  if [ "$got" = "$4" ]; then ok "$1"; else err "$1" "expected '$4', got '$got'"; fi
}

# ── Known amounts, including zero on both sides ──────────────────────────────
fixture zero-both 0 0
expect "0 revenue - 0 cost = 0 (zero is a number)" zero-both \
  '[.revenue.status, .cost.status, .net.status, .net.value] | join(" ")' "known known known 0"

fixture zero-rev 0 12.5
expect "0 revenue - 12.5 cost = -12.5" zero-rev '.net.value' "-12.5"

fixture zero-cost 40.25 0
expect "40.25 revenue - 0 cost = 40.25" zero-cost '.net.value' "40.25"

# Asymmetric: revenue 100.5, two readings 10 then 37.125. Latest cumulative cost
# is 37.125, so net = 100.500 - 37.125 = 63.375. A swapped subtraction gives
# -63.375; using the first reading gives 90.5.
fixture asym 100.5 10 37.125
expect "net = revenue - latest cost (100.5 - 37.125 = 63.375)" asym '.net.value' "63.375"
expect "cost is the latest reading" asym '[.cost.value, .cost.read] | join(" @ ")' "37.125 @ 2030-01-02 09:00"
expect "revenue is the Revenue row, not another row" asym '.revenue.value' "100.5"

# ── Private marker never becomes a number ────────────────────────────────────
fixture priv-cost 50 "Measured privately (restricted record)"
expect "private cost -> cost PRIVATE, no value" priv-cost \
  '[.cost.status, .cost.display, (.cost.value | tostring)] | join(" ")' "private PRIVATE null"
expect "private cost -> net UNKNOWN, no value" priv-cost \
  '[.net.status, .net.display, (.net.value | tostring)] | join(" ")' "unknown UNKNOWN null"

fixture priv-rev "Measured privately (restricted record)" 20
expect "private revenue -> net UNKNOWN" priv-rev \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "PRIVATE UNKNOWN null"

# ── UNKNOWN on either side propagates ────────────────────────────────────────
fixture unk-rev UNKNOWN 20
expect "UNKNOWN revenue -> net UNKNOWN" unk-rev \
  '[.revenue.display, .cost.value, .net.display, (.net.value | tostring)] | join(" ")' "UNKNOWN 20 UNKNOWN null"

fixture unk-cost 50 UNKNOWN
expect "UNKNOWN cost -> net UNKNOWN" unk-cost \
  '[.revenue.value, .cost.display, .net.display, (.net.value | tostring)] | join(" ")' "50 UNKNOWN UNKNOWN null"

# ── Missing file ─────────────────────────────────────────────────────────────
expect "missing file -> both UNAVAILABLE, net UNKNOWN" no-such-project \
  '[.revenue.display, .cost.display, .net.display, (.net.value | tostring)] | join(" ")' \
  "UNAVAILABLE UNAVAILABLE UNKNOWN null"
expect "missing file -> reason says not found" no-such-project '.revenue.reason' "baseline file not found"

# ── Malformed tables and values ──────────────────────────────────────────────
# Cost row with an extra cell; revenue still readable.
fixture bad-row 50 "30 | extra"
expect "cost row with wrong cell count -> cost UNAVAILABLE, net UNKNOWN" bad-row \
  '[.revenue.value, .cost.display, .net.display] | join(" ")' "50 UNAVAILABLE UNKNOWN"

# Cost table without a separator row.
fixture no-sep 50 30
sed -i.bak '/^| ---------------- |/d' "$ROOT/.planning/evidence/BASELINE-no-sep.md"
expect "table without separator row -> cost UNAVAILABLE" no-sep '.cost.display' "UNAVAILABLE"

# A value in none of the three forms is not parsed into a number.
fixture bad-value "about 5" 30
expect "free-text revenue -> revenue UNAVAILABLE, net UNKNOWN" bad-value \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# Not covered section without a Revenue row.
fixture no-rev 50 30
sed -i.bak '/^| Revenue /d' "$ROOT/.planning/evidence/BASELINE-no-rev.md"
expect "no Revenue row -> revenue UNAVAILABLE" no-rev \
  '[.revenue.display, .revenue.reason, .net.display] | join(" / ")' "UNAVAILABLE / no Revenue row / UNKNOWN"

# ── Arguments ────────────────────────────────────────────────────────────────
rc=0; "$BIN" "../escape" "$ROOT" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] && ok "path-like project name rejected (exit 64)" || err "bad name" "rc=$rc"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
