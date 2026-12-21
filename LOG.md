# Multiboot work log

## Goal

Run Ubuntu, Debian trixie and forky, Fedora, and Arch from one external SSD with Secure Boot enabled. Keep Windows on the internal disk and start it from the firmware boot manager.

## Boot chain

The first experiments used rEFInd and then systemd-boot. rEFInd exposed a firmware compatibility problem with EFI section alignment. The systemd-boot proof of concept booted signed EFI images, but switching to the Debian GRUB menu simplified OS selection and access to kernels on LVM.

The current chain uses Debian's signed shim and GRUB on the external ESP. Ubuntu, Debian, and Fedora load signed kernels from their logical volumes. Arch chainloads signed UKIs. The Ubuntu shim entry and previous-kernel entries are available for recovery. Windows stays on the firmware boot path, preserving its BitLocker measurements.

The disk layout reserves space for the ESP and maintenance files. Each Linux installation has its own logical volume. The ESP keeps backups of the shared boot files and a hash manifest for recovery after an installer or update changes those files.

## Verification recorded during the project

| Area | Recorded result |
|---|---|
| Disk and ESP | The GPT, FAT filesystem, EFI binaries, and readback hashes passed verification. |
| Secure Boot | QEMU confirmed that signed boot images worked and that an unsigned test image was rejected. Arch UKIs booted on the ProDesk with Secure Boot enabled. |
| OS selection | Ubuntu, Debian trixie and forky, Fedora, Arch, and the Arch LTS fallback were tested. GRUB selection persists, while the firmware boot override applies once. |
| Release verification | The dedicated entries started a desktop and OBS recorded successfully on all five Linux installations. The normal entries returned to the login screen. |

## Maintenance

Compare the ESP against its deployed manifest after changing boot files. Rebuild and test the ESP with the settings for the target machine before deploying it. Keep release-verification entries and their normal counterparts aligned when changing kernel arguments.

The handoff notes describe earlier phases. The root README documents the current settings. Historical text snapshots under `logs/` are for reference and may contain placeholders. Use a fresh build for recovery.
