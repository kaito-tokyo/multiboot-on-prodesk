# multiboot-on-prodesk

Notes, scripts and boot configuration for multibooting an **HP ProDesk 400 G4 DM** from an external USB SSD
with **Secure Boot ON** — on firmware that cannot receive the 2023 Microsoft UEFI certificates.

The SSD holds Ubuntu, Debian 13 / 14, Fedora and Arch Linux side by side; the internal NVMe keeps Windows 11
(BitLocker) untouched.

## The problem

The ProDesk G4's `db` contains only *Microsoft Corporation UEFI CA 2011*, and Windows reports the 2023 certificate
update as blocked by a known firmware issue (event 1802, `Firmware_KI_7`). Newer shims signed only by the 2023 CA
therefore do not start, and rEFInd's unaligned `.sbat` section makes Debian's shim 16.1 stop on this firmware.

## The solution (current)

```
firmware db (MS UEFI CA 2011)
 └ \EFI\BOOT\BOOTX64.EFI    Debian 13 shim 16.1 (signed by MS UEFI CA 2011)
    └ \EFI\BOOT\grubx64.efi "Master GRUB": Debian 13's signed GRUB 2.12
       └ \EFI\debian\grub.cfg  hand-written menu (esp/grub/grub.cfg):
            - Ubuntu: kernel loaded straight from its LV
            - Debian / Fedora: chainload \EFI\<distro>\shimx64.efi
            - Arch: chainload a UKI signed with our own MOK (key in a YubiKey PIV slot or the TPM)
            - MokManager, to enroll Microsoft UEFI CA 2023 and our MOK from \mok
```

All binaries come from signed distribution packages whose chain of trust is checked by
`scripts/fetch-inputs.sh` (Debian archive key → InRelease → Packages.xz → .deb).

## Layout

| Path | Contents |
|---|---|
| [`LOG.md`](LOG.md) | Full, chronological work log: every decision, failure and measurement. Start here. |
| [`HANDOFF-systemd-boot.md`](HANDOFF-systemd-boot.md), [`HANDOFF-arch.md`](HANDOFF-arch.md) | Handoff notes for the systemd-boot phase and the Arch install |
| [`esp/`](esp) | ESP configuration: `grub/grub.cfg`, README placed on the ESP, file manifest |
| [`scripts/`](scripts) | Building/deploying the ESP, per-distro installers, QEMU tests, MOK tools, OS/display switching from the Mac and Windows |
| [`mok/`](mok) | **Public** MOK certificates (YubiKey, TPM, file key) and the vendor CAs used |
| [`inputs/`](inputs) | Pinned hashes, signatures and keys for the third-party inputs (the binaries themselves are fetched) |
| [`autoinstall/`](autoinstall) | Ubuntu autoinstall config |
| [`logs/`](logs) | Deploy manifests, config snapshots and screenshots from real hardware and QEMU |

Main entry points:

- `scripts/fetch-inputs.sh` — download and verify the Debian shim / GRUB / systemd-boot packages into `inputs/`
- `scripts/build-esp.sh`, `scripts/deploy-esp.sh` — build the ESP contents and apply only the changed files, with before/after manifests
- `scripts/qemu-test-esp.sh` — boot the ESP in QEMU/OVMF with Secure Boot and a preloaded MokList
- `scripts/{debian,fedora,arch}-install.sh` (Ubuntu: `autoinstall/`) — install each distro into its own LV
- `scripts/prodesk-switch`, `scripts/prodesk-reboot` — pick the next OS and reboot into it, unattended

## Adapting it

This repository documents one specific machine. Paths, LV names, disk serials and the user name (`umireon`) are
hard-coded in places; read the scripts before running them — several write to disks and to the ESP.

## What is not in this repository

Removed for publication (see `.gitignore`):

- private keys (the file MOK key was only ever stored encrypted; the others live in a YubiKey / TPM),
- third-party binaries (`.deb`, `.efi`, Arch bootstrap tarball) — re-fetch them; their hashes are pinned,
- configs and scripts of abandoned designs (rEFInd, systemd-boot, USB passthrough) and the one-off
  systemd-boot → GRUB migration script (snapshots of the old ESP remain under `logs/` as history),
- raw GPT dumps, the YubiKey attestation certificates, and the signed macOS Shortcuts
  (rebuild them with `scripts/make-prodesk-shortcut.sh`),
- device serial numbers, LAN addresses and an SSH host key fingerprint (shown as `<redacted>` / `192.0.2.x`).

## License

[Apache License 2.0](LICENSE)
