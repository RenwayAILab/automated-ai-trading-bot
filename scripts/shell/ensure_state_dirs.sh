#!/bin/bash
# Part of RenwayAiLab -- creates the per-account state directories every
# task writes into. Invoked by each scripts/shell/*_cron_run.sh /
# *_run.sh launcher at the top of its cycle, and by
# scripts/shell/install_tasks.sh at setup time.
#
# Why this exists: logs/, reports/ and operations/ are gitignored in
# their entirety (per-account trading data, never shared code -- see
# .gitignore), so a fresh clone has none of these directories. The
# task specs then reference paths like
# logs/jsonl/momentum/trade_log.jsonl and
# operations/pending/sells_today.json as if their parent directories
# already exist. Before this script, the very first cycle on a new
# deployment had to notice the missing directory and create it itself
# -- which worked only because the session happened to handle it, not
# because anything guaranteed it.
#
# Safe to run repeatedly: mkdir -p on an existing directory is a no-op,
# and this script never touches file contents.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

mkdir -p \
  logs/runtime \
  logs/jsonl/momentum \
  logs/jsonl/swing \
  logs/jsonl/freestyle \
  logs/md/momentum \
  logs/md/swing \
  operations/blacklist \
  operations/dry_run \
  operations/freestyle_ideas \
  operations/pending \
  operations/tests \
  operations/watchlist \
  reports/daily \
  reports/weekly \
  reports/monthly
