#!/bin/bash
# Part of RenwayAiLab -- one-shot launcher invoked by the Momentum Scan
# LaunchAgent at 1:00am PT weekdays, in the very early morning of each
# trading day itself. NOT part of the trading logic itself -- see
# tasks/MOMENTUM_SCAN_TASK.md for that. This script only exists to give launchd a
# single, quotation-safe executable to call. Mirrors
# scripts/shell/swing_cron_run.sh's / scripts/shell/monitor_cron_run.sh's structure.
#
# Runs via local launchd rather than a cloud-scheduled routine --
# local launchd fires at the OS level and does not depend on a remote
# scheduler's own queue/availability.
#
# Scheduled in the early morning rather than during the day specifically
# to keep this run's own research work clear of the shared account-wide
# Claude session budget that tasks/SWING_TASK.md's and
# tasks/MONITOR_TASK.md's first cycles compete for within the first
# couple hours after market open. See tasks/MOMENTUM_SCAN_TASK.md's own
# header for the accepted same-day-reactivity tradeoff this creates.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

BASE_PROMPT="Run tasks/MOMENTUM_SCAN_TASK.md for this cycle now, in full, per its own spec -- Steps 0-3 only (screening and thesis synthesis). Never call review_equity_order, place_equity_order, or any cancel/order tool, and never check execution.mode -- those belong to Momentum Execution. Read config/strategies/momentum_trade_rules.json fresh -- never cached, never assume unchanged from a prior cycle. Follow the file's own token/tool-call efficiency note (batch get_equity_historicals/get_equity_fundamentals into calls of up to 10 symbols each). Write operations/pending/pending_proposals.jsonl exactly as Step 3 specifies (full overwrite, screened/thesis/summary lines), even on a day the market is closed (Step 0's overwrite-and-stop case) or a day with zero long theses. operations/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account pending-proposal state stays local-only -- do NOT commit or push this file; writing it locally is the complete end of this cycle, and Momentum Execution's later cycle on the SAME machine reads it directly off disk."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 8 \
  --output-format text \
  >> "$LOGDIR/momentum-scan-cron-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/momentum-scan-cron-$STAMP.log"
