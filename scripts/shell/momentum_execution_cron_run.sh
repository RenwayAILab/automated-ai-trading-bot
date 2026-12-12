#!/bin/bash
# Part of RenwayAiLab -- one-shot launcher invoked by the Momentum Execution
# LaunchAgent twice each weekday during the trading day. NOT part of
# the trading logic itself -- see tasks/MOMENTUM_EXECUTION_TASK.md for that. This
# script only exists to give launchd a single, quotation-safe
# executable to call. Mirrors scripts/shell/swing_cron_run.sh's /
# scripts/shell/monitor_cron_run.sh's structure.
#
# Runs via local launchd rather than a cloud-scheduled routine --
# local launchd fires at the OS level and does not depend on a remote
# scheduler's own queue/availability.
#
# Fires at 6:50am and 12:15pm PT, deliberately spread apart from
# Swing's (7:20/11:50am) and Monitor's (6:40am/12:40pm) own fire times
# so the three pipelines' afternoon fires in particular don't cluster
# inside the same ~30-minute window -- each gets more of a fresh
# session window that way, since all three share one account-wide
# Claude usage/session budget. See config/plist/lab.renwayai.monitor.plist's
# own comment for the full picture across all three schedules.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

BASE_PROMPT="Run tasks/MOMENTUM_EXECUTION_TASK.md for this cycle now, in full, per its own spec -- Steps 4-9 (re-verify, risk enforcement, order review/execution, logging), consuming candidates from operations/pending/pending_proposals.jsonl. Read config/strategies/momentum_trade_rules.json and logs/jsonl/momentum/trade_log.jsonl fresh -- never cached, never assume unchanged from a prior cycle. You are authorized to place real live orders strictly under Step 6/Step 8's live-order gate -- only place one if every one of that gate's conditions genuinely holds this cycle; never place one otherwise, and never add, remove, or loosen any gate condition on your own judgment, and never change execution.mode or any other value in config/strategies/momentum_trade_rules.json yourself. Never read or touch config/strategies/swing_trade_rules.json, logs/jsonl/swing/trade_log_swing.jsonl, or operations/tests/dry_run_positions.json -- this pipeline stays fully decoupled from the other sleeves. Follow the file's own token/tool-call efficiency note (batch quote/historicals/fundamentals calls up to 10 symbols each, get_pnl_trade_history once per linked account, --batch mode for stop_loss.py/take_profit.py/conviction_trim.py/entry_gate.py/rank_candidates.py/position_sizing.py, targeted grep instead of a full Read on logs/jsonl/momentum/trade_log.jsonl, one Write per output file EXCEPT order lines and operations/pending/sells_today.json, which Step 9 requires writing immediately when placed/filled, not batched, since a crashed cycle could otherwise place a live order and lose it from the log entirely if that write is deferred -- see that step's own note). Follow Step 9's logging exactly: append to logs/jsonl/momentum/trade_log.jsonl (always ending with exactly one cycle_summary line even if nothing happened, even on a quiet cycle where zero orders were placed) and fully regenerate logs/md/momentum/trade_log_recent.md. logs/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs stay local-only -- do NOT commit or push them; writing the files locally is the complete end of this cycle."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 12 \
  --output-format text \
  >> "$LOGDIR/momentum-execution-cron-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/momentum-execution-cron-$STAMP.log"
