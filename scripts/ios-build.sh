#!/usr/bin/env bash
# Build Snuffle from the primary checkout at the latest main, so every build maps to one merged commit.
#   scripts/ios-build.sh device       Release build, installed and launched on the iPhone connected by cable
#   scripts/ios-build.sh testflight   archive and upload to App Store Connect; build number = commits on main
# Only when the owner asks to try a branch before it is merged, add --preview and run it from the branch's worktree:
# it builds that pushed branch instead, asking preview.snuffle.ai (server/README.md, Preview). Its build number is
# commits on main "." commits only on the branch, above every main build so far and below the next.
# Signing uses the Apple ID signed into Xcode. Unmerged work is otherwise tested in its worktree, not packaged.
set -euo pipefail

mode=${1:-device}
preview=${2:-}
case "$mode" in device | testflight) ;; *) mode=usage ;; esac
case "$preview" in "" | --preview) ;; *) mode=usage ;; esac
[ "$mode" != usage ] || { echo "usage: scripts/ios-build.sh [device|testflight] [--preview]" >&2; exit 2; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
primary=$(git -C "$here" worktree list --porcelain | awk 'NR == 1 { print $2 }')

if [ -n "$preview" ]; then
  root=$(git -C "$here" rev-parse --show-toplevel)
  [ "$root" != "$primary" ] || { echo "--preview builds a branch from its worktree; main builds without it." >&2; exit 2; }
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
  name="preview $build of $branch"
  out="$root/ios/build/preview"
  settings=(CURRENT_PROJECT_VERSION="$build" SNUFFLE_API_URL=https://preview.snuffle.ai)
  # Kept inside the worktree, so removing it takes the build along.
  derived=(-derivedDataPath "$out/release/DerivedData")
else
  bash "$here/sync-primary-checkout.sh"
  root=$primary
  build=$(git -C "$root" rev-list --count HEAD)
  name="main"
  out="$root/ios/build"
  settings=()
  derived=()
fi

cd "$root/ios"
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
  # Bash 3.2 (macOS) treats an empty array as unset under `set -u`, hence ${a[@]+"${a[@]}"}.
  xcodebuild build -quiet -project Snuffle.xcodeproj -scheme Snuffle -configuration Release \
    -destination "id=$udid" -derivedDataPath "$out/device" -allowProvisioningUpdates ${settings[@]+"${settings[@]}"}
  xcrun devicectl device install app -q --device "$udid" "$out/device/Build/Products/Release-iphoneos/Snuffle.app"
  echo "Installed $name $commit on $udid"
  # A locked phone refuses the launch; the install has already succeeded.
  xcrun devicectl device process launch -q --device "$udid" ai.snuffle.app >/dev/null 2>&1 \
    || echo "The phone is locked: unlock it and open Snuffle."
else
  archive="$out/release/$build"
  xcodebuild archive -quiet -project Snuffle.xcodeproj -scheme Snuffle -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive/Snuffle.xcarchive" -allowProvisioningUpdates \
    ${derived[@]+"${derived[@]}"} CURRENT_PROJECT_VERSION="$build" ${settings[@]+"${settings[@]}"}
  xcodebuild -exportArchive -quiet -archivePath "$archive/Snuffle.xcarchive" -exportOptionsPlist ExportOptions.plist \
    -exportPath "$archive/export" -allowProvisioningUpdates
  echo "Uploaded build $build ($name) $commit"
fi
