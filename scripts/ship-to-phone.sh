#!/bin/bash
# Builds this checkout and installs it on your iPhone, without opening Xcode.
#
#   scripts/ship-to-phone.sh --label "two to four words"
#                                         build this branch into a test slot
#   scripts/ship-to-phone.sh --main       after a merge: update main from GitHub and rebuild
#                                         the regular Orca Browser app (no visible stamp),
#                                         from any worktree. Its what's-new panel lists the
#                                         commits since the last main build, or your
#                                         --changed/--test lines
#   scripts/ship-to-phone.sh --as-main    install THIS branch over the regular Orca Browser app
#                                         (with a visible "as-main" stamp and what's-new panel)
#                                         instead of a test slot. Temporary: --main puts main back.
#                                         Pass --changed/--test. Exits 4 if another branch holds
#                                         the regular app; --main refuses the same way.
#   scripts/ship-to-phone.sh --release    free this branch's test slot (after merging)
#   scripts/ship-to-phone.sh --takeover N replace whatever is in slot N (ask the user first)
#   scripts/ship-to-phone.sh --status     show who holds each slot
#
# There are two test slots, "Orca 1" and "Orca 2" (bundle IDs ending .dev1 and
# .dev2), next to the regular app. A branch keeps its slot across rebuilds, so
# two branches in flight never overwrite each other. When both slots are taken
# the script stops and says who holds them.
#
# Nothing here touches tracked files. The slot name, bundle ID, icon (the
# AppIconDev1/2 sets in the asset catalog) and commit stamp are passed to xcodebuild as build settings, so a build from Xcode (or
# the code on GitHub) looks the same as before.
#
# Other options:
#   --label "words"     what the branch is about, shown under the slot in the
#                       app (kept for later builds; defaults to the branch name)
#   --changed "line"    what this build changes (repeatable)
#   --test "line"       what to try, only when it isn't obvious from the changes
#                       (repeatable). The app shows both in a
#                       panel the first time this build opens, and when its
#                       stamp is held. Pass them on every build: notes are not kept.
#   --thread ID         your T3 Code thread id: the panel gets an "Open Thread in
#                       T3 Code" row linking to t3code://threads/<environment>/<id>
#   --build-only        build but don't install
#   --configuration X   Debug (default) or Release
#   --device X          device name or UDID (default: the connected iPhone)
#   --ipad              build to the iPad instead of the iPhone (only when the thread
#                       is about the iPad, or the user asks)
#
# Before building it checks that Xcode can sign and that the phone answers,
# connecting through RoamRun when the phone is on another network. See
# docs/phone-connection.md. Exit codes: 1 build failed, 2 bad option, 3 both slots
# held or the slot was taken over during the build, 4 regular app held, 5 signing,
# 6 phone unreachable or it refused the install.

set -euo pipefail

SLOT_COUNT=2
BASE_ID="com.liorschifrin.OrcaBrowser"
SLOTS_DIR="${ORCA_SLOTS_DIR:-$HOME/.orca-slots}"
RECENT_UPDATES=5
ROAMRUN="${ORCA_ROAMRUN:-/Applications/RoamRun.app/Contents/MacOS/RoamRun}"
ROAMRUN_DEVICE="${ORCA_ROAMRUN_DEVICE:-iPhone}"
PROFILES_DIR="${ORCA_PROFILES_DIR:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
# This Mac's T3 Code environment, for thread links (t3_environment_read shows it).
T3_ENVIRONMENT_ID="${ORCA_T3_ENVIRONMENT_ID:-a42a529c-33c0-4e18-bacb-574b2bbe4c42}"

run_id="$$-$(date +%s)"

mode=ship
configuration=Debug
device="${ORCA_DEVICE:-}"
device_type=iPhone
label=""
takeover=""
changed=()
tests=()
older=()
notes_heading=""
new_count=0
thread=""
build_only=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --main) mode=main ;;
        --as-main) mode=asmain ;;
        --release) mode=release ;;
        --status) mode=status ;;
        --queue-check) mode=queuecheck ;;
        --build-only) build_only=1 ;;
        --configuration) configuration="$2"; shift ;;
        --device) device="$2"; shift ;;
        --ipad) device_type=iPad ;;
        --label) label="$2"; shift ;;
        --takeover) takeover="$2"; shift ;;
        --changed) changed+=("$2"); shift ;;
        --test) tests+=("$2"); shift ;;
        --thread) thread="$2"; shift ;;
        -h|--help) sed -n '2,50p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

root="$(git rev-parse --show-toplevel)"
caller_root="$root"
caller_branch="$(git symbolic-ref --quiet --short HEAD || basename "$root")"
if [[ "$mode" == main ]]; then
    # Build in whichever checkout has main, so this works from any worktree.
    root="$(git worktree list --porcelain \
        | awk '/^worktree /{ p = substr($0, 10) } /^branch refs\/heads\/main$/{ print p; exit }')"
    if [[ -z "$root" ]]; then
        echo "No checkout has main checked out." >&2
        exit 1
    fi
    cd "$root"
    if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
        echo "The main checkout ($root) has uncommitted changes; not building them into the main app." >&2
        exit 1
    fi
    # Pick up merged pull requests. If this can't fast-forward, build local main as it is.
    git fetch --quiet origin main && git merge --ff-only --quiet origin/main \
        || echo "Couldn't update main from GitHub; building local main as it is." >&2
fi
cd "$root"
branch="$(git symbolic-ref --quiet --short HEAD || basename "$root")"
branch_label="${branch#t3/}"
commit="$(git rev-parse --short=7 HEAD)"
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    commit="$commit*"
fi

mkdir -p "$SLOTS_DIR"

# Up to four words: a branch named like "fix-page-safe-area" reads fine, and a
# hash-named branch falls back to its latest commit message.
default_label() {
    local text="$branch_label"
    [[ "$text" =~ ^[0-9a-f]{8}$ ]] && text="$(git log -1 --format=%s)"
    echo "$text" | tr '_-' '  ' | awk '{ for (i = 1; i <= NF && i <= 4; i++) printf "%s%s", $i, (i < NF && i < 4 ? " " : ""); print "" }'
}

# Prints one line per update on main, newest first: the title of each pull
# request, from squash commits ("Title (#12)") and "Merge pull request" commits.
# Older commits made directly on main or merged as plain branches are skipped.
list_updates() {
    local sha subject range="${1:-HEAD}"
    while IFS=$'\t' read -r sha subject; do
        if [[ "$subject" =~ ^(.+)\ \(#[0-9]+\)$ ]]; then
            echo "${BASH_REMATCH[1]}"
        elif [[ "$subject" == "Merge pull request #"* ]]; then
            git log -1 --format=%b "$sha" | sed -n '/./{p;q;}'
        fi
    done < <(git log --first-parent --format=$'%H\t%s' "$range")
}

# Sets the build ID and the what's-new notes (from --changed and --test) for the app.
add_notes_settings() {
    settings+=("ORCA_BUILD_ID=$(date +%s)")
    if [[ ${#changed[@]} -gt 0 || ${#tests[@]} -gt 0 || -n "$thread" ]]; then
        local notes_json thread_url=""
        [[ -n "$thread" ]] && thread_url="t3code://threads/$T3_ENVIRONMENT_ID/$thread"
        notes_json="$(jq -cn \
            --argjson c "$(json_array ${changed[@]+"${changed[@]}"})" \
            --argjson t "$(json_array ${tests[@]+"${tests[@]}"})" \
            --argjson m "$(json_array ${older[@]+"${older[@]}"})" \
            --arg heading "$notes_heading" \
            --argjson n "$new_count" \
            --arg thread "$thread_url" \
            '{changed: $c, test: $t}
             + (if ($m | length) == 0 then {} else {more: $m} end)
             + (if $heading == "" then {} else {heading: $heading} end)
             + (if $n == 0 then {} else {newCount: $n} end)
             + (if $thread == "" then {} else {thread: $thread} end)')"
        settings+=("ORCA_BUILD_NOTES=$(printf '%s' "$notes_json" | base64 | tr -d '\n')")
        return 0
    fi
    return 1
}

json_array() {
    if [[ $# -eq 0 ]]; then echo '[]'; else printf '%s\n' "$@" | jq -R . | jq -cs .; fi
}

slot_file() { echo "$SLOTS_DIR/$1"; }
slot_field() { grep "^$2=" "$(slot_file "$1")" 2>/dev/null | head -1 | cut -d= -f2- || true; }

with_lock() {
    local tries=0
    until mkdir "$SLOTS_DIR/.lock" 2>/dev/null; do
        tries=$((tries + 1))
        if [[ $tries -gt 100 ]]; then
            echo "Slot lock $SLOTS_DIR/.lock is stuck; remove it if no other build is running." >&2
            exit 1
        fi
        sleep 0.1
    done
    trap 'rmdir "$SLOTS_DIR/.lock" 2>/dev/null || true' EXIT
}

# A slot is stale when its worktree or branch no longer exists.
slot_is_stale() {
    local n="$1" w b
    [[ -f "$(slot_file "$n")" ]] || return 1
    w="$(slot_field "$n" worktree)"; b="$(slot_field "$n" branch)"
    [[ ! -d "$w" ]] && return 0
    git -C "$w" show-ref --verify --quiet "refs/heads/$b" || return 0
    return 1
}

# Best effort: a slot whose branch has a merged or closed pull request is free.
slot_pr_is_done() {
    local state
    command -v gh >/dev/null || return 1
    state="$(gh pr view "$(slot_field "$1" branch)" --json state --jq .state 2>/dev/null || true)"
    [[ "$state" == MERGED || "$state" == CLOSED ]]
}

# The regular app is held while a branch's --as-main build is on it, which
# --as-main records in main-holder. The hold lasts while that branch is in flight.
main_hold_is_active() {
    [[ -f "$(slot_file main-holder)" ]] || return 1
    [[ -n "$(slot_field main-holder released)" ]] && return 1
    slot_is_stale main-holder && return 1
    slot_pr_is_done main-holder && return 1
    return 0
}

# True if another checkout holds the regular app.
main_held_by_other() {
    main_hold_is_active || return 1
    [[ "$(slot_field main-holder worktree)" == "$caller_root" && "$(slot_field main-holder branch)" == "$caller_branch" ]] && return 1
    return 0
}

# --main and --as-main both install the regular app, so they take turns from
# checking the hold through installing.
acquire_main_lock() {
    local tries=0
    until mkdir "$SLOTS_DIR/.main-lock" 2>/dev/null; do
        tries=$((tries + 1))
        if [[ $tries -gt 600 ]]; then
            echo "Another main build seems stuck; remove $SLOTS_DIR/.main-lock if none is running." >&2
            exit 1
        fi
        sleep 0.5
    done
    trap 'rmdir "$SLOTS_DIR/.main-lock" 2>/dev/null || true' EXIT
}

lock_main() {
    acquire_main_lock
    if main_held_by_other; then refuse_main_held; fi
}

refuse_main_held() {
    local f=main-holder built
    built="$(slot_field $f built_epoch)"
    echo "The regular Orca Browser app is holding $(slot_field $f branch) \"$(slot_field $f label)\" for testing (last built $(format_age $(( $(date +%s) - ${built:-0} ))) ago). Not overwriting it." >&2
    echo "Report this to the user and let them decide. It frees when that branch's PR is merged or closed, or when it runs --main." >&2
    exit 4
}

# "5m", "3h" or "2d" for a number of seconds.
format_age() {
    local s="$1"
    if [[ $s -lt 3600 ]]; then echo "$((s / 60))m"
    elif [[ $s -lt 86400 ]]; then echo "$((s / 3600))h"
    else echo "$((s / 86400))d"; fi
}

print_status() {
    local n built built_ago
    for n in $(seq 1 "$SLOT_COUNT"); do
        if [[ -f "$(slot_file "$n")" ]]; then
            built="$(slot_field "$n" built_epoch)"
            if [[ -n "$built" ]]; then built_ago="$(format_age $(( $(date +%s) - built ))) ago"; else built_ago="at an unknown time"; fi
            echo "Orca $n  \"$(slot_field "$n" label)\"  $(slot_field "$n" branch) @ $(slot_field "$n" commit)  last built $built_ago  ($(slot_field "$n" worktree))"
        else
            echo "Orca $n  free"
        fi
    done
    if main_hold_is_active; then
        built="$(slot_field main-holder built_epoch)"
        echo "Orca Browser  testing \"$(slot_field main-holder label)\"  $(slot_field main-holder branch) @ $(slot_field main-holder commit)  last built $(format_age $(( $(date +%s) - ${built:-0} ))) ago  ($(slot_field main-holder worktree))"
    elif [[ -f "$(slot_file main-holder)" ]]; then
        echo "Orca Browser  free (still has $(slot_field main-holder branch)'s build, which is no longer held; --main puts main back)"
    else
        echo "Orca Browser  main"
    fi
}

find_slot_for_this_checkout() {
    local n
    for n in $(seq 1 "$SLOT_COUNT"); do
        [[ -f "$(slot_file "$n")" ]] || continue
        if [[ "$(slot_field "$n" worktree)" == "$root" && "$(slot_field "$n" branch)" == "$branch" ]]; then
            echo "$n"; return 0
        fi
    done
    return 1
}

claim_slot() {
    local n
    if n="$(find_slot_for_this_checkout)"; then echo "$n"; return 0; fi
    for n in $(seq 1 "$SLOT_COUNT"); do
        if slot_is_stale "$n"; then rm -f "$(slot_file "$n")"; fi
    done
    for n in $(seq 1 "$SLOT_COUNT"); do
        [[ -f "$(slot_file "$n")" ]] || { write_slot "$n"; echo "$n"; return 0; }
    done
    for n in $(seq 1 "$SLOT_COUNT"); do
        if slot_pr_is_done "$n"; then write_slot "$n"; echo "$n"; return 0; fi
    done
    return 1
}

write_slot() {
    cat > "$SLOTS_DIR/.new-$run_id" <<EOF
branch=$branch
worktree=$root
commit=$commit
label=$label
built_epoch=$(date +%s)
run=$run_id
EOF
    mv "$SLOTS_DIR/.new-$run_id" "$(slot_file "$1")"
}

# Marks slot $1 as being built by this run, so an earlier run of the same branch
# that fails meanwhile doesn't give it back.
stamp_run() {
    grep -v '^run=' "$(slot_file "$1")" > "$SLOTS_DIR/.new-$run_id"
    echo "run=$run_id" >> "$SLOTS_DIR/.new-$run_id"
    mv "$SLOTS_DIR/.new-$run_id" "$(slot_file "$1")"
}

# True if this branch could build into a slot now without taking one over.
slot_available() {
    local n
    if find_slot_for_this_checkout >/dev/null; then return 0; fi
    for n in $(seq 1 "$SLOT_COUNT"); do
        if [[ ! -f "$(slot_file "$n")" ]] || slot_is_stale "$n" || slot_pr_is_done "$n"; then return 0; fi
    done
    return 1
}

refuse_full() {
    echo "All $SLOT_COUNT test slots are in use, so nothing was built. Not overwriting another branch's build:" >&2
    print_status >&2
    echo "Report this to the user and let them decide. Don't take a slot unasked. If they say to," >&2
    echo "run again with --takeover N (the other branch's next build will pick a new slot)." >&2
    exit 3
}

# Stops a build from going over the slot's new holder.
require_slot() {
    if [[ "$mode" != ship || "$(find_slot_for_this_checkout)" == "$slot" ]]; then return 0; fi
    echo "This branch lost Orca $slot while it was building, so it wasn't installed. Slots now:" >&2
    print_status >&2
    exit 3
}

# Puts slot $1 back as it was before this build, unless it has been claimed since
# or its old holder has moved to another slot.
restore_slot() {
    local n="$1" other old="$slot_backup/$1"
    [[ -f "$old" && ! -f "$(slot_file "$n")" ]] || return 0
    for other in $(seq 1 "$SLOT_COUNT"); do
        if [[ -f "$(slot_file "$other")" \
              && "$(slot_field "$other" worktree)" == "$(grep '^worktree=' "$old" | cut -d= -f2-)" \
              && "$(slot_field "$other" branch)" == "$(grep '^branch=' "$old" | cut -d= -f2-)" ]]; then
            return 0
        fi
    done
    cp "$old" "$(slot_file "$n")"
}

# Runs on exit until the install succeeds: a slot shouldn't be held for a build
# that didn't reach the phone.
give_back_slot() {
    local code=$?
    # A lock that stays stuck ends the subshell, not this function. The lock is
    # removed by hand because bash 3.2 ignores traps set inside an EXIT trap.
    (
        with_lock
        if [[ "$(find_slot_for_this_checkout)" == "$slot" && "$(slot_field "$slot" run)" == "$run_id" ]]; then
            rm -f "$(slot_file "$slot")"
            restore_slot "$slot"
            if [[ -n "$previous_slot" ]]; then restore_slot "$previous_slot"; fi
            if [[ "$previous_slot" != "$slot" ]]; then
                echo "This build didn't go through, so this branch gave back Orca $slot." >&2
            fi
        fi
        rmdir "$SLOTS_DIR/.lock"
    ) || true
    rm -rf "$slot_backup"
    exit "$code"
}

# True only when Xcode's account list is there and empty.
xcode_signed_out() {
    local accounts filled='\([^)]'
    accounts="$(defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists 2>/dev/null | tr -d '[:space:]')" || return 1
    [[ -n "$accounts" && ! "$accounts" =~ $filled ]]
}

# True if an unexpired profile for bundle ID $1 is on this Mac, so Xcode can sign
# without an account.
has_profile() {
    local file plist id expires now
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    for file in "$PROFILES_DIR"/*.mobileprovision; do
        [[ -f "$file" ]] || continue
        plist="$(security cms -D -i "$file" 2>/dev/null)" || continue
        id="$(plutil -extract Entitlements.application-identifier raw - <<<"$plist" 2>/dev/null)" || continue
        expires="$(plutil -extract ExpirationDate raw - <<<"$plist" 2>/dev/null)" || continue
        # The identifier starts with the team ID.
        if [[ "${id#*.}" == "$1" && "$expires" > "$now" ]]; then return 0; fi
    done
    return 1
}

refuse_signed_out() {
    echo "Xcode can't sign $bundle_id because it is signed out. This isn't a problem with the code or the phone." >&2
    echo "Ask the user to sign in on the Mac: Xcode > Settings > Accounts > +. Then build again." >&2
    exit 5
}

# Asks Xcode to build for destination $1, with any more options after it.
build_app() {
    local destination="$1"; shift
    xcodebuild \
        -project OrcaBrowser.xcodeproj \
        -scheme OrcaBrowser \
        -configuration "$configuration" \
        -destination "$destination" \
        -derivedDataPath "$derived" \
        -skipPackagePluginValidation \
        -allowProvisioningUpdates "$@" \
        ${settings[@]+"${settings[@]}"} \
        build >"$log" 2>&1
}

# Asks $device for its details, which also opens an idle Wi-Fi link. devicectl
# succeeds even when the device is away, so read the state it reports.
phone_answers() {
    local details state udid
    details="$(mktemp)"
    xcrun devicectl device info details --device "$device" --timeout 30 --json-output "$details" >/dev/null 2>&1 || true
    state="$(jq -r '.result.connectionProperties.tunnelState // empty' "$details" 2>/dev/null || true)"
    udid="$(jq -r '.result.hardwareProperties.udid // empty' "$details" 2>/dev/null || true)"
    rm -f "$details"
    if [[ -n "$udid" ]]; then device="$udid"; fi
    [[ "$state" == connected ]]
}

# True if RoamRun knows $device, so it can carry the connection over Tailscale.
roamrun_has_device() {
    [[ -x "$ROAMRUN" ]] || return 1
    [[ "$("$ROAMRUN" devices --json 2>/dev/null | jq -r --arg n "$ROAMRUN_DEVICE" \
        '.[] | select(.name == $n) | .udid // empty' 2>/dev/null || true)" == "$device" ]]
}

# Makes sure $device answers, bridging it with RoamRun if it isn't on this network.
reach_phone() {
    local stuck
    if phone_answers; then return 0; fi
    roamrun_has_device || return 1
    echo "The phone isn't answering directly. Connecting through RoamRun (up to 2 minutes)..." >&2
    # A bridge that failed waits up to 10 minutes between tries. Starting it again
    # tries now. Leave one the RoamRun app runs: "up" takes that over by itself.
    stuck="$("$ROAMRUN" status "$ROAMRUN_DEVICE" --json 2>/dev/null \
        | jq -r '.[0] | select(.state == "error" and ((.owner // "") | startswith("roamrun CLI"))) | .state' 2>/dev/null || true)"
    if [[ -n "$stuck" ]]; then "$ROAMRUN" down "$ROAMRUN_DEVICE" >/dev/null 2>&1 || true; fi
    # Both exit 0 when the phone is bridged or on this Wi-Fi.
    "$ROAMRUN" up "$ROAMRUN_DEVICE" -d >/dev/null 2>&1 || true
    "$ROAMRUN" status "$ROAMRUN_DEVICE" --wait 45 --json >/dev/null 2>&1 || true
    phone_answers
}

refuse_unreachable() {
    local problem=""
    echo "Can't reach the $device_type." >&2
    if roamrun_has_device; then
        problem="$("$ROAMRUN" doctor "$ROAMRUN_DEVICE" --json 2>/dev/null \
            | jq -r '[.checks[] | select(.result == "fail")][0] | select(. != null) | "RoamRun says: \(.message). \(.fix // "")"' 2>/dev/null || true)"
    fi
    if [[ -n "$problem" ]]; then echo "$problem" >&2; fi
    echo "Ask the user to unlock it and check it's on Wi-Fi, or plug it in. More: docs/phone-connection.md" >&2
    if xcode_signed_out; then
        echo "Xcode is also signed out, which blocks any app whose 7-day profile has expired: Xcode > Settings > Accounts > +." >&2
    fi
    exit 6
}

install_app() { xcrun devicectl device install app --device "$device" "$app" >>"$log" 2>&1; }

case "$mode" in
    queuecheck)
        # Readiness probe for the queue: do not reserve or replace a slot.
        with_lock
        if slot_available; then exit 0; fi
        exit 3
        ;;
    status)
        print_status
        exit 0
        ;;
    release)
        with_lock
        if n="$(find_slot_for_this_checkout)"; then
            rm -f "$(slot_file "$n")"
            echo "Released Orca $n (it stays installed on the phone until another branch overwrites it)."
        else
            echo "$branch holds no slot."
        fi
        rmdir "$SLOTS_DIR/.lock" 2>/dev/null || true
        trap - EXIT
        acquire_main_lock
        if [[ -f "$(slot_file main-holder)" && "$(slot_field main-holder worktree)" == "$root" && "$(slot_field main-holder branch)" == "$branch" ]]; then
            echo "released=1" >> "$(slot_file main-holder)"
            echo "Released the regular app (it keeps this build on the phone until --main rebuilds it)."
        fi
        exit 0
        ;;
esac

# A full house needs the user's decision, so say so before involving the phone.
# Both are checked again, with the lock held, when the slot or the app is claimed.
if [[ "$mode" == ship ]]; then
    if [[ -z "$takeover" ]] && ! slot_available; then refuse_full; fi
elif main_held_by_other; then
    refuse_main_held
fi

# Find the device and make sure it answers before spending a minute on a build.
if [[ $build_only -eq 0 ]]; then
    if [[ -z "$device" ]]; then
        listing="$(mktemp)"
        xcrun devicectl list devices --json-output "$listing" >/dev/null 2>&1 || true
        # Prefer one that's connected; an idle or distant one lists as disconnected
        # or unavailable until something asks for it.
        for states in '["connected"]' null; do
            device="$(jq -r --arg dt "$device_type" --argjson states "$states" '.result.devices[]?
                | select(.hardwareProperties.reality == "physical"
                         and .hardwareProperties.deviceType == $dt
                         and .connectionProperties.pairingState == "paired")
                | select($states == null or (.connectionProperties.tunnelState | IN($states[])))
                | .hardwareProperties.udid' "$listing" 2>/dev/null || true)"
            if [[ -n "$device" ]]; then break; fi
        done
        rm -f "$listing"
        if [[ -z "$device" ]]; then
            echo "No $device_type is paired with this Mac." >&2
            exit 6
        elif [[ "$(grep -c . <<<"$device")" -gt 1 ]]; then
            echo "More than one $device_type is paired. Pass --device." >&2
            exit 2
        fi
    fi
    reach_phone || refuse_unreachable
fi

settings=()
if [[ "$mode" == main ]]; then
    slot_name=main
    bundle_id="$BASE_ID"
    lock_main

    # No notes given: show the latest 5 updates, with the rest behind a
    # "more" button, unless nothing new has landed since the last main build.
    main_state="$SLOTS_DIR/main"
    last_main="$(grep '^commit=' "$main_state" 2>/dev/null | cut -d= -f2- || true)"
    if [[ ${#changed[@]} -eq 0 && ${#tests[@]} -eq 0 ]]; then
        if [[ "$last_main" != "$(git rev-parse HEAD)" ]]; then
            while IFS= read -r line; do
                [[ -z "$line" ]] && continue
                if [[ ${#changed[@]} -lt $RECENT_UPDATES ]]; then changed+=("$line"); else older+=("$line"); fi
            done < <(list_updates)
            notes_heading="Recent updates"
            # The updates since the last main build are the new ones; the rest are earlier.
            if [[ -n "$last_main" ]] && git cat-file -e "$last_main^{commit}" 2>/dev/null; then
                new_count="$(list_updates "$last_main..HEAD" | grep -c . || true)"
            else
                new_count=1
            fi
        fi
    fi
    settings+=("ORCA_BUILD_SLOT=main" "ORCA_BUILD_COMMIT=$commit" "ORCA_BUILD_LABEL=What's new")
    add_notes_settings || echo "Nothing new on main since the last main build, so no what's-new panel." >&2
elif [[ "$mode" == asmain ]]; then
    # This branch in the regular app: same bundle ID and icon as main, so the
    # test uses the real app and its data. The slot is "as-main", not "main",
    # so the app shows the stamp (main's is invisible) and the notes panel.
    slot_name=as-main
    bundle_id="$BASE_ID"
    [[ -n "$label" ]] || label="$(default_label)"
    lock_main
    settings+=("ORCA_BUILD_SLOT=as-main" "ORCA_BUILD_COMMIT=$commit" "ORCA_BUILD_LABEL=$label")
    add_notes_settings || echo "No --changed or --test notes given, so the app won't show a what's-new panel for this build." >&2
    echo "Installing this branch over the regular Orca Browser app. Run --main afterwards to put main back." >&2
else
    with_lock
    slot_backup="$(mktemp -d)"
    for n in $(seq 1 "$SLOT_COUNT"); do
        if [[ -f "$(slot_file "$n")" ]]; then cp "$(slot_file "$n")" "$slot_backup/$n"; fi
    done
    previous_slot="$(find_slot_for_this_checkout || true)"
    if [[ -z "$label" ]]; then
        if existing="$(find_slot_for_this_checkout)"; then label="$(slot_field "$existing" label)"; fi
        [[ -n "$label" ]] || label="$(default_label)"
    fi
    if [[ -n "$takeover" ]]; then
        if ! [[ "$takeover" =~ ^[0-9]+$ ]] || [[ "$takeover" -lt 1 || "$takeover" -gt $SLOT_COUNT ]]; then
            echo "--takeover takes a slot number from 1 to $SLOT_COUNT." >&2
            exit 2
        fi
        # Give up any slot this branch already holds, then take the requested one.
        if existing="$(find_slot_for_this_checkout)"; then rm -f "$(slot_file "$existing")"; fi
        if [[ -f "$(slot_file "$takeover")" ]]; then
            echo "Taking over Orca $takeover from $(slot_field "$takeover" branch) ($(slot_field "$takeover" label))."
        fi
        write_slot "$takeover"
        slot="$takeover"
    elif ! slot="$(claim_slot)"; then
        refuse_full
    fi
    stamp_run "$slot"
    slot_name="dev $slot"
    bundle_id="$BASE_ID.dev$slot"
    settings+=("PRODUCT_BUNDLE_IDENTIFIER=$bundle_id" "INFOPLIST_KEY_CFBundleDisplayName=Orca $slot" "ASSETCATALOG_COMPILER_APPICON_NAME=AppIconDev$slot")
    settings+=("ORCA_BUILD_SLOT=$slot_name" "ORCA_BUILD_COMMIT=$commit" "ORCA_BUILD_LABEL=$label")
    add_notes_settings || echo "No --changed or --test notes given, so the app won't show a what's-new panel for this build." >&2

    # Slot claimed: the rest can run without holding the lock.
    rmdir "$SLOTS_DIR/.lock" 2>/dev/null || true
    trap give_back_slot EXIT
fi

if xcode_signed_out && ! has_profile "$bundle_id"; then refuse_signed_out; fi

derived="$root/build"
log="$derived/ship-to-phone.log"
mkdir -p "$derived"
echo "Building $branch @ $commit as $slot_name ($configuration)..."
built=1
build_app 'generic/platform=iOS' || built=0
if [[ $built -eq 0 && -n "$device" ]] && grep -q "team has no devices" "$log"; then
    # Apple forgot the phone (seen after signing in again). Building for the phone
    # itself lets Xcode register it with the team.
    echo "Apple has no device registered for this team. Building once more to register this one..." >&2
    built=1
    build_app "id=$device" -allowProvisioningDeviceRegistration || built=0
fi
if [[ $built -eq 0 ]]; then
    grep -E "error:|BUILD FAILED" "$log" | head -20 >&2 || true
    echo "Build failed. Full log: $log" >&2
    if grep -qE "error: (No Account|Your session has expired)" "$log"; then refuse_signed_out; fi
    if grep -qE "error: (No profiles for|No signing certificate|Communication with Apple failed)" "$log"; then
        if xcode_signed_out; then refuse_signed_out; fi
        echo "Xcode is signed in but couldn't get what it needs to sign. This isn't a problem with the code; the errors above say what's missing." >&2
        exit 5
    fi
    exit 1
fi

app="$derived/Build/Products/$configuration-iphoneos/OrcaBrowser.app"
if [[ $build_only -eq 1 ]]; then
    echo "Built $app"
    if [[ "$mode" == ship ]]; then trap - EXIT; rm -rf "$slot_backup"; fi
else
    echo "Installing on the phone..."
    # The link can drop while the build runs, or in the middle of the install.
    reach_phone || refuse_unreachable
    require_slot
    if ! install_app; then
        echo "The install failed. Checking the connection and trying once more..." >&2
        reach_phone || refuse_unreachable
        require_slot
        install_app || {
            tail -15 "$log" >&2
            echo "The build is fine, but the install failed twice. Is the phone unlocked? Log: $log" >&2
            exit 6
        }
    fi
    # It's on the phone, so the slot is this branch's to keep.
    if [[ "$mode" == ship ]]; then trap - EXIT; rm -rf "$slot_backup"; fi
    xcrun devicectl device process launch --device "$device" --terminate-existing "$bundle_id" >>"$log" 2>&1 \
        || echo "Installed, but couldn't launch it (phone locked?). Open it by hand."
    echo "Done: $slot_name ($branch_label @ $commit) is on the phone."
    if [[ "$mode" == main ]]; then
        printf 'commit=%s\nbuilt_epoch=%s\n' "$(git rev-parse HEAD)" "$(date +%s)" > "$main_state"
        rm -f "$(slot_file main-holder)"
    elif [[ "$mode" == asmain ]]; then
        write_slot main-holder
    fi
fi

# Remember what's in the slot, so --status and other branches can see it.
if [[ "$mode" == ship ]]; then
    with_lock
    if [[ "$(find_slot_for_this_checkout)" == "$slot" ]]; then
        write_slot "$slot"
    else
        echo "Another branch took Orca $slot during the install, so its next build replaces this one." >&2
    fi
fi
