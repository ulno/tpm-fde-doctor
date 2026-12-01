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
| `--askpass` | Use `sudo -A` with an askpass helper instead of a terminal prompt. |
| `--test-unlock` | Try the enrolled token by attaching a throw-away mapping. |
| `--dump` | Print a copy-pasteable diagnostic bundle and exit 0. |
| `--quiet` | Only show problems and the summary. |
| `-v`, `--verbose` | Print extra diagnostics to stderr. |
| `-d`, `--debug` | Print command traces and decisions (implies `-v`). |
| `-V`, `--version` | Show the version and exit. |

## Sudo model

The default is **passthrough**:

1. The script runs `sudo -v` once on the controlling terminal.
2. It then uses `sudo -n` for the privileged checks.

This works on a fresh CachyOS install and over `ssh -t`. There is no
ksshaskpass requirement.

- `--askpass` opts into `sudo -A` and looks for `ksshaskpass`, `ssh-askpass`,
  or `x11-ssh-askpass`.
- `--no-sudo` runs only unprivileged checks. Privileged checks become `SKIP`,
  and the summary recommends re-running with sudo.
- Without a terminal and without passwordless sudo, the script warns and
  continues instead of failing hard.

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
systemd-cryptsetup attach tpm-test <device> none tpm2-device=auto
systemd-cryptsetup detach tpm-test
```

It is safe and transient, but it creates a temporary mapping. Use it **before**
rebooting to prove the token works. If it fails, the passphrase fallback still
works.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | No failed checks |
| `1` | At least one required check failed |
| `2` | Usage error |

## Testing

```bash
./test/test-tpm-fde-doctor.sh       # quiet
./test/test-tpm-fde-doctor.sh -v    # verbose
```

The harness is offline and never touches the real system. It covers 96
assertions, including modern auto-token behavior, legacy systemd, dracut,
crypttab, mkinitcpio ≥ 42, Secure Boot fallback, `--verbose`, `--debug`,
`--test-unlock`, `--dump`, `--no-sudo`, and the sudo passthrough path.
