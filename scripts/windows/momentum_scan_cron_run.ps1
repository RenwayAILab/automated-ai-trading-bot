# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/momentum_scan_cron_run.sh. One-shot launcher invoked by
# the Momentum Scan scheduled task, weekdays at 1:00am PT, the night
# before/early morning of each trading day. NOT part of the trading
# logic itself -- see tasks/MOMENTUM_SCAN_TASK.md for that. This script
# only exists to give Task Scheduler a single, quotation-safe command
# to call. Mirrors swing_cron_run.ps1's / monitor_cron_run.ps1's
# structure.
#
# Assumes the `claude` CLI (Claude Code) is installed and resolves on
# PATH -- see scripts/windows/README.md for setup. Schedule times here
# are intended as PT -- make sure this machine's Windows clock/timezone
# matches, or adjust the trigger times in install_tasks.ps1 to the
# equivalent local time.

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

$LogFile = Join-Path $LogDir "momentum-scan-cron-$Stamp.log"

$BasePrompt = @'
Run tasks/MOMENTUM_SCAN_TASK.md for this cycle now, in full, per its own spec -- Steps 0-3 only (screening and thesis synthesis). Never call review_equity_order, place_equity_order, or any cancel/order tool, and never check execution.mode -- those belong to Momentum Execution. Read config/strategies/momentum_trade_rules.json fresh -- never cached, never assume unchanged from a prior cycle. Follow the file's own token/tool-call efficiency note (batch get_equity_historicals/get_equity_fundamentals into calls of up to 10 symbols each). Write operations/pending/pending_proposals.jsonl exactly as Step 3 specifies (full overwrite, screened/thesis/summary lines), even on a day the market is closed (Step 0's overwrite-and-stop case) or a day with zero long theses. operations/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account pending-proposal state stays local-only -- do NOT commit or push this file; writing it locally is the complete end of this cycle, and Momentum Execution's later cycle on the SAME machine reads it directly off disk.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 8 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
