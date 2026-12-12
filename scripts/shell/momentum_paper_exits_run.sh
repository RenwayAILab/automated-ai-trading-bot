#!/bin/bash
# Part of RenwayAiLab -- runs tasks/MOMENTUM_PAPER_EXITS_TASK.md at 7:45am and
# 12:45pm PT weekdays: Momentum Execution's own stop-loss/take-profit rules
# applied to momentum PAPER positions (operations/dry_run/positions.json),
# writing bid-priced paper sells + marks to
# operations/dry_run/momentum_paper_exits.jsonl. No orders. Self-disables once
# execution.mode leaves dry_run. Windows mirror:
# scripts/windows/momentum_paper_exits_run.ps1 (prompt text must stay identical).
# No launchd plist is provided yet -- add one under config/plist/ if this runs
# on the macOS deployment.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
CLAUDE_BIN="$(bash "$REPO_ROOT/scripts/shell/find_claude.sh")" || exit 1
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")
LOGFILE="$LOGDIR/momentum-paper-exits-$STAMP.log"

BASE_PROMPT='Run tasks/MOMENTUM_PAPER_EXITS_TASK.md for this cycle now, in full, per its own spec. It is a dry-run measurement task only: NEVER call review_equity_order, place_equity_order, or any cancel/order tool, and never write logs/jsonl/momentum/trade_log.jsonl, logs/jsonl/swing/*, operations/tests/dry_run_positions.json, or any config file. Read config/strategies/momentum_trade_rules.json fresh and stop at Step 0 if execution.mode is not dry_run. If there are no open momentum paper positions, stop at Step 0.4 without any Robinhood calls. Batch get_equity_quotes into one call and get_equity_historicals into calls of up to 10 symbols. Use stop_loss.py / take_profit.py for every decision -- never hand-compute. Append only to operations/dry_run/momentum_paper_exits.jsonl, then run python scripts/python/dry_run_ledger.py. operations/ is gitignored -- do NOT commit or push anything.'

"$CLAUDE_BIN" -p "$BASE_PROMPT" --dangerously-skip-permissions --max-budget-usd 3 --output-format text >> "$LOGFILE" 2>&1

echo "exit_code=$?" >> "$LOGFILE"
