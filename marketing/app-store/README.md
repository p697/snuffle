# App Store screenshots

Eight posters per language, drawn at 1320 × 2868 and uploaded at 1206 × 2622 ("iPhone with Dynamic Island, medium
display", the one size App Store Connect requires; it scales those for every other iPhone). Search results show only
the first three, so those three tell the whole story on their own: what it shows, asking why, one tap.

1. What it is: users, revenue and reviews in one app, six services (PostHog, RevenueCat, App Store, Stripe, GitHub,
   Linear) stuck around the home screen, and the website's three promises along the bottom (open source, direct
   connection, keys on device).
2. 问问 on a number: asked why a project's revenue dropped, it finds the sale that ended in the data and the code, with
   the question large in a bubble over the phone.
3. One tap refreshes, and what went up lights up, with the cat.
4. 问问 on bad reviews: it reads them, links the issue and the unmerged fix, and drafts the reply.
5. How to connect: the way into each of those six services, in pairs (sign in, search the name, paste a read-only key).
6. Today's revenue across projects, down to each order.
7. Ratings and reviews from every region.
8. Privacy: Snuffle's servers never store credentials; direct, on device, open source.

What we draw never names Google Play or Android: App Review guideline 2.3.10 keeps other mobile platforms and app
stores out of the metadata. The app's own screens may still show them, since connecting to them is what it does.

Only zh-Hans and en have this lineup's text so far; the other languages still need `ask`, `reviews`, `connect` and
`stores` translated in `copy.js` before they render.

The phones show real simulator screenshots of demo mode's made-up projects. Users' products are "projects" in the
copy, never "apps", since Snuffle follows websites and services too.

## Files

- `copy.js`: the text of every poster in every language, and the font each language uses.
- `index.html`: the layout. Open it in Chrome for a contact sheet of all languages; `?lang=de&shot=3` shows one poster.
- `capture.sh`: takes the simulator screenshots into `screens/<lang>/` (git-ignored). The website's phones use the
  same screenshots (`site/scripts/media.sh`), plus four only it shows, taken for the languages the website has.
- `render.sh`: renders the posters into `out/<lang>/1.png` … `8.png`, plus the 1206 × 2622 copies App Store Connect
  takes in `out/<lang>/upload/` (git-ignored).

## Making them

1. Build the app for the simulator (debug) and install it on an iPhone 17 Pro Max simulator.
2. Run the server locally with real model keys (`server/README.md` › Local): the simulator cannot App Attest, so it
   cannot ask snuffle.ai. Each question clears the local D1's week first, so the install's free week never runs out.
   A debug build's build number is 1: if the server answers 426, lower the local `valves` row's `min_build`.
3. `SIM=<udid> ASK_SERVER=http://localhost:8787 ./capture.sh` (all languages, about four minutes each; pass language
   codes to do a few). Each language asks `ask.question` and `reviews.question` from `copy.js`, in that language
   (`-askQuestion`), and for the website's languages also the two questions under `shots` in
   `site/src/i18n/<lang>.json`. Answers differ from run to run: read them all before rendering, and capture a
   language again when one is weak or failed.
4. Demo orders differ on every capture: set each language's `revenue.sticker` in `copy.js` to an order its
   `screens/<lang>/money-today.png` shows, written as that screen writes it.
5. `./render.sh`, then look over `index.html` before uploading.
6. Upload `out/<lang>/upload/1.png` … `8.png`, in order, to that language's iPhone screenshots in App Store Connect.
   Folder names are Apple's locales except en → en-US, de → de-DE, es → es-ES, es-419 → es-MX, fr → fr-FR and
   ar → ar-SA.

Headlines in Chinese, Japanese, Korean, Thai, Hindi and Arabic use Noto Sans from Google Fonts; every other language
uses SF Pro's compressed width, so render on a Mac with SF Pro installed (Apple's developer fonts).

The debug launch arguments `capture.sh` relies on (`-storeShots`, `-tab`, `-refreshAfterLaunch`, `-askQuestion`,
`-openProject`, `-storeProject`, `-pickRegions`) are listed in `ios/README.md`; `-revenuePeriod today` sets the 收入 tab's saved period through the argument domain.
