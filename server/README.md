# Server

One Cloudflare Worker, `snuffle`, on snuffle.ai. It serves the static site built from `../site` and runs the ask
(问问) API under `/api/*`; every other path goes straight to the static assets without running code. The question
runs on the phone, which talks to PostHog, RevenueCat, App Store Connect and Google Play as before; the server
relays official model calls with its own key, runs web searches, keeps the books and takes feedback. The wire format
is in [PROTOCOL.md](PROTOCOL.md).

```
src/index.ts          /api/* → routes.ts, everything else → the site
src/routes.ts         endpoints, App Attest gate, min build, JSON errors, one log line per request
src/attest/           App Attest: CBOR, attestation and assertion checks, stateless challenges
src/storekit.ts       StoreKit 2 JWS verification (Apple Root CA G3): AppTransaction, Pro and pack transactions
src/account.ts        the account (AppTransaction id), the plan, packs, the account answer, stop
src/relay/            official model calls: request filtering per protocol, the relayed stream, metering
src/search.ts         web search: Parallel, then Brave once
src/feedback.ts       feedback transcripts
src/store.ts          D1: units, model calls, searches, feedback, settings
migrations/           D1 schema and default settings
eval/                 offline model and prompt evaluation (see eval/README.md)
```

## Endpoints

| Path | What |
| --- | --- |
| `POST /api/v1/attest/challenge` | A challenge for App Attest, valid 5 minutes. |
| `POST /api/v1/attest` | Registers the install's App Attest key. |
| `POST /api/v1/ask/account` | Plan, questions left, the official protocol; redeems question packs. |
| `POST /api/v1/ask/model` | One official model call, relayed as the provider's event stream. |
| `POST /api/v1/ask/stop` | Stops a question between model calls, giving its unit back. |
| `POST /api/v1/ask/search` | A web search, official or for an own-key question. |
| `POST /api/v1/ask/feedback` | An answer the person chose to send, kept 30 days. |
| `POST /api/v1/ask/test-pack` | A free pack for test builds while packs are not on sale (Test packs below). |

With `ASK_REQUIRE_ATTEST` `"true"` (production), every ask endpoint needs a fresh App Attest assertion over the exact
body. Every ask body carries the AppTransaction: its id is the account, so the trial and packs follow the Apple
Account across devices. Preview runs with `ASK_INSTALL_ACCOUNTS` `"true"`, where a request without one counts its
install as the account.

## What is stored

D1 holds App Attest public keys and counters, Pro purchases (original transaction id, product, dates, the account
that presented it last), redeemed pack transactions, one metadata row per official question (account, source of the
unit, status, calls, tool names, search count, tokens, cost, latency, error code), one row per model call and per
web search (tokens, cost, timing, outcome; never the query), the daily spend and feedback. Question, answer, context,
tool output and search text are never stored or logged, except a transcript the person sends as feedback. Logs are
one metadata line per request and per model call; Cloudflare's invocation logs are off. OpenAI is called with
`store: false`.

## Limits and costs

Every official question takes one unit: Pro's month (subscription or lifetime, per purchase, months counted from the
purchase date), the free trial (free plan only, once per Apple Account), then packs. A failed or stopped question
gives its unit back; one left without a model call for 10 minutes is marked stopped by the next claim. Each model call
is priced from its token usage and each search at its provider's price, and added to the UTC day's spend; no call or
search starts once the day reaches `daily_usd_ceiling`. Own-key questions take no unit; their searches count on the
day's spend.

Settings live in `app_config` and take effect immediately; `models` lists the official models with their prices
(USD per million tokens) and the efforts they may run at. A model missing there, or without its provider's key,
turns official questions off (503) rather than running them unmetered.

```bash
npx wrangler d1 execute snuffle --remote --command "SELECT key, value FROM app_config"
npx wrangler d1 execute snuffle --remote --command "UPDATE app_config SET value = 'claude-sonnet-5-5' WHERE key = 'official_model'"
npx wrangler d1 execute snuffle --remote --command "SELECT day, cost_usd FROM daily_spend ORDER BY day DESC LIMIT 7"
```

Keys: `official_model`, `official_effort`, `search_provider` (`parallel` or `brave`), `daily_usd_ceiling`,
`trial_questions`, `monthly_questions`, `pack_questions`, `test_packs_per_month`, `account_daily_questions`,
`question_searches`, `byok_daily_searches`, `feedback_daily`, `search_usd_parallel`, `search_usd_brave`, `min_build`.

### Test packs

Until `ai.snuffle.ask.pack` is on sale in App Store Connect, TestFlight, development and simulator builds "buy" a
pack for free: the app calls `/api/v1/ask/test-pack` instead of StoreKit, and the server credits a pack row with
environment `test`. App Store builds never offer it. Each account may take `test_packs_per_month` (3) per UTC
month, every request needs App Attest, and the questions still count against `daily_usd_ceiling`.

Before the App Store release, or once packs are on sale, turn them off; the app then sells packs through StoreKit:

```bash
npx wrangler d1 execute snuffle --remote --command "UPDATE app_config SET value = 0 WHERE key = 'test_packs_per_month'"
npx wrangler d1 execute snuffle --remote --command "SELECT account_id, count(*) FROM packs WHERE environment = 'test' GROUP BY 1"
```

## Secrets

| Secret | What |
| --- | --- |
| `ASK_CHALLENGE_KEY` | Base64 of 32 random bytes (`openssl rand -base64 32`); keys the App Attest challenges. Changing it only invalidates outstanding challenges. |
| `SNUFFLE_OPENAI_API_KEY`, `SNUFFLE_ANTHROPIC_API_KEY` | The official model providers. |
| `SNUFFLE_PARALLEL_API_KEY`, `SNUFFLE_BRAVE_API_KEY` | Web search. |

Set them with `npx wrangler secret put <NAME>`. `wrangler.jsonc` lists all as required, so a deploy fails while one
is missing. GitHub Actions needs `CLOUDFLARE_API_TOKEN` (Workers Scripts and D1 edit, plus the snuffle.ai zone) and
`CLOUDFLARE_ACCOUNT_ID`.

## Local

```bash
cd server
pnpm install --frozen-lockfile
pnpm typecheck && pnpm test     # tests use a local D1 and scripted providers; they never call one
pnpm run check                  # bundles the Worker without deploying
```

To run it against the providers, put the secrets in `server/.dev.vars` (ignored by Git) and set
`ASK_REQUIRE_ATTEST=false` and `ASK_INSTALL_ACCOUNTS=true` there, since the simulator and curl cannot attest:

```bash
{
  printf 'ASK_CHALLENGE_KEY=%s\nASK_REQUIRE_ATTEST=false\nASK_INSTALL_ACCOUNTS=true\n' "$(openssl rand -base64 32)"
  printf 'SNUFFLE_OPENAI_API_KEY=%s\n' "$(security find-generic-password -s snuffle-openai-eval-key -w)"
  printf 'SNUFFLE_ANTHROPIC_API_KEY=%s\n' "$(security find-generic-password -s snuffle-anthropic-key -w)"
  printf 'SNUFFLE_PARALLEL_API_KEY=%s\n' "$(security find-generic-password -s snuffle-parallel-preview-key -w)"
  printf 'SNUFFLE_BRAVE_API_KEY=%s\n' "$(security find-generic-password -s snuffle-brave-preview-key -w)"
} > .dev.vars
pnpm dev                        # builds the site, migrates the local D1, serves http://localhost:8787
```

`wrangler types` output (`worker-configuration.d.ts`) is committed; run `pnpm types` after changing `wrangler.jsonc`.

## Deploy

`.github/workflows/deploy.yml` deploys on every push to `main` that touches `site/`, `server/` or the workflow:
it builds the site, applies D1 migrations, then deploys the Worker. Never run `wrangler deploy` by hand.

Before the first deploy, once:

1. `npx wrangler d1 create snuffle` and save the id it prints as the GitHub secret `SNUFFLE_D1_DATABASE_ID`. The
   repository is public, so `wrangler.jsonc` keeps a placeholder and the workflow fills it in (it refuses to deploy
   without the secret).
2. Set the secrets with `npx wrangler secret put`.

### Preview

`preview.snuffle.ai` is the same Worker deployed as `snuffle-preview`, with its own D1 `snuffle-preview` and its own
secrets, for trying a branch on a phone before it is merged. Running the Deploy workflow by hand on a branch other
than main deploys that branch there (`pnpm run deploy:preview`); `scripts/ios-build.sh device --preview` (or
`testflight --preview`) then builds the branch's app pointed at it. Nothing reaches snuffle.ai or its D1. Its one-time setup mirrors the
above: the D1 id is the GitHub secret `SNUFFLE_PREVIEW_D1_DATABASE_ID`, and the secrets are set with
`npx wrangler secret put <NAME> --env preview` (Parallel and Brave with their preview keys). Its usage, packs and
test packs are its own; test packs stay on.

The account is on the Workers Paid plan: relaying and metering a model call's stream takes more CPU than the free
plan's 10 ms, and stays far under Paid's 30 s. The `enable_request_signal` compatibility flag lets a model call stop,
uncharged, when the app hangs up.
