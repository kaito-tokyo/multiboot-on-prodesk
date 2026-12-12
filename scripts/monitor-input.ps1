# Read or set the input source (DDC/CI VCP 0x60) of the monitors on this Windows, through dxva2.dll.
#   .\monitor-input.ps1                 show the current input of every monitor
#   .\monitor-input.ps1 -Value 0x0f     set every monitor to that input
# Dell S2721Q: 0x0f DisplayPort-1 (the ProDesk), 0x11 HDMI-1 (the Mac mini), 0x12 HDMI-2.
#
# Monitor handles exist only in the logged-on user's desktop session, not in an SSH session. So from SSH (this is what
# the Mac's scripts/prodesk-display runs):
#   .\monitor-input.ps1 -Request 0x0f|status
#     writes the request to %LOCALAPPDATA%\prodesk-monitor\request.txt, starts the scheduled task "ProDesk monitor input"
#     (registered here if missing: runs this script with -Serve in the user's session, interactive logon only, no
#     window via conhost --headless) and prints its result.txt. Fails if nobody is logged on to Windows.
[CmdletBinding(DefaultParameterSetName = 'Direct')]
param(
    [Parameter(ParameterSetName = 'Direct')][string]$Value,
    [Parameter(ParameterSetName = 'Request', Mandatory = $true)][string]$Request,
    [Parameter(ParameterSetName = 'Serve', Mandatory = $true)][switch]$Serve
)
$ErrorActionPreference = 'Stop'
$TaskName = 'ProDesk monitor input'
$Dir = Join-Path $env:LOCALAPPDATA 'prodesk-monitor'
$ReqFile = Join-Path $Dir 'request.txt'
$ResFile = Join-Path $Dir 'result.txt'

function ConvertTo-Vcp([string]$s) {
    if ($s -match '^0x[0-9a-fA-F]+$') { return [Convert]::ToInt32($s.Substring(2), 16) }
    if ($s -match '^\d+$') { return [int]$s }
    throw "bad input value '$s' (e.g. 0x0f)"
}

function Invoke-Ddc([int]$set) {  # $set -1: only read
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Ddc {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct PHYSICAL_MONITOR { public IntPtr hPhysicalMonitor;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szPhysicalMonitorDescription; }
    public delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, IntPtr rect, IntPtr data);
    [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("dxva2.dll")] public static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h, out uint n);
    [DllImport("dxva2.dll")] public static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h, uint n, [Out] PHYSICAL_MONITOR[] a);
    [DllImport("dxva2.dll")] public static extern bool DestroyPhysicalMonitors(uint n, PHYSICAL_MONITOR[] a);
    [DllImport("dxva2.dll")] public static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, IntPtr type, out uint cur, out uint max);
    [DllImport("dxva2.dll")] public static extern bool SetVCPFeature(IntPtr h, byte code, uint value);
}
'@
    $handles = New-Object System.Collections.Generic.List[IntPtr]
    [void][Ddc]::EnumDisplayMonitors([IntPtr]::Zero, [IntPtr]::Zero,
        [Ddc+MonitorEnumProc] { param($h, $dc, $r, $d) $handles.Add($h); $true }, [IntPtr]::Zero)
    if ($handles.Count -eq 0) { throw 'no monitors visible (not a desktop session?)' }
    foreach ($h in $handles) {
        $n = 0
        if (-not [Ddc]::GetNumberOfPhysicalMonitorsFromHMONITOR($h, [ref]$n) -or $n -eq 0) { continue }
        $pm = New-Object Ddc+PHYSICAL_MONITOR[] $n
        [void][Ddc]::GetPhysicalMonitorsFromHMONITOR($h, $n, $pm)
        foreach ($m in $pm) {
            $name = $m.szPhysicalMonitorDescription
            if ($set -ge 0) {
                if ([Ddc]::SetVCPFeature($m.hPhysicalMonitor, 0x60, [uint32]$set)) { '{0}: set input 0x{1:X2}' -f $name, $set }
                else { "${name}: set failed" }
                Start-Sleep -Milliseconds 500
            }
            $cur = 0; $max = 0
            if ([Ddc]::GetVCPFeatureAndVCPFeatureReply($m.hPhysicalMonitor, 0x60, [IntPtr]::Zero, [ref]$cur, [ref]$max)) {
                '{0}: input 0x{1:X2}' -f $name, ($cur -band 0xFF)
            } else { "${name}: VCP 0x60 not readable" }
        }
        [void][Ddc]::DestroyPhysicalMonitors($n, $pm)
    }
}

function Register-MonitorTask {
    $ps = Join-Path $PSHOME 'powershell.exe'
    $arg = "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Serve"
    $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument $arg
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal -Settings $settings `
        -Description 'Sets the monitor input (DDC/CI) on request from scripts/prodesk-display (multiboot-on-prodesk).' | Out-Null
    "registered scheduled task '$TaskName'"
}

switch ($PSCmdlet.ParameterSetName) {
    'Direct' {
        if ($Value) { Invoke-Ddc (ConvertTo-Vcp $Value) } else { Invoke-Ddc -1 }
    }
    'Serve' {
        try {
            $req = (Get-Content -Raw $ReqFile).Trim()
            $out = if ($req -eq 'status') { Invoke-Ddc -1 } else { Invoke-Ddc (ConvertTo-Vcp $req) }
            Set-Content -Path "$ResFile.new" -Value ($out -join "`r`n") -Encoding UTF8
        } catch {
            Set-Content -Path "$ResFile.new" -Value "error: $_" -Encoding UTF8
        }
        Move-Item -Force "$ResFile.new" $ResFile
    }
    'Request' {
        if ($Request -ne 'status') { [void](ConvertTo-Vcp $Request) }
        if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) { Register-MonitorTask }
        New-Item -ItemType Directory -Force $Dir | Out-Null
        Remove-Item -Force -ErrorAction SilentlyContinue $ResFile
        Set-Content -Path $ReqFile -Value $Request -Encoding ASCII
        Start-ScheduledTask -TaskName $TaskName
        $deadline = (Get-Date).AddSeconds(15)
        while (-not (Test-Path $ResFile)) {
            if ((Get-Date) -gt $deadline) {
                throw 'no answer from the task within 15 s (is anyone logged on to Windows?)'
            }
            Start-Sleep -Milliseconds 300
        }
        $res = Get-Content $ResFile -Encoding UTF8
        $res
        if ($res -match '^error:') { exit 1 }
    }
}
