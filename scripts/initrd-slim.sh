#!/usr/bin/env bash
# Smaller initramfs on Ubuntu/Debian on the ProDesk, and no boot-time wait for the network (LOG.md steps 50-53,
# first done by hand on forky). Debian uses initramfs-tools; Ubuntu 26.04 uses dracut (its update-initramfs is
# dracut's wrapper and ignores /etc/initramfs-tools):
#   sudo bash scripts/initrd-slim.sh
# - keeps a copy of every current initrd as /boot/initrd.img-<version>.most (recovery: in Master GRUB press e on the
#   entry and point "initrd" at that file);
# - initramfs-tools: MODULES=dep (/etc/initramfs-tools/conf.d/90-multiboot-dep), plus the root disk's driver path
#   listed in /etc/initramfs-tools/modules so it stays even if dep misdetects: SanDisk USB SSD -> xhci ->
#   uas/usb-storage -> sd_mod -> LVM -> ext4;
#   dracut: hostonly="yes" + the same drivers in add_drivers (/etc/dracut.conf.d/90-multiboot.conf);
# - disables cups-browsed (no printers; it was the only boot-time user of network-online.target);
# - rebuilds all initrds and checks that each of those modules is in it or built into the kernel.
set -euo pipefail

MODS=(xhci_pci xhci_hcd uas usb_storage sd_mod dm_mod ext4)
MARK='# multiboot-on-prodesk: root is on the SanDisk USB SSD; keep its drivers even with MODULES=dep'

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
command -v update-initramfs >/dev/null || { echo "no update-initramfs"; exit 1; }
if dpkg -S /usr/sbin/update-initramfs 2>/dev/null | grep -q '^dracut:'; then GEN=dracut; else GEN=initramfs-tools; fi
echo "initramfs generator: $GEN"

for f in /boot/initrd.img-*; do
  case "$f" in *.most) continue;; esac
  [ -e "$f.most" ] || { cp -a "$f" "$f.most"; echo "backup: $f.most"; }
done

if [ "$GEN" = dracut ]; then
  cat > /etc/dracut.conf.d/90-multiboot.conf <<EOF
# multiboot-on-prodesk: small initrd for this host; root is on the SanDisk USB SSD, keep its drivers explicitly.
# The kernel command line comes from Master GRUB, so do not bake one in.
hostonly="yes"
hostonly_cmdline="no"
add_drivers+=" ${MODS[*]} "
EOF
  # Undo what an earlier run of this script wrote for initramfs-tools (ignored on a dracut system).
  rm -f /etc/initramfs-tools/conf.d/90-multiboot-dep
  if grep -qxF "$MARK" /etc/initramfs-tools/modules 2>/dev/null; then
    sed -i "/^$(printf '%s' "$MARK" | sed 's/[][\/.*^$]/\\&/g')\$/,\$d" /etc/initramfs-tools/modules
  fi
else
  echo 'MODULES=dep' > /etc/initramfs-tools/conf.d/90-multiboot-dep
  if ! grep -qxF "$MARK" /etc/initramfs-tools/modules; then
    printf '%s\n' "$MARK" "${MODS[@]}" >> /etc/initramfs-tools/modules
  fi
fi

if systemctl list-unit-files cups-browsed.service >/dev/null 2>&1 && systemctl is-enabled -q cups-browsed.service 2>/dev/null; then
  systemctl disable --now cups-browsed.service
fi

update-initramfs -u -k all

rc=0
for f in /boot/initrd.img-*; do
  case "$f" in *.most) continue;; esac
  kver=${f#/boot/initrd.img-}
  if [ "$GEN" = dracut ]; then list=$(lsinitrd "$f" | awk '{print $NF}' | sed 's|^/||'); else list=$(lsinitramfs "$f"); fi
  for m in "${MODS[@]}"; do
    file=$(modinfo -k "$kver" -F filename "$m" 2>/dev/null || true)
    if [ "$file" = "(builtin)" ]; then continue; fi
    base=$(basename "${file:-$m.ko}"); base=${base%%.ko*}; base=${base//[-_]/[-_]}   # file names mix - and _
    grep -Eq "/${base}\.ko(\.[a-z0-9]+)?$" <<<"$list" || { echo "MISSING in $f: $m"; rc=1; }
  done
  grep -Eq '(^|/)etc/lvm/lvm.conf$|(^|/)usr/s?bin/lvm$|(^|/)sbin/lvm$' <<<"$list" || { echo "MISSING in $f: LVM"; rc=1; }
  printf '%s  %s -> %s bytes\n' "$kver" "$(stat -c %s "$f.most" 2>/dev/null || echo ?)" "$(stat -c %s "$f")"
done
[ "$rc" = 0 ] && echo "initrd-slim OK" || { echo "initrd-slim: check failed, do not reboot (restore the .most files)"; exit 1; }
