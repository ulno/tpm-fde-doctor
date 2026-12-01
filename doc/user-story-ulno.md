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
- a recovery key
- re-enrollment after firmware or mkinitcpio changes

Every distro documents a different combination. That is the gap
`tpm-fde-doctor` targets, at least for CachyOS + Limine. The doctor does not
hide the complexity; it turns it into a short, ordered checklist and refuses to
claim success when something was skipped or failed.

## Case 1 — a fresh CachyOS laptop (success)

A new CachyOS install with Limine, LUKS2 root, TPM 2.0 enabled, and Secure Boot
off. `tpm-fde-doctor` reports:

- LUKS2, TPM 2.0, systemd + sd-encrypt, root reference: OK
- Secure Boot: FAIL (off)
- sbctl: WARN (not installed)
- TPM2 token: FAIL (none enrolled)
- automatic token activation: OK (systemd 262 + plugin present)

The next steps are concrete: install `sbctl`/`sbsigntools`, enroll keys, enable
Secure Boot, create a recovery key, enroll PCR 7, verify with
`--test-unlock`, and reboot.

ulno follows them. On the next boot the passphrase prompt is gone. The recovery
key is in a safe. The doctor’s “all required checks passed” line is credible
because no privileged check was skipped.

## Case 2 — the travel laptop after updates (success after re-enrollment)

Months later, after a firmware update and an mkinitcpio 42 upgrade, the
passphrase prompt returns. The token is still enrolled, so the doctor does not
panic; it warns that mkinitcpio ≥ 42 changed PCRs 0–7, 9 and 12–14 and that a
token created before the update may be stale.

ulno boots with the passphrase, runs the suggested re-enrollment:

```bash
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 /dev/nvme0n1p2
sudo limine-mkinitcpio
```

verifies with `--test-unlock`, and reboots. Auto-unlock returns. No recovery key
was needed, but it was there.

## Case 3 — the old spare with LUKS1 and no TPM (failure, handled honestly)

The spare laptop has a LUKS1 container and the firmware TPM disabled. The
doctor reports LUKS1 (FAIL) and no TPM (FAIL). It does not offer a magic
command; it prints the backup + `luksConvert` path and the firmware setting to
enable.

ulno decides the spare stays passphrase-only. The tool’s honesty is the
feature: it did not produce a fragile “fix” that would lock the machine at the
next boot.

## Case 4 — the lab machine with dracut and btrfs snapshots (failure, then fixed)

The lab machine was switched to `limine-dracut` for snapshot workflows.
Enrollment succeeds, but the boot still asks for the passphrase. The doctor
detects dracut and reports that the configuration lacks the `tpm2-tss` module
and/or the `libcryptsetup-token-systemd-tpm2.so` install item.

ulno adds:

```conf
# /etc/dracut.conf.d/tpm.conf
add_dracutmodules+=" tpm2-tss "

# /etc/dracut.conf.d/cryptsetup.conf
install_items+=" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so "
```

rebuilds with `sudo limine-dracut`, verifies, and reboots. Auto-unlock works.

## Case 5 — the tempting shortcut (failure avoided)

In a hurry, ulno considers `--wipe-slot=all` to “clean up” an old token. The
doctor’s output and docs warn that this can remove every slot and that the
passphrase slot must stay. Instead, they create a recovery key and replace only
the TPM2 slot:

```bash
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 /dev/nvme0n1p2
```

Had they wiped everything, the offline recovery key would have been the only
way back in. The tool makes the safe path the obvious one.

## What “good” looks like

- The passphrase prompt disappears on a healthy boot.
- Tampering fails closed to the passphrase, not to a brick.
- A recovery key exists offline.
- Re-enrollment after firmware/mkinitcpio changes is a documented,
  one-command action.
- The tool never claims success when a check was skipped or failed.

## Non-goals

- Not a disk installer or bootloader installer.
- Not a replacement for LUKS passphrases or recovery keys.
- Not a cross-distro abstraction: it targets CachyOS/Arch with
  Limine/mkinitcpio/dracut.
