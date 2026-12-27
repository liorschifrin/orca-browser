#!/bin/bash
# Runs a command once no other Orca build or test run is going on this Mac.
#
#   scripts/one-build-at-a-time.sh xcodebuild build ...
#
# One build already uses every core. Two at once take far longer than one after
# the other, and tests that wait for a page to load start to fail. All worktrees
# share the lock, and it frees itself if the command crashes or is stopped.
#
# Waits up to ORCA_BUILD_WAIT seconds (default 1800), then exits 75 without
# running anything. Otherwise it exits with the command's own code.

set -euo pipefail

if [[ $# -eq 0 ]]; then awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 2; fi

# Already inside the lock (a script that takes it calling another that does).
if [[ -n "${ORCA_BUILD_LOCK_HELD:-}" ]]; then exec "$@"; fi

slots="${ORCA_SLOTS_DIR:-$HOME/.orca-slots}"
lock="$slots/xcodebuild.lock"
wait="${ORCA_BUILD_WAIT:-1800}"
mkdir -p "$slots"

# The lock file says who holds it, for the message below. It is read only as a hint.
if ! lockf -s -k -t 0 "$lock" true; then
    echo "Waiting for another build on this Mac: $(cat "$lock" 2>/dev/null || true)" >&2
fi
export ORCA_BUILD_LOCK_HELD=1
code=0
# `state` holds "pid" once the lock was reached, which also tells "never ran" from
# a command that itself exits 75, and "run" until this script is told to stop.
state="$(mktemp -d)"
touch "$state/run"
trap 'rm -rf "$state"' EXIT
# The inner shell gives the command a process group of its own. To stop, it ends
# that whole group and keeps the lock until the last of it is gone, so the next
# build never starts beside the remains of this one.
# lockf gets its own group too: closing the terminal or Ctrl-C signals this script's
# whole group, and would otherwise end lockf, and with it the lock, too early.
set -m
lockf -s -k -t "$wait" "$lock" bash -c '
    lock="$1" state="$2"
    shift 2
    set -m
    stop() {
        trap "" TERM
        group="$!"
        if [[ -n "$group" ]]; then
            kill -TERM -- "-$group" 2>/dev/null
            for ((i = 0; i < 300; i++)); do
                kill -0 -- "-$group" 2>/dev/null || exit 143
                sleep 0.1
            done
            kill -KILL -- "-$group" 2>/dev/null
        fi
        exit 143
    }
    trap stop TERM
    # Told to stop just as the lock came free: "run", or the whole folder, is gone.
    echo "$$" 2>/dev/null > "$state/pid" || exit 143
    if [[ ! -e "$state/run" ]]; then exit 143; fi
    printf "%s since %s (pid %s)" "$PWD" "$(date +%H:%M)" "$$" > "$lock"
    "$@" </dev/null &
    set +m  # or it reports the finished job
    wait "$!"' _ "$lock" "$state" "$@" </dev/null &
child=$!
set +m
# Stopping this script stops the build, or stops waiting for a turn. Otherwise
# it would build later with nobody looking.
stop() {
    trap '' TERM INT HUP
    rm -f "$state/run"
    if [[ -s "$state/pid" ]]; then kill -TERM "$(cat "$state/pid")" 2>/dev/null || true
    else kill "$child" 2>/dev/null || true; fi
    wait "$child" 2>/dev/null || true
    exit 143
}
trap stop TERM INT HUP
wait "$child" || code=$?
if [[ ! -s "$state/pid" ]]; then
    echo "Another build has held this Mac for over $wait seconds, so nothing ran: $(cat "$lock" 2>/dev/null || true)" >&2
    exit 75
fi
exit "$code"
