#!/bin/bash
# Finds what finished work left behind on this Mac: build folders and simulators.
#
#   scripts/clean-build-leftovers.sh            list them and their size; deletes nothing
#   scripts/clean-build-leftovers.sh --delete   delete what it lists
#
# It lists only things a build or a test run can make again:
#   - Xcode's build folder for an Orca checkout that no longer exists
#   - build/ in a worktree whose pull request is merged or closed
#   - turned-off simulators named "Orca ..." that nothing has used for
#     ORCA_KEEP_DAYS days (default 7), except "Orca Tests", which every thread shares.
#     Deleting one also deletes what was set up inside it, such as sign-ins.
#
# It never touches code, branches, worktrees, or a simulator that is on.

set -euo pipefail

delete=0
case "${1:-}" in
    "") ;;
    --delete) delete=1 ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

cd "$(git rev-parse --show-toplevel)"
keep_days="${ORCA_KEEP_DAYS:-7}"
derived="${ORCA_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData}"
devices="$HOME/Library/Developer/CoreSimulator/Devices"
total=0

size_mb() { du -sm "$1" 2>/dev/null | cut -f1; }

# found <what it is> <folder> <command that deletes it...>
found() {
    local what="$1" folder="$2" mb; shift 2
    mb="$(size_mb "$folder")"
    total=$((total + ${mb:-0}))
    printf '%6s MB  %s\n' "${mb:-?}" "$what"
    if [[ $delete -eq 1 ]]; then "$@" || echo "           couldn't delete it" >&2; fi
}

# A build or test run may be using any of these folders.
if [[ $delete -eq 1 ]] && pgrep -x xcodebuild >/dev/null; then
    echo "A build is running. Try again when it's done." >&2
    exit 1
fi

for folder in "$derived"/OrcaBrowser-*; do
    [[ -d "$folder" ]] || continue
    # Folders without the record of which checkout they belong to are left alone.
    project="$(plutil -extract WorkspacePath raw "$folder/info.plist" 2>/dev/null)" || continue
    [[ -e "$project" ]] && continue
    found "Xcode build folder of a deleted checkout ($(basename "$(dirname "$project")"))" "$folder" rm -rf "$folder"
done

# One request for every branch. A branch with any open pull request is in use.
if ! prs="$(gh pr list --state all --limit 1000 --json headRefName,state --jq '.[] | "\(.state) \(.headRefName)"')"; then
    echo "Couldn't ask GitHub which pull requests are done, so worktrees are skipped." >&2
    prs=""
fi
while IFS= read -r worktree; do
    [[ -d "$worktree/build" && "$worktree" != "$PWD" ]] || continue
    branch="$(git -C "$worktree" symbolic-ref --quiet --short HEAD)" || continue
    grep -qxF "OPEN $branch" <<<"$prs" && continue
    grep -qxF -e "MERGED $branch" -e "CLOSED $branch" <<<"$prs" || continue
    # Only a folder git ignores: never one that holds tracked files.
    [[ -z "$(git -C "$worktree" ls-files build)" ]] || continue
    found "build/ of finished branch $branch" "$worktree/build" rm -rf "$worktree/build"
done < <(git worktree list --porcelain | sed -n 's/^worktree //p')

now="$(date +%s)"
while IFS=$'\t' read -r udid name; do
    [[ -n "$udid" && -d "$devices/$udid" ]] || continue
    # The log folder and data change whenever the simulator runs.
    used="$(stat -f %m "$devices/$udid/device.plist" "$devices/$udid/data" 2>/dev/null | sort -n | tail -1)"
    days=$(( (now - ${used:-$now}) / 86400 ))
    [[ $days -ge $keep_days ]] || continue
    found "simulator \"$name\", unused for $days days" "$devices/$udid" xcrun simctl delete "$udid"
done < <(xcrun simctl list devices --json \
    | jq -r '.devices[][] | select((.name | startswith("Orca ")) and .name != "Orca Tests" and .state == "Shutdown") | [.udid, .name] | @tsv')

if [[ $total -eq 0 ]]; then echo "Nothing left behind."
elif [[ $delete -eq 1 ]]; then echo "Freed about $((total / 1024)) GB."
else echo "About $((total / 1024)) GB. Run again with --delete to delete these."; fi
