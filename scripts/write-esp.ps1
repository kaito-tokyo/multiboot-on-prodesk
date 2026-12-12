#Requires -RunAsAdministrator
<#
  Partition the SanDisk Extreme SSD and write the prebuilt, VM-tested ESP image.

  Result (GPT):
    1: ESP  1 GiB  (EFI System, FAT32, label "ESP")  <- byte-for-byte copy of esp.img
    2: 64 GiB      (Microsoft basic data, NTFS, label "MAINT"; ISOs for GRUB loopback + file exchange)
    3: rest        (Linux LVM type, empty; pvcreate/vgcreate vg_multiboot from Linux afterwards)
  Layout changed 2026-11-21 (LOG.md step 13); before that partition 2 was the whole rest as LVM.

  Boot chain in the image: Debian shim -> Debian-signed systemd-boot (\EFI\BOOT\grubx64.efi).

  ALL DATA ON THE SANDISK IS DESTROYED. The script refuses to run unless disk 1 is
  the 931.5 GB USB "SanDisk Extreme SSD" and is not a boot/system disk.

  Run in an elevated PowerShell 7:
    & "$HOME\Syncthing\Workspaces\multiboot-on-prodesk\scripts\write-esp.ps1"
#>
param(
    [int]$DiskNumber = 1,
    [string]$Image = "$HOME\multiboot-build\esp-out\esp.img",
    # systemd-boot image built 2026-11-21 (rEFInd image was 5e4416fd...2413)
    [string]$ExpectedSha256 = '9b975fe06236094689db5afae1333eeadcb90653983de16c45354a406a631f5d'
)
$ErrorActionPreference = 'Stop'
$logDir = "$HOME\Syncthing\Workspaces\multiboot-on-prodesk\logs"
New-Item -ItemType Directory -Force $logDir | Out-Null
Start-Transcript -Path (Join-Path $logDir ("write-esp-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))) | Out-Null
try {
    $ESP = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
    $LVM = '{e6d6d379-f507-44c2-a23c-238f2a3df928}'
    $BDP = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'   # Microsoft basic data
    $GiB = 1GB; $MiB = 1MB

    # --- 0. Safety checks ------------------------------------------------------
    $d = Get-Disk -Number $DiskNumber
    $d | Format-List Number, FriendlyName, SerialNumber, BusType, Size, IsBoot, IsSystem, IsOffline, PartitionStyle
    if ($d.FriendlyName -ne 'SanDisk Extreme SSD') { throw "Disk $DiskNumber is '$($d.FriendlyName)', not the SanDisk. Aborting." }
    if ($d.BusType -ne 'USB') { throw "Disk $DiskNumber is not USB. Aborting." }
    if ($d.IsBoot -or $d.IsSystem) { throw "Disk $DiskNumber is a boot/system disk. Aborting." }
    if ($d.Size -lt 900GB -or $d.Size -gt 1100GB) { throw "Unexpected size $($d.Size). Aborting." }

    Write-Host "Checking image hash..."
    $h = (Get-FileHash -Algorithm SHA256 $Image).Hash.ToLower()
    if ($h -ne $ExpectedSha256) { throw "esp.img hash mismatch: $h" }
    if ((Get-Item $Image).Length -ne $GiB) { throw "esp.img is not exactly 1 GiB" }

    # --- 1. New GPT layout -----------------------------------------------------
    if ($d.IsOffline) { Set-Disk -Number $DiskNumber -IsOffline $false }
    if ($d.IsReadOnly) { Set-Disk -Number $DiskNumber -IsReadOnly $false }
    if ((Get-Disk -Number $DiskNumber).PartitionStyle -ne 'RAW') {
        Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
    }
    Initialize-Disk -Number $DiskNumber -PartitionStyle GPT
    # Windows adds a Microsoft Reserved partition on GPT data disks; not wanted here.
    Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue |
        Where-Object Type -eq 'Reserved' | Remove-Partition -Confirm:$false

    $p1 = New-Partition -DiskNumber $DiskNumber -Offset (1 * $MiB) -Size $GiB -GptType $ESP
    $p2 = New-Partition -DiskNumber $DiskNumber -Offset (1 * $MiB + $GiB) -Size (64 * $GiB) -GptType $BDP
    $p2 | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'MAINT' -Confirm:$false | Out-Null
    try {
        $p3 = New-Partition -DiskNumber $DiskNumber -Offset (1 * $MiB + 65 * $GiB) -UseMaximumSize -GptType $LVM
    } catch {
        Write-Warning "Could not create the LVM partition ($($_.Exception.Message)); leaving the rest unallocated."
    }
    $p1 = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $p1.PartitionNumber
    if ($p1.Size -ne $GiB) { throw "ESP partition size is $($p1.Size), expected 1 GiB" }
    $offset = [int64]$p1.Offset
    Write-Host "ESP partition offset: $offset"

    # --- 2. Raw write of the image (disk offline => no volume is mounted) ------
    Set-Disk -Number $DiskNumber -IsOffline $true
    $buf = New-Object byte[] (4 * $MiB)
    $src = [System.IO.File]::OpenRead($Image)
    $dst = New-Object System.IO.FileStream("\\.\PhysicalDrive$DiskNumber", 'Open', 'ReadWrite', 'ReadWrite', 4096, 'WriteThrough')
    try {
        $dst.Seek($offset, 'Begin') | Out-Null
        while (($n = $src.Read($buf, 0, $buf.Length)) -gt 0) { $dst.Write($buf, 0, $n) }
        $dst.Flush()
    } finally { $src.Dispose(); $dst.Dispose() }

    # --- 3. Read back and compare ---------------------------------------------
    Write-Host "Verifying..."
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $rd = New-Object System.IO.FileStream("\\.\PhysicalDrive$DiskNumber", 'Open', 'Read', 'ReadWrite', 4096)
    try {
        $rd.Seek($offset, 'Begin') | Out-Null
        $left = [int64]$GiB
        while ($left -gt 0) {
            $n = $rd.Read($buf, 0, [int][Math]::Min($buf.Length, $left))
            if ($n -le 0) { throw "short read" }
            $sha.TransformBlock($buf, 0, $n, $null, 0) | Out-Null
            $left -= $n
        }
        $sha.TransformFinalBlock($buf, 0, 0) | Out-Null
    } finally { $rd.Dispose() }
    $got = ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLower()
    Write-Host "readback sha256: $got"
    if ($got -ne $ExpectedSha256) { throw "Readback hash mismatch!" }

    Set-Disk -Number $DiskNumber -IsOffline $false
    Get-Partition -DiskNumber $DiskNumber | Format-Table PartitionNumber, Offset, Size, GptType, Type -AutoSize
    Write-Host "OK: SanDisk ESP written and verified." -ForegroundColor Green
}
finally {
    Stop-Transcript | Out-Null
}
