#!/usr/bin/env bash
# Apply a new build of the ESP (scripts/build-esp.sh) to the mounted SanDisk ESP: only the files whose hash changed.
#   bash scripts/build-esp.sh                 (as the normal user, first)
#   sudo bash scripts/deploy-esp.sh [TREE]    TREE defaults to ~$SUDO_USER/multiboot-build/esp-out/tree
#
# The workspace's esp/manifest.sha256 always describes what is on the ESP:
#   before: ESP == \multiboot\manifest.sha256 == esp/manifest.sha256
#   after:  ESP == TREE's manifest, which is then copied to \multiboot\manifest.sha256 and esp/manifest.sha256
# Old versions of the changed or removed files go to logs/esp-deploy-<time>/before/ (with the old manifest).
# Files outside the manifest (\EFI\ubuntu, \EFI\<distro>, ...) are never touched. \EFI\BOOT is written last.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
ESP=/boot/efi
U=${SUDO_USER:?run with sudo from your user}
UH=$(getent passwd "$U" | cut -d: -f6)
TREE=${1:-$UH/multiboot-build/esp-out/tree}
CUR=$WS/esp/manifest.sha256
NEW=$TREE/multiboot/manifest.sha256

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
mountpoint -q "$ESP" && [ "$(findmnt -no LABEL "$ESP")" = ESP ] || { echo "$ESP is not the SanDisk ESP"; exit 1; }
check() { (cd "$1" && tr -d '\r' < "$2" | sha256sum -c --quiet -); }  # dir, manifest

echo "== before: ESP matches esp/manifest.sha256"
cmp "$ESP/multiboot/manifest.sha256" "$CUR"
check "$ESP" "$CUR"

echo "== source: $TREE matches its manifest, nothing extra"
check "$TREE" "$NEW"
diff <(cd "$TREE" && find . -type f ! -path ./multiboot/manifest.sha256 | LC_ALL=C sort) <(awk '{print $2}' "$NEW")

# path -> hash for both manifests; changed/added = in NEW with another hash; removed = only in CUR
mapfile -t PUT < <(LC_ALL=C comm -13 <(LC_ALL=C sort "$CUR") <(LC_ALL=C sort "$NEW") | awk '{print $2}')
mapfile -t DEL < <(LC_ALL=C comm -23 <(awk '{print $2}' "$CUR" | LC_ALL=C sort) <(awk '{print $2}' "$NEW" | LC_ALL=C sort))
[ ${#PUT[@]} -gt 0 ] || [ ${#DEL[@]} -gt 0 ] || { echo "nothing to do: the ESP already matches the build"; exit 0; }
echo "== changes"
for f in "${PUT[@]}"; do [ -e "$ESP/$f" ] && echo "  update $f" || echo "  add    $f"; done
for f in "${DEL[@]}"; do echo "  remove $f"; done

echo "== save the old versions -> workspace"
SAVE=$WS/logs/esp-deploy-$(date +%Y%m%d-%H%M%S)
mkdir -p "$SAVE/before"
cp "$CUR" "$SAVE/manifest-before.sha256"; cp "$NEW" "$SAVE/manifest-after.sha256"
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
cp "$NEW" "$ESP/multiboot/manifest.sha256"
sync

echo "== after"
check "$ESP" "$ESP/multiboot/manifest.sha256"
cp "$NEW" "$CUR"; chown "$U": "$CUR"
echo "  esp/manifest.sha256 updated"
df -h "$ESP" | tail -1
echo "OK"
