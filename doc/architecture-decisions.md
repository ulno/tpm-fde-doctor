# Architecture decisions

Status: accepted
Date: 2026-12-01
Scope: `tpm-fde-doctor`

This is an ADR-style record of the decisions behind the current design. It is
intended to be updated when a decision changes, not rewritten to hide history.

## Context

Fresh CachyOS installs already provide LUKS2, Secure Boot tooling, TPM 2.0, and
a Limine/mkinitcpio setup, but the pieces are not wired together by default.
The user must know about `systemd-cryptenroll`, PCR selection, the token plugin,
the initramfs hooks, the root reference, recovery keys, and re-enrollment after
updates. The goal is a small tool that diagnoses this state and prints the exact
next commands without risking the disk.

## Decision records

### ADR-001 — Read-only diagnostic first

**Decision.** The tool never enrolls, converts, edits, or wipes. It only reads
state and prints commands.

**Why.** A wrong `systemd-cryptenroll --wipe-slot` or bootloader edit can lock
the user out. Diagnosis is useful before automation. A future `--fix` mode, if
added, must be explicit and separately reviewed.

### ADR-002 — Bash + coreutils, zero runtime dependencies

**Decision.** Implement as a single Bash script using tools already present on
Arch/CachyOS (`lsblk`, `findmnt`, `cryptsetup`, `systemd-cryptenroll`, `sbctl`,
`bootctl`, `mokutil`).

**Why.** A rescue/diagnostic tool should run on a minimal or partially broken
system. Bash is always present and the script is easy to audit. This decision is
revisited in the Python discussion below.

### ADR-003 — Auto-detect the root LUKS device with raw `lsblk`

**Decision.** Walk the device ancestry with `lsblk -rsno NAME,TYPE -p`, then fall
back to `cryptsetup status` or `lsblk -rno PKNAME`. Allow `--device` as an
override.

**Why.** Hard-coding `/dev/nvme0n1p2` is fragile and wrong on many systems. A
real bug was found during validation: `lsblk` tree characters (`├─`/`└─`) were
being included in the device name because `-r` was missing. The harness now
emulates tree characters unless `-r` is used.

### ADR-004 — Secure Boot first, PCR 7

**Decision.** Treat Secure Boot in user mode as a prerequisite, recommend PCR 7,
and warn about PCR 0/1.

**Why.** Enrolling PCR 7 while Secure Boot is off would let a rogue boot medium
unlock the volume. PCRs 0/1 change on firmware updates and hardware changes and
cause avoidable re-enrollment.

### ADR-005 — Model systemd ≥ 255 automatic token activation

**Decision.** Treat `tpm2-device=auto` as optional when a token is enrolled,
systemd ≥ 255 is present, and the `systemd-tpm2` token plugin is installed.

**Why.** Since systemd 255, `systemd-cryptsetup` tries LUKS2 token plugins when
no key file is configured. Fresh CachyOS 2026 ships systemd 262, which is why a
token “just works” after enrollment without a cmdline edit. The explicit option
is still required on older systemd or when the plugin is missing.

### ADR-006 — Support mkinitcpio and dracut

**Decision.** Check mkinitcpio `systemd` + `sd-encrypt`, and dracut `tpm2-tss` +
`libcryptsetup-token-systemd-tpm2.so`. Detect the generator from installed
packages and config files.

**Why.** CachyOS defaults to mkinitcpio, but btrfs snapshot workflows commonly
switch to `limine-dracut`. The two paths need different diagnostics and rebuild
commands (`limine-mkinitcpio` vs `limine-dracut`).

### ADR-007 — Warn on mkinitcpio ≥ 42

**Decision.** Emit a warning when mkinitcpio ≥ 42 is combined with the systemd
hook and a TPM2 token or unknown token state.

**Why.** Arch news (2026-09-22): mkinitcpio 42 changed PCRs 0–7, 9 and 12–14.
Tokens created before the update can stop unlocking. The warning is not a hard
failure because the tool cannot know whether the token was already re-enrolled;
`--test-unlock` resolves that.

### ADR-008 — On-demand elevation (supersedes upfront passthrough)

**Decision.** Do not run `sudo -v` up front. Attempt each privileged operation
unprivileged first; when root is required, print *why* (the reason) and the
exact command, then run that single command via `sudo`. Reuse sudo's credential
cache for later steps. Keep `--askpass` (uses `sudo -A`) and `--no-sudo`.

The pattern is copied from `nebula-manager`'s `lib/system.sh` (`is_root`,
`elevate`, `elevate_why`).

**Why.** The earlier passthrough model (`sudo -v` once, then `sudo -n`) still
required the user to decide when to escalate and, worse, the diagnostic only
printed *homework* commands. On-demand elevation lets the tool complete the
diagnosis and `--fix` itself, asking for a password only at the moment a step
needs it, with a visible reason. `sudo -A` without a working askpass helper was
the main source of noisy failures on fresh installs, so askpass stays opt-in.
Skipped privileged checks are reported as `SKIP`, not as fake failures.

**Consequences.** A non-interactive run with no askpass and no cached sudo warns
and records `SKIP` rather than hanging. `--no-sudo` never invokes sudo.
`--fix` no longer needs to be launched with `sudo`; it elevates per phase.

### ADR-009 — Status and exit-code model

**Decision.** Use `OK`, `WARN`, `FAIL`, `SKIP`; exit `0` only when there are no
failures, `1` on failures, `2` on usage errors. Do not claim “all passed” when
checks were skipped.

**Why.** Automation and humans need to distinguish “healthy”, “needs work”, and
“not verified”. Treating a skipped check as success would be misleading.

### ADR-010 — Offline fake-environment harness

**Decision.** Test with a self-contained Bash harness that fabricates a PATH,
systemd/mkinitcpio versions, LUKS/TPM/bootloader output, and config files.

**Why.** The checks are destructive to reproduce on real disks. The harness runs
anywhere, needs no root, and covers 106 assertions, including legacy systemd,
dracut, crypttab, mkinitcpio ≥ 42, and the `lsblk` tree-character regression.

### ADR-011 — Hard rename to `tpm-fde-doctor`

**Decision.** Rename the executable from `verify-tpm-fde.sh` to
`tpm-fde-doctor.sh` and the harness to `test/test-tpm-fde-doctor.sh`. No
compatibility symlink.

**Why.** “Doctor” communicates diagnosis plus prescription, matches the read-only
diagnostic behavior, and avoids generic names like `tpm-helper` or the existing
Canonical `tpm-backed-fde-check` name.

### ADR-012 — Docs split and legacy untracked

**Decision.** Keep `README.md` as an overview and move details into `doc/`.
Gitignore `legacy/` entirely and keep its inventory in `doc/legacy.md`.

**Why.** The README had grown into a setup guide, troubleshooting manual, and
reference list. A small README plus focused docs is easier to maintain. The
legacy files contain hardware-specific history and destructive old commands, so
they should not be part of the repository; the tracked summary preserves the
review notes.

### ADR-013 — Stay on Bash for the 0.2.x line

**Decision.** Continue with Bash for 0.2.x. Revisit Python when the migration
triggers in `TODO.md` are met.

**Why.** The tool is mostly orchestration of existing CLI tools; it is
shellcheck-clean, has 106 offline assertions, and the zero-dependency property is
valuable for a rescue/diagnostic tool. Python 3.14 is available on the validated
CachyOS systems, so migration remains feasible, but the rewrite cost and added
runtime dependency are not justified yet. The triggers are documented in
`TODO.md` (size, structured `--json` output, PCR policy work, hibernation plus
multiple distros, or a desire for a `pytest` suite).

### ADR-014 — Verbose/debug tracing to stderr

**Decision.** Add `--verbose`/`-v` for context and `--debug`/`-d` for command
traces (implying verbose). Both write to stderr and do not change stdout or the
exit code.

**Why.** Real-target testing needs visibility into detection decisions
(versions, generator, config sources, unprivileged-to-root retries) without
polluting the report or `--dump` output. Keeping traces on stderr also lets
users pipe the report safely.

### ADR-015 — Action mode (`--fix`) with BIOS-only manual steps

**Decision.** Add `--fix` to execute the setup phases the tool can perform:
install missing packages, create/enroll/sign Secure Boot keys, create a recovery
key, enroll the TPM2 token, rebuild the initramfs, and verify. Add `--dry-run`
and `--yes`, and keep phase-level confirmations.

**Why.** Printing command lists shifted the work back to the user and produced
unhelpful ordering advice (for example, telling the user to install tools that
were already present, or to run `sbctl` before the firmware was in Setup Mode).
The tool can inspect the state, run the commands itself, and stop only for
actions that genuinely require a human: BIOS changes and reboots. The default
run still changes nothing until the user accepts the single offer (ADR-016);
`--check` forces a pure report.

### ADR-016 — Default offers the fix; `--check` is read-only; offer a firmware reboot

**Decision.** The default run diagnoses, prints the report, and then makes **one**
interactive offer to continue with the automated setup. Accepted → it runs the
same phases as `--fix`. Declined, non-interactive, `--no-sudo`, `--dump`, or new
`--check` → it stops after the report. After it identifies a BIOS action, it
offers `systemctl reboot --firmware-setup` so the user does not have to reboot
by hand.

**Why.** Users wanted the tool to act, not to print homework, but also not to
start changing the boot chain without consent. Making the offer the default,
with `--check` as the explicit read-only mode and `--fix` as the explicit
action mode, keeps both properties. The firmware-setup reboot is the one
remaining manual step that can be automated safely; it is still gated by a
confirmation (never auto-rebooted by `--yes`).

### ADR-017 — Sign and verify the bootloader; enroll only with Secure Boot on

**Decision.** In Setup Mode the tool creates/enrolls keys, signs the EFI
binaries, rebuilds the initramfs once so the `sbctl` post-hook signs the
kernels, verifies the bootloader signature with `sbverify`, and only then asks
the user to enable Secure Boot. If a bootloader binary is still unsigned it
stops instead of advancing. The TPM2 token is enrolled only when Secure Boot is
enabled in user mode.

**Why.** Enabling Secure Boot with an unsigned Limine/BOOTX64 prevents boot; a
real target had `/boot` unreadable to the user, so existence checks and
`sbctl sign` silently skipped the loader. Probing as root and verifying with
`sbverify` closes that gap. PCR 7 seals the *current* Secure Boot state, so an
enrollment made while Secure Boot is off would stop working the moment it is
turned on; the token must wait until the final state is active. Some firmware
marks `PK`/`KEK`/`db` immutable; the tool clears that flag (`chattr -i`) and
retries the enrollment, since sbctl cannot write otherwise. After enrollment it
re-reads `SetupMode`; if the firmware still reports Setup Mode it stops and asks
for a normal reboot instead of telling the user to enable Secure Boot.

## Consequences

- The tool stays auditable and zero-dependency, at the cost of manual parsing
  and a larger Bash harness.
- `SKIP` and `WARN` are first-class states; consumers must not treat exit `0`
  alone as “fully verified”.
- Legacy scripts cannot be used as-is; they are reference material only.
- Documentation is split, so links must be kept in sync.

## Open questions

- **Python vs Bash.** See `TODO.md` for the migration trigger. Python 3.14 is
  available on the validated CachyOS systems, but the zero-dependency property
  is valuable for a rescue diagnostic.
- **Hibernation.** Resume/swap checks need additional parsing and hardware
  testing; see `TODO.md`.
- **PCR policies.** `--tpm2-public-key` / `systemd-measure` are not validated;
  the tool focuses on the common PCR 7 token flow.
