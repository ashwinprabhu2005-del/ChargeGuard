#!/bin/bash
# Installs (or updates) the ChargeGuard root helper from an app bundle.
#
#   install-helper.sh /path/to/ChargeGuard.app
#
# Must run as root. The ChargeGuard app runs it through the standard macOS administrator
# prompt; you can also run it yourself with sudo. It:
#   1. checks that the argument is a ChargeGuard.app bundle with a signed helper and CLI,
#   2. stops a previously installed helper and waits until launchd has unloaded it,
#   3. resets the charging controls to the macOS defaults (`chargeguard restore-defaults`),
#      which clears anything a crashed helper left behind,
#   4. installs the helper, the `chargeguard` CLI and the LaunchDaemon plist. This script
#      writes the plist itself; the copy in the bundle is only for reference,
#   5. creates the support and log directories,
#   6. starts the helper with launchctl and waits until it answers a status request.
# If a step fails after the old helper was stopped, the installed LaunchDaemon is started
# again. If that is not possible, the charging controls are left at the macOS defaults.
#
# The signing-identifier check in step 1 is a sanity check, not proof of origin: an ad-hoc
# signature can carry any identifier. Pinning a Developer ID Team ID would make it one. The
# ChargeGuard app therefore never runs this script from its own (possibly user-writable)
# bundle: it copies the bundle into a root-only temporary folder, verifies that copy against
# the running app's code hash and runs the script from there, so "$RES" below may be a
# temporary path such as /private/tmp/chargeguard-run.XXXXXX/ChargeGuard.app.
#
# Exit status: 0 installed and running, 1 installation failed, 2 invalid invocation or
# bundle, 3 installed but the helper did not answer within START_TIMEOUT seconds.
set -euo pipefail

# `do shell script` runs with a minimal environment; use absolute tools and a fixed PATH.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
umask 022

LABEL="com.chargeguard.helper"
HELPER_DIR="/Library/PrivilegedHelperTools"
HELPER_DEST="$HELPER_DIR/com.chargeguard.helper"
LAUNCHD_DIR="/Library/LaunchDaemons"
PLIST_DEST="$LAUNCHD_DIR/com.chargeguard.helper.plist"
CLI_DIR="/usr/local/bin"
CLI_DEST="$CLI_DIR/chargeguard"
SUPPORT_DIR="/Library/Application Support/ChargeGuard"
LOG_DIR="/Library/Logs/ChargeGuard"
SOCKET="/var/run/com.chargeguard.helper.sock"
TMP_ROOT="/tmp"
HELPER_ID="com.chargeguard.helper"
CLI_ID="com.chargeguard.cli"
LAUNCHCTL="/bin/launchctl"
CODESIGN="/usr/bin/codesign"
INSTALL="/usr/bin/install"
# launchd sends SIGKILL this many seconds after SIGTERM (LaunchDaemon ExitTimeOut). The helper
# restores the macOS defaults on SIGTERM, so give it time to finish before it is killed.
EXIT_TIMEOUT=30
# How long to wait for launchd to unload the old helper. This must be longer than EXIT_TIMEOUT.
UNLOAD_TIMEOUT=40
# How long to wait for the new helper to answer.
START_TIMEOUT=15
# helper.log is appended to by launchd and never rotated while the helper runs; when it is
# larger than this at install time, it is moved to helper.log.1.
LOG_ROTATE_BYTES=5242880

info() { printf '%s\n' "$*"; }
fail() { printf 'ChargeGuard helper installation failed: %s\n' "$1" >&2; exit "${2:-1}"; }

usage() {
    printf 'Usage: %s /path/to/ChargeGuard.app\n' "$(basename "$0")" >&2
    exit 2
}

job_loaded() { "$LAUNCHCTL" print "system/$LABEL" >/dev/null 2>&1; }

# wait_unloaded SECONDS: waits until launchd no longer knows the job. Fails on timeout.
wait_unloaded() {
    local deadline=$((SECONDS + $1))
    while job_loaded; do
        (( SECONDS < deadline )) || return 1
        sleep 0.25
    done
}

# The LaunchDaemon definition. The content is fixed, so a modified bundle cannot add Program,
# EnvironmentVariables, UserName or other keys to what launchd runs as root.
# Resources/com.chargeguard.helper.plist must match it (Tests/PackagingTests checks this).
write_launchd_plist() {
    cat > "$1" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$HELPER_DEST</string>
		<string>--daemon</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>5</integer>
	<key>ExitTimeOut</key>
	<integer>$EXIT_TIMEOUT</integer>
	<key>StandardOutPath</key>
	<string>$LOG_DIR/helper.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG_DIR/helper.log</string>
</dict>
</plist>
EOF
}

# --- Validation -------------------------------------------------------------------------

[[ $# -eq 1 ]] || usage
[[ "$(id -u)" -eq 0 ]] || fail "this script must run as root (the app asks for an administrator password)." 2

APP_ARG="${1%/}"
[[ "$APP_ARG" == *.app ]] || fail "'$APP_ARG' is not an application bundle (.app)." 2
[[ -d "$APP_ARG" && ! -L "$APP_ARG" ]] || fail "'$APP_ARG' does not exist or is a symbolic link." 2
APP="$(cd "$APP_ARG" && pwd -P)"
RES="$APP/Contents/Resources"
for item in chargeguard-helper chargeguard; do
    [[ -f "$RES/$item" && ! -L "$RES/$item" ]] || fail "'$APP' does not contain Contents/Resources/$item." 2
done

# Work on root-owned copies so the files cannot change between checking and installing.
STAGE="$(mktemp -d "$TMP_ROOT/chargeguard-install.XXXXXX")"
OLD_STOPPED=0   # 1 once a previously loaded helper has been booted out
NEW_LOADED=0    # 1 once the new LaunchDaemon is loaded

# If something fails after the old helper was stopped, try to leave a running helper (the
# installed LaunchDaemon, old or new), or else the macOS defaults. Never leave nothing.
recover() {
    set +e
    if job_loaded; then
        info "A ChargeGuard helper is still loaded (it may still be stopping); try again in a minute." >&2
        return
    fi
    if [[ -f "$PLIST_DEST" ]] && "$LAUNCHCTL" bootstrap system "$PLIST_DEST" 2>/dev/null; then
        info "The installed ChargeGuard helper was started again." >&2
        return
    fi
    if "$STAGE/cli" restore-defaults >/dev/null 2>&1; then
        info "No ChargeGuard helper is running; charging is back at the macOS defaults." >&2
    else
        info "No ChargeGuard helper is running and the charging controls could not be reset." >&2
        info "Restart the Mac if the battery does not charge or the Mac runs from battery while plugged in." >&2
    fi
}

finish() {
    local status=$?
    trap - EXIT
    if [[ $status -gt 3 ]]; then
        # A command failed under `set -e`; its own message is above. Keep the documented codes.
        printf 'ChargeGuard helper installation failed (a step exited with status %s).\n' "$status" >&2
        status=1
    fi
    if [[ $status -ne 0 && $OLD_STOPPED -eq 1 && $NEW_LOADED -eq 0 ]]; then
        recover
    fi
    rm -rf "$STAGE"
    exit "$status"
}
trap finish EXIT

cp "$RES/chargeguard-helper" "$STAGE/helper"
cp "$RES/chargeguard" "$STAGE/cli"
# The staged CLI is run below; a quarantine attribute copied from a downloaded app would block it.
/usr/bin/xattr -c "$STAGE/helper" "$STAGE/cli" 2>/dev/null || true

signing_identifier() {
    "$CODESIGN" --display --verbose=1 "$1" 2>&1 | sed -n 's/^Identifier=//p' || true
}
"$CODESIGN" --verify --strict "$STAGE/helper" 2>/dev/null || fail "the bundled helper's code signature is invalid." 2
[[ "$(signing_identifier "$STAGE/helper")" == "$HELPER_ID" ]] || fail "the bundled helper is not the ChargeGuard helper ($HELPER_ID)." 2
"$CODESIGN" --verify --strict "$STAGE/cli" 2>/dev/null || fail "the bundled CLI's code signature is invalid." 2
[[ "$(signing_identifier "$STAGE/cli")" == "$CLI_ID" ]] || fail "the bundled CLI is not the ChargeGuard CLI ($CLI_ID)." 2

write_launchd_plist "$STAGE/helper.plist"
/usr/bin/plutil -lint -s "$STAGE/helper.plist" || fail "could not write the LaunchDaemon plist."

# --- Stop the previous helper -----------------------------------------------------------

if job_loaded; then
    info "Stopping the running ChargeGuard helper…"
    OLD_STOPPED=1
    # bootout sends SIGTERM; the helper restores default charging before it exits. bootout
    # may return before the job is gone, so wait for launchd to unload it, and do not touch
    # any file until it has.
    "$LAUNCHCTL" bootout "system/$LABEL" 2>/dev/null || true
    wait_unloaded "$UNLOAD_TIMEOUT" \
        || fail "the running helper did not stop within $UNLOAD_TIMEOUT seconds; nothing was changed. Try again, or restart the Mac."
fi
rm -f "$SOCKET"

# Clear anything a crashed helper left behind (for example the adapter input still off).
# This is not fatal: the new helper sets every control itself when it starts.
info "Resetting the charging controls to the macOS defaults…"
if ! "$STAGE/cli" restore-defaults | sed 's/^/  /'; then
    info "  Note: the macOS defaults could not be confirmed; the new helper sets the controls itself."
fi

# --- Install files ----------------------------------------------------------------------

info "Installing the helper to $HELPER_DEST"
[[ -d "$HELPER_DIR" ]] || "$INSTALL" -d -o root -g wheel -m 0755 "$HELPER_DIR"
"$INSTALL" -o root -g wheel -m 0755 "$STAGE/helper" "$HELPER_DEST"
/usr/bin/xattr -c "$HELPER_DEST" 2>/dev/null || true

[[ -d "$CLI_DIR" ]] || "$INSTALL" -d -o root -g wheel -m 0755 "$CLI_DIR"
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
    "$INSTALL" -o root -g wheel -m 0755 "$STAGE/cli" "$CLI_DEST"
    /usr/bin/xattr -c "$CLI_DEST" 2>/dev/null || true
fi

info "Installing the LaunchDaemon to $PLIST_DEST"
"$INSTALL" -o root -g wheel -m 0644 "$STAGE/helper.plist" "$PLIST_DEST"

"$INSTALL" -d -o root -g wheel -m 0755 "$SUPPORT_DIR"
"$INSTALL" -d -o root -g wheel -m 0755 "$LOG_DIR"

# No helper is running now, so nothing has helper.log open: start a large one afresh.
LOG_FILE="$LOG_DIR/helper.log"
if [[ -f "$LOG_FILE" && ! -L "$LOG_FILE" ]] && (( $(stat -f %z "$LOG_FILE") > LOG_ROTATE_BYTES )); then
    mv -f "$LOG_FILE" "$LOG_FILE.1"
    info "Moved the old helper log to $LOG_FILE.1"
fi

# --- Start ------------------------------------------------------------------------------

info "Starting the helper…"
# A previously disabled service cannot be bootstrapped, so enable it first. RunAtLoad starts
# the helper as soon as it is bootstrapped; no kickstart is needed (kickstart -k would kill
# that first instance and start a second one).
"$LAUNCHCTL" enable "system/$LABEL"
if ! "$LAUNCHCTL" bootstrap system "$PLIST_DEST" 2>"$STAGE/bootstrap.err"; then
    # Usually "5: Input/output error" because an instance was still being unloaded: wait for
    # launchd to finish, then retry once.
    "$LAUNCHCTL" bootout "system/$LABEL" 2>/dev/null || true
    wait_unloaded "$UNLOAD_TIMEOUT" || true
    "$LAUNCHCTL" bootstrap system "$PLIST_DEST" 2>"$STAGE/bootstrap.err" \
        || fail "launchctl bootstrap failed: $(tr '\n' ' ' < "$STAGE/bootstrap.err")"
fi
NEW_LOADED=1

# The helper is up when it answers a status request over its socket (an existing socket
# file alone may be stale, or belong to a helper that crashes right after binding).
answered=0
deadline=$((SECONDS + START_TIMEOUT))
while (( SECONDS <= deadline )); do
    if "$STAGE/cli" status >/dev/null 2>&1; then answered=1; break; fi
    sleep 0.25
done

for plist in "$LAUNCHD_DIR/com.apphousekitchen.aldente-pro.helper.plist" \
             "$LAUNCHD_DIR/com.apphousekitchen.aldente.helper.plist"; do
    if [[ -e "$plist" ]]; then
        info ""
        info "Warning: AlDente's privileged helper is installed ($plist)."
        info "Two battery tools changing the same charging settings will interfere with each other."
        info "Quit AlDente and disable its helper (or uninstall it) while you use ChargeGuard."
        break
    fi
done

if [[ $answered -ne 1 ]]; then
    printf '\nThe helper was installed but did not answer within %s seconds.\n' "$START_TIMEOUT" >&2
    printf 'Check %s/helper.log for details.\n' "$LOG_DIR" >&2
    exit 3
fi

info "ChargeGuard helper installed and running."
exit 0
