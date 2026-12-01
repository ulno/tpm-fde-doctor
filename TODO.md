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

Current decision: **stay on Bash** for the 2.x line.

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

## Testing and CI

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
