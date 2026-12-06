# Snuffle

An iPhone app for indie developers and founders: one big refresh button that pulls new users, revenue and store reviews for every product you run, across PostHog, RevenueCat, Stripe, App Store Connect and Google Play.

## Layout

- `ios/` — the iPhone app, its widgets and tests (SwiftUI, generated with XcodeGen).
- `site/` — snuffle.ai, a static site in the app's 19 languages: home, privacy policy, terms, and what the OAuth
  sign-ins need (PostHog's client metadata document, and the https redirects for PostHog and Linear that return to the
  app through `.well-known/apple-app-site-association`).
- `marketing/app-store/` — the App Store screenshots in every language, made from the simulator.

Each folder has its own README with the commands to build, test and deploy it.

## Privacy by design

Credentials never leave the phone. The accounts you connect and the data they return stay on your iPhone: keys in the
Keychain, numbers and reviews in the app's own container, and the app talks to each platform directly. Two things
leave the phone for us: anonymous usage analytics (which screens are used, never names, keys, numbers or review text;
see `ios/ANALYTICS.md`), and 问问 (Ask), where a question, up to ten photos taken or selected by the person, what its tools read on the phone (numbers, charts and review
text; single users' events from the person's PostHog when a question needs them; the pull requests and issues it looks
into, without authors) and the answer pass through snuffle.ai's relay to OpenAI or Anthropic (or go straight to the
person's own model, Pro). When asked, 问问 also builds and edits charts, dashboards, annotations and project settings
in the person's PostHog, straight from the phone, and waits for their go-ahead before changing anything that exists. The relay keeps metadata per Apple Account (counts,
usage, cost), and a transcript only when the person reports an answer, for 30 days (`server/PROTOCOL.md`).

## Contributing

How branches, worktrees, merges and builds work here: `AGENTS.md`.

## License

The code is MIT licensed (see `LICENSE`). The Snuffle name and icon are not covered by the license; please use your
own if you ship a fork.

