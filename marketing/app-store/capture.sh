#!/bin/bash
# Takes the simulator screenshots the posters and the website use, for each language, into screens/<lang>/:
#   home-rest.png    the home screen at rest                                   (poster 1)
#   ask.png          问问 answering copy.js's ask.question                      (poster 2)
#   home.png         home right after a refresh that found something, cat out   (poster 3)
#   reviews-ask.png  问问 answering copy.js's reviews.question                  (poster 4)
#   money-today.png  the revenue tab on 今天                                    (poster 6)
#   store.png        the 商店 tab                                               (poster 7)
#   card.png         the first project card, cut out                           (website)
#   widget.png       the Home Screen with the medium Snuffle widget             (website)
# site/scripts/media.sh turns them into the website's images.
#
# Needs: a booted iPhone 17 Pro Max simulator (1320 × 2868) with a debug build of the app installed and the medium
# "今日" widget already placed at the top of its Home Screen (add it once by hand), plus python3 with Pillow, and the
# server running locally with model keys (ASK_SERVER; README.md › Making them).
# Each language reboots the simulator in that language, so the app, the widget and the Home Screen all switch.
#
# Usage: SIM=<udid> ASK_SERVER=http://localhost:8787 ./capture.sh [lang ...]   (default: every language in copy.js)
set -euo pipefail
cd "$(dirname "$0")"
: "${SIM:?set SIM to the simulator UDID}"
: "${ASK_SERVER:?set ASK_SERVER to the local server, e.g. http://localhost:8787}"
app=ai.snuffle.app
base=(-noAnalytics -demo -forcePro -storeShots)

locale_for() {
  case "$1" in
    zh-Hans) echo zh_CN ;; zh-Hant) echo zh_TW ;; es-419) echo es_MX ;; pt-BR) echo pt_BR ;; pt-PT) echo pt_PT ;;
    en) echo en_US ;; ja) echo ja_JP ;; ko) echo ko_KR ;; de) echo de_DE ;; es) echo es_ES ;; fr) echo fr_FR ;;
    it) echo it_IT ;; ru) echo ru_RU ;; uk) echo uk_UA ;; tr) echo tr_TR ;; vi) echo vi_VN ;; th) echo th_TH ;;
    hi) echo hi_IN ;; ar) echo ar_SA ;; *) echo "unknown language $1" >&2; exit 1 ;;
  esac
}

# simctl now and then fails a screenshot right after a launch; try again before giving up.
shot() {
  for _ in 1 2 3; do xcrun simctl io "$SIM" screenshot "$1" >/dev/null 2>&1 && return; sleep 1; done
  xcrun simctl io "$SIM" screenshot "$1" >/dev/null
}

launch() {
  xcrun simctl terminate "$SIM" "$app" >/dev/null 2>&1 || true
  xcrun simctl launch "$SIM" "$app" "${base[@]}" "$@" >/dev/null
}

# What copy.js says in `lang` at `path` (ask.question).
copy() { node -e 'global.window = {}; require("./copy.js"); console.log(process.argv[2].split(".").reduce((value, key) => value[key], window.COPY[process.argv[1]]))' "$1" "$2"; }

# 问问 asks `question` in a new conversation and takes about half a minute to answer it; the screenshot waits for the
# figures under the text. The local D1 forgets the week first, so the free week never runs out.
ask() {
  (cd ../../server && npx wrangler d1 execute snuffle --local --command "DELETE FROM calls; DELETE FROM adjust; DELETE FROM runs; DELETE FROM periods;" >/dev/null 2>&1)
  launch -tab ask -askConsented -askServer "$ASK_SERVER" -askQuestion "$1"
  sleep 60; shot "$2"
}

langs=("$@")
if [ ${#langs[@]} -eq 0 ]; then
  while IFS= read -r lang; do langs+=("$lang"); done < <(node -e 'global.window = {}; require("./copy.js"); console.log(Object.keys(window.COPY).join("\n"))')
fi

for lang in "${langs[@]}"; do
  out="screens/$lang"
  # Start empty: simctl may not overwrite a file some other app wrote.
  rm -rf "$out"
  mkdir -p "$out/burst"

  xcrun simctl spawn "$SIM" defaults write "Apple Global Domain" AppleLanguages -array "$lang"
  xcrun simctl spawn "$SIM" defaults write "Apple Global Domain" AppleLocale "$(locale_for "$lang")"
  xcrun simctl shutdown "$SIM" >/dev/null 2>&1 || true
  xcrun simctl boot "$SIM"
  xcrun simctl bootstatus "$SIM" >/dev/null 2>&1
  xcrun simctl status_bar "$SIM" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 --dataNetwork wifi
  sleep 4

  # A fresh demo day with one refresh behind it, so the home screen shows "N minutes ago".
  launch -resetState -scenario sale -refreshAfterLaunch
  sleep 12
  launch
  sleep 4; shot "$out/home-rest.png"
  launch -tab money -revenuePeriod today
  sleep 4; shot "$out/money-today.png"
  launch -tab reviews
  sleep 4; shot "$out/store.png"
  ask "$(copy "$lang" ask.question)" "$out/ask.png"
  ask "$(copy "$lang" reviews.question)" "$out/reviews-ask.png"

  # Refresh with a sale coming in and keep shooting; pick the frame below.
  launch -scenario sale -refreshAfterLaunch
  for i in $(seq -w 1 60); do shot "$out/burst/$i.png"; done

  # Leaving the app shows the Home Screen; the refresh above reloaded the widget (for the website).
  xcrun simctl terminate "$SIM" "$app"
  sleep 4; shot "$out/widget.png"

  # The refresh frame: every card landed and its digits done rolling (the same as the frame before), highlights on,
  # cat still out. Take the last such frame. Then cut the first project card out of the resting home screen: cards
  # are white on the paper background, found down a column just inside their rounded corners; 待你处理 above it is
  # shorter.
  python3 - "$out" <<'PY'
import glob, shutil, sys
from PIL import Image, ImageChops
out = sys.argv[1]
rest = Image.open(f"{out}/home-rest.png").convert("RGB")
px = rest.load()
paper = px[30, rest.height // 2]
def white(x, y): return px[x, y] != paper and min(px[x, y]) >= 248
spans, start = [], None
for y in range(rest.height):
    if white(72, y):
        start = y if start is None else start
    elif start is not None:
        spans.append((start, y)); start = None
spans = [s for s in spans if s[1] - s[0] > 600]
if not spans:
    sys.exit(f"{out}: no project card on the home screen")
top, bottom = spans[0]
while white(rest.width // 2, top - 1): top -= 1
while white(rest.width // 2, bottom): bottom += 1
left = 72
while white(left - 1, (top + bottom) // 2): left -= 1
rest.crop((left, top, rest.width - left, bottom)).save(f"{out}/card.png")
def pixels(image):
    return image.get_flattened_data() if hasattr(image, "get_flattened_data") else image.getdata()
def cat(image):  # the head above the button is dark: about 13,000 pixels when all of it is out, none at rest
    return sum(1 for p in pixels(image.crop((590, 2300, 730, 2470))) if max(p) < 70)
def cards(image):
    return image.crop((40, 600, 1280, 2200))
def highlights(image):
    return sum(1 for r, g, b in pixels(cards(image).resize((310, 400))) if r > 230 and g > 190 and b < 110)
def still(image, before):
    return sum(1 for v in pixels(ImageChops.difference(cards(image), cards(before)).convert("L").resize((310, 400))) if v > 40) < 50
best, before = None, None
for path in sorted(glob.glob(f"{out}/burst/*.png")):
    now = Image.open(path).convert("RGB")
    if before is not None and cat(now) > 11000 and highlights(now) > 500 and still(now, before):
        best = path
    before = now
if best is None:
    sys.exit(f"{out}: no settled refresh frame with the cat out and highlights on")
shutil.copy(best, f"{out}/home.png")
PY
  rm -rf "$out/burst"
  echo "$lang"
done
