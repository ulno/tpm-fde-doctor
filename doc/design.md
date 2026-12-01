# Design and checks

`tpm-fde-doctor` diagnoses the boot chain and can apply the missing steps. It
never enrolls keys, edits configs, converts containers, or wipes slots without
explicit consent. It answers three questions:

1. Is the current boot chain ready for TPM2-backed LUKS2 unlocking?
2. If not, exactly what is missing?
3. Which steps finish the job safely — and can the tool do them now?

The default run reports and then makes one offer to apply the steps; `--check` is
the strictly read-only mode and `--fix` starts the action mode immediately.

The target is Arch-based systems (CachyOS, Arch Linux) with a LUKS2 root,
mkinitcpio or dracut, and Limine (or a UKI/cmdline setup). GRUB and booster are
out of scope.

## What is checked

| Check | Pass condition |
| --- | --- |
| Root device | Root is on a LUKS device (raw `lsblk`, handles `/dev/mapper`, `/dev/dm-*`, LVM-on-LUKS) |
| Tooling | `sbctl`, `sbsigntools` (`sbsign`/`sbverify`), `tpm2-tss` available (no root needed) |
| LUKS version | LUKS2, with UUID |
| Secure Boot | enabled in **user mode** (`sbctl` → `bootctl` → `mokutil`) |
| TPM | TPM 2.0 enumerated by `systemd-cryptenroll` |
| TPM2 token | a `tpm2` keyslot exists |
| Token plugin | `libcryptsetup-token-systemd-tpm2.so` is installed |
| Root reference | `rd.luks.uuid`/`rd.luks.name`, a matching `/etc/crypttab[.initramfs]` entry, or `root=/dev/mapper/...` |
| TPM unlock option | explicit `tpm2-device=auto`, **or** automatic token activation |
| initramfs | mkinitcpio `systemd` + `sd-encrypt`, or dracut `tpm2-tss` + token plugin |
| mkinitcpio ≥ 42 | warns that PCRs changed and a token may need re-enrollment |
| Unlock test | opt-in `--test-unlock` verifies the token now |

Config sources: `/proc/cmdline`, `/etc/default/limine`, `/boot/limine.conf`,
`/etc/kernel/cmdline`, `/etc/kernel/uki.conf`, `/etc/limine-entry-tool.d/*.conf`,
`/etc/crypttab`, and `/etc/crypttab.initramfs`.

## Automatic token activation (systemd ≥ 255)

Since systemd 255, `systemd-cryptsetup` automatically tries LUKS2 token plugins
(including `systemd-tpm2`) when **no key file is configured**. This means an
explicit `rd.luks.options=tpm2-device=auto` is optional on current systems.

The doctor treats the option as satisfied when either:

- `tpm2-device=auto` is present in the cmdline or crypttab, or
- a token is enrolled, systemd ≥ 255, and the token plugin is installed.

It still recommends the explicit option on systemd < 255 or when the plugin is
missing.

## initramfs generators

The tool detects the generator from installed packages and config files:

- **mkinitcpio**: `HOOKS` must contain `systemd` and `sd-encrypt`.
- **dracut**: the config must include `tpm2-tss` and
  `libcryptsetup-token-systemd-tpm2.so`.

CachyOS rebuilds with `limine-mkinitcpio` or `limine-dracut`.

## mkinitcpio ≥ 42

Arch news (2026-09-22) notes that mkinitcpio 42 adds
`systemd-pcrosseparator.service`, changing PCRs 0–7, 9 and 12–14. A TPM2 token
created before that update must be re-enrolled. The doctor emits a warning when
this combination is detected; `--test-unlock` confirms whether the token still
works.

## Statuses and exit codes

| Status | Meaning |
| --- | --- |
| `OK` | Check passed |
| `FAIL` | Required prerequisite missing/unusable |
| `WARN` | Not fatal, but review it (e.g. mkinitcpio ≥ 42, skipped token state) |
| `SKIP` | A check needs root and elevation was not possible (`--no-sudo`, no terminal, declined) |

Privileges are requested **on demand** (see the sudo model in
[usage.md](usage.md#sudo-model)). Each privileged read/action is attempted
unprivileged first and, when root is needed, the tool prints the reason and exact
command before asking.

Exit codes: `0` = no failed checks, `1` = failed checks, `2` = usage error.
Skipped checks are not failures but prevent an “all good” claim.

## Fix mode

`--fix` (also offered at the end of the default run) is an action layer on top
of the checks. It:

- installs packages only when missing;
- runs `sbctl` commands only when the firmware is in Setup Mode;
- creates/enrolls keys, signs the EFI binaries, and rebuilds once so the `sbctl`
  post-hook signs the kernels;
- verifies the bootloader with `sbverify` and **stops** if it is still unsigned
  (enabling Secure Boot with an unsigned loader would fail to boot);
- stops and prints exact BIOS instructions when a human action is required
  (enter Setup Mode, enable Secure Boot), and offers a firmware-setup reboot;
- creates a recovery key only when none exists and only if the user accepts
  (the passphrase keyslot remains the primary fallback);
- enrolls/re-enrolls the TPM2 token **only once Secure Boot is on**, because PCR 7
  seals the current Secure Boot state and enabling it changes that state;
- rebuilds and verifies the initramfs.

Every phase is announced with a reason. `--dry-run` previews, `--yes` skips
confirmations, and `--wipe-slot=all` is never used. BIOS changes remain manual;
the reboot into firmware setup is offered but always confirmed.

## Security model

- PCR 7 is the Secure Boot **policy** register: enabling/disabling Secure Boot or
  changing PK/KEK/db/dbx changes it. Enroll the token only with Secure Boot
  enabled in user mode, and re-enroll after key/db changes.
- PCR 7 alone does **not** measure the initramfs or the kernel command line. An
  attacker who can modify them may still get the key. Higher PCRs (9/11/14), a
  UKI, `systemd-pcrlock`, or a PIN raise the bar; see
  [threat-model.md](threat-model.md) for the limits and the debate.
- PCR 7 is only meaningful when Secure Boot is **enabled in user mode** at
  enrollment time. Enrolling with Secure Boot off would let a rogue boot medium
  unlock the volume.
- Binding only to pre-boot PCRs (0–7) does not protect against a rogue root
  partition with copied metadata. The ArchWiki describes the PCR 15 +
  `tpm2-measure-pcr=yes` mitigation for `rd.luks.*` setups.
- Keep a recovery key offline and keep the passphrase slot. TPM state is fragile
  across firmware updates, Secure Boot key changes, TPM clears, and initramfs
  changes.
- Never use `--wipe-slot=all`. To replace a token use `--wipe-slot=tpm2`.
