# Make Windows set its clock from NTP right after every boot (run once, as administrator; an admin's SSH session is
# already elevated).
#   .\w32time-boot-sync.ps1            register (or replace) the scheduled task "ProDesk NTP sync at boot"
#   .\w32time-boot-sync.ps1 -Remove    unregister it
#
# Why: w32time (Automatic since 2026-12-07) asks time.windows.com once at start, often before the network is up; the
# failed poll is then retried only after SpecialPollInterval (16384 s, ~4.5 h). The ProDesk often runs Windows for less
# than that. The RTC is UTC on every OS (RealTimeIsUniversal = 1), so the clock is right anyway; this only adds NTP.
#
# The task runs as SYSTEM at startup and tries "w32tm /resync" every 15 s for up to 5 min until it succeeds. The
# command is stored inline in the task, not as a path to this file (the Syncthing folder is writable by the user).
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
$TaskName = 'ProDesk NTP sync at boot'

if ($Remove) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    "removed: $TaskName"
    return
}

$cmd = 'for ($i = 0; $i -lt 20; $i++) { w32tm /resync | Out-Null; if ($LASTEXITCODE -eq 0) { break }; ' +
       'Start-Sleep -Seconds 15 }; exit $LASTEXITCODE'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"$cmd`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Force | Out-Null
Set-Service w32time -StartupType Automatic
"registered: $TaskName"
