#!/usr/bin/env bash
# Check that the SanDisk is in a form UEFI firmware can boot from (runs in WSL, read-only).
#   verify-disk.sh            -> checks the dumps from dump-disk-meta.ps1 (GPT + ESP)
#   verify-disk.sh --image    -> checks only the FAT32 image esp-out/esp.img
set -uo pipefail
WINUSER=${WINUSER:-$(cmd.exe /c "echo %USERNAME%" 2>/dev/null | tr -d '\r')}
if [ -n "$WINUSER" ] && [ -d "/mnt/c/Users/$WINUSER" ]; then B=${B:-/mnt/c/Users/$WINUSER/multiboot-build}; else B=${B:-$HOME/multiboot-build}; fi
V=$B/verify
export PATH=~/mb-tools/root/usr/bin:~/mb-tools/root/usr/sbin:$PATH
export LD_LIBRARY_PATH=~/mb-tools/root/usr/lib/x86_64-linux-gnu
FAIL=0
ok()  { echo "  OK   $*"; }
ng()  { echo "  FAIL $*"; FAIL=1; }

if [ "${1:-}" = "--image" ]; then ESP=$B/esp-out/esp.img; else ESP=$V/esp.bin; fi

if [ "${1:-}" != "--image" ]; then
  # shellcheck disable=SC1090
  source <(tr -d '\r' < "$V/info.txt")
  echo "== Disk: size=$DiskSize logical=$LogicalSectorSize physical=$PhysicalSectorSize"
  [ "$LogicalSectorSize" = 512 ] && ok "512-byte logical sectors (FAT/GPT built for 512)" || ng "logical sector size $LogicalSectorSize"

  echo "== Protective MBR"
  python3 - "$V/head.bin" "$DiskSize" <<'EOF' || FAIL=1
import struct, sys
d = open(sys.argv[1], 'rb').read(); size = int(sys.argv[2]); lbas = size // 512
mbr = d[:512]
bad = []
def r(ok, msg):
    print(("  OK   " if ok else "  FAIL ") + msg)
    if not ok: bad.append(msg)
r(mbr[510:512] == b'\x55\xaa', "MBR signature 55AA")
parts = [mbr[446+16*i:462+16*i] for i in range(4)]
used = [p for p in parts if p[4] != 0]
r(len(used) == 1 and used[0][4] == 0xEE, f"exactly one MBR entry of type 0xEE (found {[hex(p[4]) for p in used]})")
p = used[0]; start, count = struct.unpack('<II', p[8:16])
r(start == 1, f"0xEE entry starts at LBA 1 (={start})")
if count == min(lbas - 1, 0xFFFFFFFF):
    r(True, f"0xEE entry size = disk size - 1 ({count} sectors)")
else:
    # UEFI spec wants disk size - 1 (0xFFFFFFFF only when too large). Windows always writes
    # 0xFFFFFFFF; firmware only checks for the 0xEE type, so this is accepted in practice.
    r(count == 0xFFFFFFFF, f"0xEE entry size {count:#x} (Windows convention 0xFFFFFFFF; spec value would be {lbas-1})")
r(p[0] == 0x00, f"boot indicator 0x00 (={p[0]:#04x}); UEFI spec requires it not to be set")
sys.exit(1 if bad else 0)
EOF

  echo "== GPT (sgdisk on a sparse copy with the real header/tail areas)"
  rm -f /tmp/gptcheck.img; truncate -s "$DiskSize" /tmp/gptcheck.img
  dd if="$V/head.bin" of=/tmp/gptcheck.img conv=notrunc status=none
  dd if="$V/tail.bin" of=/tmp/gptcheck.img bs=512 seek=$(( DiskSize/512 - 33 )) conv=notrunc status=none
  v=$(sgdisk -v /tmp/gptcheck.img 2>&1); echo "$v" | sed 's/^/       /'
  echo "$v" | grep -q 'No problems found' && ok "sgdisk -v: no problems (CRCs, backup header, overlaps)" || ng "sgdisk -v reported problems"
  sgdisk -p /tmp/gptcheck.img | tail -3 | sed 's/^/       /'
  t1=$(sgdisk -i 1 /tmp/gptcheck.img | awk -F': ' '/Partition GUID code/{print $2}')
  [[ "$t1" == C12A7328-F81F-11D2-BA4B-00A0C93EC93B* ]] && ok "partition 1 type = EFI System ($t1)" || ng "partition 1 type $t1"
  s1=$(sgdisk -i 1 /tmp/gptcheck.img | awk -F': ' '/First sector/{print $2+0}')
  [ "$s1" = 2048 ] && ok "partition 1 starts at LBA 2048 (1 MiB aligned)" || ng "partition 1 starts at $s1"
  # Layout since 2026-11-21: p2 = 64 GiB "MAINT" (basic data; NTFS since 2026-11-22), p3 = rest, Linux LVM
  t2=$(sgdisk -i 2 /tmp/gptcheck.img | awk -F': ' '/Partition GUID code/{print $2}')
  [[ "$t2" == EBD0A0A2-B9E5-4433-87C0-68B6B72699C7* ]] && ok "partition 2 type = Microsoft basic data" || ng "partition 2 type $t2"
  r2=$(sgdisk -i 2 /tmp/gptcheck.img | awk -F': ' '/First sector/{f=$2+0} /Last sector/{l=$2+0} END{print f, l}')
  [ "$r2" = "2099200 136316927" ] && ok "partition 2 = LBA 2099200-136316927 (64 GiB)" || ng "partition 2 range $r2"
  t3=$(sgdisk -i 3 /tmp/gptcheck.img | awk -F': ' '/Partition GUID code/{print $2}')
  [[ "$t3" == E6D6D379-F507-44C2-A23C-238F2A3DF928* ]] && ok "partition 3 type = Linux LVM" || ng "partition 3 type $t3"
  s3=$(sgdisk -i 3 /tmp/gptcheck.img | awk -F': ' '/First sector/{print $2+0}')
  [ "$s3" = 136316928 ] && ok "partition 3 starts at LBA 136316928" || ng "partition 3 starts at $s3"
  rm -f /tmp/gptcheck.img
fi

echo "== FAT32 file system on the ESP ($ESP)"
python3 - "$ESP" <<'EOF' || FAIL=1
import struct, sys
b = open(sys.argv[1], 'rb').read(512)
bad = []
def r(ok, msg):
    print(("  OK   " if ok else "  FAIL ") + msg)
    if not ok: bad.append(msg)
bps, spc, rsv, nfat = struct.unpack('<HBHB', b[11:17])
media = b[21]; hidden, tot32 = struct.unpack('<II', b[28:36]); fatsz = struct.unpack('<I', b[36:40])[0]
rootclus, fsinfo, bkboot = struct.unpack('<IHH', b[44:52]); fstype = b[82:90]
clusters = (tot32 - rsv - nfat*fatsz) // spc
print(f"       bytes/sector={bps} sectors/cluster={spc} reserved={rsv} FATs={nfat} FATsize={fatsz} total={tot32}")
print(f"       hidden={hidden} rootcluster={rootclus} fsinfo={fsinfo} backupboot={bkboot} type={fstype!r} media={media:#x}")
r(b[510:512] == b'\x55\xaa', "boot sector signature 55AA")
r(bps == 512, "512 bytes per sector (matches the disk)")
r(clusters >= 65525, f"cluster count {clusters} >= 65525, so it is FAT32 by the spec's definition (UEFI decides by count)")
r(fstype == b'FAT32   ', "FS type string 'FAT32'")
r(tot32 == 2097152, "volume size = partition size (2097152 sectors)")
r(hidden in (0, 2048), f"hidden sectors {hidden} (UEFI FAT driver ignores this field)")
sys.exit(1 if bad else 0)
EOF
fsck.fat -n -v "$ESP" 2>&1 | sed 's/^/       /' | tail -6
fsck.fat -n "$ESP" >/dev/null 2>&1 && ok "fsck.fat -n: clean" || ng "fsck.fat reported errors"
lab=$(fatlabel "$ESP" 2>/dev/null); echo "       label: $lab"

echo "== Boot files"
rm -rf /tmp/espx; mkdir -p /tmp/espx
mcopy -i "$ESP" -s -n ::/EFI ::/mok ::/multiboot /tmp/espx/ 2>/dev/null
for f in EFI/BOOT/BOOTX64.EFI EFI/BOOT/grubx64.efi EFI/BOOT/mmx64.efi EFI/debian/grub.cfg multiboot/backup-EFI-BOOT/debian-grub.cfg; do
  [ -s "/tmp/espx/$f" ] && ok "present: \\${f//\//\\}" || ng "missing: $f"
done
mdir -i "$ESP" ::/EFI/BOOT 2>/dev/null | grep -iq '^BOOTX64  EFI' && ok "8.3 short name BOOTX64.EFI exists (fallback path lookup)" || ng "no 8.3 entry BOOTX64.EFI"
for f in EFI/BOOT/BOOTX64.EFI EFI/BOOT/grubx64.efi EFI/BOOT/mmx64.efi; do
  python3 - "/tmp/espx/$f" "$f" <<'EOF' || FAIL=1
import struct, sys
d = open(sys.argv[1], 'rb').read(); n = sys.argv[2]
pe = struct.unpack('<I', d[0x3c:0x40])[0]
mach = struct.unpack('<H', d[pe+4:pe+6])[0]; opt = pe + 24
magic = struct.unpack('<H', d[opt:opt+2])[0]; sub = struct.unpack('<H', d[opt+68:opt+70])[0]
okk = d[:2] == b'MZ' and d[pe:pe+4] == b'PE\0\0' and mach == 0x8664 and magic == 0x20b and sub == 10
print(("  OK   " if okk else "  FAIL ") + f"{n}: PE32+ x86-64 EFI application (machine={mach:#x} subsystem={sub})")
sys.exit(0 if okk else 1)
EOF
done
(cd /tmp/espx && tr -d '\r' < multiboot/manifest.sha256 | grep -v ' ./multiboot/manifest.sha256$' | sha256sum -c --quiet -) \
  && ok "all files match multiboot/manifest.sha256" || ng "manifest mismatch"
rm -rf /tmp/espx

echo; [ $FAIL = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $FAIL
