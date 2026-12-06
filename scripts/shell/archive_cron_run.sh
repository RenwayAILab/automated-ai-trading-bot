#!/bin/bash
# Part of RenwayAiLab -- weekly LaunchAgent that archives stale logs/jsonl/momentum/trade_log.jsonl/
# logs/jsonl/swing/trade_log_swing.jsonl entries via scripts/python/archive_trade_log.py, so the live
# logs a monitor/Momentum Execution/swing cycle reads "fresh" every run stay bounded
# instead of growing forever. See that script's own docstring for the safety
# rule. Pure Python, no Claude invocation, no git -- this is bookkeeping, not
# a decision, so it doesn't need an agent. logs/ is gitignored --
# this repo is meant to be shared across more than one person's own
# account/deployment, so per-account trade logs stay local-only, never
# committed/pushed -- this script edits the local files in place and stops.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

LOGDIR="$REPO_ROOT/logs/runtime"
mkdir -p "$LOGDIR"
bash "$REPO_ROOT/scripts/shell/ensure_state_dirs.sh"
STAMP=$(date +"%Y-%m-%d_%H-%M-%S")
LOGFILE="$LOGDIR/archive-cron-$STAMP.log"

{
  python3 scripts/python/archive_trade_log.py logs/jsonl/momentum/trade_log.jsonl logs/jsonl/momentum/trade_log_archive.jsonl --apply
  python3 scripts/python/archive_trade_log.py logs/jsonl/swing/trade_log_swing.jsonl logs/jsonl/swing/trade_log_swing_archive.jsonl --apply
} >> "$LOGFILE" 2>&1

echo "exit_code=$?" >> "$LOGFILE"
