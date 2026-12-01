# Target-laptop test plan

Purpose: run `tpm-fde-doctor` on a fresh CachyOS + Limine laptop, let it perform
the setup steps, and collect the output to improve the tool.

Safety: `--fix` is interactive and asks before destructive phases. It never runs
`--wipe-slot=all`. The only manual steps are BIOS actions and reboots. You do
not need to prefix it with `sudo`: it raises sudo on demand and explains why.

## 0. Prepare

Copy the repository (or just the two files) to the target, then record the
baseline:

```bash
./tpm-fde-doctor.sh --version
uname -r
systemd-cryptenroll --version
mkinitcpio --version
```

Share those four lines.

## 1. Let the tool run (recommended)

```bash
./tpm-fde-doctor.sh
```

The default run diagnoses and then offers to apply the steps; answer `y`. (You can
also start it directly with `./tpm-fde-doctor.sh --fix`, or use `--check` for a
report only.) It asks for sudo itself, only when a step needs it (installing
packages, reading the LUKS header, enrolling keys/token, rebuilding).
`sudo ./tpm-fde-doctor.sh --fix` still works if you prefer to authenticate up
front.

It will:

- install `sbctl`/`sbsigntools`/`tpm2-tss` only if missing;
- read `sbctl status` and tell you the exact BIOS action:
  - enter Setup Mode / clear Secure Boot keys, or
  - enable Secure Boot with the enrolled keys;
- run `sbctl create-keys` (if needed), `sbctl enroll-keys -m`, and
  `sbctl sign-all`;
- create a recovery key if none exists (store it offline);
- enroll the TPM2 token with PCR 7;
- rebuild the initramfs;
- verify the token without a passphrase prompt:
  `sudo cryptsetup open --test-passphrase --token-only /dev/<luks-partition>`
  (or run `./tpm-fde-doctor.sh --test-unlock`).

Follow the BIOS prompt; the tool will offer to reboot straight into the firmware
setup (`systemctl reboot --firmware-setup`). After the BIOS change, run the same
command again. The tool continues from the new state. Share the full output of
each run.

To preview without executing:

```bash
./tpm-fde-doctor.sh --fix --dry-run
```

## 2. After the final reboot

```bash
./tpm-fde-doctor.sh --verbose
./tpm-fde-doctor.sh --test-unlock --verbose
```

Share both. This is the most useful comparison: before vs after. The tool should
refuse to send you to "enable Secure Boot" unless the Limine/BOOTX64 loader
verifies as signed (`sbverify`).

## 3. Unprivileged diagnostics (safe, no sudo)

```bash
./tpm-fde-doctor.sh --verbose --no-sudo
./tpm-fde-doctor.sh --debug --no-sudo
```

Share both. `--verbose` shows versions, generator, config sources, and decision
flags; `--debug` adds command traces.

## 4. Full dump

```bash
./tpm-fde-doctor.sh --dump > /tmp/tpm-fde-dump.txt
```

Share the block between:

```text
===== BEGIN TPM-FDE DIAGNOSTIC DUMP =====
...
===== END TPM-FDE DIAGNOSTIC DUMP =====
```

The dump contains your LUKS UUID, device names, and hostname. `--debug` also
prints raw `sbctl status` output, including the Owner GUID. Redact UUIDs, the
Owner GUID, and hostnames if you plan to share publicly.

## 5. Targeted checks (only if something fails)

Use the device shown by the doctor instead of `/dev/nvme0n1p2`:

```bash
sudo systemd-cryptenroll /dev/nvme0n1p2
sudo cryptsetup luksDump /dev/nvme0n1p2 | grep -E 'Version|UUID|Tokens|systemd-tpm2|Keyslots'
journalctl -b -g 'crypt|tpm|luks' --no-pager | tail -100
cat /proc/cmdline
grep -E '^HOOKS' /etc/mkinitcpio.conf
sbctl status
bootctl status | grep -i -E 'secure|setup'
cat /etc/default/limine
cat /etc/crypttab /etc/crypttab.initramfs
```

Share only the part related to the failing check.

## 6. Harness (optional)

```bash
./test/test-tpm-fde-doctor.sh -v
```

Share the last few lines (pass/fail counts).

## Expected shape on a fresh CachyOS laptop

Before Secure Boot is enabled:

- `tools`: `OK` once sbctl/sbsigntools/tpm2-tss are installed (checked without root)
- `Secure Boot`: `FAIL` (disabled), then `FAIL` (Setup Mode) until keys are enrolled
- `LUKS header` / `TPM2 token`: `SKIP` without sudo, `OK`/`FAIL` with sudo
- `TPM 2.0`: `OK`
- `TPM token plugin`: `OK`
- `LUKS root reference`: `OK` (fresh CachyOS usually has `rd.luks.*`)
- `initramfs (mkinitcpio)`: `OK` (`systemd` + `sd-encrypt`)
- `mkinitcpio >= 42`: `WARN` until the token is re-enrolled
- `TPM unlock option`: automatic token activation `OK` on systemd ≥ 255

After `--fix`, Secure Boot, enrollment, rebuild, and reboot:

- All required checks `OK`
- `--test-unlock` succeeds
- No passphrase prompt at boot

## Results template to paste back

```text
### Baseline
- tpm-fde-doctor:
- kernel:
- systemd:
- mkinitcpio:

### Fix run 1 (before BIOS action)
<output>

### Fix run 2 (after BIOS action)
<output>

### Final privileged verbose + test-unlock
<output>

### Unprivileged verbose + debug
<output>

### Dump (redacted if needed)
<block>

### Failure artifacts (if any)
<output>
```
