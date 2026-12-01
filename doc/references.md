# References

All links on this page were verified on **2026-12-01** (Tavily first,
cross-checked with Brave):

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

## Other distributions and prior art

Verified on 2026-12-01.

Fedora-family and openSUSE now ship or document integrated TPM2 FDE paths, which
is useful context for this tool:

- Aurora (Universal Blue), “Basic Usage” — `ujust toggle-tpm2` —
  <https://docs.getaurora.dev/guides/basic-usage>
- Bluefin issue #1469 — the older `ujust setup-luks-tpm-unlock` recipe —
  <https://github.com/ublue-os/bluefin/issues/1469>
- projectbluefin/common issue #1496 — security review: `toggle-tpm2` enrolled
  with an empty PCR set when no PIN was chosen —
  <https://github.com/projectbluefin/common/issues/1496>
- projectbluefin/common PR #1497 — bind the TPM2 enrollment to PCR 7 —
  <https://github.com/projectbluefin/common/pull/1497>
- openSUSE News, “Quickstart in Full Disk Encryption with TPM and YaST2”
  (`sdbootutil enroll --method tpm2`) —
  <https://news.opensuse.org/2024/09/20/quickstart-fde-yast2>
- openSUSE/sdbootutil —
  <https://github.com/openSUSE/sdbootutil>
- openSUSE News, “Dropping pcr-oracle in user space Full Disk Encryption”
  (systemd-pcrlock migration), 2026-03-11 —
  <https://news.opensuse.org/2026/03/11/dropping-pcr-oracle>
- openSUSE MicroOS, “Systemd-boot and Full Disk Encryption with TPM and FIDO2” —
  <https://microos.opensuse.org/blog/2023-12-20-sdboot-fde>
- Fedora Magazine, “Automatically decrypt your disk using TPM2” —
  <https://fedoramagazine.org/automatically-decrypt-your-disk-using-tpm2>

## Security analysis and critical discussion

Verified on 2026-12-01.

Primary analyses of what TPM2-backed FDE does and does not protect against
(summarized in [`threat-model.md`](threat-model.md)):

- mjg59, “Avoiding TPM PCR fragility using Secure Boot” — the initramfs is not in
  PCR 7 — <https://mjg59.dreamwidth.org/48897.html>
- LWN, “Thwarting the evil maid” — <https://lwn.net/Articles/651021>
- BSI, “Attacks against TPM 2.0-based Full Disk Encryption” (initramfs attacks,
  CVE-2016-4484; fTPM vs dTPM) —
  <https://www.bsi.bund.de/SharedDocs/Downloads/EN/BSI/Publications/Studies/Attacks_TPM2/Study_Attacks_TPM2.pdf?__blob=publicationFile&v=9>
- faulTPM, “Exposing AMD fTPMs' Deepest Secrets” —
  <https://arxiv.org/abs/2304.14717>
- Hacker News, faulTPM discussion —
  <https://news.ycombinator.com/item?id=35787195>
- Information Security Stack Exchange, “Defending against an Evil Maid threat
  model for a LUKS + TPM + Secure Boot setup” —
  <https://security.stackexchange.com/questions/287013/defending-against-an-evil-maid-threat-model-for-a-luks-tpm-secure-boot-setup>

Community threads where the trade-offs are debated:

- Universal Blue Discourse, “How secure is TPM unlocking?” —
  <https://universal-blue.discourse.group/t/how-secure-is-tpm-unlocking/11105>
- Fedora Discussion, “Silverblue: TPM-LUKS and higher PCRs” —
  <https://discussion.fedoraproject.org/t/silverblue-tpm-luks-and-higher-pcrs/160617>
- Fedora Discussion, “Encryption advice for Silverblue” —
  <https://discussion.fedoraproject.org/t/encryption-advice-for-silverblue/162810>
- Arch Linux Forums, “Secure Boot, TPM2, LUKS, and a potential security hole in
  the Wiki” — <https://bbs.archlinux.org/viewtopic.php?id=271423>
- CachyOS Forum, “TPM2 + LUKS – Auto Unlock on Boot [systemd only]” —
  <https://discuss.cachyos.org/t/tpm2-luks-auto-unlock-on-boot-systemd-only/5100>
- CachyOS Forum, “Regarding TPM 2.0 & LUKS in Mkinitcpio >=42” —
  <https://discuss.cachyos.org/t/regarding-tpm-2-0-luks-in-mkinitcpio-42/36218>
- Reddit r/linuxquestions, “What's the point of an encrypted drive unlocking
  with TPM?” —
  <https://www.reddit.com/r/linuxquestions/comments/1con25d/whats_the_point_of_an_encrypted_drive_unlocking>
- Reddit r/cachyos, “Limine + LUKS + TPM auto unlock” —
  <https://www.reddit.com/r/cachyos/comments/1nh3mdz/limine_luks_tpm_auto_unlock>

Note: the automatic token activation used here comes from systemd’s
`systemd-cryptsetup` source (present since v255; verified against v262), not
from a distribution patch. The token plugin must be present in the initramfs.
