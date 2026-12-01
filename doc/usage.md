# Usage and options

## Requirements

- Bash 5.x and coreutils.
- `systemd-cryptenroll` (systemd), `cryptsetup`, `lsblk`, `findmnt`.
- For Secure Boot checks: `sbctl`, `bootctl`, or `mokutil` (any one).
- For the unlock test: `systemd-cryptsetup` (systemd).

The script has no runtime dependencies beyond the tools it inspects.

## Quick start

```bash
./tpm-fde-doctor.sh --help      # options
./tpm-fde-doctor.sh --steps     # full setup checklist
./tpm-fde-doctor.sh             # diagnose this machine
./tpm-fde-doctor.sh --dump      # copy-pasteable bundle for remote help
./tpm-fde-doctor.sh --test-unlock
```

## Options

| Option | Effect |
| --- | --- |
| `-h`, `--help` | Show help and exit. |
| `--steps` | Print the high-level setup checklist and exit. |
| `--device DEV` | Use `DEV` as the LUKS partition instead of auto-detection. |
| `--no-sudo` | Never call sudo; privileged checks report `SKIP`. |
| `--no-recovery-key` | Do not create a recovery key (the passphrase keyslot remains the fallback). |
| `--askpass` | Use `sudo -A` with an askpass helper instead of a terminal prompt. |
| `--test-unlock` | Try the enrolled token by attaching a throw-away mapping. |
| `--fix` | Run the setup steps: install tools, enroll Secure Boot keys/token, rebuild, verify. Stops for BIOS/reboot. |
| `--check` | Diagnose only: never offer or run fixes (read-only). The default run offers the fix once; `--check` suppresses that offer. |
| `--dry-run` | With `--fix`, print the plan without executing anything. |
| `-y`, `--yes` | Do not ask for confirmation (use with `--fix`). |
| `--dump` | Print a copy-pasteable diagnostic bundle and exit 0. |
| `--quiet` | Only show problems and the summary. |
| `-v`, `--verbose` | Print extra diagnostics to stderr. |
| `-d`, `--debug` | Print command traces and decisions (implies `-v`). |
| `-V`, `--version` | Show the version and exit. |

## Default behaviour

With no `--fix`/`--check`, the run diagnoses and then makes **one** interactive
offer to apply the missing steps. Accepting runs the same phases as `--fix`;
declining (or a non-interactive shell, `--no-sudo`, `--dump`, or `--check`) stops
after the report. Nothing changes before you accept.

At a BIOS step the tool also offers `systemctl reboot --firmware-setup`, so you
go straight to the firmware UI without timing a key press at POST. That reboot is
never automatic: `--yes` skips phase confirmations but not this prompt.

## Sudo model

**Elevation is on demand** (the same pattern as `nebula-manager`'s `lib/system.sh`).
The script never runs `sudo -v` up front. When a check or action needs root it:

1. tries the operation unprivileged first;
2. if that fails, prints **why** root is needed and the exact command, then runs
   that single command through `sudo` (one prompt, cached for the rest of the
   run).

Example:

```
[?] Administrator privileges required: read the LUKS header on /dev/nvme0n1p2
    command: sudo cryptsetup luksDump /dev/nvme0n1p2
```

This works on a fresh CachyOS install and over `ssh -t`. There is no
ksshaskpass requirement.

- `--askpass` uses `sudo -A` for the actual action and looks for `ksshaskpass`,
  `ssh-askpass`, or `x11-ssh-askpass`.
- `--no-sudo` runs only unprivileged checks. Privileged checks become `SKIP`,
  and the summary explains that root-only checks were skipped.
- Without a terminal, an askpass helper, or passwordless sudo, the script warns
  and records a `SKIP` instead of hanging or failing hard.
- `--fix` uses the same mechanism, so `./tpm-fde-doctor.sh --fix` is enough;
  you will be asked for sudo only when a privileged step actually runs.

## Verbose and debug

Both flags write to **stderr**, so the normal report and `--dump` output stay
clean. They do not change the exit code.

- `--verbose` prints detected versions, the initramfs generator, config sources,
  and decision flags.
- `--debug` adds the external commands and their return codes, including
  unprivileged-to-root retries.

```bash
./tpm-fde-doctor.sh --verbose
./tpm-fde-doctor.sh --debug --no-sudo
```

## Fix mode

`./tpm-fde-doctor.sh --fix` is the actionable mode (it raises sudo on demand);
it is also what the default run offers. It announces each phase and explains why
it is needed; sensitive steps (package install, key enrollment, the optional
recovery key, token enrollment) ask first, while the safe initramfs rebuild runs
directly:

1. Install `sbctl`, `sbsigntools`, and `tpm2-tss` **only if missing**.
2. Read `sbctl status` and determine whether the firmware is in Setup Mode, has
   keys enrolled, or already has Secure Boot enabled.
3. If Setup Mode: `sbctl create-keys` (only if needed), `sbctl enroll-keys -m`,
   `sbctl sign-all`, rebuild the initramfs once so the `sbctl` post-hook signs
   the kernels, then sign the Limine/BOOTX64 EFI binaries explicitly. If the
   firmware marks `PK`/`KEK`/`db` immutable, it clears that flag (`chattr -i`)
   and retries the enrollment.
4. Verify the bootloader with `sbverify`. If it is still unsigned, stop: an
   unsigned loader will not boot with Secure Boot enabled.
5. If the firmware needs a BIOS change, print the exact action, offer to reboot
   straight into the firmware setup, and stop:
   - enter Setup Mode / clear Secure Boot keys, or
   - enable Secure Boot with the enrolled keys.
   Re-run `--fix` (or the default command) after the reboot.
6. If Secure Boot is enabled: optionally create a recovery key if none exists
   (printed once; store it offline; skip with `--no-recovery-key` or answer no —
   the passphrase still unlocks if the TPM fails), enroll the TPM2 token with
   PCR 7, rebuild the initramfs, and verify with
   `cryptsetup open --test-passphrase --token-only` (no passphrase prompt).
7. Print the reboot hint.

The token is enrolled **only after Secure Boot is on**: PCR 7 seals the current
Secure Boot state, so enrolling while it is off would produce a token that stops
working once you enable it.

Safety:

- `--dry-run` prints the plan without executing.
- `--yes` skips confirmations; use it only when you have read the plan.
- It never tells you to enable Secure Boot until the bootloader verifies as
  signed (`sbverify`), and it stops otherwise.
- It never runs `--wipe-slot=all`. Token replacement uses `--wipe-slot=tpm2`
  after confirmation.
- TPM enrollment needs an interactive terminal (use `ssh -t` remotely).
- BIOS changes remain manual; the reboot into firmware setup is offered and
  always confirmed (`--yes` never auto-reboots).

## Output

The report prints one line per check with `OK`, `WARN`, `FAIL`, or `SKIP`, then
a numbered list of next steps. Warnings do not change the exit code; failures
do.

## `--dump`

`--dump` prints the block between:

```text
===== BEGIN TPM-FDE DIAGNOSTIC DUMP =====
...
===== END TPM-FDE DIAGNOSTIC DUMP =====
```

Share that block when asking for help. It includes the kernel cmdline, LUKS
header summary, keyslots/tokens, TPM list, Secure Boot status, initramfs
configuration, and relevant packages.

## `--test-unlock`

This runs:

```bash
cryptsetup open --test-passphrase --token-only <device>
```

`--token-only` never falls back to a passphrase prompt, so it is safe inside the
tool and on a live root: it only asks the token plugin to unlock the volume and
reports whether it would succeed. Use it **before** rebooting. If it fails, the
passphrase fallback still works; check `journalctl -b -g tpm` for the reason.

`systemd-cryptsetup attach ...` is the ArchWiki test, but it must run while the
volume is **closed**; on the live root it can fall back to a passphrase prompt
and hang, which is why the tool does not use it.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | No failed checks |
| `1` | At least one required check failed, or `--fix` stopped for a BIOS/reboot step |
| `2` | Usage error |

## Testing

```bash
./test/test-tpm-fde-doctor.sh       # quiet
./test/test-tpm-fde-doctor.sh -v    # verbose
```

The harness is offline and never touches the real system. It covers 174
assertions, including modern auto-token behavior, legacy systemd, dracut,
crypttab, mkinitcpio ≥ 42, Secure Boot fallback, `--verbose`, `--debug`,
`--test-unlock`, `--dump`, `--no-sudo`, `--no-recovery-key`, on-demand elevation,
bootloader signing/`sbverify`, immutable-efivar recovery, and the Setup Mode
persistence guard.
