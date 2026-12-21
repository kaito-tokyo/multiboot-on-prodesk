#!/usr/bin/env bash
# Install the workspace's scripts/prodesk-reboot as /usr/local/sbin/prodesk-reboot (root:root 755) on every Linux of
# the ProDesk at once, from whichever of them is running (all are unencrypted ext4 LVs in vg_multiboot):
#   sudo bash scripts/deploy-prodesk-reboot.sh
# The running system is updated in place; the others are mounted under /run/prodesk-deploy/<lv> for the copy only.
# LVs that are mounted elsewhere are skipped. On Fedora the file gets the SELinux label of /usr/local/sbin (bin_t),
# since a file written from outside has none. The sudo rule (zz_prodesk-reboot / 20-prodesk-reboot) is only checked.
# Windows needs nothing: it runs scripts/prodesk-reboot.ps1 from the Syncthing folder.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
SRC=$WS/scripts/prodesk-reboot
VG=${MULTIBOOT_VG:-vg_multiboot}
LVS=(ubuntu trixie forky arch fedora)
DST=usr/local/sbin/prodesk-reboot
MNT=/run/prodesk-deploy

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
bash -n "$SRC"
want=$(sha256sum < "$SRC" | cut -d' ' -f1)

install_into() {  # root dir, lv name
  local root=$1 lv=$2 before="-" rule
  [ -d "$root/usr/local/sbin" ] || { echo "  $lv: no /usr/local/sbin, skipped"; return; }
  [ -e "$root/$DST" ] && before=$(sha256sum < "$root/$DST" | cut -c1-12)
  install -m 755 -o root -g root "$SRC" "$root/$DST"
  if grep -qsE '^SELINUX=(enforcing|permissive)' "$root/etc/selinux/config"; then  # Fedora; no setfattr on Ubuntu
    python3 -I -c 'import os,sys; os.setxattr(sys.argv[1], "security.selinux", b"system_u:object_r:bin_t:s0\0")' \
      "$root/$DST"
  fi
  [ "$(sha256sum < "$root/$DST" | cut -d' ' -f1)" = "$want" ] || { echo "  $lv: copy differs!"; exit 1; }
  rule=""
  for f in "$root"/etc/sudoers.d/zz_prodesk-reboot "$root"/etc/sudoers.d/20-prodesk-reboot; do
    [ -e "$f" ] && rule+="${f##*/} "
  done
  echo "  $lv: ${before} -> ${want:0:12}  sudo rule: ${rule:-MISSING}"
}

cur=$(findmnt -no SOURCE /)
echo "source ${want:0:12} ($SRC)"
for lv in "${LVS[@]}"; do
  dev=/dev/mapper/$VG-$lv
  [ -e "$dev" ] || { echo "  $lv: no LV, skipped"; continue; }
  if [ "$(readlink -f "$dev")" = "$(readlink -f "$cur")" ]; then
    install_into / "$lv (running)"
    continue
  fi
  if findmnt -rn -S "$dev" >/dev/null; then echo "  $lv: mounted elsewhere, skipped"; continue; fi
  mkdir -p "$MNT/$lv"
  mount "$dev" "$MNT/$lv"
  install_into "$MNT/$lv" "$lv" || true
  umount "$MNT/$lv"; rmdir "$MNT/$lv"
done
rmdir "$MNT" 2>/dev/null || true
echo "deploy-prodesk-reboot OK"
