# Cost and decision baseline: claude-ops (R8)

Internal value path. Nobody pays for this project, so this file records the structure of the agent-cost baseline and the logged profit-steering decisions. It makes no revenue or savings claim.

Values in this file use three forms:

- A number: a measured value that is public.
- `Measured privately (NEX-379)`: a value that was measured and is kept in the restricted record, not in this repository.
- `UNKNOWN`: a value that has not been measured. It is never estimated and never treated as zero.

## Scope

- Project key: Amp project `claude-ops`, repository `Lifecycle-Innovations-Limited/claude-ops`.
- Cohort: the nine unarchived project threads created from 2026-12-01 11:23 UTC through 2026-12-02 01:35 UTC.
- Method: Amp `get_usage` read per thread, summed over the cohort.
- Status: draft readings. The first formal one-project checkpoint is 2026-12-09 and is reviewed before any claim of savings.

## Agent cost per period

These readings are cumulative snapshots; their difference measures change for the same cohort between reads.

| Read (UTC)                   | Coverage               | Agent cost                   | Requests                     | Runtime                      |
| ---------------------------- | ---------------------- | ---------------------------- | ---------------------------- | ---------------------------- |
| 2026-12-02 08:36:55 to 08:38 | cohort, 9 of 9 threads | Measured privately (NEX-379) | Measured privately (NEX-379) | Measured privately (NEX-379) |
| 2026-12-03 07:01             | cohort, 9 of 9 threads | Measured privately (NEX-379) | Measured privately (NEX-379) | Measured privately (NEX-379) |

Project threads created after the cohort window are read separately and are not part of the cohort change.

## Not covered

| Field                                                                 | Value   |
| --------------------------------------------------------------------- | ------- |
| Provider-side cost outside Amp                                        | UNKNOWN |
| Work for this project done in other projects' threads                 | UNKNOWN |
| Fleet coordination share                                              | UNKNOWN |
| Archived threads                                                      | UNKNOWN |
| Cost per accepted outcome (per-pull-request attribution is not available) | UNKNOWN |
| Contribution margin                                                   | UNKNOWN |
| Revenue                                                               | UNKNOWN |
| First euro (no outside party on this path)                            | UNKNOWN |

## Logged profit-steering decisions

| Date       | Decision                                                                                                  | Expected money effect | Source                 |
| ---------- | --------------------------------------------------------------------------------------------------------- | --------------------- | ---------------------- |
| 2026-12-02 | New feature priority is parked while the M1 verdict is NO-REVENUE-PATH; work already authorized continues | UNKNOWN               | `LEDGER.md` gate notes |
| 2026-12-02 | Any savings claim must be a measured internal cost reduction against this baseline, not revenue           | UNKNOWN               | `REQUIREMENTS.md` R8   |

## Accepted outcomes in the same interval

No fully accepted outcome with a per-outcome cost exists yet. A merge alone is not acceptance.
