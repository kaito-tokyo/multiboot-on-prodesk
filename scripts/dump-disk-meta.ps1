#Requires -RunAsAdministrator
<#
  READ-ONLY. Copies the partition-table areas and the ESP of the SanDisk to files so that
  they can be checked in WSL (sgdisk -v, fsck.fat -n, mtools). Nothing is written to the disk.

  Output: $HOME\multiboot-build\verify\
    head.bin  LBA 0..33   (protective MBR, primary GPT header, partition entries)
    tail.bin  last 33 LBAs (backup partition entries, backup GPT header)
    esp.bin   partition 1 (1 GiB)
    info.txt  disk size / sector size / partition offsets

  Run in an elevated PowerShell 7:
    .\scripts\dump-disk-meta.ps1 -DiskNumber <number>
#>
param(
    [Parameter(Mandatory = $true)][int]$DiskNumber,
    [string]$DiskFriendlyName = 'SanDisk Extreme SSD',
    [string]$OutputDir = "$HOME\multiboot-build\verify"
)
$ErrorActionPreference = 'Stop'
$d = Get-Disk -Number $DiskNumber
if ($d.FriendlyName -ne $DiskFriendlyName -or $d.BusType -ne 'USB') { throw "Disk $DiskNumber is not the expected USB disk '$DiskFriendlyName'." }
$out = $OutputDir
New-Item -ItemType Directory -Force $out | Out-Null
$ss = [int64]$d.LogicalSectorSize
$size = [int64]$d.Size
$p1 = Get-Partition -DiskNumber $DiskNumber -PartitionNumber 1

function Copy-Range([int64]$Offset, [int64]$Length, [string]$Path) {
    $fs = New-Object System.IO.FileStream("\\.\PhysicalDrive$DiskNumber", 'Open', 'Read', 'ReadWrite', 4096)
    $o = [System.IO.File]::Create($Path)
    try {
        $fs.Seek($Offset, 'Begin') | Out-Null
        $buf = New-Object byte[] (4MB)
        $left = $Length
        while ($left -gt 0) {
            $n = $fs.Read($buf, 0, [int][Math]::Min($buf.Length, $left))
            if ($n -le 0) { throw "short read at $Offset" }
            $o.Write($buf, 0, $n); $left -= $n
        }
    } finally { $fs.Dispose(); $o.Dispose() }
}

Copy-Range 0 (34 * $ss) "$out\head.bin"
Copy-Range ($size - 33 * $ss) (33 * $ss) "$out\tail.bin"
Copy-Range $p1.Offset $p1.Size "$out\esp.bin"
@"
DiskSize=$size
LogicalSectorSize=$ss
PhysicalSectorSize=$($d.PhysicalSectorSize)
P1Offset=$($p1.Offset)
P1Size=$($p1.Size)
"@ | Set-Content -Encoding ascii "$out\info.txt"
Get-ChildItem $out | Format-Table Name, Length -AutoSize
Write-Host "OK: dumped (read-only)." -ForegroundColor Green
