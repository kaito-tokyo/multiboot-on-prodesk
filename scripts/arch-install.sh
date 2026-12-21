#!/usr/bin/env bash
# Install Arch Linux into LV vg_multiboot/arch from the running Ubuntu (HANDOFF-arch.md section 4). Run each step with
# sudo, in order, and check its output before the next one:
#   sudo bash scripts/arch-install.sh lv          create LV arch (150G) + ext4            (once)
#   sudo bash scripts/arch-install.sh base        bootstrap env + pacstrap into the LV
#   sudo bash scripts/arch-install.sh config      fstab, locale, keyboard, local user, services
#   sudo bash scripts/arch-install.sh secureboot  TPM-resident MOK key + certificate      (once; then mokutil --import)
#   sudo bash scripts/arch-install.sh uki         presets + post hook, build and sign UKIs into \EFI\arch
#   sudo bash scripts/arch-install.sh umount      unmount everything (also: "mount" to mount again)
# Writes only: the new LV, /var/tmp/archboot (bootstrap env), \EFI\arch\ on the ESP (signed UKIs only), and
# mok/tpm/ in the workspace. Never installs a boot loader, never touches \EFI\BOOT, \EFI\debian or NVRAM.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
source "$WS/scripts/installer-target.sh"
U=${SUDO_USER:?run with sudo from your user}
V=2026.11.01
TARBALL=${MULTIBOOT_ARCH_TARBALL:-$(getent passwd "$U" | cut -d: -f6)/multiboot-build/arch/archlinux-bootstrap-$V-x86_64.tar.zst}
VG=${MULTIBOOT_VG:-vg_multiboot} LV=arch SIZE=150G
DEV=/dev/$VG/$LV
ESP=/boot/efi
B=/var/tmp/archboot R=/var/tmp/archboot/root.x86_64 M=/var/tmp/archboot/root.x86_64/mnt
USERNAME=${MULTIBOOT_USERNAME:-$U} HOST=${MULTIBOOT_HOSTNAME:-prodesk-arch}
PKGS=(base linux linux-lts linux-firmware intel-ucode lvm2 e2fsprogs dosfstools ntfs-3g
      systemd-ukify sbsigntools binutils tpm2-tools tpm2-openssl mokutil
      networkmanager sudo vim man-db man-pages)

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
mountpoint -q "$ESP" && [ "$(findmnt -no LABEL "$ESP")" = ESP ] || { echo "$ESP is not the SanDisk ESP"; exit 1; }

mount_all() {
  [ -d "$R" ] || { echo "no bootstrap env in $R: run the base step"; exit 1; }
  mountpoint -q "$R" || mount --bind "$R" "$R"           # arch-chroot wants its root to be a mount point
  mount_target
  mkdir -p "$M/efi"; mountpoint -q "$M/efi" || mount --bind "$ESP" "$M/efi"
}
umount_all() {
  if mountpoint -q "$M"; then verify_target_mount; fi
  for p in "$M/efi" "$M" "$R"; do mountpoint -q "$p" && umount "$p"; done; true
}
in_boot() { "$R/bin/arch-chroot" "$R" "$@"; }            # the bootstrap environment
in_arch() { in_boot arch-chroot /mnt "$@"; }             # the installed system

step_lv() {
  lvs "$VG/$LV" >/dev/null 2>&1 && { echo "$VG/$LV already exists"; exit 1; }
  lvcreate -L "$SIZE" -n "$LV" "$VG"
  mkfs.ext4 -L arch "$DEV"
  lvs "$VG"; blkid "$DEV"
}

step_base() {
  sudo -u "$U" bash "$WS/scripts/arch-fetch-bootstrap.sh" --offline
  if [ ! -d "$R" ]; then
    mkdir -p "$B"; tar --zstd -xpf "$TARBALL" -C "$B" --numeric-owner
  fi
  mount_all
  [ -z "$(ls -A "$M" | grep -vx -e lost+found -e efi)" ] || echo "note: $M is not empty, pacstrap will add to it"
  cat > "$R/etc/pacman.d/mirrorlist" <<'EOF'
Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch
EOF
  in_boot pacman-key --init
  in_boot pacman-key --populate archlinux
  in_boot pacstrap -K /mnt "${PKGS[@]}"
  cp "$R/etc/pacman.d/mirrorlist" "$M/etc/pacman.d/mirrorlist"
  echo "base OK"
}

step_config() {
  mount_all
  local root_uuid esp_uuid
  root_uuid=$(blkid -s UUID -o value "$DEV"); esp_uuid=$(blkid -s UUID -o value "$(findmnt -no SOURCE "$ESP")")
  cat > "$M/etc/fstab" <<EOF
# <device>                                <dir>  <type>  <options>                              <dump> <fsck>
UUID=$root_uuid  /      ext4    rw,relatime                            0      1
UUID=$esp_uuid                             /efi   vfat    rw,relatime,umask=0077,noauto,x-systemd.automount  0  2
EOF
  echo "$HOST" > "$M/etc/hostname"
  printf '127.0.0.1\tlocalhost\n::1\t\tlocalhost\n127.0.1.1\t%s\n' "$HOST" > "$M/etc/hosts"
  ln -sf /usr/share/zoneinfo/Asia/Tokyo "$M/etc/localtime"
  printf '0.0 0 0.0\n0\nUTC\n' > "$M/etc/adjtime"                        # RTC in UTC, like Ubuntu
  sed -i -e 's/^#\(en_US.UTF-8 UTF-8\)/\1/' -e 's/^#\(ja_JP.UTF-8 UTF-8\)/\1/' "$M/etc/locale.gen"
  echo 'LANG=en_US.UTF-8' > "$M/etc/locale.conf"
  echo 'KEYMAP=jp106' > "$M/etc/vconsole.conf"
  mkdir -p "$M/etc/X11/xorg.conf.d"
  cat > "$M/etc/X11/xorg.conf.d/00-keyboard.conf" <<'EOF'
Section "InputClass"
        Identifier "system-keyboard"
        MatchIsKeyboard "on"
        Option "XkbLayout" "jp"
        Option "XkbModel" "jp106"
EndSection
EOF
  echo '%wheel ALL=(ALL:ALL) ALL' > "$M/etc/sudoers.d/10-wheel"; chmod 440 "$M/etc/sudoers.d/10-wheel"
  in_arch locale-gen
  id_exists=$(in_arch id -u "$USERNAME" 2>/dev/null || true)
  [ -n "$id_exists" ] || in_arch useradd -m -G wheel "$USERNAME"
  echo "== password for $USERNAME on Arch"
  in_arch passwd "$USERNAME"
  in_arch passwd -l root
  in_arch systemctl enable NetworkManager.service fstrim.timer systemd-timesyncd.service
  echo "config OK"
}

step_secureboot() {
  mount_all
  local d=$M/etc/kernel/secureboot
  if [ -e "$d/mok-tpm.key" ]; then echo "TPM key already exists: $d/mok-tpm.key"; else
    install -d -m 700 "$d"
    # Only the tpm2 provider is loaded, so the key can only be generated inside the TPM.
    in_arch openssl genpkey -provider tpm2 -algorithm RSA -pkeyopt bits:2048 -out /etc/kernel/secureboot/mok-tpm.key
    chmod 600 "$d/mok-tpm.key"
    in_arch openssl req -provider tpm2 -provider default -propquery '?provider=tpm2' -new -x509 \
      -key /etc/kernel/secureboot/mok-tpm.key -sha256 -days 36500 -subj '/CN=ProDesk multiboot MOK (TPM)' \
      -addext 'basicConstraints=critical,CA:TRUE' -addext 'subjectKeyIdentifier=hash' \
      -addext 'authorityKeyIdentifier=keyid:always' -out /etc/kernel/secureboot/mok-tpm.crt
    in_arch openssl x509 -in /etc/kernel/secureboot/mok-tpm.crt -outform DER -out /etc/kernel/secureboot/mok-tpm.cer
  fi
  head -1 "$d/mok-tpm.key" | grep -qx -- '-----BEGIN TSS2 PRIVATE KEY-----' || { echo "mok-tpm.key is not a TPM key"; exit 1; }
  # The certificate's public key must be the TPM key's.
  [ "$(in_arch openssl pkey -provider tpm2 -provider default -in /etc/kernel/secureboot/mok-tpm.key -pubout | sha256sum)" = \
    "$(openssl x509 -in "$d/mok-tpm.crt" -noout -pubkey | sha256sum)" ] || { echo "certificate does not match the key"; exit 1; }
  install -d -o "$U" -g "$U" "$WS/mok/tpm"
  install -m 644 -o "$U" -g "$U" "$d/mok-tpm.crt" "$d/mok-tpm.cer" "$WS/mok/tpm/"
  openssl x509 -in "$d/mok-tpm.crt" -noout -subject -fingerprint -sha1 -ext basicConstraints,subjectKeyIdentifier
  echo "secureboot OK. Next (on Ubuntu): sudo mokutil --import $WS/mok/tpm/mok-tpm.cer"
}

step_uki() {
  mount_all
  [ -e "$M/etc/kernel/secureboot/mok-tpm.key" ] || { echo "run the secureboot step first"; exit 1; }
  echo "root=UUID=$(blkid -s UUID -o value "$DEV") rw" > "$M/etc/kernel/cmdline"
  # The release verification boot (Master GRUB arch-verify): the same command line plus obr.autologin=1.
  echo "$(cat "$M/etc/kernel/cmdline") obr.autologin=1" > "$M/etc/kernel/cmdline-verify"
  mkdir -p "$M/etc/mkinitcpio.conf.d"
  echo 'HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block lvm2 filesystems fsck)' \
    > "$M/etc/mkinitcpio.conf.d/10-multiboot.conf"
  cat > "$M/etc/mkinitcpio.d/linux.preset" <<'EOF'
# multiboot-on-prodesk: UKI only, built unsigned into staging; /etc/initcpio/post/uki-sign signs it into \EFI\arch.
ALL_kver="/boot/vmlinuz-linux"
PRESETS=('default' 'verify')
default_uki="/var/lib/uki-staging/arch-linux.efi"
# Release verification boot of obs-backgroundremoval (Master GRUB arch-verify): /etc/kernel/cmdline-verify.
verify_uki="/var/lib/uki-staging/arch-linux-verify.efi"
verify_options="--cmdline /etc/kernel/cmdline-verify"
EOF
  # linux-lts: the same kind of UKI (autodetect). A no-autodetect fallback UKI was 243 MB and never booted on the HP.
  cat > "$M/etc/mkinitcpio.d/linux-lts.preset" <<'EOF'
# multiboot-on-prodesk: UKI only, built unsigned into staging; /etc/initcpio/post/uki-sign signs it into \EFI\arch.
ALL_kver="/boot/vmlinuz-linux-lts"
PRESETS=('default')
default_uki="/var/lib/uki-staging/arch-linux-lts.efi"
EOF
  install -d -m 700 "$M/var/lib/uki-staging"
  install -D -m 755 "$WS/scripts/arch-uki-sign" "$M/etc/initcpio/post/uki-sign"
  in_arch mkinitcpio -P
  rm -f "$M"/boot/initramfs-linux*.img                    # images of the default presets from pacstrap
  ls -l "$M/efi/EFI/arch/"
  for f in "$M"/efi/EFI/arch/*.efi; do sbverify --cert "$M/etc/kernel/secureboot/mok-tpm.crt" "$f"; done
  echo "uki OK"
}

case "${1:-}" in
  lv) step_lv;; base) step_base;; config) step_config;; secureboot) step_secureboot;; uki) step_uki;;
  mount) mount_all; echo "mounted at $M";; umount) umount_all; echo "unmounted";;
  *) sed -n '2,12p' "$0"; exit 1;;
esac
