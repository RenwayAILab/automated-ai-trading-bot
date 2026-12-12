#!/bin/bash
# Part of RenwayAiLab -- one-shot launcher invoked by the market-warmup
# LaunchAgent at 5:30am PT on weekdays. NOT part of the trading logic
# itself -- it does not read tasks/MOMENTUM_SCAN_TASK.md/MOMENTUM_EXECUTION_TASK.md/
# tasks/SWING_TASK.md/MONITOR_TASK.md and never touches any trading log,
# config, or git state. Its only job is to anchor the start of a
# Claude usage session window at a time we control.
#
# Exists to fix a scheduling risk: per Anthropic's own documented
# behavior, a session window starts on the FIRST message sent to
# Claude (on ANY surface -- claude.ai, Claude Code, Desktop, and cloud
# routines all share one usage budget) and lasts exactly 5 hours from
# that moment, not a fixed clock time -- so whichever request happens
# to land first each day silently decides when the window resets, and
# an unlucky anchor time can land the reset right in the middle of the
# afternoon cron cluster (Swing 11:50am / Momentum Execution 12:15pm /
# Monitor 12:40pm PT), eating into that cluster's own budget.
#
# The Freestyle Digest task fires at midnight PT and Momentum Scan at
# 1am PT, both ahead of this job -- this warmup's own fire time (5:30am
# PT) is chosen to land safely after whichever of those two ends up
# anchoring the day's first window, so firing a deliberately minimal
# request here reliably starts a fresh window that resets well before
# the 11:50am/12:15pm/12:40pm afternoon cluster, covering the morning
# cluster (Momentum Execution 6:50 / Swing 7:20 / Monitor 9:00) on a
# freshly-anchored budget instead of whatever happened to anchor it by
# accident. If the digest's or Momentum Scan's own finish time ever
# drifts meaningfully later, revisit this fire time's margin.
#
# Deliberately as cheap as possible: no MCP/Robinhood tool calls, no
# file writes, no git commit -- just enough of a real request to count
# as a message. The $1 budget cap is a safety net, not an expected
# ceiling; this should cost a small fraction of it.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")

WARMUP_PROMPT="This is a minimal warm-up cycle -- its only purpose is to start a fresh Claude usage session window at a fixed, early time (5:30am PT) rather than whenever the next real request happens to land, so the window resets by ~10:30am PT, well before the 11:50am/12:15pm/12:40pm Swing/Momentum Execution/Monitor cron cluster. Do NOT call any MCP or Robinhood tool, do NOT write, edit, or commit any file, do NOT read tasks/MOMENTUM_SCAN_TASK.md/MOMENTUM_EXECUTION_TASK.md/SWING_TASK.md/MONITOR_TASK.md or any trading log/config -- this cycle must stay fully decoupled from the trading pipeline. The only thing to do: run TZ='America/Chicago' date +'%Y-%m-%d %A' via Bash, read config/strategies/momentum_trade_rules.json's market_calendar.closed_dates_2026 list (a local file read, nothing external), and state in one short sentence whether today is a trading day (not a Saturday/Sunday and not in that list). Keep the response as short as possible -- no further elaboration needed."

"$CLAUDE_BIN" -p "$WARMUP_PROMPT" \
  --dangerously-skip-permissions \
  --max-budget-usd 1 \
  --output-format text \
  >> "$LOGDIR/market-warmup-cron-$STAMP.log" 2>&1

echo "exit_code=$?" >> "$LOGDIR/market-warmup-cron-$STAMP.log"
