# User story: ulno, the nomadic Linux professor

> Persona only. “ulno” is a public handle; no full name, hostnames, or
> machine-identifying details appear here.

## The person

ulno teaches distributed systems and security and moves between campuses,
conferences, trains, and a home office. They carry two or three CachyOS
laptops: a primary travel machine, a lab machine, and an older spare. The
threat model is mundane and physical — a laptop left in a hotel room, a shared
office, a conference cloakroom. They want full-disk encryption that unlocks
without typing a passphrase, but refuses to unlock after tampering. That is the
evil-maid threat: someone with brief physical access swaps the bootloader or
changes the boot state.

## The frustration

Windows 11 has BitLocker with a TPM. macOS has FileVault. Android has
file-based encryption. For most users those are effectively default: turn on
the device, and the disk is encrypted and hardware-protected.

On Linux the pieces exist — LUKS2, `systemd-cryptenroll`, Secure Boot, PCR
policies — but the user has to assemble them:

- LUKS2 (not LUKS1)
- Secure Boot with their own keys
- the right bootloader configuration
- `systemd` + `sd-encrypt` hooks (or the dracut equivalent)
- the correct kernel command line
- the `systemd-tpm2` token plugin in the initramfs
- a PCR choice that survives ordinary updates
- an optional recovery key
- re-enrollment after firmware or mkinitcpio changes

That is beginning to change at the edges. Fedora-based Universal Blue images
(Aurora, Bluefin) offer a one-command `ujust toggle-tpm2`, and openSUSE
Tumbleweed/MicroOS documents `sdbootutil enroll --method tpm2` with
`systemd-pcrlock` predictions and a recovery PIN. But CachyOS/Arch with Limine
still leaves the assembly to the user, and the convenient recipes are not
always the measured-boot setup they appear to be: a Universal Blue security
review found an enrollment that bound no PCRs when the user declined a PIN.

Every distro documents a different combination. That is the gap
`tpm-fde-doctor` targets, at least for CachyOS + Limine. The doctor does not
hide the complexity: it diagnoses the state, explains what is missing, and
**offers to apply the steps itself**. `--check` keeps the read-only checklist;
`--fix` starts the action mode immediately. It still refuses to claim success
when something was skipped or failed.

## Case 1 — a fresh CachyOS laptop (success, automated)

A new CachyOS install with Limine, LUKS2 root, TPM 2.0 enabled, and Secure Boot
off. `./tpm-fde-doctor.sh` reports:

- LUKS2, TPM 2.0, systemd + sd-encrypt, root reference: OK
- Secure Boot: FAIL (off)
- tools: WARN (sbctl/sbsigntools missing)
- TPM2 token: FAIL (none enrolled)
- automatic token activation: OK (systemd 262 + plugin present)

The report ends with a single offer:

```text
==> Setup can be automated.
[?] Start the automatic setup now? [y/N]
```

ulno answers `y`. The tool installs `sbctl`/`sbsigntools` **only if missing**,
reads `sbctl status`, and reaches the BIOS step:

```text
==> BIOS action required: enter Setup Mode
[?] Reboot into firmware setup now? [y/N]
```

It reboots straight into the firmware. ulno clears the Secure Boot keys, boots
back, and accepts again. The tool now:

- creates and enrolls Secure Boot keys (keeping Microsoft's keys with `-m`);
- signs the EFI binaries — probing `/boot` as root, because it is often
  unreadable to the user;
- rebuilds the initramfs once so the `sbctl` post-hook signs the kernels;
- verifies the bootloader with `sbverify` and **stops** if it is still unsigned;
- offers a firmware reboot to enable Secure Boot.

Back in CachyOS, Secure Boot is on and Setup Mode is off; `--verbose` shows a
different PCR 7 value than before, confirming the change. On the final run the
tool:

- optionally offers a recovery key (ulno declines; the passphrase stays the
  fallback for TPM failures);
- enrolls the TPM2 token with PCR 7 (asks for the LUKS passphrase once; it
  refuses to enroll while Secure Boot is off, because PCR 7 would seal the
  wrong state);
- rebuilds the initramfs;
- verifies the token with `cryptsetup --test-passphrase --token-only`, which
  never prompts.

On the next boot the passphrase prompt is gone: the laptop goes straight to the
user login. The doctor’s “all required checks passed” line is credible because
no privileged check was skipped.

The tool absorbed the real-world quirks ulno hit along the way:

- firmware that marks `PK`/`KEK`/`db` immutable → clear the attribute
  (`chattr -i`) and retry enrollment;
- firmware that keeps reporting Setup Mode after enrollment → explain the two
  possible causes and offer a **normal** reboot instead of pretending success;
- a user who answers “no” to the optional recovery key → skip it and continue
  to token enrollment, do not abort.

## Case 2 — the travel laptop after updates (re-enrollment, automated)

Months later, after a firmware update and an mkinitcpio 42 upgrade, the
passphrase prompt returns. The token is still enrolled, so the doctor does not
panic; it warns that mkinitcpio ≥ 42 changed PCRs 0–7, 9 and 12–14 and that a
token created before the update may be stale.

ulno boots with the passphrase, runs `./tpm-fde-doctor.sh`, and accepts the
offer. The tool re-enrolls the token with `--wipe-slot=tpm2` (never
`--wipe-slot=all`), rebuilds the initramfs, and verifies with the token-only
check. Auto-unlock returns. No recovery key was needed, but if ulno had created
one earlier it would still be offline as the last resort.

## Case 3 — the old spare with LUKS1 and no TPM (failure, handled honestly)

The spare laptop has a LUKS1 container and the firmware TPM disabled. The
doctor reports LUKS1 (FAIL) and no TPM (FAIL). It does not offer a magic
command or pretend `--fix` can convert the container or enable a firmware
device; it prints the backup + `luksConvert` path and the firmware setting to
enable.

ulno decides the spare stays passphrase-only. The tool’s honesty is the
feature: it did not produce a fragile “fix” that would lock the machine at the
next boot.

## Case 4 — the lab machine with dracut and btrfs snapshots (reported, partly automated)

The lab machine was switched to `limine-dracut` for snapshot workflows.
Enrollment succeeds, but the boot still asks for the passphrase. The doctor
detects dracut and reports that the configuration lacks the `tpm2-tss` module
and/or the `libcryptsetup-token-systemd-tpm2.so` install item.

`--fix` installs packages and rebuilds, but editing dracut configuration files
is still manual in 0.2.x (it is on the roadmap, with backups and confirmation).
ulno adds:

```conf
# /etc/dracut.conf.d/tpm.conf
add_dracutmodules+=" tpm2-tss "

# /etc/dracut.conf.d/cryptsetup.conf
install_items+=" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so "
```

rebuilds, verifies, and reboots. Auto-unlock works.

## Case 5 — the tempting shortcut (failure avoided)

In a hurry, ulno considers `--wipe-slot=all` to “clean up” an old token. The
doctor’s output and docs warn that this can remove every slot and that the
passphrase slot must stay. The tool never runs `--wipe-slot=all`; to replace a
token it uses `--wipe-slot=tpm2` after confirmation. ulno may still create a
recovery key as an offline fallback, but the passphrase remains the primary
manual way back in.

Had they wiped everything, the offline recovery key (if any) would have been
the only way back in. The tool makes the safe path the obvious one.

## Case 6 — the hackerspace skeptic (a fair argument, kept in perspective)

At the hackerspace, a colleague says: “Any machine left alone is compromised.
TPM or not, if I can touch it, I own it.” ulno agrees that is a valid threat
model — with physical access and time, measured boot can be attacked at several
layers: a modified initramfs or kernel command line when only PCR 7 is bound,
DMA/Thunderbolt, cold boot, bus sniffing, or fTPM fault injection.

They disagree with the conclusion “so it is not worth doing”. Default Linux
today is often passphrase-only LUKS with Secure Boot off. TPM2 + Secure Boot +
PCR 7 is a real step up for the common case — a stolen laptop or an offline
disk — and it turns naive bootloader tampering into a passphrase prompt instead
of a silent compromise. The doctor is explicit that this is a baseline, not a
guarantee: [`doc/threat-model.md`](threat-model.md) lists the limits, the
hardening ladder (PIN, PCR 9/11/14, UKI/pcrlock, IOMMU), and the community
threads where this is debated (Universal Blue, Fedora Discussion, Arch forums,
CachyOS forum, LWN, BSI, faulTPM).

The pragmatic case is stronger than the philosophical one: in the space, several
laptops are left on a desk unattended — some unlocked, some with Secure Boot
off. An opportunistic attacker goes for the easiest one. TPM+FDE makes ulno's
machine fail closed and a less attractive target, which is a real benefit even
if a determined attacker can still get in.

For the high-end model, ulno adds a TPM PIN or a measured-boot policy where it
matters, and treats a machine that was out of sight as untrusted anyway.
“Better baseline, not a guarantee” is the honest position.

## What “good” looks like

- The passphrase prompt disappears on a healthy boot.
- Tampering fails closed to the passphrase, not to a brick.
- A recovery key exists offline *if* the user chose to create one.
- Re-enrollment after firmware/mkinitcpio changes is offered by the tool, not
  just documented.
- The default run is a decision point: report first, then one offer to act;
  `--check` is strictly read-only.
- The tool never claims success when a check was skipped or failed.

## Non-goals

- Not a disk installer or bootloader installer.
- Not a replacement for LUKS passphrases or recovery keys.
- Not a cross-distro abstraction: it targets CachyOS/Arch with
  Limine/mkinitcpio/dracut.

## Legacy: manual steps (superseded by `--fix`)

Kept for reference and for anyone reading an older guide. `--fix` performs
these; the tool also handles the immutable-efivar and Setup Mode quirks around
them. Use `/dev/<luks-partition>`, not the example device.

```bash
# Secure Boot keys (only if missing), then sign
sbctl create-keys
sbctl enroll-keys -m
sbctl sign-all
sbctl sign -s /boot/EFI/limine/limine_x64.efi
sbctl sign -s /boot/EFI/BOOT/BOOTX64.EFI
limine-mkinitcpio            # rebuild so the sbctl hook signs the kernels
sbverify --list /boot/EFI/limine/limine_x64.efi

# Optional recovery key (printed once; store offline)
systemd-cryptenroll --recovery-key /dev/<luks-partition>

# TPM2 token on PCR 7 (asks for the LUKS passphrase)
systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/<luks-partition>
limine-mkinitcpio

# Replacement after mkinitcpio ≥ 42 or key changes
systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 /dev/<luks-partition>
limine-mkinitcpio

# Old verification command (only reliable while the volume is closed; it
# falls back to a passphrase prompt on a live root)
systemd-cryptsetup attach tpm-test /dev/<luks-partition> none tpm2-device=auto
systemd-cryptsetup detach tpm-test

# Current non-prompting verification
cryptsetup open --test-passphrase --token-only /dev/<luks-partition>
```

If `sbctl enroll-keys` reports `File is immutable`, the manual equivalent is:

```bash
chattr -i /sys/firmware/efi/efivars/PK-* \
          /sys/firmware/efi/efivars/KEK-* \
          /sys/firmware/efi/efivars/db-* \
          /sys/firmware/efi/efivars/dbx-*
```
