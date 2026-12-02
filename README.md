# Snuffle

An iPhone app for indie developers and founders: one big refresh button that pulls new users, revenue and store reviews for every product you run, across PostHog, RevenueCat, App Store Connect and Google Play.

## Layout

- `ios/` — the iPhone app, its widgets and tests (SwiftUI, generated with XcodeGen).
- `site/` — snuffle.ai, a static site in the app's 19 languages: home, privacy policy, terms, and the PostHog OAuth
  client (its metadata document, and the https redirect that returns to the app through
  `.well-known/apple-app-site-association`).
- `marketing/app-store/` — the App Store screenshots in every language, made from the simulator.

Each folder has its own README with the commands to build, test and deploy it.

## Privacy by design

There is no Snuffle server. The accounts you connect and the data they return stay on your iPhone: keys in the
Keychain, numbers and reviews in the app's own container, and the app talks to each platform directly. The only thing
that leaves the phone for us is anonymous usage analytics (which screens are used, never names, keys, numbers or
review text; see `ios/ANALYTICS.md`).

## Contributing

How branches, worktrees, merges and builds work here: `AGENTS.md`.

## License

The code is MIT licensed (see `LICENSE`). The Snuffle name and icon are not covered by the license; please use your
own if you ship a fork.

