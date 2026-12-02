#!/usr/bin/env bash
# Build Snuffle from the primary checkout at the latest main, so every build maps to one merged commit.
#   scripts/ios-build.sh device       Release build, installed and launched on the iPhone connected by cable
#   scripts/ios-build.sh testflight   archive and upload to App Store Connect; build number = commits on main
#   scripts/ios-build.sh preview      only when the owner asks to try a branch: run from its worktree, uploads that
#                                     pushed branch to TestFlight asking preview.snuffle.ai (server/README.md,
#                                     Preview); build number = commits on main "." commits only on the branch, above
#                                     every main build so far and below the next
# Signing uses the Apple ID signed into Xcode. Unmerged work is tested in its worktree, not packaged.
set -euo pipefail

mode=${1:-device}
case "$mode" in device | testflight | preview) ;; *) echo "usage: scripts/ios-build.sh [device|testflight|preview]" >&2; exit 2 ;; esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
primary=$(git -C "$here" worktree list --porcelain | awk 'NR == 1 { print $2 }')

if [ "$mode" = preview ]; then
  root=$(git -C "$here" rev-parse --show-toplevel)
  [ "$root" != "$primary" ] || { echo "preview builds a branch from its worktree; main goes through testflight." >&2; exit 2; }
  cd "$root"
  [ -z "$(git status --porcelain)" ] || { echo "Commit first: a preview build maps to one pushed commit." >&2; exit 1; }
  git fetch -q origin
  branch=$(git rev-parse --abbrev-ref HEAD)
  [ "$(git rev-parse HEAD)" = "$(git rev-parse -q --verify "origin/$branch" || true)" ] \
    || { echo "Push $branch first: a preview build maps to one pushed commit." >&2; exit 1; }
  build="$(git rev-list --count origin/main).$(git rev-list --count origin/main..HEAD)"
  curl -fsS -o /dev/null -X POST -H "X-Snuffle-Install: $(uuidgen | tr 'A-Z' 'a-z')" -H "X-Snuffle-Build: ${build%%.*}" \
    -H "Content-Type: application/json" -d '{}' https://preview.snuffle.ai/api/v1/attest/challenge \
    || { echo "preview.snuffle.ai does not answer: run the Deploy workflow on $branch first." >&2; exit 1; }
  commit=$(git rev-parse --short HEAD)
  out="$root/ios/build/preview/$build"
  cd ios
  xcodegen generate --quiet
  xcodebuild archive -quiet -project Snuffle.xcodeproj -scheme Snuffle -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$out/Snuffle.xcarchive" -derivedDataPath "$out/DerivedData" \
    -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$build" SNUFFLE_API_URL=https://preview.snuffle.ai
  xcodebuild -exportArchive -quiet -archivePath "$out/Snuffle.xcarchive" -exportOptionsPlist ExportOptions.plist \
    -exportPath "$out/export" -allowProvisioningUpdates
  rm -rf "$out/DerivedData"
  echo "Uploaded preview build $build from $branch $commit (asks preview.snuffle.ai)"
  exit 0
fi

bash "$here/sync-primary-checkout.sh"
cd "$primary/ios"
commit=$(git rev-parse --short HEAD)
xcodegen generate --quiet

if [ "$mode" = device ]; then
  list=$(mktemp)
  trap 'rm -f "$list"' EXIT
  xcrun devicectl list devices -q --json-output "$list"
  udid=$(python3 -c '
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    h, c = d["hardwareProperties"], d["connectionProperties"]
    if h.get("reality") == "physical" and h.get("deviceType") == "iPhone" and c.get("transportType") == "wired":
        print(h["udid"]); break
' "$list")
  [ -n "$udid" ] || { echo "No iPhone connected by cable." >&2; exit 1; }
  xcodebuild build -quiet -project Snuffle.xcodeproj -scheme Snuffle -configuration Release \
    -destination "id=$udid" -derivedDataPath "$primary/ios/build/device" -allowProvisioningUpdates
  xcrun devicectl device install app -q --device "$udid" "$primary/ios/build/device/Build/Products/Release-iphoneos/Snuffle.app"
  echo "Installed main $commit on $udid"
  # A locked phone refuses the launch; the install has already succeeded.
  xcrun devicectl device process launch -q --device "$udid" ai.snuffle.app >/dev/null 2>&1 \
    || echo "The phone is locked: unlock it and open Snuffle."
else
  build=$(git rev-list --count HEAD)
  out="$primary/ios/build/release/$build"
  xcodebuild archive -quiet -project Snuffle.xcodeproj -scheme Snuffle -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$out/Snuffle.xcarchive" -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$build"
  xcodebuild -exportArchive -quiet -archivePath "$out/Snuffle.xcarchive" -exportOptionsPlist ExportOptions.plist \
    -exportPath "$out/export" -allowProvisioningUpdates
  echo "Uploaded build $build from main $commit"
fi
