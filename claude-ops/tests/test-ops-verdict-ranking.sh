#!/usr/bin/env bash
set -euo pipefail
plugin=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p parked/.planning/evidence positive/.planning fallback/.planning/evidence pending/.planning
printf '%s\n' '## Revenue Model & PMF' '- Gate verdict: NO-REVENUE-PATH for direct revenue' > parked/.planning/PROJECT.md
printf '%s\n' '- Verdict: PASS' > parked/.planning/evidence/LEDGER.md
printf '%s\n' '## Verdienmodel & PMF' '- Gate verdict: PASS (paid pilot)' > positive/.planning/PROJECT.md
printf '%s\n' '## Other' '- Gate verdict: NO-REVENUE-PATH' > fallback/.planning/PROJECT.md
printf '%s\n' '- Verdict: PASS (ledger)' > fallback/.planning/evidence/LEDGER.md
printf '%s\n' '## Revenue Model & PMF' '- Gate verdict: EVIDENCE-PENDING' > pending/.planning/PROJECT.md
"$plugin/bin/ops-verdict-ranking" parked missing positive fallback pending | jq -e '
  map([.checkout,.verdict]) == [["positive","PASS"],["fallback","PASS"],["missing","UNKNOWN"],["pending","EVIDENCE-PENDING"],["parked","NO-REVENUE-PATH"]]'
for skill in ops-next ops-go ops-orchestrate; do
    grep -q 'bin/ops-verdict-ranking' "$plugin/skills/$skill/SKILL.md"
done
