#!/usr/bin/env bash
# One-off (2026-11-22): replace the retired software MOK certificate on the mounted ESP with the
# YubiKey one, and install the matching README and manifest from the workspace.
#   sudo bash scripts/update-esp-mok.sh
# Touches only \mok\multiboot-mok.cer (removed), \mok\multiboot-mok-yubikey.cer (added),
# \multiboot\README.txt and \multiboot\manifest.sha256. \EFI and \loader are not touched.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
ESP=/boot/efi
NEW_CER=$WS/mok/yubikey/yubikey-mok.cer
NEW_SHA1=C1:36:D1:84:D6:75:4F:0F:7A:DB:6E:1D:28:9D:B2:41:84:6A:A2:60
OLD_SHA256=9dbe5d40bd99bc903eaef3595e92320a4c4ceea10456aa0139b523ec8c6dbadc   # = mok/MOK.cer

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
mountpoint -q "$ESP" && [ "$(findmnt -no LABEL "$ESP")" = ESP ] || { echo "$ESP is not the SanDisk ESP"; exit 1; }

check() {  # verify the ESP against a manifest (the manifest file itself is not listed in it)
  (cd "$ESP" && tr -d '\r' < "$1" | sha256sum -c --quiet -)
}

echo "== before: ESP matches its current manifest"
check "$ESP/multiboot/manifest.sha256"
echo "$OLD_SHA256  $ESP/mok/multiboot-mok.cer" | sha256sum -c --quiet -

echo "== sources"
[ "$(openssl x509 -inform DER -in "$NEW_CER" -noout -fingerprint -sha1 | cut -d= -f2)" = "$NEW_SHA1" ] \
  || { echo "unexpected certificate $NEW_CER"; exit 1; }
grep -q 'multiboot-mok-yubikey.cer' "$WS/esp/manifest.sha256"

echo "== apply"
cp "$NEW_CER" "$ESP/mok/multiboot-mok-yubikey.cer"
rm "$ESP/mok/multiboot-mok.cer"
tr -d '\r' < "$WS/esp/README.txt"     > "$ESP/multiboot/README.txt"
tr -d '\r' < "$WS/esp/manifest.sha256" > "$ESP/multiboot/manifest.sha256"
sync

echo "== after"
check "$ESP/multiboot/manifest.sha256"
ls -l "$ESP/mok"
df -h "$ESP" | tail -1
echo "OK"
