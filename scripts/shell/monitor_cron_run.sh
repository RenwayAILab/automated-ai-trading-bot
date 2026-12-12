#!/bin/bash
# Part of RenwayAiLab -- one-shot launcher invoked by the monitor-only
# LaunchAgent every ~15 minutes during trading hours. NOT part of the
# trading logic itself -- see tasks/MONITOR_TASK.md for that. This script
# only exists to give launchd a single, quotation-safe executable to
# call. Deliberately mirrors scripts/shell/swing_cron_run.sh's structure, but
# points at the lightweight sell-only spec and uses a smaller budget
# since a monitor tick never scans a watchlist, never searches news,
# and never sizes a new entry.
#
# The budget cap (--max-budget-usd below) needs enough headroom to
# cover a heavy cycle -- a position count on the high side, same-day
# entries needing the extra today's-own-developing-high intraday pull
# (see Step 3's folding-in logic), or a half-day early close -- all the
# way through Step 4's log-write. A cycle that exhausts the budget
# mid-run can still have placed a live order before dying without ever
# reaching the log-write step, leaving an unlogged order on the broker
# with no record of why -- see tasks/MONITOR_TASK.md Step 4's own note
# on writing order lines immediately for the actual fix to that gap
# (raising this budget only gives a normal/heavy cycle more room before
# hitting it, it doesn't close the gap itself).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

BASE_PROMPT="Run tasks/MONITOR_TASK.md for this cycle now, in full, per its own spec -- it is fully self-contained; do NOT open tasks/MOMENTUM_EXECUTION_TASK.md or tasks/SWING_TASK.md this cycle, tasks/MONITOR_TASK.md's own text is the complete and authoritative spec for every check this cycle runs. Read config/strategies/momentum_trade_rules.json and config/strategies/swing_trade_rules.json fresh -- never cached, never assume unchanged from a prior cycle. This cycle is SELL-SIDE ONLY across both sleeves: never open a new position, never top up, never scan for signals, never run rotation or conviction-trim -- only stop-loss, take-profit, and (swing) time-exit checks on positions already open. Follow each sleeve's own live-order gate exactly, using whatever that sleeve's own risk-rules file says execution.mode actually is this cycle -- only place a real order if every one of that gate's conditions genuinely holds; never place one otherwise, and never change execution.mode, starting_capital_usd_confirmed_by_deposit, dry_run_trial_end_date, or any other value in config/strategies/momentum_trade_rules.json/config/strategies/swing_trade_rules.json yourself. Follow tasks/MONITOR_TASK.md Step 4's logging policy exactly: write logs/jsonl/momentum/trade_log.jsonl/logs/jsonl/swing/trade_log_swing.jsonl, and both logs/md/momentum/trade_log_recent.md/logs/md/swing/trade_log_swing_recent.md every cycle regardless, even on a quiet tick where every check came back hold_monitor across both sleeves. logs/ and operations/ are gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs and state stay local-only -- do NOT commit or push them; writing the files locally is the complete end of this step.

Token-efficiency requirements for this cycle (a quiet tick was measured burning 5-8 million tokens, almost entirely avoidable overhead, not the actual position checks): (1) logs/jsonl/momentum/trade_log.jsonl and logs/jsonl/swing/trade_log_swing.jsonl are large and grow daily -- when a step needs a symbol's recent history (ownership split, most-recent take-profit-tier/52wk-exit-fired lookup, sell-reentry-lock, wash-sale window), use a targeted shell search (e.g. grep '\"symbol\": \"<SYM>\"' logs/jsonl/momentum/trade_log.jsonl | tail -N, or grep -c/grep -B/-A as needed) via Bash instead of the Read tool on the whole file -- never Read either file in full this cycle. (2) Pull get_equity_quotes ONCE for every symbol you need this cycle (one call, all symbols) and get_equity_positions ONCE, and reuse those results for every sleeve's checks rather than re-fetching per symbol or per sleeve. (3) Write each output file (logs/jsonl/momentum/trade_log.jsonl append, logs/jsonl/swing/trade_log_swing.jsonl append, logs/md/momentum/trade_log_recent.md, logs/md/swing/trade_log_swing_recent.md) with ONE Write/Edit call per file covering everything this cycle has to say, not one call per log line or per section -- EXCEPT order lines and operations/pending/sells_today.json, which tasks/MONITOR_TASK.md Step 4 requires writing immediately when placed/filled, not batched into that one call, since a crashed cycle could otherwise place a live order and lose it from the log entirely if that write is deferred (see that step's own note). (4) Open tasks/MONITOR_TASK.md exactly once this cycle and never tasks/MOMENTUM_EXECUTION_TASK.md/SWING_TASK.md at all -- tasks/MONITOR_TASK.md's own text is self-contained and authoritative for this cycle -- and do not re-read config/strategies/momentum_trade_rules.json/config/strategies/swing_trade_rules.json a second time once you've read them fresh at the start. (5) Use scripts/python/stop_loss.py and scripts/python/take_profit.py's --batch mode (reads a JSON array of positions from stdin, one Bash call for every position that needs a check this cycle) instead of one Bash call per symbol per script -- this was still measured costing 5-8M tokens/cycle after the other fixes here, because turn count drives cost roughly quadratically (every extra turn resends the accumulated conversation). See tasks/MONITOR_TASK.md's own token-efficiency note or either script's docstring for the exact JSON shape -- verified byte-identical to the single-position CLI mode. None of this changes what gets checked, triggered, or logged -- it only changes how many tool calls and how much file content it takes to get there."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 8 \
  --output-format text \
  >> "$LOGDIR/monitor-cron-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/monitor-cron-$STAMP.log"
