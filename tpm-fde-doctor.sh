#!/usr/bin/env bash
# tpm-fde-doctor.sh - diagnose TPM2-backed full-disk encryption readiness.
#
# Read-only by design: it never enrolls keys, edits configs, or wipes slots.
# It reports the current state and prints exact commands for the missing steps.
#
# Target: Arch-based distributions (CachyOS, Arch Linux, ...) with
#   * LUKS2-encrypted root,
#   * mkinitcpio (systemd + sd-encrypt) or dracut,
#   * Limine (limine-mkinitcpio / limine-dracut) or a UKI/cmdline setup.
#
# Since systemd 255, systemd-cryptsetup automatically tries LUKS2 token plugins
# (including systemd-tpm2) when no key file is configured. An explicit
# `tpm2-device=auto` is therefore optional on current systems, but still needed
# on older systemd or when the token plugin is not in the initramfs.
#
# Exit status: 0 = no failed checks, 1 = problems found, 2 = usage error.
#
# Sudo: by default the script asks once on your terminal (passthrough) and then
# reuses the cached credentials. Over SSH use `ssh -t`. Use --askpass only when
# no terminal is available, or --no-sudo to run unprivileged checks only.

set -uo pipefail

PROG=${0##*/}
VERSION=2.2

DEVICE=""
NO_SUDO=0
ASKPASS=0
DUMP=0
TEST_UNLOCK=0
QUIET=0
VERBOSE=0
DEBUG=0
NO_COLOR=${NO_COLOR:-}

# Behaviour thresholds / overrides.
SYSTEMD_AUTO_TOKEN_MIN=255
MKINITCPIO_PCRNEW_MIN=42
TOKEN_PLUGIN_ENV=${TPM_FDE_TOKEN_PLUGIN:-}

# --- colors ----------------------------------------------------------------
if [[ -t 1 && -z $NO_COLOR && ${TERM:-dumb} != dumb ]]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""
    C_BLUE=""
fi

# --- logging ---------------------------------------------------------------
# info goes to stderr only with --verbose/--debug; debug adds command traces.
info() {
    [[ $VERBOSE -eq 1 || $DEBUG -eq 1 ]] || return 0
    printf '%s[info]%s %s\n' "$C_BLUE" "$C_RESET" "$*" >&2
}

debug() {
    [[ $DEBUG -eq 1 ]] || return 0
    printf '%s[debug]%s %s\n' "$C_DIM" "$C_RESET" "$*" >&2
}

# --- state -----------------------------------------------------------------
SUDO_CMD=()
RESULTS=()
NEXT_STEPS=()
EXIT_CODE=0

ROOT_SOURCE=""
LUKS_DEV=""
ROOT_DETECTED=0
ROOT_IS_LUKS=0
ROOT_RESOLVE_HINT=""

LUKS_VER=""
LUKS_UUID=""
LUKS_OK=0
LUKS_NEEDS_CONVERT=0
NO_LUKS=0

SB_STATUS=unknown
SB_SETUP=0

TPM_OK=0
TPM_TOKEN=unknown

SYSTEMD_VERSION=""
SYSTEMD_MAJOR=0
MKINITCPIO_VERSION=""
MKINITCPIO_MAJOR=0

TOKEN_PLUGIN_PATH=""
TOKEN_PLUGIN_OK=0

GEN=unknown
INITRAMFS_OK=0
HOOK_HAS_SYSTEMD=0

CMD_T2=0
CMD_UUID=0
CMD_CRYPTDEVICE=0
CMD_CRYPTTAB=0
CMD_ROOTREF=0
CONFIG_TEXT=""
CRYPTTAB_TEXT=""
CONFIG_SOURCES=""
AUTO_TOKEN_OK=0
HAD_SKIP=0

# --- text ------------------------------------------------------------------
usage() {
    cat <<EOF
$PROG $VERSION - diagnose TPM2-backed full-disk encryption readiness.

Usage: $PROG [OPTIONS]

Options:
  -h, --help            Show this help and exit.
      --steps           Print the high-level setup checklist and exit.
      --device DEV      Use DEV as the LUKS partition (auto-detected by default).
      --no-sudo         Never call sudo; run unprivileged checks only.
      --askpass         Use "sudo -A" with an askpass helper instead of a
                        terminal prompt (for GUI / non-TTY contexts only).
      --test-unlock     Try the enrolled TPM2 token now by attaching a
                        throw-away mapping (safe, opt-in).
      --dump            Print a copy-pasteable diagnostic bundle and exit 0.
      --quiet           Only show problems and the summary.
  -v, --verbose         Print extra diagnostic details to stderr.
  -d, --debug           Print command traces and decisions (implies -v).
  -V, --version         Show version and exit.

Default behaviour asks for sudo once on your terminal (passthrough) and then
reuses the cached credentials. Over SSH use "ssh -t"; otherwise pass --askpass.

Note: on systemd >= $SYSTEMD_AUTO_TOKEN_MIN, an enrolled systemd-tpm2 token is used
automatically when no key file is configured, so an explicit
"rd.luks.options=tpm2-device=auto" is optional there.
EOF
}

steps() {
    cat <<'EOF'
TPM2-backed full-disk encryption - setup checklist
==================================================

0. Safety first
   - Keep your existing passphrase keyslot. Never wipe it.
   - Add a recovery key and store it offline:
       sudo systemd-cryptenroll --recovery-key /dev/<luks-partition>
   - Back up the LUKS header before major changes:
       sudo cryptsetup luksHeaderBackup /dev/<luks-partition> \
            --header-backup-file luks-header.img

1. Verify the root container is LUKS2
       sudo cryptsetup luksDump /dev/<luks-partition> | grep Version

2. Enable TPM 2.0 in firmware (UEFI)
   - Look for "TPM Device", "Security Device Support", "PTT" (Intel) or
     "AMD fTPM". After reboot:
       cat /sys/class/tpm/tpm0/tpm_version_major    # must print 2
       systemd-cryptenroll --tpm2-device=list
   - Userspace stack: sudo pacman -S tpm2-tss

3. Enable Secure Boot with your own keys (sbctl)
   - Put the firmware into Setup Mode, then:
       sudo sbctl create-keys        # once
       sudo sbctl enroll-keys -m     # -m keeps Microsoft keys
       sudo sbctl sign-all
       sudo sbctl status             # Secure Boot: enabled, Setup Mode: disabled
   - Reboot, enable Secure Boot in firmware, verify again.
   - Enroll the TPM ONLY after Secure Boot is enabled in user mode when
     binding PCR 7, otherwise a rogue boot medium could unlock the volume.

4. Use the systemd initramfs hooks (mkinitcpio) or configure dracut
   - mkinitcpio: /etc/mkinitcpio.conf HOOKS must contain "systemd" and
     "sd-encrypt" (replace the old "encrypt" hook; keep "block" before
     "sd-encrypt").
   - dracut: include the TPM2 module and the systemd-tpm2 token plugin:
       /etc/dracut.conf.d/tpm.conf:        add_dracutmodules+=" tpm2-tss "
       /etc/dracut.conf.d/cryptsetup.conf: install_items+=" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so "
   - Rebuild: sudo limine-mkinitcpio (mkinitcpio) or sudo limine-dracut
     (dracut) on CachyOS; plain Arch: sudo mkinitcpio -P or sudo dracut -f.

5. Make sure the initramfs can find the root volume
   - Fresh CachyOS/Limine typically already has (in /etc/kernel/cmdline or
     /etc/default/limine):
       rd.luks.name=<UUID>=root root=/dev/mapper/root
   - Older/encrypt-hook setups use cryptdevice=...; sd-encrypt needs rd.luks.*.
   - Optional explicit TPM option (needed on systemd < 255 or if the token
     plugin is not in the initramfs):
       rd.luks.options=tpm2-device=auto
   - Apply changes: sudo limine-mkinitcpio   (CachyOS/Limine)
   - Confirm after boot: grep -o 'rd.luks[^ ]*' /proc/cmdline

6. Enroll the TPM2 token (Secure Boot already enabled!)
       sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/<luks-partition>
   - PCR 7 binds the Secure Boot policy. Do NOT add PCRs 0/1 unless you accept
     re-enrolling after firmware updates / hardware changes.
   - Optional second factor: --tpm2-with-pin=yes
   - Replace an old token:    --wipe-slot=tpm2
   - On systemd >= 255 no cmdline change is required afterwards: when no key
     file is configured, systemd-cryptsetup auto-tries the LUKS2 token plugins.

7. Verify BEFORE relying on it
       sudo systemd-cryptsetup attach tpm-test /dev/<luks-partition> none tpm2-device=auto
       sudo systemd-cryptsetup detach tpm-test
   - or: ./tpm-fde-doctor.sh --test-unlock

8. After mkinitcpio >= 42 (Arch news 2026-09-22)
   - mkinitcpio 42 added systemd-pcrosseparator.service, changing PCRs 0-7, 9
     and 12-14. Re-enroll any TPM2 token created before that update:
       sudo systemd-cryptenroll --wipe-slot=tpm2 \
            --tpm2-device=auto --tpm2-pcrs=7 /dev/<luks-partition>
       sudo limine-mkinitcpio

9. After reboot
   - The passphrase prompt should be skipped.
   - If it still appears: journalctl -b -g 'crypt|tpm|luks'

Notes
  - Keep a recovery key offline and never remove the passphrase slot.
  - Binding only to pre-boot PCRs does not protect against a rogue root
    partition with copied metadata; see the ArchWiki note on PCR 15 and
    tpm2-measure-pcr=yes for that tradeoff.
EOF
}

# --- helpers ---------------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

pkg_installed() {
    have pacman || return 1
    pacman -Qq "$1" >/dev/null 2>&1
}

first_number_from() {
    printf '%s\n' "$1" | tr -cs '0-9' ' ' | awk '{print $1}'
}

record() {
    local status=$1 name=$2 detail=${3:-}
    RESULTS+=("$status|$name|$detail")
    [[ $status == FAIL ]] && EXIT_CODE=1
    [[ $status == SKIP ]] && HAD_SKIP=1
    return 0
}

can_escalate() { [[ $EUID -eq 0 || ${#SUDO_CMD[@]} -gt 0 ]]; }

as_root() {
    debug "as root: $*"
    if [[ $EUID -eq 0 ]]; then
        "$@"
    elif [[ ${#SUDO_CMD[@]} -gt 0 ]]; then
        "${SUDO_CMD[@]}" "$@"
    else
        return 1
    fi
}

# Run unprivileged; if that fails and escalation is available, retry as root.
run_first() {
    local out rc
    debug "run (unprivileged): $*"
    out=$("$@" 2>/dev/null); rc=$?
    if [[ $rc -ne 0 ]] && can_escalate; then
        debug "retry as root: $* (unprivileged rc=$rc)"
        out=$(as_root "$@" 2>/dev/null); rc=$?
    fi
    debug "rc=$rc: $*"
    printf '%s' "$out"
    return $rc
}

slurp() {
    debug "read: $1"
    cat "$1" 2>/dev/null || true
}

init_sudo() {
    [[ $EUID -eq 0 ]] && return 0
    [[ $NO_SUDO -eq 1 ]] && return 0

    if ! have sudo; then
        printf '%s[warn]%s sudo not found; privileged checks will be skipped\n' \
            "$C_YELLOW" "$C_RESET" >&2
        return 0
    fi

    if [[ $ASKPASS -eq 1 ]]; then
        if [[ -z ${SUDO_ASKPASS:-} ]]; then
            if have ksshaskpass; then SUDO_ASKPASS=$(command -v ksshaskpass)
            elif have ssh-askpass; then SUDO_ASKPASS=$(command -v ssh-askpass)
            elif have x11-ssh-askpass; then SUDO_ASKPASS=$(command -v x11-ssh-askpass)
            fi
        fi
        if [[ -z ${SUDO_ASKPASS:-} ]]; then
            printf '%s[warn]%s --askpass requested but no askpass helper found; using terminal\n' \
                "$C_YELLOW" "$C_RESET" >&2
        else
            export SUDO_ASKPASS
            SUDO_CMD=(sudo -A)
            return 0
        fi
    fi

    # Passthrough: let sudo prompt on the controlling terminal exactly once.
    if [[ -t 0 || -t 1 || -t 2 ]]; then
        if sudo -v; then
            SUDO_CMD=(sudo -n)
            return 0
        fi
        printf '%s[warn]%s sudo authentication failed; continuing with unprivileged checks\n' \
            "$C_YELLOW" "$C_RESET" >&2
        return 0
    fi

    if sudo -n true 2>/dev/null; then
        SUDO_CMD=(sudo -n)
    else
        printf '%s[warn]%s no terminal for a sudo prompt and passwordless sudo is unavailable\n' \
            "$C_YELLOW" "$C_RESET" >&2
        printf '%s[warn]%s re-run over "ssh -t" for full checks, or use --no-sudo\n' \
            "$C_YELLOW" "$C_RESET" >&2
    fi
}

# --- version / generator detection ----------------------------------------
detect_versions() {
    SYSTEMD_VERSION=""
    SYSTEMD_MAJOR=0
    if have systemd-cryptenroll; then
        SYSTEMD_VERSION=$(systemd-cryptenroll --version 2>/dev/null | head -n1)
    fi
    [[ -n $SYSTEMD_VERSION ]] || SYSTEMD_VERSION=$(systemd --version 2>/dev/null | head -n1)
    local n
    n=$(first_number_from "$SYSTEMD_VERSION")
    [[ -n $n ]] && SYSTEMD_MAJOR=$n

    MKINITCPIO_VERSION=""
    MKINITCPIO_MAJOR=0
    if have mkinitcpio; then
        MKINITCPIO_VERSION=$(mkinitcpio --version 2>/dev/null | head -n1)
    fi
    n=$(first_number_from "$MKINITCPIO_VERSION")
    [[ -n $n ]] && MKINITCPIO_MAJOR=$n

    local sv=${SYSTEMD_VERSION#systemd }
    local mv=${MKINITCPIO_VERSION#mkinitcpio }
    mv=${mv//\"/}
    info "systemd: ${sv:-unknown}"
    info "mkinitcpio: ${mv:-not installed}"
}

token_plugin_path() {
    local p
    if [[ -n $TOKEN_PLUGIN_ENV ]]; then
        [[ -e $TOKEN_PLUGIN_ENV ]] && { printf '%s' "$TOKEN_PLUGIN_ENV"; return 0; }
        return 1
    fi
    for p in /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so \
             /usr/lib64/cryptsetup/libcryptsetup-token-systemd-tpm2.so \
             /lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so; do
        if [[ -e $p ]]; then
            printf '%s' "$p"
            return 0
        fi
    done
    return 1
}

detect_generator() {
    GEN=unknown
    if pkg_installed limine-dracut-support; then
        GEN=dracut
        debug "generator: dracut (limine-dracut-support installed)"
        info "initramfs generator: dracut"
        return
    fi
    if pkg_installed limine-mkinitcpio-hook; then
        GEN=mkinitcpio
        debug "generator: mkinitcpio (limine-mkinitcpio-hook installed)"
        info "initramfs generator: mkinitcpio"
        return
    fi
    if have mkinitcpio && [[ -n $(slurp /etc/mkinitcpio.conf) ]]; then
        GEN=mkinitcpio
        debug "generator: mkinitcpio (/etc/mkinitcpio.conf)"
        info "initramfs generator: mkinitcpio (config file)"
        return
    fi
    if have dracut; then
        GEN=dracut
        debug "generator: dracut (dracut binary)"
        info "initramfs generator: dracut (binary)"
        return
    fi
    info "initramfs generator: unknown"
}

# --- root / LUKS detection -------------------------------------------------
detect_root_source() {
    local src
    src=$(findmnt -n -o SOURCE --target / 2>/dev/null | head -n1) || return 1
    [[ -z $src ]] && return 1
    src=${src%%\[*}                       # strip btrfs subvolume suffix
    if [[ -L $src ]]; then
        src=$(readlink -f "$src" 2>/dev/null || printf '%s' "$src")
    fi
    ROOT_SOURCE=$src
    debug "findmnt root source: $src"
    return 0
}

resolve_luks_device() {
    LUKS_DEV=""; ROOT_SOURCE=""; ROOT_DETECTED=0; ROOT_IS_LUKS=0; ROOT_RESOLVE_HINT=""

    if [[ -n $DEVICE ]]; then
        LUKS_DEV=$DEVICE; ROOT_DETECTED=1; ROOT_IS_LUKS=1
        info "using supplied LUKS device: $DEVICE"
        return 0
    fi

    if ! detect_root_source; then
        ROOT_RESOLVE_HINT="could not determine the root source (findmnt)"
        info "root detection failed: $ROOT_RESOLVE_HINT"
        return 1
    fi
    ROOT_DETECTED=1
    info "root source: $ROOT_SOURCE"

    local src=$ROOT_SOURCE name type in_crypt=0 crypt_path=""
    if have lsblk; then
        while read -r name type; do
            [[ -z ${name:-} ]] && continue
            debug "lsblk entry: $name ($type)"
            if [[ $type == crypt ]]; then
                in_crypt=1
                crypt_path=$name
                continue
            fi
            if [[ $in_crypt -eq 1 && ( $type == part || $type == disk ) ]]; then
                LUKS_DEV=$name
                ROOT_IS_LUKS=1
                info "resolved LUKS device: $name"
                return 0
            fi
        done < <(lsblk -rsno NAME,TYPE -p "$src" 2>/dev/null)
    fi

    # Fallbacks for unusual layouts / containers that hide the dm tree.
    if [[ -n $crypt_path ]]; then
        local st dev parent
        st=$(run_first cryptsetup status "${crypt_path##*/}" || true)
        dev=$(printf '%s\n' "$st" | awk '/^[[:space:]]*device:/ {print $2; exit}')
        if [[ -n $dev ]]; then
            LUKS_DEV=$dev; ROOT_IS_LUKS=1
            info "resolved LUKS device via cryptsetup status: $dev"
            return 0
        fi
        parent=$(lsblk -rno PKNAME "$crypt_path" 2>/dev/null | head -n1)
        if [[ -n $parent ]]; then
            LUKS_DEV="/dev/$parent"; ROOT_IS_LUKS=1
            info "resolved LUKS device via lsblk PKNAME: /dev/$parent"
            return 0
        fi
    fi

    if [[ $src == /dev/mapper/* || $src == /dev/dm-* ]]; then
        local st dev
        st=$(run_first cryptsetup status "${src##*/}" || true)
        dev=$(printf '%s\n' "$st" | awk '/^[[:space:]]*device:/ {print $2; exit}')
        if [[ -n $dev ]]; then
            LUKS_DEV=$dev; ROOT_IS_LUKS=1
            info "resolved LUKS device via cryptsetup status: $dev"
            return 0
        fi
        # It is a device-mapper node, so it is probably encrypted, but we cannot
        # resolve the backing partition without root.
        ROOT_IS_LUKS=1
        ROOT_RESOLVE_HINT="could not resolve the backing partition of $src (needs root); use --device"
        info "$ROOT_RESOLVE_HINT"
        return 0
    fi

    ROOT_RESOLVE_HINT="root source $src is not on a LUKS device"
    info "$ROOT_RESOLVE_HINT"
    return 0
}

# --- checks ----------------------------------------------------------------
check_secure_boot() {
    local out="" line="" setup_line="" sb_source=""
    if have sbctl; then
        out=$(run_first sbctl status || true)
        sb_source=sbctl
    fi
    if [[ -z $out ]] && have bootctl; then
        out=$(bootctl status 2>/dev/null || true)
        sb_source=bootctl
    fi
    if [[ -z $out ]] && have mokutil; then
        out=$(mokutil --sb-state 2>/dev/null || true)
        sb_source=mokutil
    fi
    debug "secure boot raw output: $out"

    line=$(printf '%s\n' "$out" | grep -i 'secure boot' | head -n1)
    setup_line=$(printf '%s\n' "$out" | grep -i 'setup mode' | head -n1)

    if [[ $line == *[Ee]nabled* ]]; then
        SB_STATUS=enabled
    elif [[ $line == *[Dd]isabled* ]]; then
        SB_STATUS=disabled
    elif [[ $out == *"SecureBoot enabled"* ]]; then
        SB_STATUS=enabled
    elif [[ $out == *"SecureBoot disabled"* ]]; then
        SB_STATUS=disabled
    else
        SB_STATUS=unknown
    fi

    if [[ $setup_line == *[Ee]nabled* ]]; then SB_SETUP=1; else SB_SETUP=0; fi
    info "secure boot: source=${sb_source:-none} status=$SB_STATUS setup_mode=$SB_SETUP"

    case $SB_STATUS in
        enabled)
            if [[ $SB_SETUP -eq 1 ]]; then
                record WARN "Secure Boot" "enabled but firmware is in Setup Mode"
            else
                record OK "Secure Boot" "enabled (user mode)"
            fi
            ;;
        disabled)
            if [[ $SB_SETUP -eq 1 ]]; then
                record FAIL "Secure Boot" "disabled, firmware in Setup Mode - enroll sbctl keys"
            else
                record FAIL "Secure Boot" "disabled - PCR 7 enrollment would be unsafe"
            fi
            ;;
        *)
            record WARN "Secure Boot" "could not determine state (need sudo / sbctl / bootctl)"
            ;;
    esac

    if [[ $SB_STATUS != enabled ]] && ! have sbctl; then
        record WARN "sbctl" "not installed; install sbctl + sbsigntools to enroll Secure Boot keys"
    fi
}

check_tpm() {
    local list="" list_ok=0 ver="" devline="" path=""

    if have systemd-cryptenroll; then
        if list=$(run_first systemd-cryptenroll --tpm2-device=list); then
            list_ok=1
        fi
    fi
    ver=$(slurp /sys/class/tpm/tpm0/tpm_version_major)
    debug "tpm list raw: $list"
    debug "tpm version major: ${ver:-unknown}"

    if [[ $list_ok -eq 1 ]]; then
        devline=$(printf '%s\n' "$list" | awk 'NF && $1 != "PATH" {print; exit}')
        if [[ -n $devline ]]; then
            path=$(printf '%s\n' "$devline" | awk '{print $1}')
            info "tpm device: $path (version ${ver:-unknown})"
            if [[ -n $ver && $ver != 2 ]]; then
                record FAIL "TPM 2.0" "$path reports version $ver; TPM 2.0 is required"
            else
                TPM_OK=1
                record OK "TPM 2.0" "$path${ver:+ (version $ver)}"
            fi
            return
        fi
        info "tpm device: none"
        record FAIL "TPM 2.0" "systemd-cryptenroll found no TPM device"
        return
    fi

    if [[ -c /dev/tpmrm0 || -c /dev/tpm0 ]]; then
        record WARN "TPM 2.0" "device node exists but enumeration failed (permissions or tpm2-tss?)"
        return
    fi
    if ! have systemd-cryptenroll; then
        record FAIL "TPM 2.0" "systemd-cryptenroll is not installed (systemd package)"
    else
        record FAIL "TPM 2.0" "no TPM 2.0 detected; enable it in firmware"
    fi
}

check_luks() {
    if [[ $ROOT_DETECTED -eq 0 ]]; then
        record FAIL "root device" "${ROOT_RESOLVE_HINT:-could not determine root device}; pass --device /dev/..."
        NO_LUKS=1; return
    fi
    if [[ $ROOT_IS_LUKS -eq 0 ]]; then
        record FAIL "LUKS root" "$ROOT_SOURCE is not on a LUKS device"
        NO_LUKS=1; return
    fi
    if [[ -z $LUKS_DEV ]]; then
        record SKIP "LUKS header" "${ROOT_RESOLVE_HINT:-could not resolve the LUKS partition}; re-run with sudo or pass --device"
        return
    fi
    if ! have cryptsetup; then
        record FAIL "LUKS header" "cryptsetup is not installed"
        return
    fi

    local dump
    dump=$(run_first cryptsetup luksDump "$LUKS_DEV" || true)
    debug "luksDump raw: $dump"
    if [[ -z $dump ]]; then
        if can_escalate; then
            record FAIL "LUKS header" "cannot read the LUKS header on $LUKS_DEV"
        else
            record SKIP "LUKS header" "needs root; re-run with sudo for full checks"
        fi
        return
    fi

    LUKS_VER=$(printf '%s\n' "$dump" | awk -F: '/^Version:/ {gsub(/[[:space:]]/,"",$2); print $2; exit}')
    LUKS_UUID=$(printf '%s\n' "$dump" | awk -F: '/^UUID:/ {gsub(/[[:space:]]/,"",$2); print $2; exit}')
    info "luks: version=${LUKS_VER:-unknown} uuid=${LUKS_UUID:-unknown}"

    if [[ $LUKS_VER == 2 ]]; then
        LUKS_OK=1
        record OK "LUKS2 container" "$LUKS_DEV (UUID ${LUKS_UUID:-unknown})"
    elif [[ -n $LUKS_VER ]]; then
        LUKS_NEEDS_CONVERT=1
        record FAIL "LUKS2 container" "$LUKS_DEV is LUKS$LUKS_VER; TPM2 tokens need LUKS2"
    else
        record FAIL "LUKS2 container" "could not parse the version from $LUKS_DEV"
    fi
}

check_tpm_token() {
    if [[ $ROOT_IS_LUKS -ne 1 || -z $LUKS_DEV ]]; then
        TPM_TOKEN=unknown; return
    fi
    if ! have systemd-cryptenroll; then
        record WARN "TPM2 token" "systemd-cryptenroll missing; cannot inspect keyslots"
        return
    fi

    local slots
    slots=$(run_first systemd-cryptenroll "$LUKS_DEV" || true)
    debug "keyslot listing raw: $slots"
    if [[ -z $slots ]]; then
        if can_escalate; then
            record WARN "TPM2 token" "could not list keyslots of $LUKS_DEV"
        else
            record SKIP "TPM2 token" "needs root; re-run with sudo"
        fi
        TPM_TOKEN=unknown
        return
    fi

    if printf '%s\n' "$slots" | grep -qiw 'tpm2'; then
        TPM_TOKEN=yes
        info "tpm2 token: enrolled"
        record OK "TPM2 token" "enrolled in $LUKS_DEV"
    else
        TPM_TOKEN=no
        info "tpm2 token: missing"
        record FAIL "TPM2 token" "no TPM2 keyslot in $LUKS_DEV"
    fi
}

check_token_plugin() {
    local p
    if p=$(token_plugin_path); then
        TOKEN_PLUGIN_PATH=$p
        TOKEN_PLUGIN_OK=1
        info "token plugin: $p"
        record OK "TPM token plugin" "$p"
    else
        TOKEN_PLUGIN_OK=0
        info "token plugin: missing"
        if [[ $TPM_TOKEN == yes ]]; then
            record WARN "TPM token plugin" "libcryptsetup-token-systemd-tpm2.so not found; auto activation unavailable"
        fi
    fi
}

collect_config() {
    CONFIG_TEXT=""
    CRYPTTAB_TEXT=""
    CONFIG_SOURCES=""
    local f c
    for f in /proc/cmdline /etc/default/limine /boot/limine.conf \
             /etc/kernel/cmdline /etc/kernel/uki.conf; do
        c=$(slurp "$f")
        if [[ -n $c ]]; then
            CONFIG_TEXT+="[$f]"$'\n'"$c"$'\n'
            CONFIG_SOURCES+="$f "
            debug "config source: $f (${#c} bytes)"
        fi
    done
    for f in /etc/limine-entry-tool.d/*.conf; do
        [[ -r $f ]] || continue
        c=$(slurp "$f")
        if [[ -n $c ]]; then
            CONFIG_TEXT+="[$f]"$'\n'"$c"$'\n'
            CONFIG_SOURCES+="$f "
            debug "config source: $f (${#c} bytes)"
        fi
    done
    for f in /etc/crypttab /etc/crypttab.initramfs; do
        c=$(slurp "$f")
        if [[ -n $c ]]; then
            CRYPTTAB_TEXT+="[$f]"$'\n'"$c"$'\n'
            CONFIG_TEXT+="[$f]"$'\n'"$c"$'\n'
            CONFIG_SOURCES+="$f "
            debug "crypttab source: $f (${#c} bytes)"
        fi
    done
}

check_cmdline() {
    collect_config
    CMD_T2=0; CMD_UUID=0; CMD_CRYPTDEVICE=0; CMD_CRYPTTAB=0; CMD_ROOTREF=0

    [[ $CONFIG_TEXT == *tpm2-device=auto* ]] && CMD_T2=1
    [[ $CONFIG_TEXT == *rd.luks.uuid=* || $CONFIG_TEXT == *rd.luks.name=* ]] && CMD_UUID=1
    [[ $CONFIG_TEXT == *cryptdevice=* ]] && CMD_CRYPTDEVICE=1

    if [[ -n $CRYPTTAB_TEXT ]]; then
        if [[ -n $LUKS_UUID ]]; then
            [[ $CRYPTTAB_TEXT == *"$LUKS_UUID"* ]] && CMD_CRYPTTAB=1
        else
            CMD_CRYPTTAB=1
        fi
    fi

    if [[ $CMD_UUID -eq 1 || $CMD_CRYPTDEVICE -eq 1 || $CMD_CRYPTTAB -eq 1 \
          || $CONFIG_TEXT == *root=/dev/mapper/* ]]; then
        CMD_ROOTREF=1
    fi

    if [[ $CMD_ROOTREF -eq 1 ]]; then
        if [[ $CMD_UUID -eq 1 && -n $LUKS_UUID && $CONFIG_TEXT != *"$LUKS_UUID"* ]]; then
            record WARN "LUKS root reference" "rd.luks.* does not mention the detected UUID $LUKS_UUID"
        elif [[ $CMD_UUID -eq 0 && $CMD_CRYPTDEVICE -eq 1 && $CMD_CRYPTTAB -eq 0 ]]; then
            record WARN "LUKS root reference" "cryptdevice= found (legacy encrypt hook); sd-encrypt expects rd.luks.*"
        else
            record OK "LUKS root reference" "initramfs can locate the LUKS root"
        fi
    else
        record FAIL "LUKS root reference" "no rd.luks.uuid/name, crypttab entry, or root=/dev/mapper in config"
    fi

    AUTO_TOKEN_OK=0
    if [[ $TPM_TOKEN == yes && $SYSTEMD_MAJOR -ge $SYSTEMD_AUTO_TOKEN_MIN \
          && $TOKEN_PLUGIN_OK -eq 1 ]]; then
        AUTO_TOKEN_OK=1
    fi

    info "config sources: ${CONFIG_SOURCES:-none}"
    info "cmdline flags: tpm2=$CMD_T2 rdluks=$CMD_UUID cryptdevice=$CMD_CRYPTDEVICE crypttab=$CMD_CRYPTTAB rootref=$CMD_ROOTREF"
    info "auto token activation: $AUTO_TOKEN_OK (systemd=$SYSTEMD_MAJOR plugin=$TOKEN_PLUGIN_OK token=$TPM_TOKEN)"

    if [[ $CMD_T2 -eq 1 ]]; then
        record OK "TPM unlock option" "tpm2-device=auto present"
    elif [[ $AUTO_TOKEN_OK -eq 1 ]]; then
        record OK "TPM unlock option" "auto via LUKS2 token plugins (systemd $SYSTEMD_MAJOR)"
    elif [[ $TPM_TOKEN == no ]]; then
        record WARN "TPM unlock option" "no tpm2-device=auto; enrolling a token is the missing step"
    elif [[ $TPM_TOKEN == unknown ]]; then
        record WARN "TPM unlock option" "cannot verify token state without root; re-run with sudo"
    else
        record FAIL "TPM unlock option" "missing tpm2-device=auto and auto token activation unavailable (systemd $SYSTEMD_MAJOR, plugin=$TOKEN_PLUGIN_OK)"
    fi
}

check_initramfs() {
    detect_generator
    case $GEN in
        mkinitcpio)
            local conf hooks f
            conf=$(slurp /etc/mkinitcpio.conf)
            for f in /etc/mkinitcpio.conf.d/*.conf; do
                [[ -r $f ]] || continue
                conf+=$'\n'$(slurp "$f")
            done
            hooks=$(printf '%s\n' "$conf" | grep -E '^[[:space:]]*HOOKS=' | head -n1)
            debug "mkinitcpio HOOKS: $hooks"

            if [[ -z $hooks ]]; then
                record WARN "initramfs (mkinitcpio)" "could not read HOOKS from /etc/mkinitcpio.conf"
                return
            fi
            [[ $hooks == *systemd* ]] && HOOK_HAS_SYSTEMD=1
            if [[ $hooks == *sd-encrypt* && $HOOK_HAS_SYSTEMD -eq 1 ]]; then
                INITRAMFS_OK=1
                record OK "initramfs (mkinitcpio)" "systemd + sd-encrypt hooks"
            elif [[ $hooks == *sd-encrypt* ]]; then
                record WARN "initramfs (mkinitcpio)" "sd-encrypt present but the systemd hook is missing"
            elif [[ $hooks == *encrypt* ]]; then
                record FAIL "initramfs (mkinitcpio)" "the 'encrypt' hook is in use; use 'systemd' + 'sd-encrypt'"
            else
                record WARN "initramfs (mkinitcpio)" "neither sd-encrypt nor encrypt found in HOOKS"
            fi
            ;;
        dracut)
            local conf f has_tpm2=0 has_plugin=0
            conf=$(slurp /etc/dracut.conf)
            for f in /etc/dracut.conf.d/*.conf; do
                [[ -r $f ]] || continue
                conf+=$'\n'$(slurp "$f")
            done
            debug "dracut config: $conf"
            [[ $conf == *tpm2-tss* ]] && has_tpm2=1
            [[ $conf == *libcryptsetup-token-systemd-tpm2.so* ]] && has_plugin=1

            if [[ $has_tpm2 -eq 1 && $has_plugin -eq 1 ]]; then
                INITRAMFS_OK=1
                HOOK_HAS_SYSTEMD=1
                record OK "initramfs (dracut)" "tpm2-tss module + systemd-tpm2 token plugin included"
            else
                record FAIL "initramfs (dracut)" "dracut config lacks tpm2-tss and/or the systemd-tpm2 token plugin"
            fi
            ;;
        *)
            record WARN "initramfs" "could not determine the initramfs generator"
            ;;
    esac
    info "initramfs: generator=$GEN ok=$INITRAMFS_OK systemd_hook=$HOOK_HAS_SYSTEMD"
}

check_mkinitcpio_pcr_change() {
    info "mkinitcpio major=$MKINITCPIO_MAJOR systemd_hook=$HOOK_HAS_SYSTEMD token=$TPM_TOKEN"
    if [[ $GEN == mkinitcpio && $MKINITCPIO_MAJOR -ge $MKINITCPIO_PCRNEW_MIN \
          && $HOOK_HAS_SYSTEMD -eq 1 && $TPM_TOKEN != no ]]; then
        record WARN "mkinitcpio >=$MKINITCPIO_PCRNEW_MIN" \
            "PCRs 0-7/9/12-14 changed (Arch news 2026-09-22); re-enroll TPM2 tokens created before the update"
    fi
}

check_test_unlock() {
    [[ $TEST_UNLOCK -eq 1 ]] || return 0
    if [[ $ROOT_IS_LUKS -ne 1 || -z $LUKS_DEV ]]; then
        record SKIP "TPM unlock test" "no LUKS device to test"
        return
    fi
    if ! have systemd-cryptsetup; then
        record WARN "TPM unlock test" "systemd-cryptsetup is not installed"
        return
    fi

    info "testing TPM unlock on $LUKS_DEV"
    local name="tpm-fde-test-$$"
    if run_first systemd-cryptsetup attach "$name" "$LUKS_DEV" none tpm2-device=auto \
            </dev/null >/dev/null 2>&1; then
        run_first systemd-cryptsetup detach "$name" </dev/null >/dev/null 2>&1 || true
        record OK "TPM unlock test" "the TPM2 token unlocked $LUKS_DEV"
    else
        run_first systemd-cryptsetup detach "$name" </dev/null >/dev/null 2>&1 || true
        record FAIL "TPM unlock test" "the token could not unlock (PCR/Secure Boot state changed?)"
    fi
}

# --- next steps ------------------------------------------------------------
add_step() { NEXT_STEPS+=("$1"); }

build_next_steps() {
    local dev="${LUKS_DEV:-/dev/<luks-partition>}"
    local uuid="${LUKS_UUID:-<UUID>}"

    if [[ $NO_LUKS -eq 1 ]]; then
        add_step "Root is not detected on a LUKS device. Inspect your layout:
    findmnt -no SOURCE,FSTYPE /
    lsblk -f
If root is encrypted on another device, re-run:
    $PROG --device /dev/<luks-partition>"
        return
    fi

    if [[ $SB_STATUS != enabled ]]; then
        add_step "Enable Secure Boot with your own keys. Install the tools, put the firmware in
Setup Mode, then enroll:
    sudo pacman -S sbctl sbsigntools   # if not installed
    sudo sbctl status
    sudo sbctl create-keys          # only once
    sudo sbctl enroll-keys -m       # -m keeps Microsoft keys (Windows / option ROMs)
    sudo sbctl sign-all
    sudo sbctl status               # expect: Secure Boot: enabled, Setup Mode: disabled
Then reboot, enable Secure Boot in the firmware UI, and verify again."
    fi

    if [[ $TPM_OK -eq 0 ]]; then
        add_step "Enable TPM 2.0 in the firmware ('TPM Device', 'Security Device Support',
'PTT' or 'AMD fTPM'). Install the userspace stack if needed:
    sudo pacman -S tpm2-tss
After reboot verify:
    cat /sys/class/tpm/tpm0/tpm_version_major   # must print 2
    systemd-cryptenroll --tpm2-device=list"
    fi

    if [[ $LUKS_NEEDS_CONVERT -eq 1 ]]; then
        add_step "Convert the container to LUKS2 (back up the header first!):
    sudo cryptsetup luksHeaderBackup $dev --header-backup-file luks-header.img
    sudo cryptsetup luksConvert --type luks2 $dev
Then re-run this script."
    fi

    if [[ $GEN == mkinitcpio && $INITRAMFS_OK -eq 0 ]]; then
        add_step "Use the systemd initramfs hooks. Edit /etc/mkinitcpio.conf so HOOKS
contains 'systemd' and 'sd-encrypt' (remove the old 'encrypt' hook; keep
'block' before 'sd-encrypt'), then:
    sudo limine-mkinitcpio      # CachyOS/Limine; plain Arch: sudo mkinitcpio -P"
    elif [[ $GEN == dracut && $INITRAMFS_OK -eq 0 ]]; then
        add_step "Configure dracut for TPM2 unlocking:
    /etc/dracut.conf.d/tpm.conf:        add_dracutmodules+=\" tpm2-tss \"
    /etc/dracut.conf.d/cryptsetup.conf: install_items+=\" /usr/lib/cryptsetup/libcryptsetup-token-systemd-tpm2.so \"
Then rebuild:
    sudo limine-dracut          # CachyOS/Limine; plain Arch: sudo dracut -f --regenerate-all"
    fi

    if [[ $CMD_ROOTREF -eq 0 ]]; then
        add_step "Make the root volume findable in the initramfs. Add:
    rd.luks.name=$uuid=root root=/dev/mapper/root
(older setups may use rd.luks.uuid=$uuid). For CachyOS/Limine edit
/etc/default/limine or /etc/kernel/cmdline, then:
    sudo limine-mkinitcpio
For a UKI setup rebuild and re-sign:
    sudo mkinitcpio -P && sudo sbctl sign-all
After reboot check: grep -o 'rd.luks[^ ]*' /proc/cmdline"
    fi

    if [[ $TPM_TOKEN == yes && $CMD_T2 -eq 0 && $AUTO_TOKEN_OK -eq 0 ]]; then
        add_step "The token is enrolled but automatic token activation is unavailable
(systemd $SYSTEMD_MAJOR, plugin=$TOKEN_PLUGIN_OK). Either add the explicit option:
    rd.luks.options=tpm2-device=auto
to the kernel command line / crypttab, or install the token plugin and rebuild the
initramfs. Then run: sudo limine-mkinitcpio"
    fi

    if [[ $TPM_TOKEN != yes && $LUKS_OK -eq 1 ]]; then
        add_step "Create an offline recovery key, then enroll the TPM2 token
(Secure Boot must be enabled in user mode for PCR 7):
    sudo systemd-cryptenroll --recovery-key $dev
    sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 $dev
Keep your passphrase keyslot. To replace an existing TPM2 token add: --wipe-slot=tpm2
On systemd >= 255 the token is auto-used when no key file is configured, so no
cmdline change is needed afterwards. Rebuild the initramfs:
    sudo limine-mkinitcpio      # CachyOS/Limine; plain Arch: sudo mkinitcpio -P"
    fi

    if [[ $GEN == mkinitcpio && $MKINITCPIO_MAJOR -ge $MKINITCPIO_PCRNEW_MIN \
          && $HOOK_HAS_SYSTEMD -eq 1 && $TPM_TOKEN == yes ]]; then
        add_step "mkinitcpio >= $MKINITCPIO_PCRNEW_MIN changed PCR measurements (Arch news
2026-09-22). If the token predates that update, re-enroll it:
    sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 $dev
    sudo limine-mkinitcpio"
    fi

    if [[ $HAD_SKIP -eq 1 ]]; then
        add_step "Some checks were skipped because they need root. Re-run with sudo for a
complete diagnosis (over SSH use 'ssh -t'):
    sudo \"$0\""
    fi

    if [[ $TPM_TOKEN == yes ]]; then
        add_step "Verify the token before relying on it (no reboot required):
    sudo systemd-cryptsetup attach tpm-test $dev none tpm2-device=auto
    sudo systemd-cryptsetup detach tpm-test
or: $PROG --test-unlock
Keep a recovery key offline and never remove the passphrase slot."
    elif [[ $LUKS_OK -eq 1 ]]; then
        add_step "After enrolling (step above), verify before rebooting:
    sudo systemd-cryptsetup attach tpm-test $dev none tpm2-device=auto
    sudo systemd-cryptsetup detach tpm-test"
    fi
}

# --- output ----------------------------------------------------------------
print_summary() {
    local fails=0 warns=0 skips=0 r st name detail tag label
    for r in "${RESULTS[@]}"; do
        IFS='|' read -r st name detail <<< "$r"
        case $st in
            FAIL) fails=$((fails+1)) ;;
            WARN) warns=$((warns+1)) ;;
            SKIP) skips=$((skips+1)) ;;
        esac
    done

    printf '\n%sTPM-FDE diagnostic report%s\n' "$C_BOLD" "$C_RESET"
    printf '  host:    %s\n' "$(uname -n 2>/dev/null || printf '?')"
    printf '  kernel:  %s\n' "$(uname -r 2>/dev/null || printf '?')"
    printf '  systemd: %s\n' "${SYSTEMD_VERSION:-unknown}"
    printf '  initrd:  %s\n' "$GEN"
    [[ -n $ROOT_SOURCE ]] && printf '  root:    %s\n' "$ROOT_SOURCE"
    [[ -n $LUKS_DEV ]] && printf '  device:  %s\n' "$LUKS_DEV"
    printf '\n'

    for r in "${RESULTS[@]}"; do
        IFS='|' read -r st name detail <<< "$r"
        [[ $QUIET -eq 1 && $st == OK ]] && continue
        case $st in
            OK)   tag="${C_GREEN}OK${C_RESET}  " ;;
            FAIL) tag="${C_RED}FAIL${C_RESET}" ;;
            WARN) tag="${C_YELLOW}WARN${C_RESET}" ;;
            SKIP) tag="${C_DIM}SKIP${C_RESET}" ;;
            *)    tag="$st   " ;;
        esac
        printf '  [%s] %-22s %s\n' "$tag" "$name" "$detail"
    done

    if [[ $fails -eq 0 && $skips -eq 0 ]]; then
        printf '\n%sAll required checks passed.%s' "$C_GREEN" "$C_RESET"
        [[ $warns -gt 0 ]] && printf ' (%d warning(s))' "$warns"
        printf '\n'
        label="Recommended hardening / verification"
    elif [[ $fails -eq 0 ]]; then
        printf '\nNo failures, but %d check(s) were skipped (run with sudo for full results).\n' "$skips"
        [[ $warns -gt 0 ]] && printf '(%d warning(s))\n' "$warns"
        label="Recommended hardening / verification"
    else
        printf '\n%s%d required check(s) failed.%s' "$C_RED" "$fails" "$C_RESET"
        [[ $warns -gt 0 ]] && printf ' (%d warning(s))' "$warns"
        [[ $skips -gt 0 ]] && printf ' (%d skipped)' "$skips"
        printf '\n'
        label="Suggested next steps (in order)"
    fi

    if [[ ${#NEXT_STEPS[@]} -gt 0 ]]; then
        printf '\n%s%s%s\n' "$C_BOLD" "$label" "$C_RESET"
        local i=1 s
        for s in "${NEXT_STEPS[@]}"; do
            printf '\n%d) %s\n' "$i" "$s"
            i=$((i+1))
        done
    fi
}

dsec() { printf '\n### %s\n' "$*"; }
dcmd() { printf '$ %s\n' "$*"; "$@" 2>&1 | sed 's/^/  /' || true; }
dcmd_root() { printf '$ sudo %s\n' "$*"; as_root "$@" 2>&1 | sed 's/^/  /' || true; }

dump_report() {
    local dev="${LUKS_DEV:-/dev/<unknown>}"
    printf '\n%s===== BEGIN TPM-FDE DIAGNOSTIC DUMP =====%s\n' "$C_DIM" "$C_RESET"
    printf 'date: %s\n' "$(date -Is 2>/dev/null || date)"
    printf 'host: %s\n' "$(uname -n 2>/dev/null || printf '?')"
    printf 'kernel: %s\n' "$(uname -r 2>/dev/null || printf '?')"
    printf 'os: %s\n' "$(cat /etc/os-release 2>/dev/null | grep -E '^(PRETTY_NAME|ID)=' | tr '\n' ' ')"
    printf 'systemd: %s\n' "${SYSTEMD_VERSION:-unknown}"
    printf 'mkinitcpio: %s\n' "${MKINITCPIO_VERSION:-n/a}"
    printf 'token plugin: %s\n' "${TOKEN_PLUGIN_PATH:-none}"
    dsec "findmnt /"; dcmd findmnt -no SOURCE,FSTYPE,OPTIONS --target /
    dsec "lsblk"; dcmd lsblk -o NAME,TYPE,FSTYPE,SIZE,MOUNTPOINT
    dsec "/proc/cmdline"; dcmd cat /proc/cmdline
    dsec "LUKS header ($dev)"; dcmd_root cryptsetup luksDump "$dev"
    dsec "keyslots/tokens"; dcmd_root systemd-cryptenroll "$dev"
    dsec "TPM devices"; dcmd_root systemd-cryptenroll --tpm2-device=list
    dsec "sbctl status"; dcmd_root sbctl status
    dsec "bootctl status"; dcmd bootctl status
    dsec "mkinitcpio"; dcmd cat /etc/mkinitcpio.conf
    dsec "/etc/crypttab"; dcmd cat /etc/crypttab
    dsec "/etc/crypttab.initramfs"; dcmd cat /etc/crypttab.initramfs
    dsec "dracut config"; dcmd sh -c 'cat /etc/dracut.conf /etc/dracut.conf.d/*.conf 2>/dev/null'
    dsec "/etc/default/limine"; dcmd cat /etc/default/limine
    dsec "/etc/kernel/cmdline"; dcmd cat /etc/kernel/cmdline
    dsec "token plugins"; dcmd ls -l /usr/lib/cryptsetup
    dsec "packages"; dcmd pacman -Q sbctl sbsigntools tpm2-tss cryptsetup systemd mkinitcpio limine limine-mkinitcpio-hook limine-dracut-support dracut
    printf '%s===== END TPM-FDE DIAGNOSTIC DUMP =====%s\n' "$C_DIM" "$C_RESET"
}

# --- main ------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--help) usage; exit 0 ;;
            --steps) steps; exit 0 ;;
            -V|--version) printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;
            -v|--verbose) VERBOSE=1; shift ;;
            -d|--debug) DEBUG=1; VERBOSE=1; shift ;;
            --device)
                if [[ $# -lt 2 ]]; then
                    printf 'error: --device needs an argument\n' >&2
                    exit 2
                fi
                DEVICE=$2; shift 2 ;;
            --device=*) DEVICE=${1#*=}; shift ;;
            --no-sudo) NO_SUDO=1; shift ;;
            --askpass) ASKPASS=1; shift ;;
            --test-unlock) TEST_UNLOCK=1; shift ;;
            --dump) DUMP=1; shift ;;
            --quiet) QUIET=1; shift ;;
            --) shift; break ;;
            *) printf 'error: unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
        esac
    done
}

main() {
    parse_args "$@"
    debug "options: device=${DEVICE:-auto} no_sudo=$NO_SUDO askpass=$ASKPASS dump=$DUMP test_unlock=$TEST_UNLOCK quiet=$QUIET verbose=$VERBOSE debug=$DEBUG"
    info "tpm-fde-doctor $VERSION starting"
    init_sudo
    detect_versions
    resolve_luks_device || true

    check_secure_boot
    check_tpm
    check_luks
    check_tpm_token
    check_token_plugin
    check_cmdline
    check_initramfs
    check_mkinitcpio_pcr_change
    check_test_unlock

    build_next_steps
    print_summary

    if [[ $DUMP -eq 1 ]]; then
        dump_report
        exit 0
    fi
    exit "$EXIT_CODE"
}

main "$@"
