#!/usr/bin/env bash
# Fetch the Debian packages the ESP is built from into inputs/ (the master copy), and verify them.
#   scripts/fetch-inputs.sh            download (if needed) and verify
#   scripts/fetch-inputs.sh --offline  verify what is already in inputs/, no network
# Runs as a normal user on Linux. Needs: curl gpgv xz sha256sum, debian-archive-keyring.
#
# Chain of trust (same as LOG.md steps 2 and 7):
#   Debian archive key (debian-archive-keyring) --gpgv--> dists/trixie/InRelease
#   --SHA256--> main/binary-amd64/Packages.xz --SHA256--> each .deb
# InRelease and Packages.xz are kept next to the .debs so the chain can be re-checked offline.
# inputs/debian/SHA256SUMS pins the .debs: a later run fails if the archive serves different bytes.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
IN=$WS/inputs/debian
MIRROR=${MIRROR:-https://deb.debian.org/debian}
SUITE=trixie
KEYRING=/usr/share/keyrings/debian-archive-keyring.gpg
PKGS=(   # package=version
  shim-signed=1.51~1+deb13u1+16.1-2~deb13u1
  shim-helpers-amd64-signed=1+16.1+2~deb13u1
  grub-efi-amd64-signed=1+2.12+9+deb13u4
  systemd-boot-efi-amd64-signed=257.13-1~deb13u1
)
MS_CER=$WS/inputs/microsoft/microsoft-uefi-ca-2023.cer
MS_SHA1=B5:EE:B4:A6:70:60:48:07:3F:0E:D2:96:E7:F5:80:A7:90:B5:9E:AA   # LOG.md step 3

OFFLINE=0; [ "${1:-}" = --offline ] && OFFLINE=1
mkdir -p "$IN/dists/$SUITE" "$IN/pool"
get() { curl -fsS --retry 3 -o "$2.part" "$1" && mv "$2.part" "$2"; }

# 1. InRelease, signed by the Debian archive keys.
if [ $OFFLINE = 0 ]; then get "$MIRROR/dists/$SUITE/InRelease" "$IN/dists/$SUITE/InRelease"; fi
gpgv --keyring "$KEYRING" "$IN/dists/$SUITE/InRelease" 2>&1 | grep -E 'Good signature|using' | sed 's/^/  /'
echo "  InRelease $(grep -m1 '^Date:' "$IN/dists/$SUITE/InRelease")"

# 2. Packages.xz, hash from the verified InRelease.
want=$(awk '/^SHA256:/{s=1;next} /^[A-Za-z]/{s=0} s && $3=="main/binary-amd64/Packages.xz"{print $1}' \
  "$IN/dists/$SUITE/InRelease")
[ -n "$want" ] || { echo "Packages.xz not listed in InRelease"; exit 1; }
if [ $OFFLINE = 0 ]; then
  get "$MIRROR/dists/$SUITE/main/binary-amd64/Packages.xz" "$IN/dists/$SUITE/Packages.xz"
fi
echo "$want  $IN/dists/$SUITE/Packages.xz" | sha256sum -c --quiet -
echo "  Packages.xz OK ($want)"

# 3. Each .deb, hash from the verified Packages.
for pv in "${PKGS[@]}"; do
  p=${pv%%=*}; v=${pv#*=}
  read -r file sha < <(xz -dc "$IN/dists/$SUITE/Packages.xz" | awk -v p="$p" -v v="$v" '
    BEGIN{RS=""; FS="\n"}
    { pk=""; ver=""; fn=""; sh=""
      for (i=1;i<=NF;i++) { split($i,a,": ")
        if (a[1]=="Package") pk=a[2]; else if (a[1]=="Version") ver=a[2]
        else if (a[1]=="Filename") fn=a[2]; else if (a[1]=="SHA256") sh=a[2] }
      if (pk==p && ver==v) { print fn, sh; exit } }')
  [ -n "${file:-}" ] || { echo "$p $v not in $SUITE Packages (moved to snapshot.debian.org?)"; exit 1; }
  deb=$IN/pool/$(basename "$file")
  if [ $OFFLINE = 0 ] && [ ! -f "$deb" ]; then get "$MIRROR/$file" "$deb"; fi
  echo "$sha  $deb" | sha256sum -c --quiet -
  echo "  $p $v OK"
done

# 4. Pin the .deb hashes (created on the first run, compared afterwards).
sums=$(cd "$IN/pool" && sha256sum -- *.deb)
if [ -f "$IN/SHA256SUMS" ]; then
  diff <(echo "$sums") "$IN/SHA256SUMS" >/dev/null || { echo "inputs differ from SHA256SUMS"; exit 1; }
  echo "  SHA256SUMS unchanged"
else
  echo "$sums" > "$IN/SHA256SUMS"; echo "  SHA256SUMS created"
fi

# 5. Microsoft UEFI CA 2023 (not fetched here; source: LOG.md step 3).
[ "$(openssl x509 -inform DER -in "$MS_CER" -noout -fingerprint -sha1 | cut -d= -f2)" = "$MS_SHA1" ]
echo "  microsoft-uefi-ca-2023.cer OK"
echo "inputs OK"
