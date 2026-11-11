#!/bin/bash
# Runs the ChargeGuard helper in dry-run mode as the current user, for development.
#
#   scripts/dryrun.sh [--seconds N] [--scratch-path DIR] [--keep]
#
# Dry run reads the real battery and SMC but never writes SMC keys or changes Low Power Mode.
# The socket, settings and logs live in a temporary directory (CHARGEGUARD_SOCKET,
# CHARGEGUARD_SUPPORT_DIR, CHARGEGUARD_LOG_DIR), so nothing under /Library or /var/run is
# touched and no root rights are needed. While it runs, the CLI is pointed at it and
# `chargeguard status` is shown; use the printed export line to try other commands from
# another terminal. --keep leaves the temporary directory in place afterwards.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

RUN_SECONDS=30
SCRATCH=""
KEEP=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --seconds) [[ $# -ge 2 ]] || { echo "error: --seconds needs a value" >&2; exit 2; }; RUN_SECONDS="$2"; shift 2 ;;
        --scratch-path) [[ $# -ge 2 ]] || { echo "error: --scratch-path needs a value" >&2; exit 2; }; SCRATCH="$2"; shift 2 ;;
        --keep) KEEP=1; shift ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "error: unknown option '$1'" >&2; exit 2 ;;
    esac
done
[[ "$RUN_SECONDS" =~ ^[0-9]+$ && "$RUN_SECONDS" -ge 1 ]] || { echo "error: --seconds must be a positive whole number" >&2; exit 2; }

SWIFT_ARGS=()
if [[ -n "$SCRATCH" ]]; then SWIFT_ARGS+=(--scratch-path "$SCRATCH"); fi

echo "==> Building the helper and CLI (debug)"
swift build ${SWIFT_ARGS[@]+"${SWIFT_ARGS[@]}"} --product chargeguard-helper
swift build ${SWIFT_ARGS[@]+"${SWIFT_ARGS[@]}"} --product chargeguard
BIN="$(swift build ${SWIFT_ARGS[@]+"${SWIFT_ARGS[@]}"} --show-bin-path)"

# Unix socket paths are limited to 104 bytes, so keep the temp dir short.
TMP_BASE="${TMPDIR:-/tmp}"
TMP_DIR="$(mktemp -d "${TMP_BASE%/}/cg-dryrun.XXXXXX")"
export CHARGEGUARD_SOCKET="$TMP_DIR/helper.sock"
export CHARGEGUARD_SUPPORT_DIR="$TMP_DIR/support"
export CHARGEGUARD_LOG_DIR="$TMP_DIR/logs"
mkdir -p "$CHARGEGUARD_SUPPORT_DIR" "$CHARGEGUARD_LOG_DIR"

HELPER_PID=""
cleanup() {
    # Only ever stop the helper this script started.
    if [[ -n "$HELPER_PID" ]] && kill -0 "$HELPER_PID" 2>/dev/null; then
        kill -TERM "$HELPER_PID" 2>/dev/null || true
        wait "$HELPER_PID" 2>/dev/null || true
    fi
    if [[ $KEEP -eq 1 ]]; then
        echo "Kept $TMP_DIR"
    else
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "==> Starting chargeguard-helper --dry-run for ${RUN_SECONDS}s (temp dir: $TMP_DIR)"
"$BIN/chargeguard-helper" --dry-run --verbose --run-seconds "$RUN_SECONDS" &
HELPER_PID=$!

for _ in $(seq 1 40); do
    [[ -S "$CHARGEGUARD_SOCKET" ]] && break
    kill -0 "$HELPER_PID" 2>/dev/null || break
    sleep 0.25
done

if [[ -S "$CHARGEGUARD_SOCKET" ]]; then
    echo
    echo "==> chargeguard status (against the dry-run helper)"
    "$BIN/chargeguard" status || true
    echo
    echo "Try more commands from another terminal while it runs:"
    echo "  export CHARGEGUARD_SOCKET=\"$CHARGEGUARD_SOCKET\""
    echo "  \"$BIN/chargeguard\" limit 70"
    echo
else
    echo "warning: the helper did not open its socket (it may have exited early; see its output above)." >&2
fi

wait "$HELPER_PID" || true
HELPER_PID=""
echo "==> Dry run finished"
