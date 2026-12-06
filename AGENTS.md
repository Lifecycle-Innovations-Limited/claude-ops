# AGENTS.md

For managed fleet projects, the project coordinator directs workers and reports delivery to the fleet lead, who is directly accountable to the owner. The coordinator handles routine prioritization, assignment, review booking, remediation and deployment to authorized targets after independent review and green final-head checks. Record the installed revision and runtime verification. Preserve credential, consent and reserved human decisions; continue independent work while a dependency is pending.

The repository root is the marketplace. Its plugin lives in `claude-ops/`. Run these commands from the repository root; CI uses Node 20.

| Check | Command | Reference time |
| --- | --- | --- |
| Install locked dependencies and test tools (ShellCheck, rsync, sqlite3) | `.agents/setup` | 13 s cold package install, 2 s warm |
| Check restored dependencies | `.agents/resume` | <1 s |
| Formatting | `npm --prefix claude-ops run lint` | 3 s |
| Package smoke and secret scan | `npm --prefix claude-ops test` | 2 s |
| Full CI suites | `CI=true bash claude-ops/tests/run-all.sh` | 5 min 11 s on GitHub CI; orb time varies |

The optional `amp orb services ensure` viewer serves the checked-in Social Planner sample on loopback; it does not run the collector or require credentials. To load the plugin in Claude Code, run `claude --plugin-dir ./claude-ops`.

**Setup-change PR checklist:** Delete the project snapshot with `amp projects snapshots delete lifecycleinnovationslimited/claude-ops` before evaluating the exact candidate in a fresh builtin orb. Record the setup, check results and eval thread on the PR. A branch-only setup is not active on `main`.

### Gotchas
- **Public repo** — no PII/secrets in commits; `npm test` includes a secret scanner that must pass.
- Designed for macOS (launchd daemons, Keychain); on Linux the plugin/skills/tests work but some daemons are macOS-only.
