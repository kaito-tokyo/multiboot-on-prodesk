#!/usr/bin/env bash
# Build the FAT32 image of the SanDisk ESP from the workspace (Linux, no root needed).
#   scripts/build-esp.sh            -> $OUT/esp.img (+ .gz), $OUT/tree, $OUT/manifest.sha256
# OUT defaults to ~/multiboot-build/esp-out (outside Syncthing: the image is 1 GiB).
#
# Boot chain:  firmware (MS UEFI CA 2011) -> Debian shim (\EFI\BOOT\BOOTX64.EFI)
#              -> Master GRUB = Debian-signed GRUB (\EFI\BOOT\grubx64.efi, reads \EFI\debian\grub.cfg)
#              -> menu entries chainload \EFI\<distro>\shimx64.efi or MOK-signed UKIs
#
# Inputs, all in the workspace (verified by scripts/fetch-inputs.sh --offline, run first):
#   inputs/debian/pool/shim-signed_*.deb                 shimx64.efi.signed (MS UEFI CA 2011)
#   inputs/debian/pool/shim-helpers-amd64-signed_*.deb   mmx64.efi.signed (MokManager)
#   inputs/debian/pool/grub-efi-amd64-signed_*.deb       grubx64.efi.signed
#   inputs/microsoft/microsoft-uefi-ca-2023.cer
#   mok/yubikey/yubikey-mok.cer                          MOK certificate (key in YubiKey PIV slot 82)
#   esp/grub/grub.cfg, esp/README.txt
# Needs: dpkg-deb objdump sbverify openssl mtools (mformat mcopy mdir minfo) gzip.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$HOME/multiboot-build/esp-out}
POOL=$WS/inputs/debian/pool
VG=${MULTIBOOT_VG:-vg_multiboot}
UBUNTU_UUID=${MULTIBOOT_UBUNTU_UUID:-}
MOK_CER=${MULTIBOOT_MOK_CER:-$WS/mok/yubikey/yubikey-mok.cer}
MOK_SHA1=${MULTIBOOT_MOK_SHA1:-C1:36:D1:84:D6:75:4F:0F:7A:DB:6E:1D:28:9D:B2:41:84:6A:A2:60}

[[ "$VG" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || { echo "invalid MULTIBOOT_VG: $VG" >&2; exit 1; }
[[ -z "$UBUNTU_UUID" || "$UBUNTU_UUID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] \
  || { echo "invalid MULTIBOOT_UBUNTU_UUID: $UBUNTU_UUID" >&2; exit 1; }
if [ -n "$UBUNTU_UUID" ]; then
  ubuntu_root="search --no-floppy --fs-uuid --set=root $UBUNTU_UUID"
else
  ubuntu_root="set root=(lvm/vg_multiboot-ubuntu)"
fi

# OUT is wiped below: refuse anything that is not a dedicated directory outside the workspace.
case "$OUT" in
  /|"$HOME"|"$HOME"/|"$WS"|"$WS"/*|*/Syncthing|*/Syncthing/*) echo "refusing OUT=$OUT"; exit 1;;
esac

# 1. Inputs: re-check the Debian chain of trust and the certificates.
bash "$WS/scripts/fetch-inputs.sh" --offline
[ "$(openssl x509 -inform DER -in "$MOK_CER" -noout -fingerprint -sha1 | cut -d= -f2)" = "$MOK_SHA1" ] \
  || { echo "unexpected MOK certificate $MOK_CER"; exit 1; }

rm -rf "$OUT"; mkdir -p "$OUT/x"
for d in "$POOL"/shim-signed_*.deb "$POOL"/shim-helpers-amd64-signed_*.deb "$POOL"/grub-efi-amd64-signed_*.deb; do
  dpkg-deb -x "$d" "$OUT/x"
done
SHIM=$OUT/x/usr/lib/shim/shimx64.efi.signed
MM=$OUT/x/usr/lib/shim/mmx64.efi.signed
GRUB=$OUT/x/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed

# 2. EFI binaries: signer, .sbat, and every section on a SectionAlignment boundary
#    (HP firmware + shim 16.1 stop on unaligned sections, LOG.md / HANDOFF-systemd-boot.md).
check_efi() {  # file, expected issuer CN
  local f=$1 issuer=$2 sa
  sbverify --list "$f" 2>/dev/null | grep -E '^ +issuer: ' | grep -q "/CN=$issuer\$" \
    || { echo "$f: not signed by $issuer"; exit 1; }
  objdump -h "$f" | grep -q ' \.sbat ' || { echo "$f: no .sbat"; exit 1; }
  sa=$(( 0x$(objdump -p "$f" | awk '/^SectionAlignment/{print $2}') ))
  while read -r _ name _ vma _; do
    (( 0x$vma % sa == 0 )) || { echo "$f: unaligned section $name at 0x$vma"; exit 1; }
  done < <(objdump -h "$f" | grep -E '^ +[0-9]+ ')
  echo "  $(basename "$f"): $issuer, .sbat, sections aligned to $sa"
}
check_efi "$SHIM" 'Microsoft Corporation UEFI CA 2011'
check_efi "$MM"   'Debian Secure Boot CA'
check_efi "$GRUB" 'Debian Secure Boot CA'

# 3. Stage the ESP tree.
T=$OUT/tree
mkdir -p "$T/EFI/BOOT" "$T/EFI/debian" "$T/mok" "$T/multiboot/backup-EFI-BOOT"
cp "$SHIM" "$T/EFI/BOOT/BOOTX64.EFI"
cp "$MM"   "$T/EFI/BOOT/mmx64.efi"
cp "$GRUB" "$T/EFI/BOOT/grubx64.efi"   # rename only, no re-signing
tr -d '\r' < "$WS/esp/grub/grub.cfg" |
  sed -e "s|set root=(lvm/vg_multiboot-ubuntu)|$ubuntu_root|" \
      -e "s|vg_multiboot-|${VG//-/--}-|g" > "$T/EFI/debian/grub.cfg"
cp "$MOK_CER"                                         "$T/mok/multiboot-mok-yubikey.cer"
cp "$WS/inputs/microsoft/microsoft-uefi-ca-2023.cer"  "$T/mok/microsoft-uefi-ca-2023.cer"
# Pristine copy of the boot chain, in case a distro installer overwrites \EFI\BOOT or \EFI\debian.
cp "$T/EFI/BOOT/BOOTX64.EFI" "$T/EFI/BOOT/grubx64.efi" "$T/EFI/BOOT/mmx64.efi" "$T/multiboot/backup-EFI-BOOT/"
cp "$T/EFI/debian/grub.cfg" "$T/multiboot/backup-EFI-BOOT/debian-grub.cfg"
tr -d '\r' < "$WS/esp/README.txt" > "$T/multiboot/README.txt"
(cd "$T" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) > "$OUT/manifest.sha256"
cp "$OUT/manifest.sha256" "$T/multiboot/manifest.sha256"

# 4. FAT32 image exactly the size of partition 1 (1 GiB = 2097152 sectors).
truncate -s 1G "$OUT/esp.img"
mformat -i "$OUT/esp.img" -F -v ESP -T 2097152 -h 64 -s 32 ::
mcopy -i "$OUT/esp.img" -s -Q "$T/EFI" "$T/mok" "$T/multiboot" ::
minfo -i "$OUT/esp.img" :: | grep -E 'disk type|big size' || true
mdir -i "$OUT/esp.img" -/ -b :: | LC_ALL=C sort
gzip -1 -k -f "$OUT/esp.img"
sha256sum "$OUT/esp.img" "$OUT/esp.img.gz"
