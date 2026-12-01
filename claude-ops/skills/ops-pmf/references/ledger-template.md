# Demand-Evidence Ledger — templates for ops-pmf

Copy the ledger into the project repo at `.planning/evidence/LEDGER.md` and the
section into `.planning/PROJECT.md`. Keep both in the repo: they are the shared
truth for Claude Code, Amp coordinators, and GSD phase work.

---

## `.planning/evidence/LEDGER.md`

```markdown
# Demand Evidence — [project]

One line per milestone. Evidence entries are append-only; verdicts update in place.

## [milestone name]

- Payer: [name/role — budget source — what they stop paying for instead]
- First euro: [date] via [payment mechanism]
- Evidence tier: E0 | E1 | E2 | E3
- Verdict: PASS | EVIDENCE-PENDING | NO-REVENUE-PATH (gate run: [date])

### Evidence (counted facts only, each with a source)

| Date | Type | Tier | Fact | Source |
| ---- | ---- | ---- | ---- | ------ |
| [date] | deposit | E2 | 3 deposits of €[X] paid | [payment record / file] |
| [date] | waitlist | E1 | 41 signups, 0 deposits | [dashboard / export] |

### Evidence plan (only while verdict is EVIDENCE-PENDING)

- Test: [cheapest test that can reach E2]
- Owner: [one named person]
- Deadline: [date, ≤ 14 days from the gate]
- Pass threshold: [counted units — e.g. "3 deposits", "1 signed paid pilot"]

### Gate notes

- [date] [question # / answer / UNANSWERED markers]
```

---

## `.planning/PROJECT.md` — section `## Revenue Model & PMF`

Dutch owner reports use the heading `## Verdienmodel & PMF` with the same fields.

```markdown
## Revenue Model & PMF

- Who pays: [name/role + budget source]
- First euro: [date] via [mechanism]
- Price: [amount + unit — per month / per seat / per order]
- Demand evidence: E[tier] — [one line of counted facts; source = .planning/evidence/LEDGER.md]
- Gate verdict: PASS | EVIDENCE-PENDING (owner, due [date]) | NO-REVENUE-PATH
- Smallest sellable version: [one line — full scope/cut list lives in the milestone plan]
```

---

## Milestone line suffix in `.planning/STATE.md`

Append to the milestone's status line so any reader (human, coordinator, audit)
sees the verdict without opening the ledger:

```
[milestone] — in progress · PMF: PASS
[milestone] — building · PMF: EVIDENCE-PENDING (due [date])
[milestone] — parked · PMF: NO-REVENUE-PATH
```
