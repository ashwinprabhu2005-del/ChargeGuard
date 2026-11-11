#!/bin/bash
# Installs (or updates) the ChargeGuard root helper from an app bundle.
#
#   install-helper.sh /path/to/ChargeGuard.app
#
# Must run as root. The ChargeGuard app runs it through the standard macOS administrator
# prompt; you can also run it yourself with sudo. It:
#   1. checks that the argument is a ChargeGuard.app bundle containing a signed helper,
#   2. stops a previously installed helper (which restores default charging on exit),
#   3. installs the helper, the `chargeguard` CLI and the LaunchDaemon plist,
#   4. creates the support and log directories,
#   5. starts the helper with launchctl and waits for its socket.
#
# Exit status: 0 installed and running, 1 installation failed, 2 invalid invocation or
# bundle, 3 installed but the helper did not start within 10 seconds.
set -euo pipefail

# `do shell script` runs with a minimal environment; use absolute tools and a fixed PATH.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
umask 022

LABEL="com.chargeguard.helper"
HELPER_DEST="/Library/PrivilegedHelperTools/com.chargeguard.helper"
PLIST_DEST="/Library/LaunchDaemons/com.chargeguard.helper.plist"
CLI_DIR="/usr/local/bin"
CLI_DEST="$CLI_DIR/chargeguard"
SUPPORT_DIR="/Library/Application Support/ChargeGuard"
LOG_DIR="/Library/Logs/ChargeGuard"
SOCKET="/var/run/com.chargeguard.helper.sock"
HELPER_ID="com.chargeguard.helper"
CLI_ID="com.chargeguard.cli"
CONFLICTING_PLISTS=(
    "/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist"
    "/Library/LaunchDaemons/com.apphousekitchen.aldente.helper.plist"
)

info() { printf '%s\n' "$*"; }
fail() { printf 'ChargeGuard helper installation failed: %s\n' "$1" >&2; exit "${2:-1}"; }

usage() {
    printf 'Usage: %s /path/to/ChargeGuard.app\n' "$(basename "$0")" >&2
    exit 2
}

# --- Validation -------------------------------------------------------------------------

[[ $# -eq 1 ]] || usage
[[ "$(id -u)" -eq 0 ]] || fail "this script must run as root (the app asks for an administrator password)." 2

APP_ARG="${1%/}"
[[ "$APP_ARG" == *.app ]] || fail "'$APP_ARG' is not an application bundle (.app)." 2
[[ -d "$APP_ARG" && ! -L "$APP_ARG" ]] || fail "'$APP_ARG' does not exist or is a symbolic link." 2
APP="$(cd "$APP_ARG" && pwd -P)"
RES="$APP/Contents/Resources"
for item in chargeguard-helper chargeguard com.chargeguard.helper.plist; do
    [[ -f "$RES/$item" && ! -L "$RES/$item" ]] || fail "'$APP' does not contain Contents/Resources/$item." 2
done

# Work on root-owned copies so the files cannot change between checking and installing.
STAGE="$(mktemp -d /tmp/chargeguard-install.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
cp "$RES/chargeguard-helper" "$STAGE/helper"
cp "$RES/chargeguard" "$STAGE/cli"
cp "$RES/com.chargeguard.helper.plist" "$STAGE/helper.plist"

signing_identifier() {
    /usr/bin/codesign --display --verbose=1 "$1" 2>&1 | sed -n 's/^Identifier=//p' || true
}
/usr/bin/codesign --verify --strict "$STAGE/helper" 2>/dev/null || fail "the bundled helper's code signature is invalid." 2
[[ "$(signing_identifier "$STAGE/helper")" == "$HELPER_ID" ]] || fail "the bundled helper is not the ChargeGuard helper ($HELPER_ID)." 2
/usr/bin/codesign --verify --strict "$STAGE/cli" 2>/dev/null || fail "the bundled CLI's code signature is invalid." 2
[[ "$(signing_identifier "$STAGE/cli")" == "$CLI_ID" ]] || fail "the bundled CLI is not the ChargeGuard CLI ($CLI_ID)." 2

# The plist decides what launchd runs as root, so accept only the expected label and program.
/usr/bin/plutil -lint -s "$STAGE/helper.plist" || fail "the bundled LaunchDaemon plist is malformed." 2
[[ "$(/usr/bin/plutil -extract Label raw -o - "$STAGE/helper.plist")" == "$LABEL" ]] \
    || fail "the bundled LaunchDaemon plist has an unexpected Label." 2
[[ "$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$STAGE/helper.plist")" == "$HELPER_DEST" ]] \
    || fail "the bundled LaunchDaemon plist points to an unexpected program." 2

# --- Stop the previous helper -----------------------------------------------------------

if /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
    info "Stopping the running ChargeGuard helper…"
    # bootout sends SIGTERM; the helper restores default charging before it exits.
    /bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
    for _ in $(seq 1 20); do
        /bin/launchctl print "system/$LABEL" >/dev/null 2>&1 || break
        sleep 0.25
    done
fi
rm -f "$SOCKET"

# --- Install files ----------------------------------------------------------------------

info "Installing the helper to $HELPER_DEST"
[[ -d /Library/PrivilegedHelperTools ]] || /usr/bin/install -d -o root -g wheel -m 0755 /Library/PrivilegedHelperTools
/usr/bin/install -o root -g wheel -m 0755 "$STAGE/helper" "$HELPER_DEST"
/usr/bin/xattr -c "$HELPER_DEST" 2>/dev/null || true

[[ -d "$CLI_DIR" ]] || /usr/bin/install -d -o root -g wheel -m 0755 "$CLI_DIR"
install_cli=1
if [[ -e "$CLI_DEST" || -L "$CLI_DEST" ]]; then
    if [[ -f "$CLI_DEST" && "$(signing_identifier "$CLI_DEST")" == "$CLI_ID" ]]; then
        rm -f "$CLI_DEST"   # our previous version (or a link to it)
    else
        # Never overwrite an unrelated program that happens to use the same name.
        info "Note: $CLI_DEST belongs to another program, so the ChargeGuard CLI was not installed there."
        info "      It is still available inside the app: $RES/chargeguard"
        install_cli=0
    fi
fi
if [[ $install_cli -eq 1 ]]; then
    info "Installing the command-line tool to $CLI_DEST"
    /usr/bin/install -o root -g wheel -m 0755 "$STAGE/cli" "$CLI_DEST"
    /usr/bin/xattr -c "$CLI_DEST" 2>/dev/null || true
fi

info "Installing the LaunchDaemon to $PLIST_DEST"
/usr/bin/install -o root -g wheel -m 0644 "$STAGE/helper.plist" "$PLIST_DEST"

/usr/bin/install -d -o root -g wheel -m 0755 "$SUPPORT_DIR"
/usr/bin/install -d -o root -g wheel -m 0755 "$LOG_DIR"

# --- Start ------------------------------------------------------------------------------

info "Starting the helper…"
# A previously disabled service cannot be bootstrapped, so enable it first.
/bin/launchctl enable "system/$LABEL"
if ! /bin/launchctl bootstrap system "$PLIST_DEST" 2>"$STAGE/bootstrap.err"; then
    # Most often "service already loaded" when bootout had not finished; retry once.
    /bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
    sleep 1
    /bin/launchctl bootstrap system "$PLIST_DEST" 2>"$STAGE/bootstrap.err" \
        || fail "launchctl bootstrap failed: $(tr '\n' ' ' < "$STAGE/bootstrap.err")"
fi
/bin/launchctl enable "system/$LABEL"
/bin/launchctl kickstart -k "system/$LABEL" || fail "launchctl kickstart failed."

started=0
for _ in $(seq 1 40); do
    if [[ -S "$SOCKET" ]]; then started=1; break; fi
    sleep 0.25
done

for plist in "${CONFLICTING_PLISTS[@]}"; do
    if [[ -e "$plist" ]]; then
        info ""
        info "Warning: AlDente's privileged helper is installed ($plist)."
        info "Two battery tools changing the same charging settings will interfere with each other."
        info "Quit AlDente and disable its helper (or uninstall it) while you use ChargeGuard."
        break
    fi
done

if [[ $started -ne 1 ]]; then
    info ""
    info "The helper was installed but did not open its socket within 10 seconds."
    info "Check $LOG_DIR/helper.log for details."
    exit 3
fi

info "ChargeGuard helper installed and running."
exit 0
