#!/bin/bash
# Part of RenwayAiLab -- post-close, watchlist-maintenance-only launcher
# for the swing sleeve. Fires once per weekday AFTER the regular session closes
# (1:00pm PT / 4:00pm ET), to flag breakouts whose volume spike builds
# mostly in the final trading hour -- the two regular scheduled cycles
# (7:20am and 11:50am PT, see lab.renwayai.swing.plist) check
# volume at most ~1 hour before close, so a late-session surge can
# clear signal_thresholds.long_volume_spike_multiple only after both
# checks have already run and logged "not triggered" for the day.
# Validated against a real case where a candidate's volume ratio
# crossed the required threshold only in the final trading hour,
# genuinely missed by both regular checks despite a real same-day move.
#
# Runs tasks/SWING_TASK.md Step 0 (load state) and Step 2a ONLY (flag new
# breakouts using today's now-fully-settled volume, then process the
# existing breakout-pullback watchlist) -- deliberately skips Step 1
# (position monitoring/exits -- no order could fill after hours
# anyway, and tasks/MONITOR_TASK.md's own intraday sell-only checks already
# cover this during market hours), Step 2b/2c/2d (short side, conviction
# filter, wash-sale guard -- no point scoring a buy decision that won't
# execute tonight; the next real cycle re-runs these fresh regardless),
# and Step 3/3a/4 (capacity, sizing, rotation, execution -- no new
# position is ever opened by this job). This updates
# operations/watchlist/swing_breakout_watchlist.json only -- the
# earliest a flag made here can turn into a real buy is the next
# scheduled cycle's own 2a.2/2c/2d/3/4 pass, once a qualifying pullback
# develops; this job itself never executes an order.
# NOT part of the trading logic itself -- this script only exists to
# give launchd a single, quotation-safe executable to call.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

BASE_PROMPT="Run a WATCHLIST-ONLY partial cycle of tasks/SWING_TASK.md now -- NOT a full Step 0-4 cycle. Read config/strategies/swing_trade_rules.json and logs/jsonl/swing/trade_log_swing.jsonl fresh (never cached). Scope, precisely:

1. Step 0 -- load state as normal (today's date, swing-owned book via get_equity_positions-or-dry-run-positions per execution.mode, momentum-owned symbols for cross_sleeve_guard). Skip Step 0's market-conditions sub-step entirely (Step 2a.1 doesn't need it, and it's already been read twice today by the regular cycles).
2. Step 2a.1 -- flag new breakout candidates, exactly per spec: pull the long watchlist + supplementary market scan, apply universe filters, test price-move + volume-spike (both required) using TODAY's now-fully-settled get_equity_fundamentals volume (the regular session closed at 1:00pm PT / 4:00pm ET, over 3 hours ago by the time this job runs -- today's volume field is the real, final day total, not a partial intraday read) against average_volume_30_days. This is the exact gap this job exists to close: both of today's regular scheduled cycles (7:20am and 11:50am PT) check volume at most ~1 hour before close, so a breakout whose volume spike builds mostly in the final trading hour can clear the 1.5x bar only after both of today's regular checks already ran and logged 'not triggered' -- this job re-checks with the complete day's data. Add every newly-triggered symbol to operations/watchlist/swing_breakout_watchlist.json exactly as 2a.1 specifies (breakout_high from today's real intraday high via 5minute bars, not today's close -- same rule as any other 2a.1 run).
3. Step 2a.2 -- process the full existing watchlist (settled-high backfill, breakout_pullback.py --batch, update/remove entries) exactly per spec, using today's own now-final volume for every candidate's current_volume input (this is correctly a 'later cycle today' under tasks/SWING_TASK.md Step 2.0's volume-baseline sourcing rule, same as the 11:50am cycle).
4. Stop there. Do NOT run Step 1 (position monitoring/exits), Step 2b/2c/2d (short side, conviction_filter, wash-sale guard), or Step 3/3a/4 (capacity, sizing, rotation, execution) -- this job never places or reviews an order, and never touches any open position. Any candidate that 2a.2 flags as triggered (enter_pullback) here is deliberately left for the next REAL scheduled cycle's own 2c/2d/3/4 pass to size and buy -- do not attempt to buy anything from this job.

Log this clearly as a distinct partial-cycle type so it's never confused with a full signal/sizing cycle when read back later: a top-level entry with \"stage\": \"watchlist_only_run_note\", \"cycle_type\": \"watchlist_only\", plus candidates_considered/new_breakout_flags/watchlist_candidates_processed/watchlist_triggers counts and a plain-English note. Do NOT log a normal \"cycle_summary\" line (that implies a full Step 0-4 cycle ran, which would mislead the daily report's cycle-counting). After logging to logs/jsonl/swing/trade_log_swing.jsonl and regenerating logs/md/swing/trade_log_swing_recent.md -- if nothing new triggered, still log the watchlist_only_run_note, never skip the log write entirely. logs/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs stay local-only -- do NOT commit or push these files; writing them locally is the complete end of this run."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 4 \
  --output-format text \
  >> "$LOGDIR/swing-watchlist-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/swing-watchlist-$STAMP.log"
