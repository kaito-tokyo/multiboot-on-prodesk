# Windows counterpart of scripts/prodesk-reboot: reboot the ProDesk once into a Linux on the SanDisk.
# Run in an elevated PowerShell (Windows PowerShell 5.1 or PowerShell 7):
#   .\prodesk-reboot.ps1 ubuntu            Master GRUB default := ubuntu (kept), next boot only: the SanDisk
#   .\prodesk-reboot.ps1 trixie -NoReboot  same, without rebooting
#   .\prodesk-reboot.ps1 sandisk           next boot: the SanDisk, Master GRUB default unchanged
#   .\prodesk-reboot.ps1 status            show what is set, change nothing
# Targets are Master GRUB menu ids: ubuntu, ubuntu-old, ubuntu-grub, trixie, trixie-old, forky, forky-old, fedora,
# fedora-old, arch, arch-lts, ubuntu-verify, trixie-verify, forky-verify, fedora-verify, arch-verify (checked against \EFI\debian\grub.cfg on the SanDisk ESP).
#
# Firmware: "bcdedit /set {fwbootmgr} bootsequence {id}" = UEFI BootNext (one boot only), the SanDisk entry found by
#   its description "SanDisk Extreme SSD*" (an HP auto entry, its number can change). BootOrder (Windows first) and
#   Windows' own boot entries are not changed, so BitLocker is not involved.
# GRUB: \EFI\debian\grubenv on the SanDisk ESP gets saved_entry=<id> (1024-byte GRUB environment block), written
#   through the ESP's volume path; no drive letter is assigned.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Target,
    [switch]$NoReboot,
    [string]$DiskNamePattern = $env:MULTIBOOT_USB_DISK_PATTERN,
    [string]$BootDescription = $env:MULTIBOOT_USB_BOOT_DESCRIPTION
)
$ErrorActionPreference = 'Stop'
if (-not $DiskNamePattern) { $DiskNamePattern = '*SanDisk*' }
if (-not $BootDescription) { $BootDescription = 'SanDisk Extreme SSD' }

$Ids = 'ubuntu', 'ubuntu-old', 'ubuntu-grub', 'trixie', 'trixie-old', 'forky', 'forky-old', 'fedora', 'fedora-old', 'arch', 'arch-lts', 'ubuntu-verify', 'trixie-verify', 'forky-verify', 'fedora-verify', 'arch-verify'
if ($Target -notin ($Ids + 'sandisk', 'status')) {
    throw "unknown target '$Target' (one of: $($Ids -join ', '), sandisk, status)"
}
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { throw 'run in an elevated PowerShell (Run as administrator)' }

$EspType = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
$CfgMark = '# Multiboot menu of the SanDisk ESP.'

# The SanDisk ESP: an EFI system partition on the SanDisk disk whose grub.cfg carries the multiboot header. Read
# through its volume path (\\?\Volume{...}\); if Windows gives it none, a drive letter is assigned for this run only
# and removed again at the end ($script:TempLetter). File access goes through .NET, which handles \\?\ paths.
$script:TempLetter = $null
function Test-MultibootEsp([string]$root) {
    $cfg = [IO.Path]::Combine($root, 'EFI\debian\grub.cfg')
    try { [IO.File]::Exists($cfg) -and ([IO.File]::ReadAllLines($cfg)[0] -eq $CfgMark) } catch { $false }
}
function Get-SanDiskEsp {
    $found = @()
    foreach ($disk in Get-Disk | Where-Object { $_.FriendlyName -like $DiskNamePattern }) {
        foreach ($p in Get-Partition -DiskNumber $disk.Number | Where-Object { $_.GptType -eq $EspType }) {
            $vol = $p.AccessPaths | Where-Object { $_ -like '\\?\Volume{*}\' } | Select-Object -First 1
            if ($vol -and (Test-MultibootEsp $vol)) { $found += $vol; continue }
            $p | Add-PartitionAccessPath -AssignDriveLetter
            $letter = (Get-Partition -DiskNumber $disk.Number -PartitionNumber $p.PartitionNumber).DriveLetter
            if ($letter -and (Test-MultibootEsp "${letter}:\")) { $found += "${letter}:\"; $script:TempLetter = $p }
            elseif ($letter) { $p | Remove-PartitionAccessPath -AccessPath "${letter}:\" }
        }
    }
    if ($found.Count -ne 1) { throw "need exactly one SanDisk ESP with the multiboot grub.cfg, found $($found.Count)" }
    $found[0]
}
function Remove-TempLetter {
    if ($script:TempLetter) {
        $p = Get-Partition -DiskNumber $script:TempLetter.DiskNumber -PartitionNumber $script:TempLetter.PartitionNumber
        if ($p.DriveLetter) { $p | Remove-PartitionAccessPath -AccessPath "$($p.DriveLetter):\" }
        $script:TempLetter = $null
    }
}

# The firmware boot entry of the SanDisk (bcdedit labels are localized, so match the id and the description only).
function Get-SanDiskBootId {
    $text = (bcdedit /enum firmware) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw 'bcdedit /enum firmware failed' }
    $ids = @()
    foreach ($block in $text -split "`n\s*`n") {
        if ($block -match [regex]::Escape($BootDescription) -and $block -match '(\{[0-9a-fA-F-]{36}\})') { $ids += $Matches[1] }
    }
    if ($ids.Count -ne 1) { throw "need exactly one firmware entry matching '$BootDescription', found $($ids.Count)" }
    $ids[0]
}

function Show-State($esp) {
    $envFile = [IO.Path]::Combine($esp, 'EFI\debian\grubenv')
    $saved = '(none: first entry)'
    if ([IO.File]::Exists($envFile)) {
        $line = [IO.File]::ReadAllLines($envFile) | Where-Object { $_ -like 'saved_entry=*' } | Select-Object -First 1
        if ($line) { $saved = $line.Substring('saved_entry='.Length) }
    }
    "ESP:          $esp"
    "GRUB default: $saved"
    (bcdedit /enum '{fwbootmgr}') | Where-Object { $_ -match '\{' } | ForEach-Object { "firmware:     $($_.Trim())" }
}

$esp = Get-SanDiskEsp
try {
    if ($Target -eq 'status') { Show-State $esp; return }

    $bootId = Get-SanDiskBootId
    if ($Target -ne 'sandisk') {
        $cfg = [IO.File]::ReadAllLines([IO.Path]::Combine($esp, 'EFI\debian\grub.cfg'))
        if (-not ($cfg | Where-Object { $_ -match "^menuentry .* --id $([regex]::Escape($Target)) \{" })) {
            throw "no menu entry with --id $Target in \EFI\debian\grub.cfg"
        }
        $body = "# GRUB Environment Block`nsaved_entry=$Target`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($body + ('#' * (1024 - $body.Length)))
        if ($bytes.Length -ne 1024) { throw 'bad grubenv size' }
        $envFile = [IO.Path]::Combine($esp, 'EFI\debian\grubenv')
        $tmp = "$envFile.new"
        [IO.File]::WriteAllBytes($tmp, $bytes)
        if ([IO.File]::Exists($envFile)) { [IO.File]::Delete($envFile) }
        [IO.File]::Move($tmp, $envFile)
    }
    bcdedit /set '{fwbootmgr}' bootsequence $bootId | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'bcdedit /set {fwbootmgr} bootsequence failed' }
    Show-State $esp
} finally {
    Remove-TempLetter
}
if (-not $NoReboot -and $Target -ne 'status') { "rebooting into $Target"; Restart-Computer -Force }
