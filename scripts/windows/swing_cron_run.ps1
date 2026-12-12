# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/swing_cron_run.sh. One-shot launcher invoked by the
# swing scheduled task at each scheduled cycle time during trading
# hours (7:20am and 11:50am PT). NOT part of the trading logic itself
# -- see tasks/SWING_TASK.md for that. This script only exists to give
# Task Scheduler a single, quotation-safe command to call. Report
# generation is a separate script/task
# (scripts/windows/daily_report_run.ps1), decoupled from the last
# trading cycle of the day so a late/failed report run never depends
# on which cycle happened to run last.
#
# Assumes the `claude` CLI (Claude Code) is installed and resolves on
# PATH -- see scripts/windows/README.md for setup. Schedule times are
# PT -- make sure this machine's Windows clock/timezone matches, or
# adjust install_tasks.ps1's trigger times to the equivalent local time.
# config/strategies/swing_trade_rules.json execution.mode may be 'dry_run' or
# 'live' at any given time; this script never assumes which -- that's
# entirely tasks/SWING_TASK.md's own live-order gate's call, re-evaluated
# fresh every cycle.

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

$LogFile = Join-Path $LogDir "swing-cron-$Stamp.log"

$BasePrompt = @'
Run tasks/SWING_TASK.md for this cycle now, in full, per its own spec -- including its own 'Token/tool-call efficiency' note near the top (batch get_equity_quotes/get_equity_historicals/get_equity_fundamentals up to 10 symbols per call instead of one call per candidate, call get_pnl_trade_history once per linked account instead of once per candidate, use --batch mode for scripts/python/stop_loss.py/take_profit.py/conviction_filter.py instead of one Bash call per symbol per script, use targeted grep instead of a full Read on logs/jsonl/swing/trade_log_swing.jsonl, one Write per output file per cycle EXCEPT order lines and operations/pending/sells_today.json, which Step 5 requires writing immediately when placed/filled, not batched, since a crashed cycle could otherwise place a live order and lose it from the log entirely if that write is deferred -- see that step's own note) -- a token-usage audit found a full cycle STILL costing 10-13% of the operator's session budget even after the API-batching fixes alone, because per-symbol script invocations (stop_loss.py/take_profit.py/conviction_filter.py) were still one Bash call each -- turn count drives cost roughly quadratically since every extra turn resends the accumulated conversation. Read config/strategies/swing_trade_rules.json and logs/jsonl/swing/trade_log_swing.jsonl fresh -- never cached, never assume unchanged from a prior cycle. Follow tasks/SWING_TASK.md's own live-order gate exactly, using whatever config/strategies/swing_trade_rules.json execution.mode actually is this cycle -- only place a real order if every one of that gate's conditions genuinely holds; never place one otherwise, and never change execution.mode, starting_capital_usd_confirmed_by_deposit, or any other value in config/strategies/swing_trade_rules.json/config/strategies/momentum_trade_rules.json yourself. Do not touch config/strategies/momentum_trade_rules.json, operations/pending/pending_proposals.jsonl, or logs/jsonl/momentum/trade_log.jsonl -- this is the swing sleeve only, fully separate from the momentum pipeline. After logging this cycle to logs/jsonl/swing/trade_log_swing.jsonl and regenerating logs/md/swing/trade_log_swing_recent.md, always append a cycle_summary line even if nothing meaningful happened this cycle (e.g. market data temporarily unavailable) -- never skip the log write entirely. logs/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account trade logs stay local-only -- do NOT commit or push them; writing the files locally is the complete end of this cycle.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 8 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
