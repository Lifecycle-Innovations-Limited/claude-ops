# claude-ops plugin rules

Claude Code does **not** load this file as plugin context. Standing rules live in
`skills/ops-rules/SKILL.md` (loaded by every ops skill preamble and a SessionStart hook).

- Rules 0–18: `skills/ops-rules/SKILL.md` (Rule 18: steer every project toward profit)
- Agents in `agents/` do not load ops-rules. The `SubagentStart` hook gives every
  subagent a one-line Rule 18 pointer, and each agent file ends with a short copy
  of the rule under "Profit steering — ops-rules Rule 18" for harnesses without
  that hook. Edit all copies together.
- gog CLI syntax: `skills/ops-rules/references/cli.md`
- Deploy-fix / credit-pool: `skills/ops-rules/references/internals.md`
- Hermes fallbacks: `hermes-plugin/RUNTIME.md`
