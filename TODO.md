# TODO / roadmap

## Next: hibernation support

Hibernation (suspend-to-disk) is not checked yet. Add it in a later release.

- [ ] Detect whether the kernel supports hibernation
  (`/sys/power/state` contains `disk`, `CONFIG_HIBERNATION`).
- [ ] Detect the resume device: `resume=UUID=...` in `/proc/cmdline`, swap
  partition/file, `resume_offset=` for swap files.
- [ ] Check that the initramfs includes the resume hook/module
  (mkinitcpio `resume`, dracut `resume`).
- [ ] Check swap sizing vs RAM and whether swap is encrypted (LUKS or random
  key); unencrypted swap leaks memory contents.
- [ ] Explain the TPM/PCR interaction: resume may need a different unlock path,
  and PCR 7/11 policies can change across hibernate/resume.
- [ ] Add harness scenarios for: no swap, unencrypted swap, encrypted swap with
  `resume=`, swapfile with `resume_offset=`, and a missing initramfs resume
  hook.
- [ ] Test on real CachyOS laptops before claiming support.

## Python migration trigger

Current decision: **stay on Bash** for the 0.2.x line.

Revisit Python 3 (stdlib only) if any of these become true:

- [ ] The script grows past roughly 1500 lines, or the harness past roughly
  1000 lines.
- [ ] We need structured `--json` output as a first-class feature.
- [ ] We need robust parsing of `systemd-cryptenroll --json` or PCR/policy data.
- [ ] Hibernation + PCR policies + multiple distros push the branching beyond
  what is comfortable in Bash.
- [ ] We want `pytest`-style parameterized tests instead of the fake harness.

If we move, keep a single-file `tpm-fde-doctor` entry point and avoid
third-party dependencies. A thin Bash wrapper is acceptable only if it does not
duplicate logic.

## Fix mode

- [x] Run `--fix` end-to-end on a fresh laptop through the BIOS/reboot steps
  (2026-12-01).
- [x] Default run offers the automatic setup; `--check` is read-only and
  `--fix` starts immediately.
- [x] Offer `systemctl reboot --firmware-setup` at a BIOS step (always
  confirmed; `--yes` never auto-reboots).
- [x] Harness coverage for the `--fix --yes` happy path (recovery key, token
  enrollment, rebuild, verify) and for the default offer / firmware reboot.
- [x] Fresh-install laptop: default → offer → firmware reboot into Setup Mode →
  enable Secure Boot → token enrollment. Confirmed the on-demand sudo prompts
  feel right and no manual `sbctl`/`systemd-cryptenroll` call was needed; the
  laptop now boots to the user login with no FDE passphrase prompt (2026-12-01).
- [ ] Consider automating safe mkinitcpio hook edits and dracut config writes
  (with backups and confirmation) instead of only detecting them.
- [x] Handle immutable efivars automatically: detect `File is immutable` from
  `sbctl enroll-keys`, `chattr -i` the PK/KEK/db/dbx variables, and retry.
- [ ] Add a `--fix --resume` concept if the multi-reboot flow needs clearer
  state tracking.

## Testing and CI

- [x] Offline coverage for on-demand elevation: no unnecessary sudo, reason +
  exact command when a prompt is due, `-A` only with `--askpass`, and the
  no-terminal degradation to `SKIP`.
- [x] Verified a non-TTY SSH run warns/skips instead of hanging on a sudo prompt.
- [ ] Run `doc/test-plan.md` on the fresh CachyOS laptop and feed the results
  back into the harness and docs.
- [ ] Add a CI job that runs `shellcheck -x` and
  `./test/test-tpm-fde-doctor.sh`.
- [ ] Add a test for `--quiet` and `--version`.
- [ ] Add a test for `--device` with a LUKS1 device.
- [ ] Add a test for a missing `systemd-cryptenroll`.
- [ ] Run the harness on a fresh CachyOS VM and on a dracut system.

## Packaging and distribution

- [ ] AUR package (`tpm-fde-doctor`) with the script, docs, and license.
- [ ] Install man page or `--help`-generated documentation.
- [ ] Release tarball with a checksum.
- [ ] Decide whether to ship a `tpm-fde-doctor` symlink for shorter invocation.

## Documentation

- [ ] Add screenshots or terminal transcripts of a real diagnosis.
- [ ] Add a short “what changed” changelog.
- [ ] Keep `doc/references.md` dated; re-verify after major distro/systemd
  changes.
- [ ] Review `doc/legacy.md` and decide whether to delete `legacy/` entirely.

## Legacy review

- [ ] Confirm `legacy/` remains gitignored and no secrets leak into a future
  commit.
- [ ] Decide whether to delete the sanitized shell history or keep it locally.
- [ ] Never run the legacy scripts as-is; see `doc/legacy.md`.
