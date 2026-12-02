#!/bin/bash
# Turns the app screenshots that marketing/app-store/capture.sh takes into the site's images, copies the platform
# logos, and renders each language's social preview card (1200 × 630). Rerun after a new capture.
# Usage: ./scripts/media.sh [lang ...]   (default: every language). Needs cwebp (brew install webp), Google Chrome and
# python3 with Pillow.
set -euo pipefail
cd "$(dirname "$0")/.."
screens=../marketing/app-store/screens
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
langs=("$@")
if [ ${#langs[@]} -eq 0 ]; then
  read -r -a langs <<< "$(node --input-type=module -e 'import { languages } from "./src/copy.mjs"; console.log(languages.map((l) => l.code).join(" "))')"
fi
lower() { echo "$1" | tr '[:upper:]' '[:lower:]'; }

# capture.sh name → site name. The resting home screen is both the hero and the "before" of the refresh demo.
for lang in "${langs[@]}"; do
  dir="public/media/$(lower "$lang")"
  mkdir -p "$dir"
  for pair in home-rest:overview home:after card:card money-today:revenue store:stores widget:widget; do
    src="$screens/$lang/${pair%%:*}.png"
    [ -f "$src" ] || { echo "missing $src: run marketing/app-store/capture.sh $lang first" >&2; exit 1; }
    width=900; [ "${pair##*:}" = card ] && width=1000
    cwebp -quiet -q 82 -m 6 -sharp_yuv -resize "$width" 0 "$src" -o "$dir/${pair##*:}.webp"
  done
done

mkdir -p public/media/logos
cp ../marketing/app-store/logos/posthog.svg ../marketing/app-store/logos/revenuecat.svg public/media/logos/
for logo in appstore googleplay; do
  cwebp -quiet -q 90 -resize 128 0 "../marketing/app-store/logos/$logo.png" -o "public/media/logos/$logo.webp"
done

# Social cards: written by build.mjs from the site's own CSS and fonts, photographed by headless Chrome.
node build.mjs --og >/dev/null
shots=$(mktemp -d)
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
