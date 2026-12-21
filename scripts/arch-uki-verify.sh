#!/usr/bin/env bash
# Add the release verification UKI to a running Arch (2026-12-15; new installs get it from arch-install.sh uki).
#   sudo bash scripts/arch-uki-verify.sh
# Writes /etc/kernel/cmdline-verify (= /etc/kernel/cmdline + obr.autologin=1), adds the "verify" preset to
# /etc/mkinitcpio.d/linux.preset, and builds it: the uki-sign post hook signs it with the TPM MOK key into
# \EFI\arch\arch-linux-verify.efi, the target of Master GRUB's arch-verify entry. Kernel updates rebuild it like the
# other two. The old preset goes to linux.preset.bak-<time>.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
P=/etc/mkinitcpio.d/linux.preset
[ -f /etc/kernel/cmdline ] && [ -x /etc/initcpio/post/uki-sign ] || { echo "not the multiboot Arch (no /etc/kernel/cmdline or uki-sign hook)"; exit 1; }
grep -qx "PRESETS=('default')" "$P" || grep -q "verify_uki=" "$P" || { echo "unexpected $P:"; cat "$P"; exit 1; }

echo "$(cat /etc/kernel/cmdline) obr.autologin=1" > /etc/kernel/cmdline-verify
if ! grep -q "verify_uki=" "$P"; then
  cp -p "$P" "$P.bak-$(date +%Y%m%d-%H%M%S)"
  sed -i "s/^PRESETS=('default')\$/PRESETS=('default' 'verify')/" "$P"
  cat >> "$P" <<'EOT'
# Release verification boot of obs-backgroundremoval (Master GRUB arch-verify): /etc/kernel/cmdline-verify.
verify_uki="/var/lib/uki-staging/arch-linux-verify.efi"
verify_options="--cmdline /etc/kernel/cmdline-verify"
EOT
fi
cat "$P"
mkinitcpio -p linux                       # builds default and verify; the post hook signs both
ls -l /efi/EFI/arch/
sbverify --cert /etc/kernel/secureboot/mok-tpm.crt /efi/EFI/arch/arch-linux-verify.efi
objdump -s -j .cmdline /efi/EFI/arch/arch-linux-verify.efi | tail -n +5
echo "arch-uki-verify OK"
