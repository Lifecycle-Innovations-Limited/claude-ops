# claude-ops

A Claude Code plugin ("Business Operating System"): skills, agents, hooks and daemons that run a business from the terminal. Public repository: no personal data, no secrets (ops-rules Rule 0).

## What this is

`ops-marketplace` distributes the `ops` plugin from `claude-ops/`. It is built by the owner's fleet and consumed by every project agent, so what it steers toward is what the whole portfolio steers toward.

## Core value

Every agent steers its project toward profit: money in above money out, sustained. The plugin makes that visible (revenue and cost from real sources), enforceable (ops-rules Rule 18 and the PMF gate) and reliable (daemons report failures instead of hiding them).

## Revenue Model & PMF

- Who pays: UNANSWERED. claude-ops is internal tooling; no external payer is recorded. The owner decides who the payer is, or whether the plugin is cost-only infrastructure whose value is the profit of the projects it steers.
- First euro: UNKNOWN
- Price: UNKNOWN
- Demand evidence: E0, none counted (source: `.planning/evidence/LEDGER.md`)
- Gate verdict: NO-REVENUE-PATH (gate run 2026-12-02), until the payer question is answered
- Smallest sellable version: UNANSWERED

## Constraints

- Public repo: PII and secret scans gate every PR (`pii-gate`, `pii-gate-metadata`).
- Money, outbound messages and credentials stay behind explicit approval (ops-rules 5, 6, 11, 12).
- Releases go through `claude-ops/bin/ops-release` (RELEASE.md).

## Legacy history

`.planning/phases/phase-09` to `phase-17` are backfilled summaries of shipped phases. They are kept as is.
