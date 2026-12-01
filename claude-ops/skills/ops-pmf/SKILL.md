---
name: ops-pmf
description: "OPS on-demand: This skill should be used when the user asks to \"validate demand\", \"PMF check\", \"will…"
argument-hint: '[gate|mvp|prove|ledger|review] [project]'
allowed-tools:
  - Bash
  - Read
  - Write
  - Grep
  - Glob
  - Agent
  - TeamCreate
  - SendMessage
  - AskUserQuestion
  - WebFetch
  - WebSearch
  - Skill
effort: medium
maxTurns: 40
context: fork
---

# OPS ► PMF — DEMAND EVIDENCE GATE & BUILDER

Load `ops-rules` before acting. Public repo (no personal data). Outbound: one draft → one approval → one send. If `AskUserQuestion` / `Workflow` are missing, follow Rule 10 in `ops-rules` (Hermes: numbered options / two-turn Telegram card; `delegate_task`).

This skill is the revenue/GTM layer's missing half. `/gtm` plans channels, `/ops:ops-revenue` tracks money that already exists, `/ops:ops-marketing` executes campaigns. None of them asks, before building starts: **who pays, when does the first euro land, and what proof of demand exists?** `ops-pmf` asks that question as a hard gate — and then does the work to collect the proof. It is a gate *and* a pair of hands, not a report generator.

It complements, never replaces:

- `ops-gtm` — strategy and channel planning. `ops-gtm` calls `gate` before its `launch` handoff (see "Integration" below).
- `ops-revenue` / `revenue-tracker` agent — money already flowing. `ops-pmf` covers money that does not flow *yet*.
- `ops-marketing` — executes the evidence-collection assets (landing, email capture, ads) once they are approved. `ops-pmf` decides *what proof is needed* and prepares the drafts.
- `yolo-cfo` agent — its sprint-ROI mandate reads the demand-evidence ledger this skill maintains, instead of guessing revenue impact.

---

## Runtime Context

Before executing, load available context:

1. **Preferences**: Read `${CLAUDE_PLUGIN_DATA_DIR:-$HOME/.claude/plugins/data/ops-ops-marketplace}/preferences.json`
   - `timezone` — timestamp all output correctly
   - `gtm_default_project`, `gtm_stage` — reuse the GTM intake when set; do not re-ask

2. **Project planning state (the shared truth)**: In the project repo, read when present:
   - `.planning/PROJECT.md` — especially the section `## Revenue Model & PMF` (Dutch reports: `## Verdienmodel & PMF`)
   - `.planning/ROADMAP.md` and `.planning/STATE.md` — milestones and their current status
   - `.planning/evidence/LEDGER.md` — the demand-evidence ledger this skill owns (create from `references/ledger-template.md` when missing)

   `.planning/` in the repo is the single source of truth. It is read identically by Claude Code, by Amp coordinators running this same skill, and by GSD-style phase work. Never keep a second ledger in plugin data, chat, or a dashboard.

3. **Revenue stage**: Read the project registry the way `ops-revenue` does (`scripts/registry.json` → `revenue_stage`, `mrr`). A project already at MRR still gets a gate per *new* milestone: new feature lines need their own evidence.

4. **Daemon health**: Read `${CLAUDE_PLUGIN_DATA_DIR}/daemon-health.json`. If `action_needed` is not null, surface it before a long flow.

---

## The Gate — six forcing questions

Run these verbatim. No summaries, no softening. Every answer must name a person, a date, or a counted fact — "the market", "soon", and "lots of interest" are not answers. The six questions collapse to the owner's three (Dutch versions in `references/gate-questions-nl.md`, used in owner-facing reports):

| # | Forcing question | Owner's question |
| - | ---------------- | ---------------- |
| 1 | Who exactly pays? Name the person or role, the budget it comes from, and what they stop paying for instead. | Wie betaalt hiervoor? |
| 2 | What have they already done that proves the pain — paid, pre-paid, signed, switched, or spent their own time? | Welk vraagbewijs is er? |
| 3 | When does the first euro land, on which date, through which payment mechanism? | Wanneer komt de eerste euro binnen? |
| 4 | What is the smallest version someone would pay for this week — and what is explicitly NOT in it? | (MVP scope) |
| 5 | What demand evidence exists today, counted — payments, deposits, LOIs, signed pilots, waitlist conversions, retention — and what is still assumption? | Welk vraagbewijs is er? |
| 6 | If evidence is zero: what is the cheapest test that produces real evidence within 14 days, and who owns it by name? | (Evidence plan) |

### Evidence tiers

| Tier | Meaning | Examples |
| ---- | ------- | -------- |
| E0 | Assumption | An idea, a pitch, internal enthusiasm |
| E1 | Interest | Waitlist signup, a reply, a meeting taken, a like |
| E2 | Commitment | LOI, deposit, pre-sale payment, signed paid pilot, a named buyer's dated commitment |
| E3 | Payment & pull | Recurring payment, renewal, expansion, organic referrals |

Interest is not evidence of willingness to pay. Only E2 and E3 count as demand proof.

### Gate verdicts (exactly one per milestone)

- **PASS** — evidence tier E2 or E3, payer named, first-euro date known. Build priority stands.
- **EVIDENCE-PENDING** — tier E0/E1, but an evidence plan exists with a named owner and a deadline ≤ 14 days. Building may prepare, but the milestone is not a build priority until the plan lands.
- **NO-REVENUE-PATH** (owner reports: **"geen verdienpad"**) — tier E0/E1 and no evidence plan, or an evidence plan whose deadline passed without new evidence. The milestone loses build priority. It is labelled, reported, and parked — never silently built anyway.

A verdict is written to the ledger and to the milestone line in `.planning/STATE.md` (suffix `· PMF: PASS|EVIDENCE-PENDING|NO-REVENUE-PATH`). Verdicts expire: re-run `gate` at every milestone start and whenever the ledger gains an E2/E3 entry.

---

## Agent Teams support

If `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` is set, use **Agent Teams** for the `review` and `prove` flows so the evidence scouts share context and report progress in real-time:

```
TeamCreate("pmf-evidence-team")
Agent(team_name="pmf-evidence-team", name="pmf-scout", prompt="Gather demand-evidence signals for <project> (repo .planning state, registry revenue stage, payment/waitlist/pilot artefacts) and return a structured evidence snapshot with proposed ledger entries, each classified E0-E3 from counted facts only. Read-only: propose ledger updates, never write the ledger.")
```

If the flag is NOT set, use standard fire-and-forget subagents with the same prompt.

---

## Sub-command Routing

| Input | Action |
| ----- | ------ |
| gate (default) | Run the six questions for the current/next milestone, assign evidence tier + verdict, write both to the ledger and STATE.md |
| mvp | Cut the milestone to the smallest sellable version (see MVP below) |
| prove | Build the evidence-collection worklist and prepare its assets as drafts (see Prove below) |
| ledger | Show or update the demand-evidence ledger for the project |
| review | Milestone audit: re-score every open milestone in ROADMAP.md against the ledger, apply labels, report |

Arguments are free-form — treat `/pmf gate for healify next milestone` as `gate` with the project and milestone pre-filled.

---

## gate — run the gate

1. Load Runtime Context. Identify the milestone: the argument, else the next unshipped milestone in ROADMAP.md, else the project itself.
2. Gather what is already known *before asking anything*: ledger entries, registry revenue stage, `.planning/` notes, prior `/gtm` plans in `${CLAUDE_PLUGIN_DATA_DIR}/gtm/`. Questions already answered by a source are cited, not re-asked.
3. Ask the remaining questions with `AskUserQuestion` (≤4 options per call, Rule 1; batch across calls). In Amp/coordinator contexts where no user is present, answer from sources only and mark unanswered questions `UNANSWERED` — an unanswered question scores as E0, it never blocks the verdict.
4. Assign the evidence tier from counted facts only. When in doubt between two tiers, take the lower one.
5. Write the verdict: append a dated entry to `.planning/evidence/LEDGER.md` (format in `references/ledger-template.md`) and update the `## Revenue Model & PMF` section of `.planning/PROJECT.md` (payer, first-euro date + mechanism, current tier, verdict). Create the section when missing.
6. Render the verdict block and end with next actions (≤4 options, Rule 1): `[Run prove — build the evidence plan]`, `[Scope the MVP]`, `[Park this milestone]`, `[Revisit on <date>]`. On NO-REVENUE-PATH the first option is always the evidence plan, never "build anyway".

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
 PMF GATE — [project] / [milestone]
 Payer:            [name/role + budget source]
 First euro:       [date] via [mechanism]
 Evidence today:   [tier] — [counted facts, or "none"]
 Verdict:          PASS | EVIDENCE-PENDING (owner, due [date]) | NO-REVENUE-PATH
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

---

## mvp — smallest sellable version

Cut the milestone until what remains can be sold, not just shipped.

1. List everything the milestone currently promises (from ROADMAP/phase plan).
2. For each item ask: *would the named payer from the gate still pay if this were missing?* If yes, it is cut. Cuts are listed explicitly — a cut list is a deliverable, not a failure.
3. The surviving scope must be: usable by the payer without the builder in the room, chargeable through the named payment mechanism, and deliverable inside the current milestone window.
4. Write the result into the phase/milestone plan as `MVP scope:` + `Cut:` lists, and mirror the one-line MVP definition into the ledger entry. Hand the cut scope back to the normal build flow (GSD phase plan / Amp coordinator) — `ops-pmf` scopes, it does not build the product.

---

## prove — collect the evidence (the hands)

The gate without follow-through is just steering. `prove` turns a missing-evidence verdict into owned, dated work:

1. **Pick the cheapest test that can reach E2 within 14 days**, from this ladder (cheapest first):
   - Pre-sale / deposit offer to named prospects (a real price, a real payment link concept)
   - Paid pilot proposal (LOI or one-page paid-pilot draft)
   - Landing page + waitlist with a priced tier and a "pay deposit" step (signup alone stays E1; a deposit makes it E2)
   - Concierge MVP: the service delivered by hand to 1–3 paying users before any automation is built
   - Structured buyer interviews — only as a feeder for the tests above, never as the endpoint; interviews produce E1 at best
2. **Prepare every asset as a draft, in the repo or plugin data, ready for approval:**
   - Offer/pilot one-pager and LOI draft (Write)
   - Outreach drafts per named prospect (one draft → one approval → one send, Rule 5 — this skill never sends)
   - Landing/waitlist copy + build task, handed to `ops-marketing` via the Skill tool for execution after approval
   - Payment-test setup notes (test-mode payment link, price, what counts as a pass) — live payment setup is a money action and waits for explicit approval
3. **Write the evidence plan into the ledger**: test, owner (a name, not a team), deadline ≤ 14 days, target tier, pass threshold stated in counted units ("3 deposits of €X", "1 signed paid pilot") — never "good response".
4. Set the milestone verdict to EVIDENCE-PENDING with that deadline. A missed deadline flips it to NO-REVENUE-PATH at the next `review` — automatically, without a meeting about it.

Everything outbound or money-touching follows the house rules: drafts only, per-item approval, no spend, no send, no signature from this skill.

---

## ledger — the demand-evidence ledger

One ledger per project: `.planning/evidence/LEDGER.md` in the project repo (template: `references/ledger-template.md`). It records, per milestone: gate date, payer, first-euro date/mechanism, evidence entries (date, type, tier, counted fact, source link/file), evidence plan (test, owner, deadline, threshold), and current verdict.

Rules:

- Facts only: an entry names its source (a payment record, a signed file, a dashboard count). Opinions go in the gate notes, not the evidence list.
- The ledger is append-only for evidence; verdicts are updated in place with a date.
- `ops-revenue` numbers (MRR, charges) outrank ledger claims for money already flowing; the ledger is authoritative for *pre-revenue* evidence, which no other skill tracks.
- The `pmf-scout` agent may draft ledger updates from gathered signals; a human or coordinator confirms tier changes to E2/E3.

---

## review — milestone audit

1. Read ROADMAP.md + STATE.md + LEDGER.md.
2. For every open milestone: current tier, verdict, evidence-plan deadline status.
3. Apply the decision rule mechanically: E0/E1 + no live evidence plan (or deadline passed) → NO-REVENUE-PATH label on the milestone line in STATE.md and in the report.
4. Render one line per milestone: `[milestone] — [tier] — [verdict] — next evidence action or "parked"`. Owner-facing reports use the Dutch labels from `references/gate-questions-nl.md` ("geen verdienpad").
5. Feed the summary to whoever steers the build (Amp coordinator, GSD milestone audit, YOLO CFO sprint-ROI pass). `review` changes labels and priorities; it does not cancel work already approved by the owner — it surfaces it for the owner's decision.

---

## Integration

**With `ops-gtm`:** `ops-gtm plan` runs its four research agents as today; before the `launch` handoff prompt, it invokes `Skill("ops-pmf", args="gate <project>")`. A NO-REVENUE-PATH verdict replaces the launch handoff with the evidence plan handoff. `/gtm brief` gains one field from the gate: **Proof points** must cite ledger evidence or be marked `assumed`.

**In Claude Code (this plugin):** the skill lives at `claude-ops/skills/ops-pmf/`, the optional scout at `claude-ops/agents/pmf-scout.md`. No hooks: the gate fires by invocation (milestone start, `/gtm launch`, coordinator prompt), not by intercepting tools — a hook that blocks building would fight the operator; a labelled milestone does not.

**In Amp:** Amp reads the same SKILL.md format. Published as a workspace skill, coordinators run `gate` at every milestone start and `review` in their status cycle, writing to the same in-repo `.planning/` files. Because both hosts read and write the same ledger and STATE.md, there is one truth — the repo — and no PMF dashboard next to it.

**With GSD:** `.planning/PROJECT.md`'s `## Revenue Model & PMF` section is the gate's home; `gsd` phase plans inherit the milestone verdict. A phase inside a NO-REVENUE-PATH milestone is not planned further until the verdict changes.

---

## Plugin Rules compliance

- **Rule 0 — public repo**: examples use `your-project` and generic payers. Real payer names and evidence live in the *project's* repo/ledger, never in this plugin.
- **Rule 1 — ≤4 options** per `AskUserQuestion` call, everywhere above.
- **Rule 3 — never auto-skip**: every gate ends in an explicit verdict and an explicit next-action choice. "No evidence" is a verdict, not a skip.
- **Rule 5 — money and outbound need explicit confirmation**: this skill drafts offers, LOIs, outreach and payment tests; it never sends, charges, signs, or spends. Live payment links and ad spend are prepared as concepts and executed elsewhere after approval.

## Additional resources

- Ledger + PROJECT.md section templates: `references/ledger-template.md`
- The six questions and verdict labels in Dutch, for owner reports: `references/gate-questions-nl.md`
