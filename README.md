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
            - Debian / Fedora: load the signed kernel from its LV
            - Arch: chainload a UKI signed with our own MOK (key in a YubiKey PIV slot or the TPM)
            - MokManager, to enroll Microsoft UEFI CA 2023 and our MOK from \mok
```

All binaries come from signed distribution packages whose chain of trust is checked by
`scripts/fetch-inputs.sh` (Debian archive key → InRelease → Packages.xz → .deb).

## Layout

| Path | Contents |
|---|---|
| [`LOG.md`](LOG.md) | Boot design decisions and recorded verification results |
| [`HANDOFF-systemd-boot.md`](HANDOFF-systemd-boot.md), [`HANDOFF-arch.md`](HANDOFF-arch.md) | Handoff notes for the systemd-boot phase and the Arch install |
| [`esp/`](esp) | ESP configuration: `grub/grub.cfg`, README placed on the ESP, file manifest |
| [`scripts/`](scripts) | Building/deploying the ESP, per-distro installers, QEMU tests, MOK tools, OS/display switching from the Mac and Windows |
| [`mok/`](mok) | **Public** MOK certificates (YubiKey, TPM, file key) and the vendor CAs used |
| [`inputs/`](inputs) | Pinned hashes, signatures and keys for the third-party inputs (the binaries themselves are fetched) |
| [`autoinstall/`](autoinstall) | Ubuntu autoinstall config |
| [`logs/`](logs) | Historical manifests, redacted config excerpts and screenshots from hardware and QEMU |

Main entry points:

- `scripts/fetch-inputs.sh` — download and verify the Debian shim / GRUB / systemd-boot packages into `inputs/`
- `scripts/build-esp.sh`, `scripts/deploy-esp.sh` — build the ESP contents and apply only the changed files, with before/after manifests
- `scripts/qemu-test-esp.sh` — boot the ESP in QEMU/OVMF with Secure Boot and a preloaded MokList
- `scripts/{debian,fedora,arch}-install.sh` (Ubuntu: `autoinstall/`) — install each distro into its own LV
- `scripts/prodesk-switch`, `scripts/prodesk-reboot` — pick the next OS and reboot into it, unattended

## Configure your machine

Keep the public checkout and the operational Syncthing workspace separate. The public repository
holds reusable scripts, configuration examples, and verification summaries. Keep machine settings,
rendered boot files, and deployment records in your operational workspace or local build directory.
When bringing a change back to the public repository, copy the reusable change and use example values.

The examples below use a volume group named `lab_vg`. Keep the VG name consistent in the ESP build, Linux
installers, and Ubuntu autoinstall file. The scripts use `vg_multiboot` when the setting is omitted and expect
the LVs to be named `ubuntu`, `trixie`, `forky`, `fedora`, and `arch`.

### Linux installers and ESP

```bash
# Run each installer step with the same VG, user and host settings.
sudo MULTIBOOT_VG=lab_vg MULTIBOOT_USERNAME=operator MULTIBOOT_HOSTNAME=lab-trixie \
  bash scripts/debian-install.sh trixie config

# On the system where lab_vg is visible, identify Ubuntu's filesystem UUID.
sudo blkid -s UUID -o value /dev/lab_vg/ubuntu

# Build the ESP outside the checkout. Verify the build in QEMU before deploying.
MULTIBOOT_VG=lab_vg MULTIBOOT_UBUNTU_UUID=11111111-2222-4333-8444-555555555555 \
  bash scripts/build-esp.sh
```

Replace the example UUID with the value from `blkid`. If omitted, GRUB locates Ubuntu by VG and LV name,
as it does for Debian and Fedora. The Linux installers default the account to the invoking sudo user
and the hostname to `prodesk-<distro>`. Set `MULTIBOOT_ARCH_TARBALL` if the Arch bootstrap archive
is outside the default build directory. To bundle your own public DER MOK certificate, pass its path as
`MULTIBOOT_MOK_CER` and its expected SHA-1 fingerprint as `MULTIBOOT_MOK_SHA1`. The build checks that
fingerprint before copying the certificate.

For Ubuntu, copy `autoinstall/ubuntu-autoinstall.yaml` to the ignored
`autoinstall/ubuntu-autoinstall.local.yaml`. Replace the serial in `storage.config` with the exact
installer disk serial and set the VG name. Use `lsblk -o NAME,SERIAL,MODEL,SIZE,START` and
`ls -l /dev/disk/by-id/` to identify the SSD. Verify all partition offsets and sizes against the
target's existing GPT before loading the local file into Subiquity.

```yaml
# Two fields to edit in the local file's existing storage entries
serial: 'Example_SSD_SERIAL_123456'
name: lab_vg
```

### Deploy an ESP build

`build-esp.sh` generates a fresh manifest for the selected settings. For an existing ESP, place the
manifest from its known installed build at `~/multiboot-build/deployed-esp.sha256` before the first
customized deployment. If that file is absent, deployment uses the repository's historical reference
manifest as a starting point and proceeds only if it matches the installed manifest and files.

```bash
sudo bash scripts/deploy-esp.sh "$HOME/multiboot-build/esp-out/tree"
```

Deployment updates the local baseline and writes rollback copies under `~/multiboot-build/logs`.
Use `MULTIBOOT_MANIFEST`, `MULTIBOOT_LOG_DIR`, and `ESP_DIR` to override those paths. Keep the old
baseline until deployment succeeds. The rendered GRUB config and its new manifest travel together.
If saving the local baseline fails after the ESP is updated, rerun with the same build. Deployment verifies
the installed files against that build before restoring the local baseline.

For a **new or deliberately reprovisioned disk**, the Windows writer erases the selected disk.
In an elevated PowerShell, use `Get-Disk` to confirm the disk number, model and size. Pass the SHA-256
printed by the build for the uncompressed image. The writer checks the image hash, USB bus, disk model,
size and system-disk flags before partitioning.

```powershell
.\scripts\write-esp.ps1 -DiskNumber 2 -DiskFriendlyName 'SanDisk Extreme SSD' `
  -Image 'C:\multiboot-build\esp-out\esp.img' -ExpectedSha256 'REPLACE_WITH_BUILD_SHA256'
```

### Remote switching

On the client, give each OS a separate SSH alias in `~/.ssh/config` and verify its host key.
Use suffixes `-ubuntu`, `-trixie`, `-forky`, `-fedora`, and `-arch` for Linux aliases. The Windows
alias defaults to the prefix alone. Configure its checkout path relative to the Windows user's home.

```sshconfig
Host lab-trixie
    HostName 192.0.2.10
    User operator
    HostKeyAlias lab-trixie
```

```bash
PRODESK_SSH_PREFIX=lab PRODESK_WS_WIN='Workspaces\multiboot-on-prodesk' \
  bash scripts/prodesk-switch status
```

If the firmware uses a different USB boot description, configure `MULTIBOOT_USB_BOOT_DESCRIPTION`
when running the reboot script. Windows also accepts `-BootDescription` and `-DiskNamePattern`
(or `MULTIBOOT_USB_DISK_PATTERN`). On Linux, use `efibootmgr` to find the description. On Windows,
use `bcdedit /enum firmware`.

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
