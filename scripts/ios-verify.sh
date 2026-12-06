#!/usr/bin/env bash
# Verify an iOS checkout with one warmed simulator. Run from a release or development worktree.
set -euo pipefail

usage() {
  echo 'Usage: scripts/ios-verify.sh quick [UI test name ...] | full [--purchases]' >&2
  exit 2
}

mode=${1:-}
case "$mode" in quick | full) shift ;; *) usage ;; esac
purchases=false
if [[ "$mode" == full && ${1:-} == --purchases ]]; then
  purchases=true
  shift
fi
if [[ "$mode" == full && $# -ne 0 ]]; then usage; fi

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root/ios"
args=(-only-testing:SnuffleTests)
if [[ "$purchases" == false ]]; then args+=(-skip-testing:SnuffleTests/ProStoreTests); fi
if [[ "$mode" == full ]]; then
  args+=(-only-testing:SnuffleUITests)
else
  cases=(
    testWelcomeOffersDemoAndConnect
    testRefreshCountsAndShowsCards
    testAskWaitsForConsent
    "$@"
  )
  seen=" "
  for name in "${cases[@]}"; do
    if [[ ! "$name" =~ ^test[A-Za-z0-9_]+$ ]] ||
      ! grep -Eq "^    func $name\\(" SnuffleUITests/SnuffleUITests.swift; then
      echo "Unknown UI test: $name" >&2
      exit 2
    fi
    if [[ "$seen" == *" $name "* ]]; then continue; fi
    args+=("-only-testing:SnuffleUITests/SnuffleUITests/$name")
    seen+="$name "
  done
fi

selection=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys

wanted = sys.argv[1]
runtimes = json.load(sys.stdin)["devices"]
devices = []
for runtime, group in runtimes.items():
    # Hosted runners can append a device suffix such as iPhone19 to the runtime ID.
    version = re.search(r"\.iOS-(27(?:-\d+)*)(?:-|$)", runtime)
    if version:
        number = tuple(map(int, version[1].split("-")))
        devices.extend((number, device) for device in group if device["name"].startswith("iPhone"))
if wanted:
    devices = [(version, d) for version, d in devices if d["udid"] == wanted]
else:
    devices = [(version, d) for version, d in devices if d["state"] == "Shutdown"]
    devices.sort(key=lambda entry: (entry[0], entry[1]["name"] == "iPhone 18 Pro"), reverse=True)
if not devices:
    sys.exit("No matching iOS 27 iPhone simulator. Pass an available UUID as SNUFFLE_SIMULATOR.")
d = devices[0][1]
print(d["udid"], d["state"])
' "${SNUFFLE_SIMULATOR:-}")
read -r device state <<< "$selection"
if [[ "$state" == Shutdown ]]; then
  trap 'xcrun simctl shutdown "$device" >/dev/null 2>&1 || true' EXIT
fi
xcrun simctl bootstatus "$device" -b

# CI's simulator has no photo library. Test with the site's public demo screenshots.
if [[ "${SNUFFLE_SEED_PHOTOS:-0}" == 1 ]]; then
  media=$(mktemp -d)
  trap 'rm -rf -- "$media"; if [[ "$state" == Shutdown ]]; then xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; fi' EXIT
  for file in "$root/site/public/media/"{en,zh-hans}/*.webp; do
    language=$(basename "$(dirname "$file")")
    sips -s format png "$file" --out "$media/$language-$(basename "$file" .webp).png" >/dev/null
  done
  xcrun simctl addmedia "$device" "$media/"*.png
fi

commit=$(git rev-parse HEAD)
result="$PWD/build/verification/$mode-$(date +%Y%m%d-%H%M%S)-$$.xcresult"
echo "Verifying $commit ($mode) on $device"
echo "Test results: $result"
mkdir -p "$(dirname "$result")"
xcodegen generate --quiet
xcodebuild test -project Snuffle.xcodeproj -scheme Snuffle -destination "id=$device" \
  -derivedDataPath "$PWD/build/verification/DerivedData" -resultBundlePath "$result" \
  -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 180 \
  -collect-test-diagnostics never COMPILER_INDEX_STORE_ENABLE=NO "${args[@]}"
python3 scripts/localization.py check --derived-data "$PWD/build/verification/DerivedData"
printf '\nVerified %s (%s)\n' "$commit" "$mode"
