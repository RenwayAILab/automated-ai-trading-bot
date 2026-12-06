# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/dry_run_ledger_run.sh. Weekday task (1:05pm PT, after the
# day's last trading cycle -- Monitor 12:40pm -- and before DailyReport
# 1:15pm) that rebuilds operations/dry_run/ from each sleeve's own trade
# log via scripts/python/dry_run_ledger.py: every would-be dry-run buy
# (quantity @ quote_ask) and sell (quantity @ quote_bid) is appended to
# operations/dry_run/ledger.jsonl, and operations/dry_run/positions.json
# is rebuilt with paper positions + realized paper P&L. See that script's
# docstring. Pure Python, no Claude invocation, no broker calls, no git --
# bookkeeping, not a decision. operations/ is gitignored (per-account,
# local-only) -- never commit it. Idempotent: safe to run any time; it
# must run at least once between a trade and the Sunday Archive task,
# since it only reads the live (un-archived) trade logs.
#
# Assumes `python` resolves to a working Python 3 interpreter on PATH.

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
$Stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'

$LogFile = Join-Path $LogDir "dry-run-ledger-$Stamp.log"

& python scripts\python\dry_run_ledger.py --repo $RepoRoot *>> $LogFile

Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
