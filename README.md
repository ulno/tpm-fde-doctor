# tpm-fde-doctor

`tpm-fde-doctor.sh` is a **read-only** Bash diagnostic for Arch-based systems
(CachyOS, Arch Linux) that use LUKS2 root encryption and want TPM2 auto-unlock
with Limine. It reports what is ready, what is missing, and prints exact commands
to finish the setup. It never enrolls keys, edits configs, or wipes slots.

Current version: **2.2** (tested on CachyOS kernels 7.3.5, systemd 262,
mkinitcpio 42, Limine).

## Quick start

```bash
./tpm-fde-doctor.sh --help      # options
./tpm-fde-doctor.sh --steps     # full setup checklist
./tpm-fde-doctor.sh             # diagnose this machine
./tpm-fde-doctor.sh --dump      # copy-pasteable bundle for remote help
./tpm-fde-doctor.sh --test-unlock
./tpm-fde-doctor.sh --verbose   # extra diagnostics to stderr
./tpm-fde-doctor.sh --debug     # command traces (implies --verbose)

./test/test-tpm-fde-doctor.sh   # offline test suite (96 checks)
```

Exit codes: `0` = no failed checks, `1` = failed checks, `2` = usage error.

## What it checks

- The root LUKS device (raw `lsblk`, LVM-on-LUKS aware) and LUKS2 + UUID.
- Secure Boot in **user mode** (`sbctl` → `bootctl` → `mokutil`).
- TPM 2.0, an enrolled `tpm2` keyslot, and the `systemd-tpm2` token plugin.
- The initramfs can locate the root (`rd.luks.uuid`/`rd.luks.name`, crypttab, or
  `root=/dev/mapper/...`).
- TPM unlock is configured either explicitly (`tpm2-device=auto`) or via the
  automatic LUKS2 token plugins available since systemd 255.
- mkinitcpio `systemd` + `sd-encrypt`, or dracut `tpm2-tss` + token plugin.
- mkinitcpio ≥ 42 PCR changes (Arch news 2026-09-22) and the need to re-enroll.
- Optional `--test-unlock` to prove the token works before rebooting.

See [doc/design.md](doc/design.md) for the full check table and security model.

## Sudo

The default is **passthrough**: the script asks for your password once on the
terminal with `sudo -v`, then reuses the cached credentials. No ksshaskpass
requirement. Over SSH use `ssh -t`.

- `--askpass` opts into `sudo -A` with an askpass helper.
- `--no-sudo` runs unprivileged checks; privileged ones are reported as `SKIP`.

See [doc/usage.md](doc/usage.md) for all options and output.

## Verbose / debug

`--verbose` (`-v`) prints the detected systemd/mkinitcpio versions, initramfs
generator, config sources, and decision flags to stderr. `--debug` (`-d`) adds
the external commands and their return codes. Neither changes the report or the
exit code.

```bash
./tpm-fde-doctor.sh --verbose
./tpm-fde-doctor.sh --debug --no-sudo
```

## Fresh CachyOS + Limine

Fresh 2026 CachyOS installs already ship LUKS2, systemd + `sd-encrypt`, and a
root reference such as `rd.luks.name=<UUID>=root` or `rd.luks.uuid=<UUID>`.
Since systemd 255 the enrolled token is used automatically when no keyfile is
configured, so `rd.luks.options=tpm2-device=auto` is optional there. The usual
missing pieces are Secure Boot and the token itself.

The full recipe — including `sbctl`, `limine-mkinitcpio`/`limine-dracut`,
recovery keys, PCR 7, verification, and mkinitcpio ≥ 42 re-enrollment — is in
[doc/cachyos-limine-setup.md](doc/cachyos-limine-setup.md).

## Documentation

- [Design and checks](doc/design.md)
- [Architecture decisions](doc/architecture-decisions.md)
- [Usage and options](doc/usage.md)
- [Fresh CachyOS + Limine setup](doc/cachyos-limine-setup.md)
- [Troubleshooting and recovery](doc/troubleshooting.md)
- [Target-laptop test plan](doc/test-plan.md)
- [References (verified 2026-12-01)](doc/references.md)
- [Legacy files (untracked)](doc/legacy.md)
- [User story: ulno, the nomadic Linux professor](doc/user-story-ulno.md)
- [TODO / roadmap](TODO.md)

## Testing

```bash
./test/test-tpm-fde-doctor.sh       # quiet
./test/test-tpm-fde-doctor.sh -v    # verbose
```

The harness is offline and never touches the real system. It covers 96
assertions, including modern auto-token behavior, legacy systemd, dracut,
crypttab, mkinitcpio ≥ 42, Secure Boot fallback, `--test-unlock`, `--dump`,
`--no-sudo`, and the sudo passthrough path. It also simulates `lsblk` tree
characters unless `-r` is used, which catches a real device-resolution bug.

Validated on two CachyOS laptops (a working reference and a fresh install) on
2026-12-01.

## Remote diagnosis

On the affected machine:

```bash
./tpm-fde-doctor.sh --dump
```

Share the block between the two `TPM-FDE DIAGNOSTIC DUMP` markers. For a full
privileged run over SSH, use `ssh -t` so sudo can prompt.

## License

MIT — see [LICENSE](LICENSE).
