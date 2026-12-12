#!/usr/bin/env bash
# Fetch and verify the Arch Linux bootstrap tarball (Linux, no root). HANDOFF-arch.md section 4-2.
#   scripts/arch-fetch-bootstrap.sh            download (if needed) and verify
#   scripts/arch-fetch-bootstrap.sh --offline  verify what is already there
# Tarball (~150 MB) -> ~/multiboot-build/arch/ (outside Syncthing). Recorded in the workspace: inputs/arch/
#   (the .sig, the release key, SHA256SUMS pinning the tarball).
#
# Chain of trust: release key fetched by WKD from archlinux.org, its full fingerprint pinned below
# (the download page shows the short id 0x54449A5C; the full fingerprint is Pierre Schmitz's release key,
# cross-check it on https://archlinux.org/people/developers/ or the download page) --gpgv--> tarball.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
V=${V:-2026.11.01}
F=archlinux-bootstrap-$V-x86_64.tar.zst
MIRROR=${MIRROR:-https://geo.mirror.pkgbuild.com/iso}
SIGURL=https://archlinux.org/iso/$V/$F.sig        # signature always from archlinux.org itself
RELEASE_FPR=3E80CA1A8B89F69CBA57D98A76A5EF9054449A5C
RELEASE_UID=pierre@archlinux.org
WORK=${WORK:-$HOME/multiboot-build/arch}
IN=$WS/inputs/arch
case "$WORK" in /|"$HOME"|"$HOME"/|"$WS"|"$WS"/*|*/Syncthing|*/Syncthing/*) echo "refusing WORK=$WORK"; exit 1;; esac

OFFLINE=0; [ "${1:-}" = --offline ] && OFFLINE=1
mkdir -p "$WORK" "$IN"
get() { curl -fsS --retry 3 -o "$2.part" "$1" && mv "$2.part" "$2"; }

# 1. Release key (WKD), checked against the pinned fingerprint.
if [ $OFFLINE = 0 ] && [ ! -f "$IN/release-key.asc" ]; then
  G=$(mktemp -d); trap 'rm -rf "$G"' EXIT
  GNUPGHOME=$G gpg -q --auto-key-locate clear,nodefault,wkd --locate-external-keys "$RELEASE_UID" >/dev/null
  GNUPGHOME=$G gpg -q --export --armor "$RELEASE_FPR" > "$IN/release-key.asc"
fi
fpr=$(gpg --show-keys --with-colons "$IN/release-key.asc" | awk -F: '/^fpr/{print $10; exit}')
[ "$fpr" = "$RELEASE_FPR" ] || { echo "release key fingerprint $fpr != $RELEASE_FPR"; exit 1; }
echo "  release key $fpr ($(gpg --show-keys --with-colons "$IN/release-key.asc" | awk -F: '/^uid/{print $10; exit}'))"

# 2. Tarball and signature.
if [ $OFFLINE = 0 ]; then
  [ -f "$WORK/$F" ] || get "$MIRROR/$V/$F" "$WORK/$F"
  [ -f "$IN/$F.sig" ] || get "$SIGURL" "$IN/$F.sig"
fi
K=$(mktemp); gpg --dearmor < "$IN/release-key.asc" > "$K"
gpgv --keyring "$K" "$IN/$F.sig" "$WORK/$F" 2>&1 | grep -E 'Good signature|using' | sed 's/^/  /'
gpgv --keyring "$K" "$IN/$F.sig" "$WORK/$F" 2>/dev/null; rm -f "$K"

# 3. Pin the tarball hash.
sum=$(cd "$WORK" && sha256sum "$F")
if [ -f "$IN/SHA256SUMS" ] && grep -q " $F\$" "$IN/SHA256SUMS"; then
  grep -qxF "$sum" "$IN/SHA256SUMS" || { echo "$F differs from inputs/arch/SHA256SUMS"; exit 1; }
  echo "  SHA256SUMS unchanged"
else
  echo "$sum" >> "$IN/SHA256SUMS"; echo "  SHA256SUMS: added $F"
fi
echo "  $sum"
echo "bootstrap OK: $WORK/$F"
