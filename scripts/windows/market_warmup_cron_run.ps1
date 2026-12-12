# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/market_warmup_cron_run.sh. One-shot launcher invoked at
# 5:30am PT on weekdays. NOT part of the trading logic itself -- it does
# not read any of the task specs and never touches any trading log,
# config, or git state. Its only job is to anchor the start of a Claude
# usage session window at a time under your control -- see the bash
# version's own comment for the full reasoning (a usage session window
# starts on the first message sent to Claude on ANY surface and lasts a
# fixed duration from that moment, not a fixed clock time, so an
# uncontrolled first-message time can land the reset in the middle of a
# busy cron cluster).
#
# Deliberately as cheap as possible: no MCP/Robinhood tool calls, no
# file writes, no git commit. Assumes the `claude` CLI (Claude Code) is
# installed and resolves on PATH -- see scripts/windows/README.md.
# Schedule time is PT -- make sure this machine's Windows clock/timezone
# matches, or adjust install_tasks.ps1's trigger time to the equivalent
# local time, and re-check whether this still lands ahead of your own
# morning cron cluster on this machine.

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

$LogFile = Join-Path $LogDir "market-warmup-cron-$Stamp.log"

$BasePrompt = @'
This is a minimal warm-up cycle -- its only purpose is to start a fresh Claude usage session window at a fixed, early time (5:30am PT) rather than whenever the next real request happens to land, so the window resets by ~10:30am PT, well before the 11:50am/12:15pm/12:40pm Swing/Momentum Execution/Monitor cron cluster. Do NOT call any MCP or Robinhood tool, do NOT write, edit, or commit any file, do NOT read tasks/MOMENTUM_SCAN_TASK.md/MOMENTUM_EXECUTION_TASK.md/SWING_TASK.md/MONITOR_TASK.md or any trading log/config -- this cycle must stay fully decoupled from the trading pipeline. The only thing to do: run TZ='America/Chicago' date +'%Y-%m-%d %A' via Bash, read config/strategies/momentum_trade_rules.json's market_calendar.closed_dates_2026 list (a local file read, nothing external), and state in one short sentence whether today is a trading day (not a Saturday/Sunday and not in that list). Keep the response as short as possible -- no further elaboration needed.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 1 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
