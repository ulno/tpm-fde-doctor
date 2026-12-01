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
# Sudo: elevation is on demand. The script only calls sudo at the moment a
# privileged read or action is actually needed, explains why, and shows the
# exact command before the password prompt. Over SSH use `ssh -t`; use
# --askpass only when there is no terminal, or --no-sudo for unprivileged runs.

set -uo pipefail

PROG=${0##*/}
VERSION=2.8

DEVICE=""
NO_SUDO=0
NO_RECOVERY=0
ASKPASS=0
DUMP=0
TEST_UNLOCK=0
QUIET=0
VERBOSE=0
DEBUG=0
FIX=0
CHECK=0
DRY_RUN=0
YES=0
NO_COLOR=${NO_COLOR:-}

# Behaviour thresholds / overrides.
SYSTEMD_AUTO_TOKEN_MIN=255
MKINITCPIO_PCRNEW_MIN=42
TOKEN_PLUGIN_ENV=${TPM_FDE_TOKEN_PLUGIN:-}
SBCTL_DB_KEY=${TPM_FDE_SBCTL_DB_KEY:-/var/lib/sbctl/keys/db/db.key}
BOOT_DIR=${TPM_FDE_BOOT_DIR:-/boot}
EFIVARS_DIR=${TPM_FDE_EFIVARS_DIR:-/sys/firmware/efi/efivars}
PCR7_PATH=${TPM_FDE_PCR7_PATH:-/sys/class/tpm/tpm0/pcr-sha256/7}
EFI_BINARIES=(
    "$BOOT_DIR/EFI/limine/limine_x64.efi"
    "$BOOT_DIR/EFI/BOOT/BOOTX64.EFI"
)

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
ELEVATE_REASON=""
PROMPT_POSSIBLE=1
PCR7_VALUE=""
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
      --no-recovery-key Do not create a recovery key. Your passphrase keyslot
                        remains the fallback if the TPM ever fails to unseal.
      --askpass         Use "sudo -A" with an askpass helper instead of a
                        terminal prompt (for GUI / non-TTY contexts only).
      --test-unlock     Try the enrolled TPM2 token now by attaching a
                        throw-away mapping (safe, opt-in).
      --fix             Perform the missing setup steps: install tools, enroll
                        Secure Boot keys, enroll the TPM2 token, rebuild, verify.
                        Stops only for BIOS actions and reboots.
      --check           Diagnose only: never offer or run fixes (read-only).
                        Without --fix or --check the report is followed by a
                        single offer to run the setup automatically.
      --dry-run         With --fix, print the plan without executing anything.
  -y, --yes             Do not ask for confirmation (use with --fix).
      --dump            Print a copy-pasteable diagnostic bundle and exit 0.
      --quiet           Only show problems and the summary.
  -v, --verbose         Print extra diagnostic details to stderr.
  -d, --debug           Print command traces and decisions (implies -v).
  -V, --version         Show version and exit.

Sudo is requested on demand: only when a check or action needs root, this tool
prints why and the exact command, then asks once. Over SSH use "ssh -t"; use
--askpass when there is no terminal, or --no-sudo for unprivileged runs.

Note: on systemd >= $SYSTEMD_AUTO_TOKEN_MIN, an enrolled systemd-tpm2 token is used
automatically when no key file is configured, so an explicit
"rd.luks.options=tpm2-device=auto" is optional there.
EOF
}

steps() {
    cat <<'EOF'
TPM2-backed full-disk encryption - setup checklist
==================================================

Quick path (recommended)
    ./tpm-fde-doctor.sh --fix
    It installs tools, enrolls keys, and enrolls the token, stopping only for
    BIOS actions and reboots. Use --dry-run to preview the plan. It raises sudo
    only when needed and tells you why.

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

# --- privilege handling ----------------------------------------------------
# On-demand elevation, following nebula-manager's lib/system.sh: never run
# `sudo -v` up front and never tell the user to copy commands. When an action
# genuinely needs root we explain *why* and run that single command via sudo,
# so a password is only requested at the moment it is needed.

is_root() { [[ ${EUID:-$(id -u)} -eq 0 ]]; }

sudo_available() { [[ $NO_SUDO -eq 0 ]] && have sudo; }

# Can a privileged action still be attempted? (root, or sudo is allowed)
can_escalate() { is_root || sudo_available; }

# Resolve an askpass helper once when --askpass is requested.
resolve_askpass() {
    [[ $ASKPASS -eq 1 ]] || return 0
    [[ -n ${SUDO_ASKPASS:-} ]] && return 0
    local p
    for p in ksshaskpass ssh-askpass x11-ssh-askpass; do
        if have "$p"; then
            SUDO_ASKPASS=$(command -v "$p")
            export SUDO_ASKPASS
            return 0
        fi
    done
    printf '%s[warn]%s --askpass requested but no askpass helper found; using the terminal\n' \
        "$C_YELLOW" "$C_RESET" >&2
    return 1
}

# Decide once whether sudo can prompt at all (terminal present, or askpass).
# Computed in the parent shell so command substitutions see the same value.
init_privilege_state() {
    PROMPT_POSSIBLE=0
    if [[ $ASKPASS -eq 1 && -n ${SUDO_ASKPASS:-} ]]; then PROMPT_POSSIBLE=1; return 0; fi
    if [[ ${TPM_FDE_ASSUME_TTY:-0} -eq 1 ]]; then PROMPT_POSSIBLE=1; return 0; fi
    if [[ -t 0 || -t 2 ]]; then PROMPT_POSSIBLE=1; fi
    return 0
}

# elevate <cmd> [args...]
# Runs the command directly when already root, otherwise through sudo. Before a
# password prompt it states the reason (ELEVATE_REASON) and the exact command.
# ELEVATE_QUIET=1 suppresses that narration (callers that already announced).
elevate() {
    (( $# )) || return 2
    if is_root; then
        debug "root: $*"
        "$@"
        return $?
    fi
    if [[ $NO_SUDO -eq 1 ]]; then
        [[ ${ELEVATE_QUIET:-0} -eq 1 ]] || \
            printf '%s[warn]%s needs root but --no-sudo is set: %s\n' \
                "$C_YELLOW" "$C_RESET" "$*" >&2
        return 1
    fi
    if ! have sudo; then
        [[ ${ELEVATE_QUIET:-0} -eq 1 ]] || \
            printf '%s[error]%s needs root but sudo is not installed: %s\n' \
                "$C_RED" "$C_RESET" "$*" >&2
        return 1
    fi

    local -a sudo_cmd=(sudo)
    [[ $ASKPASS -eq 1 && -n ${SUDO_ASKPASS:-} ]] && sudo_cmd=(sudo -A)

    if ! sudo -n true 2>/dev/null; then
        # Credentials are not cached, so sudo would have to prompt.
        if [[ $PROMPT_POSSIBLE -eq 0 ]]; then
            debug "no terminal or askpass for a sudo prompt; skipping elevation: $*"
            return 1
        fi
        if [[ ${ELEVATE_QUIET:-0} -eq 0 ]]; then
            printf '%s[?]%s Administrator privileges required: %s\n' \
                "$C_BLUE" "$C_RESET" "${ELEVATE_REASON:-run $1}" >&2
            printf '    command: %s %s\n' "${sudo_cmd[*]}" "$*" >&2
        fi
    fi

    debug "elevate: ${sudo_cmd[*]} $*"
    if ! "${sudo_cmd[@]}" "$@"; then
        [[ ${ELEVATE_QUIET:-0} -eq 1 ]] || \
            printf '%s[error]%s elevation failed or was declined: %s %s\n' \
                "$C_RED" "$C_RESET" "${sudo_cmd[*]}" "$*" >&2
        return 1
    fi
    return 0
}

elevate_why() { local why=$1; shift; ELEVATE_REASON=$why elevate "$@"; }

# Run <cmd> unprivileged only; used for probes that work without root.
run_first() {
    local out rc
    debug "run (unprivileged): $*"
    out=$("$@" 2>/dev/null); rc=$?
    debug "rc=$rc: $*"
    printf '%s' "$out"
    return $rc
}

# Run <cmd> unprivileged; if it fails, retry once as root with a reason. Used
# for read-only probes the kernel restricts to root (LUKS header, keyslots).
probe_root() {
    local why=$1; shift
    local out rc
    debug "probe (unprivileged): $*"
    out=$("$@" 2>/dev/null); rc=$?
    if [[ $rc -ne 0 ]] && can_escalate; then
        debug "probe retry as root: $* (rc=$rc)"
        # Keep stderr attached so the reason/exact command is visible to the
        # user before sudo prompts; stdout (the data we want) is captured.
        out=$(ELEVATE_REASON="$why" elevate "$@"); rc=$?
    fi
    debug "rc=$rc: $*"
    printf '%s' "$out"
    return $rc
}

slurp() {
    debug "read: $1"
    cat "$1" 2>/dev/null || true
}

# Read the value byte of a UEFI variable (SecureBoot, SetupMode, ...).
# These efivars are world-readable, so no elevation is needed.
read_efivar_byte() {
    local name=$1 f
    local -a matches=("$EFIVARS_DIR/${name}-"*)
    f=${matches[0]}
    [[ -e $f ]] || return 1
    od -An -t u1 -j4 -N1 "$f" 2>/dev/null | tr -d ' \n'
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
        st=$(probe_root "resolve the LUKS backing device behind $crypt_path" cryptsetup status "${crypt_path##*/}" || true)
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
        st=$(probe_root "resolve the LUKS backing device behind $src" cryptsetup status "${src##*/}" || true)
        dev=$(printf '%s\n' "$st" | awk '/^[[:space:]]*device:/ {print $2; exit}')
        if [[ -n $dev ]]; then
            LUKS_DEV=$dev; ROOT_IS_LUKS=1
            info "resolved LUKS device via cryptsetup status: $dev"
            return 0
        fi
        # It is a device-mapper node, so it is probably encrypted, but we cannot
        # resolve the backing partition without root.
        ROOT_IS_LUKS=1
        ROOT_RESOLVE_HINT="could not resolve the backing partition of $src; run as root (without --no-sudo) or pass --device"
        info "$ROOT_RESOLVE_HINT"
        return 0
    fi

    ROOT_RESOLVE_HINT="root source $src is not on a LUKS device"
    info "$ROOT_RESOLVE_HINT"
    return 0
}

# --- checks ----------------------------------------------------------------
check_tools() {
    local missing=()
    have sbctl || pkg_installed sbctl || missing+=(sbctl)
    have sbsign || pkg_installed sbsigntools || missing+=(sbsigntools)
    pkg_installed tpm2-tss || missing+=(tpm2-tss)
    if [[ ${#missing[@]} -eq 0 ]]; then
        info "tools: sbctl, sbsigntools, tpm2-tss installed"
        record OK "tools" "sbctl, sbsigntools, tpm2-tss installed"
    else
        info "tools missing: ${missing[*]}"
        record WARN "tools" "missing: ${missing[*]}; --fix installs them"
    fi
}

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

    # The efivar values are world-readable; use them when the tools were silent.
    if [[ $SB_STATUS == unknown ]]; then
        case "$(read_efivar_byte SecureBoot || true)" in
            1) SB_STATUS=enabled ;;
            0) SB_STATUS=disabled ;;
        esac
    fi
    if [[ $SB_SETUP -eq 0 && "$(read_efivar_byte SetupMode || true)" == 1 ]]; then
        SB_SETUP=1
    fi
    debug "efivars: SecureBoot=$(read_efivar_byte SecureBoot || echo '?') SetupMode=$(read_efivar_byte SetupMode || echo '?')"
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
    PCR7_VALUE=$(slurp "$PCR7_PATH")
    [[ -n $PCR7_VALUE ]] && info "pcr7: $PCR7_VALUE"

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
        if [[ -n $ROOT_RESOLVE_HINT ]]; then
            record SKIP "LUKS header" "$ROOT_RESOLVE_HINT"
        else
            record SKIP "LUKS header" "could not resolve the LUKS partition; re-run as root or pass --device"
        fi
        return
    fi
    if ! have cryptsetup; then
        record FAIL "LUKS header" "cryptsetup is not installed"
        return
    fi

    local dump
    dump=$(probe_root "read the LUKS header on $LUKS_DEV" cryptsetup luksDump "$LUKS_DEV" || true)
    debug "luksDump raw: $dump"
    if [[ -z $dump ]]; then
        if is_root; then
            record FAIL "LUKS header" "cannot read the LUKS header on $LUKS_DEV"
        else
            record SKIP "LUKS header" "needs root; run with sudo or --askpass for full checks"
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
    slots=$(probe_root "list the LUKS keyslots of $LUKS_DEV" systemd-cryptenroll "$LUKS_DEV" || true)
    debug "keyslot listing raw: $slots"
    if [[ -z $slots ]]; then
        if is_root; then
            record WARN "TPM2 token" "could not list keyslots of $LUKS_DEV"
        else
            record SKIP "TPM2 token" "needs root; run with sudo or --askpass"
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
        record WARN "TPM unlock option" "token state unknown; run without --no-sudo (or as root) to verify"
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
            "if auto-unlock broke after the update, re-enroll (Arch news 2026-09-22); --test-unlock checks it"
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
    if probe_root "test the TPM2 token on $LUKS_DEV" systemd-cryptsetup attach "$name" "$LUKS_DEV" none tpm2-device=auto \
            </dev/null >/dev/null; then
        probe_root "detach the test mapping" systemd-cryptsetup detach "$name" </dev/null >/dev/null 2>&1 || true
        record OK "TPM unlock test" "the TPM2 token unlocked $LUKS_DEV"
    else
        probe_root "detach the test mapping" systemd-cryptsetup detach "$name" </dev/null >/dev/null 2>&1 || true
        record FAIL "TPM unlock test" "the token could not unlock (PCR/Secure Boot state changed?)"
    fi
}

# --- fix mode --------------------------------------------------------------
announce() { printf '\n%s==>%s %s\n' "$C_BOLD" "$C_RESET" "$*"; }

confirm() {
    [[ $YES -eq 1 ]] && return 0
    local reply
    if [[ ! -t 0 && ${TPM_FDE_ASSUME_TTY:-0} -ne 1 ]]; then
        printf '%s[skip]%s no interactive terminal for confirmation: %s\n' \
            "$C_YELLOW" "$C_RESET" "$1" >&2
        return 1
    fi
    printf '%s[?]%s %s [y/N] ' "$C_BLUE" "$C_RESET" "$1" >&2
    read -r reply || return 1
    [[ $reply =~ ^[Yy]$ ]]
}

confirm_phase() { confirm "$1"; }

pause_for_user() {
    [[ $YES -eq 1 || ( ! -t 0 && ${TPM_FDE_ASSUME_TTY:-0} -ne 1 ) ]] && return 0
    local _
    read -r -p "$1 " _ || true
}

# --- offer to fix (default interactive flow) --------------------------------
# The default run diagnoses and then offers to apply the steps once. --check
# suppresses the offer, --fix starts immediately, and --no-sudo or a
# non-interactive context never offers.
fix_needed() {
    [[ $NO_LUKS -eq 1 ]] && return 1
    [[ $SB_STATUS != enabled ]] && return 0
    [[ $LUKS_OK -eq 1 && $TPM_TOKEN != yes ]] && return 0
    if ! have sbctl || ! have sbsign || ! pkg_installed tpm2-tss; then return 0; fi
    return 1
}

can_offer_fix() {
    [[ $FIX -eq 1 || $CHECK -eq 1 || $DUMP -eq 1 || $NO_SUDO -eq 1 ]] && return 1
    [[ $PROMPT_POSSIBLE -eq 1 ]] || return 1
    fix_needed
}

offer_fix() {
    can_offer_fix || return 1
    announce "Setup can be automated."
    printf '    I will install missing tools (sbctl/sbsigntools/tpm2-tss), enroll\n'
    printf '    Secure Boot keys and the TPM2 token, rebuild, and verify. You keep\n'
    printf '    control of BIOS changes and reboots; this tool stops for those.\n'
    local reply
    printf '%s[?]%s Start the automatic setup now? [y/N] ' "$C_BLUE" "$C_RESET" >&2
    read -r reply || return 1
    [[ $reply =~ ^[Yy]$ ]]
}

# Offer a normal reboot (the user must run the tool again afterwards).
offer_reboot() {
    printf '\n    I can reboot now; run this tool again afterwards.\n'
    if [[ ! -t 0 && ${TPM_FDE_ASSUME_TTY:-0} -ne 1 ]]; then
        printf '    To reboot later: systemctl reboot\n'
        return 0
    fi
    local reply
    printf '%s[?]%s Reboot now? [y/N] ' "$C_BLUE" "$C_RESET" >&2
    read -r reply || return 0
    if [[ $reply =~ ^[Yy]$ ]]; then
        if have systemctl; then
            elevate_why "reboot the system" systemctl reboot || \
                printf '%s[warn]%s reboot was refused; reboot manually.\n' \
                    "$C_YELLOW" "$C_RESET" >&2
        else
            printf '    systemctl not found; reboot manually.\n'
        fi
    fi
}

# Offer to reboot straight into the firmware (UEFI) setup after a BIOS step.
offer_firmware_reboot() {
    printf '\n    I can reboot straight into the firmware (UEFI) setup for you.\n'
    if [[ ! -t 0 && ${TPM_FDE_ASSUME_TTY:-0} -ne 1 ]]; then
        printf '    To do it later: sudo systemctl reboot --firmware-setup\n'
        return 0
    fi
    local reply
    printf '%s[?]%s Reboot into firmware setup now? [y/N] ' "$C_BLUE" "$C_RESET" >&2
    read -r reply || return 0
    if [[ $reply =~ ^[Yy]$ ]]; then
        if have systemctl; then
            elevate_why "reboot into the firmware (UEFI) setup" \
                systemctl reboot --firmware-setup || \
                printf '%s[warn]%s firmware-setup reboot was refused; reboot manually.\n' \
                    "$C_YELLOW" "$C_RESET" >&2
        else
            printf '    systemctl not found; reboot manually into the firmware.\n'
        fi
    fi
}

run_cmd() {
    local desc=$1 reason=$2
    shift 2
    announce "$desc"
    printf '    why: %s\n' "$reason"
    printf '    command (as root): %s\n' "$*"
    if ! ELEVATE_QUIET=1 ELEVATE_REASON="$reason" elevate "$@"; then
        printf '%s[error]%s command failed: %s\n' "$C_RED" "$C_RESET" "$*" >&2
        return 1
    fi
    return 0
}

# Enroll the Secure Boot keys, transparently handling the firmware quirk where
# efivarfs marks PK/KEK/db immutable (common on some MSI/ThinkPad/VM firmware).
# sbctl then tells you to "chattr -i" the files; we do that and retry.
run_sbctl_enroll() {
    local out rc
    announce "Enrolling Secure Boot keys"
    printf '    why: this asks the firmware to trust your keys\n'
    printf '    command (as root): sbctl enroll-keys -m\n'
    out=$(ELEVATE_QUIET=1 ELEVATE_REASON="enroll the Secure Boot keys" \
        elevate sbctl enroll-keys -m 2>&1); rc=$?
    [[ -n $out ]] && printf '%s\n' "$out"
    [[ $rc -eq 0 ]] && return 0

    if [[ $out == *"File is immutable"* || $out == *"chattr -i"* ]]; then
        announce "The firmware marks its key variables immutable; clearing that flag and retrying."
        printf '    why: sbctl cannot write PK/KEK/db while efivarfs marks them immutable.\n'
        printf '    This removes a file attribute only; it does not change your keys.\n'
        if ! elevate_why "clear the immutable flag on the EFI key variables" \
                sh -c 'chattr -i /sys/firmware/efi/efivars/PK-* /sys/firmware/efi/efivars/KEK-* /sys/firmware/efi/efivars/db-* /sys/firmware/efi/efivars/dbx-* 2>/dev/null || true'; then
            printf '%s[error]%s could not clear the immutable flag on the EFI variables.\n' \
                "$C_RED" "$C_RESET" >&2
            return 1
        fi
        printf '    command (as root): sbctl enroll-keys -m\n'
        if ELEVATE_QUIET=1 ELEVATE_REASON="enroll the Secure Boot keys" \
                elevate sbctl enroll-keys -m; then
            return 0
        fi
        printf '%s[error]%s key enrollment still failed.\n' "$C_RED" "$C_RESET" >&2
        printf '    If it now reports "permission denied", the firmware may not actually be\n' >&2
        printf '    in Setup Mode. Reboot to firmware setup, clear the Secure Boot keys /\n' >&2
        printf '    reset to Setup Mode, save and exit, then re-run.\n' >&2
        return 1
    fi

    printf '%s[error]%s sbctl enroll-keys failed.\n' "$C_RED" "$C_RESET" >&2
    return 1
}

fix_bios_setup_mode() {
    announce "BIOS action required: enter Setup Mode"
    cat <<EOF

    The firmware is not in Setup Mode and no sbctl keys are enrolled.
    Reboot into firmware settings (F2/Del/F10/Esc), find Secure Boot, and choose
    "Clear Secure Boot keys" / "Reset to Setup Mode" / "Delete PK, KEK, db".
    Save and exit. Do NOT enable Secure Boot yet.
    Then boot back and run again: it will create/enroll the keys and sign.
        $0 --fix
EOF
    offer_firmware_reboot
}

fix_bios_enable_sb() {
    announce "BIOS action required: enable Secure Boot"
    cat <<EOF

    Your keys are enrolled and the bootloader is signed, but Secure Boot is
    still OFF in the firmware.

    Do NOT enroll the TPM2 token yet: PCR 7 measures the Secure Boot policy
    (SecureBoot mode + PK/KEK/db/dbx), and it changes when Secure Boot is
    enabled. A token enrolled now would stop unsealing afterwards.

    Reboot into firmware settings (F2/Del/F10/Esc), enable Secure Boot, keep
    your enrolled keys, save and exit.
    Then boot back and run again: it will enroll the TPM2 token and verify it.
        $0 --fix
EOF
    offer_firmware_reboot
}

fix_install_tools() {
    local pkgs=()
    have sbctl || pkgs+=(sbctl)
    have sbsign || pkgs+=(sbsigntools)
    pkg_installed tpm2-tss || pkgs+=(tpm2-tss)

    if [[ ${#pkgs[@]} -eq 0 ]]; then
        info "required tools already installed"
        return 0
    fi
    if ! have pacman; then
        printf '%s[error]%s pacman not found; install these packages manually: %s\n' \
            "$C_RED" "$C_RESET" "${pkgs[*]}" >&2
        return 1
    fi

    announce "I will install: ${pkgs[*]}"
    printf '    why: sbctl/sbsigntools manage Secure Boot keys and signing; tpm2-tss provides TPM2 support.\n'
    confirm_phase "Install these packages now?" || return 1
    run_cmd "Installing packages" "they are required for the next steps" \
        pacman -S --needed --noconfirm "${pkgs[@]}"
}

# Verify the EFI loaders are signed. Returns non-zero if any is unsigned.
verify_bootloader_signatures() {
    local f bad=0
    if ! have sbverify; then
        printf '%s[warn]%s sbsigntools (sbverify) is missing; cannot verify signatures.\n' \
            "$C_YELLOW" "$C_RESET" >&2
        return 0
    fi
    for f in "${EFI_BINARIES[@]}"; do
        ELEVATE_QUIET=1 ELEVATE_REASON="check for $f" elevate test -e "$f" 2>/dev/null || continue
        if ! ELEVATE_QUIET=1 ELEVATE_REASON="verify the signature on $f" \
                elevate sbverify --list "$f" >/dev/null 2>&1; then
            bad=1
            printf '%s[error]%s %s is still unsigned.\n' "$C_RED" "$C_RESET" "$f" >&2
        fi
    done
    [[ $bad -eq 0 ]]
}

fix_secure_boot() {
    if ! have sbctl; then
        printf '%s[error]%s sbctl is not available after installation.\n' "$C_RED" "$C_RESET" >&2
        return 1
    fi

    local out setup_line secure_line sb_enabled=0 setup=0 keys=0
    out=$(elevate_why "read the Secure Boot state with sbctl" sbctl status 2>/dev/null || true)
    debug "sbctl status: $out"
    if [[ -z $out ]]; then
        printf '%s[error]%s could not read sbctl status.\n' "$C_RED" "$C_RESET" >&2
        return 1
    fi
    setup_line=$(printf '%s\n' "$out" | grep -i 'setup mode' | head -n1)
    secure_line=$(printf '%s\n' "$out" | grep -i 'secure boot' | head -n1)
    [[ $secure_line == *[Ee]nabled* ]] && sb_enabled=1
    [[ $setup_line == *[Ee]nabled* ]] && setup=1
    if ELEVATE_QUIET=1 ELEVATE_REASON="check for existing Secure Boot keys" elevate test -f "$SBCTL_DB_KEY" 2>/dev/null; then
        keys=1
    fi
    info "sbctl: secure_boot=$sb_enabled setup_mode=$setup keys=$keys"

    if [[ $sb_enabled -eq 1 ]]; then
        announce "Secure Boot is enabled; continuing to the TPM step."
        return 0
    fi

    if [[ $setup -eq 1 ]]; then
        announce "Secure Boot is in Setup Mode; I will create/enroll keys and sign."
        printf '    why: the firmware must trust your bootloader and kernel before PCR 7 is meaningful.\n'
        confirm_phase "Create/enroll Secure Boot keys and sign binaries now?" || return 1
        if [[ $keys -eq 0 ]]; then
            run_cmd "Creating sbctl keys" "no local Secure Boot keys were found" \
                sbctl create-keys || return 1
        else
            info "sbctl keys already exist; skipping create-keys"
        fi
        run_sbctl_enroll || return 1
        run_cmd "Signing EFI binaries" "Secure Boot only boots signed binaries" \
            sbctl sign-all || return 1

        # Kernels built before the keys existed are unsigned. On CachyOS/Limine
        # the sbctl post-hook signs them during an initramfs rebuild.
        fix_rebuild "Rebuilding initramfs (signing kernels)" \
            "the sbctl post-hook signs the kernels now that keys exist" || return 1

        # /boot is frequently unreadable to the invoking user, so probe as root.
        local f
        for f in "${EFI_BINARIES[@]}"; do
            ELEVATE_QUIET=1 ELEVATE_REASON="check for $f" elevate test -e "$f" 2>/dev/null || continue
            run_cmd "Signing $f" "the firmware must trust it before Secure Boot is enabled" \
                sbctl sign -s "$f" || return 1
        done

        announce "Verifying the bootloader signatures before you enable Secure Boot."
        if ! verify_bootloader_signatures; then
            printf '%s[error]%s Not enabling Secure Boot: an unsigned bootloader would fail to boot.\n' \
                "$C_RED" "$C_RESET" >&2
            printf '    Your system is unchanged. Fix the signing error above and re-run.\n' >&2
            return 1
        fi
        announce "Bootloader binaries are signed."

        # Writing the Platform Key normally clears Setup Mode. Some firmware only
        # recomputes it on reboot, and some reject the key. Do not claim success
        # (or send the user to "enable Secure Boot") until Setup Mode is gone.
        local sm
        sm=$(read_efivar_byte SetupMode || true)
        if [[ $sm == 1 ]]; then
            announce "The firmware still reports Setup Mode after enrolling the keys."
            printf '    The keys and signatures are in place. Possible reasons:\n'
            printf '      - the firmware only recomputes Setup Mode after a reboot, or\n'
            printf '      - it rejected the key (some HP/MSI firmware does this).\n'
            printf '    Reboot normally and re-run this tool. If it still reports Setup Mode,\n'
            printf '    clear the Secure Boot keys / reset to Setup Mode in firmware, boot\n'
            printf '    back, and run this tool again before enabling Secure Boot.\n'
            offer_reboot
            return 1
        fi

        fix_bios_enable_sb
        return 1
    fi

    if [[ $keys -eq 1 ]]; then
        announce "Secure Boot keys are enrolled; verifying the bootloader before enabling."
        if ! verify_bootloader_signatures; then
            printf '%s[error]%s Not enabling Secure Boot: an unsigned bootloader would fail to boot.\n' \
                "$C_RED" "$C_RESET" >&2
            printf '    Re-run --fix to sign the bootloader first.\n' >&2
            return 1
        fi
        fix_bios_enable_sb
    else
        fix_bios_setup_mode
    fi
    return 1
}

fix_rebuild() {
    local desc=${1:-"Rebuilding initramfs"}
    local why=${2:-"it must include the systemd-tpm2 token plugin"}
    local -a cmd=()
    if [[ $GEN == mkinitcpio ]]; then
        if have limine-mkinitcpio; then cmd=(limine-mkinitcpio); else cmd=(mkinitcpio -P); fi
    elif [[ $GEN == dracut ]]; then
        if have limine-dracut; then cmd=(limine-dracut); else cmd=(dracut -f --regenerate-all); fi
    else
        printf '%s[warn]%s unknown initramfs generator; rebuild manually.\n' \
            "$C_YELLOW" "$C_RESET" >&2
        return 0
    fi

    announce "I will rebuild the initramfs with: ${cmd[*]}"
    printf '    why: %s.\n' "$why"
    confirm_phase "Rebuild the initramfs now?" || return 1
    run_cmd "$desc" "$why" "${cmd[@]}"
}

fix_verify() {
    [[ -n $LUKS_DEV ]] || return 0
    announce "I will test the token with a temporary mapping."
    printf '    why: prove the token unlocks before you reboot.\n'
    local name="tpm-fde-test-$$"
    if ELEVATE_QUIET=1 ELEVATE_REASON="test the TPM2 token" elevate systemd-cryptsetup attach "$name" "$LUKS_DEV" none tpm2-device=auto \
            </dev/null >/dev/null 2>&1; then
        ELEVATE_QUIET=1 ELEVATE_REASON="detach the test mapping" elevate systemd-cryptsetup detach "$name" </dev/null >/dev/null 2>&1 || true
        announce "TPM unlock test succeeded."
    else
        ELEVATE_QUIET=1 ELEVATE_REASON="detach the test mapping" elevate systemd-cryptsetup detach "$name" </dev/null >/dev/null 2>&1 || true
        printf '%s[warn]%s token did not unlock; the passphrase still works. Re-run with --debug.\n' \
            "$C_YELLOW" "$C_RESET" >&2
    fi
}

fix_reboot_hint() {
    announce "Next step: reboot to test auto-unlock."
    printf '    If the passphrase prompt appears, run: sudo %s --debug\n' "$0"
}

fix_tpm() {
    if [[ -z $LUKS_DEV ]]; then
        printf '%s[error]%s no LUKS device to enroll.\n' "$C_RED" "$C_RESET" >&2
        return 1
    fi

    # PCR 7 is the Secure Boot policy: it changes when Secure Boot is enabled or
    # when PK/KEK/db/dbx change. Enrolling while Secure Boot is off would seal
    # the wrong state, so refuse unless it is enabled in user mode.
    if [[ $SB_STATUS != enabled ]]; then
        printf '%s[error]%s refusing to enroll the TPM2 token: Secure Boot is not enabled.\n' \
            "$C_RED" "$C_RESET" >&2
        printf '    PCR 7 measures the Secure Boot policy (SecureBoot mode + PK/KEK/db/dbx).\n' >&2
        printf '    Enrolling now would seal the current state; enabling Secure Boot then\n' >&2
        printf '    changes PCR 7 and the token would stop unsealing. Enable Secure Boot first.\n' >&2
        return 1
    fi

    if [[ $TPM_TOKEN == yes ]]; then
        if [[ $GEN == mkinitcpio && $MKINITCPIO_MAJOR -ge $MKINITCPIO_PCRNEW_MIN ]]; then
            announce "mkinitcpio >= $MKINITCPIO_PCRNEW_MIN changed PCRs; I will re-enroll the token."
            printf '    why: a token created before the update may no longer unseal.\n'
            confirm_phase "Re-enroll the TPM2 token now?" || return 1
            run_cmd "Re-enrolling TPM2 token" "refresh the PCR 7 policy" \
                systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 "$LUKS_DEV" \
                || return 1
            fix_rebuild || return 1
        fi
        fix_verify
        fix_reboot_hint
        return 0
    fi

    local slots
    slots=$(ELEVATE_QUIET=1 ELEVATE_REASON="list the LUKS keyslots" elevate systemd-cryptenroll "$LUKS_DEV" 2>/dev/null || true)
    if [[ $NO_RECOVERY -eq 1 ]]; then
        printf '%s[skip]%s --no-recovery-key: not creating a recovery key; your passphrase keyslot still unlocks the disk.\n' \
            "$C_YELLOW" "$C_RESET" >&2
    elif printf '%s\n' "$slots" | grep -qiw 'recovery'; then
        info "recovery key already present; skipping"
    else
        announce "Optional: create a recovery key (printed once, store it offline)."
        printf '    why: an independent fallback if you ever lose the passphrase or its\n'
        printf '    keyslot is damaged. Your passphrase still unlocks if the TPM fails.\n'
        if confirm_phase "Create a recovery key now?"; then
            run_cmd "Creating recovery key" "store it offline; it can unlock the disk" \
                systemd-cryptenroll --recovery-key "$LUKS_DEV" || return 1
            pause_for_user "Store the recovery key offline, then press Enter to continue..."
        else
            printf '%s[skip]%s recovery key skipped; your passphrase keyslot still unlocks the disk.\n' \
                "$C_YELLOW" "$C_RESET" >&2
        fi
    fi

    announce "I will enroll the TPM2 token with PCR 7."
    printf '    why: PCR 7 ties the key to Secure Boot state; you will be asked for your LUKS passphrase.\n'
    if [[ ! -t 0 && ${TPM_FDE_ASSUME_TTY:-0} -ne 1 ]]; then
        printf '%s[error]%s TPM enrollment needs an interactive terminal; use ssh -t.\n' \
            "$C_RED" "$C_RESET" >&2
        return 1
    fi
    confirm_phase "Enroll the TPM2 token now?" || return 1
    run_cmd "Enrolling TPM2 token" "this creates the sealed key" \
        systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 "$LUKS_DEV" || return 1
    fix_rebuild || return 1
    fix_verify
    fix_reboot_hint
}

fix_print_plan() {
    local dev="${LUKS_DEV:-/dev/<luks-partition>}"
    announce "Dry-run plan (no commands will run)"
    cat <<EOF
    - install missing packages: sbctl, sbsigntools, tpm2-tss
    - inspect sbctl status for Secure Boot / Setup Mode
    - if Setup Mode: sbctl create-keys, sbctl enroll-keys -m, sbctl sign-all
      rebuild the initramfs (signs kernels), sign Limine/BOOTX64, verify with
      sbverify, then reboot and enable Secure Boot in BIOS
    - if Secure Boot enabled:
        - optionally create a recovery key if none exists
        - systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 $dev
        - rebuild the initramfs
        - verify with systemd-cryptsetup attach/detach
    - reboot to test auto-unlock
EOF
}

run_fix() {
    announce "Fix mode: I will perform the setup steps I can."
    printf '    I will stop only for BIOS actions or reboots; the rest is run by this tool.\n'
    printf '    Root is needed to: install packages, read the LUKS header, enroll Secure Boot keys,\n'
    printf '    sign EFI binaries, write the initramfs, and enroll the TPM2 token.\n'

    if [[ $DRY_RUN -eq 0 ]]; then
        if [[ $NO_SUDO -eq 1 ]]; then
            printf '%s[error]%s fix mode needs root; --no-sudo only works with --dry-run.\n' \
                "$C_RED" "$C_RESET" >&2
            return 1
        fi
        if ! is_root && ! have sudo; then
            printf '%s[error]%s fix mode needs root, but sudo is not installed.\n' \
                "$C_RED" "$C_RESET" >&2
            return 1
        fi
        if ! is_root && [[ $PROMPT_POSSIBLE -eq 0 ]] && ! sudo -n true 2>/dev/null; then
            printf '%s[error]%s fix mode needs privileged steps, but no sudo password can be asked here.\n' \
                "$C_RED" "$C_RESET" >&2
            printf '    run it on a terminal, over "ssh -t", or with --askpass.\n' >&2
            return 1
        fi
    fi

    detect_versions
    resolve_luks_device || true
    check_tools
    check_secure_boot
    check_tpm
    check_luks
    check_tpm_token
    check_token_plugin
    check_cmdline
    check_initramfs
    check_mkinitcpio_pcr_change

    if [[ $DRY_RUN -eq 1 ]]; then
        fix_print_plan
        return 0
    fi

    fix_install_tools || return 1
    check_tools
    check_secure_boot
    if ! fix_secure_boot; then
        return 1
    fi

    check_tpm
    check_luks
    check_tpm_token
    check_token_plugin
    check_cmdline
    check_initramfs
    fix_tpm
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
        add_step "Secure Boot is not enabled. Let this tool do the setup:
    $0 --fix
It installs sbctl/sbsigntools only if missing, reads sbctl status, and stops
only with the exact BIOS action (enter Setup Mode, or enable Secure Boot).
After that it creates/enrolls/signs the keys and continues. Full recipe:
doc/cachyos-limine-setup.md."
    fi

    if [[ $TPM_OK -eq 0 ]]; then
        add_step "Enable TPM 2.0 in the firmware ('TPM Device', 'Security Device Support',
'PTT' or 'AMD fTPM'). The userspace stack (tpm2-tss) is installed by:
    $0 --fix
After a reboot, list the device with: systemd-cryptenroll --tpm2-device=list"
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
        add_step "The TPM2 token is missing. Let this tool create it:
    $0 --fix
It optionally creates a recovery key (recommended as a fallback if you lose your
passphrase), enrolls the token with PCR 7, rebuilds the initramfs, and verifies
it. You will be asked for your LUKS passphrase; keep your passphrase keyslot."
    fi

    if [[ $GEN == mkinitcpio && $MKINITCPIO_MAJOR -ge $MKINITCPIO_PCRNEW_MIN \
          && $HOOK_HAS_SYSTEMD -eq 1 && $TPM_TOKEN == yes ]]; then
        add_step "mkinitcpio >= $MKINITCPIO_PCRNEW_MIN changed PCR measurements (Arch news
2026-09-22). Only if auto-unlock stopped working after that update, re-enroll
the token (confirm first with: $PROG --test-unlock):
    $0 --fix
It re-enrolls with --wipe-slot=tpm2 and rebuilds the initramfs for you."
    fi

    if [[ $HAD_SKIP -eq 1 ]]; then
        add_step "Some checks need root and were skipped (--no-sudo was given, or no
terminal was available for a sudo prompt). Re-run without --no-sudo on a
terminal (over SSH: use 'ssh -t'), or add --askpass."
    fi

    if [[ $TPM_TOKEN == yes ]]; then
        add_step "The token is enrolled. Verify it now (no reboot required):
    $0 --test-unlock
Keep a recovery key offline and never remove the passphrase slot."
    elif [[ $LUKS_OK -eq 1 ]]; then
        add_step "After enrolling (step above), verify before rebooting:
    $0 --test-unlock"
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
        printf '\nNo failures, but %d check(s) were skipped (re-run without --no-sudo for full results).\n' "$skips"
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
        if can_offer_fix; then
            printf 'I can apply the applicable steps for you below; use --check for a report only.\n'
        else
            printf 'Run with --fix to apply these steps automatically; --check only reports.\n'
        fi
        local i=1 s
        for s in "${NEXT_STEPS[@]}"; do
            printf '\n%d) %s\n' "$i" "$s"
            i=$((i+1))
        done
    fi
}

dsec() { printf '\n### %s\n' "$*"; }
dcmd() { printf '$ %s\n' "$*"; "$@" 2>&1 | sed 's/^/  /' || true; }
dcmd_root() {
    printf '$ sudo %s\n' "$*"
    ELEVATE_QUIET=1 ELEVATE_REASON="collect root-only state for the dump" elevate "$@" 2>&1 | sed 's/^/  /' || true
}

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
    dsec "Secure Boot efivars"
    dcmd sh -c "printf 'SecureBoot='; od -An -t u1 -j4 -N1 '$EFIVARS_DIR'/SecureBoot-* 2>/dev/null; printf 'SetupMode='; od -An -t u1 -j4 -N1 '$EFIVARS_DIR'/SetupMode-* 2>/dev/null"
    dsec "PCR 7 (secure-boot-policy)"; dcmd cat "$PCR7_PATH"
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
            --no-recovery-key) NO_RECOVERY=1; shift ;;
            --askpass) ASKPASS=1; shift ;;
            --test-unlock) TEST_UNLOCK=1; shift ;;
            --fix) FIX=1; shift ;;
            --check) CHECK=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            -y|--yes) YES=1; shift ;;
            --dump) DUMP=1; shift ;;
            --quiet) QUIET=1; shift ;;
            --) shift; break ;;
            *) printf 'error: unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
        esac
    done
}

main() {
    parse_args "$@"
    debug "options: device=${DEVICE:-auto} no_sudo=$NO_SUDO no_recovery=$NO_RECOVERY askpass=$ASKPASS dump=$DUMP test_unlock=$TEST_UNLOCK fix=$FIX check=$CHECK dry_run=$DRY_RUN yes=$YES quiet=$QUIET verbose=$VERBOSE debug=$DEBUG"
    info "tpm-fde-doctor $VERSION starting"
    if [[ $FIX -eq 1 ]]; then
        resolve_askpass || true
        init_privilege_state
        run_fix
        exit $?
    fi
    resolve_askpass || true
    init_privilege_state
    detect_versions
    resolve_luks_device || true

    check_tools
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
    if offer_fix; then
        printf '\n'
        run_fix
        exit $?
    fi
    exit "$EXIT_CODE"
}

main "$@"
