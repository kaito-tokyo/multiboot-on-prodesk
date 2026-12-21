# Multiboot on HP ProDesk 400 G4 DM — work log

**Naming (2026-11-22, user):** the GRUB on the SanDisk ESP (`\EFI\BOOT\grubx64.efi`, Debian's signed binary, menu
`\EFI\debian\grub.cfg`) is called **Master GRUB**, because a real Debian will be installed too. Older entries below
say "Debian GRUB" for it.

## Goal

External SanDisk Extreme SSD (1 TB, USB) holding Ubuntu (primary), Debian and Arch for
OBS plugin development, booted with **Secure Boot ON** on a PC whose firmware cannot get
the 2023 Microsoft certificates.

## Machine facts (2026-11-21)

| Item | Value |
|---|---|
| PC | HP ProDesk 400 G4 DM (Japan), Core i3-8100T, 16 GB RAM |
| BIOS | Q23 Ver. 02.31.00 (2025-07-08) — F9 boot menu, F10 setup, Esc startup menu |
| Disk 0 | SK hynix BC501 256 GB NVMe — Windows 11 Pro, BitLocker ON (recovery key saved by user) |
| Disk 1 | SanDisk Extreme SSD 931.5 GB, USB — multiboot target |
| Disk 2 | KIOXIA TransMemory 58 GB — Ventoy 1.1.18 + Ubuntu 26.04.1 desktop ISO |

### Secure Boot certificates

- `db` and `dbDefault` contain **only** `Microsoft Corporation UEFI CA 2011` (no `Windows UEFI CA 2023`, no `Microsoft UEFI CA 2023`).
- Windows event log (TPM-WMI): event **1802** for Windows UEFI CA 2023, 3P UEFI CA 2023, Option ROM CA 2023 and KEK 2023 —
  "blocked because of a known issue in the device firmware" (registry reason `Firmware_KI_7`).
  Before the BIOS update (02.08.00) the bucket was "Temporarily Paused".
- An HP support agent (HP Community, 2026-09-22) said further firmware work for ProDesk G4 may not be feasible → no fix expected.
- Consequence: the first-stage loader must be a shim signed by **MS UEFI CA 2011**. Newer shims signed only by
  MS UEFI CA 2023 are made bootable by enrolling that CA into **MOK** and chainloading them.
- Ubuntu 26.04.1 desktop ISO: `EFI/boot/bootx64.efi` is signed by `Microsoft Corporation UEFI CA 2011`
  (checked 2026-11-21 by string search of the signature; the installer should boot with the current db).

## Design (2026-11-21, systemd-boot; superseded by the Master GRUB chain, steps 23–29)

```
firmware db (MS UEFI CA 2011)
 └ \EFI\BOOT\BOOTX64.EFI   Debian 13 shim 16.1 (MS UEFI CA 2011 signature)
    └ \EFI\BOOT\grubx64.efi  systemd-boot 257.13 (Debian Secure Boot CA; trusted via shim's Debian key, no MOK needed)
       └ \loader\entries\*.conf  "efi" key → \EFI\<distro>\shimx64.efi (MS 2011 now, MS 2023 later via MOK)
```

- systemd-boot reads only its own ESP (`auto-entries no`), so the internal Windows is not reachable through shim
  at all → no BitLocker PCR7 trap. Boot Windows from the firmware (Windows Boot Manager stays first; HP resets it anyway).
- `\EFI\BOOT` and `\loader` belong to this boot chain. Pristine copy on the ESP: `\multiboot\backup-EFI-BOOT\`.
- Replaced rEFInd because its `.sbat` section is not page-aligned and Debian shim 16.1 stops on the HP firmware
  (`dxe_update_mem_attrs ... addr is not page aligned`). Details: `HANDOFF-systemd-boot.md`.

### Rules (also in the ESP README)

- Never install the `systemd-boot` package and never run `bootctl install` in any distro (overwrites `\EFI\BOOT\BOOTX64.EFI`).
- Installers must not write the removable path `\EFI\BOOT`.
- With `\loader\entries` present, kernel-install setups may copy kernels to the 1 GiB ESP — check free space after each install.
- Arch: sign loader and kernels with the MOK key; any file name is fine.
- Adding a distro = adding `\loader\entries\<name>.conf` (`title`, `sort-key`, `efi /EFI/<distro>/shimx64.efi`).

### Disk layout (SanDisk)

| # | Size | Type | Content |
|---|---|---|---|
| 1 | 1 GiB (offset 1 MiB) | EFI System | FAT32 "ESP", image `esp.img` |
| 2 | 64 GiB (LBA 2099200–136316927) | Microsoft basic data | NTFS "MAINT" (exFAT until 2026-11-22) — ISOs for GRUB loopback, file exchange (UEFI work goes on the ESP) |
| 3 | rest (866.5 GiB, LBA 136316928–1953521663) | Linux LVM | PV + VG `vg_multiboot` (empty, 4 MiB extents); LVs created per install |

Changed on 2026-11-21 ~12:15 JST (step 12); before that partition 2 was the whole rest as LVM.

## What was done (2026-11-21)

1. **Debian netinst 13.7.0** (`debian-13.7.0-amd64-netinst.iso`, sha256 `a7ef94ac…e355`, matches Debian SHA256SUMS).
   Its `EFI/boot/bootx64.efi` (sha256 `e103c5d0…397b`) has a primary Authenticode signature
   `Microsoft Windows UEFI Driver Publisher` ← `Microsoft Corporation UEFI CA 2011` (checked with osslsigncode).
2. Same file = `shimx64.efi.signed` in `shim-signed 1.51~1+deb13u1+16.1-2~deb13u1`.
   MokManager taken from `shim-helpers-amd64-signed 1+16.1+2~deb13u1` (`mmx64.efi.signed`, sha256 `30ea1313…30ae`).
   Both .deb hashes match `Packages.xz`, whose hash matches the `trixie/InRelease` verified with gpgv
   (Debian archive keys from Ubuntu's `debian-archive-keyring`).
3. **Microsoft UEFI CA 2023** certificate: downloaded from `go.microsoft.com/fwlink/?linkid=2239872` and from
   `microsoft/secureboot_objects` on GitHub — identical (SHA1 `B5:EE:B4:A6:70:60:48:07:3F:0E:D2:96:E7:F5:80:A7:90:B5:9E:AA`).
4. **MOK key** generated (RSA 2048, CN `ProDesk multiboot MOK`, SHA1 `38:D8:53:61:72:D4:13:34:D4:6A:06:7C:E7:31:83:1F:9B:C6:A5:1B`).
   - Working copy of the private key: WSL Ubuntu `~/.secureboot/multiboot-mok/MOK.key`.
   - Synced copy: `mok/MOK.key.gpg` (not kept in the public repository; symmetric GnuPG, AES256, created 10:31; passphrase known only to the user).
     Public certificate: `mok/MOK.crt` (PEM) and `mok/MOK.cer` (DER, the one enrolled in MokManager).
   - Restore on another machine: `gpg --decrypt --output MOK.key mok/MOK.key.gpg` then `chmod 600 MOK.key`.
   - Needed later to sign Arch's boot loader/kernels.
5. First design used **rEFInd 0.14.2** (MOK-signed). Tested OK in Hyper-V, written to the SanDisk at 10:23
   (`logs/write-esp-20261121-102255.log`, image `5e4416fd…2413`), but **stopped on the real HP** at ~10:45
   (`logs/screens/hw-01-dxe-update-mem-attrs.jpg`). See `HANDOFF-systemd-boot.md`.
6. Hyper-V **cannot pass the USB SanDisk through** to a VM (`Msvm_DiskDrive` list is empty).
   → Linux installs must be done on real hardware from the KIOXIA (Ventoy). (The scripts of that attempt are not kept.)

### Switch to systemd-boot (2026-11-21, after the handoff)

7. `systemd-boot-efi-amd64-signed 257.13-1~deb13u1` (only in `trixie`; not in trixie-updates/-security).
   - InRelease of trixie, trixie-updates, trixie-security verified with gpgv; Packages.xz hashes match.
   - .deb sha256 `8ecdb0b4af26105ff8c38986c3c8a261133d60ca342ff75351c1be9d1abf74cc` (matches Packages).
   - `usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed` sha256 `762e8f8ab92bd9336a54ebe0f52ca28585e12eb31dd3137953526dbc770b5582`.
   - Signer: `Debian Secure Boot Signer 2024 - 20425036 - systemd-boot` ← `Debian Secure Boot CA` (sbverify, osslsigncode).
   - PE: SectionAlignment 0x1000, all 7 sections (.text .rodata .data .sbat .sdmagic .osrel .reloc) on 4 KiB boundaries,
     DllCharacteristics 0x160 (NX_COMPAT). `.sbat` present (`systemd-boot.debian,1,...,257.13-1~deb13u1`).
8. `scripts/build-esp.sh` rewritten: verifies the .deb hash, signer and section alignment, copies systemd-boot to
   `\EFI\BOOT\grubx64.efi` (no re-signing), adds `\loader\loader.conf` and `\loader\entries\mokmanager.conf`
   (sources in `esp/loader/`). rEFInd and sbsign removed from the build.
   New image sha256 **`9b975fe06236094689db5afae1333eeadcb90653983de16c45354a406a631f5d`** (manifest: `esp/manifest.sha256`).
9. **Hyper-V regression test** (fresh VM `esptest2`, Gen2, Secure Boot ON, MS UEFI CA template, empty MOK):
   1. First boot goes straight to the systemd-boot menu, no MokManager (`sd-01`). ✔
   2. "MokManager" entry starts MokManager from systemd-boot (`sd-03`); enrolled `microsoft-uefi-ca-2023.cer` and
      `multiboot-mok.cer` (`sd-08`, `sd-09`, `sd-11`); menu normal after reboot (`sd-13`). ✔
      Proof that MokList persisted: an EFI signed **only** with the MOK key (unsigned rEFInd + sbsign, test disk only)
      started from a systemd-boot entry under Secure Boot (`sd-14`, `sd-15`). This also confirms that systemd-boot
      verifies through shim, so MOK-signed Arch loaders should work. ✔
   3. Sample `\EFI\debian\shimx64.efi` (test disk only) chainloads to Debian GRUB (`sd-06`). ✔
   - Note: MokManager's own "Press any key" timeout is 10 s; if it expires, boot continues to the default entry.
   - Hyper-V never reproduced the alignment stop, so the real HP is the only test for that.

10. systemd-boot image written to the SanDisk at 11:07 (`logs/write-esp-20261121-110658.log`, readback `9b975fe0…1f5d`).
11. **On-disk format check** (11:27): `scripts/dump-disk-meta.ps1` (elevated, read-only) dumped LBA 0–33, the last
    33 LBAs and partition 1; `scripts/verify-disk.sh` checked them in WSL → **PASS** (`logs/verify-disk-20261121.txt`):
    - 512-byte logical sectors (physical 4096). Protective MBR: one 0xEE entry from LBA 1, boot flag 0, size field
      0xFFFFFFFF (what Windows always writes; the spec value would be 1953523711 — firmware only checks the type).
    - GPT: `sgdisk -v` no problems (header/entry CRCs, backup header at the end, no overlaps). Partition 1 = EFI System,
      LBA 2048–2099199.
    - FAT32: 512 B/sector, 8 sectors/cluster, 261 629 clusters (≥ 65 525 → FAT32), volume = partition size,
      `fsck.fat -n` clean, label ESP. Hidden-sectors field is 0 (ignored by UEFI FAT drivers).
    - `\EFI\BOOT\BOOTX64.EFI` (8.3 entry present), `grubx64.efi`, `mmx64.efi` are PE32+ x86-64 EFI applications;
      all files match `multiboot/manifest.sha256`.
    - The on-disk ESP hash differs from the image by **one byte**: FSInfo "next free cluster" hint 0x…F7 → 0x…F8
      (sector 1, offset 492). Some FAT driver (firmware or OS) mounted the volume after 11:07 and updated the hint.
      No file data changed. Harmless.

### On the real HP, from the Ubuntu 26.04.1 live session (Ventoy on the KIOXIA), ~12:00 JST

12. State found (read-only check):
    - Secure Boot enabled. MokList already contains `ProDesk multiboot MOK` (`38:D8:53…A5:1B`) and
      `Microsoft UEFI CA 2023` (`B5:EE:B4…9E:AA`) — **each twice** (harmless; can be cleaned with `mokutil --delete`),
      plus Canonical's CA and Ventoy's CA. So the enrollment of Next step 2 has happened (not logged by whoever did it).
    - ESP unchanged: all 13 entries of `multiboot/manifest.sha256` OK, only `mokmanager.conf` in `\loader\entries`.
    - Partition 2 held an unlogged LVM: VG `vg_multiboot` with LVs ubuntu/debian/arch/fedora (150 GiB each, ext4,
      only `lost+found`), created 2026-11-20 23:23 UTC from a live session. Its PV size was 2015 sectors larger than the
      partition (made before write-esp.ps1 re-created the GPT; extents still fit, warning only).
13. **Repartitioned** (user decision: maintenance area before LVM, exFAT because FAT32's 4 GiB file limit is too
    tight; UEFI-side work uses the ESP):
    - Backups of the old state: `logs/pre-repartition-20261121/` (`sda-gpt-before.bin/.txt`, `vg_multiboot-before.vg`).
    - Removed the empty LVM, `sgdisk`: p2 = 64 GiB type 0700 name `MAINT`, p3 = rest type 8E00 name `multiboot-lvm`
      (start and end on 1 MiB boundaries). `sgdisk -v`: no problems. New GPT: `sda-gpt-after.bin/.txt`.
    - `mkfs.exfat -L MAINT /dev/sda2` (exfatprogs 1.3.2, 128 KiB clusters), `fsck.exfat` clean, write test OK.
    - `pvcreate /dev/sda3`, `vgcreate vg_multiboot /dev/sda3` (no LVs). PV size now ≤ partition size, no warnings.
    - ESP untouched: manifest still all OK, `fsck.fat -n` clean.
    - Scripts updated to the new layout: `write-esp.ps1` now creates p2 (64 GiB basic data, `Format-Volume` exFAT
      "MAINT") and p3 (rest, LVM) — not yet run on Windows; `verify-disk.sh` checks p2/p3 type and range
      (GPT part tested against this disk: all OK) and no longer prints the harmless `atexit` traceback.

14. **Ubuntu install preparation.** The desktop installer (ubuntu-desktop-bootstrap 26.04.1 = subiquity/curtin,
    `--storage-version=2`) cannot use LVM in its manual page (the v2 storage API only lists disks/partitions) and its
    only LVM choice erases the whole disk. So storage is given by autoinstall, everything else stays interactive:
    `autoinstall/ubuntu-autoinstall.yaml` (keeps sda1/sda2/sda3/VG with `preserve: true`, ESP = `/boot/efi` +
    `grub_device`, new LV `ubuntu` 150G ext4 on `/`). Copied to `/autoinstall.yaml` of the live session and the
    server restarted (`snap restart ubuntu-desktop-bootstrap.subiquity-server`): loaded, state WAITING, interactive.
    The storage plan is only computed after the GUI's source step, so it must be checked over
    `/run/subiquity/socket` (`GET /storage/v2`) before pressing Install.
    - First attempt (12:49 JST) failed in curtin partitioning, before any write: "could not find existing partition by
      offset" — the YAML had a wrong p3 offset (69793759232; correct 69794267136 = LBA 136316928 × 512).
      Disk verified unchanged afterwards (GPT = `sda-gpt-after.txt`, VG empty, ESP manifest OK). YAML fixed, reloaded.
15. **Ubuntu 26.04.1 installed** (12:53–12:59 JST): curtin verified all three partitions, created LV `ubuntu` 150G,
    ESP mounted at `/boot/efi` without formatting. Installed `shim-signed 1.59+15.8-0ubuntu2` (shim signed by
    MS UEFI CA 2011), `grub-efi-amd64-signed 1.215+2.14-2ubuntu1`.
    - **Ubuntu's GRUB overwrote the removable path** despite the plan: debconf `grub2/no_efi_extra_removable` defaults to
      `false` on Ubuntu, so grub-install also wrote `\EFI\BOOT\BOOTX64.EFI` (Ubuntu shim), `mmx64.efi` and a new
      `fbx64.efi` (`grubx64.efi` = systemd-boot was left alone). Ubuntu's shim does not trust the Debian key, so the
      systemd-boot chain would have been broken. The overwritten files are kept in `logs/ubuntu-overwrote-EFI-BOOT/`.
    - Repaired from `\multiboot\backup-EFI-BOOT\` (BOOTX64.EFI, mmx64.efi), `fbx64.efi` removed → manifest all 13 OK.
    - Prevented on future grub updates in the installed system: `grub2/no_efi_extra_removable=true`,
      `grub2/update_nvram=false` (both honored by `grub-efi-amd64.postinst`).
    - Added `\loader\entries\ubuntu.conf` (source `esp/loader/entries/ubuntu.conf`).
    - NVRAM: the installer added `Boot0005 Ubuntu` (`\EFI\ubuntu\shimx64.efi` on the SanDisk) and put it first;
      BootOrder reset to `0004,0003,0005,0001,0002,0000` (Windows Boot Manager first again). 0005 kept.
    - For Debian/Arch installs: check `\EFI\BOOT` against the manifest right after installing, before rebooting.
16. `\multiboot\README.txt` rules updated (Ubuntu's debconf defaults; check `\EFI\BOOT` against the manifest after
    every install). Manifest regenerated for the new README hash: 13 files, all OK. The backup stays where it was
    (`\multiboot\backup-EFI-BOOT\` on sda1) — a bootable copy under `\EFI\multiboot\` was tried and removed again
    (user: the point was only to keep the copy on sda1). Because the README changed, **the esp.img hash in
    `write-esp.ps1` (`9b975fe0…`) no longer matches the disk**: rebuild the image before re-running write-esp.ps1.

### YubiKey MOK key for Arch (2026-11-22)

17. Plan for Arch: no shim; a **MOK-signed UKI** (`\EFI\arch\*.efi`) started directly from a systemd-boot entry and
    verified through shim (proven in Hyper-V, step 9-2). Installed from the running Ubuntu with the Arch bootstrap
    tarball (Secure Boot stays ON, so BitLocker is not disturbed). Kernel updates are signed with the YubiKey key below.
18. **YubiKey MOK key generated on the device** (Mac mini, ykman): YubiKey 5C NFC, serial <redacted>, firmware 5.4.3.
    - PIV **slot 82** (retired key management). 9c is left free for a future general-purpose signing key, for which
      RSA 2048 would be too weak; for MOK, RSA 2048 is what shim is proven with and the most this firmware can generate.
    - RSA 2048, PIN policy ONCE, touch policy CACHED (fixed at generation; changing them means a new key + re-enroll).
      PKCS#11 (ykcs11) id `05`.
    - Self-signed certificate `CN=ProDesk multiboot MOK (YubiKey)`, sha256WithRSA, valid until 2126 (shim ignores
      validity). SHA1 **`C1:36:D1:84:D6:75:4F:0F:7A:DB:6E:1D:28:9D:B2:41:84:6A:A2:60`**.
      Extensions as in the old `MOK.crt`: SKID = AKID `E7:E4:6A:44…A6:A1`, BasicConstraints CA:TRUE (critical).
    - The first certificate from `ykman piv certificates generate` (SHA1 `50:4A:A6…88:D7`) had **no extensions**, and
      `mokutil --import` (0.7.2) refused it: "Failed to get Subject Key ID". Re-issued for the same key with
      `scripts/yubikey-mok-cert.py` (ykman Python library, signs on the YubiKey), written to slot 82 with
      `ykman piv certificates import --verify 82`; the DER exported from slot 82 equals the new PEM.
      Old files kept in `mok/yubikey/superseded/yubikey-mok-noext.*`.
    - Files in `mok/yubikey/`: `yubikey-mok.cer` (DER, the one to enroll), `.crt` (PEM), `.pub.pem`,
      `yubikey-mok.attest.pem`, `yubikey-piv-f9.pem` (Yubico attestation intermediate; these two are not kept in the
      public repository because they identify the device).
    - Checked on Ubuntu: DER = PEM; the public key is the same in the certificate, `.pub.pem` and the attestation;
      self-signature OK; attestation `CN=YubiKey PIV Attestation 82` verifies against the f9 certificate
      (issued by `Yubico PIV Root CA Serial 263751`; the root itself was not checked) and states firmware 5.4.3,
      serial <redacted>, PIN policy 2 (once), touch policy 3 (cached) → the private key was generated on the YubiKey.
    - Lifetime: plan to rotate before ~2030 (NIST deprecates 112-bit strength after 2030), e.g. with a YubiKey ≥ 5.7.
    - The old software MOK key (`ProDesk multiboot MOK`, `38:D8:53…A5:1B`) stays enrolled until Arch has booted
      with a YubiKey-signed UKI; then remove it with `mokutil --delete` and delete the plaintext key in WSL.
      (Superseded: removed already on 2026-11-22, see Next steps 5.)

### Direction change: Debian GRUB, ISOs on MAINT (2026-11-22, user decisions)

19. Policy: **the workspace is the master copy**; the ESP holds only what is needed to recover booting without the
    workspace (backup of `\EFI\BOOT` + `\loader`, `\mok\*.cer`, README, manifest). ESP changes go workspace → ESP by
    script, checked against the manifest before and after; never edit the ESP by hand.
20. Second stage to become **Debian stable's signed GRUB** (instead of systemd-boot), so ISOs can be loop-mounted.
    Checked `grub-efi-amd64-signed 1+2.12+9+deb13u4` (trixie; .deb sha256 `9090ac76…b536` matches Packages, but
    Packages.xz was not gpg-verified yet: no debian-archive-keyring on this Ubuntu):
    - Signer `Debian Secure Boot Signer 2022 - grub2` ← Debian Secure Boot CA. SectionAlignment 0x1000, all 5 sections
      (.text .data mods .sbat .reloc) on 4 KiB boundaries, `.sbat` present, DllCharacteristics 0 (no NX_COMPAT).
    - No embedded config; prefix `/EFI/debian` → reads `\EFI\debian\grub.cfg` on the ESP it was loaded from. That file
      becomes the multiboot menu (master in the workspace); a later Debian install must not run grub-install to the ESP.
    - Built-in file systems: fat ntfs ext2 btrfs xfs f2fs hfsplus jfs zfs iso9660 squash4 (+ lvm, luks, loopback).
      **No exfat, no udf, no ntfscomp.** Ubuntu's signed GRUB (on the ESP) has no exfat and no ntfs either.
    - Unlike systemd-boot, GRUB can reach other disks: no os-prober, hand-written grub.cfg only (BitLocker PCR7).
21. **MAINT becomes NTFS** (bootloader read-only access is enough; ISOs must be writable from Windows and the Linux
    distros; macOS is irrelevant because the SanDisk is only used with this PC). MAINT was empty (exFAT, 384 KiB used).
    Rules: no NTFS compression on ISO files (GRUB lacks ntfscomp); Windows Fast Startup leaves NTFS dirty → Linux mounts
    it read-only. `write-esp.ps1` and `verify-disk.sh` updated to NTFS.
    **Done 10:57 JST** on Ubuntu: `mkfs.ntfs -Q -L MAINT /dev/sda2` (4 KiB clusters), UUID `08BCB8A3259E2602`, mounted
    by udisks with the kernel `ntfs3` driver (rw), write test OK. Partition type/range unchanged.
22. **Build inputs moved into the workspace** (`inputs/`, 12 MB) by `scripts/fetch-inputs.sh` (Linux, no root;
    `--offline` re-checks without network). Chain: debian-archive-keyring → gpgv `dists/trixie/InRelease` (Good signature,
    trixie automatic + stable release keys; Date 2026-11-21 09:15 UTC) → `Packages.xz` sha256 `be3d7d96…7412` → .debs.
    Pinned in `inputs/debian/SHA256SUMS`: shim-signed 1.51~1+deb13u1+16.1-2~deb13u1, shim-helpers-amd64-signed
    1+16.1+2~deb13u1, grub-efi-amd64-signed 1+2.12+9+deb13u4 (now gpg-verified; closes the note in step 20),
    systemd-boot-efi-amd64-signed 257.13-1~deb13u1. `inputs/microsoft/microsoft-uefi-ca-2023.cer` copied from the ESP
    (SHA1 checked by the script). The EFI files in these .debs are byte-identical to the ESP's `BOOTX64.EFI` (e103c5d0),
    `mmx64.efi` (30ea1313) and `grubx64.efi` = systemd-boot (762e8f8a): the Debian ISO is no longer needed as a source.
    Debian GRUB: `usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed` sha256 `970bccf3…3565`.
23. **build-esp.sh rewritten for the GRUB chain** (Linux, no root, inputs only from the workspace; OUT defaults to
    `~/multiboot-build/esp-out`, refuses paths inside the workspace/Syncthing):
    - Runs `fetch-inputs.sh --offline` first; checks the MOK certificate SHA1; for shim, MokManager and GRUB checks the
      leaf issuer, `.sbat`, and that every section is on a SectionAlignment boundary (all three: 4096, OK).
      Note: Debian's shim is dual-signed (MS UEFI CA 2011 → Windows UEFI Driver Publisher, and MS UEFI CA 2023).
    - New tree: `\EFI\BOOT\{BOOTX64.EFI,grubx64.efi (Debian GRUB),mmx64.efi}`, `\EFI\debian\grub.cfg` (master
      `esp/grub/grub.cfg`: Ubuntu, MokManager, UEFI Firmware Settings, Reboot, Power off; no Windows, no os-prober),
      `\mok\`, `\multiboot\{README.txt,manifest.sha256,backup-EFI-BOOT\ (+ debian-grub.cfg)}`. No `\loader`.
    - `esp/loader/` moved to `esp/abandoned-systemd-boot/loader/` (not kept in the public repository); `esp/README.txt` rewritten for the GRUB chain.
    - `verify-disk.sh` now finds the build dir on Linux too and checks `\EFI\debian\grub.cfg` instead of `\loader`.
    - First build 2026-11-22: `esp.img` sha256 `94c964da…bfc2` (not reproducible bit-for-bit: random FAT volume
      serial), 19 files; `verify-disk.sh --image` PASS. **Not deployed; next: QEMU test, then apply to the ESP.**
    - The esp/manifest.sha256 in the workspace still describes the deployed (systemd-boot) ESP until then.
24. **QEMU test of that image: PASS** (2026-11-22 ~12:55 JST, on the ProDesk's Ubuntu; `scripts/qemu-test-esp.sh`,
    helper `scripts/efivars-to-fwvars.py`; screenshots in `logs/screens/qemu-grub-20261122/`).
    - OVMF `OVMF_CODE_4M.secboot.fd` (Ubuntu edk2 2025.11-3ubuntu7.3), q35+SMM, NVMe disk = GPT with `esp.img` as
      partition 1 + `\EFI\ubuntu` copied from `/boot/efi` + `\EFI\test\unsigned.efi` (mmx64 with its signature removed).
    - VARS built from this PC's efivars: PK, KEK, db **byte-identical** to the real ones (dbx: same 498 SHA-256 hashes,
      grouped in one list instead of ten). MokList empty at start.
    - **Pitfall:** Ubuntu's OVMF now has a *FirmwareSecvarUpdater* that silently adds Microsoft KEK 2K CA 2023, UEFI CA
      2023, Option ROM UEFI CA 2023 and Windows UEFI CA 2023 to KEK/db on first boot (the first run did that). The real
      db has only MS UEFI CA 2011, so the script presets `FirmwareSecvarUpdaterVersion` (guid a2f5da32-…-7c8d5e6f0a1b)
      = 1 and passes `--no-microsoft`; it checks PK/KEK/db before and after the run. All results below are from runs
      with the real keys.
    - Results: Debian GRUB 2.12-9+deb13u4 menu (Ubuntu, MokManager, UEFI Firmware Settings, Reboot, Power off; 10 s);
      `chainloader /EFI/test/unsigned.efi` → `error: bad shim signature` (Secure Boot enforced through shim_lock);
      "Ubuntu" → Ubuntu shim → Ubuntu GRUB 2.14 prompt (no Ubuntu root in the VM, as expected; also the default after
      the timeout); "MokManager" → Enroll key from disk → ESP → `mok/` lists both certificates →
      `multiboot-mok-yubikey.cer` shows SHA1 `C1 36 D1 … A2 60` → enrolled; after reboot the VM's MokList holds
      `CN=ProDesk multiboot MOK (YubiKey)` `C1:36:D1…A2:60`; PK/KEK/db unchanged.
    - Not covered by the VM: HP firmware itself (the `dxe_update_mem_attrs` stop; all sections are aligned, step 23),
      ISO loopback from MAINT (no entries yet), booting Ubuntu to the end.
25. **Deploy prepared** (not yet run): `sudo bash scripts/deploy-esp-grub.sh` (one-off; the script is not kept in the public repository).
    - Workspace manifests: the deployed systemd-boot manifest moved to `esp/abandoned-systemd-boot/manifest.sha256` (not kept in the public repository);
      `esp/manifest.sha256` is now the GRUB layout (= build output of step 23, 11 entries).
    - The script checks the ESP against the old manifest and the build tree against the new one (no extra files, Debian
      GRUB sha256 `970bccf3…3565`), copies the whole ESP to `logs/esp-before-grub-<time>/`, puts a rollback set in
      `\multiboot\rollback-systemd-boot\` (systemd-boot + `\loader` incl. ubuntu.conf + ROLLBACK.txt), writes
      `\EFI\debian\grub.cfg` before replacing `\EFI\BOOT\grubx64.efi`, renews backup/README/manifest, removes `\loader`,
      then checks the ESP against the new manifest and that nothing unexpected remains.
    - Dry run on a copy of the ESP: OK; a second run refuses; the ROLLBACK.txt steps restore the old files exactly.
    - After the first good boot through GRUB: delete `\multiboot\rollback-systemd-boot\`.
    - **Applied 13:05 JST** on Ubuntu: script printed OK. Copy of the old ESP: `logs/esp-before-grub-20261122-130514/`.
      Re-checked afterwards: ESP matches `esp/manifest.sha256` (all 11 entries), `\loader` gone, 14 MB used.
      **Next: first real boot through Debian GRUB** (`sudo efibootmgr --bootnext 0003`, reboot).
26. **First real boot through Debian GRUB: Ubuntu up at 13:06:16 JST** with `BootCurrent: 0003` (SanDisk),
    `mokutil --sb-state` = SecureBoot enabled, kernel lockdown active. No `Loader*` efivars (systemd-boot would set
    them), so the chain was shim → Debian GRUB → Ubuntu shim → Ubuntu GRUB → kernel. Next: delete
    `\multiboot\rollback-systemd-boot\` after the user confirms the GRUB menu and no firmware message.
27. **GRUB menu too small on the 4K monitor (3840x2160)** → `esp/grub/grub.cfg` now sets
    `gfxmode=1920x1080,1280x720,1024x768,auto` and, if `loadfont (memdisk)/fonts/unicode.pf2` works, `terminal_output
    gfxterm`. Debian's signed GRUB has gfxterm/efi_gop/font built in and a squashfs memdisk holding only
    `fonts/unicode.pf2` (2.4 MB), so no font file on the ESP is needed (and nothing unsigned beyond grub.cfg is read).
    - QEMU (`qemu-test-esp.sh`, display now 3840x2160): OVMF starts at 1280x800, GRUB switches to 1920x1080 and shows the
      menu in gfxterm; Ubuntu chainload still reaches Ubuntu GRUB 2.14; PK/KEK/db unchanged. On the HP the GOP mode list
      is unknown: the first listed mode it offers wins, `auto` (native) as a last resort.
    - New general deploy script `scripts/deploy-esp.sh` (sudo): ESP must equal `esp/manifest.sha256`; copies only changed
      files (\EFI\BOOT last, each via .new + mv), saves old versions to `logs/esp-deploy-<time>/`, then updates
      `\multiboot\manifest.sha256` and `esp/manifest.sha256`. Files outside the manifest are not touched.
      Dry run on a copy of the ESP: 2 files updated (`\EFI\debian\grub.cfg`, backup `debian-grub.cfg`), result equals the
      build tree; a second run says "nothing to do". Helper `scripts/qemu-mon.py` drives the test VM.
    - **Applied 13:30 JST** with `deploy-esp.sh` (old versions in `logs/esp-deploy-20261122-133024/`); ESP matches
      `esp/manifest.sha256`. Rebooted 13:33 through GRUB into Ubuntu.
28. **"error: trying to register different loader" during the Ubuntu boot — harmless, expected with this chain.**
    Printed by Ubuntu's GRUB 2.14 (`grub_efi_register_loader`, kern/efi/efi.c; Debian's GRUB 2.12 has the string but
    not the trigger). Upstream GRUB 2.14 `grub_shim_lock_verifier_setup()` (kern/efi/sb.c, run in `grub_machine_init`)
    registers **shim's image-loader protocol** if one is installed; then Ubuntu's `peimage` module (patch
    `secure-boot/efi-peimage.patch`) tries to register itself in `grub_load_modules()` and gets this error, so the
    shim loader stays in use. The protocol comes from **Debian shim 16.1** (\EFI\BOOT\BOOTX64.EFI), which stays resident;
    Ubuntu's own shim is 15.8 (no loader protocol), so a direct firmware → Ubuntu shim boot would not print it.
    Consequence: **the Ubuntu kernel is verified by Debian's shim 16.1**, i.e. against db, Debian's built-in key and
    MokList — it boots because **Canonical's CA is in MokList** (`76:A0:92…D2:E0`). Do not remove the Canonical CA from
    MokList while Ubuntu is booted through this chain (the Ventoy CA can still be removed).
29. **User confirmed on the real HP (2026-11-22):** no firmware message (`dxe_update_mem_attrs` etc.) on the first boot
    through Debian GRUB, and the menu is readable on the 4K monitor after step 27. The Debian GRUB chain is accepted;
    `\multiboot\rollback-systemd-boot\` has been deleted (ESP: only README, backup-EFI-BOOT, manifest under \multiboot).
    Remaining: ISO loopback entries for MAINT (QEMU first), Arch install (step 17 / Next steps 6, now as a GRUB
    menuentry chainloading a MOK-signed UKI in \EFI\arch instead of a \loader entry).
30. **Arch decisions (2026-11-22, user):** LV `arch` 150 GB, **ext4, no encryption** ("not a system that needs that
    protection"). UKIs signed with a **new MOK key generated inside the TPM** (tpm2-openssl), so kernel updates are
    signed automatically; the YubiKey MOK key stays enrolled as the backup.
    - ext4 check: read only by Arch's kernel/e2fsck and Ubuntu (Debian GRUB chainloads the UKI from the ESP and never
      reads the Arch root). Ubuntu's mkfs.ext4 (e2fsprogs 1.47.2) enables metadata_csum_seed and orphan_file: fine for
      both. The SanDisk passes TRIM over USB (`lsblk -D`: DISC-GRAN 4K) → `fstrim.timer`. btrfs snapshots would not
      cover the UKI on the ESP; rollback, if ever needed, via an LVM snapshot (VG keeps > 500 GB free).
    - TPM: Infineon `IFX0763`, TPM2_PT_FIRMWARE_VERSION_1/2 = `0x0007003F`/`0x000D1900` → **7.63**.3353.0; ROCA affected
      Infineon 7.0–7.61 (fixed from 7.62), so on-chip RSA key generation is OK. User `umireon` is not in group `tss`.
    - Not used: a key file on a USB stick (no better than on disk); the Titan Security Key YT1 (`1050:0121`, FIDO HID
      only, no CCID/PIV, cannot do Authenticode signing; usable for FIDO2 LUKS/SSH/PAM if ever needed).
    - Procedure: `HANDOFF-arch.md`.
31. **Arch preflight and bootstrap (2026-11-22 ~14:55 JST).** VFree 716.51 GB. TPM persistent handles 0x81000001,
    0x81000002, 0x81000009, 0x81010001 (not ours, untouched); ownerAuthSet 0 → tpm2-openssl default parent, no NV
    writes. `scripts/arch-fetch-bootstrap.sh` (no root): bootstrap 2026.11.01, signature Good (Pierre Schmitz,
    release key by WKD, fingerprint pinned `3E80CA1A8B89F69CBA57D98A76A5EF9054449A5C` = download page short id
    0x54449A5C), sha256 `655bc99849b80859173fa39338a6c910185e952173f6a1a61526cfa34ab8339c` = archlinux.org
    sha256sums.txt. Tarball in `~/multiboot-build/arch/`; sig, key and SHA256SUMS in `inputs/arch/`.
    The bootstrap's systemd is 262.1; `systemd-sbsign --help` lists `--private-key-source=provider:PROVIDER`.
32. **Install scripts written, not run** (2026-11-22): `scripts/arch-install.sh` steps lv / base / config / secureboot /
    uki / umount (sudo, one at a time), post hook `scripts/arch-uki-sign` (→ `/etc/initcpio/post/uki-sign`).
    User choices: user `umireon`, host `prodesk-arch`, `en_US.UTF-8` (+ ja_JP generated), JIS keyboard, NetworkManager,
    KDE Plasma later. RTC in UTC (Ubuntu: "RTC in local TZ: no"). Bootstrap env in `/var/tmp/archboot`.
    UKIs: `\EFI\arch\arch-linux.efi` (linux, default) and `\EFI\arch\arch-linux-lts-fallback.efi` (linux-lts, no
    autodetect), built unsigned into `/var/lib/uki-staging`, signed by systemd-sbsign with the TPM key, checked
    (sbverify, .sbat, section alignment), then moved onto the ESP; on failure the old UKI stays.
33. **`arch-install.sh lv` done 15:06 JST**: LV `vg_multiboot/arch` 150 GiB, ext4 label `arch`,
    UUID `7494b1ce-30d9-4fca-896b-e31fba1d591c` (discard OK). (A `base` typed during mkfs did not run.)
34. **`arch-install.sh base` done** (~15:15 JST): 208 packages, 929 MiB, from geo.mirror.pkgbuild.com. linux
    7.3.5.arch1-1, linux-lts 6.18.64-1, systemd 262.2, mkinitcpio 42.2, openssl 4.1.0 (+ openssl-3 3.5.9 for
    compatibility), tpm2-openssl 1.3.1rc1.r3, tpm2-tss 4.2.2, sbsigntools 0.9.5, mokutil 0.7.2. Provider prompts
    left at the defaults (iptables, mkinitcpio). pacstrap built plain initramfs images in /boot (removed by the uki step).
    OpenSSL check: tpm2.so is in `/usr/lib/ossl-modules` (= libcrypto.so.4's MODULESDIR); libsystemd-shared dlopens
    libcrypto.so.4/.3, so systemd-sbsign and the `openssl` CLI both see the tpm2 provider.
35. **`config` done** (~15:20 JST): user umireon (1000, wheel), root locked, hostname prodesk-arch, jp106, en_US.UTF-8
    (+ ja_JP), Asia/Tokyo, RTC UTC; fstab root `UUID=7494b1ce-…`, `/efi` = ESP `UUID=0548-93A0` (automount, umask 0077);
    NetworkManager, fstrim.timer, systemd-timesyncd enabled (links checked).
36. **`secureboot` done** (15:26 JST): TPM-resident RSA 2048 key `/etc/kernel/secureboot/mok-tpm.key` on Arch (TSS2
    format, created by `openssl genpkey -provider tpm2` only; nothing persisted in the TPM). Self-signed certificate
    `CN=ProDesk multiboot MOK (TPM)`, sha256WithRSA, valid to 2126, SKID = AKID `66:A0:E3:B2…D3:4E`, CA:TRUE critical,
    SHA1 **`A7:32:4A:EA:53:2A:97:DE:49:2B:06:55:9B:17:83:C2:E6:9C:8A:BE`**; self-signature verifies (so the TPM signs).
    Copies in `mok/tpm/mok-tpm.{crt,cer}`. Next: `mokutil --import mok/tpm/mok-tpm.cer`, then the uki step.
37. **`uki` done** (15:30 JST): mkinitcpio 42.2 builds the UKIs **with ukify** (`/usr/lib/kernel/uki.conf`), the post
    hook signs them with `systemd-sbsign --private-key-source=provider:tpm2` (TPM key works), checks pass.
    `\EFI\arch\arch-linux.efi` 43.4 MB (sha256 `477e2c81…`), `\EFI\arch\arch-linux-lts-fallback.efi` **243 MB**
    (`cad66e48…`; fallback = all modules; with the .new copy during updates the ESP peak is ~600 MB of 1 GB → consider
    shrinking later). Sections (.text .rodata .data .sbat .sdmagic .reloc .osrel .cmdline .uname .linux .initrd) all on
    4 KiB boundaries; signer `CN=ProDesk multiboot MOK (TPM)`.
38. **QEMU found a real problem, fixed in grub.cfg: Debian GRUB must `rmmod peimage` before chainloading a UKI.**
    - Symptom (MokList = TPM cert): Arch entry → black → back to the GRUB menu. Serial log (new `-serial file:` in
      `qemu-test-esp.sh`): `Verification failed: Security Policy Violation` /
      `../systemd/src/boot/linux.c:86@load_via_boot_services: Error loading inner kernel with shim: Load error`.
    - Cause (systemd v262 `src/boot/linux.c`): with shim ≥ 16 (SHIM_IMAGE_LOADER present — Debian shim 16.1) the stub
      starts the embedded kernel with `BS->LoadImage`, i.e. shim's LoadImage, which skips the allowlist only for PE
      sections shim itself authenticated as part of another image. Debian GRUB 2.12 verifies the UKI with shim_lock
      but loads it with its own `peimage` loader (Debian patch `efi-use-peimage-shim.patch`, registered via
      `grub_efi_register_loader`), so shim never recorded the UKI and rejects the unsigned inner kernel.
      (Ubuntu is unaffected: its kernel is signed itself.)
    - Fix: Arch menuentries run `rmmod peimage` first; chainloader then verifies via shim_lock and uses the firmware
      LoadImage, which shim 16 hooks, so shim authenticates the UKI and accepts its inner kernel.
    - QEMU results (screenshots `logs/screens/qemu-arch-20261122/`), all with the real PK/KEK/db, PK/KEK/db unchanged:
      Arch + TPM MOK → kernel 7.3.5 + Arch initrd start, wait for the root UUID (no LV in the VM, expected);
      Arch LTS fallback + MOK → same; Arch without the MOK → `bad shim signature`; after `rmmod peimage`,
      `chainloader /EFI/test/unsigned.efi` → `bad shim signature`; Ubuntu → Ubuntu GRUB 2.14 (unchanged).
    - `scripts/qemu-test-esp.sh`: copies `\EFI\arch` from /boot/efi, `MOK="…cer"` preloads MokList, 4 GiB RAM, serial log.
39. **15:42 JST**: `mokutil --import mok/tpm/mok-tpm.cer` (MokNew 867 bytes = one 819-byte certificate, MokAuth set);
    `deploy-esp.sh` updated `\EFI\debian\grub.cfg` + its backup (old versions in `logs/esp-deploy-20261122-154219/`),
    ESP 287 MB used; `efibootmgr --bootnext 0003`. Next: reboot → MokManager enroll (SHA1 A7:32:4A…8A:BE) → GRUB
    "Arch Linux" → first real Arch boot.
40. **First real Arch boot** (2026-11-22, reported by the user): after the MokManager enroll of the TPM MOK, GRUB
    "Arch Linux" booted Arch on the ProDesk.
    - SSH: `openssh` + `sshd` enabled on Arch; Mac `~/.ssh/config` has `Host prodesk-arch` (same IP 192.0.2.36,
      `UserKnownHostsFile ~/.ssh/known_hosts_arch`, separate host keys per OS on purpose). Password login not yet disabled.
    - Checks over SSH (no sudo): kernel 7.3.5-arch1-1, hostname prodesk-arch, `SecureBoot enabled`; `bootctl status`:
      Secure Boot enabled (user), stub systemd-stub 262.2-1-arch, `/EFI/arch/arch-linux.efi`, Measured UKI yes;
      `systemctl --failed` empty; `journalctl -b -p err` only harmless lines (SGX/TDX unsupported, USB enclosure
      diagnostic page, USB audio `cannot get freq`); NetworkManager connected, enp2s0 192.0.2.36/24.
      `/efi` is not readable without root (umask 0077, as intended).
    - **MokListRT under Arch (Debian shim 16.1 is the last shim):** Debian Secure Boot CA `53:61:0C…3E:CB` (shim's
      built-in vendor cert), Ventoy CA, YubiKey MOK, Microsoft UEFI CA 2023, TPM MOK `A7:32:4A…8A:BE`.
      **No Canonical CA.** The "Canonical CA" in the earlier lists (step 5, read under Ubuntu) was most likely Ubuntu
      shim 15.8's own vendor cert, which it writes into MokListRT, not a MokList entry. If so, step 28's explanation
      (Debian shim verifies the Ubuntu kernel via a Canonical CA in MokList) needs re-checking; Ubuntu does boot.
      To do: on the next Ubuntu boot compare `mokutil --list-enrolled` and `mokutil --list-enrolled --mok`-style output.
    - SSH hardened: `/etc/ssh/sshd_config.d/10-hardening.conf` (PasswordAuthentication no, KbdInteractive no,
      PermitRootLogin no); from the Mac, password-only login → `Permission denied (publickey)`.
    - `/efi/EFI/arch/` = the two UKIs from 15:30 (43,422,672 / 243,035,600 bytes). `pacman -Syu`: nothing to do
      (linux 7.3.5.arch1-1, linux-lts 6.18.64-1, systemd 262.2-1, mkinitcpio 42.2-1), so the post hook on a real
      kernel update is still untested.
    - Syncthing 2.1.7 on Arch (user service, linger on, GUI 127.0.0.1:8384), device `prodesk-arch`.
      Folder `Workspaces` (`~/Syncthing/Workspaces`, `.stignore` = `.DS_Store` like the Mac), shared only
      with the MacBook Pro and the Mac mini (paired over SSH with `syncthing cli`); first
      sync 314 files, hashes match; both connected, Mac mini completion 100 %.
41. **Reboot into a chosen OS: `prodesk-reboot` + persistent GRUB default** (2026-11-22, deployed 17:34 JST).
    - First version (one-shot `next_entry`, GRUB clears it with `save_env`) passed QEMU (`save_env` works on the FAT ESP
      under Secure Boot) and was deployed at 17:27, then replaced at the user's suggestion: GRUB's choice may persist,
      "only the next boot" is the firmware's BootNext. GRUB now only reads the ESP.
    - `esp/grub/grub.cfg`: if `\EFI\debian\grubenv` exists, `load_env --file … saved_entry`; non-empty → `default`
      (timeout then 10 s, now 5 s: step 42). Missing file/variable or an unknown id → first entry (Ubuntu). grubenv is outside the manifest.
    - `scripts/prodesk-reboot ubuntu|arch|arch-lts|windows|sandisk|status [--no-reboot]` (sudo; installed as
      `/usr/local/sbin/prodesk-reboot` on Ubuntu and Arch; needs efibootmgr, installed on Arch): Linux targets write the
      whole 1024-byte grubenv (`saved_entry=<id>`, tmp + rename) and set BootNext = entry named `SanDisk Extreme SSD*`
      (Boot0003); `windows` → BootNext = `Windows Boot Manager*` (Boot0004); `sandisk` → BootNext only.
      ESP detection: header line of grub.cfg + `stat -f` type `msdos` (`findmnt -T` also lists Arch's /efi autofs and
      failed the first try on Arch).
    - QEMU (`SAVED_ENTRY=<id>` option in `qemu-test-esp.sh`, screenshots `logs/screens/qemu-oneshot-20261122/`):
      `saved_entry=arch` → Arch initrd after the 10 s menu, grubenv byte-identical afterwards; `saved_entry=bogus` →
      Ubuntu default; no grubenv → normal menu (Ubuntu); PK/KEK/db unchanged each time.
    - Real HP: Ubuntu `sudo prodesk-reboot arch` → Arch up (BootCurrent 0003, BootNext consumed, BootOrder still
      0004,0003,0001,0002, Secure Boot on); on Arch `prodesk-reboot status` → GRUB default `arch` (unchanged).
      Arch `sudo prodesk-reboot ubuntu` → Ubuntu up at 17:47 (BootCurrent 0003, no BootNext left, BootOrder unchanged,
      Secure Boot on, grubenv `saved_entry=ubuntu`, 1024 bytes). Both directions work.
      Pending: reinstall the fixed script on Ubuntu (its copy has the findmnt check, which works there).
42. **Boot waits** (2026-11-22). Ubuntu boot (via prodesk-reboot) took 52 s: firmware 10.9 + loader 27.4 + kernel 0.7 +
    initrd 2.1 + userspace 11.2 (`systemd-analyze`); the user saw a 30 s Ubuntu GRUB menu and had to press a key.
    - Cause: Ubuntu's `/etc/grub.d/00_header` — `/boot` is on LVM, GRUB cannot write grubenv there → `recordfail_broken=1`
      → on EFI it always sets `timeout_style=menu`, `timeout=${GRUB_RECORDFAIL_TIMEOUT:-30}`, overriding
      `GRUB_TIMEOUT=0`/hidden. Fix (user, sudo): `/etc/default/grub.d/99-multiboot.cfg` with `GRUB_RECORDFAIL_TIMEOUT=5` (user: 5 s everywhere),
      then `update-grub` (writes only /boot/grub/grub.cfg).
      `update-grub` hung in os-prober (grub-mount of `vg_multiboot-arch`, 90linux-distro scanning it); interrupted, added
      `GRUB_DISABLE_OS_PROBER=true` to the same file (README rule: no os-prober), re-ran: grub.cfg regenerated 18:00.
    - Deployed (user, 18:0x): ESP grub.cfg `02562e67…` = workspace, manifest same; Ubuntu `/usr/local/sbin/prodesk-reboot`
      updated to the stat-based ESP check.
    - Master GRUB on the SanDisk: `timeout` 10 → **5 s** (user's choice). QEMU (`SAVED_ENTRY=arch`): kernel starts ~8 s
      after VM start (was ~13 s), grubenv unchanged, PK/KEK/db unchanged.
    - Real HP after the change (18:02, `prodesk-reboot ubuntu`, no key press): firmware 10.8 + loader **15.8** + kernel 0.7
      + initrd 2.0 + userspace 11.1 = **40.4 s** (was 52.3 s with a key press in the 30 s menu). Loader = 5 s Master GRUB +
      5 s Ubuntu GRUB + ~5.8 s for shims, GRUBs, kernel and initrd.
    - Not done: initrd is 43 MB (`MODULES=most`); `MODULES=dep` would shrink what Ubuntu GRUB reads over USB.
43. **Ubuntu booted directly by Master GRUB — works** (2026-11-22; first try failed, see below).
    - Plan (user): Master GRUB loads Ubuntu's kernel itself (`search --fs-uuid e106f76c-…` = Ubuntu's root LV,
      `linux /boot/vmlinuz …`, `initrd /boot/initrd.img`; Ubuntu's own symlinks, `.old` for the previous kernel), so no
      Ubuntu shim/GRUB and no 5 s Ubuntu menu. Old chain kept as `ubuntu-grub`. Ubuntu's kernel (linux-image
      7.0.0-44-generic) is signed by `Canonical Ltd. Secure Boot Signing (2022 v1)` ← Canonical Ltd. Master CA
      (`sbverify --cert` OK); it has **no `.sbat`**. The CA was extracted from Ubuntu's shimx64.efi `.vendor_cert`
      (1080 bytes; its 8921-byte vendor dbx is not applied on this path) → `mok/canonical/canonical-master-ca.cer`,
      SHA1 `76:A0:92:06:58:00:BF:37:69:01:C3:72:CD:55:A9:0E:1F:DE:D2:E0` (same as the "Canonical CA" of step 5).
    - QEMU: menu parses; the entry stops at `no such device` (no Ubuntu LV in the VM), as expected.
    - Real HP (user ran `mokutil --import` of that CA, deploy, `prodesk-reboot ubuntu`): **`error: bad shim signature`**
      for the direct entry. Unknown yet whether MokManager enrolled the CA (MokNew may still be pending), or shim 16.1
      rejects the kernel for another reason (e.g. no `.sbat`).
    - Then "Ubuntu (via Ubuntu GRUB)" said `/EFI/ubuntu/shimx64.efi` not found: the failed entry had set `$root` to
      Ubuntu's LV and GRUB keeps it when the menu returns. Fix in grub.cfg (not yet deployed): `set esp="${root}"` at
      the top, `set root="${esp}"` in every entry that reads the ESP. Workaround meanwhile: reboot, F9 → SanDisk, pick
      "Ubuntu (via Ubuntu GRUB)" first.
    - User recovered from the GRUB console (`search --label --set=root ESP`, `chainloader /EFI/ubuntu/shimx64.efi`).
      On Ubuntu: no MokNew left, and MokListRT (written by Ubuntu's shim, the last one to run) holds Canonical only at
      index 0 = Ubuntu shim's own vendor cert, then Ventoy, YubiKey, MS 2023, TPM MOK. The CA would come after the TPM
      MOK if it had been enrolled → **MokManager did not enroll it** (probably left without Enroll MOK / timed out).
      Also: the "Canonical CA in MokList" of steps 5 and 28 was the same misreading (Ubuntu shim's vendor cert).
    - QEMU with the root fix (`SAVED_ENTRY=ubuntu`): the default Ubuntu entry fails (no LV), then "Ubuntu (via Ubuntu
      GRUB)" from the same menu reaches Ubuntu GRUB 2.14 → fix works. ESP grub.cfg will be `fd3ab03e…`.
    - Deployed (ESP grub.cfg `fd3ab03e…`, manifest same). Re-running `mokutil --import` on Ubuntu printed
      **`SKIP: … is already enrolled`**: mokutil compares with MokListRT, which under the Ubuntu chain contains Ubuntu
      shim's vendor cert = the same Canonical CA. So the first import was most likely skipped too and MokManager never
      had anything to enroll. → Import it from **Arch** (Debian's shim is the last shim there, MokListRT has no Canonical).
    - Done: on Arch `mokutil --import mok/canonical/canonical-master-ca.cer` → `prodesk-reboot ubuntu` → MokManager
      Enroll MOK → F9 → SanDisk → Master GRUB "Ubuntu" (default, no key press) → **Ubuntu up at 18:37** with
      `BOOT_IMAGE=/boot/vmlinuz` (Master GRUB's entry), Secure Boot enabled, lockdown integrity. MokListRT (Debian
      shim last): Debian CA (vendor), Ventoy, YubiKey, MS 2023, TPM MOK, **Canonical Master CA** (enrolled).
    - `systemd-analyze`: firmware 20.4 (includes F9 menu) + **loader 5.6** (was 15.8 via Ubuntu GRUB) + kernel 0.7 +
      initrd 2.0 + userspace 10.7 s. No failed units; only the known USB-audio messages at err level.
    - Note for later: mokutil skips a certificate that is already in MokListRT, and each shim puts its own vendor cert
      there. Import certificates from an OS whose shim does not carry them (Arch: Debian shim only).
44. **Master GRUB light look** (2026-11-22, user): in the gfxterm block, `background_color "#f4f4f4"`,
    `color_normal=black/black`, `menu_color_normal=black/black` (black background = transparent in gfxterm),
    `menu_color_highlight=white/blue`. QEMU screenshots `logs/screens/qemu-oneshot-20261122/l1-*.png` (menu and console);
    PK/KEK/db unchanged. Deployed (ESP grub.cfg `38085a27…`).
45. **`prodesk-reboot` from the GNOME session was refused** ("inhibitor"-like error, user). systemd 259 on Ubuntu:
    root's interactive `systemctl reboot` refuses while other sessions are logged in (e.g. an SSH session) or a block
    inhibitor is held (none for shutdown at the time; only delay inhibitors and gsd key/lid blocks). The target was
    already written. prodesk-reboot now prints that the target is set and suggests the desktop menu or `--force`
    (= `systemctl reboot -i`). Reinstalled on Ubuntu; switch to Arch worked (Arch up 18:47). Arch's installed copy
    was the 17:45 one → reinstalled (18:5x), now the same as the workspace.
46. **Arch UKI rebuild + re-sign through the post hook works** (2026-11-22).
    - It first ran unattended: the KDE Plasma install (`pacman`, 16:28) triggered `90-mkinitcpio-install.hook` at
      16:30 → both UKIs rebuilt, signed by the post hook and replaced on the ESP at 16:31 (43,490,256 / 243,259,344
      bytes; the 15:30 ones were 43,422,672 / 243,035,600). Arch has booted `arch-linux.efi` from that build four
      times since (16:35, 17:43, 18:35, 18:47).
    - Manual `sudo mkinitcpio -P` at 18:50:12: `uki-sign: /efi/EFI/arch/arch-linux-lts-fallback.efi signed
      (d6f0dfa9…)` (18:50:44) and `… arch-linux.efi signed (fa9a8c79…)` (18:50:52), same sizes as at 16:31; signer
      `CN=ProDesk multiboot MOK (TPM)`. Only "possibly missing firmware" warnings (fallback image, harmless).
    - First real try `prodesk-reboot arch-lts` (18:5x): Arch did not come up; Ubuntu (direct entry) booted 18:52:46
      with grubenv still `saved_entry=arch-lts` → the LTS entry most likely failed and Ubuntu was picked from the
      menu. The error was unreadable (next step). To retry after the colour fix.
47. **Unreadable text after the light Master GRUB** (user). What runs after GRUB (shim, MokManager, systemd-stub/EFI
    stub, firmware) prints light text and does not repaint the light background. A `dark` function called in every
    entry was tried (QEMU OK, `d1-*.png`) but replaced at the user's choice by the simpler fix: **no light theme; only
    `background_color "#333333"` with GRUB's default colours.** QEMU: menu and a failed entry's errors readable
    (`logs/screens/qemu-oneshot-20261122/g1-*.png`), PK/KEK/db unchanged. ESP grub.cfg will be `4b5f0a21…`. Step 44's
    light look is gone.
48. **Arch LTS: fallback UKI dropped, LTS rebuilt as an autodetect UKI** (2026-11-22).
    - Real HP, `prodesk-reboot arch-lts` twice: blank screen for a while, then the menu / normal Arch came up; the
      journal has no LTS boot at all. The 243 MB `arch-linux-lts-fallback.efi` (`-S autodetect` + `kms` hook = every
      module and firmware file; `/usr/lib/firmware` is 446 MB: nvidia 106, intel 128, mediatek 38, amdgpu 29 MB) is
      the suspect (slow load over USB, then a failure; not proven). Cause = the fallback build, not linux-lts.
    - User removed linux-lts (19:17) and the leftover files; then decided to keep LTS as a normal autodetect UKI:
      preset `default_uki=/var/lib/uki-staging/arch-linux-lts.efi`, Master GRUB entry "Arch Linux (LTS)" (`arch-lts`,
      `\EFI\arch\arch-linux-lts.efi`), `prodesk-reboot arch-lts`; `arch-install.sh`/HANDOFF updated.
    - Arch 19:21: preset written first (so pacman's install hook keeps it), `pacman -S linux-lts` (6.18.64-1) built the
      UKI with ukify and the post hook signed it: `uki-sign: /efi/EFI/arch/arch-linux-lts.efi signed (6c41c99b…)`.
    - Ubuntu: ESP `\EFI\arch` = `arch-linux-lts.efi` 42,536,912 bytes + `arch-linux.efi` (fallback file gone). QEMU
      (`SAVED_ENTRY=arch-lts`, `lts-*.png`): LTS UKI reaches the Arch initrd (waits for the root, as expected), grubenv
      unchanged, PK/KEK/db unchanged. ESP grub.cfg will be `d1159d2a…`.
    - QEMU over SSH needs /dev/kvm: Ubuntu grants it by ACL only to the logged-in desktop user (it was gdm-greeter after
      a reboot) → user added umireon to the `kvm` group.
    - Deployed (ESP grub.cfg `d1159d2a…`), Ubuntu prodesk-reboot reinstalled; `prodesk-reboot arch-lts` → **Arch up on
      6.18.64-1-lts at 19:32**, stub `/EFI/arch/arch-linux-lts.efi`, Secure Boot enabled, no failed units, only the
      known harmless err lines. LTS works.
49. **Debian 13 and 14: plan and install script** (2026-11-22, user: both releases must be checked on the real
    machine; KDE Plasma; 100 GB each).
    - `scripts/debian-install.sh <trixie|forky> lv|base|config|desktop|mount|umount` (sudo, from Ubuntu): LV `trixie` /
      `forky` (100G, ext4, label = LV name), `mmdebstrap --variant=important` of trixie (+ -updates, -security) /
      forky (testing), main contrib non-free non-free-firmware, release signatures checked with Ubuntu's
      `debian-archive-keyring`. Base: linux-image-amd64, firmware-linux, intel-microcode, lvm2, initramfs-tools,
      network-manager, openssh-server, efibootmgr, mokutil, locales, JIS keyboard. **No boot loader**: a setup hook pins
      `grub* shim* systemd-boot* refind*` to -1 before anything is installed; the ESP is never mounted in the chroot.
      Config: fstab (root by UUID, ESP at /boot/efi `noauto,x-systemd.automount,umask=0077`), hostname
      `prodesk-trixie` / `prodesk-forky` (user's choice), Asia/Tokyo, en_US + ja_JP, user umireon (sudo), root locked, the Mac's SSH key, password
      SSH login off, prodesk-reboot. Desktop: task-kde-desktop, sddm, fcitx5-mozc, Noto CJK/emoji, Syncthing (user
      unit + linger).
    - Master GRUB entries `trixie`, `trixie-old`, `forky`, `forky-old` ("Debian 13 (trixie)", "Debian 14 (forky, testing)"):
      `set root=(lvm/vg_multiboot-<codename>)`, `linux /vmlinuz root=/dev/mapper/vg_multiboot-<codename> ro quiet`, `initrd /initrd.img` (Debian keeps these symlinks
      in `/`). Debian kernels are signed by Debian, trusted by the Debian shim's built-in key → no MOK step.
      prodesk-reboot knows the new ids. Mac `~/.ssh/config`: `prodesk-trixie` / `prodesk-forky` with their own known_hosts files.
    - Debian 13 `lv` (UUID 530e093d-1775-4692-a6a1-b0eb8557bc02) and `base` (mmdebstrap 89.5 s): kernel
      `linux-image-6.12.117+deb13-amd64` (signed), `/vmlinuz` → `boot/vmlinuz-6.12.117+deb13-amd64`, `/initrd.img` likewise;
      signer `CN=Debian Secure Boot Signer 2022 - linux` ← `CN=Debian Secure Boot CA`.
    - Naming (user): hosts, LVs, mount points, GRUB ids and SSH aliases use the codenames. The already created LV
      `debian13` (base system) is removed instead and everything redone as `trixie` (user's choice).
    - While removing it: `umount -R /var/tmp/debian13` → `dev/pts: target is busy`. An orphaned (PPID 1) `apt-get -y
      install task-kde-desktop …` of an earlier `13 desktop` run was still working in that chroot, and a package
      script had **started udevd inside the chroot** (no policy-rc.d). Script fixed: mount_all writes a policy-rc.d
      (`exit 101`) so no service starts in the chroot; /dev is one `--rbind` + `--make-rslave`; umount refuses while
      processes run inside, removes the policy-rc.d and does `umount -R`.
    - Redo as `trixie` after a reboot (old LV removed). `base` printed `W: No zstd in /usr/bin:/sbin:/bin, using gzip`
      (initramfs-tools compresses with zstd by default; `--variant=important` has no zstd). `zstd` added to BASE_PKGS;
      `config` installs it if missing and runs `update-initramfs -u -k all`.
    - trixie `config` + `desktop` done (checked from Ubuntu): hostname prodesk-trixie, task-kde-desktop, sddm,
      fcitx5-mozc, Noto CJK, syncthing (user unit + linger), zstd, openssh-server, network-manager installed; **no
      grub/shim/systemd-boot package**; default target graphical; `/vmlinuz`, `/initrd.img` → 6.12.117+deb13-amd64;
      initrd 89 MB (`MODULES=most` + KDE's plymouth; Ubuntu's is 43 MB) → maybe `MODULES=dep` later.
    - Master GRUB build `5f2d071c…` with the Debian entries; QEMU (`SAVED_ENTRY=trixie`): "Debian 13 (trixie)" is the
      default, fails with `no server is specified` (no LV in the VM, `(lvm/…)` does not exist there), menu fine.
    - Deployed (ESP grub.cfg `5f2d071c…`), `prodesk-reboot trixie` → **Debian 13 up at 20:19** straight from Master
      GRUB: `BOOT_IMAGE=/vmlinuz root=/dev/mapper/vg_multiboot-trixie ro quiet`, kernel 6.12.117+deb13-amd64, Secure
      Boot enabled, lockdown integrity, `systemctl is-system-running` = running, no failed units; sddm, NetworkManager,
      ssh, Syncthing active; policy-rc.d gone; kernel 3.6 s + userspace 20.5 s.
    - Syncthing 1.29.5: device `prodesk-trixie`, default folder removed, Workspaces shared with macmini and
      macbook (both sides), 398/398 files synced. Workspaces/README.md updated.
    - forky `lv`/`base`/`config`/`desktop` done (checked from Ubuntu): hostname prodesk-forky, sources `forky main
      contrib non-free non-free-firmware`, same packages as trixie, no boot loader package, kernel 7.3.4+deb14-amd64
      signed by `Debian Secure Boot Signer 2022 - linux` ← Debian Secure Boot CA, initrd 101 MB.
    - `prodesk-reboot forky` → **Debian 14 up at 20:38** from Master GRUB (`BOOT_IMAGE=/vmlinuz
      root=/dev/mapper/vg_multiboot-forky ro quiet`), kernel 7.3.4+deb14-amd64, Secure Boot enabled, lockdown integrity,
      system running, no failed units, sddm/NetworkManager/ssh/Syncthing active; kernel 3.4 s + userspace 9.9 s.
      Syncthing: `prodesk-forky`, Workspaces shared with macmini and macbook, 398/398 synced.
    - **Both Debian releases verified on the real machine.**
50. **forky: smaller initrd with `MODULES=dep`** (2026-11-22). Root path on the HP: xhci_pci/xhci_hcd → uas
    (+usb_storage) → sd_mod → dm_mod → ext4. `cups-browsed` disabled (user prints nothing; it was the only boot-time
    user of network-online.target, so NetworkManager-wait-online's 5.3 s were on the critical chain). forky has one
    kernel only (`.old` links = same files) → backup `/boot/initrd.img-7.3.4+deb14-amd64.most` first.
    `/etc/initramfs-tools/conf.d/90-multiboot-dep` = `MODULES=dep`; `/etc/initramfs-tools/modules` += xhci_pci xhci_hcd
    uas usb_storage sd_mod dm_mod ext4 (so the USB path stays even if dep misdetects). `update-initramfs -u`:
    **101,556,838 → 25,801,664 bytes**, 466 files, 55 modules, no firmware; all of the above + jbd2 + LVM present.
    Recovery if it fails: Master GRUB `e` on the entry, `initrd /boot/initrd.img-7.3.4+deb14-amd64.most`.
    - Boot 21:14 OK: `systemd-analyze` kernel 3.3 s (was 3.4) + **userspace 2.8 s (was 9.9)**; graphical.target at
      2.5 s; NetworkManager-wait-online is off the critical chain; system running, no failed units, no err lines.
      (The GRUB-side time to read the initrd is not measured by systemd on Debian: no stub/loader timestamps.)
    - Made repeatable as `scripts/initrd-slim.sh` (sudo, on Ubuntu/Debian): `.most` backups, the conf.d file, the
      modules list (idempotent), cups-browsed disabled, `update-initramfs -u -k all`, then checks each module is in
      every initrd or built in (names matched with - or _) and LVM is present. Its check passes on forky.
51. **Debian: `sudo prodesk-reboot` → "command not found"** (forky, user). Debian 14's `/etc/sudoers` has
    `secure_path="/usr/sbin:/usr/bin:/sbin:/bin"` (no `/usr/local/*`; Ubuntu's default includes them). A Cmnd_Alias would
    not help (sudo resolves the name through secure_path first). Chosen (user): keep Debian's secure_path and use a shell
    alias `prodesk-reboot='sudo /usr/local/sbin/prodesk-reboot'` in `~/.bashrc`. Also, as Debian 14's sudoers asks
    (`%sudo ALL` may become optional, Bug#1136732): `/etc/sudoers.d/zz_group_sudo` = `%sudo ALL=(ALL:ALL) ALL`.
    `debian-install.sh config` writes both.
52. **trixie: same treatment** (2026-11-22): alias + zz_group_sudo, `initrd-slim.sh` → initrd **89,026,519 →
    23,866,971 bytes** (`.most` kept), cups-browsed disabled; reboot 21:24 OK: kernel 3.3 s + **userspace 2.9 s (was
    20.5 s on the first boot)**, graphical.target 2.6 s, system running, no failed units; initrd check passes.
53. **Ubuntu 26.04 builds its initrd with dracut, not initramfs-tools.** `update-initramfs` belongs to the dracut
    package (wrapper); `/etc/initramfs-tools/*` is left over from initramfs-tools-core and ignored. The first run of
    initrd-slim.sh therefore only rebuilt a generic dracut image (43,577,701 → 47,303,158 bytes; `.most` = the
    original) and disabled cups-browsed. Boot before the dracut fix (21:26, still the old initrd): firmware 12.4 +
    loader 9.3 + kernel 0.7 + initrd 2.0 + userspace 10.3 s; critical chain now via docker.service → network-online.
    Script fixed: detects dracut and writes `/etc/dracut.conf.d/90-multiboot.conf` (`hostonly="yes"`,
    `hostonly_cmdline="no"`, `add_drivers+=" xhci_pci xhci_hcd uas usb_storage sd_mod dm_mod ext4 "`), removes its
    initramfs-tools leftovers, checks with `lsinitrd`.
    - Rerun on Ubuntu 21:31: dracut config in place, initramfs-tools leftovers gone, but the image stays 47,308,628
      bytes (46M): it is mostly userspace that hostonly cannot drop (systemd incl. pcrextend/ask-password, i18n,
      plymouth with cairo/harfbuzz/fonts, LVM, libcrypto/gnutls/tss2/curl, Rust coreutils multicall 11.8 MB);
      hostonly only cut e.g. the AMD microcode (early cpio holds GenuineIntel.bin only). User: 46 MB is small enough,
      keep it as is (hostonly config stays). Docker's wait for network-online also stays (Ubuntu runs many things).
      Booted with it at 21:34: firmware 10.8 + loader 9.4 + kernel 0.7 + initrd 2.1 + userspace 10.7 s, running, no failures.
54. **Windows → Linux switch: `scripts/prodesk-reboot.ps1`** (2026-11-22; written, not yet run on Windows). The user
    boots Windows normally, so BootOrder keeps Windows first. Elevated PowerShell: `.\prodesk-reboot.ps1 <menu id>
    [-NoReboot]` | `sandisk` | `status`. Finds the SanDisk ESP (SanDisk disk, ESP type, grub.cfg header) through its
    `\\?\Volume{…}\` path, or a drive letter assigned for the run and removed again; writes the 1024-byte grubenv
    (`saved_entry=<id>`, checked against grub.cfg) with .NET file calls; sets UEFI BootNext with
    `bcdedit /set {fwbootmgr} bootsequence {id}` of the firmware entry described `SanDisk Extreme SSD*` (bcdedit labels
    are localized: blocks are matched by GUID + description); `Restart-Computer`. Windows' BootOrder and its own BCD
    entries are untouched (BitLocker not involved). Parses with pwsh 7 (macOS); bcdedit parsing tested on sample text.
    - Windows Syncthing pre-registered as `prodesk` on macbook and macmini and shared Workspaces, so the
      script reaches Windows once it accepts the Macs / folder there.
    - On Windows (user accepted; SSH `prodesk` works, the session is elevated): Syncthing device name `prodesk`,
      Workspaces `~/Syncthing/Workspaces` shared with macmini and macbook; script synced (sha256 matches).
      `prodesk-reboot.ps1 status` (with `-ExecutionPolicy Bypass`; policy is Undefined = Restricted): ESP found as
      `\\?\Volume{b8bcc47e-27b5-4309-acff-9d21ed460c89}\` (= the ESP partition GUID, no drive letter needed), GRUB
      default `ubuntu`. `bcdedit /enum firmware` (Japanese headings, English field names): SanDisk entry
      `{<redacted>}` "SanDisk Extreme SSD <redacted>".
    - **Real switch works:** Windows `prodesk-reboot.ps1 trixie` → Debian 13 up at 21:49 without F9 (BootCurrent 0003,
      BootNext consumed, BootOrder still 0004,0003,0001,0002, Secure Boot enabled, `BOOT_IMAGE=/vmlinuz … trixie`).
      Every OS can now switch to every other one with one command.
    - `scripts/prodesk-profile.ps1`: profile snippet defining `prodesk-reboot` (runs prodesk-reboot.ps1; if the shell is
      not elevated, starts an elevated Windows PowerShell via UAC, kept open for status/-NoReboot). Dot-sourced from the
      PS 5.1 and PS 7 profiles; needs `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` (Restricted blocks profiles).
      Set up by the user on Windows (CurrentUser RemoteSigned + profile line); `prodesk-reboot status` works.
55. **prodesk-reboot without a password on Linux** (2026-11-22, user: for unattended switching). On Ubuntu, trixie,
    forky and Arch: `/etc/sudoers.d/20-prodesk-reboot` = `umireon ALL=(root) NOPASSWD: /usr/local/sbin/prodesk-reboot`
    (checked with `visudo -c -f` before installing it, mode 0440). Only the root-owned copy in /usr/local/sbin is
    allowed (not the Syncthing copy, which umireon can edit); sudo's env_reset drops ESP_DIR; the script itself rejects
    unknown targets. Over SSH the reboot is refused while another session is logged in (the SSH session itself
    counts), so unattended use is `sudo -n /usr/local/sbin/prodesk-reboot <id> --force`. `debian-install.sh config`
    writes the file too.
56. **Master GRUB timeout 5 → 3 s** (2026-11-22, user). Build `85abb947…`; QEMU (`SAVED_ENTRY=arch`): Arch initrd
    reached, grubenv and PK/KEK/db unchanged. Deployed (ESP grub.cfg `85abb947…`, manifest same). (Ubuntu already has 20-prodesk-reboot: `sudo -n` works.)
57. **First unattended switch** (user asked): over SSH `sudo -n /usr/local/sbin/prodesk-reboot trixie --force` on
    Ubuntu → trixie up at 22:00:46 (6.12.117+deb13, system running). trixie has no 20-prodesk-reboot yet.
58. **NOPASSWD rule ignored on trixie.** `sudo -n /usr/local/sbin/prodesk-reboot` still asked for a password: sudo
    reads /etc/sudoers.d in name order and the last matching rule wins, so `zz_group_sudo` (`%sudo … ALL`, read after
    `20-prodesk-reboot`) overrode the NOPASSWD rule (Ubuntu has no zz_group_sudo, so it worked there). The attempted
    switch to forky therefore did nothing (trixie stayed up; my wait loop had to be interrupted). Fix: name the file
    `zz_prodesk-reboot` on Debian (sorts after zz_group_sudo); `debian-install.sh` changed accordingly.
    trixie renamed (user) → `sudo -n … status` works; switch trixie → forky over SSH: forky up 22:04:23 (7.3.4+deb14,
    running). forky: zz_prodesk-reboot added (user), `sudo -n … status` works. Arch: still to do.
    Switch forky → Arch over SSH: Arch up 22:07:19 (7.3.5-arch1-1, running).
    Arch: zz_prodesk-reboot added (user), `sudo -n … status` works → all four Linux systems switch unattended.
59. **Fedora Workstation 45 (GNOME): plan, CA, install script** (2026-11-22, user: 150 GB, GNOME = closest to the
    standard Fedora). Current release from `registry.fedoraproject.org/fedora:latest` = 45 (46 is a prerelease).
    - Fedora CA from Fedora's `shim-x64-16.1-7` (rpm signature OK; shim signed by Microsoft UEFI CA 2023):
      `.vendor_cert` 1119 bytes → `mok/fedora/fedora-ca.cer`, `CN=fedoraca, OU=Fedora Secure Boot CA 20200709`, SHA1
      `2B:B0:10:E2:4D:94:C6:32:24:58:89:BA:AA:9E:D0:F3:D5:EF:1F:68`, valid to 2037. No shim we run carries it → the
      mokutil SKIP issue (step 43) does not apply.
    - Fedora 45 kernel-install: grub2-common's `20-grub.install` puts `/boot/vmlinuz-VER`, dracut `/boot/initramfs-VER.img`,
      BLS in `/boot/loader/entries` (root LV only); it needs a machine id. Master GRUB cannot read BLS →
      `scripts/fedora-kernel-symlinks.install` (as `/etc/kernel/install.d/99-multiboot-symlinks.install`) keeps
      `/boot/vmlinuz`, `/boot/initramfs.img` (+ `.old`) on the newest/previous kernel (tested with fake files).
    - `scripts/fedora-install.sh lv|base|config|mount|umount`: LV `fedora` 150G ext4; base = official Fedora container
      (Docker on Ubuntu, `--privileged`), `dnf --installroot --use-host-config` of `@workstation-product-environment`,
      kernel, lvm2, openssh-server, efibootmgr, mokutil, langpacks-ja, ibus-mozc, Noto CJK, syncthing; excluded
      `grub2-efi* grub2-pc* shim* systemd-boot*` (also as a libdnf5 drop-in for later updates); `BOOT_ROOT=/boot` in
      `/etc/kernel/install.conf`; dracut `hostonly="no"` for the first initrd (built inside the container) + the USB/LVM
      drivers; `/.autorelabel` for SELinux. config: fstab, hostname `prodesk-fedora`, JIS, user umireon (wheel), root
      locked, Mac SSH key + hardening, prodesk-reboot + alias + `zz_prodesk-reboot`, presets, sshd, graphical target,
      Syncthing user unit + linger.
    - Master GRUB entries `fedora`, `fedora-old` ("Fedora 45"): `set root=(lvm/vg_multiboot-fedora)`,
      `linux /boot/vmlinuz root=/dev/mapper/vg_multiboot-fedora ro rhgb quiet`, `initrd /boot/initramfs.img`;
      prodesk-reboot (sh, ps1) know the ids. Not deployed yet.
60. **`scripts/deploy-prodesk-reboot.sh`** (user's idea): installs the workspace's prodesk-reboot as
    `/usr/local/sbin/prodesk-reboot` (root:root 755) on every Linux LV (ubuntu trixie forky arch fedora) from the running
    one: in place for itself, the others mounted under `/run/prodesk-deploy/<lv>` (skipped if mounted elsewhere);
    SELinux label `system_u:object_r:bin_t:s0` set where SELinux is enabled (Fedora; via python3, Ubuntu has no
    setfattr); verifies the hash and reports whether the sudo rule file exists. Windows uses the .ps1 from Syncthing.
61. **Fedora base done** (22:49, user ran lv + base): kernel 7.3.4-300.fc45 signed `CN=kernel-signer, OU=Fedora Secure
    Boot Signer` ← `fedoraca` (sbverify with mok/fedora/fedora-ca.cer OK); no /usr/lib/efi (no shim, no grub2-efi);
    symlinks made by the plugin; BLS entries in /boot/loader/entries; `.autorelabel` present. But the generic initrd is
    **243 MB**, plus a 243 MB rescue image (dracut-config-rescue). Script changed for next time: `hostonly="yes"`,
    `hostonly_cmdline="no"` + the USB/LVM drivers from the start (built on this same PC), dracut-config-rescue excluded,
    new `initrd` step to fix an existing base. User's choice: boot it as it is first and fix the initrd in Fedora
    (a GRUB `initrd` load is not shim-verified like the 243 MB Arch UKI was, so it may just be slow).
    - Master GRUB build `a6a5c63a…` with "Fedora 45"; QEMU: menu shows it as default (`saved_entry=fedora`), PK/KEK/db
      and grubenv unchanged. Not deployed yet.
62. **Fedora first boot: SELinux denials everywhere** (photo: `systemd[1]: Unable to fix SELinux security context of
    /dev/ttyN …: Permission denied`, "Too many messages being logged to kmsg"). Kernel and systemd were up
    (hostname prodesk-fedora), but the root fs had no SELinux labels (installed from Ubuntu) and Fedora boots enforcing,
    so systemd runs in the wrong domain and `.autorelabel` cannot run. Recovery: boot once with `enforcing=0` added in
    Master GRUB (`e` on the entry) → autorelabel → reboot. Script fixed: `config` labels the tree with Fedora's
    `setfiles -F … file_contexts /` in the chroot (xattrs written as-is on Ubuntu, which has no SELinux LSM) instead of
    relying on `.autorelabel`.
63. **Fedora 45 up** (22:57 after the `enforcing=0` relabel boot): GNOME login screen, `getenforce` = Enforcing,
    Secure Boot enabled (kernel accepted under the enrolled Fedora CA), system running, no failed units,
    `BOOT_IMAGE=/boot/vmlinuz`; only grub2-common/-tools(-minimal) installed (no shim/grub2-efi); prodesk-reboot labelled
    `bin_t`, password-free sudo works. Timing with the 243 MB initrd: firmware 15.7 + loader 11.3 + kernel 0.9 +
    initrd 3.6 + userspace 14.6 s. (BootNext 0003 was still set at that moment.)
    - Syncthing 2.1.7: `prodesk-fedora`, Workspaces shared with macmini and macbook; connected to macbook,
      413/413 synced. macmini side not added: `ssh macmini` now fails ("Host key verification failed"; no known_hosts
      entry for 192.0.2.37 any more, server key SHA256:<redacted>).
      User re-registered the Mac mini in known_hosts → Fedora added there too; Fedora connected to both Macs.
    - initrd (user, in Fedora): dracut `hostonly="yes"`, `hostonly_cmdline="no"`, USB/LVM drivers; dracut-config-rescue
      removed and excluded, rescue kernel/initrd/BLS entry deleted; `dracut -f --regenerate-all` → **243,235,300 →
      56,788,874 bytes**. Reboot (user OK) 23:02: firmware 11.1 + **loader 7.8 (was 11.3)** + kernel 0.9 + initrd 3.6 +
      userspace 9.5 s, Enforcing, running, no failed units.
64. **Mac Shortcut "ProDesk OS 切り替え"** (2026-12-04, user: switch from the Mac, one shortcut with a menu).
    - `scripts/prodesk-switch <id>|windows|status` (Mac): finds the running OS by trying `prodesk` (Windows) and
      `prodesk-{ubuntu,trixie,forky,fedora,arch}` with BatchMode (only the running OS's host key matches), then runs
      `sudo -n /usr/local/sbin/prodesk-reboot <id> --force` (Linux) or `prodesk-reboot.ps1 <id>` (Windows; an admin's
      OpenSSH session is already elevated: IsInRole(Administrator) = True). `windows` from Windows does nothing.
    - `scripts/make-prodesk-shortcut.sh`: writes the shortcut plist (List → Choose from List → Run Shell Script
      calling prodesk-switch by absolute path → Show Result), `shortcuts sign --mode anyone`, opens it for import.
    - Checked from the Mac (Windows running): `prodesk-switch status` → ESP found, GRUB default `fedora`; bad target →
      usage, exit 2. **Not yet run:** a real switch, and any Linux → switch through this script (Fedora's sudo rule
      not confirmed).
65. **Monitor input via DDC/CI** (2026-12-04, user: the Dell on DP should switch itself from HDMI to DP; the Mac
    mini on HDMI is plugged in only sometimes, so the switch has to come from the ProDesk). Monitor: DELL S2721Q
    (serial <redacted>, 2021), DDC/CI on, seen on Arch as `card1-DP-1` = `/dev/i2c-4`, VCP 2.1. VCP 0x60 values:
    `0x0f` DisplayPort-1, `0x11` HDMI-1, `0x12` HDMI-2. On Arch `ddcutil` works without sudo.
    - Test from Arch over SSH: `setvcp 60 0x11` → getvcp HDMI-1 after 6 s; then `setvcp 60 0x0f` **from the DP side
      while HDMI-1 was shown** → rc 0, getvcp DisplayPort-1. So DP accepts the input switch even when inactive.
      User: ProDesk picture back on screen; HDMI had nothing plugged in (no-signal HDMI; not yet tried with the Mac
      mini showing on HDMI).
    - Same test with the Mac mini plugged into HDMI (monitor's input auto-select is **off** on purpose, so a brief
      signal drop does not flip the input): HDMI-1 for 8 s, then `setvcp 60 0x0f` from DP → rc 0, DisplayPort-1.
      User: worked on screen.
66. **Mac Shortcut "ProDesk 画面切り替え"** (2026-12-04). User: not at boot by the Linux systems; the controlling
    host decides, because OS switches rarely coincide with picture switches (often the ProDesk works in the
    background while the monitor shows the Mac mini).
    - `scripts/prodesk-ssh.sh`: running-OS detection shared by `prodesk-switch` (refactored onto it) and the new
      `scripts/prodesk-display dp|hdmi1|hdmi2|status` (Mac). Linux: `ddcutil setvcp 60 <v> && ddcutil getvcp 60` as
      the user. Windows: `monitor-input.ps1 -Request <v>|status` over SSH writes `%LOCALAPPDATA%\prodesk-monitor\
      request.txt`, starts the scheduled task "ProDesk monitor input" (registered on first use: interactive logon,
      limited, `conhost --headless powershell … -Serve`) which runs the DDC in the desktop session and writes
      result.txt; 15 s timeout (nobody logged on → error).
    - `make-prodesk-shortcut.sh os|display`; menu: ProDesk (dp), Mac mini (hdmi1), HDMI-2 (hdmi2), status.
    - Tested from the Mac on Arch: `status` and `dp` → DisplayPort-1 (1.1 s), bad arg → usage; `prodesk-switch
      status` still works after the refactor. **Not yet run:** the Windows path (task registration, dxva2), the other
      Linux systems (ddcutil installed? i2c access as the user?), the Shortcut itself.
    - `scripts/monitor-input.ps1` (Windows, dxva2 Get/SetVCPFeature) written, not run yet (needs an interactive
      desktop session; SSH sessions have no monitor handles).

67. **RTC unified to UTC** (2026-12-07, user: the RTC is UTC in some OSes and local time in others).
    - Linux: all UTC. Arch checked live (`/etc/adjtime` = UTC, `RTC in local TZ: no`); Ubuntu: no `/etc/adjtime`, booted 06:49 JST → `RTC in local TZ: no`, RTC 21:49:26 = Mac UTC 21:49:26;
      trixie/forky have no `/etc/adjtime` (debootstrap), Fedora's has only 2 lines (no `UTC`/`LOCAL` line, from the
      dnf installroot) → systemd default UTC. Booted each afterwards (06:37–06:39 JST): `RTC in local TZ: no` and
      `/sys/class/rtc/rtc0` = UTC (21:37:57 / 21:38:33 / 21:39:21, matching the Mac's UTC within 1 s) on all three.
    - Windows was the odd one: no `RealTimeIsUniversal`, Kernel-General event 1 "RTC time is UTC: false", and w32time
      stopped (Manual) → Windows showed 21:26 JST at 06:26 JST (9 h behind), never corrected.
    - Fix on Windows (over SSH, elevated): `HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation`
      `RealTimeIsUniversal` QWORD 1; started w32time, `w32tm /config /manualpeerlist:time.windows.com,0x9
      /syncfromflags:manual /update`, `/resync /force` → 06:26 JST. w32time StartType left Manual (changed below).
    - Verified: the first shutdown after the change still wrote local time (RTC 06:27 while UTC 21:27); Arch's NTP sync
      rewrote it to UTC (21:28). Then Windows booted with w32time stopped → UTC 21:28:52 correct from the RTC alone;
      back to Arch → RTC 21:31:50 = UTC 21:31:49 before NTP sync. Windows ↔ Linux no longer shift the clock.
    - All Linux systems: system time matched the Mac's UTC within 1 s at boot, Asia/Tokyo everywhere.
    - w32time **Automatic** (user, 06:52 JST): `Set-Service w32time -StartupType Automatic` (triggers kept: domain
      join, custom event); `/resync /force` → synced from time.windows.com (20.43.94.199), stratum 5. After a Windows
      restart (up 06:53) w32time was Running by itself, but source "Local CMOS Clock": the boot-time poll of
      time.windows.com was pending (network probably not up yet) with the next try ~16,000 s later (NtpClient
      `SpecialPollInterval` 16384 s, Windows default). Clock still correct from the RTC (21:53:35 = Mac UTC).
    - **NTP sync at boot** (user): `scripts/w32time-boot-sync.ps1` registers the scheduled task "ProDesk NTP sync at
      boot" (SYSTEM, at startup, `w32tm /resync` every 15 s up to 20 tries; command inline in the task, not a path into
      the user-writable Syncthing folder; `-Remove` unregisters). Registered 07:07 JST (Syncthing had to deliver the
      file first; hash `b16273fd…` checked on both sides); manual run → result 0, source time.windows.com. Restart:
      boot 07:08:00 → task 07:08:10, result 0 → last sync 07:08:21, source time.windows.com,9.

68. **Release verification boots** (2026-12-15).
    - Added dedicated GRUB entries for Ubuntu, Debian trixie and forky, Fedora, and Arch.
    - The Arch entry uses a separate signed UKI built by a mkinitcpio preset.
    - Verified desktop startup and OBS recording on all five systems, then confirmed that
      normal boot entries still reached the login screen.

## Next steps (as of 2026-11-22 18:45 JST)

Done: Ubuntu, Arch (TPM-signed UKIs), Master GRUB menu with persistent default + `prodesk-reboot`, Ubuntu booted
directly by Master GRUB (Canonical CA in MOK), SSH and Syncthing on both Linux systems.

1. ~~Deploy `esp/README.txt`~~ — done 18:4x JST (ESP README `bbc8d070…`, whole ESP matches the manifest).
2. ~~Arch: reinstall `/usr/local/sbin/prodesk-reboot`~~ — done (step 45).
3. ~~Arch: `sudo mkinitcpio -P` re-sign check~~ — works (step 46). LTS: see step 48.
4. ~~Arch: KDE Plasma~~ — installed by the user (checked 18:5x: plasma-meta 6.8, sddm enabled, Wayland session `KDE`,
   mesa/vulkan-intel/intel-media-driver, pipewire + wireplumber running, Noto incl. CJK/emoji, fcitx5 + mozc running).
5. ~~Real Debian~~ — Debian 13 trixie and 14 forky installed and booted (step 49).
6. ~~Windows~~ — Syncthing `prodesk` shares Workspaces with both Macs; Windows → Linux switch via prodesk-reboot.ps1 (step 54).
7. ~~Optional speed-ups~~ — done for Debian (steps 50-52), Ubuntu kept at 46 MB (step 53). BootOrder stays with
   Windows first: the user boots Windows normally (2026-11-22).

### Earlier next steps (history)

1. ~~Re-write the SanDisk with the systemd-boot image~~ — done 11:07, format verified 11:27.
2. First real boot: F9 → SanDisk. **Pass condition:** no `dxe_update_mem_attrs` message, systemd-boot menu appears
   (entries: MokManager, Reboot Into Firmware Interface).
   Then MokManager entry → press a key within 10 s → Enroll key from disk → ESP → `mok` →
   `microsoft-uefi-ca-2023.cer` → Continue → Yes; again for `multiboot-mok.cer` → Reboot.
3. ~~Install Ubuntu~~ — done (step 15). Next: reboot, F9 → SanDisk → systemd-boot → "Ubuntu" entry; check it boots
   under Secure Boot (Debian shim → systemd-boot → Ubuntu shim → Ubuntu GRUB, not yet tested on any machine).
   Original plan: Install Ubuntu 26.04.1 from the KIOXIA: create its LV in `vg_multiboot` (partition 3), existing ESP as `/boot/efi` (**do not format**).
   Do not enable "removable media path" for GRUB. Afterwards add `\loader\entries\ubuntu.conf`.
4. Then Debian, Arch.
5. ~~Enroll the YubiKey MOK certificate (step 18)~~ — done 2026-11-22 before 10:01 JST with
   `sudo mokutil --import mok/yubikey/yubikey-mok.cer` on Ubuntu → reboot → MokManager → Enroll MOK.
   `mokutil --list-enrolled` shows `CN=ProDesk multiboot MOK (YubiKey)` SHA1 `C1:36:D1…A2:60`; Ubuntu booted again
   with Secure Boot enabled. MokList now: Canonical CA, Ventoy CA, old `ProDesk multiboot MOK` ×2,
   `Microsoft UEFI CA 2023` ×2, YubiKey MOK ×1.
   - 10:27 JST: `mokutil --delete mok/MOK.cer \mok\microsoft-uefi-ca-2023.cer` → MokManager "Delete MOK" removed
     **all** matching entries (both copies of each). MokList now: Canonical CA, Ventoy CA, YubiKey MOK.
     Old MOK key is retired: delete the plaintext `~/.secureboot/multiboot-mok/MOK.key` in WSL.
   - ~10:37 JST: `mokutil --import /boot/efi/mok/microsoft-uefi-ca-2023.cer` → Enroll MOK. **Final MokList (one
     each):** Canonical CA `76:A0:92…D2:E0`, Ventoy CA `70:29:E3…21:0F`, YubiKey MOK `C1:36:D1…A2:60`,
     Microsoft UEFI CA 2023 `B5:EE:B4…9E:AA`. Secure Boot enabled, booted via Boot0003 (SanDisk), nothing pending.
   - NVRAM: `Boot0005 Ubuntu` is gone (firmware cleanup); BootOrder `0004,0003,0001,0002`. `Boot0003` = SanDisk
     (HP auto entry, tied to the USB port). One-shot boot: `sudo efibootmgr --bootnext 0003`.
   - ESP cleanup prepared (2026-11-22): `\mok\multiboot-mok.cer` (old key, = `mok/MOK.cer`) is replaced by
     `\mok\multiboot-mok-yubikey.cer` (= `mok/yubikey/yubikey-mok.cer`); `esp/README.txt` and `esp/manifest.sha256`
     updated (only those two manifest lines change). Apply with `sudo bash scripts/update-esp-mok.sh` (checks the ESP
     against the old manifest first, then against the new one). `build-esp.sh` no longer creates a software MOK key;
     it copies the YubiKey certificate after checking its SHA1. Also fixed a broken line in `build-esp.sh` (the
     backup `cp -r` and the README `tr` had been joined into one line, so a rebuilt image would have had no README).
     **Applied 10:41 JST**: script printed OK; re-checked afterwards: all 13 manifest entries OK, ESP manifest = workspace
     `esp/manifest.sha256`, `\mok` holds only `microsoft-uefi-ca-2023.cer` and `multiboot-mok-yubikey.cer`.
     As before, the esp.img hash in `write-esp.ps1` does not match the disk; rebuild before re-running it.
6. Install Arch: see `HANDOFF-arch.md` (step 30). (The old `\loader\entries\arch.conf` plan is obsolete: GRUB
   menuentry instead. The old MOK and the duplicate MS 2023 entry were already removed in step 5.)

## Cleanup when finished

- Remove Hyper-V Administrators membership: `Remove-LocalGroupMember -SID S-1-5-32-578 -Member $env:USERNAME` (elevated).
- Delete test VM: `Remove-VM esptest2 -Force` (old `esptest` already removed); build dir `C:\Users\umireon\multiboot-build`
  (keep `esp-out` if you want the image).
