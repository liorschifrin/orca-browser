#!/bin/bash
# Runs the app's tests on this Mac, one run at a time across all worktrees.
#
#   scripts/run-tests.sh TabSplitTests DestinationTests   just these suites
#   scripts/run-tests.sh TabSplitTests/someTest           just one test
#   scripts/run-tests.sh --all                            the full suite (CI runs it on every PR)
#
# Builds into this worktree's build/ folder, which ship-to-phone.sh uses too, so
# only the first run compiles everything, and even that reuses what another
# worktree already compiled (scripts/compile-cache.xcconfig). Every worktree tests
# on the same simulator, "Orca Tests". It is made on first use and turned off
# after each run.
#
# Prints the failures and the result; the whole log is in build/tests.log, so
# read that instead of running again. Waits while another build is going, so run
# it in the background or with a 10-minute timeout.
#
# Exit codes: xcodebuild's, 2 bad option, 75 another build never finished.

set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
SIMULATOR="Orca Tests"
SIMULATOR_TYPE="${ORCA_TEST_DEVICE_TYPE:-iPhone 17}"

only=()
names=()
all=0
for arg in "$@"; do
    case "$arg" in
        --all) all=1 ;;
        -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
        -*) echo "Unknown option: $arg" >&2; exit 2 ;;
        *)
            # Swift Testing needs () after a test's name, or it runs nothing and
            # passes. XCTest needs it left off.
            if [[ "$arg" == */* && "$arg" != *\) ]] \
                && ! grep -qE "class ${arg%%/*}: *XCTestCase" "$here"/../OrcaBrowserTests/*.swift; then
                arg="$arg()"
            fi
            names+=("$arg")
            only+=("-only-testing:OrcaBrowserTests/$arg") ;;
    esac
done
if [[ $all -eq 0 && ${#only[@]} -eq 0 ]]; then
    echo "Name the suites your change affects, or pass --all." >&2
    exit 2
fi
if [[ $all -eq 1 && ${#only[@]} -gt 0 ]]; then
    echo "Pass suites or --all, not both." >&2
    exit 2
fi

# From here on this Mac is ours, the simulator included.
if [[ -z "${ORCA_BUILD_LOCK_HELD:-}" ]]; then exec "$here/one-build-at-a-time.sh" "$here/run-tests.sh" "$@"; fi

cd "$(git rev-parse --show-toplevel)"
mkdir -p build
log="$PWD/build/tests.log"
results="$PWD/build/Tests.xcresult"
rm -rf "$results"

find_simulator() {
    xcrun simctl list devices available --json \
        | jq -r --arg name "$SIMULATOR" '[.devices[][] | select(.name == $name)][0].udid // empty'
}
simulator="$(find_simulator)"
if [[ -z "$simulator" ]]; then simulator="$(xcrun simctl create "$SIMULATOR" "$SIMULATOR_TYPE")"; fi
trap 'xcrun simctl shutdown "$simulator" >/dev/null 2>&1 || true' EXIT

code=0
xcodebuild test \
    -project OrcaBrowser.xcodeproj \
    -scheme OrcaBrowser \
    -configuration Debug \
    -destination "id=$simulator" \
    -derivedDataPath build \
    -xcconfig scripts/compile-cache.xcconfig \
    -resultBundlePath "$results" \
    -parallel-testing-enabled NO \
    -skipPackagePluginValidation \
    -onlyUsePackageVersionsFromResolvedFile \
    ${only[@]+"${only[@]}"} \
    CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
    >"$log" 2>&1 || code=$?

# Not every "error:": the app's own system log is full of harmless ones.
grep -E '\.swift:[0-9]+(:[0-9]+)?: error: |^(xcodebuild: |ld: )?error: |✘ Test .*recorded an issue' "$log" | sort -u | head -40 || true
grep -E '[✔✘] Test run with|Executed [0-9]+ tests?,|\*\* (TEST|BUILD) [A-Z ]+\*\*' "$log" | tail -3 || true
# A misspelled name matches nothing, which xcodebuild calls a success.
if [[ $code -eq 0 ]] && ! grep -qE '✔ Test run with [1-9]|Executed [1-9][0-9]* tests?,' "$log"; then
    echo "No tests ran. Check the names: ${names[*]-}" >&2
    code=1
fi
# Nor does it say when only one of several names matches nothing.
if [[ $code -eq 0 && ${#names[@]} -gt 0 ]]; then
    ran="$(xcrun xcresulttool get test-results tests --path "$results" \
        | jq -r '.. | objects | select(.nodeType == "Test Case" and .result != "Skipped") | .nodeIdentifier // empty')" || ran=""
    for name in "${names[@]}"; do
        # XCTest names come back with () added.
        if ! awk -v name="${name%()}" '{ sub(/\(\)$/, "") } $0 == name || index($0, name "/") == 1 { found = 1 } END { exit !found }' <<<"$ran"; then
            echo "Nothing ran for $name. Check the name." >&2
            code=1
        fi
    done
fi
echo "Full log: $log"
exit "$code"
