#!/usr/bin/env bash
# Writes public/media/testflight-qr.svg, the QR code of the TestFlight invite in build.mjs (`beta.invite`). Level H
# survives the app icon that build.mjs lays over its middle. Needs qrencode (brew install qrencode).
set -euo pipefail
cd "$(dirname "$0")/.."
invite=$(grep -o 'https://testflight.apple.com/join/[A-Za-z0-9]*' build.mjs)
svg=$(qrencode -t SVG -l H -m 0 --svg-path --rle -o - "$invite")
box=$(grep -o 'viewBox="[^"]*"' <<<"$svg")
path=$(grep -o ' d="[^"]*"' <<<"$svg")
printf '<svg xmlns="http://www.w3.org/2000/svg" %s shape-rendering="crispEdges"><path stroke="#121210" transform="translate(0,0.5)"%s/></svg>\n' "$box" "$path" \
  > public/media/testflight-qr.svg
echo "wrote public/media/testflight-qr.svg for $invite"
