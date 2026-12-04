# Snuffle

iPhone app (SwiftUI + widgets) that refreshes new users, revenue and store reviews across PostHog, RevenueCat,
App Store Connect and Google Play; plus the static site on snuffle.ai. Layout and commands: `README.md` and each
folder's README. Product and architecture follow the code; fix docs you find stale.

## Branches, worktrees and merging

- The primary checkout `/Users/liuziwei/Desktop/snuffle-project/snuffle` is the owner's build directory. It stays
  on a clean `main` that matches origin/main. Never edit, switch, stash or reset it.
- Every task that changes files gets its own worktree and branch from the latest origin/main:

  ```bash
  git -C /Users/liuziwei/Desktop/snuffle-project/snuffle fetch origin
  git -C /Users/liuziwei/Desktop/snuffle-project/snuffle worktree add \
    ../worktrees/<task> -b <type>/<task> origin/main
  ```

  Never touch another task's worktree. Read-only research needs no worktree or PR.
- `main` only changes through pull requests. The `CI` check must pass and the branch must be up to date with main
  (GitHub rulesets), so every merge was tested against the main it lands on.
- After each push, run `pr-land <PR> --repo p697/snuffle` in the background. It merges once checks pass and
  updates a branch that fell behind (which reruns CI). Exit codes are in the script; 5/6/7 mean fix, push, rerun.
  Before merging, read the final diff against current main and keep only this task's changes. Resolve conflicts
  by merging origin/main into the branch, then rerun the affected checks.
- After `gh pr view <PR> --json state` says `MERGED` (never before): run `bash scripts/sync-primary-checkout.sh`
  from the worktree, then remove the worktree and delete the branch locally and on origin. A dirty or off-main
  primary checkout is left alone and reported.

## Builds and deploys

- Anything installed on the owner's iPhone or uploaded to TestFlight is built by `scripts/ios-build.sh device` or
  `scripts/ios-build.sh testflight`. Both sync the primary checkout and build it at the latest main, so a build
  always maps to a merged commit. Unmerged work is checked in its worktree (simulator or tests), not packaged,
  unless the owner asks to preview it.
- TestFlight uploads, App Store submissions and anything public need the owner's explicit go-ahead each time.
- snuffle.ai and admin.snuffle.ai (the owner's view of 问问, `server/admin/`) deploy only through
  `.github/workflows/deploy.yml` on merge to main. Do not run `wrangler deploy` locally.

## Rules

- The repository is public. Never commit secrets, account or key ids, personal emails, or data from other
  companies' products. Secrets live in GitHub secrets or the Keychain; never print them.
- Code, comments, commits and docs are English. UI text is written in Simplified Chinese in the Swift code (the
  source language) and ships in 19 languages; English is the fallback for any other system language.
- **Every feature ships localized.** A change that adds or edits user-facing text (screens, alerts, errors,
  VoiceOver labels, widgets, App Intents, permission prompts) translates it into all 18 other languages in the same
  PR, and formats numbers, money and dates with `Format` (SnuffleKit) instead of hand-built strings. CI runs
  `scripts/localization.py check`, which fails on untranslated or non-localizable Chinese strings. How to write
  and translate strings: "Localization" in `ios/README.md`.
- Usage analytics go to Snuffle's own PostHog project through the typed `Analytics` methods only
  (`ios/Snuffle/App/Analytics.swift`). A feature change updates its events, `ios/ANALYTICS.md`,
  `PrivacyInfo.xcprivacy` and the privacy page together, and checks that the events really arrive.
  Never send names, ids, keys, numbers read from a source or review text.
- Credentials never leave the phone: the app talks to each platform straight from it. snuffle.ai serves static files
  and 问问's relay (`server/`), which sees a question, photos the person attaches, the aggregates the phone's tools return and the answer, and
  stores only metadata, plus the transcripts people choose to report for 30 days (without the attached photos) (`server/PROTOCOL.md`). Sending credentials, single users' rows or anything else to a server of
  ours, or keeping questions or answers there, is a product decision for the owner first; it changes the promise in
  the README, the App Store listing and the privacy page.
- Test what the change touches:
  - site: `cd site && pnpm install --frozen-lockfile && pnpm run check`
  - SnuffleKit: `cd ios/Packages/SnuffleKit && swift test`
  - app: `cd ios && xcodegen generate`, then on an iPhone simulator (Xcode 27) the unit tests and the UI tests of
    the screens the change touches, with a per-test timeout so a hung test fails instead of stalling the run (the
    command: "Build and test" in `ios/README.md`). Each UI test relaunches the app (20–100 s); the whole UI suite
    takes about 30 minutes, half of it the `testLanguage_*` runs, so it runs only when the owner asks or before a
    TestFlight upload. A layout change adds one or two long languages (`testLanguage_de`, `testLanguage_ar`).
    `ProStoreTests` can hang on the simulator; skip it unless purchases changed.
  - user-facing text: after a build, `cd ios && python3 scripts/localization.py check --derived-data <its derived
    data>`.
  - docs only: nothing to build.
