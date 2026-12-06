#!/usr/bin/env bash
# run-all.sh — Runs all claude-ops test suites and reports pass/fail
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"

total_pass=0
total_fail=0
failed_suites=()

run_suite() {
  local script="$1"
  local name
  name=$(basename "$script")

  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "Suite: $name"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  local runner=bash
  if [[ "$script" == *.mjs ]]; then runner=node; fi
  if "$runner" "$script"; then
    echo "[ PASS ] $name"
    total_pass=$((total_pass+1))
  else
    echo "[ FAIL ] $name"
    total_fail=$((total_fail+1))
    failed_suites+=("$name")
  fi
  echo ""
}

echo ""
echo "claude-ops Test Suite"
echo "Running from: $TESTS_DIR"
echo ""

run_suite "$TESTS_DIR/test-skills-lint.sh"
run_suite "$TESTS_DIR/test-agents-lint.sh"
run_suite "$TESTS_DIR/test-compact-discovery.sh"
run_suite "$TESTS_DIR/test-mixforge-run.sh"
run_suite "$TESTS_DIR/test-bin-scripts.sh"
run_suite "$TESTS_DIR/test-agent-dash-fleet.mjs"
run_suite "$TESTS_DIR/test-ops-credentials.sh"
run_suite "$TESTS_DIR/test-gog-account.sh"
run_suite "$TESTS_DIR/test-ops-ci.sh"
run_suite "$TESTS_DIR/test-ops-speedup.sh"
run_suite "$TESTS_DIR/test-ops-mac-maintenance.sh"
run_suite "$TESTS_DIR/test-speedup-skill-invocation.sh"
run_suite "$TESTS_DIR/test-ops-update-stale-clone.sh"
run_suite "$TESTS_DIR/test-ops-update-downgrade-guard.sh"
run_suite "$TESTS_DIR/test-skill-update-gate.sh"
run_suite "$TESTS_DIR/test-task-reminder-concurrency.sh"
run_suite "$TESTS_DIR/test-companion-cli-sync.sh"
run_suite "$TESTS_DIR/test-ops-status.sh"
run_suite "$TESTS_DIR/test-pid-performance-monitor.sh"
run_suite "$TESTS_DIR/test-run-pressure-monitor-if-needed.sh"
run_suite "$TESTS_DIR/test-hooks.sh"
run_suite "$TESTS_DIR/test-ops-rules-context.sh"
run_suite "$TESTS_DIR/test-ops-verdict-ranking.sh"
run_suite "$TESTS_DIR/test-specialist-agent-swap.sh"
run_suite "$TESTS_DIR/test-rotate-cliproxy-integration.sh"
run_suite "$TESTS_DIR/test-cliproxy-heal.sh"
run_suite "$TESTS_DIR/test-model-args.sh"
run_suite "$TESTS_DIR/test-account-recovery.sh"
run_suite "$TESTS_DIR/test-claude-invoke.sh"
run_suite "$TESTS_DIR/test-staged-enrollment.sh"
run_suite "$TESTS_DIR/test-coordination-provisioning.sh"
run_suite "$TESTS_DIR/test-post-update-migrate-sentinel.sh"
run_suite "$TESTS_DIR/test-post-update-migrate-current-guard.sh"
run_suite "$TESTS_DIR/test-migrate-launchctl-domain-isolation.sh"
run_suite "$TESTS_DIR/test-template.sh"
run_suite "$TESTS_DIR/test-claude-md.sh"
run_suite "$TESTS_DIR/test-plugin-validate.sh"
run_suite "$TESTS_DIR/test-hermes-plugin.sh"
run_suite "$TESTS_DIR/test-crsproxy-reauth.sh"
run_suite "$TESTS_DIR/test-no-secrets.sh"
run_suite "$TESTS_DIR/test-pii-gate-fires.sh"
run_suite "$TESTS_DIR/test-pii-filename-paths.sh"
run_suite "$TESTS_DIR/test-pre-commit-hook-blocks.sh"
run_suite "$TESTS_DIR/test-pii-metadata-gate.sh"
run_suite "$TESTS_DIR/test-pii-github-comment-suppressions.sh"
run_suite "$TESTS_DIR/test-aws-oidc-workflow.sh"
run_suite "$TESTS_DIR/test-agent-teams.sh"
run_suite "$TESTS_DIR/test-pocket-env-broker.sh"
run_suite "$TESTS_DIR/test-ops-pocket-notify.sh"
run_suite "$TESTS_DIR/test-ops-inbox-progressive.sh"
run_suite "$TESTS_DIR/test-ops-inbox-contract-mutations.sh"
run_suite "$TESTS_DIR/test-ops-inbox-remote-snapshot-isolation.sh"
run_suite "$TESTS_DIR/test-ops-desk-outbound-gate.sh"
run_suite "$TESTS_DIR/test-skills-no-token-consent.sh"
run_suite "$TESTS_DIR/test-ops-inbox-zero.sh"
run_suite "$TESTS_DIR/test-ops-inbox-email-forgotten-debt.sh"
run_suite "$TESTS_DIR/test-ops-inbox-answered-thread.sh"
run_suite "$TESTS_DIR/test-ops-inbox-email-watermark.sh"
run_suite "$TESTS_DIR/test-ops-inbox-scan-arg-parse.sh"
run_suite "$TESTS_DIR/test-ops-inbox-parent-autodraft.sh"
run_suite "$TESTS_DIR/test-ops-inbox-parent-session.sh"
run_suite "$TESTS_DIR/test-ops-inbox-parent-heartbeat.sh"
run_suite "$TESTS_DIR/test-ops-wa-accounts.sh"
run_suite "$TESTS_DIR/test-ops-daemon-manager.sh"
run_suite "$TESTS_DIR/test-daemon-monitor-only.sh"
run_suite "$TESTS_DIR/test-ops-daemon-failures.sh"
run_suite "$TESTS_DIR/test-mjs-imports.mjs"
run_suite "$TESTS_DIR/test-ops-daemon-user-bus.sh"
run_suite "$TESTS_DIR/test-ops-package.sh"
run_suite "$TESTS_DIR/test-safety-hooks.sh"
run_suite "$TESTS_DIR/outbound-guard/run.sh"
run_suite "$TESTS_DIR/test-mcp-fixer-infra-guard.sh"
run_suite "$TESTS_DIR/test-mcp-watchdog-probe-credential.sh"
run_suite "$TESTS_DIR/test-deploy-fix-hooks.sh"
run_suite "$TESTS_DIR/test-deploy-fix-fleet.sh"
run_suite "$TESTS_DIR/test-cloudflare-dns-lib.sh"
run_suite "$TESTS_DIR/test-ops-dns-provision.sh"
run_suite "$TESTS_DIR/test-ops-marketing-dash-brand-isolation.sh"
run_suite "$TESTS_DIR/test-ops-dash-portfolio-counts.sh"
run_suite "$TESTS_DIR/test-ops-dash-ci-probe.sh"
run_suite "$TESTS_DIR/test-ops-release-contract.sh"
run_suite "$TESTS_DIR/test-aws-audit-date.sh"
run_suite "$TESTS_DIR/test-ops-revenue-baseline.sh"
run_suite "$TESTS_DIR/test-revenue-baseline-differential.mjs"
run_suite "$TESTS_DIR/test-ops-release-changelog-heading.sh"
run_suite "$TESTS_DIR/test-ops-release-pr-sweep.sh"
run_suite "$TESTS_DIR/test-ops-release-skipping.sh"
run_suite "$TESTS_DIR/../templates/statusline/tests/run-tests.sh"
run_suite "$TESTS_DIR/test-registry-schema-skills.sh"
run_suite "$TESTS_DIR/test-ops-external-registry-classification.sh"
run_suite "$TESTS_DIR/test-parity-check.sh"
run_suite "$TESTS_DIR/test-ops-update-parity.sh"
run_suite "$TESTS_DIR/test-research-skills.sh"
run_suite "$TESTS_DIR/test-parity-docs.sh"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "SUMMARY"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Suites passed: $total_pass"
echo "  Suites failed: $total_fail"

if (( total_fail > 0 )); then
  echo ""
  echo "Failed suites:"
  for s in "${failed_suites[@]}"; do
    echo "  - $s"
  done
  echo ""
  exit 1
fi

echo ""
echo "All suites passed."
exit 0
