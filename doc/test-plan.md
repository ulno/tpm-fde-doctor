# Target-laptop test plan

Purpose: run `tpm-fde-doctor` on a fresh CachyOS + Limine laptop, collect the
output, and use it to improve the tool.

Safety: the doctor is read-only. `--test-unlock` creates a temporary mapping and
removes it. Do **not** run any `systemd-cryptenroll --wipe-slot` command as part
of this plan. Keep the passphrase slot.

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

## 1. Unprivileged diagnostics (safe, no sudo)

```bash
./tpm-fde-doctor.sh --verbose --no-sudo
./tpm-fde-doctor.sh --debug --no-sudo
```

Share both outputs. `--verbose` shows versions, generator, config sources, and
decision flags; `--debug` adds command traces. They go to stderr and do not
change the report.

## 2. Privileged report (safe)

Run locally or over `ssh -t` so sudo can prompt:

```bash
sudo ./tpm-fde-doctor.sh --verbose
```

Share the report and the `[info]` lines.

## 3. Full dump

```bash
sudo ./tpm-fde-doctor.sh --dump > /tmp/tpm-fde-dump.txt
```

Share the block between:

```text
===== BEGIN TPM-FDE DIAGNOSTIC DUMP =====
...
===== END TPM-FDE DIAGNOSTIC DUMP =====
```

The dump contains your LUKS UUID, device names, and hostname. `--debug` also
prints raw `sbctl status` output, including the Owner GUID. Redact UUIDs, the
Owner GUID, and hostnames if you plan to share publicly; they are not
cryptographic secrets but they are identifying.

## 4. Targeted checks (only if a check fails)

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

## 5. After enabling Secure Boot and enrolling the token

```bash
sudo ./tpm-fde-doctor.sh --verbose
sudo ./tpm-fde-doctor.sh --test-unlock --verbose
```

Share both. This is the most useful comparison: before vs after.

## 6. Harness (optional)

```bash
./test/test-tpm-fde-doctor.sh -v
```

Share the last few lines (pass/fail counts).

## Expected shape on a fresh CachyOS laptop

Before Secure Boot is enabled:

- `Secure Boot`: `FAIL` (disabled)
- `sbctl`: `WARN` if not installed
- `LUKS header` / `TPM2 token`: `SKIP` without sudo, `OK`/`FAIL` with sudo
- `TPM 2.0`: `OK`
- `TPM token plugin`: `OK`
- `LUKS root reference`: `OK` (fresh CachyOS usually has `rd.luks.*`)
- `initramfs (mkinitcpio)`: `OK` (`systemd` + `sd-encrypt`)
- `mkinitcpio >= 42`: `WARN` until the token is re-enrolled
- `TPM unlock option`: automatic token activation `OK` on systemd ≥ 255

After Secure Boot + enrollment + rebuild + reboot:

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

### Unprivileged verbose
<output>

### Unprivileged debug
<output>

### Privileged verbose
<output>

### Dump (redacted if needed)
<block>

### Failure artifacts (if any)
<output>

### After Secure Boot + enrollment
<verbose + test-unlock output>
```
