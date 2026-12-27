#!/bin/bash
# Finds what finished work left behind on this Mac: build folders and simulators.
#
#   scripts/clean-build-leftovers.sh            list them and their size; deletes nothing
#   scripts/clean-build-leftovers.sh --delete   delete what it lists
#
# It lists only things a build or a test run can make again:
#   - Xcode's build folder for an Orca checkout that no longer exists
#   - build/ in a worktree whose pull request is merged or closed, with no commits since
#   - turned-off simulators named "Orca ..." that nothing has used for
#     ORCA_KEEP_DAYS days (default 7), except "Orca Tests", which every thread shares.
#     Deleting one also deletes what was set up inside it, such as sign-ins.
#
# It never touches code, branches, worktrees, or a simulator that is on. Deleting
# takes the lock builds share, and stops if a build starts without it.

set -euo pipefail

delete=0
case "${1:-}" in
    "") ;;
    --delete) delete=1 ;;
    -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

# No build or test run starts while this deletes.
here="$(cd "$(dirname "$0")" && pwd)"
if [[ $delete -eq 1 && -z "${ORCA_BUILD_LOCK_HELD:-}" ]]; then
    exec "$here/one-build-at-a-time.sh" "$here/clean-build-leftovers.sh" --delete
fi

cd "$(git rev-parse --show-toplevel)"
keep_days="${ORCA_KEEP_DAYS:-7}"
derived="${ORCA_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData}"
devices="$HOME/Library/Developer/CoreSimulator/Devices"
total=0

size_mb() { du -sm "$1" 2>/dev/null | cut -f1; }

# A build started without the lock may be using any of these folders.
stop_if_building() {
    if pgrep -x xcodebuild >/dev/null; then
        echo "A build is running, so nothing more is deleted. Try again when it's done." >&2
        exit 1
    fi
}

# found <what it is> <folder> <check that it is still unused> <command that deletes it...>
# The check runs again right before deleting: measuring the size can take minutes.
found() {
    local what="$1" folder="$2" unused="$3" mb; shift 3
    mb="$(size_mb "$folder")" || mb=0
    printf '%6s MB  %s\n' "${mb:-?}" "$what"
    if [[ $delete -eq 1 ]]; then
        stop_if_building
        if ! "$unused"; then echo "           in use again, so kept" >&2; return 0; fi
        if ! "$@"; then echo "           couldn't delete it" >&2; return 0; fi
    fi
    total=$((total + ${mb:-0}))
}

if [[ $delete -eq 1 ]]; then stop_if_building; fi

checkout_gone() { [[ ! -e "$project" ]]; }
for folder in "$derived"/OrcaBrowser-*; do
    [[ -d "$folder" ]] || continue
    # Folders without the record of which checkout they belong to are left alone.
    project="$(plutil -extract WorkspacePath raw "$folder/info.plist" 2>/dev/null)" || continue
    [[ -n "$project" ]] && checkout_gone || continue
    found "Xcode build folder of a deleted checkout ($(basename "$(dirname "$project")"))" "$folder" checkout_gone rm -rf "$folder"
done

# Finished means the worktree is still at the exact commit its pull request ended
# with. A reused branch name, or work since the merge, has another commit. Open
# pull requests are asked for on their own, and a list that may be cut short
# counts as no answer.
limit=1000
if ! open="$(gh pr list --state open --limit $limit --json headRefName --jq '.[].headRefName')" \
    || ! finished="$(gh pr list --state all --limit $limit --json headRefName,headRefOid,state --jq '.[] | select(.state != "OPEN") | "\(.headRefOid) \(.headRefName)"')" \
    || [[ "$(grep -c . <<<"$open")" -ge $limit ]]; then
    echo "Couldn't ask GitHub which pull requests are done, so worktrees are skipped." >&2
    open=""; finished=""
fi
worktree_finished() {
    local branch commit tracked
    branch="$(git -C "$worktree" symbolic-ref --quiet --short HEAD)" || return 1
    commit="$(git -C "$worktree" rev-parse --verify --quiet HEAD)" || return 1
    if grep -qxF "$branch" <<<"$open"; then return 1; fi
    grep -qxF "$commit $branch" <<<"$finished" || return 1
    # Only a real folder that git ignores, never one that holds tracked files.
    [[ -d "$worktree/build" && ! -L "$worktree/build" ]] || return 1
    tracked="$(git -C "$worktree" ls-files build)" || return 1
    [[ -z "$tracked" ]] && git -C "$worktree" check-ignore -q build/
}
# Asks again about this one branch, whose pull request may have been reopened since.
worktree_still_finished() {
    local branch reopened
    branch="$(git -C "$worktree" symbolic-ref --quiet --short HEAD)" || return 1
    reopened="$(gh pr list --state open --head "$branch" --json number --jq length)" || return 1
    [[ "$reopened" == 0 ]] && worktree_finished
}
while IFS= read -r worktree; do
    [[ -d "$worktree/build" && "$worktree" != "$PWD" ]] || continue
    worktree_finished || continue
    found "build/ of finished branch $(git -C "$worktree" branch --show-current)" "$worktree/build" worktree_still_finished rm -rf "$worktree/build"
done < <(git worktree list --porcelain | sed -n 's/^worktree //p')

now="$(date +%s)"
# Days since the simulator was last on, by the newest of its own record and its files.
days_unused() {
    local record used
    record="$(plutil -extract lastUsedAt raw "$devices/$udid/device.plist" 2>/dev/null)" || return 1
    record="$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$record" +%s 2>/dev/null)" || return 1
    used="$({ echo "$record"; stat -f %m "$devices/$udid/device.plist" "$devices/$udid/data"; } 2>/dev/null | sort -n | tail -1)" || return 1
    echo $(( (now - used) / 86400 ))
}
# The simulators this may delete: turned off, and named like a thread's own.
candidates() {
    xcrun simctl list devices --json \
        | jq -r '.devices[][] | select((.name | startswith("Orca ")) and .name != "Orca Tests" and .state == "Shutdown") | [.udid, .name] | @tsv'
}
simulator_unused() {
    local days state
    days="$(days_unused)" && [[ $days -ge $keep_days ]] || return 1
    state="$(candidates)" || return 1
    grep -qxF "$udid"$'\t'"$name" <<<"$state"
}
while IFS=$'\t' read -r udid name; do
    [[ -n "$udid" && -d "$devices/$udid" ]] || continue
    days="$(days_unused)" && [[ $days -ge $keep_days ]] || continue
    found "simulator \"$name\", unused for $days days" "$devices/$udid" simulator_unused xcrun simctl delete "$udid"
done < <(candidates)

if [[ $total -eq 0 ]]; then echo "Nothing left behind."
elif [[ $delete -eq 1 ]]; then echo "Freed about $((total / 1024)) GB."
else echo "About $((total / 1024)) GB. Run again with --delete to delete these."; fi
