# claude-ops

A Claude Code plugin ("Business Operating System"): skills, agents, hooks and daemons that run a business from the terminal. Public repository: no personal data, no secrets (ops-rules Rule 0).

## What This Is

`ops-marketplace` distributes the `ops` plugin from `claude-ops/`. It is built by the owner's fleet and intended for use by the project agents. Rule 18 is the written policy that tells agents to steer toward profit; whether agents actually follow it across the fleet is not measured yet.

## Core Value

The intent is that every agent steers its project toward profit: money in above money out, sustained. The plugin is meant to make that visible (revenue and cost from real sources), guided by policy (ops-rules Rule 18), gated by `ops-pmf` (the PMF gate), and reliable (daemons report failures instead of hiding them).

## Requirements

The numbered requirements R1 to R10 and their acceptance live in `REQUIREMENTS.md`.

## Revenue Model & PMF

Owner answer recorded 2026-12-02 (06:59 UTC, in the Space): claude-ops is a public plugin and tool made to help all of the owner's other projects, and to earn more recognition in the vibe-coding and AI world for the company and the owner.

- Who pays: nobody, directly. No external payer, no budget source, no price.
- First euro: UNKNOWN. There is no direct revenue path; none is claimed.
- Price: none (MIT-licensed public plugin).
- Value goal 1, internal: lower agent cost and better profit steering across the owner's other projects. Measured through the baseline in R8 (NEX-379), first checkpoint 2026-12-09. A saving is internal cost reduction, never revenue.
- Value goal 2, public recognition for the company and the owner in the AI and vibe-coding world. Tracked through honest public signals in R10 (stars, forks, outside contributors; installs where readable). A figure that cannot be read is UNKNOWN.
- Demand evidence: E0 for paid demand, none counted (source: `.planning/evidence/LEDGER.md`). Public signals are E1 interest at best and do not count as demand proof.
- Gate verdict: NO-REVENUE-PATH for direct revenue (assessment of the recorded inputs on 2026-12-02 by the `ops-pmf` rules). The owner has set the plugin's purpose as the two value goals above, so work is prioritised by those goals. Reassess if a payer or an E2/E3 entry is ever recorded.
- Smallest sellable version: not applicable (nothing is sold).

## Constraints

- Public repo: PII and secret scans gate every PR (`pii-gate`, `pii-gate-metadata`).
- Money, outbound messages and credentials stay behind explicit approval (ops-rules 5, 6, 11, 12).
- Releases go through `claude-ops/bin/ops-release` (RELEASE.md).

## Legacy history

`.planning/phases/09-legacy` to `17-legacy` hold shipment records for earlier phases (09 and 10 as completion summaries, 11 to 17 explicitly backfilled). They are kept as is.
