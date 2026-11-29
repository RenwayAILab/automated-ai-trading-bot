# Part of RenwayAiLab -- removes every RenwayAiLab Windows Task
# Scheduler task registered by install_tasks.ps1 (the Windows
# equivalent of `launchctl bootout` for each com.friestrader.*/
# lab.renwayai.* LaunchAgent on the macOS deployment). Does not touch
# any file in the repo -- only Task Scheduler registrations.

$ErrorActionPreference = 'Stop'
$TaskFolder = '\RenwayAiLab\'

$tasks = Get-ScheduledTask -TaskPath $TaskFolder -ErrorAction SilentlyContinue
if (-not $tasks) {
    Write-Host "No tasks found under $TaskFolder -- nothing to do."
    exit 0
}

foreach ($t in $tasks) {
    Write-Host "Removing $($t.TaskPath)$($t.TaskName)"
    Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false
}

Write-Host "Done."
