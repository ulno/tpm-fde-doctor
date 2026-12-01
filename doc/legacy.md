# Legacy files (untracked)

`legacy/` is intentionally **gitignored** and is not part of the released tool.
This document is the tracked summary. The files remain locally for historical
reference only.

Do **not** run them. They are superseded by `../tpm-fde-doctor.sh` and
`../test/test-tpm-fde-doctor.sh`.

## Inventory and review notes

| File | What it did | Artifacts / risks to review later |
| --- | --- | --- |
| `fix-secure-boot.sh` | sbctl verify/sign, mkinitcpio, disable `systemd-boot-update`, re-enroll TPM | Hard-coded `/dev/nvme0n1p2`; `--wipe-slot tpm2` is destructive; assumes systemd-boot; PCR `1+7`; copies a polkit rule. No secrets. |
| `setup-secureboot-helper.sh` | End-to-end sbctl/TPM/polkit/pacman-hook helper | `--wipe-slot tpm2` is destructive; writes a polkit rule (sanitized to `unix-group:wheel`); signs EFI binaries; disables `systemd-boot-update`; auto-detects a disk with a fallback. No secrets. |
| `test-verify-tpm-fde.sh` | Old fake-environment harness | Fake `sudo` does `exec "$@"`, so it does not strip `sudo -A`; known not to pass. Uses a synthetic UUID now. Review whether to delete. |
| `setup-evil-maid-attack-arch-framework.log` | Sanitized shell history | Still contains package names (`illuminanced`, `fan-control`), `/dev/nvme0n1p2`, and `fwupdtpmevlog`. No UUIDs, hostnames, usernames, keys, or country codes. Review whether to keep or delete. |

## Sanitization applied

- Real LUKS UUID in old test fixtures → synthetic
  `11111111-2222-3333-4444-555555555555`.
- Username in the old polkit rule → `unix-group:wheel`.
- Hardware-specific sensor file → `laptop-sensors.conf`.
- GPU-specific backlight path → `backlight0`.
- Framework-specific fan control → `fan-control`.
- Country code → `<COUNTRY>`.

## Review checklist for later

- [ ] Decide whether to delete `legacy/` entirely. It is untracked and ignored.
- [ ] If keeping the log, decide whether package names (`illuminanced`,
  `fan-control`, `fwupdtpmevlog`) and `/dev/nvme0n1p2` are acceptable.
- [ ] Spot-check the ignored files locally with `grep -R` (they are invisible to
  `git grep` because `legacy/` is ignored).
- [ ] Never run the legacy scripts as-is: they can wipe TPM slots, rewrite
  polkit rules, and sign/overwrite EFI binaries.
