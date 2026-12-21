#!/usr/bin/env bash
# Install Fedora Workstation 45 (GNOME) into LV vg_multiboot/fedora from the running Ubuntu, without a boot loader.
# Fedora's own dnf runs in the official Fedora container (Docker on Ubuntu) with --installroot on the mounted LV, so
# packages are verified with Fedora's keys. Master GRUB boots Fedora's kernel directly (/boot/vmlinuz,
# /boot/initramfs.img: symlinks kept by scripts/fedora-kernel-symlinks.install); Fedora's kernels are signed under
# the Fedora Secure Boot CA, which must be enrolled in MOK (mok/fedora/fedora-ca.cer). Run each step with sudo:
#   sudo bash scripts/fedora-install.sh lv       create LV fedora (150G) + ext4                 (once)
#   sudo bash scripts/fedora-install.sh base     Workstation + kernel + tools, in the container
#   sudo bash scripts/fedora-install.sh initrd   (only for a base made before 2026-11-22 23:00) hostonly, no rescue
#   sudo bash scripts/fedora-install.sh config   fstab, locale, keyboard, local user, SSH,
#                                                sudo rules, Syncthing, prodesk-reboot
#   sudo bash scripts/fedora-install.sh umount   unmount (also: "mount")
# Writes only the new LV. The ESP is never mounted inside; grub2-efi*, grub2-pc*, shim*, systemd-boot* are excluded
# (grub2-common stays: its kernel-install plugin only writes /boot and /boot/loader/entries on the root LV).
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
U=${SUDO_USER:?run with sudo from your user}
VG=${MULTIBOOT_VG:-vg_multiboot} LV=fedora SIZE=150G
DEV=/dev/$VG/$LV
M=/var/tmp/fedora
RELEASE=45
IMAGE=registry.fedoraproject.org/fedora:$RELEASE
USERNAME=${MULTIBOOT_USERNAME:-$U} HOST=${MULTIBOOT_HOSTNAME:-prodesk-fedora}
EXCLUDE='grub2-efi*,grub2-pc*,shim*,systemd-boot*,dracut-config-rescue'
MODS=(xhci_pci xhci_hcd uas usb_storage sd_mod dm_mod ext4)
PKGS=(@workstation-product-environment kernel lvm2 openssh-server efibootmgr mokutil sbsigntools
      langpacks-ja ibus-mozc google-noto-sans-cjk-fonts syncthing vim-enhanced)

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

mount_all() {
  lvs "$VG/$LV" >/dev/null 2>&1 || { echo "no LV $VG/$LV: run the lv step"; exit 1; }
  mkdir -p "$M"; mountpoint -q "$M" || mount "$DEV" "$M"
  [ -d "$M/etc" ] || return 0
  mkdir -p "$M/dev" "$M/proc" "$M/sys"
  mountpoint -q "$M/dev"  || { mount --rbind /dev "$M/dev"; mount --make-rslave "$M/dev"; }
  mountpoint -q "$M/proc" || mount -t proc proc "$M/proc"
  mountpoint -q "$M/sys"  || mount -t sysfs sys "$M/sys"
}
chroot_pids() {
  local p r
  for p in /proc/[0-9]*; do r=$(readlink "$p/root" 2>/dev/null) || continue; [ "$r" = "$M" ] && echo "${p#/proc/}"; done; true
}
umount_all() {
  local pids; pids=$(chroot_pids)
  [ -z "$pids" ] || { echo "processes still run inside $M:"; ps -o pid,etime,args -p "${pids//$'\n'/,}"; exit 1; }
  mountpoint -q "$M" && umount -R "$M"; true
}
in_fed() { LC_ALL=C.UTF-8 chroot "$M" "$@"; }

# hostonly: the initrd is built on this very PC (in a chroot or container on Ubuntu, same hardware and the same kind
# of root: ext4 on LVM on the SanDisk USB SSD); a generic one with every firmware file is 243 MB, like the Arch
# fallback UKI that never booted. The root disk's drivers are listed explicitly; no baked-in command line (Master
# GRUB passes it).
write_dracut_conf() {
  cat > "$M/etc/dracut.conf.d/90-multiboot.conf" <<EOF
# multiboot-on-prodesk: small initrd for this PC; root is on the SanDisk USB SSD, keep its drivers explicitly.
hostonly="yes"
hostonly_cmdline="no"
add_drivers+=" ${MODS[*]} "
EOF
}

step_lv() {
  lvs "$VG/$LV" >/dev/null 2>&1 && { echo "$VG/$LV already exists"; exit 1; }
  lvcreate -L "$SIZE" -n "$LV" "$VG"
  mkfs.ext4 -L "$LV" "$DEV"
  lvs "$VG"; blkid "$DEV"
}

step_base() {
  command -v docker >/dev/null || { echo "docker is needed"; exit 1; }
  mkdir -p "$M"; mountpoint -q "$M" || mount "$DEV" "$M"
  [ -z "$(find "$M" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)" ] || { echo "$M is not empty"; exit 1; }
  # Prepared before any package: no boot loader (and no 243 MB rescue initrd), kernel-install only into /boot, the
  # dracut settings, the symlink plugin, a machine id (Fedora's 20-grub.install skips kernels without one).
  install -d "$M/etc/dnf/libdnf5.conf.d" "$M/etc/kernel/install.d" "$M/etc/dracut.conf.d"
  printf '[main]\n# multiboot-on-prodesk: Master GRUB on the SanDisk ESP boots this system; never install a boot loader.\nexcludepkgs=%s\n' \
    "$EXCLUDE" > "$M/etc/dnf/libdnf5.conf.d/90-multiboot.conf"
  printf '# multiboot-on-prodesk: kernels and BLS entries go to /boot on the root LV, never to the ESP\nBOOT_ROOT=/boot\n' \
    > "$M/etc/kernel/install.conf"
  write_dracut_conf
  install -m 755 "$WS/scripts/fedora-kernel-symlinks.install" "$M/etc/kernel/install.d/99-multiboot-symlinks.install"
  tr -d - < /proc/sys/kernel/random/uuid > "$M/etc/machine-id"
  docker run --rm -i --privileged -v "$M:/mnt" "$IMAGE" bash -s -- "$RELEASE" "$EXCLUDE" "${PKGS[@]}" <<'EOS'
set -euo pipefail
rel=$1 excl=$2; shift 2
mkdir -p /mnt/dev /mnt/proc /mnt/sys
mount --rbind /dev /mnt/dev; mount --make-rslave /mnt/dev; mount -t proc proc /mnt/proc; mount -t sysfs sys /mnt/sys
dnf -y --installroot=/mnt --releasever="$rel" --use-host-config --setopt=excludepkgs="$excl" install "$@"
umount -R /mnt/dev /mnt/proc /mnt/sys
EOS
  ls -l "$M"/boot/vmlinuz* "$M"/boot/initramfs*
  for k in "$M"/boot/vmlinuz-*; do sbverify --list "$k" | grep -E 'subject|issuer'; done
  chroot "$M" rpm -qa 'grub2*' 'shim*' 'systemd-boot*' | sort
  echo "base OK"
}

# For a base installed before the settings above: hostonly initrd, no rescue image.
step_initrd() {
  mount_all
  write_dracut_conf
  sed -i 's/^excludepkgs=.*/excludepkgs='"$EXCLUDE"'/' "$M/etc/dnf/libdnf5.conf.d/90-multiboot.conf"
  in_fed rpm -q dracut-config-rescue >/dev/null 2>&1 && in_fed rpm -e dracut-config-rescue
  rm -f "$M"/boot/vmlinuz-0-rescue-* "$M"/boot/initramfs-0-rescue-* "$M"/boot/loader/entries/*-0-rescue.conf
  local v
  for v in "$M"/lib/modules/*/; do
    v=$(basename "$v")
    in_fed dracut -f "/boot/initramfs-$v.img" "$v"
  done
  ls -l "$M"/boot/initramfs* "$M"/boot/vmlinuz*
  echo "initrd OK"
}

step_config() {
  mount_all
  local root_uuid esp_uuid
  root_uuid=$(blkid -s UUID -o value "$DEV")
  esp_uuid=$(blkid -s UUID -o value "$(findmnt -no SOURCE /boot/efi)")
  cat > "$M/etc/fstab" <<EOF
UUID=$root_uuid  /          ext4  defaults                               1 1
# The SanDisk ESP: only prodesk-reboot reads/writes it (\\EFI\\debian\\grubenv); mounted on first access, root only.
UUID=$esp_uuid                             /boot/efi  vfat  umask=0077,noauto,x-systemd.automount  0 2
EOF
  echo "$HOST" > "$M/etc/hostname"
  ln -sf ../usr/share/zoneinfo/Asia/Tokyo "$M/etc/localtime"
  echo 'LANG=en_US.UTF-8' > "$M/etc/locale.conf"
  echo 'KEYMAP=jp106' > "$M/etc/vconsole.conf"
  install -d "$M/etc/X11/xorg.conf.d"
  printf 'Section "InputClass"\n        Identifier "system-keyboard"\n        MatchIsKeyboard "on"\n        Option "XkbLayout" "jp"\n        Option "XkbModel" "jp106"\nEndSection\n' \
    > "$M/etc/X11/xorg.conf.d/00-keyboard.conf"
  in_fed id -u "$USERNAME" >/dev/null 2>&1 || in_fed useradd -m -G wheel "$USERNAME"
  echo "== password for $USERNAME on Fedora"
  in_fed passwd "$USERNAME"
  in_fed passwd -l root
  install -d -m 700 -o 1000 -g 1000 "$M/home/$USERNAME/.ssh"
  cat "$(getent passwd "$U" | cut -d: -f6)/.ssh/authorized_keys" > "$M/home/$USERNAME/.ssh/authorized_keys"
  chown 1000:1000 "$M/home/$USERNAME/.ssh/authorized_keys"; chmod 600 "$M/home/$USERNAME/.ssh/authorized_keys"
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' \
    > "$M/etc/ssh/sshd_config.d/10-hardening.conf"
  install -m 755 "$WS/scripts/prodesk-reboot" "$M/usr/local/sbin/prodesk-reboot"
  # Fedora's sudo secure_path has no /usr/local: an alias (as on Debian) + password-free prodesk-reboot.
  grep -q 'alias prodesk-reboot=' "$M/home/$USERNAME/.bashrc" 2>/dev/null \
    || echo "alias prodesk-reboot='sudo /usr/local/sbin/prodesk-reboot'" >> "$M/home/$USERNAME/.bashrc"
  chown 1000:1000 "$M/home/$USERNAME/.bashrc"
  printf '%s\n' '# multiboot-on-prodesk: switch the OS unattended (e.g. over SSH)' \
    "$USERNAME ALL=(root) NOPASSWD: /usr/local/sbin/prodesk-reboot" > "$M/etc/sudoers.d/zz_prodesk-reboot"
  chmod 440 "$M/etc/sudoers.d/zz_prodesk-reboot"
  in_fed visudo -c
  in_fed systemctl preset-all
  in_fed systemctl enable sshd.service
  in_fed systemctl set-default graphical.target
  mkdir -p "$M/var/lib/systemd/linger"; touch "$M/var/lib/systemd/linger/$USERNAME"
  install -d -o 1000 -g 1000 "$M/home/$USERNAME/.config" "$M/home/$USERNAME/.config/systemd" \
    "$M/home/$USERNAME/.config/systemd/user" "$M/home/$USERNAME/.config/systemd/user/default.target.wants"
  ln -sfn /usr/lib/systemd/user/syncthing.service \
    "$M/home/$USERNAME/.config/systemd/user/default.target.wants/syncthing.service"
  chown -h 1000:1000 "$M/home/$USERNAME/.config/systemd/user/default.target.wants/syncthing.service"
  # SELinux labels now, with Fedora's own setfiles and policy (as image builders do): a root file system without labels
  # boots in enforcing mode with systemd running in the wrong domain ("Unable to fix SELinux security context ...:
  # Permission denied") and .autorelabel never gets a chance. Ubuntu has no SELinux LSM, so the xattrs are just written.
  in_fed setfiles -F -e /proc -e /sys -e /dev -e /boot/efi /etc/selinux/targeted/contexts/files/file_contexts /
  rm -f "$M/.autorelabel"
  echo "config OK"
}

case "${1:-}" in
  lv) step_lv;; base) step_base;; initrd) step_initrd;; config) step_config;;
  mount) mount_all; echo "mounted at $M";; umount) umount_all; echo "unmounted";;
  *) sed -n '2,14p' "$0"; exit 1;;
esac
