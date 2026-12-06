# Part of RenwayAiLab -- Windows PowerShell equivalent of
# scripts/shell/archive_cron_run.sh. Weekly task that archives stale
# logs/jsonl/momentum/trade_log.jsonl/logs/jsonl/swing/trade_log_swing.jsonl
# entries via scripts/python/archive_trade_log.py, so the live logs a
# monitor/Momentum Execution/swing cycle reads "fresh" every run stay
# bounded instead of growing forever. See that script's own docstring
# for the safety rule. Pure Python, no Claude invocation, no git --
# this is bookkeeping, not a decision, so it doesn't need an agent.
# logs/ is gitignored (shared repo across more than one person's own
# account/deployment, so per-account trade logs stay local-only, never
# committed/pushed) -- this script edits the local files in place and
# stops.
#
# Assumes `python` resolves to a working Python 3 interpreter on PATH
# (the standard python.org installer and winget both set this up).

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

$LogFile = Join-Path $LogDir "archive-cron-$Stamp.log"

& python scripts\python\archive_trade_log.py logs\jsonl\momentum\trade_log.jsonl logs\jsonl\momentum\trade_log_archive.jsonl --apply *>> $LogFile
& python scripts\python\archive_trade_log.py logs\jsonl\swing\trade_log_swing.jsonl logs\jsonl\swing\trade_log_swing_archive.jsonl --apply *>> $LogFile

Add-Content -Path $LogFile -Value "exit_code=$LASTEXITCODE"
