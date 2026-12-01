# tpm-fde-doctor

`tpm-fde-doctor.sh` is a **read-only** Bash diagnostic for Arch-based systems
(CachyOS, Arch Linux) that use LUKS2 root encryption and want TPM2 auto-unlock
with Limine. It reports what is ready, what is missing, and prints exact commands
to finish the setup. It never enrolls keys, edits configs, or wipes slots.

Current version: **0.2.9** (tested on CachyOS kernels 7.3.5, systemd 262,
mkinitcpio 42, Limine). The project is pre-1.0: versions are `0.x.y`; 1.0 is
reserved for the first public release.

## Quick start

```bash
./tpm-fde-doctor.sh --help      # options
./tpm-fde-doctor.sh --steps     # full setup checklist
./tpm-fde-doctor.sh             # diagnose, then offer to apply the steps
./tpm-fde-doctor.sh --check     # diagnose only, never offer or change anything
./tpm-fde-doctor.sh --dump      # copy-pasteable bundle for remote help
./tpm-fde-doctor.sh --test-unlock
./tpm-fde-doctor.sh --verbose   # extra diagnostics to stderr
./tpm-fde-doctor.sh --debug     # command traces (implies --verbose)

./tpm-fde-doctor.sh --fix           # run the setup steps (raises sudo on demand)
./tpm-fde-doctor.sh --fix --dry-run # preview the fix plan

./test/test-tpm-fde-doctor.sh   # offline test suite (174 checks)
```

Exit codes: `0` = no failed checks, `1` = failed checks, `2` = usage error.

## What it checks

- The root LUKS device (raw `lsblk`, LVM-on-LUKS aware) and LUKS2 + UUID.
- Secure Boot tooling: `sbctl`, `sbsigntools`, `tpm2-tss` (checked without root).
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

## Default behaviour

Running with no flags diagnoses the machine and then makes **one** offer to apply
the missing steps automatically. Decline (or run `--check`) to stop at the
report; run `--fix` to start immediately. Nothing is changed before you accept.

When a BIOS action is needed, the tool offers to reboot straight into the
firmware (UEFI) setup (`systemctl reboot --firmware-setup`) so you don't have to
time a key press at POST. You are always asked first — `--yes` never auto-reboots.

## Sudo

**Elevation is on demand.** The script does not run `sudo -v` up front. It only
asks for sudo at the moment a privileged read or action is actually needed, and
before the prompt it prints **why** root is needed and the exact command it will
run. A second privileged step reuses sudo's cached credentials, so you are
normally asked once. It works like `nebula-manager`'s `elevate` helper: no
ksshaskpass requirement, no homework.

- Over SSH, use `ssh -t` so sudo can prompt on the terminal.
- `--askpass` opts into `sudo -A` with `ksshaskpass`, `ssh-askpass`, or
  `x11-ssh-askpass` for GUI / no-terminal contexts.
- `--no-sudo` never calls sudo; privileged checks become `SKIP` instead of
  failing.

Example prompt you will see only when a password is needed:

```
[?] Administrator privileges required: read the LUKS header on /dev/nvme0n1p2
    command: sudo cryptsetup luksDump /dev/nvme0n1p2
```

See [doc/usage.md](doc/usage.md) for all options and output.

## Fix mode

`./tpm-fde-doctor.sh --fix` (or accepting the offer at the end of a normal run)
performs the steps the tool can (it raises sudo by itself, only when a step needs
it):

- installs `sbctl`, `sbsigntools`, and `tpm2-tss` **only if missing**;
- reads `sbctl status` and tells you the exact BIOS action (enter Setup Mode, or
  enable Secure Boot);
- creates/enrolls Secure Boot keys, signs the EFI binaries, rebuilds once so the
  `sbctl` hook signs the kernels, and **verifies the bootloader signature**;
  it refuses to send you to "enable Secure Boot" if a bootloader binary is
  still unsigned (an unsigned loader would not boot with Secure Boot on);
  if the firmware marks `PK`/`KEK`/`db` immutable, it clears that attribute
  (`chattr -i`) and retries the enrollment automatically;
- optionally creates a recovery key if none exists — an independent fallback
  if you ever lose the passphrase or its keyslot is damaged (skip it with
  `--no-recovery-key` or by answering no; your passphrase still unlocks if the
  TPM fails);
- enrolls the TPM2 token with PCR 7 **only after Secure Boot is on** (enrolling
  earlier would seal the wrong state);
- rebuilds the initramfs and verifies the token with a token-only check (no
  passphrase prompt).

It stops only for **BIOS actions and reboots**; everything else is executed by
the tool. Each phase is announced with its reason; sensitive steps (package
install, key enrollment, the optional recovery key, token enrollment) ask for
confirmation, while the safe initramfs rebuild does not.
At a BIOS step it offers to reboot into the firmware setup for you. Use `--yes`
for non-interactive runs (this never auto-reboots) and `--dry-run` to preview.
It never runs `--wipe-slot=all`; to replace a token it uses `--wipe-slot=tpm2`
after confirmation.

## Verbose / debug

`--verbose` (`-v`) prints the detected systemd/mkinitcpio versions, initramfs
generator, config sources, the current **PCR 7** value and the
`SecureBoot`/`SetupMode` efivar values, and decision flags to stderr. `--debug`
(`-d`) adds the external commands and their return codes. Neither changes the
report or the exit code. Use the PCR 7 value to confirm it changes after you
enable Secure Boot (it must, per the TPM spec).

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

## Security notes (read this)

TPM2 + Secure Boot + PCR 7 is a real improvement over a default Linux install
(passphrase-only, often without Secure Boot): it stops offline disk access and
naive bootloader tampering, and it fails closed to a passphrase when the boot
state changes. It is **not** a guarantee against a determined attacker with
physical access and time. PCR 7 alone does not measure the initramfs or kernel
command line; fTPM fault injection (faulTPM), DMA, cold boot, and bus sniffing
are documented. The “any machine left alone is compromised” stance is a
legitimate high-end threat model.

See [doc/threat-model.md](doc/threat-model.md) for the honest threat model, a
hardening ladder (PIN, PCR 9/11/14, `systemd-pcrlock`, IOMMU), and the
communities where this is debated (Universal Blue, Fedora Discussion, Arch
forums, CachyOS forum, LWN, BSI, faulTPM).

Pragmatically: most compromise is opportunistic. Making your laptop fail closed
to a passphrase, with Secure Boot and an updated firmware, usually moves an
attacker to an easier machine in the room. That is a real benefit, not a
guarantee — see the threat-model page for the limits.

## Other distributions (prior art)

The same problem is being solved elsewhere; it is useful context and a check on
our own claims:

- **Fedora-based Universal Blue images (Aurora, Bluefin, Bazzite)** expose a
  one-command path: `ujust toggle-tpm2` (older images: `ujust
  setup-luks-tpm-unlock`). Convenience is not the same as measured boot: a
  security review ([projectbluefin/common#1496](https://github.com/projectbluefin/common/issues/1496))
  found the recipe could enroll with an empty PCR set when no PIN was chosen,
  which lets any OS booted on the machine unseal the key; a fix binding PCR 7
  is proposed in [PR #1497](https://github.com/projectbluefin/common/pull/1497).
  This tool uses PCR 7 and refuses to enroll while Secure Boot is off.
- **openSUSE Tumbleweed / MicroOS** support TPM2-backed FDE through
  `sdbootutil`: `sdbootutil enroll --method tpm2` (optionally
  `--ask-recovery-pin`, or `--method tpm2+pin`). It predicts future
  measurements with `systemd-pcrlock` so kernel/initrd updates keep working, and
  keeps a recovery PIN. The installer/bootloader path (YaST2/Agama,
  systemd-boot or grub2-bls, Btrfs/snapper) is still more involved than one
  command.
- **Plain Fedora Workstation/Silverblue** has no single built-in command; the
  documented path is `systemd-cryptenroll` + dracut/crypttab.

CachyOS/Arch + Limine still has no integrated path, which is the gap this tool
fills. Links in this section were verified on 2026-12-01.

## Documentation

- [Design and checks](doc/design.md)
- [Architecture decisions](doc/architecture-decisions.md)
- [Usage and options](doc/usage.md)
- [Fresh CachyOS + Limine setup](doc/cachyos-limine-setup.md)
- [Troubleshooting and recovery](doc/troubleshooting.md)
- [Threat model and critical discussion](doc/threat-model.md)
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

The harness is offline and never touches the real system. It covers 174
assertions, including modern auto-token behavior, legacy systemd, dracut,
crypttab, mkinitcpio ≥ 42, Secure Boot fallback, `--test-unlock`, `--dump`,
`--no-sudo`, on-demand elevation (no unnecessary sudo, reason + exact command
when a prompt is due, `-A` only with `--askpass`), bootloader signing and
`sbverify` verification, immutable-efivar recovery, and the fake-sudo paths. It
also simulates `lsblk` tree characters unless `-r` is used, which catches a
real device-resolution bug.

Validated on two CachyOS laptops on 2026-12-01: a working reference, and a
fresh install taken end-to-end through the BIOS steps. The fresh install now
boots straight to the user login with **no FDE passphrase prompt** (TPM2 token
on PCR 7, Secure Boot enabled).

## Remote diagnosis

On the affected machine:

```bash
./tpm-fde-doctor.sh --dump
```

Share the block between the two `TPM-FDE DIAGNOSTIC DUMP` markers. For a full
privileged run over SSH, use `ssh -t` so sudo can prompt.

## License

MIT — see [LICENSE](LICENSE).
