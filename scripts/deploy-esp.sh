#!/usr/bin/env bash
# Apply a new build of the ESP (scripts/build-esp.sh) to the mounted SanDisk ESP: only the files whose hash changed.
#   bash scripts/build-esp.sh                 (as the normal user, first)
#   sudo bash scripts/deploy-esp.sh [TREE]    TREE defaults to ~$SUDO_USER/multiboot-build/esp-out/tree
#
# The installed manifest must match the local baseline, which is updated after deployment.
# Old versions go to the local build directory under logs/esp-deploy-<time>/before/.
# Files outside the manifest (\EFI\ubuntu, \EFI\<distro>, ...) are never touched. \EFI\BOOT is written last.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
ESP=${ESP_DIR:-/boot/efi}
U=${SUDO_USER:?run with sudo from your user}
UH=$(getent passwd "$U" | cut -d: -f6)
TREE=${1:-$UH/multiboot-build/esp-out/tree}
CUR=${MULTIBOOT_MANIFEST:-$UH/multiboot-build/deployed-esp.sha256}
BASELINE=$CUR
[ -f "$BASELINE" ] || BASELINE=$WS/esp/manifest.sha256
NEW=$TREE/multiboot/manifest.sha256
INSTALLED=$ESP/multiboot/manifest.sha256

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
mountpoint -q "$ESP" && [ "$(findmnt -no LABEL "$ESP")" = ESP ] || { echo "$ESP is not the SanDisk ESP"; exit 1; }
check() { (cd "$1" && tr -d '\r' < "$2" | sha256sum -c --quiet -); }  # dir, manifest

save_local_manifest() {
  sudo -u "$U" bash -euc '
    mkdir -p -- "$(dirname -- "$1")"
    tmp=$(mktemp -- "$1.tmp.XXXXXX")
    trap '\''rm -f -- "$tmp"'\'' EXIT
    cat > "$tmp"
    mv -fT -- "$tmp" "$1"
  ' bash "$CUR" < "$NEW"
  echo "  $CUR updated"
}

echo "== source: $TREE matches its manifest, nothing extra"
check "$TREE" "$NEW"
diff <(cd "$TREE" && find . -type f ! -path ./multiboot/manifest.sha256 | LC_ALL=C sort) <(awk '{print $2}' "$NEW")

if cmp -s "$INSTALLED" "$NEW"; then
  check "$ESP" "$NEW"
  if ! cmp -s "$CUR" "$NEW"; then save_local_manifest; fi
  echo "nothing to do on the ESP: it already matches the build"
  exit 0
fi

echo "== before: ESP matches $BASELINE"
cmp "$INSTALLED" "$BASELINE"
check "$ESP" "$BASELINE"

# path -> hash for both manifests; changed/added = in NEW with another hash; removed = only in CUR
mapfile -t PUT < <(LC_ALL=C comm -13 <(LC_ALL=C sort "$BASELINE") <(LC_ALL=C sort "$NEW") | awk '{print $2}')
mapfile -t DEL < <(LC_ALL=C comm -23 <(awk '{print $2}' "$BASELINE" | LC_ALL=C sort) <(awk '{print $2}' "$NEW" | LC_ALL=C sort))
[ ${#PUT[@]} -gt 0 ] || [ ${#DEL[@]} -gt 0 ] || { echo "nothing to do: the ESP already matches the build"; exit 0; }
echo "== changes"
for f in "${PUT[@]}"; do [ -e "$ESP/$f" ] && echo "  update $f" || echo "  add    $f"; done
for f in "${DEL[@]}"; do echo "  remove $f"; done

echo "== save the old versions"
LOG_DIR=${MULTIBOOT_LOG_DIR:-$UH/multiboot-build/logs}
sudo -u "$U" mkdir -p "$LOG_DIR" "$(dirname "$CUR")"
SAVE=$(mktemp -d "$LOG_DIR/esp-deploy-$(date +%Y%m%d-%H%M%S)-XXXXXX")
mkdir -p "$SAVE/before"
cp "$BASELINE" "$SAVE/manifest-before.sha256"; cp "$NEW" "$SAVE/manifest-after.sha256"
for f in "${PUT[@]}" "${DEL[@]}"; do
  [ -e "$ESP/$f" ] && install -D -m 644 "$ESP/$f" "$SAVE/before/$f"
done
chown -R "$U": "$SAVE"; echo "  $SAVE"

echo "== apply"
ordered=$(printf '%s\n' "${PUT[@]}" | grep -v '^\./EFI/BOOT/' || true; printf '%s\n' "${PUT[@]}" | grep '^\./EFI/BOOT/' || true)
while IFS= read -r f; do
  [ -n "$f" ] || continue
  mkdir -p "$(dirname "$ESP/$f")"
  cp "$TREE/$f" "$ESP/$f.new"; sync; mv "$ESP/$f.new" "$ESP/$f"
done <<< "$ordered"
for f in "${DEL[@]}"; do rm "$ESP/$f"; rmdir "$(dirname "$ESP/$f")" 2>/dev/null || true; done
cp "$NEW" "$INSTALLED"
sync

echo "== after"
check "$ESP" "$INSTALLED"
save_local_manifest
df -h "$ESP" | tail -1
echo "OK"
