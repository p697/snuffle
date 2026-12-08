#!/usr/bin/env bash
# Writes the QR codes of the TestFlight beta that build.mjs shows on computers: public/media/qr-invite.svg (the
# invite, `beta.invite`) and public/media/qr-testflight.svg (TestFlight on the App Store, `beta.testFlight`). Level H
# survives the icon build.mjs lays over each code's middle. Needs qrencode (brew install qrencode).
set -euo pipefail
cd "$(dirname "$0")/.."
write() { # write <file> <url>
  local svg box path
  svg=$(qrencode -t SVG -l H -m 0 --svg-path --rle -o - "$2")
  box=$(grep -o 'viewBox="[^"]*"' <<<"$svg")
  path=$(grep -o ' d="[^"]*"' <<<"$svg")
  printf '<svg xmlns="http://www.w3.org/2000/svg" %s shape-rendering="crispEdges"><path stroke="#121210" transform="translate(0,0.5)"%s/></svg>\n' "$box" "$path" > "$1"
  echo "wrote $1 for $2"
}
write public/media/qr-invite.svg "$(grep -o 'https://testflight.apple.com/join/[A-Za-z0-9]*' build.mjs)"
write public/media/qr-testflight.svg "$(grep -o 'https://apps.apple.com/app/testflight/id[0-9]*' build.mjs)"
