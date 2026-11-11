#!/bin/bash
# Removes the ChargeGuard root helper and restores macOS default charging.
#
#   uninstall-helper.sh [--purge] [/path/to/ChargeGuard.app]
#
# Must run as root (the app runs it through the macOS administrator prompt). Stopping the
# helper with `launchctl bootout` sends it SIGTERM; the helper then re-enables charging and
# the adapter and hands the MagSafe LED back to macOS before it exits.
#
#   --purge   also delete settings, history and logs
#             (/Library/Application Support/ChargeGuard and /Library/Logs/ChargeGuard)
#
# The optional app path is accepted for symmetry with install-helper.sh and is ignored.
#
# Exit status: 0 removed (or nothing to remove), 1 removal failed, 2 invalid invocation.
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

LABEL="com.chargeguard.helper"
HELPER_DEST="/Library/PrivilegedHelperTools/com.chargeguard.helper"
PLIST_DEST="/Library/LaunchDaemons/com.chargeguard.helper.plist"
CLI_DEST="/usr/local/bin/chargeguard"
CLI_ID="com.chargeguard.cli"
SUPPORT_DIR="/Library/Application Support/ChargeGuard"
LOG_DIR="/Library/Logs/ChargeGuard"
SOCKET="/var/run/com.chargeguard.helper.sock"

info() { printf '%s\n' "$*"; }
fail() { printf 'ChargeGuard helper removal failed: %s\n' "$1" >&2; exit "${2:-1}"; }

PURGE=0
for arg in "$@"; do
    case "$arg" in
        --purge) PURGE=1 ;;
        *.app|*.app/) ;;   # app bundle path: not needed for removal
        -h|--help)
            printf 'Usage: %s [--purge] [/path/to/ChargeGuard.app]\n' "$(basename "$0")"
            exit 0 ;;
        *) printf 'Unknown argument: %s\nUsage: %s [--purge]\n' "$arg" "$(basename "$0")" >&2; exit 2 ;;
    esac
done

[[ "$(id -u)" -eq 0 ]] || fail "this script must run as root (the app asks for an administrator password)." 2

# --- Stop the helper --------------------------------------------------------------------

if /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
    info "Stopping the ChargeGuard helper (it restores default charging as it exits)…"
    /bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
    for _ in $(seq 1 40); do
        /bin/launchctl print "system/$LABEL" >/dev/null 2>&1 || break
        sleep 0.25
    done
    if /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
        fail "the helper is still loaded after 10 seconds; try again or restart the Mac."
    fi
else
    info "The ChargeGuard helper is not running."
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
    cli_id="$(/usr/bin/codesign --display --verbose=1 "$CLI_DEST" 2>&1 | sed -n 's/^Identifier=//p' || true)"
    if [[ "$cli_id" == "$CLI_ID" ]]; then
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

info "ChargeGuard helper removed. macOS manages charging again."
exit 0
