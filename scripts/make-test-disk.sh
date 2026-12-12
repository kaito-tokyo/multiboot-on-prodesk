#!/usr/bin/env bash
# Build a 2 GiB test disk (same GPT layout + ESP image as the SanDisk) as a fixed VHD
# for booting in a Hyper-V Gen2 VM. Runs in WSL; converted to VHDX on the Windows side.
set -euo pipefail
WINUSER=${WINUSER:-$(cmd.exe /c "echo %USERNAME%" 2>/dev/null | tr -d '\r')}
B=${B:-/mnt/c/Users/$WINUSER/multiboot-build}
WS=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p ~/mb-vm && cd ~/mb-vm
rm -f esptest.raw
truncate -s 2G esptest.raw
sgdisk -o -n1:2048:+1G -t1:ef00 -c1:ESP -n2:0:0 -t2:8e00 -c2:multiboot-lvm esptest.raw >/dev/null
gunzip -c "$B/esp-out/esp.img.gz" | dd of=esptest.raw bs=1M seek=1 conv=notrunc,sparse status=none
tr -d '\r' < "$WS/scripts/raw2vhd.py" > raw2vhd.py
python3 raw2vhd.py esptest.raw
rm -f "$B/vm/esptest.vhd"
cp --sparse=always esptest.raw "$B/vm/esptest.vhd"
echo "test disk: $B/vm/esptest.vhd"
