#!/bin/bash
# Runs the live evals of the AI features and prints their reports.
#
# Usage:
#   ANTHROPIC_API_KEY=... OPENROUTER_API_KEY=... dev/scripts/ai-eval.sh [provider:model ...]
#
# With no arguments each feature is read by the model it ships with, for every
# provider whose key is set. With arguments those models are compared instead,
# e.g. `openrouter:openai/gpt-6-luna anthropic:claude-opus-5-5`.
# AI_EVAL_RUNS sets how many times each case is read (default 3).
# See dev/fixtures/ai-eval/README.md.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
if [ -z "${ANTHROPIC_API_KEY:-}${OPENROUTER_API_KEY:-}" ] && [[ " $* " != *" appleIntelligence:system "* && " $* " != *" appleIntelligence:ocr "* ]]; then
  echo "set ANTHROPIC_API_KEY and/or OPENROUTER_API_KEY" >&2
  exit 2
fi
configs=$(IFS=,; echo "$*")
rm -rf "$root/dev/fixtures/ai-eval/reports"

# xcodebuild hands variables prefixed TEST_RUNNER_ to the tests, unprefixed.
TEST_RUNNER_AI_EVAL_CONFIGS=$configs \
TEST_RUNNER_AI_EVAL_RUNS=${AI_EVAL_RUNS:-3} \
TEST_RUNNER_AI_EVAL_ANTHROPIC_KEY=${ANTHROPIC_API_KEY:-} \
TEST_RUNNER_AI_EVAL_OPENROUTER_KEY=${OPENROUTER_API_KEY:-} \
  "$root/dev/scripts/sim-test.sh" any -only-testing:ActualiTests/ReceiptImportEvalTests -only-testing:ActualiTests/TransactionEntryEvalTests -only-testing:ActualiTests/AskActualiEvalTests -only-testing:ActualiTests/RuleSuggestionEvalTests -only-testing:ActualiTests/PayeeCleanupEvalTests -only-testing:ActualiTests/UnusualSpendingEvalTests -only-testing:ActualiTests/SmartInboxEvalTests -only-testing:ActualiTests/MonthlyReviewEvalTests -only-testing:ActualiTests/StatementReconcileEvalTests >"${TMPDIR:-/tmp}/ai-eval.log" 2>&1
status=$?

if ! cat "$root"/dev/fixtures/ai-eval/reports/*.md 2>/dev/null; then
  echo "no report was written; see ${TMPDIR:-/tmp}/ai-eval.log" >&2
  exit 1
fi
exit $status
