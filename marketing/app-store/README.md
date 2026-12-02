# App Store screenshots

Seven posters per language, drawn at 1320 × 2868 and uploaded at 1206 × 2622 ("iPhone with Dynamic Island, medium
display", the one size App Store Connect requires; it scales those for every other iPhone). Search results show only
the first three, so those three tell the whole story on their own:

1. What it is: users, revenue and reviews in one app, the four platforms stuck around the home screen, and open source,
   no servers, on device along the bottom.
2. How to connect: the way into each platform (sign in, Google sign-in, search the name, paste a read-only key), then
   the project card that fills in.
3. How to look: one tap refreshes, and what went up lights up, with the cat.
4. Today's revenue across projects, down to each order.
5. Ratings and reviews from both stores, in every region.
6. Privacy: direct, on device, open source.
7. Home Screen widget (Pro).

The phones show real simulator screenshots of demo mode's made-up projects. Users' products are "projects" in the
copy, never "apps", since Snuffle follows websites and services too.

## Files

- `copy.js`: the text of every poster in every language, and the font each language uses.
- `index.html`: the layout. Open it in Chrome for a contact sheet of all languages; `?lang=de&shot=3` shows one poster.
- `capture.sh`: takes the simulator screenshots into `screens/<lang>/` (git-ignored). The website's phones use the
  same screenshots (`site/scripts/media.sh`).
- `render.sh`: renders the posters into `out/<lang>/1.png` … `7.png`, plus the 1206 × 2622 copies App Store Connect
  takes in `out/<lang>/upload/` (git-ignored).

## Making them

1. Build the app for the simulator (debug) and install it on an iPhone 17 Pro Max simulator.
2. Once, by hand: add the medium "今日" widget at the top of that simulator's Home Screen.
3. `SIM=<udid> ./capture.sh` (all languages, about two minutes each; pass language codes to do a few).
4. Demo orders differ on every capture: set each language's `revenue.sticker` in `copy.js` to an order its
   `screens/<lang>/money-today.png` shows, written as that screen writes it.
5. `./render.sh`, then look over `index.html` before uploading.
6. Upload `out/<lang>/upload/1.png` … `7.png`, in order, to that language's iPhone screenshots in App Store Connect.
   Folder names are Apple's locales except en → en-US, de → de-DE, es → es-ES, es-419 → es-MX, fr → fr-FR and
   ar → ar-SA.

Headlines in Chinese, Japanese, Korean, Thai, Hindi and Arabic use Noto Sans from Google Fonts; every other language
uses SF Pro's compressed width, so render on a Mac with SF Pro installed (Apple's developer fonts).

The debug launch arguments `capture.sh` relies on (`-storeShots`, `-tab`, `-refreshAfterLaunch`) are listed in
`ios/README.md`; `-revenuePeriod today` sets the 收入 tab's saved period through the argument domain.
