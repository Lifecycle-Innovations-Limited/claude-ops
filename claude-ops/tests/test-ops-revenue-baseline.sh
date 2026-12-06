#!/usr/bin/env bash
# test-ops-revenue-baseline.sh — bin/ops-revenue-baseline reads revenue minus
# agent cost from a project baseline file without ever turning a private,
# UNKNOWN or unavailable input into a number.
#
# The reader parses the file with the plugin's Markdown parser packages, so this
# suite needs `npm ci` in the plugin directory. Without them every value would
# be unavailable, and the first known-amount case fails.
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

scope() {
  printf '\n## Reporting scope\n\n| Metric | Project | Start (UTC) | End (UTC) | Currency |\n| --- | --- | --- | --- | --- |\n'
  printf '| Revenue | %s | 2030-01-01 | 2030-02-01 | USD |\n' "$1"
  printf '| Agent cost | %s | 2030-01-01 | 2030-02-01 | USD |\n\n' "$1"
}

# fixture <project> <revenue-cell> <cost-cell>...  (one reading per cost cell, in read order)
fixture() {
  local proj="$1" rev="$2"; shift 2
  local f="$ROOT/.planning/evidence/BASELINE-${proj}.md" day=1 c
  {
    echo "# Cost and decision baseline: ${proj}"
    scope "$proj"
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
for change in 's/2030-02-01/2030-03-01/' 's/USD/EUR/' 's/asym/other/'; do
  sed -i.bak "/^| Agent cost | asym /$change" "$ROOT/.planning/evidence/BASELINE-asym.md"
  expect "mismatched scope $change" asym '.net.display' UNKNOWN
  mv "$ROOT/.planning/evidence/BASELINE-asym.md.bak" "$ROOT/.planning/evidence/BASELINE-asym.md"
done
sed -i.bak '/^## Reporting scope/,/^## Agent cost per period/{ /^## Agent cost per period/!d; }' "$ROOT/.planning/evidence/BASELINE-asym.md"
expect 'unscoped numeric amounts' asym '.net.display' UNKNOWN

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

# ── Hostile or ambiguous tables never yield a guessed number ─────────────────
# raw <project>: prepend matching scope, preserving the supplied test markup.
raw() { { scope "$1"; cat; } >"$ROOT/.planning/evidence/BASELINE-$1.md"; }
# doc <project> <revenue-section-body> <cost-section-body>
doc() {
  printf '## Not covered\n\n%s\n\n## Agent cost per period\n\n%s\n' "$2" "$3" | raw "$1"
}
REV8='| Field | Value |
| :--- | ---: |
| Revenue | 08 |'
COST750='| Read (UTC) | Coverage | Agent cost |
| --- | :---: | ---: |
| 2030-01-01 | sample | 007.50 |'

# Control with leading zeros and alignment colons: 8 - 7.50 = 0.50.
doc lead0 "$REV8" "$COST750"
expect "leading zeros: 08 - 007.50 = 0.50" lead0 '.net.value' "0.50"

# A tab inside a cell must not shift columns: cost stays private, net UNKNOWN.
doc tab-cell "$REV8" "$(printf '| Read (UTC) | Coverage | Agent cost |\n| --- | --- | --- |\n| 2030-01-01 | notes\t13 | Measured privately (restricted record) |')"
expect "tab in a cell does not turn private cost into a number" tab-cell \
  '[.cost.display, (.cost.value | tostring), .net.display, (.net.value | tostring)] | join(" ")' \
  "PRIVATE null UNKNOWN null"

# An escaped pipe is part of its cell: 8 - 7.50 = 0.50.
doc esc-pipe "$REV8" '| Read (UTC) | Coverage | Agent cost |
| --- | --- | --- |
| 2030-01-01 | left\|right | 007.50 |'
expect "escaped pipe stays inside its cell" esc-pipe '[.cost.value, .net.value] | join(" ")' "007.50 0.50"

# A last row without a leading pipe is still the latest reading (UNKNOWN).
doc bare-row "$REV8" "$COST750"'
2030-01-02 | all | UNKNOWN |'
expect "last row without outer pipe is the latest reading" bare-row \
  '[.cost.display, .cost.read, .net.display, (.net.value | tostring)] | join(" ")' \
  "UNKNOWN 2030-01-02 UNKNOWN null"

# A separator row with invalid cells is not a table.
doc bad-sep '| Field | Value |
| : | - : - |
| Revenue | 08 |' "$COST750"
expect "invalid separator row -> revenue UNAVAILABLE, net UNKNOWN" bad-sep \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# Two Agent cost columns: which one is meant is a guess.
doc dup-col "$REV8" '| Read (UTC) | Agent cost | Agent cost |
| --- | --- | --- |
| 2030-01-01 | 29 | UNKNOWN |'
expect "repeated Agent cost column -> cost UNAVAILABLE, net UNKNOWN" dup-col \
  '[.cost.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# A second Revenue row with an empty value still counts as a second row.
doc dup-rev-blank '| Field | Value |
| --- | --- |
| Revenue | 08 |
| Revenue |   |' "$COST750"
expect "blank duplicate Revenue row -> revenue UNAVAILABLE" dup-rev-blank \
  '[.revenue.display, .revenue.reason, .net.display] | join(" / ")' \
  "UNAVAILABLE / more than one Revenue row / UNKNOWN"

# A second table under the heading conflicts with the first.
doc two-tables "$REV8"'

| Field | Value |
| --- | --- |
| Revenue | UNKNOWN |' "$COST750"
expect "second table under the heading -> revenue UNAVAILABLE" two-tables \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# The heading appearing twice conflicts as well.
printf '## Not covered\n\n%s\n\n## Not covered\n\n| Field | Value |\n| --- | --- |\n| Revenue | UNKNOWN |\n\n## Agent cost per period\n\n%s\n' \
  "$REV8" "$COST750" | raw two-headings
expect "repeated heading -> revenue UNAVAILABLE" two-headings \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# ── Only rendered Markdown counts ────────────────────────────────────────────
# The Not covered section exists only inside an HTML comment: no revenue stated.
printf '<!--\n## Not covered\n%s\n\n-->\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw in-comment
expect "section inside an HTML comment is not read" in-comment \
  '[.revenue.display, .cost.value, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE 007.50 UNKNOWN null"

# The same inside a fenced code block.
printf '```markdown\n## Not covered\n%s\n\n```\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw in-fence
expect "section inside a code fence is not read" in-fence \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# A real heading whose table is an indented code sample.
printf '## Not covered\n\n    | Field | Value |\n    | :--- | ---: |\n    | Revenue | 08 |\n\n## Agent cost per period\n%s\n' "$COST750" | raw indented
expect "indented code under the heading is not a table" indented \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# The heading repeated with different spacing is still a repeat.
printf '## Not covered\n%s\n\n##  Not covered\n\n| Field | Value |\n| --- | --- |\n| Revenue | UNKNOWN |\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw respaced-heading
expect "heading repeated with extra spaces -> revenue UNAVAILABLE" respaced-heading \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# Prose that merely contains a pipe is not a table: 8 - 7.50 = 0.50 each time.
printf '## Not covered\nStatuses are known | unknown.\n\n%s\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw prose-before
expect "prose with a pipe before the table keeps the result" prose-before '.net.value' "0.50"
printf '## Not covered\n%s\n\nSee `known | unknown`.\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw prose-after
expect "prose with a pipe after the table keeps the result" prose-after '.net.value' "0.50"
printf '## Not covered\n%s\n- Note: invented readings.\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw list-after
expect "a list directly after the table ends it" list-after '.net.value' "0.50"

# A comment between table rows could hide the latest reading: cost is not guessed.
doc comment-row "$REV8" '| Read (UTC) | Agent cost |
| --- | --- |
| 2030-01-01 | 5 |
<!-- | 2030-01-02 | UNKNOWN | -->
| 2030-01-03 | 7 |'
expect "comment inside the cost table -> cost UNAVAILABLE, net UNKNOWN" comment-row \
  '[.cost.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# ── Strict subset: what cannot be modelled exactly is unavailable ────────────
# The only Not covered section sits inside a <pre> block: no revenue is stated.
printf '<pre>\n## Not covered\n%s\n</pre>\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw in-pre
expect "section inside a <pre> block -> no number" in-pre \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# The same inside a code fence nested in a list item.
printf -- '- Example:\n\n  ```markdown\n  ## Not covered\n  | Field | Value |\n  | --- | --- |\n  | Revenue | 08 |\n  ```\n\n## Agent cost per period\n%s\n' "$COST750" | raw fence-in-list
expect "section inside a fence nested in a list -> no number" fence-in-list \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# A heading nested in a block quote is not interpreted either.
printf '> ## Not covered\n> | Field | Value |\n> | --- | --- |\n> | Revenue | 08 |\n\n## Agent cost per period\n%s\n' "$COST750" | raw in-quote
expect "section inside a block quote -> no number" in-quote \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# A second Revenue row written as **Revenue** renders as Revenue: two rows.
doc bold-dup '| Field | Value |
| --- | --- |
| Revenue | 08 |
| **Revenue** | Measured privately (restricted record) |' "$COST750"
expect "bold duplicate Revenue row -> revenue UNAVAILABLE" bold-dup \
  '[.revenue.display, .revenue.reason, .net.display] | join(" / ")' \
  "UNAVAILABLE / more than one Revenue row / UNKNOWN"
doc case-dup '| Field | Value |
| --- | --- |
| Revenue | 08 |
| revenue | UNKNOWN |' "$COST750"
expect "duplicate Revenue row in another case -> revenue UNAVAILABLE" case-dup \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"
# A label written with an entity could render as Revenue: it is not interpreted.
doc entity-dup '| Field | Value |
| --- | --- |
| Revenue | 08 |
| &#82;evenue | UNKNOWN |' "$COST750"
expect "label with an entity -> revenue UNAVAILABLE" entity-dup \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"
# A single Revenue row written in bold is still the Revenue row: 8 - 7.50 = 0.50.
doc bold-only '| Field | Value |
| --- | --- |
| **Revenue** | 08 |' "$COST750"
expect "a bold Revenue label is the Revenue row" bold-only '.net.value' "0.50"

# A comment opened inside a list item hides what follows when rendered.
printf '## Not covered\n- <!--\n\n%s\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw comment-in-list
expect "comment opened inside a list item -> no number" comment-in-list \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# An indented line between rows ends the rendered table at the first row, so
# the later row is not the latest reading.
doc indent-mid "$REV8" "$(printf '| Read (UTC) | Agent cost |\n| --- | --- |\n| 2030-01-01 | 5 |\n\tnote | 5\n| 2030-01-02 | 007.50 |')"
expect "indented line between cost rows -> cost UNAVAILABLE" indent-mid \
  '[.cost.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# A table header that continues a list item may render inside the list.
printf '## Not covered\n%s\n\n## Agent cost per period\n\n- note\n%s\n' "$REV8" "$COST750" | raw header-in-list
expect "table header continuing a list item -> cost UNAVAILABLE" header-in-list \
  '[.cost.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# Unrelated prose and block endings do not change a known result (0.50).
printf 'Write `<!--` to open a comment.\n\n## Not covered\n%s\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw inline-comment-text
expect "inline code holding a comment opener keeps the result" inline-comment-text '.net.value' "0.50"
printf '## Not covered\n%s\n- Statuses are known | unknown.\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw list-pipe-after
expect "a list item with a pipe directly after the table ends it" list-pipe-after '.net.value' "0.50"
printf '## Not covered\n%s\n> known | unknown\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw quote-pipe-after
expect "a block quote with a pipe directly after the table ends it" quote-pipe-after '.net.value' "0.50"
printf '## Not covered\n%s\n***\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw rule-after
expect "a thematic break directly after the table ends it" rule-after '.net.value' "0.50"

# ── Inputs where the rendered file states a different amount ─────────────────
# Ten digits and a dot are not a list marker, so this line renders as the last
# cost row. The latest cost is private; the older 007.50 must not be used.
doc digit-row "$REV8" "$COST750"'
1234567890. note | all | Measured privately (restricted record)'
expect "pipe-free private last row is the latest reading" digit-row \
  '[.cost.display, (.cost.value | tostring), .net.display, (.net.value | tostring)] | join(" ")' \
  "PRIVATE null UNKNOWN null"

# Three backticks followed by text with another backtick do not open a code
# fence, so this line is the last cost row and its cost is UNKNOWN.
doc tick-row "$REV8" "$COST750"'
```a`b | all | UNKNOWN'
expect "a line that only looks like a code fence is the latest reading" tick-row \
  '[.cost.display, (.cost.value | tostring), .net.display] | join(" ")' "UNKNOWN null UNKNOWN"

# Rev_enue renders literally; it is not Revenue.
doc underscore-label '| Field | Value |
| --- | --- |
| Rev_enue | 08 |' "$COST750"
expect "Rev_enue is not read as Revenue" underscore-label \
  '[.revenue.display, .revenue.reason, (.net.value | tostring)] | join(" / ")' "UNAVAILABLE / no Revenue row / null"
doc underscore-col "$REV8" '| Read (UTC) | Agent co_st |
| --- | --- |
| 2030-01-01 | 007.50 |'
expect "Agent co_st is not read as Agent cost" underscore-col \
  '[.cost.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# A second heading that renders as Not covered, written with emphasis or code.
for h in '## **Not covered**' '## `Not covered`' '## Not&#32;covered'; do
  printf '## Not covered\n%s\n\n%s\n\n| Field | Value |\n| --- | --- |\n| Revenue | UNKNOWN |\n\n## Agent cost per period\n%s\n' \
    "$REV8" "$h" "$COST750" | raw dup-heading
  expect "duplicate heading written as '$h' -> revenue UNAVAILABLE" dup-heading \
    '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"
done
# The same duplicate written as an underlined heading.
printf '## Not covered\n%s\n\n**Not covered**\n---\n\n| Field | Value |\n| --- | --- |\n| Revenue | UNKNOWN |\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw setext-heading
expect "duplicate underlined heading -> revenue UNAVAILABLE" setext-heading \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"
# The same duplicate separated by bare carriage returns.
printf '## Not covered\n%s\n\ntext\r\r## Not covered\r\r| Field | Value |\r| --- | --- |\r| Revenue | UNKNOWN |\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw bare-cr
expect "duplicate heading behind bare carriage returns -> revenue UNAVAILABLE" bare-cr \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# A value written with an entity or emphasis is not plain text: 08 is not read.
for v in '&#48;8' '**08**' '0\8'; do
  doc styled-value "$(printf '| Field | Value |\n| --- | --- |\n| Revenue | %s |' "$v")" "$COST750"
  expect "Revenue value written as '$v' is not read" styled-value \
    '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"
done

# An unrelated row label with an entity does not hide the result: 8 - 7.50 = 0.50.
doc entity-row '| Field | Value |
| --- | --- |
| A &amp; B | 3 |
| Revenue | 08 |' "$COST750"
expect "an unrelated label with an entity keeps the result" entity-row '.net.value' "0.50"

# A hyphen rule directly after the table ends it: 8 - 7.50 = 0.50.
printf '## Not covered\n%s\n---\n\n## Agent cost per period\n%s\n---\n' "$REV8" "$COST750" | raw hyphen-rule
expect "a hyphen rule directly after a table ends it" hyphen-rule '.net.value' "0.50"

# Raw HTML makes every value in the file unavailable.
printf '<div>\nnote\n</div>\n\n## Not covered\n%s\n\n## Agent cost per period\n%s\n' "$REV8" "$COST750" | raw raw-html
expect "raw HTML -> revenue and cost both UNAVAILABLE" raw-html \
  '[.revenue.display, .cost.display, .net.display] | join(" ")' "UNAVAILABLE UNAVAILABLE UNKNOWN"

# ── Rendered labels exclude HTML comments and images ─────────────────────────
# A duplicate Revenue label split by a comment is still rendered as Revenue.
doc comment-duplicate '| Field | Value |
| --- | --- |
| Revenue | 08 |
| Rev<!-- note -->enue | Measured privately (fixture) |' "$COST750"
expect "comment-split duplicate Revenue row -> unavailable" comment-duplicate \
  '[.revenue.display, .net.display, (.net.value | tostring)] | join(" ")' "UNAVAILABLE UNKNOWN null"

# Comments in heading and column labels are omitted when determining the label.
printf '## Not covered\n%s\n\n## Not <!-- note -->covered\n\n| Field | Value |\n| --- | --- |\n| Revenue | UNKNOWN |\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw comment-heading
expect "comment-split duplicate heading is detected" comment-heading \
  '[.revenue.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"
doc comment-column "$REV8" '| Read (UTC) | Agent cost | Agent<!-- note --> cost |
| --- | --- | --- |
| 2030-01-01 | 007.50 | UNKNOWN |'
expect "comment-split duplicate Agent cost column is detected" comment-column \
  '[.cost.display, .net.display] | join(" ")' "UNAVAILABLE UNKNOWN"

# Image alt text is not a rendered Revenue label.
doc image-label '| Field | Value |
| --- | --- |
| Revenue | 08 |
| ![Revenue](image.png) | Measured privately (fixture) |' "$COST750"
expect "image alt text does not count as a Revenue label" image-label \
  '[.revenue.value, .net.value] | join(" ")' "08 0.50"

# Inline comments do not exempt other syntax on the same line from guards.
printf '## Not covered\n%s\n\n| Revenue | 55 | <!-- operator note -->\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw guard-inline-comment
expect "pipe-led non-table row with an inline comment fails the whole file" guard-inline-comment \
  '[.revenue.display, .cost.display, .net.display] | join(" ")' "UNAVAILABLE UNAVAILABLE UNKNOWN"

# HTML nodes are allowed only when all their contents are comments/whitespace.
printf '<!-- a --><h2>Not covered</h2><!-- b -->\n\n## Not covered\n%s\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw mixed-comment-html
expect "HTML plus comment fails the whole file" mixed-comment-html \
  '[.revenue.display, .cost.display, .net.display] | join(" ")' "UNAVAILABLE UNAVAILABLE UNKNOWN"

# A malformed comment can close early in HTML. The following heading is raw HTML.
printf '<!-- note --!><h2>Not covered</h2><!-- b -->\n\n## Not covered\n%s\n\n## Agent cost per period\n%s\n' \
  "$REV8" "$COST750" | raw early-comment-close
expect "alternate comment closer cannot hide raw HTML" early-comment-close \
  '[.revenue.display, .cost.display, .net.display] | join(" ")' "UNAVAILABLE UNAVAILABLE UNKNOWN"

# The Node entry point works through a symlink (including macOS /var -> /private).
ln -s "$PLUGIN_ROOT/lib/revenue-baseline.mjs" "$ROOT/revenue-baseline-link.mjs"
got="$(node "$ROOT/revenue-baseline-link.mjs" "$ROOT/.planning/evidence/BASELINE-zero-both.md" | jq -r '.net.value')"
[ "$got" = "0" ] && ok "Node CLI runs through a symlinked module path" || err "symlinked module invocation" "expected 0, got $got"

# ── Decimals of any size subtract exactly ────────────────────────────────────
# 1000000000000 - 7.50 = 999999999992.50
doc big-int '| Field | Value |
| --- | --- |
| Revenue | 1000000000000 |' "$COST750"
expect "13-digit revenue: 1000000000000 - 007.50 = 999999999992.50" big-int '.net.value' "999999999992.50"
# 1.0000001 - 7.5000000 = -6.4999999
doc long-frac '| Field | Value |
| --- | --- |
| Revenue | 1.0000001 |' "$COST750"
expect "7 fraction digits: 1.0000001 - 007.50 = -6.4999999" long-frac '.net.value' "-6.4999999"
# 30-digit integers: 10^29 - (10^29 - 1) = 1, beyond 64-bit integers.
doc huge '| Field | Value |
| --- | --- |
| Revenue | 100000000000000000000000000000 |' '| Read (UTC) | Agent cost |
| --- | --- |
| 2030-01-01 | 99999999999999999999999999999 |'
expect "30-digit operands subtract exactly" huge '.net.value' "1"

# ── The read cell is printed only when it is a date, timestamp or range ──────
doc read-canary "$REV8" '| Read (UTC) | Coverage | Agent cost |
| --- | --- | --- |
| Measured privately (fixture canary) | sample | UNKNOWN |'
expect "free text in Read (UTC) is not printed" read-canary '(.cost.read | tostring)' "null"
if run read-canary | grep -q 'fixture canary'; then
  err "read cell text leaked" "output contains the canary"
else
  ok "read cell text appears nowhere in the output"
fi
doc read-range "$REV8" '| Read (UTC) | Coverage | Agent cost |
| --- | --- | --- |
| 2030-01-02 08:36:55 to 08:38 | sample | 3 |'
expect "a time range in Read (UTC) is printed" read-range '.cost.read' "2030-01-02 08:36:55 to 08:38"

# read_of <cell>: cost.read for a one-row cost table whose Read (UTC) is <cell>.
read_of() {
  doc read-check "$REV8" "$(printf '| Read (UTC) | Agent cost |\n| --- | --- |\n| %s | 3 |' "$1")"
  run read-check | jq -r '.cost.read | tostring'
}
check_read() { local got; got="$(read_of "$2")"; [ "$got" = "$3" ] && ok "$1" || err "$1" "expected '$3', got '$got'"; }
check_read "month 99 and hour 88 are not a timestamp" "2030-99-99 88:77" "null"
check_read "30 February is not a date" "2030-02-30" "null"
check_read "29 February exists in a leap year" "2028-02-29" "2028-02-29"
check_read "29 February does not exist in 2030" "2030-02-29" "null"
check_read "a range that ends before it starts is dropped" "2030-01-02 09:00 to 08:00" "null"
check_read "a range across dates is printed" "2030-01-02 23:00 to 2030-01-03 01:00" "2030-01-02 23:00 to 2030-01-03 01:00"

# ── --registry reads both registry shapes end to end ─────────────────────────
# Template shape (alias, paths[] with ~/) and GSD shape (name, path).
RHOME="$ROOT/home"; RDATA="$ROOT/data"
mkdir -p "$RHOME/Projects/app-one/.planning/evidence" "$ROOT/app-two/.planning/evidence" "$RDATA"
# app-one: 9 - 4 = 5.   app-two: private cost -> UNKNOWN.
printf '## Not covered\n\n| Field | Value |\n| --- | --- |\n| Revenue | 9 |\n\n## Agent cost per period\n\n| Read (UTC) | Agent cost |\n| --- | --- |\n| 2030-01-01 | 4 |\n' \
  >"$RHOME/Projects/app-one/.planning/evidence/BASELINE-app-one.md"
scope app-one >>"$RHOME/Projects/app-one/.planning/evidence/BASELINE-app-one.md"
printf '## Not covered\n\n| Field | Value |\n| --- | --- |\n| Revenue | 9 |\n\n## Agent cost per period\n\n| Read (UTC) | Agent cost |\n| --- | --- |\n| 2030-01-01 | Measured privately (restricted record) |\n' \
  >"$ROOT/app-two/.planning/evidence/BASELINE-app-two.md"
jq -n --arg p2 "$ROOT/app-two" '{projects: [
  {alias: "one", paths: ["~/Projects/app-one"]},
  {alias: "store", source: "shopify", type: "external"},
  {name: "app-two", path: $p2}]}' >"$RDATA/registry.json"
got="$(HOME="$RHOME" OPS_DATA_DIR="$RDATA" "$BIN" --registry | jq -c '[.[] | [.alias, .project, .net.display]]')"
want='[["one","app-one","5"],["app-two","app-two","UNKNOWN"]]'
[ "$got" = "$want" ] && ok "--registry reads alias/paths[] with ~/ and name/path" || err "--registry" "expected $want, got $got"

# The output names the file by its path inside the checkout, not an absolute path.
got="$(HOME="$RHOME" OPS_DATA_DIR="$RDATA" "$BIN" --registry | jq -r '.[0].file')"
[ "$got" = ".planning/evidence/BASELINE-app-one.md" ] && ok "file is the path inside the checkout" || err "file path" "got $got"

# One registered path with a line break in it: its second line names app-two,
# which is not registered. Nothing may be returned.
jq -n --arg p "$ROOT/absent
$ROOT/app-two" '{projects: [{alias: "broken", paths: [$p]}]}' >"$RDATA/registry.json"
got="$(HOME="$RHOME" OPS_DATA_DIR="$RDATA" "$BIN" --registry | jq -c '.')"
[ "$got" = "[]" ] && ok "a path with a line break does not read another checkout" || err "newline path" "got $got"

# ── Arguments ────────────────────────────────────────────────────────────────
rc=0; "$BIN" "../escape" "$ROOT" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] && ok "path-like project name rejected (exit 64)" || err "bad name" "rc=$rc"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
