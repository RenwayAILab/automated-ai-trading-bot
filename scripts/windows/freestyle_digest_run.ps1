# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/freestyle_digest_run.sh. One-shot launcher invoked at
# midnight PT, weekdays, ahead of Momentum Scan's own 1:00am PT run,
# which reads this task's output directly as an additional candidate
# source. NOT part of the research logic itself -- see
# tasks/FREESTYLE_DIGEST_TASK.md for that. This script only exists to
# give Task Scheduler a single, quotation-safe command to call. Mirrors
# momentum_scan_cron_run.ps1's structure.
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

$LogFile = Join-Path $LogDir "freestyle-digest-cron-$Stamp.log"

$BasePrompt = @'
Run tasks/FREESTYLE_DIGEST_TASK.md for today's cycle now, in full, per its own spec. This is a research-only task -- never call review_equity_order, place_equity_order, or any order-cancellation tool, regardless of what you find. Write operations/freestyle_ideas/<today's date>.md exactly as the task file's own Steps 1 and 5 specify (new file or appended update section). operations/ is gitignored (this repo is shared across more than one person's own account/deployment, so per-account research output stays local-only) -- do NOT commit or push this file; writing it locally is the complete end of this run.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 12 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
