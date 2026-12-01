# References

Verified on **2026-12-01** (Tavily first, cross-checked with Brave):

- Arch Linux News, “Mkinitcpio >=42 requires manual intervention for TPM2-based
  unlocking of LUKS devices”, 2026-09-22 —
  <https://archlinux.org/news/mkinitcpio-42-requires-manual-intervention-for-tpm2-based-unlocking-of-luks-devices/>
- `systemd-cryptenroll(1)` (Arch manual pages) —
  <https://man.archlinux.org/man/systemd-cryptenroll.1.en>
- `crypttab(5)` (systemd) —
  <https://www.freedesktop.org/software/systemd/man/crypttab.html>
- `systemd-cryptsetup(8)` (systemd) —
  <https://www.freedesktop.org/software/systemd/man/systemd-cryptsetup.html>
- ArchWiki, “systemd-cryptenroll” —
  <https://wiki.archlinux.org/title/Systemd-cryptenroll>
- ArchWiki, “dm-crypt/System configuration” —
  <https://wiki.archlinux.org/title/Dm-crypt/System_configuration>
- ArchWiki, “Limine” —
  <https://wiki.archlinux.org/title/Limine>
- CachyOS Wiki, “Boot Manager Configuration” —
  <https://wiki.cachyos.org/configuration/boot_manager_configuration/>
- CachyOS Wiki, “Secure Boot Setup” —
  <https://wiki.cachyos.org/configuration/secure_boot_setup/>
- CachyOS Forum, “TPM2 + LUKS - Auto Unlock on Boot [systemd only]” —
  <https://discuss.cachyos.org/t/tpm2-luks-auto-unlock-on-boot-systemd-only/5100>
- CachyOS Forum, “Is Limine able to work with TPM2 for auto-unlock?” —
  <https://discuss.cachyos.org/t/is-limine-able-to-work-with-tpm2-for-auto-unlock/11418>
- systemd issue #36293, “use `tpm2-device=auto` as the default if there is a TPM
  keyslot” (design discussion) —
  <https://github.com/systemd/systemd/issues/36293>
- Community guide, “Limine + LUKS2 + TPM2 Auto-Unlock (CachyOS/Arch)” —
  <https://gist.github.com/zerofltexx/d75168b7d2a0b146a5a6e13a397acf07>
- pr1v8, “Encrypting a running CachyOS install next to Windows” —
  <https://pr1v8.ca/posts/encrypt-running-cachyos-next-to-windows>
- ArchWiki, “Unified Extensible Firmware Interface/Secure Boot” (sbctl
  enrollment; `chattr -i` for immutable efivars) —
  <https://wiki.archlinux.org/title/Unified_Extensible_Firmware_Interface/Secure_Boot>
- sbctl issue #40, “Add option to add Microsoft/vendor certs to the signature
  database” (the `File is immutable` + `chattr -i` workaround) —
  <https://github.com/Foxboron/sbctl/issues/40>
- CachyOS Forum, “Permission error on sudo sbctl enroll-keys --microsoft”
  (immutable efivars on MSI/ThinkPad firmware) —
  <https://discuss.cachyos.org/t/permission-error-on-sudo-sbctl-enroll-keys-microsoft/21182>
- UAPI.7 Linux TPM PCR Registry (PCR 7 = secure-boot-policy) —
  <https://uapi-group.org/specifications/specs/linux_tpm_pcr_registry/>

Note: the automatic token activation used here comes from systemd’s
`systemd-cryptsetup` source (present since v255; verified against v262), not
from a distribution patch. The token plugin must be present in the initramfs.
