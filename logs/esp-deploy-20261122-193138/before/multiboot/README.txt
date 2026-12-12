Multiboot ESP for HP ProDesk 400 G4 DM (SanDisk Extreme SSD)

The master copy of everything here is the workspace "multiboot-on-prodesk"
(scripts/build-esp.sh). This ESP only carries what is needed to recover booting.

Boot chain (Secure Boot ON):
  firmware db (MS Corporation UEFI CA 2011 only)
   -> \EFI\BOOT\BOOTX64.EFI   Debian 13 shim 16.1 (signed by MS UEFI CA 2011)
   -> \EFI\BOOT\grubx64.efi   "Master GRUB": Debian 13's signed GRUB 2.12 binary (signed by
                              Debian Secure Boot CA, trusted through shim's built-in Debian
                              key; no MOK needed). Not the GRUB of an installed Debian.
   -> \EFI\debian\grub.cfg    Master GRUB's hand-written menu (the path is fixed by the
                              binary's prefix /EFI/debian); entries load Ubuntu's kernel
                              from its LV directly, chainload a MOK-signed UKI (Arch), or
                              chainload \EFI\<distro>\shimx64.efi

MOK certificates in \mok (enroll with the "MokManager" menu entry -> Enroll key from disk):
  microsoft-uefi-ca-2023.cer    lets shims signed only by Microsoft UEFI CA 2023 start
  multiboot-mok-yubikey.cer     "ProDesk multiboot MOK (YubiKey)", SHA1 C1:36:D1...A2:60;
                                key in YubiKey PIV slot 82, signs Arch's UKIs
  (Both are enrolled as of 2026-11-22. The old software key "ProDesk multiboot MOK"
   was removed from MokList and must not be enrolled again.)
  Also enrolled (from the workspace, not on this ESP): Canonical Ltd. Master Certificate
  Authority, SHA1 76:A0:92...D2:E0, for Ubuntu's kernels; and the TPM MOK for Arch's UKIs.
  mokutil skips a certificate the running chain already shows in MokListRT (Ubuntu's shim
  shows the Canonical CA as its own): import such certificates from Arch.

Adding a distro: add a menuentry to esp/grub/grub.cfg in the workspace and deploy it. Load
its kernel directly (see the Ubuntu entries; the kernel's signing CA must be trusted by
shim) or chainload its shim; entries that read the ESP start with: set root="${esp}"

Default entry: \EFI\debian\grubenv (a 1024-byte GRUB environment block, not in the manifest)
may hold saved_entry=<menu id>, which GRUB makes the default (GRUB only reads it). Written by
"prodesk-reboot <ubuntu|arch|arch-lts>" (workspace scripts/prodesk-reboot) in each Linux, which
also sets the firmware's BootNext to this disk. Deleting the file is always safe: the first
entry is the default again.

Recovery: \multiboot\backup-EFI-BOOT holds pristine copies of \EFI\BOOT\*.EFI and of
\EFI\debian\grub.cfg (as debian-grub.cfg). Copy them back if an installer overwrote them,
then check the ESP against \multiboot\manifest.sha256.

Rules:
- Never run "bootctl install" and never install a boot loader to the removable path
  \EFI\BOOT in any distro: it breaks the shim chain. Ubuntu does it by default: set debconf
  grub2/no_efi_extra_removable=true (and grub2/update_nvram=false) after installing.
- Debian (when installed on this disk) must not run grub-install to this ESP: its signed
  GRUB also uses \EFI\debian and would replace the multiboot grub.cfg.
- No os-prober, no Windows entry. Windows is not started through shim (BitLocker PCR7).
  Boot Windows from the firmware (Windows Boot Manager).
- Check \EFI\BOOT and \EFI\debian against \multiboot\manifest.sha256 after every install.
