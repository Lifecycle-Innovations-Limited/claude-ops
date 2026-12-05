# Requirements: milestone M1 (profit steering)

Status as of 2026-12-02. "Met" means merged to `main` with CI green on the final head.

| ID | Requirement | Acceptance (measurable) | Status | Evidence |
| -- | ----------- | ----------------------- | ------ | -------- |
| R1 | Rule 18 is the written policy for every skill and subagent to steer toward profit (adoption in behavior is not measured) | Rule 18 in `skills/ops-rules/SKILL.md`; `SubagentStart` hook emits it; all 22 agent files carry the same section; `tests/test-agents-lint.sh` fails on drift | Met | PR #1106, merge `f107f241d359` |
| R2 | Failing daemon cron jobs are visible | `daemon-health.json` shows `error_count` > 0 and `last_error` as `exit N (output in <log>)`, never job output; `tests/test-ops-daemon-failures.sh` | Met | PR #1104 `c4b5011ac502`, PR #1107 `d017c8080792` |
| R3 | The account-rotation daemon loads and protects `/loop` sessions | `tests/test-mjs-imports.mjs` links the internal import graphs of `.mjs` files under `bin/`, `lib/` and `scripts/` (excluding `__tests__` and `node_modules`; external imports are stripped); `loop-session-respawn.test.mjs` | Met | PR #1103 `a8f1622f20c0` |
| R4 | The daemon survives Linux hosts without a systemd user manager | `tests/test-ops-daemon-user-bus.sh` | Met | PR #1105 `303d19e967fb` |
| R5 | Work is ranked by demand-evidence verdict | `ops-next`, `ops-go`, `ops-orchestrate` rank NO-REVENUE-PATH work last; a test with a fixture ledger proves the order | Not started | none |
| R6 | Agents see the project's money facts at session and subagent start | Hook output includes verdict, payer, first-euro date, evidence deadline from `.planning`; unknown fields print UNKNOWN | Not started | none |
| R7 | Overdue evidence plans are flagged | Daily daemon check lists plans past their 14-day deadline in `daemon-health.json` | Not started | none |
| R8 | Measured per-project baseline of agent cost and profit-steering decisions, so any savings claim is a measured internal cost reduction, not revenue; first euro stays UNKNOWN (internal path, no outside party) | A baseline file per project listing agent cost per period (source named) and each logged profit-steering decision with its expected money effect; missing figures print UNKNOWN; `ops-revenue` shows revenue minus cost per project from it; first checkpoint: baseline for 1 project | In progress | Baseline structure in evidence/BASELINE-claude-ops.md; measured readings in NEX-379; first checkpoint 2026-12-09; ops-revenue integration pending. |
| R10 | Public recognition is tracked with honest signals | A dated signals table in `evidence/LEDGER.md` with stars, forks, outside contributors and installs (UNKNOWN where unreadable), refreshed at each weekday round; no figure is estimated | In progress | First reading 2026-12-02 in `evidence/LEDGER.md`, Linear NEX-381 |
| R9 | A tagged release carries M1 | GitHub release `v3.14.0` published and read back | Met | Verified 2026-12-05: [v3.14.0](https://github.com/Lifecycle-Innovations-Limited/claude-ops/releases/tag/v3.14.0) resolves to the [#1110 merge](https://github.com/Lifecycle-Innovations-Limited/claude-ops/commit/c65be959bd565706605d50be0db6ab02efac62c6). Zero uploaded assets. The source archive contains the byte-identical version 3.14.0 plugin manifest. See the 3 Dec release-archive execution check on [NEX-377](https://linear.app/lifecycle-innovations/issue/NEX-377). |

Held (not in scope without the owner): spending or contracts, external communication, deleting or hiding GitHub issue #1017, irreversible data actions.
