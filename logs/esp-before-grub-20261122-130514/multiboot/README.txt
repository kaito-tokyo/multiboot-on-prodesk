Multiboot ESP for HP ProDesk 400 G4 DM (SanDisk Extreme SSD)

Boot chain (Secure Boot ON):
  firmware db (MS Corporation UEFI CA 2011 only)
   -> \EFI\BOOT\BOOTX64.EFI   Debian 13 shim 16.1 (signed by MS UEFI CA 2011)
   -> \EFI\BOOT\grubx64.efi   systemd-boot 257 (signed by Debian Secure Boot CA,
                              trusted through shim's built-in Debian key; no MOK needed)
   -> \loader\entries\*.conf  "efi" key -> \EFI\<distro>\shimx64.efi of each distro

MOK certificates in \mok (enroll with the "MokManager" menu entry -> Enroll key from disk):
  microsoft-uefi-ca-2023.cer    lets shims signed only by Microsoft UEFI CA 2023 start
  multiboot-mok-yubikey.cer     "ProDesk multiboot MOK (YubiKey)", SHA1 C1:36:D1...A2:60;
                                key in YubiKey PIV slot 82, signs Arch's UKIs
  (Both are enrolled as of 2026-11-22. The old software key "ProDesk multiboot MOK"
   was removed from MokList and must not be enrolled again.)

Adding a distro: create \loader\entries\<name>.conf, e.g.
  title    Ubuntu
  sort-key 10-ubuntu
  efi      /EFI/ubuntu/shimx64.efi

Rules:
- Never install the "systemd-boot" package and never run "bootctl install" in any
  distro: it overwrites \EFI\BOOT\BOOTX64.EFI and breaks the shim chain.
- Do NOT let distro installers write to \EFI\BOOT (answer "no" to "force removable
  path" questions). Ubuntu does it by default: set debconf
  grub2/no_efi_extra_removable=true (and grub2/update_nvram=false) after installing.
  Check \EFI\BOOT against \multiboot\manifest.sha256 after every install.
  A pristine copy is kept in \multiboot\backup-EFI-BOOT (copy it back if overwritten).
- With \loader\entries present, kernel-install setups may copy kernels to this
  1 GiB ESP. Check free space after each install.
- Windows is not reachable from systemd-boot (it only reads this ESP). Boot Windows
  from the firmware (Windows Boot Manager); starting it via shim would trip BitLocker.
