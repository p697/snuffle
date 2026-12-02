# Server

One Cloudflare Worker, `snuffle`, on snuffle.ai. It serves the static site built from `../site` and runs the ask
(问问) API under `/api/*`; every other path goes straight to the static assets without running code. The app talks to
PostHog, RevenueCat, App Store Connect and Google Play from the phone as before: the data tools run on the phone,
and the server only relays the model call. The wire format is in [PROTOCOL.md](PROTOCOL.md).

```
src/index.ts          /api/* → routes.ts, everything else → the site
src/routes.ts         endpoints, App Attest gate, min build, JSON errors
src/attest/           App Attest: CBOR, attestation and assertion checks, stateless challenges
src/storekit.ts       StoreKit 2 JWS verification (Apple Root CA G3)
src/account.ts        plan from the entitlement, packs, the account answer
src/store.ts          D1: admission of questions, steps, usage
src/ask/              the model loop: prompt, tool schemas, OpenAI streaming, encrypted state, answer checks, prices
migrations/           D1 schema, default limits and operator views
eval/                 offline model and prompt evaluation (see eval/README.md)
```

## Endpoints

| Path | What |
| --- | --- |
| `POST /api/v1/attest/challenge` | A challenge for App Attest, valid 5 minutes. |
| `POST /api/v1/attest` | Registers the install's App Attest key. |
| `POST /api/v1/ask/account` | Plan, questions left, redeems question packs. |
| `POST /api/v1/ask` | Starts or continues a question; answers with a server-sent event stream. |
| `POST /api/v1/ask/stop` | Stops a question between its steps, giving its unit back. |
| `POST /api/v1/ask/test-pack` | A free pack for test builds while packs are not on sale (Test packs below). |

With `ASK_REQUIRE_ATTEST` `"true"` (production), both ask endpoints need a fresh App Attest assertion over the exact
body. A question that needs data runs as several requests, one model call each: the stream ends with `tools` and an
encrypted state, the phone runs the tools and continues. The state is AES-GCM sealed and bound to the question and
install, so the server keeps nothing between steps.

## What is stored

D1 holds App Attest public keys and counters, Pro purchases (original transaction id, product, dates) and which
installs use them, redeemed pack transactions, one metadata row per question (source of the unit, status, steps,
tool and search counts, tokens, cost, latency, error code) and the daily spend. Question, answer, context and tool
output text are never stored or logged; logs are the same metadata. OpenAI is called with `store: false`.

## Limits and costs

Every question takes one unit: the subscription month (Pro monthly or yearly, per purchase), the lifetime grant, the
free trial (free plan only), then packs. A failed or stopped question gives its unit back; one left without a step
for 10 minutes is marked stopped by the next admission. Each model call is priced from its token usage (prices in
`src/ask/pricing.ts`) and added to the UTC day's spend; no call starts once the day reaches `daily_usd_ceiling`.

The limits live in `app_config` and take effect immediately:

```bash
npx wrangler d1 execute snuffle --remote --command "SELECT key, value FROM app_config"
npx wrangler d1 execute snuffle --remote --command "UPDATE app_config SET value = 20 WHERE key = 'daily_usd_ceiling'"
npx wrangler d1 execute snuffle --remote --command "SELECT * FROM usage_by_day LIMIT 7"
```

Views: `usage_by_day`, `usage_by_source`, `usage_by_install_today`, `errors_by_day`. Keys: `daily_usd_ceiling`,
`trial_questions`, `monthly_questions`, `lifetime_grant`, `pack_questions`, `max_installs_per_purchase`,
`install_daily_questions`, `min_build`, `test_packs_per_month`.

### Test packs

Until `ai.snuffle.ask.pack` is on sale in App Store Connect, TestFlight, development and simulator builds "buy" a
pack for free: the app calls `/api/v1/ask/test-pack` instead of StoreKit, and the server credits a pack row with
environment `test`. App Store builds never offer it. Each install may take `test_packs_per_month` (3) per UTC
month, every request needs App Attest, and the questions still count against `daily_usd_ceiling`.

Before the App Store release, or once packs are on sale, turn them off; the app then sells packs through StoreKit:

```bash
npx wrangler d1 execute snuffle --remote --command "UPDATE app_config SET value = 0 WHERE key = 'test_packs_per_month'"
npx wrangler d1 execute snuffle --remote --command "SELECT install_id, count(*) FROM packs WHERE environment = 'test' GROUP BY 1"
```

`ASK_MODEL` and `ASK_EFFORT` in `wrangler.jsonc` pick the model; a model without a price in `pricing.ts` turns the
ask endpoints off (503) rather than running unmetered.

## Secrets

| Secret | What |
| --- | --- |
| `SNUFFLE_OPENAI_API_KEY` | The OpenAI key for questions. |
| `ASK_STATE_KEY` | Base64 of 32 random bytes (`openssl rand -base64 32`). Both the state encryption key and the challenge key are derived from it; changing it invalidates questions in progress and outstanding challenges. |

Set them with `npx wrangler secret put <NAME>`. `wrangler.jsonc` lists both as required, so a deploy fails while one
is missing. GitHub Actions needs `CLOUDFLARE_API_TOKEN` (Workers Scripts and D1 edit, plus the snuffle.ai zone) and
`CLOUDFLARE_ACCOUNT_ID`.

## Local

```bash
cd server
pnpm install --frozen-lockfile
pnpm typecheck && pnpm test     # tests use a local D1 and a scripted OpenAI; they never call OpenAI
pnpm run check                  # bundles the Worker without deploying
```

To run it against OpenAI, put the secrets in `server/.dev.vars` (ignored by Git) and set
`ASK_REQUIRE_ATTEST=false` there, since the simulator and curl cannot attest:

```bash
printf 'SNUFFLE_OPENAI_API_KEY=%s\nASK_STATE_KEY=%s\nASK_REQUIRE_ATTEST=false\n' \
  "$(security find-generic-password -s snuffle-openai-eval-key -w)" "$(openssl rand -base64 32)" > .dev.vars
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
2. Set both secrets with `npx wrangler secret put`.

### Preview

`preview.snuffle.ai` is the same Worker deployed as `snuffle-preview`, with its own D1 `snuffle-preview` and its own
secrets, for trying a branch on a phone before it is merged. Running the Deploy workflow by hand on a branch other
than main deploys that branch there (`pnpm run deploy:preview`); `scripts/ios-build.sh device --preview` (or
`testflight --preview`) then builds the branch's app pointed at it. Nothing reaches snuffle.ai or its D1. Its one-time setup mirrors the
above: the D1 id is the GitHub secret `SNUFFLE_PREVIEW_D1_DATABASE_ID`, and both secrets are set with
`npx wrangler secret put <NAME> --env preview`. Its usage, packs and test packs are its own; test packs stay on.

The account is on the Workers Paid plan, which the Worker needs: measured on Cloudflare (2026-12-03), account and
pack requests take 1–3 ms of CPU, a tool step 11–25 ms and an answer step 57–144 ms (about 0.23 ms per answer token,
mostly parsing and re-sending the model's stream), far past the free plan's 10 ms and far under Paid's 30 s. The
`enable_request_signal` compatibility flag lets a question stop, uncharged, when the app hangs up.
