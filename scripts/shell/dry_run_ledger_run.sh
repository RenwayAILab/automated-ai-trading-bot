#!/bin/bash
# Part of RenwayAiLab -- weekday job (1:05pm PT, after the day's last trading
# cycle and before the daily report) that rebuilds operations/dry_run/ from
# each sleeve's own trade log via scripts/python/dry_run_ledger.py: every
# would-be dry-run buy (quantity @ quote_ask) and sell (quantity @ quote_bid)
# is appended to operations/dry_run/ledger.jsonl, and positions.json is
# rebuilt with paper positions + realized paper P&L. Pure Python, no Claude
# invocation, no broker calls, no git. operations/ is gitignored (per-account,
# local-only). Idempotent. Windows mirror: scripts/windows/dry_run_ledger_run.ps1.
# No launchd plist is provided yet -- add one under config/plist/ if this
# runs on the macOS deployment.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")
LOGFILE="$LOGDIR/dry-run-ledger-$STAMP.log"

python3 scripts/python/dry_run_ledger.py --repo "$REPO_ROOT" >> "$LOGFILE" 2>&1

echo "exit_code=$?" >> "$LOGFILE"
