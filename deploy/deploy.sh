#!/system/bin/sh
# LSA release deployer.  This is copied verbatim to LSADeploy/deploy.sh by
# tools/build_deploy_package.ps1.  It deliberately contains no phone model
# policy and never imports runtime state or an authentication secret.
set -eu

SELF_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
MODE="${1:-full}"

case "$MODE" in
    full|framework-only|resume-rootfs) ;;
    *)
        printf '%s\n' "usage: $0 [full|framework-only|resume-rootfs]" >&2
        exit 2
        ;;
esac

TERMUX_PACKAGE="${LSA_TERMUX_PACKAGE:-com.termux}"
TERMUX_HOME="/data/data/$TERMUX_PACKAGE/files/home"
TERMUX_PREFIX="/data/data/$TERMUX_PACKAGE/files/usr"
# Preserve the Android-root launcher before adding Termux to PATH.  Termux
# ships an app-private su compatibility wrapper with the same name; resolving
# `su` after the PATH rewrite would select that wrapper instead of Magisk/su,
# which cannot perform the supplementary-group handoff needed for networking.
ANDROID_SU_BIN="$(command -v su 2>/dev/null || true)"
# Android `su` implementations are not consistent about preserving Termux's
# PATH.  Bootstrap it before the first parser or capability probe; otherwise a
# rooted deployment can fail on a perfectly valid Termux installation merely
# because Android's root shell has no awk, sed, or checksum tool on its PATH.
PATH="$TERMUX_PREFIX/bin:/system/bin:/system/xbin${PATH:+:$PATH}"
export PATH
ROOT_DST="/data/local/RootStart"
NONROOT_DST="$TERMUX_HOME/NonRootStart"
ROOTFS="${LSA_ROOTFS:-/data/local/linux}"
BACKUP_ROOT="/data/local/LSADeploy-backups"
PREINSTALL_STATE="/data/local/LSADeploy-state"
ROOTFS_POLICY="$ROOT_DST/Services/ModChroot/state/rootfs.conf"
# A minbase rootfs grows substantially once desktop packages, package caches,
# and normal working headroom are present.  The hard floor prevents a known
# failed bootstrap; the recommendation is reported without rejecting a user
# who deliberately accepts a smaller but viable installation.
ROOTFS_MIN_FREE_KIB="${LSA_ROOTFS_MIN_FREE_KIB:-2097152}"
ROOTFS_RECOMMENDED_FREE_KIB="${LSA_ROOTFS_RECOMMENDED_FREE_KIB:-4194304}"
ROOTFS_FREE_KIB="unknown"
ROOTFS_STORAGE_REPORT=""
ARCH_HELPER="$SELF_DIR/bootstrap/architecture-normalize.sh"
PAYLOAD_MANIFEST="$SELF_DIR/manifest/PAYLOAD-SHA256SUMS"
APPS_MANIFEST="$SELF_DIR/manifest/APPS.tsv"
STAMP="$(date +%Y%m%d-%H%M%S)"
DEPLOY_CONSOLE_PACKAGE="com.phsphorus.lsa.x11"
DEPLOY_CONSOLE_ACTION="$DEPLOY_CONSOLE_PACKAGE.LSA_DEPLOY_EVENT"
DEPLOY_CONSOLE_LOG="$PREINSTALL_STATE/deployment-console-$STAMP.tsv"

deploy_console_emit() {
    lsa_console_level="$1"
    lsa_console_phase="$2"
    shift 2
    lsa_console_message="$(printf '%s' "$*" | tr '\r\n\t' '   ' | cut -c1-900)"
    # Deployment events are user-facing diagnostics, never a channel for
    # credentials.  The normal deployer intentionally never logs a password,
    # but keep obvious assignment-shaped secrets out if a future caller does.
    case "$lsa_console_message" in
        *password=*|*password:*|*PASSWORD=*|*PASSWORD:*|*secret=*|*secret:*|*token=*|*token:*)
            lsa_console_message='sensitive deployment detail withheld'
            ;;
    esac
    lsa_console_time="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    mkdir -p "$PREINSTALL_STATE" 2>/dev/null || true
    printf '%s\t%s\t%s\t%s\n' "$lsa_console_time" "$lsa_console_level" "$lsa_console_phase" "$lsa_console_message" >> "$DEPLOY_CONSOLE_LOG" 2>/dev/null || true
    /system/bin/pm path "$DEPLOY_CONSOLE_PACKAGE" >/dev/null 2>&1 || return 0
    /system/bin/am broadcast --user 0 -a "$DEPLOY_CONSOLE_ACTION" -p "$DEPLOY_CONSOLE_PACKAGE" \
        --es timestamp "$lsa_console_time" --es level "$lsa_console_level" \
        --es phase "$lsa_console_phase" --es message "$lsa_console_message" >/dev/null 2>&1 || true
}

deploy_console_replay() {
    lsa_console_tab="$(printf '\t')"
    [ -r "$DEPLOY_CONSOLE_LOG" ] || return 0
    while IFS="$lsa_console_tab" read -r lsa_console_time lsa_console_level lsa_console_phase lsa_console_message; do
        [ -n "${lsa_console_message:-}" ] || continue
        /system/bin/am broadcast --user 0 -a "$DEPLOY_CONSOLE_ACTION" -p "$DEPLOY_CONSOLE_PACKAGE" \
            --es timestamp "$lsa_console_time" --es level "$lsa_console_level" \
            --es phase "$lsa_console_phase" --es message "$lsa_console_message" >/dev/null 2>&1 || true
    done < "$DEPLOY_CONSOLE_LOG"
}

deploy_console_open() {
    /system/bin/pm path "$DEPLOY_CONSOLE_PACKAGE" >/dev/null 2>&1 || return 0
    deploy_console_replay
    # LSA-X11 deliberately retains Termux:X11's Java namespace while using a
    # separate Android package ID, so this must be a fully-qualified class.
    /system/bin/am start --user 0 -n "$DEPLOY_CONSOLE_PACKAGE/com.termux.x11.DeployConsoleActivity" >/dev/null 2>&1 || true
}

note() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; deploy_console_emit INFO deploy "$*"; }
warn() { printf '%s WARNING: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; deploy_console_emit WARNING deploy "$*"; }
die() { printf '%s ERROR: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; deploy_console_emit FATAL deploy "$*"; exit 1; }

[ "$(id -u)" = 0 ] || die "deploy.sh must be run from an Android root shell."
[ -n "$ANDROID_SU_BIN" ] && [ -x "$ANDROID_SU_BIN" ] || die "cannot locate the Android root su launcher before the Termux PATH override"
[ -r "$ARCH_HELPER" ] || die "release bootstrap architecture helper is missing."
# shellcheck source=/dev/null
. "$ARCH_HELPER"

find_tool() {
    for lsa_tool_candidate in "$@"; do
        [ -n "$lsa_tool_candidate" ] || continue
        if [ -x "$lsa_tool_candidate" ]; then
            printf '%s\n' "$lsa_tool_candidate"
            return 0
        fi
    done
    return 1
}

shell_quote() {
    # Return one POSIX-shell-safe argument for the command interpreted by su.
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

rootfs_path_allowed() {
    lsa_rootfs_candidate="$1"
    case "$lsa_rootfs_candidate" in
        /*) ;;
        *) return 1 ;;
    esac
    # The policy file is read by Android-root shell code at future starts.
    # Keep it to ordinary absolute filesystem paths rather than serialising
    # arbitrary shell syntax into persistent root-owned state.
    case "$lsa_rootfs_candidate" in
        *[!A-Za-z0-9._/@:+-]*) return 1 ;;
    esac
    return 0
}

load_persisted_rootfs_policy() {
    lsa_saved_rootfs=''
    [ -z "${LSA_ROOTFS:-}" ] || return 0
    [ -r "$ROOTFS_POLICY" ] || return 0
    lsa_saved_rootfs="$(awk -F= '$1 == "rootfs_path" { print $2; exit }' "$ROOTFS_POLICY" 2>/dev/null || true)"
    if rootfs_path_allowed "$lsa_saved_rootfs"; then
        ROOTFS="$lsa_saved_rootfs"
    else
        warn "ignoring invalid persisted rootfs storage policy: $ROOTFS_POLICY"
    fi
}

rootfs_free_kib() {
    lsa_storage_target="$1"
    lsa_storage_parent="$(dirname "$lsa_storage_target")"
    lsa_storage_df="$(df -kP "$lsa_storage_parent" 2>/dev/null || true)"
    lsa_storage_header="$(printf '%s\n' "$lsa_storage_df" | sed -n '1p')"
    lsa_storage_free="$(printf '%s\n' "$lsa_storage_df" | awk 'NR == 2 { print $4; exit }')"
    case "$lsa_storage_free" in
        ''|*[!0-9]*) return 1 ;;
    esac
    # Android toybox commonly reports 512-blocks even when invoked with -k.
    # Normalize the result before comparing it with the KiB thresholds above.
    case "$lsa_storage_header" in
        *512-blocks*) lsa_storage_free=$((lsa_storage_free / 2)) ;;
    esac
    printf '%s\n' "$lsa_storage_free"
}

rootfs_storage_probe() {
    lsa_storage_target="$1"
    lsa_storage_parent="$(dirname "$lsa_storage_target")"
    ROOTFS_STORAGE_PROBE_REASON=''
    rootfs_path_allowed "$lsa_storage_target" || {
        ROOTFS_STORAGE_PROBE_REASON='path is not a permitted absolute rootfs path'
        return 1
    }
    [ -d "$lsa_storage_parent" ] || {
        ROOTFS_STORAGE_PROBE_REASON='parent directory is absent'
        return 1
    }
    lsa_storage_probe="$lsa_storage_parent/.lsa-rootfs-probe-$STAMP-$$"
    ( umask 077; mkdir "$lsa_storage_probe" ) 2>/dev/null || {
        ROOTFS_STORAGE_PROBE_REASON='cannot create a private probe directory'
        return 1
    }
    if ! printf '#!/system/bin/sh\nexit 0\n' > "$lsa_storage_probe/exec" 2>/dev/null ||
       ! chmod 700 "$lsa_storage_probe/exec" 2>/dev/null ||
       ! chown 0:0 "$lsa_storage_probe" "$lsa_storage_probe/exec" 2>/dev/null ||
       ! ln -s exec "$lsa_storage_probe/link" 2>/dev/null ||
       ! [ -L "$lsa_storage_probe/link" ] ||
       ! "$lsa_storage_probe/exec" >/dev/null 2>&1 ||
       ! "$lsa_storage_probe/link" >/dev/null 2>&1
    then
        ROOTFS_STORAGE_PROBE_REASON='requires writable POSIX ownership, symlink, and executable storage'
        rm -f "$lsa_storage_probe/link" "$lsa_storage_probe/exec" 2>/dev/null || true
        rmdir "$lsa_storage_probe" 2>/dev/null || true
        return 1
    fi
    rm -f "$lsa_storage_probe/link" "$lsa_storage_probe/exec" 2>/dev/null || true
    rmdir "$lsa_storage_probe" 2>/dev/null || true
    ROOTFS_STORAGE_PROBE_REASON='POSIX ownership, symlink, and executable probe passed'
    return 0
}

rootfs_storage_row() {
    lsa_storage_label="$1"
    lsa_storage_target="$2"
    if lsa_storage_free="$(rootfs_free_kib "$lsa_storage_target")"; then :; else lsa_storage_free=unknown; fi
    if rootfs_storage_probe "$lsa_storage_target"; then
        lsa_storage_status=POSIX_EXECUTABLE
    else
        lsa_storage_status="INCOMPATIBLE: $ROOTFS_STORAGE_PROBE_REASON"
    fi
    printf '%s\t%s\t%s\t%s\n' "$lsa_storage_label" "$lsa_storage_target" "$lsa_storage_free" "$lsa_storage_status"
}

write_rootfs_storage_inventory() {
    mkdir -p "$PREINSTALL_STATE"
    chmod 700 "$PREINSTALL_STATE" 2>/dev/null || true
    ROOTFS_STORAGE_REPORT="$PREINSTALL_STATE/storage-$STAMP.tsv"
    {
        printf 'label\trootfs_target\tfree_kib\tcompatibility\n'
        rootfs_storage_row selected "$ROOTFS"
        for lsa_storage_volume in /mnt/media_rw/*; do
            [ -d "$lsa_storage_volume" ] || continue
            [ "$lsa_storage_volume/LSA-rootfs" = "$ROOTFS" ] && continue
            rootfs_storage_row removable-sd "$lsa_storage_volume/LSA-rootfs"
        done
        for lsa_storage_volume in /mnt/expand/*; do
            [ -d "$lsa_storage_volume" ] || continue
            [ "$lsa_storage_volume/LSA-rootfs" = "$ROOTFS" ] && continue
            rootfs_storage_row adopted-storage "$lsa_storage_volume/LSA-rootfs"
        done
    } > "$ROOTFS_STORAGE_REPORT"
    chmod 600 "$ROOTFS_STORAGE_REPORT" 2>/dev/null || true
}

select_rootfs_storage() {
    [ "$MODE" = framework-only ] && return 0
    load_persisted_rootfs_policy
    rootfs_path_allowed "$ROOTFS" || die "LSA_ROOTFS must be a safe absolute path; got: $ROOTFS"
    write_rootfs_storage_inventory
    ROOTFS_FREE_KIB="$(awk -F '\t' 'NR == 2 { print $3; exit }' "$ROOTFS_STORAGE_REPORT")"
    ROOTFS_STORAGE_STATUS="$(awk -F '\t' 'NR == 2 { print $4; exit }' "$ROOTFS_STORAGE_REPORT")"
    note "stage 0: rootfs storage inventory (hard minimum ${ROOTFS_MIN_FREE_KIB} KiB; recommended ${ROOTFS_RECOMMENDED_FREE_KIB} KiB)"
    cat "$ROOTFS_STORAGE_REPORT"
    case "$ROOTFS_STORAGE_STATUS" in
        POSIX_EXECUTABLE) ;;
        *) die "selected rootfs target is incompatible: $ROOTFS_STORAGE_STATUS; use a POSIX executable filesystem or free /data storage" ;;
    esac
    case "$ROOTFS_FREE_KIB" in
        ''|*[!0-9]*) die "cannot determine free space for rootfs target: $ROOTFS" ;;
    esac
    if [ "$ROOTFS_FREE_KIB" -lt "$ROOTFS_MIN_FREE_KIB" ]; then
        warn "selected rootfs target has ${ROOTFS_FREE_KIB} KiB free; need at least ${ROOTFS_MIN_FREE_KIB} KiB"
        if [ -t 0 ]; then
            printf '%s\n' 'Enter a compatible rootfs target shown above, or press Enter to stop and free storage:'
            IFS= read -r lsa_storage_choice || lsa_storage_choice=''
            if [ -n "$lsa_storage_choice" ]; then
                ROOTFS="$lsa_storage_choice"
                rootfs_path_allowed "$ROOTFS" || die "selected rootfs target is not a permitted absolute path"
                write_rootfs_storage_inventory
                ROOTFS_FREE_KIB="$(awk -F '\t' 'NR == 2 { print $3; exit }' "$ROOTFS_STORAGE_REPORT")"
                ROOTFS_STORAGE_STATUS="$(awk -F '\t' 'NR == 2 { print $4; exit }' "$ROOTFS_STORAGE_REPORT")"
                note "stage 0: updated rootfs storage inventory"
                cat "$ROOTFS_STORAGE_REPORT"
                case "$ROOTFS_STORAGE_STATUS" in
                    POSIX_EXECUTABLE) ;;
                    *) die "selected rootfs target is incompatible: $ROOTFS_STORAGE_STATUS" ;;
                esac
            fi
        fi
        case "$ROOTFS_FREE_KIB" in
            ''|*[!0-9]*) die "cannot determine free space for selected rootfs target: $ROOTFS" ;;
        esac
        [ "${ROOTFS_FREE_KIB:-0}" -ge "$ROOTFS_MIN_FREE_KIB" ] || die "free storage or select a compatible SD/adopted target with LSA_ROOTFS=/path"
    fi
    if [ "$ROOTFS_FREE_KIB" -lt "$ROOTFS_RECOMMENDED_FREE_KIB" ]; then
        warn "rootfs target has ${ROOTFS_FREE_KIB} KiB free, below the ${ROOTFS_RECOMMENDED_FREE_KIB} KiB recommendation; bootstrap can proceed but package installs may exhaust storage"
    fi
}

persist_rootfs_policy() {
    lsa_rootfs_state_dir="$ROOT_DST/Services/ModChroot/state"
    rootfs_path_allowed "$ROOTFS" || die "refusing to persist an unsafe rootfs path"
    mkdir -p "$lsa_rootfs_state_dir"
    {
        printf '%s\n' '# Generated by LSADeploy. Override once with LSA_ROOTFS=/absolute/path.'
        printf 'rootfs_path=%s\n' "$ROOTFS"
    } > "$ROOTFS_POLICY"
    chown 0:0 "$ROOTFS_POLICY"
    chmod 700 "$lsa_rootfs_state_dir"
    chmod 600 "$ROOTFS_POLICY"
    note "rootfs storage policy: $ROOTFS"
}

prompt_desktop_credentials() {
    lsa_prompt_username="${LSA_DESKTOP_USER:-user}"
    lsa_prompt_password='user'
    lsa_prompt_value=''

    printf 'Linux desktop username [%s]: ' "$lsa_prompt_username"
    IFS= read -r lsa_prompt_value || lsa_prompt_value=''
    DEPLOY_DESKTOP_USER="${lsa_prompt_value:-$lsa_prompt_username}"

    lsa_prompt_value=''
    if [ -t 0 ] && lsa_stty_state="$(stty -g 2>/dev/null)" && [ -n "$lsa_stty_state" ]; then
        printf 'Linux desktop password [%s]: ' "$lsa_prompt_password"
        stty -echo
        trap 'stty "$lsa_stty_state" >/dev/null 2>&1 || true' EXIT HUP INT TERM
        IFS= read -r lsa_prompt_value || lsa_prompt_value=''
        stty "$lsa_stty_state" >/dev/null 2>&1 || true
        trap - EXIT HUP INT TERM
        printf '\n'
    else
        printf 'Linux desktop password [%s]: ' "$lsa_prompt_password"
        IFS= read -r lsa_prompt_value || lsa_prompt_value=''
    fi
    DEPLOY_DESKTOP_PASSWORD="${lsa_prompt_value:-$lsa_prompt_password}"
}

run_as_termux() {
    lsa_termux_command="$1"
    lsa_termux_timeout="${LSA_TERMUX_COMMAND_TIMEOUT:-180}"
    case "$lsa_termux_timeout" in
        ''|*[!0-9]*) lsa_termux_timeout=180 ;;
    esac
    [ "$lsa_termux_timeout" -ge 15 ] || lsa_termux_timeout=15
    # A Termux package command can wait forever in an Android su handoff even
    # after its visible apt child has gone away. Put the timeout *inside* the
    # switched Termux-user shell: Android root cannot reliably execute files
    # in private app data on an Enforcing device.
    if [ -x "$TERMUX_PREFIX/bin/timeout" ]; then
        lsa_termux_command="$TERMUX_PREFIX/bin/timeout -k 10s ${lsa_termux_timeout}s /system/bin/sh -c $(shell_quote "$lsa_termux_command")"
    fi
    lsa_termux_quoted="$(shell_quote "$lsa_termux_command")"
    # Magisk's plain `su <app-uid>` drops Android's supplementary app groups.
    # In particular, losing AID_INET makes the apparent Termux user unable to
    # create DNS/TCP sockets on SELinux Enforcing devices.  Reapply the groups
    # observed from a real live Termux process before executing package or
    # NonRootStart work.
    set -- "$ANDROID_SU_BIN" -g "$TERMUX_GID"
    for lsa_termux_group in $TERMUX_GROUPS; do
        [ "$lsa_termux_group" = "$TERMUX_GID" ] && continue
        set -- "$@" -G "$lsa_termux_group"
    done
    "$@" "$TERMUX_UID" -c "export HOME=$(shell_quote "$TERMUX_HOME") PREFIX=$(shell_quote "$TERMUX_PREFIX") PATH=$(shell_quote "$TERMUX_PREFIX/bin:/system/bin:/system/xbin"); exec /system/bin/sh -c $lsa_termux_quoted"
}

repair_termux_private_labels() {
    # A rooted deployer may switch to the Termux UID while retaining Magisk's
    # SELinux context.  Files then receive the bare app_data_file label rather
    # than the actual app's MCS categories and become unexecutable when a real
    # Termux process later tries to use them on an Enforcing device.  Derive
    # the label from Termux's existing Bash instead of hardcoding categories;
    # Android assigns those categories per installed application/user.
    [ -x /system/bin/chcon ] || {
        warn "Android chcon is unavailable; cannot verify Termux private-file labels"
        return 0
    }
    lsa_termux_label_line="$(/system/bin/ls -Zd "$TERMUX_PREFIX/bin/bash" 2>/dev/null || true)"
    set -- $lsa_termux_label_line
    lsa_termux_context="${1:-}"
    case "$lsa_termux_context" in
        u:object_r:*:s0:*) ;;
        *)
            warn "cannot derive a category-qualified Termux SELinux label from Bash; leaving private files unchanged"
            return 0
            ;;
    esac
    set -- "$TERMUX_PREFIX"
    [ -d "$NONROOT_DST" ] && set -- "$@" "$NONROOT_DST"
    note "stage 2: aligning Termux private-file labels with the live Termux app context"
    if ! /system/bin/chcon -R "$lsa_termux_context" "$@"; then
        warn "could not fully align Termux private-file labels; Android API providers may be unavailable on Enforcing devices"
    fi
}

detect_live_termux_groups() {
    lsa_termux_status=''
    lsa_termux_groups=''
    for lsa_termux_status in /proc/[0-9]*/status; do
        [ -r "$lsa_termux_status" ] || continue
        lsa_termux_status_uid=''
        lsa_termux_groups=''
        while IFS= read -r lsa_termux_status_line; do
            case "$lsa_termux_status_line" in
                Uid:*)
                    set -- $lsa_termux_status_line
                    lsa_termux_status_uid="${2:-}"
                    ;;
                Groups:*)
                    [ "$lsa_termux_status_uid" = "$TERMUX_UID" ] || break
                    set -- $lsa_termux_status_line
                    shift
                    lsa_termux_groups="$*"
                    break
                    ;;
            esac
        done < "$lsa_termux_status"
        case "$lsa_termux_groups" in
            ''|*[!0-9\ ]*) continue ;;
        esac
        printf '%s\n' "$lsa_termux_groups"
        return 0
    done
    return 1
}

sha256_file() {
    "$SHA256_BIN" "$1" | awk '{print $1}'
}

write_preflight() {
    mkdir -p "$PREINSTALL_STATE"
    chmod 700 "$PREINSTALL_STATE" 2>/dev/null || true
    {
        printf 'field\tvalue\n'
        printf 'release_version\t%s\n' "$(tr -d '\r\n' < "$SELF_DIR/VERSION" 2>/dev/null || printf unknown)"
        printf 'root_uid\t%s\n' "$(id -u)"
        printf 'android_version\t%s\n' "$(getprop ro.build.version.release 2>/dev/null || printf unknown)"
        printf 'android_sdk\t%s\n' "$(getprop ro.build.version.sdk 2>/dev/null || printf unknown)"
        printf 'android_abi_raw\t%s\n' "${ANDROID_ABI_RAW:-unknown}"
        printf 'android_abi\t%s\n' "${ANDROID_ABI:-unknown}"
        printf 'kernel_arch_raw\t%s\n' "${KERNEL_ARCH_RAW:-unknown}"
        printf 'kernel_arch\t%s\n' "${KERNEL_ARCH:-unknown}"
        printf 'termux_package\t%s\n' "$TERMUX_PACKAGE"
        printf 'termux_uid_gid\t%s:%s\n' "${TERMUX_UID:-unknown}" "${TERMUX_GID:-unknown}"
        printf 'termux_groups\t%s\n' "${TERMUX_GROUPS:-unknown}"
        printf 'termux_prefix\t%s\n' "$TERMUX_PREFIX"
        printf 'termux_home\t%s\n' "$TERMUX_HOME"
        printf 'termux_arch_raw\t%s\n' "${TERMUX_ARCH_RAW:-unknown}"
        printf 'termux_arch\t%s\n' "${TERMUX_ARCH:-unknown}"
        printf 'debian_arch\t%s\n' "${DEBIAN_ARCH:-unknown}"
        printf 'rootfs\t%s\n' "$ROOTFS"
        printf 'rootfs_state\t%s\n' "$(rootfs_state)"
        printf 'rootfs_free_kib\t%s\n' "${ROOTFS_FREE_KIB:-unknown}"
        printf 'rootfs_hard_min_kib\t%s\n' "$ROOTFS_MIN_FREE_KIB"
        printf 'rootfs_recommended_kib\t%s\n' "$ROOTFS_RECOMMENDED_FREE_KIB"
        printf 'rootfs_storage_report\t%s\n' "${ROOTFS_STORAGE_REPORT:-unknown}"
        printf 'rootstart_present\t%s\n' "$(test -e "$ROOT_DST" && printf yes || printf no)"
        printf 'nonrootstart_present\t%s\n' "$(test -e "$NONROOT_DST" && printf yes || printf no)"
        printf 'active_session\t%s\n' "$(active_session && printf yes || printf no)"
        df -k /data 2>/dev/null | awk 'NR == 2 { printf "free_data_kib\\t%s\\n", $4 }'
    } > "$PREINSTALL_STATE/preflight-$STAMP.tsv"
    note "stage 0 preflight: $PREINSTALL_STATE/preflight-$STAMP.tsv"
}

rootfs_required_tool_ready() {
    # A zero-byte or newline-only file can look executable and may even be
    # accepted as an empty shell script by an exec fallback.  Verify the
    # installed package checksum before exercising the tool directly.
    lsa_rootfs_tool="$1"
    lsa_rootfs_package="$2"
    lsa_rootfs_probe_arg="$3"
    lsa_rootfs_info="$ROOTFS/var/lib/dpkg/info/$lsa_rootfs_package.md5sums"
    lsa_rootfs_relative="${lsa_rootfs_tool#/}"

    [ -x "$ROOTFS$lsa_rootfs_tool" ] || return 1
    [ -r "$lsa_rootfs_info" ] || return 1
    lsa_rootfs_expected="$($TERMUX_PREFIX/bin/awk -v path="$lsa_rootfs_relative" '$2 == path { print $1; exit }' "$lsa_rootfs_info" 2>/dev/null)"
    [ -n "$lsa_rootfs_expected" ] || return 1
    lsa_rootfs_actual="$($TERMUX_PREFIX/bin/md5sum "$ROOTFS$lsa_rootfs_tool" 2>/dev/null | $TERMUX_PREFIX/bin/awk '{ print $1; exit }')"
    [ "$lsa_rootfs_actual" = "$lsa_rootfs_expected" ] || return 1

    lsa_rootfs_output="$(chroot "$ROOTFS" "$lsa_rootfs_tool" "$lsa_rootfs_probe_arg" 2>&1)" || return 1
    [ -n "$lsa_rootfs_output" ] || return 1
}

rootfs_account_provisioning_ready() {
    # A shell and a readable dpkg status file only prove that a directory
    # looks like a Debian rootfs.  A usable LSA rootfs must also retain the
    # verified account-management tools required by the desktop provisioner.
    [ -x "$ROOTFS/bin/sh" ] || return 1
    [ -r "$ROOTFS/var/lib/dpkg/status" ] || return 1
    [ -r "$ROOTFS/etc/passwd" ] || return 1
    rootfs_required_tool_ready /usr/bin/dpkg-query dpkg --version || return 1
    rootfs_required_tool_ready /usr/sbin/groupadd passwd --help || return 1
    rootfs_required_tool_ready /usr/sbin/useradd passwd --help || return 1
    rootfs_required_tool_ready /usr/sbin/chpasswd passwd --help || return 1
}

rootfs_state() {
    if rootfs_account_provisioning_ready; then
        printf COMPLETE
        return 0
    fi
    [ -d "$ROOTFS" ] || { printf NOT_PRESENT; return 0; }
    [ -d "$ROOTFS/debootstrap" ] && { printf BOOTSTRAPPING; return 0; }
    [ "$(find "$ROOTFS" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')" = 0 ] && {
        printf NOT_PRESENT
        return 0
    }
    printf FAILED
}

rootfs_session_active() {
    awk -v rootfs="$ROOTFS" '$2 == rootfs || index($2, rootfs "/") == 1 { found = 1 } END { exit found ? 0 : 1 }' /proc/mounts 2>/dev/null && return 0
    if [ -r "$ROOT_DST/Services/ModChroot/runtime/chroot.pid" ]; then
        lsa_existing_pid="$(tr -dc '0-9' < "$ROOT_DST/Services/ModChroot/runtime/chroot.pid")"
        [ -n "$lsa_existing_pid" ] && kill -0 "$lsa_existing_pid" 2>/dev/null && return 0
    fi
    return 1
}

nonroot_supervisor_active() {
    if [ -r "$NONROOT_DST/Services/.supervisor/switch-watcher.pid" ]; then
        lsa_existing_pid="$(tr -dc '0-9' < "$NONROOT_DST/Services/.supervisor/switch-watcher.pid")"
        [ -n "$lsa_existing_pid" ] && kill -0 "$lsa_existing_pid" 2>/dev/null && return 0
    fi
    if [ -r "$NONROOT_DST/Services/.supervisor/nrs.pid" ]; then
        lsa_existing_pid="$(tr -dc '0-9' < "$NONROOT_DST/Services/.supervisor/nrs.pid")"
        [ -n "$lsa_existing_pid" ] && kill -0 "$lsa_existing_pid" 2>/dev/null && return 0
    fi
    return 1
}

active_session() {
    rootfs_session_active || nonroot_supervisor_active
}

stop_nonroot_for_deployment() {
    nonroot_supervisor_active || return 0
    note "stopping the existing NonRootStart supervisor before payload replacement"
    run_as_termux "rm -f '$NONROOT_DST/Services/SWITCH'" || return 1
    lsa_stop_deadline=$(( $(date +%s) + 30 ))
    while [ "$(date +%s)" -lt "$lsa_stop_deadline" ]; do
        nonroot_supervisor_active || return 0
        sleep 1
    done
    warn "NonRootStart did not stop after its switch was removed"
    return 1
}

detect_target() {
    /system/bin/pm path "$TERMUX_PACKAGE" >/dev/null 2>&1 || die "supported Termux package $TERMUX_PACKAGE is not installed."
    [ -d "$TERMUX_HOME" ] || die "Termux home is missing: $TERMUX_HOME"
    [ -d "$TERMUX_PREFIX" ] || die "Termux prefix is missing: $TERMUX_PREFIX"
    TERMUX_UID="$(stat -c %u "$TERMUX_HOME" 2>/dev/null || toybox stat -c %u "$TERMUX_HOME")"
    TERMUX_GID="$(stat -c %g "$TERMUX_HOME" 2>/dev/null || toybox stat -c %g "$TERMUX_HOME")"
    case "$TERMUX_UID:$TERMUX_GID" in *[!0-9:]*|:) die "unable to resolve numeric Termux UID:GID" ;; esac
    TERMUX_GROUPS="$(detect_live_termux_groups || true)"
    [ -n "$TERMUX_GROUPS" ] || die "cannot discover supplementary groups from a live Termux process; run deployment from Termux or its SSH server"
    case " $TERMUX_GROUPS " in
        *" $TERMUX_GID "*) ;;
        *) TERMUX_GROUPS="$TERMUX_GID $TERMUX_GROUPS" ;;
    esac
    if ! "$ANDROID_SU_BIN" --help 2>&1 | grep -q -- '--supp-group'; then
        die "Android root su does not support supplementary-group handoff required for Termux networking"
    fi

    ANDROID_ABI_RAW="$(getprop ro.product.cpu.abi 2>/dev/null || printf unknown)"
    ANDROID_ABILIST_RAW="$(getprop ro.product.cpu.abilist 2>/dev/null || printf unknown)"
    KERNEL_ARCH_RAW="$(uname -m 2>/dev/null || printf unknown)"
    ANDROID_ABI="$(lsa_architecture_normalize_android_abis "$ANDROID_ABI_RAW" "$ANDROID_ABILIST_RAW")"
    KERNEL_ARCH="$(lsa_architecture_normalize "$KERNEL_ARCH_RAW")"
    TERMUX_ARCH_RAW="$("$TERMUX_PREFIX/bin/dpkg" --print-architecture 2>/dev/null || printf unknown)"
    TERMUX_ARCH="$(lsa_architecture_normalize "$TERMUX_ARCH_RAW")"
    DEBIAN_ARCH="$(lsa_architecture_debian_arch "$TERMUX_ARCH")"
    TAR_BIN="$(find_tool "$TERMUX_PREFIX/bin/tar" /system/bin/tar "$(command -v tar 2>/dev/null || true)")" || die "no usable tar command found"
    SHA256_BIN="$(find_tool "$TERMUX_PREFIX/bin/sha256sum" /system/bin/sha256sum "$(command -v sha256sum 2>/dev/null || true)")" || die "no usable sha256sum command found"
}

verify_release() {
    [ -f "$SELF_DIR/VERSION" ] || die "release VERSION is missing"
    [ -f "$PAYLOAD_MANIFEST" ] || die "release checksum manifest is missing"
    [ -f "$APPS_MANIFEST" ] || die "release app manifest is missing"
    while IFS=' ' read -r lsa_expected lsa_relative; do
        # Build hosts may have produced CRLF manifests.  Package paths and
        # hashes are logical release data, not host-text-format data.
        lsa_expected="$(printf '%s' "$lsa_expected" | tr -d '\r')"
        lsa_relative="$(printf '%s' "$lsa_relative" | tr -d '\r')"
        [ -n "$lsa_expected" ] || continue
        lsa_path="$SELF_DIR/$lsa_relative"
        [ -f "$lsa_path" ] || die "checksum member missing: $lsa_relative"
        lsa_actual="$(sha256_file "$lsa_path")"
        [ "$lsa_actual" = "$lsa_expected" ] || die "checksum mismatch: $lsa_relative"
    done < "$PAYLOAD_MANIFEST"
    note "release checksum validation passed"
}

backup_existing_payload() {
    rootfs_session_active && die "an active rootfs LSA session exists; stop it before deployment"
    stop_nonroot_for_deployment || die "unable to stop NonRootStart before payload replacement"
    active_session && die "an active LSA session exists; stop it before deployment"
    DEPLOY_BACKUP="$BACKUP_ROOT/$STAMP"
    mkdir -p "$DEPLOY_BACKUP"
    chmod 700 "$BACKUP_ROOT" "$DEPLOY_BACKUP" 2>/dev/null || true
    PRESERVED_LEDGER="$DEPLOY_BACKUP/backend-rejections.tsv"
    PRESERVED_DESKTOP_USER="$DEPLOY_BACKUP/desktop-user.conf"
    if [ -r "$ROOT_DST/Services/ModChroot/state/backend-rejections.tsv" ]; then
        cp "$ROOT_DST/Services/ModChroot/state/backend-rejections.tsv" "$PRESERVED_LEDGER"
        chmod 600 "$PRESERVED_LEDGER"
    fi
    if [ -r "$ROOT_DST/Services/ModChroot/state/desktop-user.conf" ]; then
        cp "$ROOT_DST/Services/ModChroot/state/desktop-user.conf" "$PRESERVED_DESKTOP_USER"
        chmod 600 "$PRESERVED_DESKTOP_USER"
    fi
    if [ -e "$ROOT_DST" ]; then
        note "preserving RootStart at $DEPLOY_BACKUP/RootStart"
        mv "$ROOT_DST" "$DEPLOY_BACKUP/RootStart" || die "unable to preserve existing RootStart"
    fi
    if [ -e "$NONROOT_DST" ]; then
        NONROOT_BACKUP="$TERMUX_HOME/.lsa-deploy-backups/$STAMP"
        mkdir -p "$NONROOT_BACKUP"
        chown "$TERMUX_UID:$TERMUX_GID" "$TERMUX_HOME/.lsa-deploy-backups" "$NONROOT_BACKUP" 2>/dev/null || true
        note "preserving NonRootStart at $NONROOT_BACKUP/NonRootStart"
        mv "$NONROOT_DST" "$NONROOT_BACKUP/NonRootStart" || die "unable to preserve existing NonRootStart"
    fi
}

install_payload() {
    backup_existing_payload
    note "stage 1: extracting framework and owned payload trees"
    "$TAR_BIN" -xf "$SELF_DIR/payload/RootStart.tar" -C /data/local || die "RootStart extraction failed"
    "$TAR_BIN" -xf "$SELF_DIR/payload/NonRootStart.tar" -C "$TERMUX_HOME" || die "NonRootStart extraction failed"
    [ -x "$ROOT_DST/Services/ModChroot/LSA/Framework/lsectl" ] || die "framework extraction verification failed"
    [ -x "$NONROOT_DST/NRS.sh" ] || die "NonRootStart extraction verification failed"
    chown -R 0:0 "$ROOT_DST"
    chown -R "$TERMUX_UID:$TERMUX_GID" "$NONROOT_DST"
    chmod 755 "$ROOT_DST/RST.sh" "$ROOT_DST/Services/ModChroot/ModChroot.sh" "$ROOT_DST/Services/ModChroot/LSA/Framework/lsectl" "$NONROOT_DST/NRS.sh"
    DEPLOY_RUNTIME="$ROOT_DST/tmp/deployments/$STAMP"
    mkdir -p "$DEPLOY_RUNTIME"
    chmod 700 "$ROOT_DST/tmp" "$ROOT_DST/tmp/deployments" "$DEPLOY_RUNTIME" 2>/dev/null || true
    cp "$PREINSTALL_STATE/preflight-$STAMP.tsv" "$DEPLOY_RUNTIME/preflight.tsv" 2>/dev/null || true
}

bootstrap_termux() {
    note "stage 2: installing generic Termux prerequisites as UID $TERMUX_UID"
    [ -x "$TERMUX_PREFIX/bin/pkg" ] || die "Termux package manager is missing from $TERMUX_PREFIX/bin"
    # `-y` alone does not answer dpkg conffile prompts.  A deployment may run
    # without a terminal, so preserve local Termux configuration files and
    # select dpkg defaults explicitly instead of leaving the package database
    # half-configured after EOF on stdin.
    # Do not ask apt to replace a working Bash merely because another tool is
    # needed.  On a live SSH-backed Termux session that can replace the shell
    # used by sshd's login wrapper underneath the connection.  Missing tools
    # are installed; working prerequisites are left in place.
    lsa_required_termux_packages=''
    [ -x "$TERMUX_PREFIX/bin/bash" ] || lsa_required_termux_packages='bash'
    [ -x "$TERMUX_PREFIX/bin/python" ] || lsa_required_termux_packages="$lsa_required_termux_packages python"
    if { [ "$MODE" = full ] || [ "$MODE" = resume-rootfs ]; } && [ "$(rootfs_state)" != COMPLETE ] && [ ! -x "$TERMUX_PREFIX/bin/debootstrap" ]; then
        lsa_required_termux_packages="$lsa_required_termux_packages debootstrap"
    fi
    if [ -n "$lsa_required_termux_packages" ]; then
        if ! run_as_termux "env DEBIAN_FRONTEND=noninteractive pkg install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold $lsa_required_termux_packages"; then
            warn "required Termux bootstrap packages reported a failure; validating the required tools directly"
        fi
    fi
    [ -x "$TERMUX_PREFIX/bin/bash" ] || die "Termux Bash is required for the framework"
    [ -x "$TERMUX_PREFIX/bin/python" ] || die "Termux Python is required for LSA-owned services"
    if { [ "$MODE" = full ] || [ "$MODE" = resume-rootfs ]; } && [ "$(rootfs_state)" != COMPLETE ]; then
        [ -x "$TERMUX_PREFIX/bin/debootstrap" ] || die "debootstrap is required to create the missing rootfs"
    fi
    # These packages back individually optional providers.  A repository that
    # lacks one must not strand a fresh device before core/rootfs setup; the
    # affected provider reports its ordinary prerequisite diagnostic instead.
    if [ -x "$TERMUX_PREFIX/bin/termux-camera-photo" ] && [ -x "$TERMUX_PREFIX/bin/termux-location" ] && [ -x "$TERMUX_PREFIX/bin/termux-wake-lock" ]; then
        note "Termux API command package is already present"
    elif ! run_as_termux "env DEBIAN_FRONTEND=noninteractive pkg install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold termux-api"; then
        warn "Termux API command package is unavailable; Android API providers will remain unavailable until it can be installed"
    fi
    if [ -x "$TERMUX_PREFIX/bin/iw" ]; then
        note "Termux iw is already present"
    elif ! run_as_termux "env DEBIAN_FRONTEND=noninteractive pkg install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold iw"; then
        warn "Termux iw is unavailable; Wireless nl80211 qualification will remain diagnostic-only"
    fi
    repair_termux_private_labels
}

provision_root_iw() {
    # Android root cannot execute Termux-private binaries under SELinux
    # Enforcing, while the Termux app UID correctly lacks CAP_NET_ADMIN.  Copy
    # only the standard iw executable and the libnl libraries it links against
    # through a UID-owned read pipe into a root-owned LSA directory.  This is a
    # generic package/bootstrap step, not a device or chipset workaround.
    lsa_iw_dst="$ROOT_DST/Tools/iw"
    lsa_iw_lib="$lsa_iw_dst/lib"
    note "stage 2: provisioning root-owned standard iw for Wireless qualification"
    if ! run_as_termux "test -r '$TERMUX_PREFIX/bin/iw' -a -r '$TERMUX_PREFIX/lib/libnl-3.so' -a -r '$TERMUX_PREFIX/lib/libnl-genl-3.so'"; then
        warn "Termux iw/libnl is unavailable; Wireless nl80211 qualification will remain diagnostic-only"
        return 0
    fi
    mkdir -p "$lsa_iw_lib"
    chown 0:0 "$ROOT_DST/Tools" "$lsa_iw_dst" "$lsa_iw_lib"
    chmod 755 "$ROOT_DST/Tools" "$lsa_iw_dst" "$lsa_iw_lib"
    for lsa_iw_member in \
        bin/iw \
        lib/libnl-3.so \
        lib/libnl-genl-3.so
    do
        lsa_iw_source="$TERMUX_PREFIX/$lsa_iw_member"
        case "$lsa_iw_member" in
            bin/iw) lsa_iw_target="$lsa_iw_dst/iw" ;;
            lib/*) lsa_iw_target="$lsa_iw_lib/${lsa_iw_member##*/}" ;;
            *) die "internal invalid iw member" ;;
        esac
        # The source string is constructed only from fixed package members and
        # a validated Termux prefix; shell_quote prevents it changing the
        # command parsed by su.
        run_as_termux "exec /system/bin/cat $(shell_quote "$lsa_iw_source")" > "$lsa_iw_target" || {
            warn "cannot materialise Termux $lsa_iw_member for root-owned iw"
            rm -f "$lsa_iw_target"
            return 0
        }
    done
    chown -R 0:0 "$lsa_iw_dst"
    chmod 755 "$lsa_iw_dst/iw"
    chmod 644 "$lsa_iw_lib/libnl-3.so" "$lsa_iw_lib/libnl-genl-3.so"
    case "$TERMUX_ARCH" in
        arm64|armv7)
            lsa_helper_asset="$SELF_DIR/bootstrap/wireless/lsa-nl80211-$TERMUX_ARCH"
            if [ -r "$lsa_helper_asset" ]; then
                cp "$lsa_helper_asset" "$lsa_iw_dst/lsa-nl80211"
                chown 0:0 "$lsa_iw_dst/lsa-nl80211"
                chmod 700 "$lsa_iw_dst/lsa-nl80211"
            else
                warn "no generic nl80211 frame helper was shipped for $TERMUX_ARCH"
            fi
            ;;
        *)
            warn "generic nl80211 frame helper is not shipped for Termux architecture $TERMUX_ARCH"
            ;;
    esac
    if LD_LIBRARY_PATH="$lsa_iw_lib" "$lsa_iw_dst/iw" dev >/dev/null 2>&1; then
        {
            printf 'termux_arch\t%s\n' "$TERMUX_ARCH"
            printf 'iw_sha256\t%s\n' "$(sha256_file "$lsa_iw_dst/iw")"
            if [ -x "$lsa_iw_dst/lsa-nl80211" ]; then
                printf 'lsa_nl80211_sha256\t%s\n' "$(sha256_file "$lsa_iw_dst/lsa-nl80211")"
            fi
            printf 'source\tTermux package iw with libnl runtime dependencies\n'
        } > "$lsa_iw_dst/metadata.tsv"
        chmod 644 "$lsa_iw_dst/metadata.tsv"
        note "root-owned iw is ready for generic nl80211 operations"
    else
        warn "root-owned iw could not execute; Wireless reports will retain this as a provider diagnostic"
    fi
}

provision_root_mount_namespace_launcher() {
    # This launcher is architecture-specific only because the Android kernel
    # executes it directly.  Its policy is generic: unshare a mount namespace
    # and make the copied tree recursively private before RootStart mounts.
    # That prevents LSA's chroot /dev from propagating back into Android.
    case "$TERMUX_ARCH" in
        arm64|armv7|x86|x86_64) ;;
        *)
            warn "no safe private mount-namespace launcher is shipped for Termux architecture $TERMUX_ARCH"
            return 0
            ;;
    esac
    lsa_mountns_asset="$SELF_DIR/bootstrap/mountns/lsa-mountns-$TERMUX_ARCH"
    lsa_mountns_dir="$ROOT_DST/Tools/mountns"
    lsa_mountns_target="$lsa_mountns_dir/lsa-mountns"
    [ -r "$lsa_mountns_asset" ] || die "release lacks required mount-namespace launcher for $TERMUX_ARCH"
    note "stage 2: provisioning private mount-namespace launcher"
    mkdir -p "$lsa_mountns_dir"
    cp "$lsa_mountns_asset" "$lsa_mountns_target"
    chown 0:0 "$ROOT_DST/Tools" "$lsa_mountns_dir" "$lsa_mountns_target"
    chmod 755 "$ROOT_DST/Tools" "$lsa_mountns_dir"
    chmod 700 "$lsa_mountns_target"
    "$lsa_mountns_target" /system/bin/true >/dev/null 2>&1 || die "private mount-namespace launcher cannot run on this architecture"
    {
        printf 'termux_arch\t%s\n' "$TERMUX_ARCH"
        printf 'lsa_mountns_sha256\t%s\n' "$(sha256_file "$lsa_mountns_target")"
        printf 'source\tLSA generic private mount namespace launcher\n'
    } > "$lsa_mountns_dir/metadata.tsv"
    chmod 600 "$lsa_mountns_dir/metadata.tsv"
    note "private mount-namespace launcher is ready"
}

app_field() {
    awk -F '\t' -v wanted="$1" -v column="$2" 'NR > 1 && $2 == wanted { print $column; exit }' "$APPS_MANIFEST"
}

installed_app_hash() {
    lsa_package_path="$(/system/bin/pm path "$1" 2>/dev/null | sed -n 's/^package://p' | head -n 1)"
    [ -n "$lsa_package_path" ] && [ -r "$lsa_package_path" ] || return 1
    sha256_file "$lsa_package_path"
}

initialize_termux_api() {
    # A newly installed (or force-stopped) Android app can remain in Android's
    # stopped state.  On some vendor builds that suppresses its Termux:API
    # broadcast receiver indefinitely, leaving CLI commands waiting for a
    # reply even though the APK, permissions, and scripts are all present.
    # Starting the app through its launcher clears that state without assuming
    # a version-specific activity class.
    /system/bin/pm path com.termux.api >/dev/null 2>&1 || return 0
    note "stage 3: initializing Termux:API for Android service requests"
    if ! /system/bin/am start --user 0 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.termux.api >/dev/null 2>&1; then
        warn "could not initialize Termux:API; Android API providers will report their own health result"
    fi
}

grant_lsa_android_permissions() {
    # LSA uses Android applications as hardware providers.  Waiting for each
    # provider's first request to surface an Android permission dialog turns a
    # normal deployment into an incomplete, order-dependent setup.  Grant the
    # declared runtime permissions for the three LSA-owned app identities as
    # part of deployment instead.  The package manifest remains Android's
    # authority: this never invents a permission that an installed app did not
    # request.
    [ "${LSA_ANDROID_AUTO_GRANT_PERMISSIONS:-1}" = "1" ] || {
        note "stage 3: Android runtime permission auto-grant disabled by policy"
        return 0
    }

    note "stage 3: granting declared Android permissions to LSA providers"
    for lsa_permission_package in "$TERMUX_PACKAGE" com.termux.api com.phsphorus.lsa.x11; do
        /system/bin/pm path "$lsa_permission_package" >/dev/null 2>&1 || {
            note "Android permission policy: package unavailable, skipping $lsa_permission_package"
            continue
        }

        lsa_permission_requested=0
        lsa_permission_granted=0
        lsa_permission_special=0
        lsa_permission_list="$(
            /system/bin/dumpsys package "$lsa_permission_package" 2>/dev/null |
                awk '
                    /^[[:space:]]*requested permissions:/ { requested=1; next }
                    requested && /^[[:space:]]*(install|implicit|runtime) permissions:/ { exit }
                    requested {
                        sub(/^[[:space:]]+/, "")
                        if ($0 ~ /^android\.permission\.[A-Z0-9_]+$/) print
                    }
                '
        )"

        for lsa_permission in $lsa_permission_list; do
            lsa_permission_requested=$((lsa_permission_requested + 1))
            if /system/bin/pm grant "$lsa_permission_package" "$lsa_permission" >/dev/null 2>&1; then
                lsa_permission_granted=$((lsa_permission_granted + 1))
            fi

            # A few Android permissions are special app-access switches rather
            # than normal runtime grants.  Apply them only when their package
            # declared the corresponding permission, and tolerate Android
            # releases that do not implement a particular AppOps name.
            case "$lsa_permission" in
                android.permission.SYSTEM_ALERT_WINDOW) lsa_permission_op=SYSTEM_ALERT_WINDOW ;;
                android.permission.WRITE_SETTINGS) lsa_permission_op=WRITE_SETTINGS ;;
                android.permission.MANAGE_EXTERNAL_STORAGE) lsa_permission_op=MANAGE_EXTERNAL_STORAGE ;;
                android.permission.PACKAGE_USAGE_STATS) lsa_permission_op=GET_USAGE_STATS ;;
                android.permission.REQUEST_INSTALL_PACKAGES) lsa_permission_op=REQUEST_INSTALL_PACKAGES ;;
                *) lsa_permission_op='' ;;
            esac
            if [ -n "$lsa_permission_op" ]; then
                if /system/bin/cmd appops set "$lsa_permission_package" "$lsa_permission_op" allow >/dev/null 2>&1 ||
                    /system/bin/appops set "$lsa_permission_package" "$lsa_permission_op" allow >/dev/null 2>&1; then
                    lsa_permission_special=$((lsa_permission_special + 1))
                fi
            fi
        done

        # RootStart and Android providers must survive normal screen-off and
        # vendor idle policies.  This is an explicit package allowlist, not a
        # global battery-policy change.  It also avoids a later Android prompt
        # for packages that explicitly request the exemption.
        /system/bin/dumpsys deviceidle whitelist "+$lsa_permission_package" >/dev/null 2>&1 || true
        note "Android permission policy: $lsa_permission_package runtime=$lsa_permission_granted/$lsa_permission_requested special=$lsa_permission_special"
    done
}

install_bundled_apps() {
    note "stage 3: validating exact bundled Android applications"
    # Read the manifest from its own descriptor.  Android commands run inside
    # this loop (pm install, console broadcasts) can consume the shared stdin
    # and silently end the loop before the last bundled application is seen.
    while IFS='	' read -r lsa_file lsa_package lsa_code lsa_name lsa_hash <&3; do
        lsa_file="$(printf '%s' "$lsa_file" | tr -d '\r')"
        lsa_package="$(printf '%s' "$lsa_package" | tr -d '\r')"
        lsa_code="$(printf '%s' "$lsa_code" | tr -d '\r')"
        lsa_name="$(printf '%s' "$lsa_name" | tr -d '\r')"
        lsa_hash="$(printf '%s' "$lsa_hash" | tr -d '\r')"
        [ "$lsa_file" = file ] && continue
        [ -n "$lsa_file" ] || continue
        lsa_apk="$SELF_DIR/apps/$lsa_file"
        [ -f "$lsa_apk" ] || { warn "bundled app missing: $lsa_file"; continue; }
        lsa_installed="$(installed_app_hash "$lsa_package" 2>/dev/null || true)"
        if [ "$lsa_installed" = "$lsa_hash" ]; then
            note "Android app already matches release: $lsa_package ($lsa_name)"
            continue
        fi
        if [ -n "$lsa_installed" ]; then
            warn "Android app differs from release; attempting explicit in-place update: $lsa_package"
        else
            note "installing bundled Android app: $lsa_package ($lsa_name)"
        fi
        if /system/bin/pm install -r "$lsa_apk" </dev/null; then
            lsa_installed="$(installed_app_hash "$lsa_package" 2>/dev/null || true)"
            [ "$lsa_installed" = "$lsa_hash" ] || warn "installed $lsa_package but its package hash does not match the release"
        else
            warn "unable to install $lsa_package; its provider will remain unavailable until the application is installed"
        fi
    done 3< "$APPS_MANIFEST"
    grant_lsa_android_permissions
    initialize_termux_api
}

write_rootfs_state() {
    lsa_state="$1"
    lsa_reason="${2:-}"
    mkdir -p "$ROOT_DST/tmp/rootfs-bootstrap"
    chmod 700 "$ROOT_DST/tmp/rootfs-bootstrap" 2>/dev/null || true
    {
        printf 'state=%s\n' "$lsa_state"
        printf 'time=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'termux_arch=%s\n' "$TERMUX_ARCH"
        printf 'debian_arch=%s\n' "$DEBIAN_ARCH"
        printf 'reason=%s\n' "$lsa_reason"
    } > "$ROOT_DST/tmp/rootfs-bootstrap/state"
    chmod 600 "$ROOT_DST/tmp/rootfs-bootstrap/state"
}

run_rootfs_second_stage() {
    # Termux's debootstrap package is a shell script whose shebang points at
    # the Termux interpreter.  After chroot that absolute Android path no
    # longer exists, even though the script itself was copied correctly.
    # Invoke it through Debian's own shell and replace the inherited Android
    # PATH before the script starts resolving its tools.
    env PATH="$TERMUX_PREFIX/bin:/system/bin:/system/xbin" DEBIAN_FRONTEND=noninteractive \
        chroot "$ROOTFS" /bin/sh -c '
            PATH=/usr/sbin:/usr/bin:/sbin:/bin
            HOME=/root
            export PATH HOME
            exec /bin/sh /debootstrap/debootstrap --second-stage
        '
}

repair_rootfs_absolute_symlinks() {
    # Termux's Proot-backed debootstrap can materialise package hard links as
    # absolute symlinks containing the host rootfs prefix.  For example,
    # /data/local/linux/usr/bin/perl is then meaningless after chroot, where
    # it resolves below /data/local/linux a second time.  Rebase only links
    # whose targets begin with this exact rootfs path; unrelated absolute
    # links remain untouched.
    "$TERMUX_PREFIX/bin/python" - "$ROOTFS" <<'PY'
import os
import sys

root = os.path.abspath(sys.argv[1]).rstrip('/') or '/'
prefix = root + '/'
changed = 0

for directory, directories, files in os.walk(root, topdown=True, followlinks=False):
    for name in directories + files:
        path = os.path.join(directory, name)
        if not os.path.islink(path):
            continue
        target = os.readlink(path)
        if target == root:
            replacement = '/'
        elif target.startswith(prefix):
            replacement = target[len(root):]
        else:
            continue
        temporary = path + '.lsa-rebase-link'
        if os.path.lexists(temporary):
            raise RuntimeError('unexpected stale link repair path: ' + temporary)
        os.symlink(replacement, temporary)
        os.replace(temporary, path)
        changed += 1

print('rebased_rootfs_absolute_symlinks=' + str(changed))
PY
}

prepare_rootfs_debootstrap_script() {
    # The Termux debootstrap package also writes a few host-only absolute
    # paths into the copied second-stage driver.  The stage runs *inside*
    # Debian, so it must use Debian's dpkg and a local /debootstrap directory
    # rather than attempting to execute files under the Android app sandbox.
    "$TERMUX_PREFIX/bin/python" - "$ROOTFS/debootstrap/debootstrap" "$TERMUX_PREFIX" <<'PY'
import os
import stat
import sys

script, termux_prefix = sys.argv[1:3]
with open(script, 'r', encoding='utf-8') as handle:
    original = handle.read()

prepared = original
prepared = prepared.replace('#!' + termux_prefix + '/bin/sh', '#!/bin/sh', 1)
prepared = prepared.replace(termux_prefix + '/share/debootstrap', '/debootstrap')
prepared = prepared.replace(termux_prefix + '/bin/dpkg', 'dpkg')
prepared = prepared.replace(termux_prefix + '/bin/udpkg', 'udpkg')

if prepared == original:
    print('prepared_rootfs_debootstrap_script=0')
    raise SystemExit(0)

mode = stat.S_IMODE(os.stat(script).st_mode)
temporary = script + '.lsa-prepared'
if os.path.lexists(temporary):
    raise RuntimeError('unexpected stale debootstrap preparation path: ' + temporary)
with open(temporary, 'w', encoding='utf-8', newline='') as handle:
    handle.write(prepared)
os.chmod(temporary, mode)
os.replace(temporary, script)
print('prepared_rootfs_debootstrap_script=1')
PY
}

rootfs_package_integrity_failures() {
    # Check package payloads against the md5sums recorded by the rootfs itself.
    # This deliberately checks only installed package files; conffiles and
    # device-local state are outside this repair path.
    "$TERMUX_PREFIX/bin/python" - "$ROOTFS" <<'PY'
import hashlib
import os
import sys

root = os.path.abspath(sys.argv[1])
info_dir = os.path.join(root, 'var', 'lib', 'dpkg', 'info')
if not os.path.isdir(info_dir):
    raise SystemExit('missing dpkg package metadata: ' + info_dir)

failed = []
for entry in sorted(os.listdir(info_dir)):
    if not entry.endswith('.md5sums'):
        continue
    package = entry[:-8]
    failed_here = False
    with open(os.path.join(info_dir, entry), 'r', encoding='utf-8', errors='strict') as handle:
        for line in handle:
            fields = line.rstrip('\n').split(None, 1)
            if len(fields) != 2 or len(fields[0]) != 32:
                raise SystemExit('invalid package checksum record: ' + entry)
            expected, relative = fields
            if relative.startswith('/') or relative.startswith('../') or '/..' in relative:
                raise SystemExit('unsafe package checksum path: ' + entry)
            path = os.path.join(root, relative)
            digest = hashlib.md5()
            try:
                with open(path, 'rb') as payload:
                    for block in iter(lambda: payload.read(1024 * 1024), b''):
                        digest.update(block)
            except OSError:
                failed_here = True
                break
            if digest.hexdigest() != expected:
                failed_here = True
                break
    if failed_here:
        failed.append(package)

for package in failed:
    print(package)
PY
}

repair_rootfs_verified_package_payloads() {
    # Proot can leave a successfully configured foreign bootstrap with a small
    # number of corrupted package payload files.  Re-extract only the affected
    # already-installed packages from this rootfs's own apt cache.  Do not use
    # the network and do not replace package database or user state.
    if ! lsa_invalid_packages="$(rootfs_package_integrity_failures)"; then
        warn "unable to inspect rootfs package payload checksums"
        return 1
    fi
    if [ -z "$lsa_invalid_packages" ]; then
        printf '%s\n' 'repaired_rootfs_package_payloads=none'
        return 0
    fi

    [ -x "$ROOTFS/usr/bin/dpkg-query" ] || {
        warn "cannot repair rootfs payloads: dpkg-query is unavailable"
        return 1
    }
    [ -x "$TERMUX_PREFIX/bin/dpkg-deb" ] || {
        warn "cannot repair rootfs payloads: Termux dpkg-deb is unavailable"
        return 1
    }

    lsa_repaired_packages=''
    while IFS= read -r lsa_package; do
        [ -n "$lsa_package" ] || continue
        lsa_version="$(chroot "$ROOTFS" /usr/bin/dpkg-query -W -f='${Version}' "$lsa_package" 2>/dev/null)" || {
            warn "cannot identify installed version for damaged package: $lsa_package"
            return 1
        }
        lsa_architecture="$(chroot "$ROOTFS" /usr/bin/dpkg-query -W -f='${Architecture}' "$lsa_package" 2>/dev/null)" || {
            warn "cannot identify installed architecture for damaged package: $lsa_package"
            return 1
        }
        lsa_version_cache="$(printf '%s' "$lsa_version" | "$TERMUX_PREFIX/bin/sed" 's/:/%3a/g')"
        lsa_archive="$ROOTFS/var/cache/apt/archives/${lsa_package}_${lsa_version_cache}_${lsa_architecture}.deb"
        if [ ! -r "$lsa_archive" ]; then
            lsa_archive=''
            for lsa_candidate in "$ROOTFS"/var/cache/apt/archives/"$lsa_package"_*_"$lsa_architecture".deb; do
                [ -f "$lsa_candidate" ] || continue
                if [ -n "$lsa_archive" ]; then
                    warn "cannot safely choose cached package archive for $lsa_package"
                    return 1
                fi
                lsa_archive="$lsa_candidate"
            done
        fi
        if [ -z "$lsa_archive" ] || [ ! -r "$lsa_archive" ]; then
            warn "missing cached package archive needed to repair $lsa_package"
            return 1
        fi
        # Debian minbase does not necessarily include tar, which its own
        # dpkg-deb extractor invokes.  The root-owned Termux dpkg-deb is
        # archive-format compatible and has its own complete toolchain.
        if ! env PATH="$TERMUX_PREFIX/bin:/system/bin:/system/xbin" "$TERMUX_PREFIX/bin/dpkg-deb" -x "$lsa_archive" "$ROOTFS"; then
            warn "could not re-extract damaged package payload: $lsa_package"
            return 1
        fi
        lsa_repaired_packages="${lsa_repaired_packages}${lsa_repaired_packages:+,}${lsa_package}"
    done <<EOF
$lsa_invalid_packages
EOF

    if ! lsa_remaining_packages="$(rootfs_package_integrity_failures)"; then
        warn "unable to verify rootfs payload repair"
        return 1
    fi
    if [ -n "$lsa_remaining_packages" ]; then
        warn "rootfs package payload repair left checksum failures: $lsa_remaining_packages"
        return 1
    fi
    printf 'repaired_rootfs_package_payloads=%s\n' "$lsa_repaired_packages"
}

rootfs_payload_repair_candidate() {
    # A completed debootstrap removes /debootstrap.  If its package database
    # and cache remain but the strict account-tool verifier fails, this is a
    # resumable post-stage payload-integrity failure rather than an arbitrary
    # partial directory that a deployer may safely modify.
    [ ! -d "$ROOTFS/debootstrap" ] || return 1
    [ -x "$ROOTFS/bin/sh" ] || return 1
    [ -r "$ROOTFS/var/lib/dpkg/status" ] || return 1
    [ -r "$ROOTFS/etc/passwd" ] || return 1
    [ -x "$ROOTFS/usr/bin/dpkg-query" ] || return 1
    [ -x "$TERMUX_PREFIX/bin/dpkg-deb" ] || return 1
    [ -d "$ROOTFS/var/cache/apt/archives" ] || return 1
    if ! lsa_payload_repair_probe="$(rootfs_package_integrity_failures)"; then
        return 1
    fi
    [ -n "$lsa_payload_repair_probe" ]
}

provision_rootfs() {
    lsa_current_rootfs_state="$(rootfs_state)"
    if [ "$lsa_current_rootfs_state" = COMPLETE ]; then
        note "stage 4: existing rootfs is complete: $ROOTFS"
        return 0
    fi
    [ "$DEBIAN_ARCH" != unknown ] || {
        write_rootfs_state FAILED "Termux userspace architecture is unsupported: $TERMUX_ARCH_RAW"
        die "cannot map Termux userspace architecture to a supported Debian architecture"
    }
    lsa_rootfs_log="$ROOT_DST/tmp/rootfs-bootstrap/bootstrap-$STAMP.log"
    if [ "$lsa_current_rootfs_state" = BOOTSTRAPPING ] && [ -x "$ROOTFS/debootstrap/debootstrap" ]; then
        note "stage 4: resuming interrupted debootstrap second stage for $DEBIAN_ARCH"
        write_rootfs_state BOOTSTRAPPING "resuming debootstrap second stage"
        if ! repair_rootfs_absolute_symlinks >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs symlink repair failed; see $lsa_rootfs_log"
            die "rootfs symlink repair failed; retained the partial rootfs and log"
        fi
        if ! prepare_rootfs_debootstrap_script >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs debootstrap preparation failed; see $lsa_rootfs_log"
            die "rootfs debootstrap preparation failed; retained the partial rootfs and log"
        fi
        if run_rootfs_second_stage >> "$lsa_rootfs_log" 2>&1; then
            :
        else
            write_rootfs_state FAILED "second stage failed; see $lsa_rootfs_log"
            die "rootfs resume failed; retained the partial rootfs and log"
        fi
        if ! repair_rootfs_verified_package_payloads >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs package payload repair failed; see $lsa_rootfs_log"
            die "rootfs resume completed with corrupted package payloads; retained the partial rootfs and log"
        fi
    elif [ "$lsa_current_rootfs_state" = NOT_PRESENT ]; then
        note "stage 4: creating Debian rootfs for $DEBIAN_ARCH (native second stage)"
        write_rootfs_state BOOTSTRAPPING "debootstrap foreign first stage trixie $DEBIAN_ARCH"
        mkdir -p "$ROOTFS"
        chown 0:0 "$ROOTFS"
        chmod 755 "$ROOTFS"
        if ! env PATH="$TERMUX_PREFIX/bin:/system/bin:/system/xbin" "$TERMUX_PREFIX/bin/debootstrap" --foreign --arch="$DEBIAN_ARCH" --variant=minbase trixie "$ROOTFS" https://deb.debian.org/debian >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "debootstrap first stage failed; see $lsa_rootfs_log"
            die "rootfs bootstrap first stage failed; retained its state and log"
        fi
        note "stage 4: completing Debian bootstrap in the native root chroot"
        if ! repair_rootfs_absolute_symlinks >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs symlink repair failed; see $lsa_rootfs_log"
            die "rootfs symlink repair failed; retained the partial rootfs and log"
        fi
        if ! prepare_rootfs_debootstrap_script >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs debootstrap preparation failed; see $lsa_rootfs_log"
            die "rootfs debootstrap preparation failed; retained the partial rootfs and log"
        fi
        if ! run_rootfs_second_stage >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "native debootstrap second stage failed; see $lsa_rootfs_log"
            die "rootfs bootstrap second stage failed; retained its state and log"
        fi
        if ! repair_rootfs_verified_package_payloads >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs package payload repair failed; see $lsa_rootfs_log"
            die "rootfs bootstrap completed with corrupted package payloads; retained the partial rootfs and log"
        fi
    elif [ "$lsa_current_rootfs_state" = FAILED ] && rootfs_payload_repair_candidate; then
        note "stage 4: repairing verified cached Debian package payloads"
        write_rootfs_state BOOTSTRAPPING "repairing verified package payloads after completed second stage"
        if ! repair_rootfs_verified_package_payloads >> "$lsa_rootfs_log" 2>&1; then
            write_rootfs_state FAILED "rootfs package payload repair failed; see $lsa_rootfs_log"
            die "rootfs payload repair failed; retained the incomplete rootfs and log"
        fi
    else
        write_rootfs_state FAILED "non-empty incomplete rootfs requires explicit recovery; see prior bootstrap state"
        die "refusing to treat a partial rootfs as complete or delete it automatically"
    fi
    if [ "$(rootfs_state)" = COMPLETE ]; then
        write_rootfs_state COMPLETE "rootfs verified executable with desktop account tools"
        note "rootfs provisioning complete: $ROOTFS"
    else
        write_rootfs_state FAILED "bootstrap returned without a complete rootfs"
        die "rootfs bootstrap did not produce a complete Debian environment"
    fi
}

provision_desktop_user() {
    lsa_desktop_config="$ROOT_DST/Services/ModChroot/config/config.sh"
    lsa_desktop_helper="$ROOT_DST/Services/ModChroot/lib/desktop-user.sh"
    lsa_desktop_state_dir="$ROOT_DST/Services/ModChroot/state"
    lsa_desktop_state="$lsa_desktop_state_dir/desktop-user.conf"
    [ -r "$lsa_desktop_config" ] || die "desktop-user configuration is missing from the deployed payload"
    [ -r "$lsa_desktop_helper" ] || die "desktop-user provisioner is missing from the deployed payload"

    # Preserve the installed choice when upgrading. An explicit environment
    # setting is an intentional replacement, so it takes precedence over the
    # saved policy for this deployment and all later restarts.
    if [ -z "${LSA_DESKTOP_USER:-}" ] && [ -r "${PRESERVED_DESKTOP_USER:-}" ]; then
        mkdir -p "$lsa_desktop_state_dir"
        cp "$PRESERVED_DESKTOP_USER" "$lsa_desktop_state" || die "unable to restore desktop-user policy"
        chown 0:0 "$lsa_desktop_state"
        chmod 700 "$lsa_desktop_state_dir"
        chmod 600 "$lsa_desktop_state"
    fi

    # The configuration is part of the verified release payload. Evaluate it
    # in an isolated shell so its default expansion stays exactly aligned with
    # the runtime ModChroot configuration.
    lsa_desktop_user="${DEPLOY_DESKTOP_USER:-}"
    if [ -z "$lsa_desktop_user" ]; then
        lsa_desktop_user="$(
        set +u
        # shellcheck source=/dev/null
        . "$lsa_desktop_config"
        printf '%s' "${LSA_DESKTOP_USER:-}"
        )"
    fi
    [ -n "$lsa_desktop_user" ] || die "LSA_DESKTOP_USER is empty"
    lsa_desktop_password="${DEPLOY_DESKTOP_PASSWORD:-user}"
    lsa_desktop_log="$DEPLOY_RUNTIME/desktop-user.log"
    note "stage 4: validating Linux desktop account $lsa_desktop_user"
    if /system/bin/sh "$lsa_desktop_helper" "$ROOTFS" "$lsa_desktop_user" >"$lsa_desktop_log" 2>&1; then
        if ! printf '%s\n' "$lsa_desktop_password" | /system/bin/sh -c '. "$1"; lsa_desktop_user_set_password "$2" "$3"' sh "$lsa_desktop_helper" "$ROOTFS" "$lsa_desktop_user" >>"$lsa_desktop_log" 2>&1; then
            cat "$lsa_desktop_log" >&2 || true
            die "desktop account password setup failed; rootfs is retained and deployment cannot start a usable session"
        fi
        mkdir -p "$lsa_desktop_state_dir"
        {
            printf '%s\n' '# Generated by LSADeploy. Set LSA_DESKTOP_USER before deployment to replace it.'
            printf "LSA_DESKTOP_USER='%s'\n" "$lsa_desktop_user"
        } > "$lsa_desktop_state"
        chown 0:0 "$lsa_desktop_state"
        chmod 700 "$lsa_desktop_state_dir"
        chmod 600 "$lsa_desktop_state"
        # TigerVNC first-run setup is interactive by default.  Keep the
        # selected password in a root-only, one-time handoff until the Debian
        # baseline has installed vncpasswd; ModChroot converts it to VNC's
        # password hash and removes this clear-text file before launching :1.
        lsa_vnc_handoff="$lsa_desktop_state_dir/vnc-password.once"
        umask 077
        printf '%s\n' "$lsa_desktop_password" > "$lsa_vnc_handoff"
        chown 0:0 "$lsa_vnc_handoff"
        chmod 600 "$lsa_vnc_handoff"
        unset lsa_desktop_password DEPLOY_DESKTOP_PASSWORD
        note "stage 4: prepared a one-time protected VNC credential handoff"
        cat "$lsa_desktop_log"
        {
            printf 'user\t%s\n' "$lsa_desktop_user"
            printf 'rootfs\t%s\n' "$ROOTFS"
            printf 'result\tREADY\n'
        } > "$DEPLOY_RUNTIME/desktop-user.tsv"
    else
        cat "$lsa_desktop_log" >&2 || true
        die "desktop account provisioning failed; rootfs is retained and deployment cannot start a usable session"
    fi
}

prepare_runtime_and_secret() {
    note "stage 5: creating fresh LSA runtime state and device-local secret"
    HAL_STATE="$ROOT_DST/Services/halagent/state"
    mkdir -p "$HAL_STATE/cam" "$HAL_STATE/rec" "$HAL_STATE/secret" "$ROOT_DST/Services/ModChroot/runtime"
    chown -R 0:0 "$HAL_STATE" "$ROOT_DST/Services/ModChroot/runtime"
    chmod 711 "$HAL_STATE"
    chmod 700 "$HAL_STATE/cam" "$HAL_STATE/rec"
    chmod 700 "$HAL_STATE/secret"
    umask 077
    "$TERMUX_PREFIX/bin/python" -c 'import secrets; print(secrets.token_hex(32))' > "$HAL_STATE/secret/secret"
    chown 0:0 "$HAL_STATE/secret/secret"
    chmod 600 "$HAL_STATE/secret/secret"
    mkdir -p "$NONROOT_DST/Services/.pids" "$NONROOT_DST/Services/.supervisor"
    chown -R "$TERMUX_UID:$TERMUX_GID" "$NONROOT_DST"
    if [ -r "${PRESERVED_LEDGER:-}" ]; then
        mkdir -p "$ROOT_DST/Services/ModChroot/state"
        cp "$PRESERVED_LEDGER" "$ROOT_DST/Services/ModChroot/state/backend-rejections.tsv"
        chown 0:0 "$ROOT_DST/Services/ModChroot/state/backend-rejections.tsv"
        chmod 700 "$ROOT_DST/Services/ModChroot/state"
        chmod 600 "$ROOT_DST/Services/ModChroot/state/backend-rejections.tsv"
        note "preserved user backend-rejection ledger"
    fi
}

framework_report() {
    lsa_phase="$1"
    lsa_report="$DEPLOY_RUNTIME/framework-$lsa_phase.tsv"
    note "stage 6: framework capability report ($lsa_phase)"
    if env LSA_TERMUX_PREFIX="$TERMUX_PREFIX" LSA_TERMUX_HOME="$TERMUX_HOME" LSA_CHROOT_DIR="$ROOTFS" LSA_ROOTSTART_DIR="$ROOT_DST" LSA_START_BASE="$ROOT_DST/Services/ModChroot" RUNTIME_DIR="$ROOT_DST/Services/ModChroot/runtime" "$TERMUX_PREFIX/bin/bash" "$ROOT_DST/Services/ModChroot/LSA/Framework/lsectl" report "$lsa_phase" --verbose > "$lsa_report" 2>&1; then
        cat "$lsa_report"
    else
        warn "framework report encountered probe errors; diagnostics retained at $lsa_report"
        cat "$lsa_report" 2>/dev/null || true
    fi
}

start_selected_stack() {
    note "stage 7: starting NonRootStart as the Termux UID"
    run_as_termux "if [ -r '$NONROOT_DST/Services/.supervisor/switch-watcher.pid' ] && kill -0 \$(tr -dc '0-9' < '$NONROOT_DST/Services/.supervisor/switch-watcher.pid') 2>/dev/null; then exit 0; fi; nohup '$TERMUX_PREFIX/bin/bash' '$NONROOT_DST/NRS.sh' > '$NONROOT_DST/Services/deploy-nonroot.log' 2>&1 &" || warn "NonRootStart launch failed; root capabilities will report prerequisite failures"
    sleep 3
    if [ -r "$NONROOT_DST/Services/.supervisor/components.tsv" ]; then
        cp "$NONROOT_DST/Services/.supervisor/components.tsv" "$DEPLOY_RUNTIME/nonroot-components.tsv" 2>/dev/null || true
    fi
    note "stage 7: starting RootStart with its persistent pseudo-terminal"
    nohup "$TERMUX_PREFIX/bin/python" "$SELF_DIR/bootstrap/rootstart_pty.py" "$DEPLOY_RUNTIME/rootstart.log" "$TERMUX_PREFIX/bin/bash" "$ROOT_DST/RST.sh" > "$DEPLOY_RUNTIME/rootstart-supervisor.log" 2>&1 &
    ROOTSTART_PID=$!
    printf '%s\n' "$ROOTSTART_PID" > "$DEPLOY_RUNTIME/rootstart-launch.pid"
    sleep 8
    if kill -0 "$ROOTSTART_PID" 2>/dev/null; then
        note "RootStart PTY supervisor is active (pid $ROOTSTART_PID)"
    else
        warn "RootStart exited during launch; see $DEPLOY_RUNTIME/rootstart.log"
    fi
}

deploy_console_sync_rootstart() {
    lsa_rootstart_log="$DEPLOY_RUNTIME/rootstart.log"
    lsa_rootstart_seen="${LSA_DEPLOY_ROOTSTART_LINES:-0}"
    [ -r "$lsa_rootstart_log" ] || return 0
    lsa_rootstart_total="$(wc -l < "$lsa_rootstart_log" 2>/dev/null | tr -d ' ')"
    case "$lsa_rootstart_total" in ''|*[!0-9]*) return 0 ;; esac
    [ "$lsa_rootstart_total" -gt "$lsa_rootstart_seen" ] || return 0
    lsa_rootstart_first=$((lsa_rootstart_seen + 1))
    LSA_DEPLOY_ROOTSTART_LINES="$lsa_rootstart_total"
    export LSA_DEPLOY_ROOTSTART_LINES
    sed -n "${lsa_rootstart_first},${lsa_rootstart_total}p" "$lsa_rootstart_log" 2>/dev/null |
    while IFS= read -r lsa_rootstart_line; do
        case "$lsa_rootstart_line" in
            *"provision:"*) lsa_rootstart_phase=debian ;;
            *"hook["*|*"env:"*) lsa_rootstart_phase=injection ;;
            *"vnc:"*|*"desktop:"*) lsa_rootstart_phase=desktop ;;
            *"runtime:"*) lsa_rootstart_phase=runtime ;;
            *"FATAL"*|*"ERROR"*|*" failed"*|*" unavailable"*) lsa_rootstart_phase=failure ;;
            *) continue ;;
        esac
        case "$lsa_rootstart_line" in
            *"FATAL"*|*"ERROR"*|*" failed"*|*" unavailable"*) lsa_rootstart_level=ERROR ;;
            *) lsa_rootstart_level=INFO ;;
        esac
        deploy_console_emit "$lsa_rootstart_level" "$lsa_rootstart_phase" "$lsa_rootstart_line"
    done
}

wait_for_runtime_ready() {
    lsa_runtime_dir="$ROOT_DST/Services/ModChroot/runtime"
    lsa_baseline_state="$lsa_runtime_dir/debian-baseline.tsv"
    lsa_ready_state="$lsa_runtime_dir/runtime-ready.tsv"
    lsa_timeout="${LSA_DEPLOY_RUNTIME_READY_TIMEOUT:-900}"
    case "$lsa_timeout" in
        ''|*[!0-9]*) lsa_timeout=900 ;;
    esac
    [ "$lsa_timeout" -ge 60 ] || lsa_timeout=60
    lsa_deadline=$(( $(date +%s) + lsa_timeout ))
    LSA_DEPLOY_ROOTSTART_LINES=0
    export LSA_DEPLOY_ROOTSTART_LINES

    note "stage 7: waiting for Debian baseline and runtime readiness (up to ${lsa_timeout}s)"
    while [ "$(date +%s)" -lt "$lsa_deadline" ]; do
        deploy_console_sync_rootstart
        if [ -r "$lsa_baseline_state" ]; then
            lsa_baseline_status="$(awk -F '\t' '$1 == "status" { print $2; exit }' "$lsa_baseline_state" 2>/dev/null || true)"
            case "$lsa_baseline_status" in
                FAILED|UNSUPPORTED)
                    cp "$lsa_baseline_state" "$DEPLOY_RUNTIME/debian-baseline.tsv" 2>/dev/null || true
                    cat "$lsa_baseline_state" >&2 || true
                    warn "required Debian baseline did not become available"
                    return 1
                    ;;
            esac
        fi

        if [ -r "$lsa_ready_state" ]; then
            lsa_runtime_status="$(awk -F '\t' '$1 == "status" { print $2; exit }' "$lsa_ready_state" 2>/dev/null || true)"
            if [ "$lsa_runtime_status" = READY ]; then
                cp "$lsa_baseline_state" "$DEPLOY_RUNTIME/debian-baseline.tsv" 2>/dev/null || true
                cp "$lsa_ready_state" "$DEPLOY_RUNTIME/runtime-ready.tsv" 2>/dev/null || true
                note "stage 7: Debian baseline and runtime are ready"
                return 0
            fi
        fi

        if [ -n "${ROOTSTART_PID:-}" ] && ! kill -0 "$ROOTSTART_PID" 2>/dev/null; then
            deploy_console_sync_rootstart
            warn "RootStart PTY supervisor exited before the runtime became ready"
            return 1
        fi
        sleep 2
    done

    deploy_console_sync_rootstart
    [ -r "$lsa_baseline_state" ] && cp "$lsa_baseline_state" "$DEPLOY_RUNTIME/debian-baseline.tsv" 2>/dev/null || true
    [ -r "$lsa_ready_state" ] && cp "$lsa_ready_state" "$DEPLOY_RUNTIME/runtime-ready.tsv" 2>/dev/null || true
    warn "timed out waiting for the Debian baseline and runtime readiness"
    return 1
}

post_install_validation() {
    note "stage 8: post-install health checks"
    {
        printf 'check\tresult\tdetail\n'
        if [ -x "$ROOTFS/bin/sh" ] && chroot "$ROOTFS" /bin/sh -c 'printf lsa-rootfs-ok' >/dev/null 2>&1; then
            printf 'core_chroot\tPASS\trootfs command executed\n'
        else
            printf 'core_chroot\tFAIL\trootfs command unavailable\n'
        fi
        if [ -d "$ROOTFS/mnt/sdcard" ]; then
            lsa_test_path="$ROOTFS/mnt/sdcard/.lsa-deploy-test-$STAMP"
            if (umask 077; : > "$lsa_test_path") 2>/dev/null && [ -r "$lsa_test_path" ] && rm -f "$lsa_test_path"; then
                printf 'storage\tPASS\tcreate-read-delete test passed\n'
            else
                printf 'storage\tUNAVAILABLE\tselected storage mount is not writable\n'
            fi
        else
            printf 'storage\tUNAVAILABLE\tno Linux-visible shared storage mount\n'
        fi
        if [ -S "$ROOTFS/var/run/dbus/system_bus_socket" ] && chroot "$ROOTFS" /usr/bin/dbus-send --system --dest=org.freedesktop.DBus --type=method_call --print-reply / org.freedesktop.DBus.ListNames >/dev/null 2>&1; then
            printf 'dbus\tPASS\tsystem bus roundtrip\n'
        else
            printf 'dbus\tUNAVAILABLE\tsystem bus not active\n'
        fi
        if [ -e "$ROOTFS/dev/fuse" ] && "$TERMUX_PREFIX/bin/python" -c 'import os, sys; fd = os.open(sys.argv[1], os.O_RDWR); os.close(fd)' "$ROOTFS/dev/fuse" >/dev/null 2>&1; then
            # Opening the propagated Linux device verifies a real device
            # operation. A module which needs a mount must still perform and
            # report its own mount operation; this result never overclaims it.
            printf 'fuse\tOPEN_PASS\tLinux /dev/fuse open succeeded; mount use remains module-probed\n'
        else
            printf 'fuse\tUNAVAILABLE\tLinux /dev/fuse could not be opened\n'
        fi
    } > "$DEPLOY_RUNTIME/health.tsv"
    cat "$DEPLOY_RUNTIME/health.tsv"
}

note "LSA deployment package: $(tr -d '\r\n' < "$SELF_DIR/VERSION")"
detect_target
verify_release
select_rootfs_storage
write_preflight
if [ "$MODE" != framework-only ]; then
    prompt_desktop_credentials
fi
install_payload
if [ "$MODE" != framework-only ]; then
    persist_rootfs_policy
fi
bootstrap_termux
provision_root_mount_namespace_launcher
provision_root_iw
install_bundled_apps
deploy_console_open
deploy_console_emit INFO "stage 3" "LSA deployment console connected; continuing with rootfs and runtime setup"
prepare_runtime_and_secret

framework_report framework-only

case "$MODE" in
    framework-only)
        note "framework-only deployment complete; no rootfs provisioning or stack start was requested"
        ;;
    full|resume-rootfs)
        provision_rootfs
        provision_desktop_user
        framework_report post-rootfs
        start_selected_stack
        wait_for_runtime_ready || die "LSA runtime is incomplete; rootfs and deployment evidence were retained for retry"
        framework_report post-start
        post_install_validation
        ;;
esac

note "LSA deployment complete; runtime evidence: $DEPLOY_RUNTIME"
