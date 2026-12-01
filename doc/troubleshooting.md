# Troubleshooting and recovery

## The passphrase prompt still appears

Check, in order:

1. `./tpm-fde-doctor.sh` with sudo — does it report `TPM2 token: OK`?
2. Is Secure Boot enabled in user mode (`sbctl status`)?
3. Does `/proc/cmdline` contain the root reference (`rd.luks.*`)?
4. Is the initramfs using `systemd` + `sd-encrypt` (mkinitcpio) or the dracut
   token plugin?
5. Was the token enrolled before a firmware update, Secure Boot key change,
   TPM clear, or mkinitcpio 42 upgrade?
6. `journalctl -b -g 'crypt|tpm|luks'`

## No TPM found

- Enable the TPM/fTPM/PTT in firmware.
- Install `tpm2-tss`.
- Check `systemd-cryptenroll --tpm2-device=list` and `/dev/tpmrm0`.
- A TPM 1.2 device is not usable for this flow.

## `sbctl enroll-keys` fails: "File is immutable"

Some firmware (seen on MSI and some ThinkPad/VM implementations) marks the
`PK`/`KEK`/`db` EFI variables immutable. `sbctl` then prints:

```
‼ File is immutable: /sys/firmware/efi/efivars/KEK-...
You need to chattr -i files in efivarfs
```

`--fix` handles this automatically: it clears the immutable flag on the
efivar files and retries the enrollment, explaining why. It only removes a file
attribute; key material is unchanged.

The manual equivalent (must be in Setup Mode):

```bash
sudo chattr -i /sys/firmware/efi/efivars/KEK-* \
               /sys/firmware/efi/efivars/db-*  \
               /sys/firmware/efi/efivars/PK-*  \
               /sys/firmware/efi/efivars/dbx-*
sudo sbctl enroll-keys -m
```

If the retry then reports `permission denied`, the firmware is not really in
Setup Mode (some firmware claims it but does not clear the keys). Reboot to
firmware setup, clear the Secure Boot keys / reset to Setup Mode, save and exit,
then re-run.

## Secure Boot is disabled or in Setup Mode

- Put the firmware in Setup Mode, enroll your keys, sign, reboot, then enable
  Secure Boot.
- `sbctl status` should show `Secure Boot: enabled` and
  `Setup Mode: disabled`.
- Do not enroll a PCR 7 token while Secure Boot is off.

## Unlock fails after a firmware/BIOS update

The measured PCRs changed. If you used PCR 0/1, this is expected; if PCR 7,
Secure Boot keys or the policy changed. Re-enroll while the passphrase still
works:

```bash
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 /dev/nvme0n1p2
sudo limine-mkinitcpio
```

## Unlock fails after mkinitcpio ≥ 42

Arch news (2026-09-22): PCRs 0–7, 9 and 12–14 changed. Re-enroll as above. The
doctor warns about this combination.

## The TPM was cleared (`tpm2_clear`)

The sealed key is gone. Enroll again with `systemd-cryptenroll`.

## dracut: token library missing

Add both:

```conf
# /etc/dracut.conf.d/tpm.conf
add_dracutmodules+=" tpm2-tss "

# /etc/dracut.conf.d/cryptsetup.conf
install_items+=" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so "
```

Then rebuild with `sudo limine-dracut`.

## Changed `/etc/default/limine` but nothing happened

Run `sudo limine-mkinitcpio` (or `sudo limine-dracut`) and confirm the new
cmdline after reboot with `grep -o 'rd.luks[^ ]*' /proc/cmdline`.

## Wrong device detected

Pass `--device /dev/...`. The doctor resolves `/dev/mapper/*` to the backing
partition, but unusual layouts may need help.

## Recovery

- The passphrase slot still works. Use it if auto-unlock fails.
- Use the offline recovery key if you no longer have the passphrase.
- If you have neither, the data is unrecoverable; this is why the recovery key is
  mandatory guidance.
- Never use `--wipe-slot=all`. Replace a token with `--wipe-slot=tpm2` only.
- Keep a LUKS header backup made while the slots you rely on existed.
