#!/bin/bash
# Part of RenwayAiLab -- one-shot launcher invoked by the swing
# LaunchAgent at each scheduled cycle time during trading hours. NOT
# part of the trading logic itself -- see tasks/SWING_TASK.md for that. This
# script only exists to give launchd a single, quotation-safe
# executable to call. Report generation is a separate script/LaunchAgent
# (scripts/shell/daily_report_run.sh / config/plist/lab.renwayai.daily-report.plist),
# decoupled from the last trading cycle of the day so a late/failed
# report run never depends on which cycle happened to run last.
#
# Fires at 7:20am and 11:50am PT, deliberately spread apart from
# Momentum Execution's (6:50am/12:15pm) and Monitor's (6:40am/12:40pm)
# own fire times so the three pipelines' afternoon fires in particular
# don't cluster inside the same ~30-minute window -- each gets more of
# a fresh session window that way, since all three share one
# account-wide Claude usage/session budget. See
# config/plist/lab.renwayai.monitor.plist's own comment for the full
# picture across all three schedules.
#
# Ongoing weekday schedule (not a bounded trial) --
# the LaunchAgent's own StartCalendarInterval entries are Weekday-based
# so this recurs indefinitely without date entries needing to be added
# by hand. config/strategies/swing_trade_rules.json execution.mode may be 'dry_run' or
# 'live' at any given time; this script never assumes which -- that's
# entirely tasks/SWING_TASK.md's own live-order gate's call, re-evaluated
# fresh every cycle.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

BASE_PROMPT="Run tasks/SWING_TASK.md for this cycle now, in full, per its own spec -- including its own 'Token/tool-call efficiency' note near the top (batch get_equity_quotes/get_equity_historicals/get_equity_fundamentals up to 10 symbols per call instead of one call per candidate, call get_pnl_trade_history once per linked account instead of once per candidate, use --batch mode for scripts/python/stop_loss.py/take_profit.py/conviction_filter.py instead of one Bash call per symbol per script, use targeted grep instead of a full Read on logs/jsonl/swing/trade_log_swing.jsonl, one Write per output file per cycle EXCEPT order lines and operations/pending/sells_today.json, which Step 5 requires writing immediately when placed/filled, not batched, since a crashed cycle could otherwise place a live order and lose it from the log entirely if that write is deferred -- see that step's own note) -- a token-usage audit found a full cycle STILL costing 10-13% of the operator's session budget even after the API-batching fixes alone, because per-symbol script invocations (stop_loss.py/take_profit.py/conviction_filter.py) were still one Bash call each -- turn count drives cost roughly quadratically since every extra turn resends the accumulated conversation. Read config/strategies/swing_trade_rules.json and logs/jsonl/swing/trade_log_swing.jsonl fresh -- never cached, never assume unchanged from a prior cycle. Follow tasks/SWING_TASK.md's own live-order gate exactly, using whatever config/strategies/swing_trade_rules.json execution.mode actually is this cycle -- only place a real order if every one of that gate's conditions genuinely holds; never place one otherwise, and never change execution.mode, starting_capital_usd_confirmed_by_deposit, or any other value in config/strategies/swing_trade_rules.json/config/strategies/momentum_trade_rules.json yourself. Do not touch config/strategies/momentum_trade_rules.json, operations/pending/pending_proposals.jsonl, or logs/jsonl/momentum/trade_log.jsonl -- this is the swing sleeve only, fully separate from the momentum pipeline. After logging this cycle to logs/jsonl/swing/trade_log_swing.jsonl and regenerating logs/md/swing/trade_log_swing_recent.md, always append a cycle_summary line even if nothing meaningful happened this cycle (e.g. market data temporarily unavailable) -- never skip the log write entirely. logs/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs stay local-only -- do NOT commit or push them; writing the files locally is the complete end of this cycle."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 8 \
  --output-format text \
  >> "$LOGDIR/swing-cron-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/swing-cron-$STAMP.log"
