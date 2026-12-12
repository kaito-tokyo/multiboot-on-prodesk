#!/usr/bin/env bash
# Boot the built ESP image in QEMU/KVM with this PC's real Secure Boot keys (run on the ProDesk's Ubuntu, no root;
# needs /dev/kvm access, ovmf, qemu-system-x86, python3-virt-firmware, gdisk, mtools, sbsigntool).
#   scripts/qemu-test-esp.sh            build VARS + test disk, open a QEMU window
#   HEADLESS=1 scripts/qemu-test-esp.sh  no window; drive it through the monitor socket $Q/mon.sock
#                                        (sendkey ..., screendump FILE.ppm, quit)
# Inputs: ~/multiboot-build/esp-out/esp.img (scripts/build-esp.sh), /sys/firmware/efi/efivars, /boot/efi/EFI/ubuntu.
# Test disk = GPT with the ESP image as partition 1, plus \EFI\ubuntu (copied from the running system) and
# \EFI\test\unsigned.efi (MokManager with its signature removed: GRUB must refuse it with "bad shim signature").
# \EFI\arch (Arch's signed UKIs) is copied too when it exists. MokList starts empty unless MOK="a.cer b.cer" names
# certificates to preload (e.g. MOK=mok/tpm/mok-tpm.cer). SAVED_ENTRY=<menu id> puts \EFI\debian\grubenv with
# saved_entry=<id> on the test disk (GRUB must make it the default and leave the file unchanged). The display is 3840x2160 like the real monitor.
# Never touches the real ESP or NVRAM.
#
# Ubuntu's OVMF (edk2 >= 2025.11-3ubuntu7) has a FirmwareSecvarUpdater that silently adds the Microsoft 2023 CAs to
# KEK/db on boot. The real db has only MS UEFI CA 2011, so FirmwareSecvarUpdaterVersion is preset to 1 to skip it,
# and --no-microsoft keeps virt-fw-vars from adding its own defaults. The script checks db/KEK after the run.
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
IMG=${IMG:-$HOME/multiboot-build/esp-out/esp.img}
Q=${Q:-$HOME/multiboot-build/qemu}
EV=/sys/firmware/efi/efivars
G=8be4df61-93ca-11d2-aa0d-00e098032b8c   # EFI_GLOBAL_VARIABLE (PK, KEK)
D=d719b2cb-3d3a-4596-a3bc-dad00e67656f   # EFI_IMAGE_SECURITY_DATABASE (db, dbx)
CODE=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
case "$Q" in /|"$HOME"|"$HOME"/|"$WS"|"$WS"/*|*/Syncthing|*/Syncthing/*) echo "refusing Q=$Q"; exit 1;; esac
[ -f "$IMG" ] || { echo "no $IMG: run scripts/build-esp.sh first"; exit 1; }
pgrep -f "qemu-system-x86_64.*$Q/" >/dev/null && { echo "a test VM is already running"; exit 1; }

rm -rf "$Q"; mkdir -p "$Q/certs" "$Q/shots"

# 1. VARS: real PK/KEK/db/dbx, Secure Boot on, updater disabled.
for v in "PK-$G --set-pk" "KEK-$G --add-kek" "db-$D --add-db" "dbx-$D --add-dbx"; do
  set -- $v; python3 -I "$WS/scripts/efivars-to-fwvars.py" "$EV/$1" "$2" "$Q/certs"
done > "$Q/fwvars.args"
cat > "$Q/secvar-skip.json" <<'EOF'
{"version": 2, "variables": [{"name": "FirmwareSecvarUpdaterVersion",
  "guid": "a2f5da32-9e4c-4f6b-b3a1-7c8d5e6f0a1b", "attr": 7, "data": "01000000"}]}
EOF
xargs virt-fw-vars -i /usr/share/OVMF/OVMF_VARS_4M.fd --no-microsoft --sb --set-json "$Q/secvar-skip.json" \
  -o "$Q/VARS.fd" < "$Q/fwvars.args" >/dev/null 2>&1
dbsum() { virt-fw-vars -i "$1" --output-json /dev/stdout 2>/dev/null | python3 -I -c '
import json, sys, hashlib
for v in json.load(sys.stdin)["variables"]:
    if v["name"] in ("PK", "KEK", "db"): print(v["name"], hashlib.sha256(bytes.fromhex(v["data"])).hexdigest())'; }
for n in PK KEK db; do  # must equal the real variables byte for byte (dbx is the same hashes, regrouped)
  f=$EV/$n-$([ $n = db ] && echo $D || echo $G)
  [ "$(dbsum "$Q/VARS.fd" | awk -v n=$n '$1==n{print $2}')" = "$(tail -c +5 "$f" | sha256sum | cut -d' ' -f1)" ] \
    || { echo "VARS $n differs from the real $n"; exit 1; }
done
dbsum "$Q/VARS.fd" > "$Q/keys.before"
for c in ${MOK:-}; do  # preload MokList (shim's GUID as owner)
  virt-fw-vars --inplace "$Q/VARS.fd" --add-mok 605dab50-e046-4300-abb6-3dd810dd8b23 "$WS/$c" >/dev/null 2>&1
  echo "  MokList += $(openssl x509 -inform DER -in "$WS/$c" -noout -subject)"
done

# 2. Test disk.
cp --sparse=always "$IMG" "$Q/esp-test.img"
mmd -i "$Q/esp-test.img" ::/EFI/ubuntu ::/EFI/test
mcopy -i "$Q/esp-test.img" /boot/efi/EFI/ubuntu/* ::/EFI/ubuntu/
if [ -d /boot/efi/EFI/arch ]; then mmd -i "$Q/esp-test.img" ::/EFI/arch; mcopy -i "$Q/esp-test.img" /boot/efi/EFI/arch/*.efi ::/EFI/arch/; fi
mcopy -i "$IMG" ::/EFI/BOOT/mmx64.efi "$Q/unsigned.efi"
sbattach --remove "$Q/unsigned.efi" 2>/dev/null
mcopy -i "$Q/esp-test.img" "$Q/unsigned.efi" ::/EFI/test/
if [ -n "${SAVED_ENTRY:-}" ]; then  # \EFI\debian\grubenv, written like scripts/prodesk-reboot does
  b=$(printf '# GRUB Environment Block\nsaved_entry=%s\n' "$SAVED_ENTRY"; echo x); b=${b%x}
  { printf '%s' "$b"; head -c $((1024 - ${#b})) /dev/zero | tr '\0' '#'; } > "$Q/grubenv"
  mcopy -i "$Q/esp-test.img" "$Q/grubenv" ::/EFI/debian/grubenv
  echo "  grubenv: saved_entry=$SAVED_ENTRY"
fi
truncate -s $((1026 * 1024 * 1024)) "$Q/disk.img"
sgdisk -n1:2048:+1G -t1:ef00 -c1:ESP "$Q/disk.img" >/dev/null
dd if="$Q/esp-test.img" of="$Q/disk.img" bs=1M seek=1 conv=notrunc,sparse status=none
rm "$Q/esp-test.img"

# 3. Boot.
DISP=(-display gtk); [ "${HEADLESS:-0}" = 1 ] && DISP=(-display none)
echo "VM: $Q (monitor $Q/mon.sock). Checks: menu; c -> 'chainloader /EFI/test/unsigned.efi' fails;"
echo "    Ubuntu entry -> Ubuntu GRUB prompt; MokManager -> Enroll key from disk -> mok/ -> fingerprint C1 36 D1 ... A2 60."
qemu-system-x86_64 -enable-kvm -machine q35,smm=on -cpu host -m 4096 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file="$CODE" \
  -drive if=pflash,format=raw,unit=1,file="$Q/VARS.fd" \
  -drive file="$Q/disk.img",format=raw,if=none,id=d0 -device nvme,drive=d0,serial=sandisk \
  -vga none -device VGA,xres=3840,yres=2160,vgamem_mb=64 "${DISP[@]}" -monitor unix:"$Q/mon.sock",server,nowait -serial file:"$Q/serial.log" -net none

# 4. After the VM exits: firmware keys must be unchanged; show MokList.
dbsum "$Q/VARS.fd" | diff "$Q/keys.before" - && echo "PK/KEK/db unchanged" || echo "WARNING: PK/KEK/db changed during the run"
if [ -n "${SAVED_ENTRY:-}" ]; then  # GRUB must not have written it
  mcopy -i "$Q/disk.img@@1M" ::/EFI/debian/grubenv - | cmp - "$Q/grubenv" && echo "grubenv unchanged after the run"
fi
mkdir -p "$Q/after"; (cd "$Q/after" && virt-fw-vars -i "$Q/VARS.fd" --extract-certs >/dev/null 2>&1)
for f in "$Q"/after/MokList-*.pem; do [ -e "$f" ] && openssl x509 -in "$f" -noout -subject -fingerprint -sha1; done
true
