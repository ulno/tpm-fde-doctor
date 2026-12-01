# Fresh CachyOS + Limine setup

This is the end-to-end recipe the doctor checks and recommends.

## What a fresh CachyOS (end of 2026) already has

1. A **LUKS2** root created by the installer.
2. mkinitcpio with `systemd` + `sd-encrypt`.
3. A root reference in `/etc/default/limine` or `/etc/kernel/cmdline`, such as:

   ```conf
   rd.luks.uuid=<UUID> root=/dev/mapper/luks-<UUID>
   ```

   or:

   ```conf
   rd.luks.name=<UUID>=root root=/dev/mapper/root
   ```

4. systemd 262 (or newer), so LUKS2 token plugins are tried automatically when
   no key file is configured.

The usual missing pieces are **Secure Boot** and the **TPM2 token itself**, not
the command line.

## Quick path

```bash
./tpm-fde-doctor.sh --fix
```

This performs the steps below: it installs missing tools, reads `sbctl status`,
creates/enrolls/signs Secure Boot keys, tells you the exact BIOS action, then
creates a recovery key, enrolls the TPM2 token, rebuilds the initramfs, and
verifies. It stops only for BIOS actions and reboots; rerun it after each
reboot. The manual steps below remain useful as reference.

## 0. Safety

Keep the passphrase slot. Create a recovery key and store it offline. Back up
the header before major changes.

```bash
sudo systemd-cryptenroll --recovery-key /dev/nvme0n1p2
sudo cryptsetup luksHeaderBackup /dev/nvme0n1p2 --header-backup-file luks-header.img
```

Replace `/dev/nvme0n1p2` with your LUKS partition.

## 1. Confirm LUKS2

```bash
sudo cryptsetup luksDump /dev/nvme0n1p2 | grep Version
```

If it is LUKS1, back up and convert first:

```bash
sudo cryptsetup luksHeaderBackup /dev/nvme0n1p2 --header-backup-file luks-header.img
sudo cryptsetup luksConvert --type luks2 /dev/nvme0n1p2
```

## 2. Enable TPM 2.0 in firmware

Look for “TPM Device”, “Security Device Support”, “PTT” (Intel) or “AMD fTPM”.
After reboot:

```bash
sudo pacman -S tpm2-tss
cat /sys/class/tpm/tpm0/tpm_version_major     # must print 2
systemd-cryptenroll --tpm2-device=list
```

## 3. Enable Secure Boot with your own keys

Install the tools, put the firmware into Setup Mode, then enroll:

```bash
sudo pacman -S sbctl sbsigntools   # if not installed
sudo sbctl status                  # check Setup Mode
sudo sbctl create-keys             # once
sudo sbctl enroll-keys -m          # -m keeps Microsoft keys
sudo sbctl sign-all
sudo sbctl status                  # Secure Boot: enabled, Setup Mode: disabled
```

Reboot, enable Secure Boot in the firmware UI, and verify again.

> Enroll the TPM only after Secure Boot is enabled in user mode when binding
> PCR 7. Enrolling with Secure Boot off would let a rogue boot medium unlock
> the volume.

## 4. initramfs

### mkinitcpio (CachyOS default)

`/etc/mkinitcpio.conf` `HOOKS` must contain `systemd` and `sd-encrypt`. Replace
the old `encrypt` hook; keep `block` before `sd-encrypt`. Rebuild:

```bash
sudo limine-mkinitcpio
```

### dracut (e.g. for btrfs snapshot workflows)

```conf
# /etc/dracut.conf.d/tpm.conf
add_dracutmodules+=" tpm2-tss "

# /etc/dracut.conf.d/cryptsetup.conf
install_items+=" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so "
```

Rebuild:

```bash
sudo limine-dracut
```

## 5. Root reference

Fresh CachyOS usually already has it. If not, add one of:

```conf
rd.luks.uuid=<UUID>
rd.luks.name=<UUID>=root root=/dev/mapper/root
```

For CachyOS/Limine edit `/etc/default/limine` (or `/etc/kernel/cmdline`), then:

```bash
sudo limine-mkinitcpio
```

An explicit `rd.luks.options=tpm2-device=auto` is optional on systemd ≥ 255; add
it if you want to be explicit or use older systemd.

## 6. Enroll the token

```bash
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/nvme0n1p2
```

- PCR 7 binds the Secure Boot policy. Do not add PCRs 0/1 unless you accept
  re-enrollment after firmware updates or hardware changes.
- Add `--tpm2-with-pin=yes` for a second factor.
- Replace an existing token with `--wipe-slot=tpm2`.

On systemd ≥ 255 no cmdline change is required afterwards: the token is used
automatically when no key file is configured.

## 7. Verify before rebooting

```bash
sudo cryptsetup open --test-passphrase --token-only /dev/nvme0n1p2
# or:
./tpm-fde-doctor.sh --test-unlock
```

`--token-only` never falls back to a passphrase prompt, so it is safe on a live
root. Only reboot once this succeeds. If it fails, the passphrase still works;
check `journalctl -b -g tpm` for the reason.

## 8. mkinitcpio ≥ 42 or firmware update

Arch news (2026-09-22): mkinitcpio 42 changed PCRs 0–7, 9 and 12–14. Re-enroll
tokens created before the update (and after firmware/Secure Boot key changes):

```bash
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 /dev/nvme0n1p2
sudo limine-mkinitcpio
```

## 9. After reboot

The passphrase prompt should be skipped. If it still appears:

```bash
journalctl -b -g 'crypt|tpm|luks'
```

and re-run `./tpm-fde-doctor.sh` with sudo.
