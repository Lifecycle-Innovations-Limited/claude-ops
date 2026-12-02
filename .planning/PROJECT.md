# claude-ops

A Claude Code plugin ("Business Operating System"): skills, agents, hooks and daemons that run a business from the terminal. Public repository: no personal data, no secrets (ops-rules Rule 0).

## What This Is

`ops-marketplace` distributes the `ops` plugin from `claude-ops/`. It is built by the owner's fleet and intended for use by the project agents. Rule 18 is the written policy that tells agents to steer toward profit; whether agents actually follow it across the fleet is not measured yet.

## Core Value

The intent is that every agent steers its project toward profit: money in above money out, sustained. The plugin is meant to make that visible (revenue and cost from real sources), guided by policy (ops-rules Rule 18), gated by `ops-pmf` (the PMF gate), and reliable (daemons report failures instead of hiding them).

## Requirements

The numbered requirements R1 to R9 and their acceptance live in `REQUIREMENTS.md`.

## Revenue Model & PMF

- Who pays: UNANSWERED. claude-ops is internal tooling; no external payer is recorded. The owner decides who the payer is, or whether the plugin is cost-only infrastructure whose value is the profit of the projects it steers.
- First euro: UNKNOWN
- Price: UNKNOWN
- Demand evidence: E0, none counted (source: `.planning/evidence/LEDGER.md`)
- Gate verdict: NO-REVENUE-PATH (assessment of the recorded inputs on 2026-12-02 by the `ops-pmf` rules, no live gate interview), reassessed when evidence is recorded (an E2 or E3 entry) or a payer and evidence plan are recorded; naming a payer alone does not clear the gate
- Smallest sellable version: UNANSWERED

## Constraints

- Public repo: PII and secret scans gate every PR (`pii-gate`, `pii-gate-metadata`).
- Money, outbound messages and credentials stay behind explicit approval (ops-rules 5, 6, 11, 12).
- Releases go through `claude-ops/bin/ops-release` (RELEASE.md).

## Legacy history

`.planning/phases/phase-09` to `phase-17` hold shipment records for earlier phases (09 and 10 as completion summaries, 11 to 17 explicitly backfilled). They are kept as is.
