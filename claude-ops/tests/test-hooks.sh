#!/usr/bin/env bash
# test-hooks.sh — Validates hooks/hooks.json
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOKS_FILE="$PLUGIN_ROOT/hooks/hooks.json"

pass=0
fail=0

ok()   { echo "  PASS: $1"; pass=$((pass+1)); }
err()  { echo "  FAIL: $1"; fail=$((fail+1)); }

echo "Checking: hooks/hooks.json"
echo ""

# 1. File exists
if [[ ! -f "$HOOKS_FILE" ]]; then
  echo "FAIL: hooks/hooks.json not found"
  exit 1
fi
ok "hooks.json exists"

# 2. Valid JSON
if command -v jq &>/dev/null; then
  if jq empty "$HOOKS_FILE" 2>/dev/null; then
    ok "valid JSON (jq)"
  else
    err "invalid JSON in hooks.json"
    exit 1
  fi
elif command -v python3 &>/dev/null; then
  if python3 -c "import json,sys; json.load(open('$HOOKS_FILE'))" 2>/dev/null; then
    ok "valid JSON (python3)"
  else
    err "invalid JSON in hooks.json"
    exit 1
  fi
else
  echo "  SKIP: neither jq nor python3 available for JSON validation"
fi

# 3. All referenced scripts exist
echo ""
echo "Checking referenced scripts..."

# Extract all command values from hooks.json
if command -v jq &>/dev/null; then
  commands=$(jq -r '.. | objects | .command? // empty' "$HOOKS_FILE" 2>/dev/null || true)
else
  # Fallback: grep for "command": lines
  commands=$(grep '"command"' "$HOOKS_FILE" | sed 's/.*"command"[[:space:]]*:[[:space:]]*"\(.*\)".*/\1/' || true)
fi

while IFS= read -r cmd; do
  [[ -z "$cmd" ]] && continue

  # Extract the script path — first word after 'bash ' or the first token if executable
  # Handle: "bash ${CLAUDE_PLUGIN_ROOT}/bin/foo", "${CLAUDE_PLUGIN_ROOT}/bin/foo"
  script_ref=$(echo "$cmd" | grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/[^ ]+' | head -1 || true)

  if [[ -n "$script_ref" ]]; then
    # Resolve placeholder
    resolved="${script_ref/\$\{CLAUDE_PLUGIN_ROOT\}/$PLUGIN_ROOT}"
    # Strip any trailing shell tokens like 2>/dev/null
    resolved=$(echo "$resolved" | awk '{print $1}')
    if [[ -f "$resolved" ]]; then
      ok "referenced script exists: ${resolved#$PLUGIN_ROOT/}"
    else
      err "referenced script missing: ${resolved#$PLUGIN_ROOT/}"
    fi
  else
    ok "command has no CLAUDE_PLUGIN_ROOT path reference (skipping path check): $cmd"
  fi
done <<< "$commands"

# 4. Hook types are valid
echo ""
echo "Checking hook types..."

if command -v jq &>/dev/null; then
  types=$(jq -r '.. | objects | .type? // empty' "$HOOKS_FILE" 2>/dev/null | sort -u || true)
  valid_types=("command")
  while IFS= read -r htype; do
    [[ -z "$htype" ]] && continue
    valid=false
    for vt in "${valid_types[@]}"; do
      [[ "$htype" == "$vt" ]] && valid=true && break
    done
    if $valid; then
      ok "hook type is valid: $htype"
    else
      err "invalid hook type: $htype (expected: command)"
    fi
  done <<< "$types"
else
  echo "  SKIP: jq not available for hook type validation"
fi

# 5. Top-level hook events are valid Claude Code hook events
echo ""
echo "Checking hook event names..."

valid_events=("SessionStart" "SessionEnd" "PreToolUse" "PostToolUse" "Stop" "SubagentStart" "SubagentStop" "Notification" "UserPromptSubmit" "PreCompact")

if command -v jq &>/dev/null; then
  events=$(jq -r '.hooks | keys[]' "$HOOKS_FILE" 2>/dev/null || true)
  while IFS= read -r event; do
    [[ -z "$event" ]] && continue
    valid=false
    for ve in "${valid_events[@]}"; do
      [[ "$event" == "$ve" ]] && valid=true && break
    done
    if $valid; then
      ok "hook event is valid: $event"
    else
      err "unrecognized hook event: $event"
    fi
  done <<< "$events"
fi

# 6. Command strings must not interpolate Claude-only payload vars.
# Grok expands $VAR from the environment and skips the hook if the var is unset:
#   hook not executed: required env var(s) not set: ${TOOL_INPUT}
# Claude Code substitutes those tokens before exec; Grok does not. Hooks must
# read the event JSON from stdin instead.
echo ""
echo "Checking command interpolations..."
if command -v jq &>/dev/null; then
  bad=$(printf '%s\n' "$commands" | grep -E '\$\{?(TOOL_INPUT|TOOL_RESULT|USER_PROMPT|INPUT)\}?' || true)
  if [[ -n "$bad" ]]; then
    err "command interpolates Claude-only payload var (Grok skips the hook): $bad"
  else
    ok "no Claude-only payload interpolations in hook commands"
  fi
fi

# 7. WhatsApp PreToolUse hook reads stdin (the event JSON), not argv.
echo ""
echo "Checking ops-pretool-whatsapp-bridge-health stdin..."
HEALTH="$PLUGIN_ROOT/bin/ops-pretool-whatsapp-bridge-health"
if [[ ! -x "$HEALTH" ]]; then
  err "bin/ops-pretool-whatsapp-bridge-health missing or not executable"
else
  payload='{"toolName":"Bash","toolInput":{"command":"wacli whatsapp send"}}'
  trace=$(printf '%s' "$payload" | bash -x "$HEALTH" 2>&1 || true)
  # Payload-only token: the script greps for "whatsapp", so that word appears in
  # the trace even when stdin is ignored. "wacli" is only in the event JSON.
  if printf '%s' "$trace" | grep -q 'wacli'; then
    ok "whatsapp-bridge-health inspects stdin payload"
  else
    err "whatsapp-bridge-health ignores stdin; Grok/Claude send the event on stdin, not argv"
  fi
fi

# 8. Every blocking hook must carry a timeout.
# A hook without "timeout" and without "async": true holds the event until the
# command returns. On Stop that is the end of every session; on UserPromptSubmit
# it is every prompt. An async hook needs no timeout — it never blocks — so it is
# exempt on purpose rather than by oversight.
echo ""
echo "Checking blocking hooks for a timeout..."
if command -v jq &>/dev/null; then
  unbounded=$(jq -r '
    .hooks | to_entries[] as $ev
    | $ev.value[]? | .hooks[]?
    | select((.async // false) != true)
    | select(has("timeout") | not)
    | "\($ev.key): \(.command)"
  ' "$HOOKS_FILE" 2>/dev/null || true)
  if [[ -n "$unbounded" ]]; then
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      err "blocking hook has no timeout (it can hold the event open): $line"
    done <<< "$unbounded"
  else
    ok "every blocking hook has a timeout"
  fi
fi

echo ""
echo "---"
echo "Results: $pass passed, $fail failed"
echo ""

if (( fail > 0 )); then
  exit 1
fi
exit 0
