#!/bin/bash
# Re-runs a failed CI run when every failed job never got a runner.
# Called by .github/workflows/ci-retry.yml with GH_REPO, RUN_ID and HEAD_SHA
# set; its tests are in dev/scripts/test_ci_retry.py.
set -euo pipefail

# The gate fails whenever another job does, so leave it out.
unstarted=$(gh api "repos/$GH_REPO/actions/runs/$RUN_ID/jobs" | jq '
  [.jobs[] | select(.name != "Unit Tests Gate" and .conclusion != "success" and .conclusion != "skipped")]
  | length > 0 and all((.runner_name // "") == "")')
if [[ "$unstarted" != true ]]; then
  echo "A job started and failed, or none is left to retry."
  exit 0
fi

# Runs of one PR share a concurrency group, so re-running an outdated one
# would cancel the newest.
current=$(gh pr list --limit 200 --json headRefOid | jq --arg sha "$HEAD_SHA" 'any(.headRefOid == $sha)')
if [[ "$current" != true ]]; then
  echo "No open PR has $HEAD_SHA as its head."
  exit 0
fi

gh run rerun "$RUN_ID" --failed
