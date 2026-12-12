#!/bin/bash
# Part of RenwayAiLab -- VIX-only sampler, supporting a "buy big when
# VIX is elevated for the day" rule.
# Fires every 30 minutes during regular market hours, independent of
# the normal 2x/day Momentum Execution / swing cycles, because a brief intraday
# VIX spike can fall entirely between those cycles and never be seen
# otherwise -- validated against a real case where VIX spiked and
# reverted within about 25 minutes, entirely between two scheduled
# checks.
#
# This script does NOT trade and does NOT run any task spec -- it only
# checks VIX and maintains operations/pending/vix_buy_big_state.json,
# a small daily state file read (never written) by tasks/MOMENTUM_EXECUTION_TASK.md
# Step 7 and tasks/SWING_TASK.md Step 5 to decide whether to size today's
# buys off config/strategies/momentum_trade_rules.json's volatility_opportunism.vix_buy_big
# boosted table instead of the normal one. "Sticky for the day": once
# touched_today is set true, it stays true regardless of where VIX
# goes afterward, and the whole file resets naturally at midnight
# (tomorrow's date no longer matches today's state, so the real task
# cycles correctly see a fresh, untouched day without this script
# needing to do anything explicit at rollover).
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

# config/local/setup.json's TZ field (default America/Los_Angeles) -- used below for
# "today's date", not for this file's own scheduling (see README.md).
DEPLOY_TZ=$(python3 -c "import json; print(json.load(open('config/local/setup.json')).get('TZ','America/Los_Angeles'))" 2>/dev/null || echo "America/Los_Angeles")

BASE_PROMPT="Run a VIX-only check, NOT a trading cycle -- no task spec, no positions, no orders. Read config/strategies/momentum_trade_rules.json's volatility_opportunism.vix_buy_big fresh (vix_threshold, state_file path). If enabled is false, do nothing and exit. Otherwise:

1. Get today's date (TZ='$DEPLOY_TZ' date +'%Y-%m-%d').
2. Pull VIX's current level: get_indexes with symbols='VIX' to resolve the instrument id (cache nothing -- re-resolve fresh in case it ever changes), then get_index_quotes with that id for the current value.
3. Read state_file (operations/pending/vix_buy_big_state.json) if it exists. If its own 'date' field is NOT today's date, treat it as a fresh day regardless of its prior contents -- today starts with touched_today: false (this is how the daily reset works, no explicit midnight job needed).
4. Compute touched_today: true if today's state file (after the date-rollover check above) already had touched_today true, OR if this cycle's own fresh VIX reading is >= vix_threshold.
5. Track max_vix_today as the max of today's prior max_vix_today (or 0 if a fresh day) and this cycle's own reading.
6. Write state_file (create operations/pending/ if needed) as exactly: {\"date\": \"<today>\", \"touched_today\": <bool>, \"max_vix_today\": <float>, \"last_checked_value\": <this cycle's VIX reading>, \"last_checked_time\": \"<TZ=America/Chicago date +%H:%M:%S>\"} -- always overwrite the whole file, never append, even when VIX is below vix_threshold and touched_today is false (the common case) -- the file's own last_checked fields are the only record this sampler ran at all. operations/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account state stays local-only -- do NOT commit or push this file; writing it locally is the complete end of this cycle.

If VIX quote data is temporarily unavailable, do not guess or carry forward a stale value as if it were fresh -- leave state_file unchanged, log the failure in your final text output, and exit."

"$CLAUDE_BIN" -p "$BASE_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 2 \
  --output-format text \
  >> "$LOGDIR/vix-watch-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/vix-watch-$STAMP.log"
