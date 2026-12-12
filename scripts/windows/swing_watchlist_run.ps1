# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/swing_watchlist_run.sh. Post-close, watchlist-maintenance-
# only launcher for the swing sleeve, firing once per weekday AFTER the
# regular session closes (5:00pm PT), to flag breakouts whose volume
# spike builds mostly in the final trading hour -- see the bash
# version's own comment / tasks/SWING_TASK.md for the real
# incident this exists to catch. Runs tasks/SWING_TASK.md
# Step 0 and Step 2a ONLY -- never places or reviews an order, never
# touches an open position.
# NOT part of the trading logic itself -- this script only exists to
# give Task Scheduler a single, quotation-safe command to call.
#
# Assumes the `claude` CLI (Claude Code) is installed and resolves on
# PATH -- see scripts/windows/README.md for setup. Schedule time is PT
# -- make sure this machine's Windows clock/timezone matches, or adjust
# install_tasks.ps1's trigger time to the equivalent local time.

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path $RepoRoot)) {
    Write-Error "Repo root not found: $RepoRoot"
    exit 1
}
Set-Location -Path $RepoRoot

$LogDir = Join-Path $RepoRoot 'logs\runtime'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
& (Join-Path $PSScriptRoot 'ensure_state_dirs.ps1')
$ClaudeBin = & (Join-Path $PSScriptRoot 'find_claude.ps1')
$Stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'

$LogFile = Join-Path $LogDir "swing-watchlist-$Stamp.log"

$BasePrompt = @'
Run a WATCHLIST-ONLY partial cycle of tasks/SWING_TASK.md now -- NOT a full Step 0-4 cycle. Read config/strategies/swing_trade_rules.json and logs/jsonl/swing/trade_log_swing.jsonl fresh (never cached). Scope, precisely:

1. Step 0 -- load state as normal (today's date, swing-owned book via get_equity_positions-or-dry-run-positions per execution.mode, momentum-owned symbols for cross_sleeve_guard). Skip Step 0's market-conditions sub-step entirely (Step 2a.1 doesn't need it, and it's already been read twice today by the regular cycles).
2. Step 2a.1 -- flag new breakout candidates, exactly per spec: pull the long watchlist + supplementary market scan, apply universe filters, test price-move + volume-spike (both required) using TODAY's now-fully-settled get_equity_fundamentals volume (the regular session closed at 1:00pm PT / 4:00pm ET, over 3 hours ago by the time this job runs -- today's volume field is the real, final day total, not a partial intraday read) against average_volume_30_days. This is the exact gap this job exists to close: both of today's regular scheduled cycles (7:20am and 11:50am PT) check volume at most ~1 hour before close, so a breakout whose volume spike builds mostly in the final trading hour can clear the 1.5x bar only after both of today's regular checks already ran and logged 'not triggered' -- this job re-checks with the complete day's data. Add every newly-triggered symbol to operations/watchlist/swing_breakout_watchlist.json exactly as 2a.1 specifies (breakout_high from today's real intraday high via 5minute bars, not today's close -- same rule as any other 2a.1 run).
3. Step 2a.2 -- process the full existing watchlist (settled-high backfill, breakout_pullback.py --batch, update/remove entries) exactly per spec, using today's own now-final volume for every candidate's current_volume input (this is correctly a 'later cycle today' under tasks/SWING_TASK.md Step 2.0's volume-baseline sourcing rule, same as the 11:50am cycle).
4. Stop there. Do NOT run Step 1 (position monitoring/exits), Step 2b/2c/2d (short side, conviction_filter, wash-sale guard), or Step 3/3a/4 (capacity, sizing, rotation, execution) -- this job never places or reviews an order, and never touches any open position. Any candidate that 2a.2 flags as triggered (enter_pullback) here is deliberately left for the next REAL scheduled cycle's own 2c/2d/3/4 pass to size and buy -- do not attempt to buy anything from this job.

Log this clearly as a distinct partial-cycle type so it's never confused with a full signal/sizing cycle when read back later: a top-level entry with "stage": "watchlist_only_run_note", "cycle_type": "watchlist_only", plus candidates_considered/new_breakout_flags/watchlist_candidates_processed/watchlist_triggers counts and a plain-English note. Do NOT log a normal "cycle_summary" line (that implies a full Step 0-4 cycle ran, which would mislead the daily report's cycle-counting). After logging to logs/jsonl/swing/trade_log_swing.jsonl and regenerating logs/md/swing/trade_log_swing_recent.md -- if nothing new triggered, still log the watchlist_only_run_note, never skip the log write entirely. logs/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs stay local-only -- do NOT commit or push these files; writing them locally is the complete end of this run.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 4 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
