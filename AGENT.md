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
- Optional `--test-unlock` verifies the token now with
  `cryptsetup open --test-passphrase --token-only` (never prompts for a
  passphrase; safe on a live root).

**Sudo**
- Elevation is **on demand** (same pattern as `nebula-manager/lib/system.sh`):
  never run `sudo -v` up front. Try unprivileged first; when root is needed,
  `elevate` prints the reason and exact command, then runs that one command via
  `sudo`. Helpers: `is_root`, `can_escalate`, `elevate`, `elevate_why`,
  `probe_root` (retry-as-root read probe), `run_first` (unprivileged only).
- `--askpass` uses `sudo -A` (askpass helper) for GUI/non-TTY use.
- `--no-sudo` runs unprivileged checks; privileged checks report `SKIP` and the
  summary explains that root-only checks were skipped.
- No terminal + no askpass + no cached sudo: warn and `SKIP` instead of hanging.

**Fix mode**
- `--fix` is the opt-in action mode (also offered by the default run): installs
  missing tools, reads `sbctl status`, creates/enrolls/signs Secure Boot keys,
  optionally creates a recovery key, enrolls the TPM2 token, rebuilds the
  initramfs, and verifies.
- It stops only for BIOS actions and reboots; everything else is executed by
  the tool with phase-level announcements. Sensitive steps (package install,
  key enrollment, optional recovery key, token enrollment) still ask; the
  safe initramfs rebuild does not ask again. At a BIOS step it offers a
  firmware-setup reboot.
- `--dry-run` prints the plan; `--yes` skips confirmations. It never runs
  `--wipe-slot=all`.

**Usage**
```bash
./tpm-fde-doctor.sh --help
./tpm-fde-doctor.sh --steps
./tpm-fde-doctor.sh              # diagnose, then offer the automated setup
./tpm-fde-doctor.sh --check      # read-only report, never offers
./tpm-fde-doctor.sh --dump
./tpm-fde-doctor.sh --test-unlock
./tpm-fde-doctor.sh --verbose
./tpm-fde-doctor.sh --debug
./tpm-fde-doctor.sh --fix        # raises sudo on demand
./tpm-fde-doctor.sh --fix --dry-run
./tpm-fde-doctor.sh --fix --no-recovery-key  # skip the optional recovery key
sudo ./tpm-fde-doctor.sh --fix    # still works (already root)
```

**Interaction model**
- Read-only until consent: the default run diagnoses, then makes one interactive
  offer to apply the steps. `--check` suppresses the offer; `--fix` starts
  immediately; non-interactive/`--no-sudo`/`--dump` never offer.
- At a BIOS step it offers `systemctl reboot --firmware-setup`; `--yes` never
  auto-reboots.
- `--fix` announces and confirms each phase and stops for BIOS actions/reboots.
- Deterministic output; exit code 0 = no failed checks, 1 = failed checks or an
  incomplete fix phase, 2 = usage error.

**Committing**
- Do **not** run `git commit`; the maintainer commits.
- At the end of every run, provide a ready-to-paste commit message for the
  uncommitted changes: a short imperative subject (<=72 chars), a blank line,
  then a concise body. Lead with user-visible behavior, then docs/tests, then
  the validation performed (`shellcheck -x`, assertion count).
- Keep the message accurate to `git diff`: only changed areas, no invented files.

**Versioning**
- Pre-1.0: use `0.x.y`. Bump the patch for fixes, the minor for behavior changes;
  reserve 1.0 for the first public release.

**Limitations**
- Targets LUKS2 + mkinitcpio/dracut + Limine/UKI; GRUB and booster are out of
  scope.
- Advanced PCR-policy setups (`--tpm2-public-key`, `systemd-measure`) are not
  validated; the script focuses on the common PCR 7 token flow.
- `systemd-cryptenroll` only accepts device paths, not UUIDs.

**Testing**
- `./test/test-tpm-fde-doctor.sh` runs an offline, fake-environment suite (174
  assertions), including a regression test for `lsblk` tree characters and the
  on-demand sudo paths.
- Validated on two CachyOS laptops on 2026-12-01: a working reference, and a
  fresh install taken end-to-end through the BIOS steps. The fresh install now
  boots to the user login with no FDE passphrase prompt.

**Documentation**
- `doc/design.md`, `doc/architecture-decisions.md`, `doc/usage.md`,
  `doc/cachyos-limine-setup.md`, `doc/troubleshooting.md`, `doc/threat-model.md`,
  `doc/references.md`, `doc/legacy.md`, `doc/user-story-ulno.md`, and the root
  `TODO.md`.

**References**
- See `doc/references.md` (verified 2026-12-01).
