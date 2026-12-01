#!/usr/bin/env bash
# test-tpm-fde-doctor.sh - offline test harness for tpm-fde-doctor.sh
#
# Creates a throw-away fake environment (fake PATH + fake config files) and
# exercises the diagnostic helper through many scenarios. It never touches the
# real system and needs only bash + coreutils.
#
# Usage: ./test/test-tpm-fde-doctor.sh [-v]
# Exit:  0 = all tests passed, 1 = at least one failed.

set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
SCRIPT="$ROOT_DIR/tpm-fde-doctor.sh"
BASH_BIN=$(command -v bash)
VERBOSE=0
[[ ${1:-} == -v || ${1:-} == --verbose ]] && VERBOSE=1

if [[ ! -f $SCRIPT ]]; then
    printf 'error: cannot find %s\n' "$SCRIPT" >&2
    exit 1
fi
[[ -n $BASH_BIN ]] || { printf 'error: bash not found\n' >&2; exit 1; }

PASS=0; FAILCOUNT=0
TMPROOT=$(mktemp -d) || exit 1
trap 'rm -rf "$TMPROOT"' EXIT

FAKEBIN="$TMPROOT/fakebin"
FAKEBIN_SB="$TMPROOT/fakebin-sb"
FAKEBIN_BROKEN_SB="$TMPROOT/fakebin-broken-sb"
mkdir -p "$FAKEBIN" "$FAKEBIN_SB" "$FAKEBIN_BROKEN_SB"
touch "$TMPROOT/token-plugin.so"

write_fake() {
    local path=$1
    {
        printf '#!/usr/bin/env bash\n'
        cat
    } > "$path"
    chmod +x "$path"
}

# --- fake sudo: strips flags and executes the rest -------------------------
write_fake "$FAKEBIN/sudo" <<'EOF'
if [[ -n ${FAKE_SUDO_MARKER:-} ]]; then printf '%s\n' "$*" >> "$FAKE_SUDO_MARKER"; fi
# Emulate a sudo that needs a password: non-interactive probes (-n) fail while
# real actions still succeed. Lets the harness verify the on-demand explanation.
if [[ ${FAKE_SUDO_NCACHE_FAIL:-0} -eq 1 ]]; then
    case " $* " in
        *" -n "*) exit 1 ;;
    esac
fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        -n|-A|-S|--non-interactive|--askpass) shift ;;
        -v) exit 0 ;;
        --) shift; break ;;
        *) break ;;
    esac
done
[[ $# -eq 0 ]] && exit 0
FAKE_AS_ROOT=1 exec "$@"
EOF

# --- fake findmnt ----------------------------------------------------------
write_fake "$FAKEBIN/findmnt" <<'EOF'
printf '%s\n' "${FAKE_ROOT_SOURCE:-/dev/mapper/root}"
EOF

# --- fake lsblk ------------------------------------------------------------
write_fake "$FAKEBIN/lsblk" <<'EOF'
raw=0
for a in "$@"; do
    case "$a" in
        -r|-r*) raw=1 ;;
    esac
done
if [[ " $* " == *" PKNAME "* ]]; then
    printf '%s\n' "${FAKE_PKNAME:-nvme0n1p2}"
    exit 0
fi
if [[ -n ${FAKE_LSBLK_CHAIN:-} ]]; then
    printf '%b\n' "$FAKE_LSBLK_CHAIN"
    exit 0
fi
if [[ $raw -eq 1 ]]; then
    printf '%s\n' "/dev/dm-0 crypt" "/dev/nvme0n1p2 part" "/dev/nvme0n1 disk"
else
    printf '%s\n' "├─dm-0 crypt" "└─nvme0n1p2 part" "  └─nvme0n1 disk"
fi
EOF

# --- fake cryptsetup -------------------------------------------------------
write_fake "$FAKEBIN/cryptsetup" <<'EOF'
case "${1:-}" in
    isLuks)
        if [[ ${FAKE_IS_LUKS:-1} == 1 ]]; then
            echo "Device ${2:-} is a valid LUKS device."; exit 0
        else
            exit 1
        fi ;;
    luksDump)
        if [[ ${FAKE_REQUIRE_ROOT:-0} == 1 && ${FAKE_AS_ROOT:-0} != 1 ]]; then
            echo "Permission denied (fake: root required)" >&2; exit 1
        fi
        if [[ ${FAKE_LUKS_PRESENT:-1} != 1 ]]; then
            echo "Device ${2:-} is not a valid LUKS device." >&2; exit 1
        fi
        printf 'LUKS header information\nVersion:\t%s\nUUID:\t%s\n' \
            "${FAKE_LUKS_VER:-2}" "${FAKE_LUKS_UUID:-11111111-2222-3333-4444-555555555555}"
        exit 0 ;;
    status)
        if [[ ${FAKE_CRYPTSTATUS_FAIL:-0} == 1 ]]; then
            echo "Device ${2:-} is not active." >&2; exit 1
        fi
        printf '  device:  %s\n' "${FAKE_UNDERLYING:-/dev/nvme0n1p2}"; exit 0 ;;
    open)
        [[ ${FAKE_UNLOCK_OK:-1} == 1 ]] && exit 0 || exit 1 ;;
    close)
        exit 0 ;;
    *)
        echo "fake cryptsetup: unsupported: $*" >&2; exit 1 ;;
esac
EOF

# --- fake systemd-cryptenroll ----------------------------------------------
write_fake "$FAKEBIN/systemd-cryptenroll" <<'EOF'
if [[ ${1:-} == "--version" ]]; then
    printf '%s\n' "${FAKE_SYSTEMD_VER:-systemd 262 (262.2-1-arch)}"; exit 0
fi
if [[ ${1:-} == "--tpm2-device=list" ]]; then
    if [[ ${FAKE_TPM:-present} == present ]]; then
        printf 'PATH        DEVICE      DRIVER\n/dev/tpmrm0 MSFT0101:00 tpm_crb\n'
    else
        printf 'PATH        DEVICE      DRIVER\n'
    fi
    exit 0
fi
if [[ ${FAKE_TOKEN:-no} == yes ]]; then
    printf 'SLOT TYPE\n   0 password\n   1 tpm2\n'
else
    printf 'SLOT TYPE\n   0 password\n'
fi
exit 0
EOF

# --- fake systemd-cryptsetup ----------------------------------------------
write_fake "$FAKEBIN/systemd-cryptsetup" <<'EOF'
case "${1:-}" in
    attach) [[ ${FAKE_UNLOCK_OK:-1} == 1 ]] && exit 0 || exit 1 ;;
    detach) exit 0 ;;
    *) exit 0 ;;
esac
EOF

# --- fake mkinitcpio / dracut ---------------------------------------------
write_fake "$FAKEBIN/mkinitcpio" <<'EOF'
if [[ ${1:-} == "--version" ]]; then
    printf '%s\n' "${FAKE_MKINITCPIO_VER:-mkinitcpio 42.2-1}"; exit 0
fi
exit 0
EOF

write_fake "$FAKEBIN/dracut" <<'EOF'
exit 0
EOF

# Shadow host binaries: without these, `have limine-mkinitcpio` would find the
# real one on /usr/bin and the fix-mode tests would rebuild the host initramfs.
write_fake "$FAKEBIN/limine-mkinitcpio" <<'EOF'
exit 0
EOF
write_fake "$FAKEBIN/limine-dracut" <<'EOF'
exit 0
EOF

# --- fake systemctl (never reboot the test host) ---------------------------
write_fake "$FAKEBIN/systemctl" <<'EOF'
if [[ -n ${FAKE_SYSTEMCTL_MARKER:-} ]]; then printf '%s\n' "$*" >> "$FAKE_SYSTEMCTL_MARKER"; fi
exit 0
EOF

# --- fake chattr: records that the immutable flag was cleared --------------
write_fake "$FAKEBIN/chattr" <<'EOF'
if [[ -n ${FAKE_SBCTL_UNLOCKED:-} ]]; then printf 'unlocked\n' >> "$FAKE_SBCTL_UNLOCKED"; fi
exit 0
EOF

# --- fake sbverify (pretend the bootloader is signed) ----------------------
write_fake "$FAKEBIN/sbverify" <<'EOF'
if [[ ${FAKE_SBVERIFY_FAIL:-0} == 1 ]]; then echo "No signature found" >&2; exit 1; fi
exit 0
EOF
write_fake "$FAKEBIN/sbsign" <<'EOF'
exit 0
EOF
mkdir -p "$TMPROOT/boot/EFI/limine" "$TMPROOT/boot/EFI/BOOT"
: > "$TMPROOT/boot/EFI/limine/limine_x64.efi"
: > "$TMPROOT/boot/EFI/BOOT/BOOTX64.EFI"

# --- fake bootctl / mokutil ----------------------------------------------
write_fake "$FAKEBIN/bootctl" <<'EOF'
case "${FAKE_SB:-enabled}" in
    enabled) printf 'System:\nSecure Boot: enabled (user)\n' ;;
    *) printf 'System:\nSecure Boot: disabled (setup)\n' ;;
esac
EOF

write_fake "$FAKEBIN/mokutil" <<'EOF'
if [[ ${FAKE_SB:-enabled} == enabled ]]; then echo "SecureBoot enabled"; else echo "SecureBoot disabled"; fi
EOF

# --- fake pacman (package membership via FAKE_PKGS) -----------------------
write_fake "$FAKEBIN/pacman" <<'EOF'
case "${1:-}" in
    -Qq)
        shift
        for p in "$@"; do
            case " ${FAKE_PKGS:-} " in
                *" $p "*) exit 0 ;;
            esac
        done
        exit 1 ;;
    -Q)
        shift
        for p in "$@"; do printf '%s 1.0-1\n' "$p"; done
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

# --- fake cat: serve fake config files -----------------------------------
write_fake "$FAKEBIN/cat" <<'EOF'
[[ ${1:-} == "--" ]] && shift
path=${1:-}
case "$path" in
    /proc/cmdline) printf '%s\n' "${FAKE_CMDLINE-}"; exit 0 ;;
    /etc/default/limine) printf '%s\n' "${FAKE_LIMINE-}"; exit 0 ;;
    /boot/limine.conf) printf '%s\n' "${FAKE_LIMINE_CONF-}"; exit 0 ;;
    /etc/kernel/cmdline) printf '%s\n' "${FAKE_KERNEL_CMDLINE-}"; exit 0 ;;
    /etc/kernel/uki.conf) printf '%s\n' "${FAKE_UKI_CONF-}"; exit 0 ;;
    /etc/mkinitcpio.conf) printf '%s\n' "${FAKE_MKINITCPIO-}"; exit 0 ;;
    /etc/mkinitcpio.conf.d/*) printf '%s\n' "${FAKE_MKINITCPIO_D-}"; exit 0 ;;
    /etc/limine-entry-tool.d/*) printf '%s\n' "${FAKE_LIMINE_D-}"; exit 0 ;;
    /etc/crypttab) printf '%s\n' "${FAKE_CRYPTTAB-}"; exit 0 ;;
    /etc/crypttab.initramfs) printf '%s\n' "${FAKE_CRYPTTAB_INITRAMFS-}"; exit 0 ;;
    /etc/dracut.conf) printf '%s\n' "${FAKE_DRACUT_CONF-}"; exit 0 ;;
    /etc/dracut.conf.d/*) printf '%s\n' "${FAKE_DRACUT_CONF_D-}"; exit 0 ;;
    /etc/os-release) printf 'PRETTY_NAME="Fake Linux"\nID=fake\n'; exit 0 ;;
    /sys/class/tpm/*)
        if [[ -n ${FAKE_TPM_VERSION:-} ]]; then printf '%s\n' "$FAKE_TPM_VERSION"; exit 0; else exit 1; fi ;;
    *)
        for real in /usr/bin/cat /bin/cat; do
            [[ -x $real ]] && exec "$real" "$@"
        done
        exit 1 ;;
esac
EOF

# --- broken sbctl: shadows a real /usr/bin/sbctl to exercise the fallback --
write_fake "$FAKEBIN_BROKEN_SB/sbctl" <<'EOF'
exit 1
EOF

# --- fake sbctl (optional dir: omit it to test bootctl fallback) ----------
write_fake "$FAKEBIN_SB/sbctl" <<'EOF'
case "${1:-}" in
    status)
        case "${FAKE_SB:-enabled}" in
            enabled)  printf 'Installed:      yes\nSetup Mode:     disabled\nSecure Boot:    enabled\n' ;;
            disabled) printf 'Installed:      yes\nSetup Mode:     disabled\nSecure Boot:    disabled\n' ;;
            setup)    printf 'Installed:      yes\nSetup Mode:     enabled\nSecure Boot:    disabled\n' ;;
            *)        exit 1 ;;
        esac
        exit 0 ;;
    enroll-keys)
        if [[ ${FAKE_SBCTL_IMMUTABLE:-0} == 1 && ! -e ${FAKE_SBCTL_UNLOCKED:-/nonexistent} ]]; then
            printf '‼ File is immutable: /sys/firmware/efi/efivars/KEK-8be4df61-93ca-11d2-aa0d-00e098032b8c\n' >&2
            printf '‼ File is immutable: /sys/firmware/efi/efivars/db-d719b2cb-3d3a-4596-a3bc-dad00e67656f\n' >&2
            printf 'You need to chattr -i files in efivarfs\n' >&2
            exit 1
        fi
        exit 0 ;;
    verify|sign-all|sign) exit 0 ;;
    *) exit 0 ;;
esac
EOF

BASE_PATH="$FAKEBIN:/usr/bin:/bin"
SB_PATH="$FAKEBIN_SB:$FAKEBIN:/usr/bin:/bin"
BROKEN_SB_PATH="$FAKEBIN_BROKEN_SB:$BASE_PATH"

# --- environment -----------------------------------------------------------
reset_env() {
    unset FAKE_ROOT_SOURCE FAKE_LSBLK_CHAIN FAKE_PKNAME FAKE_LUKS_VER FAKE_LUKS_UUID \
          FAKE_LUKS_PRESENT FAKE_IS_LUKS FAKE_CRYPTSTATUS_FAIL FAKE_TOKEN FAKE_TPM \
          FAKE_TPM_VERSION FAKE_SB FAKE_CMDLINE FAKE_LIMINE FAKE_LIMINE_CONF \
          FAKE_KERNEL_CMDLINE FAKE_UKI_CONF FAKE_MKINITCPIO FAKE_MKINITCPIO_D \
          FAKE_LIMINE_D FAKE_CRYPTTAB FAKE_CRYPTTAB_INITRAMFS FAKE_DRACUT_CONF \
          FAKE_DRACUT_CONF_D FAKE_UNLOCK_OK FAKE_SUDO_MARKER FAKE_UNDERLYING \
          FAKE_REQUIRE_ROOT FAKE_AS_ROOT FAKE_SYSTEMD_VER FAKE_MKINITCPIO_VER \
          FAKE_PKGS TPM_FDE_TOKEN_PLUGIN TPM_FDE_SBCTL_DB_KEY FAKE_SUDO_NCACHE_FAIL \
          SUDO_ASKPASS TPM_FDE_ASSUME_TTY RUN_STDIN FAKE_SYSTEMCTL_MARKER \
          TPM_FDE_BOOT_DIR FAKE_SBVERIFY_FAIL FAKE_SBCTL_IMMUTABLE FAKE_SBCTL_UNLOCKED \
          TPM_FDE_EFIVARS_DIR TPM_FDE_PCR7_PATH

    export FAKE_ROOT_SOURCE=/dev/mapper/root
    export FAKE_LUKS_VER=2
    export FAKE_LUKS_UUID=11111111-2222-3333-4444-555555555555
    export FAKE_TOKEN=yes
    export FAKE_TPM=present
    export FAKE_TPM_VERSION=2
    export FAKE_SB=enabled
    export FAKE_UNLOCK_OK=1
    export FAKE_SYSTEMD_VER='systemd 262 (262.2-1-arch)'
    export FAKE_MKINITCPIO_VER='mkinitcpio 42.2-1'
    export FAKE_PKGS='mkinitcpio systemd cryptsetup sbctl sbsigntools tpm2-tss limine limine-mkinitcpio-hook'
    export TPM_FDE_TOKEN_PLUGIN="$TMPROOT/token-plugin.so"
    export TPM_FDE_BOOT_DIR="$TMPROOT/boot"
    export TPM_FDE_EFIVARS_DIR="$TMPROOT/efivars"
    export TPM_FDE_PCR7_PATH="$TMPROOT/pcr7"
    mkdir -p "$TMPROOT/efivars"
    rm -f "$TMPROOT/efivars/"*
    printf '0123456789ABCDEF\n' > "$TMPROOT/pcr7"
    export TPM_FDE_SBCTL_DB_KEY="$TMPROOT/no-sbctl-db.key"
    rm -f "$TMPROOT/no-sbctl-db.key"
    # Mirrors the working CachyOS machine: rd.luks.name=, no explicit tpm2 option.
    export FAKE_CMDLINE='rd.luks.name=11111111-2222-3333-4444-555555555555=root root=/dev/mapper/root rw'
    export FAKE_LIMINE=''
    export FAKE_LIMINE_CONF=''
    export FAKE_KERNEL_CMDLINE=''
    export FAKE_UKI_CONF=''
    export FAKE_MKINITCPIO='HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck)'
    export FAKE_MKINITCPIO_D=''
    export FAKE_LIMINE_D=''
    export FAKE_CRYPTTAB=''
    export FAKE_CRYPTTAB_INITRAMFS=''
    export FAKE_DRACUT_CONF=''
    export FAKE_DRACUT_CONF_D=''
}

RUN_OUT=""; RUN_RC=0
run() {
    local path=$1; shift
    local -a guard=()
    local have_timeout stdin_src
    stdin_src=${RUN_STDIN:-/dev/null}
    have_timeout=$(command -v timeout 2>/dev/null || true)
    [[ -n $have_timeout ]] && guard=("$have_timeout" 60)
    # stdin defaults to /dev/null so the suite is deterministic and no real sudo
    # prompt can appear; a test may set RUN_STDIN to feed answers to prompts.
    # TPM_FDE_ASSUME_TTY makes prompts believe a terminal is present.
    RUN_OUT=$(PATH="$path" "${guard[@]}" "$BASH_BIN" "$SCRIPT" "$@" 2>&1 <"$stdin_src")
    RUN_RC=$?
    if [[ $VERBOSE -eq 1 ]]; then
        printf '\n--- run (exit %d): %s ---\n%s\n' "$RUN_RC" "$*" "$RUN_OUT"
    fi
}

# --- assertions ------------------------------------------------------------
pass() { PASS=$((PASS+1)); printf 'ok   %s\n' "$1"; }
fail() {
    FAILCOUNT=$((FAILCOUNT+1))
    printf 'FAIL %s\n' "$1" >&2
    [[ -n ${2:-} ]] && printf '     %s\n' "$2" >&2
    if [[ -n ${3:-} ]]; then
        printf '     --- output ---\n' >&2
        printf '%s\n' "$3" | sed 's/^/     /' >&2
        printf '     --------------\n' >&2
    fi
}
assert_rc() {
    local expected=$1 desc=$2
    if [[ $RUN_RC -eq $expected ]]; then
        pass "$desc (exit $RUN_RC)"
    else
        fail "$desc" "expected exit $expected, got $RUN_RC" "$RUN_OUT"
    fi
}
assert_contains() {
    local needle=$1 desc=$2
    if [[ $RUN_OUT == *"$needle"* ]]; then pass "$desc"; else fail "$desc" "missing: $needle" "$RUN_OUT"; fi
}
assert_not_contains() {
    local needle=$1 desc=$2
    if [[ $RUN_OUT != *"$needle"* ]]; then pass "$desc"; else fail "$desc" "unexpectedly found: $needle" "$RUN_OUT"; fi
}
assert_file_absent() {
    local f=$1 desc=$2
    if [[ ! -s $f ]]; then pass "$desc"; else fail "$desc" "expected no $f, but it contains:" "$(cat "$f" 2>/dev/null)"; fi
}
assert_file_contains() {
    local f=$1 needle=$2 desc=$3
    if grep -q -- "$needle" "$f" 2>/dev/null; then pass "$desc"; else fail "$desc" "missing '$needle' in $f"; fi
}
begin_test() { printf '\n== %s ==\n' "$1"; }

# ==========================================================================
begin_test "help and checklist"
reset_env; run "$SB_PATH" --help
assert_rc 0 "help exits 0"
assert_contains "Usage:" "help prints usage"
assert_contains "--no-sudo" "help documents --no-sudo"
assert_contains "systemd >=" "help explains auto-token activation"

reset_env; run "$SB_PATH" --steps
assert_rc 0 "steps exits 0"
assert_contains "setup checklist" "steps prints the checklist"
assert_contains "sd-encrypt" "steps mentions sd-encrypt"
assert_contains "--tpm2-pcrs=7" "steps mentions PCR 7 enrollment"
assert_contains "Arch news 2026-09-22" "steps mentions the mkinitcpio PCR change"

# ==========================================================================
begin_test "verbose and debug diagnostics"
reset_env; run "$SB_PATH" --verbose
assert_rc 0 "verbose exits 0"
assert_contains "[info]" "verbose prints info lines"
assert_contains "systemd:" "verbose shows the systemd version"
assert_contains "initramfs generator:" "verbose shows the generator"
assert_contains "pcr7:" "verbose shows PCR 7"

reset_env; run "$SB_PATH" --debug --no-sudo
assert_rc 0 "debug exits 0"
assert_contains "[debug]" "debug prints debug lines"
assert_contains "run (unprivileged):" "debug traces command execution"
assert_contains "config sources:" "debug shows config sources"

reset_env; run "$SB_PATH" -v
assert_contains "[info]" "-v enables verbose"

reset_env; run "$SB_PATH" -V
assert_rc 0 "-V exits 0"
assert_contains "tpm-fde-doctor.sh 0.2.9" "-V prints the version"

# ==========================================================================
begin_test "healthy modern CachyOS (auto token, no explicit option)"
reset_env; run "$SB_PATH"
assert_rc 0 "healthy system exits 0"
assert_contains "All required checks passed" "reports success"
assert_contains "enabled (user mode)" "reports Secure Boot user mode"
assert_contains "/dev/nvme0n1p2" "resolves underlying LUKS partition"
assert_contains "auto via LUKS2 token plugins (systemd 262)" "explains auto token activation"
assert_contains "systemd + sd-encrypt" "checks mkinitcpio hooks"
assert_contains "TPM token plugin" "checks the token plugin"
assert_contains "if auto-unlock broke" "warns about mkinitcpio >= 42"
assert_not_contains "auto token activation unavailable" "does not warn about activation on a modern system"

# ==========================================================================
begin_test "explicit tpm2-device=auto"
reset_env
export FAKE_CMDLINE='rd.luks.name=11111111-2222-3333-4444-555555555555=root root=/dev/mapper/root rw rd.luks.options=tpm2-device=auto'
run "$SB_PATH"
assert_rc 0 "explicit option exits 0"
assert_contains "tpm2-device=auto present" "detects the explicit option"

# ==========================================================================
begin_test "legacy systemd without auto token"
reset_env
export FAKE_SYSTEMD_VER='systemd 254 (254-1-arch)'
run "$SB_PATH"
assert_rc 1 "old systemd without option exits 1"
assert_contains "auto token activation unavailable" "reports auto activation unavailable"
assert_contains "automatic token activation is unavailable" "suggests the explicit option"
assert_contains "rd.luks.options=tpm2-device=auto" "prints the option to add"

# ==========================================================================
begin_test "modern systemd but token plugin missing"
reset_env
export TPM_FDE_TOKEN_PLUGIN="$TMPROOT/does-not-exist.so"
run "$SB_PATH"
assert_rc 1 "missing plugin exits 1"
assert_contains "auto token activation unavailable" "reports auto activation unavailable"
assert_contains "TPM token plugin" "warns about the missing plugin"

# ==========================================================================
begin_test "missing TPM2 token"
reset_env
export FAKE_TOKEN=no
run "$SB_PATH"
assert_rc 1 "missing token exits 1"
assert_contains "no TPM2 keyslot" "reports missing token"
assert_contains "enrolling a token is the missing step" "does not double-fail the option check"
assert_contains "Let this tool create it" "suggests enrollment via --fix"
assert_contains "/dev/nvme0n1p2" "includes the device"

# ==========================================================================
begin_test "TPM absent"
reset_env; export FAKE_TPM=absent; unset FAKE_TPM_VERSION; run "$SB_PATH"
assert_rc 1 "absent TPM exits 1"
assert_contains "systemd-cryptenroll found no TPM device" "reports no TPM"
assert_contains "Enable TPM 2.0" "suggests enabling TPM"

# ==========================================================================
begin_test "Secure Boot disabled"
reset_env; export FAKE_SB=disabled; run "$SB_PATH"
assert_rc 1 "disabled Secure Boot exits 1"
assert_contains "Let this tool do the setup" "suggests Secure Boot setup via --fix"

# ==========================================================================
begin_test "Secure Boot in setup mode"
reset_env; export FAKE_SB=setup; run "$SB_PATH"
assert_rc 1 "setup mode exits 1"
assert_contains "Setup Mode" "mentions setup mode"

# ==========================================================================
begin_test "LUKS1 container"
reset_env; export FAKE_LUKS_VER=1; run "$SB_PATH"
assert_rc 1 "LUKS1 exits 1"
assert_contains "LUKS1" "reports LUKS1"
assert_contains "luksConvert" "suggests conversion"

# ==========================================================================
begin_test "root not on LUKS"
reset_env
export FAKE_ROOT_SOURCE=/dev/nvme0n1p2
export FAKE_LSBLK_CHAIN=$'/dev/nvme0n1p2 part\n/dev/nvme0n1 disk'
run "$SB_PATH"
assert_rc 1 "unencrypted root exits 1"
assert_contains "is not on a LUKS device" "reports unencrypted root"
assert_contains "findmnt -no SOURCE,FSTYPE /" "suggests inspecting the layout"

# ==========================================================================
begin_test "mapper root with unresolved backing device"
reset_env
export FAKE_LSBLK_CHAIN=$'/dev/nvme0n1p2 part\n/dev/nvme0n1 disk'
export FAKE_CRYPTSTATUS_FAIL=1
run "$SB_PATH" --no-sudo
assert_rc 0 "unresolved mapper is a skip, not a failure"
assert_contains "SKIP" "reports a skipped check"
assert_contains "could not resolve the backing partition" "explains the skip"
assert_not_contains "luksConvert" "does not suggest conversion when the header is unreadable"
assert_contains "Some checks need root" "explains that root-only checks were skipped"

# ==========================================================================
begin_test "--device override"
reset_env; run "$SB_PATH" --device /dev/sdz9
assert_rc 0 "override healthy exits 0"
assert_contains "/dev/sdz9" "uses the supplied device"

# ==========================================================================
begin_test "crypttab root reference (dracut-style, no rd.luks)"
reset_env
export FAKE_CMDLINE='root=/dev/mapper/root rw'
export FAKE_CRYPTTAB='root UUID=11111111-2222-3333-4444-555555555555 - tpm2-device=auto'
run "$SB_PATH"
assert_rc 0 "crypttab reference passes"
assert_contains "tpm2-device=auto present" "finds the option in crypttab"
assert_contains "initramfs can locate the LUKS root" "accepts the crypttab reference"

# ==========================================================================
begin_test "dracut configured correctly"
reset_env
export FAKE_PKGS='mkinitcpio systemd cryptsetup sbctl tpm2-tss limine limine-dracut-support dracut'
export FAKE_CMDLINE='root=/dev/mapper/root rw'
export FAKE_CRYPTTAB='root UUID=11111111-2222-3333-4444-555555555555 - tpm2-device=auto'
export FAKE_DRACUT_CONF='add_dracutmodules+=" tpm2-tss "
install_items+=" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so "'
run "$SB_PATH"
assert_rc 0 "dracut healthy exits 0"
assert_contains "initramfs (dracut)" "detects dracut"
assert_contains "tpm2-tss module" "accepts the dracut config"

# ==========================================================================
begin_test "dracut missing tpm configuration"
reset_env
export FAKE_PKGS='mkinitcpio systemd cryptsetup sbctl tpm2-tss limine limine-dracut-support dracut'
export FAKE_CMDLINE='root=/dev/mapper/root rw'
export FAKE_CRYPTTAB='root UUID=11111111-2222-3333-4444-555555555555 - tpm2-device=auto'
export FAKE_DRACUT_CONF=''
run "$SB_PATH"
assert_rc 1 "dracut misconfigured exits 1"
assert_contains "dracut config lacks" "reports the dracut problem"
assert_contains "add_dracutmodules" "suggests the dracut module"

# ==========================================================================
begin_test "UUID mismatch"
reset_env
export FAKE_CMDLINE='rd.luks.name=deadbeef=root root=/dev/mapper/root rw'
run "$SB_PATH"
assert_rc 0 "UUID mismatch is a warning"
assert_contains "does not mention the detected UUID" "warns about the mismatch"

# ==========================================================================
begin_test "legacy encrypt hook"
reset_env
export FAKE_MKINITCPIO='HOOKS=(base udev autodetect modconf block encrypt filesystems)'
run "$SB_PATH"
assert_rc 1 "encrypt hook exits 1"
assert_contains "'encrypt' hook is in use" "reports the encrypt hook"
assert_contains "sd-encrypt" "suggests sd-encrypt"

# ==========================================================================
begin_test "sbctl unavailable, bootctl fallback"
reset_env; run "$BROKEN_SB_PATH"
assert_rc 0 "bootctl fallback exits 0"
assert_contains "All required checks passed" "bootctl fallback reports success"
assert_contains "enabled (user mode)" "reads Secure Boot from bootctl"

# ==========================================================================
begin_test "--test-unlock success"
reset_env
export FAKE_SUDO_MARKER="$TMPROOT/sudo-unlock"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH" --test-unlock
assert_rc 0 "unlock test succeeds"
assert_contains "the TPM2 token unlocked" "reports successful unlock"
assert_file_contains "$FAKE_SUDO_MARKER" "open --test-passphrase --token-only" "uses the non-prompting token-only test"
assert_not_contains "systemd-cryptsetup attach" "does not use the prompting attach test"

# ==========================================================================
begin_test "--test-unlock failure"
reset_env; export FAKE_UNLOCK_OK=0; run "$SB_PATH" --test-unlock
assert_rc 1 "unlock failure exits 1"
assert_contains "the token could not unlock" "reports failed unlock"

# ==========================================================================
begin_test "--dump bundle"
reset_env; run "$SB_PATH" --dump
assert_rc 0 "dump exits 0"
assert_contains "BEGIN TPM-FDE DIAGNOSTIC DUMP" "dump starts"
assert_contains "END TPM-FDE DIAGNOSTIC DUMP" "dump ends"
assert_contains "LUKS header" "dump includes LUKS header"
assert_contains "TPM devices" "dump includes TPM list"
assert_contains "token plugins" "dump includes token plugins"
assert_contains "PCR 7 (secure-boot-policy)" "dump includes PCR 7"
assert_contains "Secure Boot efivars" "dump includes efivar values"

# ==========================================================================
begin_test "--no-sudo never invokes sudo"
reset_env
export FAKE_SUDO_MARKER="$TMPROOT/sudo-nosudo"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH" --no-sudo
assert_rc 0 "no-sudo exits 0 (fake commands work unprivileged)"
assert_file_absent "$FAKE_SUDO_MARKER" "no-sudo never calls sudo"

# ==========================================================================
begin_test "privileged command elevates on demand"
reset_env
export FAKE_REQUIRE_ROOT=1
export FAKE_SUDO_MARKER="$TMPROOT/sudo-path"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH"
assert_rc 0 "privilege fallback exits 0"
assert_contains "LUKS2 container" "LUKS header read via sudo"
assert_file_contains "$FAKE_SUDO_MARKER" "cryptsetup" "sudo was used for cryptsetup"
if grep -q -- '-A' "$FAKE_SUDO_MARKER" 2>/dev/null; then
    fail "on-demand sudo does not use -A by default" "found -A in sudo invocation"
else
    pass "on-demand sudo does not use -A by default"
fi

# ==========================================================================
begin_test "no unnecessary sudo when everything works unprivileged"
reset_env
export FAKE_SUDO_MARKER="$TMPROOT/sudo-none"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH"
assert_rc 0 "normal scan exits 0"
assert_file_absent "$FAKE_SUDO_MARKER" "normal scan does not call sudo"

# ==========================================================================
begin_test "explains why sudo is needed when a prompt is required"
reset_env
export FAKE_REQUIRE_ROOT=1
export FAKE_SUDO_NCACHE_FAIL=1
export TPM_FDE_ASSUME_TTY=1
export FAKE_SUDO_MARKER="$TMPROOT/sudo-why"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH"
assert_rc 0 "scan completes after on-demand elevation"
assert_contains "Administrator privileges required" "states why root is needed"
assert_contains "read the LUKS header" "reason names the LUKS header"
assert_contains "command: sudo cryptsetup luksDump" "shows the exact command"
assert_contains "LUKS2 container" "LUKS header was read as root"

# ==========================================================================
begin_test "no terminal and no askpass degrades to SKIP"
reset_env
export FAKE_REQUIRE_ROOT=1
export FAKE_SUDO_NCACHE_FAIL=1
run "$SB_PATH"
assert_rc 0 "scan finishes without trying to prompt"
assert_contains "SKIP" "root-only check is skipped"
assert_not_contains "Administrator privileges required" "no prompt is attempted"

# ==========================================================================
begin_test "--askpass uses sudo -A for the actual action"
reset_env
export FAKE_REQUIRE_ROOT=1
export SUDO_ASKPASS=/bin/false
export FAKE_SUDO_MARKER="$TMPROOT/sudo-askpass"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH" --askpass
assert_rc 0 "askpass scan exits 0"
assert_file_contains "$FAKE_SUDO_MARKER" "-A cryptsetup" "askpass uses sudo -A"

# ==========================================================================
begin_test "--no-sudo refuses elevation instead of prompting"
reset_env
export FAKE_REQUIRE_ROOT=1
run "$SB_PATH" --no-sudo
assert_rc 0 "no-sudo scan stays green with skips"
assert_contains "SKIP" "privileged check is skipped, not failed"
assert_not_contains "Administrator privileges required" "no sudo prompt is attempted"

# ==========================================================================
begin_test "fix mode dry-run"
reset_env; run "$SB_PATH" --fix --dry-run --no-sudo
assert_rc 0 "fix dry-run exits 0"
assert_contains "Dry-run plan (no commands will run)" "prints the plan"
assert_contains "systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7" "shows TPM enrollment"
assert_contains "reboot to test auto-unlock" "mentions the reboot"

# ==========================================================================
begin_test "fix mode requires root"
reset_env; run "$SB_PATH" --fix --no-sudo
assert_rc 1 "fix without root exits 1"
assert_contains "fix mode needs root" "explains the root requirement"

# ==========================================================================
begin_test "fix mode stops at the BIOS step after enrolling keys"
reset_env
export FAKE_SB=setup
export FAKE_SUDO_MARKER="$TMPROOT/sudo-sb"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH" --fix --yes
assert_rc 1 "fix stops for the BIOS action"
assert_contains "BIOS action required: enable Secure Boot" "tells the user the BIOS step"
assert_contains "Creating sbctl keys" "announces key creation"
assert_contains "Enrolling Secure Boot keys" "announces key enrollment"
assert_contains "Rebuilding initramfs (signing kernels)" "rebuilds to sign kernels"
assert_contains "Signing /" "signs the EFI binaries"
assert_contains "/EFI/limine/limine_x64.efi" "signs the Limine EFI"
assert_file_contains "$FAKE_SUDO_MARKER" "sign -s" "signing runs as root"
assert_contains "Bootloader binaries are signed." "verifies before enabling"
assert_contains "Do NOT enroll the TPM2 token yet" "explains why enrollment waits"

# ==========================================================================
begin_test "warns when Setup Mode persists after key enrollment"
reset_env
export FAKE_SB=setup
printf '\x00\x00\x00\x00\x01' > "$TMPROOT/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
run "$SB_PATH" --fix --yes
assert_rc 1 "stops while Setup Mode is still enabled"
assert_contains "still reports Setup Mode after enrolling" "reports the firmware state"
assert_contains "To reboot later: systemctl reboot" "suggests a normal reboot"
assert_not_contains "BIOS action required: enable Secure Boot" "does not send the user to enable Secure Boot yet"

# ==========================================================================
begin_test "clears immutable efivars and retries key enrollment"
reset_env
export FAKE_SB=setup
export FAKE_SBCTL_IMMUTABLE=1
export FAKE_SBCTL_UNLOCKED="$TMPROOT/efivars-unlocked"
rm -f "$FAKE_SBCTL_UNLOCKED"
run "$SB_PATH" --fix --yes
assert_rc 1 "fix stops at the BIOS step after recovering"
assert_contains "File is immutable" "shows the firmware error"
assert_contains "clearing that flag and retrying" "explains the remediation"
assert_contains "Bootloader binaries are signed." "continues after the retry"
assert_file_contains "$FAKE_SBCTL_UNLOCKED" "unlocked" "cleared the immutable flag as root"

# ==========================================================================
begin_test "fix mode refuses to enable Secure Boot with an unsigned bootloader"
reset_env
export FAKE_SB=setup
export FAKE_SBVERIFY_FAIL=1
run "$SB_PATH" --fix --yes
assert_rc 1 "unsigned bootloader stops the fix"
assert_contains "Not enabling Secure Boot" "refuses to enable Secure Boot"
assert_not_contains "BIOS action required: enable Secure Boot" "does not advance to the BIOS step"

# ==========================================================================
begin_test "reports installed Secure Boot tooling"
reset_env
run "$SB_PATH"
assert_contains "sbctl, sbsigntools, tpm2-tss installed" "reports installed tools"

# ==========================================================================
begin_test "fix mode performs the TPM steps when Secure Boot is ready"
reset_env
export FAKE_SB=enabled
export FAKE_TOKEN=no
export FAKE_REQUIRE_ROOT=1
export TPM_FDE_ASSUME_TTY=1
export FAKE_SUDO_MARKER="$TMPROOT/sudo-fix-happy"
rm -f "$FAKE_SUDO_MARKER"
run "$SB_PATH" --fix --yes
assert_rc 0 "fix happy path exits 0"
assert_contains "Creating recovery key" "creates a recovery key"
assert_contains "Enrolling TPM2 token" "enrolls the TPM2 token"
assert_contains "Rebuilding initramfs" "rebuilds the initramfs"
assert_contains "TPM unlock test succeeded" "verifies the token"
assert_contains "reboot to test auto-unlock" "asks for a reboot"
assert_file_contains "$FAKE_SUDO_MARKER" "--recovery-key" "recovery key runs as root"
assert_file_contains "$FAKE_SUDO_MARKER" "--tpm2-pcrs=7" "token enrollment uses PCR 7"
assert_not_contains "--wipe-slot=all" "never wipes all slots"

# ==========================================================================
begin_test "declining the recovery key still enrolls the token"
reset_env
export FAKE_SB=enabled
export FAKE_TOKEN=no
export FAKE_REQUIRE_ROOT=1
export TPM_FDE_ASSUME_TTY=1
printf 'n\ny\ny\n' > "$TMPROOT/answers-norec"
export RUN_STDIN="$TMPROOT/answers-norec"
run "$SB_PATH" --fix
assert_rc 0 "fix completes without a recovery key"
assert_contains "recovery key skipped" "explains the skip"
assert_not_contains "Creating recovery key" "does not create a recovery key"
assert_contains "Enrolling TPM2 token" "still enrolls the token"
assert_contains "TPM unlock test succeeded" "still verifies the token"

# ==========================================================================
begin_test "--no-recovery-key skips the recovery key"
reset_env
export FAKE_SB=enabled
export FAKE_TOKEN=no
export FAKE_REQUIRE_ROOT=1
export TPM_FDE_ASSUME_TTY=1
run "$SB_PATH" --fix --yes --no-recovery-key
assert_rc 0 "fix completes with --no-recovery-key"
assert_contains "not creating a recovery key" "reports the skip"
assert_not_contains "Creating recovery key" "does not create a recovery key"
assert_contains "Enrolling TPM2 token" "still enrolls the token"

# ==========================================================================
begin_test "--check reports and never offers the fix"
reset_env
export FAKE_SB=disabled
export TPM_FDE_ASSUME_TTY=1
run "$SB_PATH" --check
assert_rc 1 "check exits 1 on problems"
assert_contains "Suggested next steps" "prints next steps"
assert_not_contains "Start the automatic setup now?" "never offers to fix"

# ==========================================================================
begin_test "default run offers the fix and a firmware reboot"
reset_env
export FAKE_SB=disabled
export FAKE_PKGS='mkinitcpio systemd cryptsetup sbctl limine limine-mkinitcpio-hook'
export TPM_FDE_ASSUME_TTY=1
export FAKE_SYSTEMCTL_MARKER="$TMPROOT/systemctl"
rm -f "$FAKE_SYSTEMCTL_MARKER"
printf 'y\ny\ny\n' > "$TMPROOT/answers"
export RUN_STDIN="$TMPROOT/answers"
run "$SB_PATH"
assert_rc 1 "accepted offer stops at the BIOS step"
assert_contains "Setup can be automated." "offers the automatic setup"
assert_contains "Start the automatic setup now?" "asks before applying fixes"
assert_contains "Fix mode: I will perform" "starts the fix"
assert_contains "Reboot into firmware setup now?" "offers to boot into the firmware"
assert_file_contains "$FAKE_SYSTEMCTL_MARKER" "reboot --firmware-setup" "reboots into firmware when accepted"

# ==========================================================================
begin_test "default run does not fix when the offer is declined"
reset_env
export FAKE_SB=disabled
export TPM_FDE_ASSUME_TTY=1
printf 'n\n' > "$TMPROOT/answers-no"
export RUN_STDIN="$TMPROOT/answers-no"
run "$SB_PATH"
assert_rc 1 "declined offer keeps the diagnostic exit code"
assert_not_contains "Fix mode: I will perform" "does not start the fix"

# ==========================================================================
printf '\n----------------------------------------\n'
printf 'passed: %d   failed: %d\n' "$PASS" "$FAILCOUNT"
if [[ $FAILCOUNT -eq 0 ]]; then
    printf 'All tests passed.\n'
    exit 0
else
    printf 'Some tests FAILED.\n' >&2
    exit 1
fi
