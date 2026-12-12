#!/bin/bash
# Part of RenwayAiLab -- one-shot launcher invoked by the Freestyle
# Digest LaunchAgent at midnight Pacific, weekdays. NOT part of the
# research logic itself -- see tasks/FREESTYLE_DIGEST_TASK.md for
# that. This script only exists to give launchd a single,
# quotation-safe executable to call. Mirrors
# scripts/shell/momentum_scan_cron_run.sh's structure.
#
# Runs via local launchd, matching the same approach used for the
# momentum and swing sleeves -- local launchd fires at the
# OS level and does not depend on a remote scheduler's own
# queue/availability. A cloud-routine equivalent works too; this
# template defaults to local scheduling for that reason, same as the
# rest of this repo's automated tasks.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

BASE_PROMPT="Run tasks/FREESTYLE_DIGEST_TASK.md for today's cycle now, in full, per its own spec. This is a research-only task -- never call review_equity_order, place_equity_order, or any order-cancellation tool, regardless of what you find. Write operations/freestyle_ideas/<today's date>.md exactly as the task file's own Steps 1 and 5 specify (new file or appended update section). operations/ is gitignored (this repo is shared across more than one person's own account/deployment, so per-account research output stays local-only) -- do NOT commit or push this file; writing it locally is the complete end of this run."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 12 \
  --output-format text \
  >> "$LOGDIR/freestyle-digest-cron-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/freestyle-digest-cron-$STAMP.log"
