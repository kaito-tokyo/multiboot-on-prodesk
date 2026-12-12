#!/usr/bin/env bash
# Install Debian 13 (trixie) or 14 (forky, testing) into its own LV from the running Ubuntu, without a boot loader:
# Master GRUB boots Debian's kernel directly (/vmlinuz, /initrd.img: Debian's own symlinks in the LV's root), and
# Debian's kernels are signed by Debian, which the Debian shim already trusts (no MOK). Run each step with sudo, in
# order, and check its output before the next one:
#   sudo bash scripts/debian-install.sh trixie lv       create LV trixie (100G) + ext4            (once)
#   sudo bash scripts/debian-install.sh trixie base      mmdebstrap: base system, kernel, firmware, SSH
#   sudo bash scripts/debian-install.sh trixie config    fstab, locale, JIS keyboard, user umireon (asks for a password)
#   sudo bash scripts/debian-install.sh trixie desktop   KDE Plasma, Japanese input and fonts, Syncthing
#   sudo bash scripts/debian-install.sh trixie umount    unmount everything (also: "mount")
# Same with forky (13/14 also work). Needs on Ubuntu: mmdebstrap, debian-archive-keyring (present).
# Writes only the new LV. Never mounts the ESP inside the new system, never installs a boot loader (grub*, shim*,
# systemd-boot* are pinned to -1 in the new system), never touches NVRAM.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
U=${SUDO_USER:?run with sudo from your user}
case "${1:-}" in
  13|trixie) N=13 SUITE=trixie SECURITY=1 ;;   # + trixie-updates, trixie-security
  14|forky)  N=14 SUITE=forky  SECURITY=0 ;;   # testing: no -updates/-security suites used
  *) sed -n '2,13p' "$0"; exit 1;;
esac
STEP=${2:-}
VG=vg_multiboot LV=$SUITE SIZE=100G   # LV, mount point and host named after the release
DEV=/dev/$VG/$LV
M=/var/tmp/$SUITE
USERNAME=umireon HOST=prodesk-$SUITE
MIRROR=http://deb.debian.org/debian
KEYRING=/usr/share/keyrings/debian-archive-keyring.gpg
COMPONENTS=main,contrib,non-free,non-free-firmware
BASE_PKGS=linux-image-amd64,firmware-linux,intel-microcode,lvm2,initramfs-tools,zstd,systemd-sysv,systemd-timesyncd,dbus,\
locales,console-setup,keyboard-configuration,sudo,network-manager,openssh-server,efibootmgr,mokutil,ca-certificates,\
curl,vim,less,bash-completion,man-db
DESKTOP_PKGS=(task-kde-desktop sddm fcitx5 fcitx5-mozc kde-config-fcitx5 fonts-noto-cjk fonts-noto-color-emoji syncthing)

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

mount_all() {
  lvs "$VG/$LV" >/dev/null 2>&1 || { echo "no LV $VG/$LV: run the lv step"; exit 1; }
  mkdir -p "$M"; mountpoint -q "$M" || mount "$DEV" "$M"
  [ -d "$M/etc" ] || return 0                        # before base: only the empty file system
  # /dev as one recursive bind, slave so that unmounting it never touches the host's /dev (umount -R works).
  mountpoint -q "$M/dev"  || { mount --rbind /dev "$M/dev"; mount --make-rslave "$M/dev"; }
  mountpoint -q "$M/proc" || mount -t proc proc "$M/proc"
  mountpoint -q "$M/sys"  || mount -t sysfs sys "$M/sys"
  # Package scripts must not start services (udev, sshd, NetworkManager...) inside the chroot on the running Ubuntu.
  if [ ! -e "$M/usr/sbin/policy-rc.d" ]; then
    printf '#!/bin/sh\n# multiboot-on-prodesk: installing from Ubuntu, no services in the chroot\nexit 101\n' \
      > "$M/usr/sbin/policy-rc.d"
    chmod 755 "$M/usr/sbin/policy-rc.d"
  fi
}
chroot_pids() {  # processes whose root is the new system
  local p r
  for p in /proc/[0-9]*; do
    r=$(readlink "$p/root" 2>/dev/null) || continue
    [ "$r" = "$M" ] && echo "${p#/proc/}"
  done; true
}
umount_all() {
  local pids
  pids=$(chroot_pids)
  [ -z "$pids" ] || { echo "processes still run inside $M (stop them first):"; ps -o pid,etime,args -p "${pids//$'\n'/,}"; exit 1; }
  grep -q 'multiboot-on-prodesk' "$M/usr/sbin/policy-rc.d" 2>/dev/null && rm -f "$M/usr/sbin/policy-rc.d"
  mountpoint -q "$M" && umount -R "$M"; true
}
in_deb() { LC_ALL=C.UTF-8 DEBIAN_FRONTEND=noninteractive chroot "$M" "$@"; }

step_lv() {
  lvs "$VG/$LV" >/dev/null 2>&1 && { echo "$VG/$LV already exists"; exit 1; }
  lvcreate -L "$SIZE" -n "$LV" "$VG"
  mkfs.ext4 -L "$LV" "$DEV"
  lvs "$VG"; blkid "$DEV"
}

step_base() {
  command -v mmdebstrap >/dev/null || { echo "install mmdebstrap first: sudo apt install mmdebstrap"; exit 1; }
  mount_all
  [ -z "$(find "$M" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)" ] || { echo "$M is not empty"; exit 1; }
  local c=${COMPONENTS//,/ } sources
  sources="deb $MIRROR $SUITE $c"
  [ "$SECURITY" = 1 ] && sources+=$'\n'"deb $MIRROR $SUITE-updates $c"$'\n'"deb http://security.debian.org/debian-security $SUITE-security $c"
  # The release signatures are checked against Ubuntu's copy of debian-archive-keyring.
  printf '%s\n' "$sources" | mmdebstrap --variant=important --keyring="$KEYRING" --include="$BASE_PKGS" \
    --skip=check/empty \
    --setup-hook='mkdir -p "$1/etc/apt/preferences.d" && printf "%s\n" \
      "# multiboot-on-prodesk: Master GRUB on the SanDisk ESP boots this system; never install a boot loader here." \
      "Package: grub* shim* systemd-boot* refind*" "Pin: release *" "Pin-Priority: -1" \
      > "$1/etc/apt/preferences.d/no-bootloader"' \
    "$SUITE" "$M" -
  mount_all
  ls -l "$M/vmlinuz" "$M/initrd.img"
  in_deb dpkg -l 'linux-image-*' | grep '^ii'
  for k in "$M"/boot/vmlinuz-*; do sbverify --list "$k" | grep -E 'subject|issuer'; done
  echo "base OK"
}

step_config() {
  mount_all
  local root_uuid esp_uuid
  root_uuid=$(blkid -s UUID -o value "$DEV")
  esp_uuid=$(blkid -s UUID -o value "$(findmnt -no SOURCE /boot/efi)")
  cat > "$M/etc/fstab" <<EOF
# <device>                                <dir>      <type> <options>                                            <dump> <pass>
UUID=$root_uuid  /          ext4   errors=remount-ro                                    0      1
# The SanDisk ESP: only prodesk-reboot reads/writes it (\\EFI\\debian\\grubenv); mounted on first access, root only.
UUID=$esp_uuid                             /boot/efi  vfat   umask=0077,noauto,x-systemd.automount                0      2
EOF
  echo "$HOST" > "$M/etc/hostname"
  printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n::1\t\tlocalhost ip6-localhost ip6-loopback\n' "$HOST" > "$M/etc/hosts"
  ln -sf /usr/share/zoneinfo/Asia/Tokyo "$M/etc/localtime"; echo Asia/Tokyo > "$M/etc/timezone"
  printf 'en_US.UTF-8 UTF-8\nja_JP.UTF-8 UTF-8\n' > "$M/etc/locale.gen"
  in_deb locale-gen
  in_deb update-locale LANG=en_US.UTF-8
  cat > "$M/etc/default/keyboard" <<'EOF'
XKBMODEL="jp106"
XKBLAYOUT="jp"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
EOF
  in_deb id -u "$USERNAME" >/dev/null 2>&1 || in_deb useradd -m -s /bin/bash -G sudo "$USERNAME"
  echo "== password for $USERNAME on Debian $N"
  in_deb passwd "$USERNAME"
  in_deb passwd -l root
  # Mac's keys, as on the other systems (password login over SSH stays off).
  install -d -m 700 -o 1000 -g 1000 "$M/home/$USERNAME/.ssh"
  cat "$(getent passwd "$U" | cut -d: -f6)/.ssh/authorized_keys" > "$M/home/$USERNAME/.ssh/authorized_keys"
  chown 1000:1000 "$M/home/$USERNAME/.ssh/authorized_keys"; chmod 600 "$M/home/$USERNAME/.ssh/authorized_keys"
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' \
    > "$M/etc/ssh/sshd_config.d/10-hardening.conf"
  in_deb systemctl enable ssh.service NetworkManager.service systemd-timesyncd.service fstrim.timer
  install -m 755 "$WS/scripts/prodesk-reboot" "$M/usr/local/sbin/prodesk-reboot"
  # Debian's sudo keeps secure_path=/usr/sbin:/usr/bin:/sbin:/bin (no /usr/local): call prodesk-reboot through an
  # alias instead of widening secure_path.
  grep -q 'alias prodesk-reboot=' "$M/home/$USERNAME/.bashrc" 2>/dev/null \
    || echo "alias prodesk-reboot='sudo /usr/local/sbin/prodesk-reboot'" >> "$M/home/$USERNAME/.bashrc"
  chown 1000:1000 "$M/home/$USERNAME/.bashrc"
  # Debian 14's sudoers says the "%sudo ALL" rule may become optional (Bug#1136732) and asks to keep it here.
  printf '%s\n' '# multiboot-on-prodesk: keep the sudo group working (Debian Bug#1136732)' '%sudo ALL=(ALL:ALL) ALL' \
    > "$M/etc/sudoers.d/zz_group_sudo"
  chmod 440 "$M/etc/sudoers.d/zz_group_sudo"
  # Switching the OS must work unattended (e.g. over SSH): prodesk-reboot (root-owned copy only) without a password.
  # Named zz_p... so it is read after zz_group_sudo: for the same user and command the last matching rule wins.
  printf '%s\n' '# multiboot-on-prodesk: switch the OS unattended (e.g. over SSH)' \
    "$USERNAME ALL=(root) NOPASSWD: /usr/local/sbin/prodesk-reboot" > "$M/etc/sudoers.d/zz_prodesk-reboot"
  chmod 440 "$M/etc/sudoers.d/zz_prodesk-reboot"
  in_deb visudo -c
  # initramfs-tools compresses with zstd; a base installed before zstd was in BASE_PKGS fell back to gzip.
  in_deb dpkg -s zstd >/dev/null 2>&1 || in_deb apt-get -y install zstd
  in_deb update-initramfs -u -k all
  echo "config OK"
}

step_desktop() {
  mount_all
  in_deb apt-get update
  in_deb apt-get -y install "${DESKTOP_PKGS[@]}"
  in_deb systemctl set-default graphical.target
  in_deb loginctl enable-linger "$USERNAME" 2>/dev/null \
    || { mkdir -p "$M/var/lib/systemd/linger"; touch "$M/var/lib/systemd/linger/$USERNAME"; }
  install -d -o 1000 -g 1000 "$M/home/$USERNAME/.config" "$M/home/$USERNAME/.config/systemd" \
    "$M/home/$USERNAME/.config/systemd/user" "$M/home/$USERNAME/.config/systemd/user/default.target.wants"
  ln -sf /usr/lib/systemd/user/syncthing.service "$M/home/$USERNAME/.config/systemd/user/default.target.wants/syncthing.service"
  chown -h 1000:1000 "$M/home/$USERNAME/.config/systemd/user/default.target.wants/syncthing.service"
  in_deb dpkg -l | grep -E '^ii +(grub|shim|systemd-boot)' && { echo "a boot loader package got installed!"; exit 1; }
  echo "desktop OK"
}

case "$STEP" in
  lv) step_lv;; base) step_base;; config) step_config;; desktop) step_desktop;;
  mount) mount_all; echo "mounted at $M";; umount) umount_all; echo "unmounted";;
  *) sed -n '2,13p' "$0"; exit 1;;
esac
