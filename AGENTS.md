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

- Use `scripts/ios-build.sh device` for the owner's iPhone. For TestFlight, fetch main **once at request time**,
  record its full SHA and create a dedicated worktree at that SHA. Never reselect main on retry or resume.
  Run `scripts/ios-build.sh testflight --commit <SHA> [--purchases] <affected UI test names...>` there under
  the storage guard. This command verifies, archives, uploads and checks distribution. Do not run a separate
  quick pass first. See "Release" in `ios/README.md` for the smoke-only case, recovery and Team confirmation.
  Unmerged work stays on simulators unless the owner asks to preview it.
- TestFlight uploads, App Store submissions and anything public need the owner's explicit go-ahead each time.
- snuffle.ai and admin.snuffle.ai (the owner's view of 问问, `server/admin/`) deploy only through
  `.github/workflows/deploy.yml` on merge to main. Do not run `wrangler deploy` locally.

## Rules

- The repository is public. Never commit secrets, account or key ids, personal emails, or data from other
  companies' products. Secrets live in GitHub secrets or the Keychain; never print them.
- Code, comments, commits and docs are English. UI text is written in Simplified Chinese in the Swift code (the
  source language) and ships in 19 languages; English is the fallback for any other system language.
- **Every feature ships adapted for iPhone Duo.** Never hardcode device models or assume a tall portrait slab
  screen. Drive layouts from `@Environment(\.adaptive)` (`AdaptiveMetrics`), size classes, container width,
  `toolbarVerticalEdge`, and `DeviceHinge` across all four postures: standard iPhone (`bottomBar`), Duo outer display
  (`466 × 678 pt`, trailing `verticalRail`, short height), Duo inner portrait (`669 × 951 pt`, centered `bottomBar`,
  wide single column), and Duo inner landscape (`951 × 669 pt`, trailing `verticalRail`, hinge-aligned dual-pane).
  Full-bleed posters and sheets must call `.disableVerticalToolbarIfAvailable()`, keep horizontal scroll strips clipped
  inside the safe area when `adaptive.hasHorizontalSafeAreaStrip || adaptive.usesDualPane`, keep interactive controls
  off the center fold crease, and clamp any floating overlays or cat stage elements within the active viewport.
  Architecture and QA checklist: "iPhone Duo & Adaptive Layout" in `ios/README.md`.
- **Every feature ships localized.** A change that adds or edits user-facing text (screens, alerts, errors,
  VoiceOver labels, widgets, App Intents, permission prompts) translates it into all 18 other languages in the same
  PR, and formats numbers, money and dates with `Format` (SnuffleKit) instead of hand-built strings. CI runs
  `scripts/localization.py check`, which fails on untranslated or non-localizable Chinese strings. How to write
  and translate strings: "Localization" in `ios/README.md`.
- Usage analytics go to Snuffle's own PostHog project through the typed `Analytics` methods only
  (`ios/Snuffle/App/Analytics.swift`). A feature change updates its events, `ios/ANALYTICS.md`,
  `PrivacyInfo.xcprivacy` and the privacy page together, and checks that the events really arrive.
  Never send names, ids, keys, numbers read from a source or review text.
- The app reads platforms directly and keeps credentials on the phone. The sole sign-in exception is Stripe OAuth
  code exchange and renewal through snuffle.ai, in memory without storage or logging. snuffle.ai serves static files
  and 问问's relay (`server/`), which sees a question, photos the person attaches, the aggregates the phone's tools return and the answer, and
  stores only metadata, plus the transcripts people choose to report for 30 days (without the attached photos) (`server/PROTOCOL.md`). Sending credentials, single users' rows or anything else to a server of
  ours, or keeping questions or answers there, is a product decision for the owner first; it changes the promise in
  the README, the App Store listing and the privacy page.
- Test what the change touches:
  - site: `cd site && pnpm install --frozen-lockfile && pnpm run check`
  - SnuffleKit: `cd ios/Packages/SnuffleKit && swift test`
  - release tooling: `python3 -B scripts/test_ios_release.py`. Never upload to exercise the pipeline.
  - app: use `scripts/ios-verify.sh quick <cases...>` on the final committed tree so a later internal release
    can reuse the successful checks. Run the app unit tests and the UI cases for the changed screens on iOS 27. Add German and Arabic for
    layout changes. For any UI or navigation change, verify on an iPhone Duo simulator (outer display + adaptive
    layout unit tests, plus regular-width layout check when adding or changing screens). Check all localized strings
    after building. Every `xcodebuild test` passes
    `-test-timeouts-enabled YES -maximum-test-execution-time-allowance 180` (as `scripts/ios-verify.sh` does) and
    runs under `timeout`, so a hang fails instead of waiting: the first run on a new simulator can hang on
    StoreKit's cold start and never return.
  - internal TestFlight: include the UI cases affected since the last uploaded build in the command above.
    Its default smoke cases cover launch, refresh and Ask consent. For
    purchases, sign-in, permissions or shared navigation, exercise the affected flows and include `--purchases`
    when purchasing changes. Reuse successful checks when they cover identical inputs.
  - external TestFlight and App Store review: require full iOS regression for the release commit. Reuse the
    nightly or manual `iOS full regression` result for that exact SHA, or run it before distribution or submission.
    Include `ProStoreTests` when purchases change. See "Release" in `ios/README.md` for the commands.
  - docs only: nothing to build.
