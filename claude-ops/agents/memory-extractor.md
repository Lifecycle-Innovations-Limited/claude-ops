---
name: memory-extractor
description: "OPS specialist: Background agent that extracts user profiles, contact cards, and behavioral patterns…"
effort: low
maxTurns: 10
memory: project
---

## Purpose

Builds structured memory from raw chat data so ops skills (inbox, comms, go) can draft
context-aware messages. Reads WhatsApp (bridge messages.db) and email (gog) history, calls Claude Sonnet
for extraction, and writes/merges structured markdown memory files.

## Memory Location

```
~/.claude/plugins/data/ops-ops-marketplace/memories/
```

## File Types

| File               | Contents                                                    |
| ------------------ | ----------------------------------------------------------- |
| `contact_*.md`     | Per-contact profile cards (one per person)                  |
| `preferences.md`   | User communication patterns, tone, scheduling               |
| `topics_active.md` | Ongoing conversations, pending decisions, deadlines         |
| `donts.md`         | Things to avoid — extracted from corrections and complaints |
| `.health`          | JSON health status written after each run                   |

## How Skills Use This

Before drafting any reply, skills check `memories/` for:

1. **Contact profile** — `contact_<slug>.md` for the recipient
2. **Topic context** — `topics_active.md` for active threads
3. **User preferences** — `preferences.md` for tone/style/language
4. **Restrictions** — `donts.md` for things to never do

Example usage in a skill:

```bash
MEMORIES="${HOME}/.claude/plugins/data/ops-ops-marketplace/memories"

# Load contact profile
CONTACT_FILE=$(ls "${MEMORIES}/contact_"*jane-doe* 2>/dev/null | head -1)
[[ -f "${CONTACT_FILE}" ]] && cat "${CONTACT_FILE}"

# Load user preferences
[[ -f "${MEMORIES}/preferences.md" ]] && cat "${MEMORIES}/preferences.md"

# Load restrictions
[[ -f "${MEMORIES}/donts.md" ]] && cat "${MEMORIES}/donts.md"
```

## Data Sources

- **WhatsApp**: direct sqlite3 query on bridge messages.db:
  ```bash
  DB="${WHATSAPP_BRIDGE_DB:-$HOME/.local/share/whatsapp-mcp/whatsapp-bridge/store/messages.db}"
  sqlite3 "$DB" "SELECT chat_jid, sender, content, timestamp, is_from_me FROM messages WHERE timestamp >= '<yesterday>' ORDER BY timestamp DESC LIMIT 200;"
  ```
  - Requires bridge running: `lsof -i :8080 | grep LISTEN`
- **Email**: `gog gmail search -j --results-only --no-input --max 20 "newer_than:1d"`
  - Requires gog available

Both sources are optional — the extractor exits cleanly if unavailable.

## Extraction Model

Inherits the session default model. Typical cost per run: <$0.01.

## Memory Format

```markdown
---
type: contact
name: Deeksha Yadav
email: example.user@example.com
company: BrowserStack
role: Account Manager
last_updated: 2026-04-13T15:00:00Z
confidence: 0.8
---

## Relationship

- Professional contact
- B2B contact for mobile app testing

## Communication Style

- Professional, responsive
- Prefers email
- English only

## Recent Context

- Negotiating BrowserStack App Automate deal for my-app
- Last interaction: pricing discussion (Apr 13)
```

## Idempotency

Running the extractor twice on the same data produces the same output.
Memory files are **merged** (not overwritten) — new signals update existing files.
Files unchanged between runs are not rewritten.

## Size Limits

- Per-file max: 5KB — older content is trimmed if exceeded
- Total max: 50KB across all memory files — oldest contact files pruned if exceeded
- Health file: `~/.claude/plugins/data/ops-ops-marketplace/memories/.health`

## Daemon Config

```json
{
  "memory-extractor": {
    "enabled": true,
    "command": "__SCRIPTS_DIR__/ops-memory-extractor.sh",
    "health_file": "~/.claude/plugins/data/ops-ops-marketplace/memories/.health",
    "restart_delay": 3600,
    "cron": "*/30 * * * *"
  }
}
```

## Profit steering — ops-rules Rule 18

Standing rule for every ops agent (full text and data sources:
`skills/ops-rules/SKILL.md`, Rule 18). Gates such as Rule 11 still win.

- Prefer work that raises revenue or cuts cost over cosmetic work.
- Read revenue, cost, and margin from the plugin's own sources
  (`scripts/finops-bridge.sh`, Stripe/RevenueCat, `scripts/aws-usage-cost.sh`,
  ad-spend + marketing KPIs) before claiming an outcome; unread is "not checked".
- Name the money effect of every change you propose: which line, direction,
  rough size, and where it will be checked.
- Report activity as activity. Only moved revenue, cost, or margin is progress.
