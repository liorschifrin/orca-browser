#!/bin/bash
# Packages this checkout as an .ipa to share with other people on appdrop.app.
#
#   scripts/share-appdrop.sh              build build/appdrop/OrcaBrowser.ipa; nothing is uploaded
#   scripts/share-appdrop.sh --upload     build, then publish it. Anyone with the link can install it,
#                                         so ask the user first. The first upload makes a link; later
#                                         ones update the newest link made from this Mac. People who
#                                         installed it get the update when they reopen the link, or by
#                                         itself while AppDrop's VPN is on.
#
# Other options:
#   --new-link       with --upload: make a separate link instead of updating one
#   --label "words"  name shown on the link, to tell builds apart (default: the branch name)
#
# The .ipa is an unsigned Release build: AppDrop re-signs it with each person's
# own Apple Account, so no certificate of yours is used. It has no test slot or
# build stamp, and doesn't touch the slots or anything on your phone.
#
# The link's private update key is kept by the AppDrop CLI in ~/.appdrop.

set -euo pipefail

# AppDrop is in alpha; read a newer version's changes before raising this.
APPDROP_CLI="appdrop@0.14.1"
BUNDLE_ID="com.liorschifrin.OrcaBrowser"
ORIGIN="${APPDROP_ORIGIN:-https://appdrop.app}"
ORIGIN="${ORIGIN%/}"

upload=0
new_link=0
label=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --upload) upload=1 ;;
        --new-link) new_link=1 ;;
        --label) label="${2:-}"; shift
            # Without this, "--label --new-link" would update a link instead of making one.
            if [[ -z "$label" || "$label" == -* ]]; then echo "--label needs a value." >&2; exit 2; fi ;;
        -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

cd "$(git rev-parse --show-toplevel)"
head="$(git rev-parse HEAD)"
commit="${head:0:7}"
# Untracked files count even if git is set to hide them: Xcode builds any file in OrcaBrowser/.
changes="$(git status --porcelain --untracked-files=all)"
[[ -n "$label" ]] || label="$(git symbolic-ref --quiet --short HEAD || echo "$commit")"
if [[ -n "$changes" ]]; then
    if [[ $upload -eq 1 ]]; then
        echo "Commit your changes first, so the shared build matches a commit." >&2
        exit 1
    fi
    commit="$commit*"
fi

out="$PWD/build/appdrop"
ipa="$out/OrcaBrowser.ipa"
log="$out/build.log"
app="$out/DerivedData/Build/Products/Release-iphoneos/OrcaBrowser.app"
mkdir -p "$out"
# Two runs in one checkout would package each other's app.
if ! mkdir "$out/.lock" 2>/dev/null; then
    echo "Another share build is running here. If not, remove $out/.lock and try again." >&2
    exit 1
fi
trap 'rmdir "$out/.lock" 2>/dev/null || true' EXIT
rm -rf "$ipa" "$out/Payload" "$app"

# AppDrop refuses an update that reuses a build number, so use the time.
build_number="$(date +%s)"
echo "Building $label @ $commit (Release, build $build_number)..." >&2
if ! scripts/one-build-at-a-time.sh xcodebuild build \
    -project OrcaBrowser.xcodeproj -scheme OrcaBrowser -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out/DerivedData" \
    -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
    "PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID" "CURRENT_PROJECT_VERSION=$build_number" \
    >"$log" 2>&1; then
    grep -E '(^|[[:space:]])error:' "$log" >&2 || tail -20 "$log" >&2
    echo "Build failed; full log: $log" >&2
    exit 1
fi

# An .ipa is a zip with the app inside a Payload folder.
mkdir "$out/Payload"
ditto "$app" "$out/Payload/OrcaBrowser.app"
# Debug symbols hold this Mac's folder paths, user name included.
xcrun strip -S "$out/Payload/OrcaBrowser.app/OrcaBrowser"
(cd "$out" && zip -qry -X "$ipa" Payload)
rm -rf "$out/Payload"
echo "Built $ipa ($(du -h "$ipa" | cut -f1 | tr -d ' '))" >&2

if [[ $upload -eq 0 ]]; then
    echo "Not uploaded. To publish it, run again with --upload." >&2
    exit 0
fi

# The build takes a while, so make sure nothing changed under it.
changes="$(git status --porcelain --untracked-files=all)"
if [[ -n "$changes" || "$(git rev-parse HEAD)" != "$head" ]]; then
    echo "The checkout changed during the build. Not uploaded; commit and run again." >&2
    exit 1
fi

args=("$ipa" --label "$label" --origin "$ORIGIN")
drops="${APPDROP_HOME:-$HOME/.appdrop}/drops.json"
if [[ $new_link -eq 0 && -f "$drops" ]]; then
    # Only a plain share link on this server: the CLI sends the link's private
    # key to ORIGIN, and an update link would print that key here.
    link="$(jq -r --arg id "$BUNDLE_ID" --arg base "$ORIGIN/d/" \
        '[.[] | select(.bundleId == $id and ((.url // "") | startswith($base)
                       and (ltrimstr($base) | test("^[a-z0-9]{10}$"))))]
         | sort_by(.savedAt) | last | .url // empty' "$drops")"
    if [[ -n "$link" ]]; then
        echo "Updating $link" >&2
        args+=(--update "$link")
    fi
fi
# Prints only the share link on stdout; never the private update link.
npx --yes "$APPDROP_CLI" "${args[@]}"
