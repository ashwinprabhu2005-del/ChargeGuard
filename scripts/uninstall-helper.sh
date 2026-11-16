#!/bin/bash
# Removes the ChargeGuard root helper and restores macOS default charging.
#
#   uninstall-helper.sh [--purge] [--force] [/path/to/ChargeGuard.app]
#
# Must run as root (the app runs it through the macOS administrator prompt). It:
#   1. stops the helper with `launchctl bootout` and waits until launchd has unloaded it. On
#      SIGTERM the helper restores the defaults itself,
#   2. resets the charging controls to the macOS defaults and reads them back with
#      `chargeguard restore-defaults`: charging allowed, adapter input enabled, LED under
#      system control. This step does not depend on the helper, so it also covers a helper
#      that crashed, hung, was killed or was not running at all,
#   3. only then removes the helper, its LaunchDaemon, the socket and the CLI.
# If step 2 cannot confirm the defaults, nothing is removed and a helper that was running is
# started again.
#
#   --purge   also delete settings, history and logs
#             (/Library/Application Support/ChargeGuard and /Library/Logs/ChargeGuard)
#   --force   remove the helper even if the defaults could not be confirmed
#
# Step 2 uses the `chargeguard` CLI: from the given app bundle, from the bundle this script is
# in, or the installed /usr/local/bin/chargeguard (the first one that is signed as ChargeGuard's).
#
# Exit status: 0 removed (or nothing to remove), 1 removal failed (nothing removed),
# 2 invalid invocation.
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
umask 022

LABEL="com.chargeguard.helper"
HELPER_DIR="/Library/PrivilegedHelperTools"
HELPER_DEST="$HELPER_DIR/com.chargeguard.helper"
LAUNCHD_DIR="/Library/LaunchDaemons"
PLIST_DEST="$LAUNCHD_DIR/com.chargeguard.helper.plist"
CLI_DIR="/usr/local/bin"
CLI_DEST="$CLI_DIR/chargeguard"
CLI_ID="com.chargeguard.cli"
SUPPORT_DIR="/Library/Application Support/ChargeGuard"
LOG_DIR="/Library/Logs/ChargeGuard"
SOCKET="/var/run/com.chargeguard.helper.sock"
TMP_ROOT="/tmp"
LAUNCHCTL="/bin/launchctl"
CODESIGN="/usr/bin/codesign"
# How long to wait for launchd to unload the helper. This must be longer than the
# LaunchDaemon's ExitTimeOut (30 s), after which launchd kills a helper that has not exited.
UNLOAD_TIMEOUT=40

info() { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
fail() { printf 'ChargeGuard helper removal failed: %s\n' "$1" >&2; exit "${2:-1}"; }

usage() { printf 'Usage: %s [--purge] [--force] [/path/to/ChargeGuard.app]\n' "$(basename "$0")"; }

PURGE=0
FORCE=0
APP_ARG=""
for arg in "$@"; do
    case "$arg" in
        --purge) PURGE=1 ;;
        --force) FORCE=1 ;;
        *.app|*.app/) APP_ARG="${arg%/}" ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'Unknown argument: %s\n' "$arg" >&2; usage >&2; exit 2 ;;
    esac
done

[[ "$(id -u)" -eq 0 ]] || fail "this script must run as root (the app asks for an administrator password)." 2

job_loaded() { "$LAUNCHCTL" print "system/$LABEL" >/dev/null 2>&1; }

# wait_unloaded SECONDS: waits until launchd no longer knows the job. Fails on timeout.
wait_unloaded() {
    local deadline=$((SECONDS + $1))
    while job_loaded; do
        (( SECONDS < deadline )) || return 1
        sleep 0.25
    done
}

signing_identifier() {
    "$CODESIGN" --display --verbose=1 "$1" 2>&1 | sed -n 's/^Identifier=//p' || true
}

STAGE="$(mktemp -d "$TMP_ROOT/chargeguard-uninstall.XXXXXX")"
finish() {
    local status=$?
    trap - EXIT
    if [[ $status -gt 2 ]]; then
        # A command failed under `set -e`; its own message is above. Keep the documented codes.
        printf 'ChargeGuard helper removal failed (a step exited with status %s).\n' "$status" >&2
        status=1
    fi
    rm -rf "$STAGE"
    exit "$status"
}
trap finish EXIT

# --- Find the restore tool --------------------------------------------------------------
# Work on a root-owned copy, as install-helper.sh does, and accept only ChargeGuard's CLI.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
candidates=()
[[ -n "$APP_ARG" ]] && candidates+=("$APP_ARG/Contents/Resources/chargeguard")
candidates+=("$SCRIPT_DIR/chargeguard" "$CLI_DEST")
RESTORE_TOOL=""
for candidate in "${candidates[@]}"; do
    [[ -f "$candidate" && ! -L "$candidate" ]] || continue
    cp "$candidate" "$STAGE/cli" 2>/dev/null || continue
    chmod 0755 "$STAGE/cli"
    /usr/bin/xattr -c "$STAGE/cli" 2>/dev/null || true
    if "$CODESIGN" --verify --strict "$STAGE/cli" 2>/dev/null && [[ "$(signing_identifier "$STAGE/cli")" == "$CLI_ID" ]]; then
        RESTORE_TOOL="$STAGE/cli"
        break
    fi
    rm -f "$STAGE/cli"
done

# --- Stop the helper --------------------------------------------------------------------

WAS_LOADED=0
if job_loaded; then
    WAS_LOADED=1
    info "Stopping the ChargeGuard helper (it restores default charging as it exits)…"
    "$LAUNCHCTL" bootout "system/$LABEL" 2>/dev/null || true
    wait_unloaded "$UNLOAD_TIMEOUT" \
        || fail "the helper is still loaded after $UNLOAD_TIMEOUT seconds; nothing was removed. Try again or restart the Mac."
else
    info "The ChargeGuard helper is not running."
fi

# --- Restore and verify the macOS defaults ---------------------------------------------

RESTORED=0
problem=""
if [[ -z "$RESTORE_TOOL" ]]; then
    problem="no ChargeGuard command-line tool was found to reset and check the charging controls"
else
    info "Resetting the charging controls to the macOS defaults…"
    set +e
    "$RESTORE_TOOL" restore-defaults --macos-limit | sed 's/^/  /'
    rc=${PIPESTATUS[0]}
    set -e
    if [[ $rc -eq 0 ]]; then
        RESTORED=1
    else
        problem="the charging controls could not be confirmed at the macOS defaults (restore-defaults exit status $rc)"
    fi
fi

if [[ $RESTORED -eq 0 ]]; then
    if [[ $FORCE -eq 0 ]]; then
        if [[ $WAS_LOADED -eq 1 && -f "$PLIST_DEST" ]] && "$LAUNCHCTL" bootstrap system "$PLIST_DEST" 2>/dev/null; then
            info "The ChargeGuard helper was started again and keeps managing charging." >&2
        fi
        fail "$problem. Nothing was removed. Restart the Mac and run the uninstaller again, or add --force to remove the helper anyway."
    fi
    warn "$problem; removing the helper anyway (--force)."
fi

# --- Remove files -----------------------------------------------------------------------

remove() {
    if [[ -e "$1" || -L "$1" ]]; then
        rm -f "$1" || fail "could not remove $1"
        info "Removed $1"
    fi
}

remove "$PLIST_DEST"
remove "$HELPER_DEST"
remove "$SOCKET"

# Only remove the CLI if it is ours; another tool may use the same name.
if [[ -e "$CLI_DEST" || -L "$CLI_DEST" ]]; then
    # codesign fails on unsigned files; that just means "not ours".
    if [[ "$(signing_identifier "$CLI_DEST")" == "$CLI_ID" ]]; then
        remove "$CLI_DEST"
    else
        info "Left $CLI_DEST in place: it does not belong to ChargeGuard."
    fi
fi

if [[ $PURGE -eq 1 ]]; then
    for dir in "$SUPPORT_DIR" "$LOG_DIR"; do
        if [[ -d "$dir" ]]; then
            rm -rf "$dir" || fail "could not remove $dir"
            info "Removed $dir"
        fi
    done
else
    info "Kept settings and history in $SUPPORT_DIR (use --purge to delete them)."
fi

if [[ $RESTORED -eq 1 ]]; then
    info "ChargeGuard helper removed. Charging and the power adapter are back under macOS control."
else
    info "ChargeGuard helper removed, but the charging controls could not be confirmed at the macOS defaults."
    info "Restart the Mac if the battery does not charge or the Mac runs from battery while plugged in."
fi
exit 0
