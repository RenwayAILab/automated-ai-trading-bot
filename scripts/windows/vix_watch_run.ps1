# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/vix_watch_run.sh. VIX-only sampler, firing every 30
# minutes during regular market hours (6:30am-1:00pm PT), independent
# of the normal 2x/day Momentum Execution / swing cycles, because a
# brief intraday VIX spike can fall entirely between those cycles and
# never be seen otherwise. This script does NOT trade and does NOT run
# any task spec -- it only checks VIX and maintains
# operations/pending/vix_buy_big_state.json, a small daily state file
# read (never written) by tasks/MOMENTUM_EXECUTION_TASK.md Step 7 and
# tasks/SWING_TASK.md Step 5.
# NOT part of the trading logic itself -- this script only exists to
# give Task Scheduler a single, quotation-safe command to call.
#
# Assumes the `claude` CLI (Claude Code) is installed and resolves on
# PATH -- see scripts/windows/README.md for setup. Schedule times are
# PT -- make sure this machine's Windows clock/timezone matches, or
# adjust install_tasks.ps1's trigger times to the equivalent local time.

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

$LogFile = Join-Path $LogDir "vix-watch-$Stamp.log"

# config/local/setup.json's TZ field (default America/Los_Angeles) -- used below for
# "today's date", not for this file's own scheduling (see README.md).
$DeployTz = 'America/Los_Angeles'
$SetupPath = Join-Path $RepoRoot 'config\local\setup.json'
if (Test-Path $SetupPath) {
    try {
        $Setup = Get-Content $SetupPath -Raw | ConvertFrom-Json
        if ($Setup.TZ) { $DeployTz = $Setup.TZ }
    } catch {}
}

$BasePrompt = @"
Run a VIX-only check, NOT a trading cycle -- no task spec, no positions, no orders. Read config/strategies/momentum_trade_rules.json's volatility_opportunism.vix_buy_big fresh (vix_threshold, state_file path). If enabled is false, do nothing and exit. Otherwise:

1. Get today's date (TZ='$DeployTz' date +'%Y-%m-%d').
2. Pull VIX's current level: get_indexes with symbols='VIX' to resolve the instrument id (cache nothing -- re-resolve fresh in case it ever changes), then get_index_quotes with that id for the current value.
3. Read state_file (operations/pending/vix_buy_big_state.json) if it exists. If its own 'date' field is NOT today's date, treat it as a fresh day regardless of its prior contents -- today starts with touched_today: false (this is how the daily reset works, no explicit midnight job needed).
4. Compute touched_today: true if today's state file (after the date-rollover check above) already had touched_today true, OR if this cycle's own fresh VIX reading is >= vix_threshold.
5. Track max_vix_today as the max of today's prior max_vix_today (or 0 if a fresh day) and this cycle's own reading.
6. Write state_file (create operations/pending/ if needed) as exactly: {"date": "<today>", "touched_today": <bool>, "max_vix_today": <float>, "last_checked_value": <this cycle's VIX reading>, "last_checked_time": "<TZ=America/Chicago date +%H:%M:%S>"} -- always overwrite the whole file, never append, even when VIX is below vix_threshold and touched_today is false (the common case) -- the file's own last_checked fields are the only record this sampler ran at all. operations/ is gitignored -- this repo is meant to be shared across more than one person's own account/deployment, so per-account state stays local-only -- do NOT commit or push this file; writing it locally is the complete end of this cycle.

If VIX quote data is temporarily unavailable, do not guess or carry forward a stale value as if it were fresh -- leave state_file unchanged, log the failure in your final text output, and exit.
"@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 2 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
