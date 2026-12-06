# Part of RenwayAiLab -- creates the per-account state directories every
# task writes into. The Windows equivalent of
# scripts/shell/ensure_state_dirs.sh; invoked by each
# scripts/windows/*_run.ps1 launcher at the top of its cycle, and by
# scripts/windows/install_tasks.ps1 at setup time.
#
# Why this exists: logs/, reports/ and operations/ are gitignored in
# their entirety (per-account trading data, never shared code -- see
# .gitignore), so a fresh clone has none of these directories, while
# the task specs reference paths inside them as if they already exist.
#
# Safe to run repeatedly: -Force on an existing directory is a no-op,
# and this script never touches file contents.
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

$dirs = @(
    'logs\runtime'
    'logs\jsonl\momentum'
    'logs\jsonl\swing'
    'logs\jsonl\freestyle'
    'logs\md\momentum'
    'logs\md\swing'
    'operations\blacklist'
    'operations\dry_run'
    'operations\freestyle_ideas'
    'operations\pending'
    'operations\tests'
    'operations\watchlist'
    'reports\daily'
    'reports\weekly'
    'reports\monthly'
)

foreach ($d in $dirs) {
    New-Item -ItemType Directory -Force -Path (Join-Path $RepoRoot $d) | Out-Null
}
