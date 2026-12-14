#!/bin/bash
# Turns the app screenshots in SCREENS/<language>/ into the site's images, copies the platform
# logos, and renders each language's social preview card (1200 × 630). Rerun after a new capture.
# Usage: ./scripts/media.sh [--cards-only] [lang ...]   (default: every language). Needs cwebp (brew install webp), Google Chrome and
# python3 with Pillow.
set -euo pipefail
cd "$(dirname "$0")/.."
cards_only=false
if [[ ${1:-} == --cards-only ]]; then cards_only=true; shift; fi
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
langs=("$@")
if [ ${#langs[@]} -eq 0 ]; then
  read -r -a langs <<< "$(node --input-type=module -e 'import { languages } from "./src/copy.mjs"; console.log(languages.map((l) => l.code).join(" "))')"
fi
lower() { echo "$1" | tr '[:upper:]' '[:lower:]'; }

if ! "$cards_only"; then
  screens=${SCREENS:?Set SCREENS to the absolute path to the website PNGs (see site/README.md)}
  # Alt text keys double as the manifest for each locale.
  for lang in "${langs[@]}"; do
    dir="public/media/$(lower "$lang")"
    mkdir -p "$dir"
    read -r -a names <<< "$(node -e 'console.log(Object.keys(require(process.argv[1]).alt).join(" "))' "./src/i18n/$lang.json")"
    for name in "${names[@]}"; do
      src="$screens/$lang/$name.png"
      [ -f "$src" ] || { echo "missing $src" >&2; exit 1; }
      cwebp -quiet -q 85 -m 6 -sharp_yuv -resize 900 0 "$src" -o "$dir/$name.webp"
    done
  done

  mkdir -p public/media/logos
  for logo in posthog revenuecat stripe github linear; do cp "../marketing/app-store/logos/$logo.svg" public/media/logos/; done
  for logo in appstore googleplay; do
    cwebp -quiet -q 90 -resize 128 0 "../marketing/app-store/logos/$logo.png" -o "public/media/logos/$logo.webp"
  done
fi

# Social cards: written by build.mjs from the site's own CSS and fonts, photographed by headless Chrome.
node build.mjs --og >/dev/null
shots=$(mktemp -d "$PWD/.og/shots.XXXXXX")
trap 'rm -rf "$shots" .og' EXIT
mkdir -p public/media/og
for lang in "${langs[@]}"; do
  code=$(lower "$lang")
  # Each Chrome needs its own profile to run side by side.
  "$chrome" --headless=new --hide-scrollbars --force-device-scale-factor=1 --window-size=1200,630 --user-data-dir="$shots/profile-$code" \
    --virtual-time-budget=8000 --screenshot="$shots/$code.png" "file://$PWD/.og/$code.html" >/dev/null 2>&1 &
done
wait
for lang in "${langs[@]}"; do
  code=$(lower "$lang")
  python3 -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).convert("RGB").save(sys.argv[2], quality=86, optimize=True, progressive=True)' \
    "$shots/$code.png" "public/media/og/$code.jpg"
done
echo "media for ${#langs[@]} languages"
