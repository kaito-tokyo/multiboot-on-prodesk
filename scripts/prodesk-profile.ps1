# PowerShell profile snippet for Windows on the ProDesk: a "prodesk-reboot" command that runs
# scripts/prodesk-reboot.ps1, asking for elevation (UAC) when the shell is not elevated.
# Load it from the profile (Windows PowerShell 5.1 and PowerShell 7 each have their own):
#   . "$HOME\Syncthing\Workspaces\multiboot-on-prodesk\scripts\prodesk-profile.ps1"
# Needs: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned (profiles are scripts too).
#   prodesk-reboot trixie              Master GRUB default := trixie, reboot into it once
#   prodesk-reboot ubuntu -NoReboot    only set it
#   prodesk-reboot status

function prodesk-reboot {
    $script = Join-Path $HOME 'Syncthing\Workspaces\multiboot-on-prodesk\scripts\prodesk-reboot.ps1'
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($admin) {
        & $script @args
        return
    }
    # Not elevated: run it in a new elevated Windows PowerShell window. Keep that window open for status and
    # -NoReboot so the output can be read; a real switch reboots anyway.
    $keep = ($args -contains 'status') -or ($args -contains '-NoReboot')
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass')
    if ($keep) { $argList += '-NoExit' }
    $argList += @('-File', "`"$script`"") + $args
    Start-Process -FilePath powershell.exe -Verb RunAs -ArgumentList $argList
}
