# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/momentum_paper_exits_run.sh. Runs tasks/MOMENTUM_PAPER_EXITS_TASK.md
# at 7:45am and 12:45pm PT weekdays: applies Momentum Execution's own
# stop-loss/take-profit rules to the momentum PAPER positions in
# operations/dry_run/positions.json (momentum's real spec only checks
# exits on real shares, so in dry_run its paper book would never sell),
# writing bid-priced paper sells + marks to
# operations/dry_run/momentum_paper_exits.jsonl. No orders -- the task
# spec hard-blocks every order tool. Self-disables once execution.mode
# leaves dry_run. A cycle with no open paper positions makes no
# Robinhood calls and costs almost nothing.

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

$LogFile = Join-Path $LogDir "momentum-paper-exits-$Stamp.log"

$BasePrompt = @'
Run tasks/MOMENTUM_PAPER_EXITS_TASK.md for this cycle now, in full, per its own spec. It is a dry-run measurement task only: NEVER call review_equity_order, place_equity_order, or any cancel/order tool, and never write logs/jsonl/momentum/trade_log.jsonl, logs/jsonl/swing/*, operations/tests/dry_run_positions.json, or any config file. Read config/strategies/momentum_trade_rules.json fresh and stop at Step 0 if execution.mode is not dry_run. If there are no open momentum paper positions, stop at Step 0.4 without any Robinhood calls. Batch get_equity_quotes into one call and get_equity_historicals into calls of up to 10 symbols. Use stop_loss.py / take_profit.py for every decision -- never hand-compute. Append only to operations/dry_run/momentum_paper_exits.jsonl, then run python scripts/python/dry_run_ledger.py. operations/ is gitignored -- do NOT commit or push anything.
'@

& $ClaudeBin -p $BasePrompt --dangerously-skip-permissions --max-budget-usd 3 --output-format text *>> $LogFile
Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
