# Part of RenwayAiLab -- resolves the Claude Code CLI and writes its path
# to the pipeline. Every scripts/windows/*_run.ps1 launcher calls this
# rather than invoking a bare `claude`.
#
# The Windows side was never hardcoded the way the macOS launchers were
# (they called /usr/local/bin/claude directly, which is a Homebrew-on-Intel
# path): these scripts have always used `& claude` and relied on PATH,
# which is the documented setup -- `npm install -g @anthropic-ai/claude-code`
# puts the shim on PATH, see scripts/windows/README.md.
#
# What this adds is a readable failure. A Task Scheduler job whose
# environment is missing PATH entries fails with PowerShell's
# "The term 'claude' is not recognized..." buried in a runtime log,
# which says nothing about what to fix. It also brings the Windows side
# to parity with the shell launchers' CLAUDE_BIN override.
#
# Override with CLAUDE_BIN if your install is somewhere unusual:
#   $env:CLAUDE_BIN = 'C:\path\to\claude.cmd'
$ErrorActionPreference = 'Stop'

# 1. Explicit override always wins.
if ($env:CLAUDE_BIN) {
    if (Test-Path -LiteralPath $env:CLAUDE_BIN) {
        return $env:CLAUDE_BIN
    }
    throw "find_claude.ps1: CLAUDE_BIN is set to '$($env:CLAUDE_BIN)' but no file exists there."
}

# 2. PATH -- the documented install route.
$cmd = Get-Command claude -ErrorAction SilentlyContinue
if ($cmd) {
    return $cmd.Source
}

# 3. Known install locations, for a scheduled task with a thin PATH.
$candidates = @()
if ($env:APPDATA) {
    $candidates += (Join-Path $env:APPDATA 'npm\claude.cmd')
    $candidates += (Join-Path $env:APPDATA 'npm\claude.ps1')
}
if ($env:USERPROFILE) {
    $candidates += (Join-Path $env:USERPROFILE '.local\bin\claude.exe')
}
foreach ($c in $candidates) {
    if (Test-Path -LiteralPath $c) {
        return $c
    }
}

throw @'
find_claude.ps1: could not find the Claude Code CLI.

Looked on PATH and in:
  %APPDATA%\npm\claude.cmd
  %APPDATA%\npm\claude.ps1
  %USERPROFILE%\.local\bin\claude.exe

Install it with `npm install -g @anthropic-ai/claude-code` and confirm
with `claude --version`, or set `$env:CLAUDE_BIN` to its full path.
See scripts/windows/README.md.
'@
