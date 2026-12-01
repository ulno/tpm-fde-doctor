# Agent: tpm-fde-doctor

**Purpose**
- Read-only Bash diagnostic for Secure Boot, TPM2, LUKS2, initramfs and boot
  command-line state on Arch-based systems (CachyOS, Arch Linux).
- Produces an ordered list of actions needed for TPM2-backed full-disk
  encryption, with copy-pasteable commands.

**Scope**
- Auto-detects the root LUKS device with raw `lsblk` (handles `/dev/mapper`,
  `/dev/dm-*`, and LVM-on-LUKS).
- Checks Secure Boot (sbctl → bootctl → mokutil), setup mode, TPM 2.0, LUKS2 +
  UUID, enrolled `tpm2` token, and the `systemd-tpm2` token plugin.
- Verifies the initramfs can find the root via `rd.luks.uuid`/`rd.luks.name`,
  `/etc/crypttab[.initramfs]`, or `root=/dev/mapper/...`.
- Models modern behaviour: since systemd 255, `systemd-cryptsetup` auto-tries
  LUKS2 token plugins when no key file is configured, so an explicit
  `tpm2-device=auto` is optional there.
- Supports mkinitcpio (`systemd` + `sd-encrypt`) and dracut (`tpm2-tss` + token
  plugin) setups.
- Warns when mkinitcpio >= 42 changed PCR measurements (Arch news 2026-09-22)
  and the token may need re-enrollment.
- Optional `--test-unlock` verifies the token now via
  `systemd-cryptsetup attach ... tpm2-device=auto`.

**Sudo**
- Default is passthrough: `sudo -v` once on the terminal, then `sudo -n`.
- `--askpass` opts into `sudo -A` (askpass helper) for GUI/non-TTY use.
- `--no-sudo` runs unprivileged checks; privileged checks report `SKIP` and the
  summary recommends re-running with sudo.
- Non-TTY + no passwordless sudo warns and continues instead of failing hard.

**Usage**
```bash
./tpm-fde-doctor.sh --help
./tpm-fde-doctor.sh --steps
./tpm-fde-doctor.sh
./tpm-fde-doctor.sh --dump
./tpm-fde-doctor.sh --test-unlock
./tpm-fde-doctor.sh --verbose
./tpm-fde-doctor.sh --debug
```

**Interaction model**
- Stateless and non-destructive: it never enrolls, converts, edits, or wipes.
- Deterministic output; exit code 0 = no failed checks, 1 = failed checks,
  2 = usage error.

**Limitations**
- Targets LUKS2 + mkinitcpio/dracut + Limine/UKI; GRUB and booster are out of
  scope.
- Advanced PCR-policy setups (`--tpm2-public-key`, `systemd-measure`) are not
  validated; the script focuses on the common PCR 7 token flow.
- `systemd-cryptenroll` only accepts device paths, not UUIDs.

**Testing**
- `./test/test-tpm-fde-doctor.sh` runs an offline, fake-environment suite (96
  assertions), including a regression test for `lsblk` tree characters.
- Validated on two CachyOS laptops (a working reference and a fresh install)
  on 2026-12-01.

**Documentation**
- `doc/design.md`, `doc/architecture-decisions.md`, `doc/usage.md`,
  `doc/cachyos-limine-setup.md`, `doc/troubleshooting.md`, `doc/references.md`,
  `doc/legacy.md`, `doc/user-story-ulno.md`, and the root `TODO.md`.

**References**
- See `doc/references.md` (verified 2026-12-01).
