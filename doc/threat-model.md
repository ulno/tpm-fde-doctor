# Threat model and the critical discussion

`tpm-fde-doctor` makes a specific claim: **TPM2 + Secure Boot + PCR 7 is a
meaningful improvement over a default Linux install, but it is not a
guarantee.** This page collects the honest limits, the practical hardening
ladder, and the communities where people argue about it.

**All links on this page were verified on 2026-12-01.**

The one-line version: for a stolen or offline disk, and for naive bootloader
tampering, this setup is a big step up. For an attacker with physical access,
time, and tools — the “any machine left alone is compromised” model — it raises
the cost but does not make the machine trustworthy.

## What it does protect against

- **Offline disk access.** Without the TPM in the expected boot state, the LUKS
  volume key is not released; the disk ciphertext is useless on its own.
- **Naive bootloader tampering.** Secure Boot verifies the signed loader. Changing
  Secure Boot state or the key databases changes PCR 7, so the token refuses and
  the system falls back to the passphrase.
- **Bootable-USB key extraction**, as long as the enrollment is bound to PCR 7
  and Secure Boot is on in user mode. (A “TPM-only, no PCR” recipe does not give
  you this; see the Aurora/Bluefin discussion below.)

## What it does not protect against

- **A modified initramfs or kernel command line.** PCR 7 is the Secure Boot
  policy, not a measurement of the initramfs (PCR 9) or the command line. With
  PCR 7 only, a changed initramfs can stash the unsealed key, and options such as
  `systemd.debug_shell=1` or `init=/bin/sh` have produced a root shell while the
  TPM still unsealed (see the Fedora Discussion thread). Matthew Garrett made
  the same point early on: an unsigned initramfs is a hole in the whole exercise.
- **Code running inside your trusted, signed boot chain.** A signed binary with a
  bug, or a signed EFI binary that is not (yet) on the dbx denylist, is still
  code you trusted.
- **Physical side channels.** DMA/Thunderbolt, cold-boot DRAM recovery, and
  LPC/SPI bus sniffing against discrete TPMs. The BSI study and the faulTPM paper
  document these; faulTPM additionally extracts secrets from AMD fTPMs (Zen 2/3)
  with a few hours of physical access.
- **Firmware or TPM compromise**, including firmware that suppresses
  measurements.
- **An unattended, already-unlocked machine.** The disk is decrypted; screen
  locking and session security are separate problems.
- **Dual-boot assumptions.** If another OS on the same machine can reach the same
  PCR 7 state and is compromised, it may be able to ask the TPM for the Linux
  volume key. The Arch forums thread below discusses this; a PIN or a
  UKI/measured-boot policy narrows it.
- **Hibernation/resume.** The key can end up in memory or swap; resume handling
  is not checked yet (see `TODO.md`).
- **TPM+PIN is not a magic second factor on every implementation.** A caveat
  raised in the faulTPM discussion: with `systemd-cryptenroll`, the sealed secret
  is used directly as the LUKS passphrase and the PIN only gates unsealing; a
  TPM compromise can therefore bypass the PIN layer. It still helps against
  ordinary offline attacks.

## Why “any unattended machine is compromised” is a valid stance

If the attacker has physical access and time, measured boot can be attacked at
several layers. TPM-backed FDE raises the cost and makes naive tampering fail
closed; it does not prove the machine was never touched. Treat a machine that
was out of your control as untrusted and rotate secrets if in doubt.

That does not make TPM FDE pointless. Default Linux today is often
passphrase-only LUKS with Secure Boot off; the TPM setup is strictly better for
the common stolen-laptop and offline-disk case, and it turns bootloader tampering
into a passphrase prompt instead of a silent compromise. The honest framing is
“better baseline, not a guarantee”. Nor is this Linux-specific: the faulTPM work
demonstrates the same class of attack against BitLocker's TPM-only protector.

### A pragmatic stance: don't be the easiest laptop

Most theft and casual compromise is opportunistic. In a shared space — a
hackerspace, an office, a lab — several laptops sit unattended; the attacker
takes the one that is unlocked, has no Secure Boot, or gives up its disk key to
a live USB. TPM2 + Secure Boot + PCR 7 makes yours fail closed to a passphrase
and makes the offline disk useless. It does not stop a determined attacker with
time and tools, but it moves you out of the low-effort bucket. Security is
relative: you do not have to be unbreakable, only less attractive than the
alternatives. The cheapest controls still matter: lock the screen, do not leave
a session logged in, and power off (or suspend) when you walk away.

## Practical hardening ladder

| Goal | Measure |
| --- | --- |
| Baseline | Secure Boot (user mode) + PCR 7 + keep the passphrase slot + optional recovery key |
| Add a physical-presence factor | `--tpm2-with-pin=yes` (mind the fTPM/dTPM caveats above) |
| Cover the initramfs/cmdline | UKI + PCR 11/14, or PCR 9, or a `systemd-pcrlock` policy |
| Update-friendly measured boot | signed PCR policies / `systemd-pcrlock` (openSUSE uses PCR 15 + pcrlock) |
| Reduce the physical surface | IOMMU on, disable unused Thunderbolt/DMA ports, firmware updates, firmware password, disable USB boot |
| Detect tampering | Anti-Evil-Maid-style sealed secret, TPM event log review, tamper-evident seals |
| High assurance | do not leave the machine unattended; prefer poweroff over suspend where appropriate; attestation |
| Opportunistic attacker | TPM FDE + Secure Boot + screen lock + no unattended login; be less attractive than the next laptop |

Higher PCRs are more fragile across updates; signed policies and pcrlock are the
update-friendly direction. This tool currently implements the baseline (PCR 7)
and documents the rest as future work.

## Where this is debated

Links verified on 2026-12-01.

- Universal Blue Discourse, [“How secure is TPM unlocking?”](https://universal-blue.discourse.group/t/how-secure-is-tpm-unlocking/11105)
  — Aurora/Bluefin users; the GRUB command-line root-shell concern and PCRs.
- Fedora Discussion, [“Silverblue: TPM-LUKS and higher PCRs”](https://discussion.fedoraproject.org/t/silverblue-tpm-luks-and-higher-pcrs/160617)
  — why PCR 7 alone is weak, and what higher PCRs would require.
- Fedora Discussion, [“Encryption advice for Silverblue”](https://discussion.fedoraproject.org/t/encryption-advice-for-silverblue/162810).
- Arch Linux Forums, [“Secure Boot, TPM2, LUKS, and a potential security hole in the Wiki”](https://bbs.archlinux.org/viewtopic.php?id=271423)
  — PCR 0 + 7, dual-boot, and the shared-PCR-7 problem.
- CachyOS Forum, [“TPM2 + LUKS – Auto Unlock on Boot [systemd only]”](https://discuss.cachyos.org/t/tpm2-luks-auto-unlock-on-boot-systemd-only/5100)
  — a candid threat-model thread (“protects the disk, not the PC”).
- CachyOS Forum, [“Regarding TPM 2.0 & LUKS in Mkinitcpio >=42”](https://discuss.cachyos.org/t/regarding-tpm-2-0-luks-in-mkinitcpio-42/36218).
- Reddit r/linuxquestions, [“What's the point of an encrypted drive unlocking with TPM?”](https://www.reddit.com/r/linuxquestions/comments/1con25d/whats_the_point_of_an_encrypted_drive_unlocking).
- Reddit r/cachyos, [“Limine + LUKS + TPM auto unlock”](https://www.reddit.com/r/cachyos/comments/1nh3mdz/limine_luks_tpm_auto_unlock).
- LWN, [“Thwarting the evil maid”](https://lwn.net/Articles/651021) — Matthew Garrett's overview of the threat and TPM/anti-evil-maid approaches.
- mjg59, [“Avoiding TPM PCR fragility using Secure Boot”](https://mjg59.dreamwidth.org/48897.html) — the initramfs is not in PCR 7.
- Information Security Stack Exchange, [“Defending against an Evil Maid threat model for a LUKS + TPM + Secure Boot setup”](https://security.stackexchange.com/questions/287013/defending-against-an-evil-maid-threat-model-for-a-luks-tpm-secure-boot-setup).
- Hacker News, [faulTPM discussion](https://news.ycombinator.com/item?id=35787195).
- BSI, [“Attacks against TPM 2.0-based Full Disk Encryption”](https://www.bsi.bund.de/SharedDocs/Downloads/EN/BSI/Publications/Studies/Attacks_TPM2/Study_Attacks_TPM2.pdf?__blob=publicationFile&v=9)
  — initramfs attacks (CVE-2016-4484), fTPM/dTPM, bus sniffing.
- faulTPM paper, [arXiv 2304.14717](https://arxiv.org/abs/2304.14717).

For the convenience-vs-security side of the same debate, see the Aurora/Bluefin
`ujust toggle-tpm2` review in
[projectbluefin/common#1496](https://github.com/projectbluefin/common/issues/1496)
and the PCR 7 fix in
[PR #1497](https://github.com/projectbluefin/common/pull/1497): a one-command
recipe is not automatically a measured-boot setup.

## What this tool does and does not do

- Binds **PCR 7** and refuses to enroll while Secure Boot is off.
- Keeps the passphrase and offers an **optional** recovery key.
- Verifies the token with `cryptsetup --token-only` (no passphrase prompt) and
  points at the journal when it fails.
- Does **not** manage UKIs, PINs, or pcrlock policies yet (see `TODO.md`). If
  your threat model includes a determined attacker with physical access, add a
  PIN and/or measured-boot policy, and treat the machine as compromised after
  any unsupervised access.
