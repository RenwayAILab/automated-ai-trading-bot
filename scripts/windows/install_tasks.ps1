# Part of RenwayAiLab -- registers all 13 RenwayAiLab jobs as Windows
# Task Scheduler tasks, the Windows equivalent of bootstrap-loading the
# config/plist/lab.renwayai.*.plist LaunchAgents on the macOS deployment.
# Run this ONCE after cloning the repo and finishing config/local/setup.json
# (copy config/local/setup.json.example -> config/local/setup.json and
# fill in your own account_number/starting_capital_usd/watchlist first --
# see scripts/windows/README.md).
#
# Idempotent: re-running this safely replaces any existing RenwayAiLab
# tasks (unregisters by name first, same as the mac side's
# bootout-then-bootstrap reload pattern) rather than erroring on an
# already-registered task.
#
# Schedule times below are PT (Pacific Time), matching the mac
# deployment's own StartCalendarInterval entries exactly (see each
# config/plist/lab.renwayai.*.plist for the source of truth). Windows
# Task Scheduler triggers fire by this machine's LOCAL clock/timezone --
# if this machine is NOT set to Pacific time, either change the
# machine's timezone to Pacific, or edit every time string below to the
# equivalent local time BEFORE running this script.
#
# Default run context: "run only when the user is logged on" (the
# simplest option, no stored credentials needed) -- fine for a home PC
# that's normally logged in during market hours. To instead have tasks
# fire even when logged out/locked, re-register with explicit
# credentials (Task Scheduler GUI: right-click a task -> Properties ->
# General -> "Run whether user is logged on or not"), or pass
# -RunWhenLoggedOff to this script together with a password prompt --
# not done by default since storing a password in a script is worse
# than just not supporting that mode automatically.

[CmdletBinding()]
param(
    [switch] $RunWhenLoggedOff
)

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path $PSScriptRoot -Parent | Split-Path -Parent
$WindowsScriptsDir = $PSScriptRoot
$TaskFolder = '\RenwayAiLab\'

& (Join-Path $PSScriptRoot 'ensure_state_dirs.ps1')

Write-Host "Repo root: $RepoRoot"
Write-Host "Scripts dir: $WindowsScriptsDir"

function New-DailyTrigger {
    param([string[]] $Times)
    $Times | ForEach-Object {
        New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday,Tuesday,Wednesday,Thursday,Friday -At $_
    }
}

function New-RepeatingTrigger {
    param([string] $StartTime, [int] $IntervalMinutes, [double] $DurationHours)
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday,Tuesday,Wednesday,Thursday,Friday -At $StartTime
    $throwaway = New-ScheduledTaskTrigger -Once -At $StartTime `
        -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
        -RepetitionDuration (New-TimeSpan -Minutes ([int]($DurationHours * 60)))  # -Hours is [int]: 6.5 would round to 6 and drop the 1:00pm fire
    $trigger.Repetition = $throwaway.Repetition
    return $trigger
}

# Each job: Name (Task Scheduler task name), Script (filename under
# scripts/windows/), Triggers (array built above). Times match each
# config/plist/lab.renwayai.*.plist's own StartCalendarInterval exactly.
$Jobs = @(
    @{ Name = 'MarketWarmup';       Script = 'market_warmup_cron_run.ps1';     Triggers = New-DailyTrigger @('5:30AM') }
    @{ Name = 'FreestyleDigest';    Script = 'freestyle_digest_run.ps1';       Triggers = New-DailyTrigger @('12:00AM') }
    @{ Name = 'MomentumScan';       Script = 'momentum_scan_cron_run.ps1';     Triggers = New-DailyTrigger @('1:00AM') }
    @{ Name = 'MomentumExecution';  Script = 'momentum_execution_cron_run.ps1'; Triggers = New-DailyTrigger @('6:50AM','12:15PM') }
    @{ Name = 'Monitor';            Script = 'monitor_cron_run.ps1';           Triggers = New-DailyTrigger @('6:40AM','12:40PM') }
    @{ Name = 'Swing';              Script = 'swing_cron_run.ps1';             Triggers = New-DailyTrigger @('7:20AM','11:50AM') }
    @{ Name = 'SwingWatchlist';     Script = 'swing_watchlist_run.ps1';        Triggers = New-DailyTrigger @('5:00PM') }
    @{ Name = 'VixWatch';           Script = 'vix_watch_run.ps1';              Triggers = @(New-RepeatingTrigger -StartTime '6:30AM' -IntervalMinutes 30 -DurationHours 6.5) }
    @{ Name = 'MomentumPaperExits'; Script = 'momentum_paper_exits_run.ps1';   Triggers = New-DailyTrigger @('7:45AM','12:45PM') }  # Windows-only addition, no plist yet
    @{ Name = 'DryRunLedger';       Script = 'dry_run_ledger_run.ps1';         Triggers = New-DailyTrigger @('1:05PM') }  # Windows-only addition, no plist yet
    @{ Name = 'DailyReport';        Script = 'daily_report_run.ps1';           Triggers = New-DailyTrigger @('1:15PM') }
    @{ Name = 'WeeklyReport';       Script = 'weekly_report_run.ps1';          Triggers = @(New-ScheduledTaskTrigger -Weekly -DaysOfWeek Friday -At '1:30PM') }
    @{ Name = 'Archive';            Script = 'archive_cron_run.ps1';           Triggers = @(New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '3:00AM') }
)

$Settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1) `
    -MultipleInstances IgnoreNew

foreach ($job in $Jobs) {
    $taskName = $job.Name
    $scriptPath = Join-Path $WindowsScriptsDir $job.Script
    if (-not (Test-Path $scriptPath)) {
        Write-Warning "Skipping $taskName -- script not found: $scriptPath"
        continue
    }

    $existing = Get-ScheduledTask -TaskName $taskName -TaskPath $TaskFolder -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "Removing existing task $TaskFolder$taskName"
        Unregister-ScheduledTask -TaskName $taskName -TaskPath $TaskFolder -Confirm:$false
    }

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`"" `
        -WorkingDirectory $RepoRoot

    $registerArgs = @{
        TaskName    = $taskName
        TaskPath    = $TaskFolder
        Action      = $action
        Trigger     = $job.Triggers
        Settings    = $Settings
        Description = "RenwayAiLab -- $($job.Script)"
    }

    if ($RunWhenLoggedOff) {
        $cred = Get-Credential -Message "Credentials for $env:USERNAME (needed to run tasks when logged off)" -UserName $env:USERNAME
        $registerArgs['User'] = $cred.UserName
        $registerArgs['Password'] = $cred.GetNetworkCredential().Password
        $registerArgs['RunLevel'] = 'Limited'
    } else {
        $registerArgs['User'] = $env:USERNAME
        $registerArgs['RunLevel'] = 'Limited'
    }

    Register-ScheduledTask @registerArgs | Out-Null
    Write-Host "Registered $TaskFolder$taskName"
}

Write-Host ""
Write-Host "Done. Verify with: Get-ScheduledTask -TaskPath '$TaskFolder'"
Write-Host "Run one on demand with: Start-ScheduledTask -TaskName '<Name>' -TaskPath '$TaskFolder'"
