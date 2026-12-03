#!/usr/bin/env bash
# SessionStart / SubagentStart: point Claude at ops-rules without dumping the full text.
# Usage: ops-rules-context.sh [EVENT]   (EVENT defaults to SessionStart)
# SubagentStart is how the agents in agents/ get the rules: they do not load the skill.
set -euo pipefail
# Only the two events this context is written for. A typo in hooks.json must fail
# loudly here, not emit a payload whose hookEventName Claude Code would reject.
# Only a missing argument defaults; an explicit empty one is rejected like any other.
event="${1-SessionStart}"
case "$event" in
  SessionStart|SubagentStart) ;;
  *) echo "ops-rules-context.sh: unsupported event '${event}'" >&2; exit 64 ;;
esac
python3 - "$event" <<'PY'
import json
import sys
print(json.dumps({
    "hookSpecificOutput": {
        "hookEventName": sys.argv[1],
        "additionalContext": (
            "Follow the ops-rules skill for every ops command. "
            "Public repo: no personal data. Outbound: one draft, one approval, one send. "
            "If AskUserQuestion or Workflow are missing, use Rule 10 in ops-rules. "
            "Rule 18: steer the project toward profit - name the profit link of "
            "your work and report results in money terms."
        ),
    },
    "suppressOutput": True,
}))
PY
