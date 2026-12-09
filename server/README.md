# Server

One Cloudflare Worker, `snuffle`, on snuffle.ai. It serves the static site built from `../site` and runs the ask
(问问) API and the optional Stripe OAuth exchange under `/api/*`; every other path goes straight to the static assets without running code. The question
runs on the phone, which talks to PostHog, RevenueCat, Stripe, App Store Connect and Google Play as before; the server
relays official model calls with its own key, runs web searches, keeps the books and takes feedback. The wire format
is in [PROTOCOL.md](PROTOCOL.md). A second Worker, `snuffle-admin` on admin.snuffle.ai, is the owner's view of the same
D1 (Admin below).

```
src/index.ts          /api/* → routes.ts, everything else → the site
src/routes.ts         endpoints, App Attest gate, min build, JSON errors, one log line per request
src/attest/           App Attest: CBOR, attestation and assertion checks, stateless challenges
src/storekit.ts       StoreKit 2 JWS verification (Apple Root CA G3): AppTransaction, Pro and pack transactions
src/account.ts        the account (AppTransaction id), the plan, the wallet's cycle, packs, the account answer, stop, rate
src/policy.ts         the rules: parsing and checking a version, routes and arms, credits, comparing versions
src/relay/            official model calls: routing, request filtering per protocol, the relayed stream, metering
src/search.ts         web search: Parallel, then Brave once
src/feedback.ts       feedback transcripts
src/store.ts          D1: wallets, cycles, runs, calls and searches, packs, feedback, valves; every limit one conditional write
admin/                the admin Worker (wrangler.admin.jsonc): sign-in, pages, rules, settings, retention and alert cron
migrations/           D1 schema, the starting rules and default valves
```

## Endpoints

| Path | What |
| --- | --- |
| `POST /api/v1/attest/challenge` | A challenge for App Attest, valid 5 minutes. |
| `POST /api/v1/attest` | Registers the install's App Attest key. |
| `POST /api/v1/ask/account` | The plan, the credits left this cycle, its features; redeems packs. |
| `POST /api/v1/ask/model` | One official model call of a run, relayed as the provider's event stream. |
| `POST /api/v1/ask/stop` | Stops a run between model calls. |
| `POST /api/v1/ask/rate` | 👍 or 👎 on a run. |
| `POST /api/v1/ask/search` | A web search, official or for an own-key question. |
| `POST /api/v1/ask/feedback` | An answer the person chose to send, kept 30 days. |
| `POST /api/v1/ask/test-pack` | A free pack for test builds while packs are not on sale (Test packs below). |

With `ASK_REQUIRE_ATTEST` `"true"` (production), every ask endpoint needs a fresh App Attest assertion over the exact
body. Every ask body carries the AppTransaction: its id is the account, so the credits and packs follow the Apple Account
across devices. TestFlight and development builds carry a sandbox AppTransaction, signed by Apple like the App
Store's, so they ask snuffle.ai as accounts of their own. Local runs set `ASK_INSTALL_ACCOUNTS` `"true"`, where a
request without one counts its install as the account.

### App Store Server Notifications V2

Set the production and sandbox notification URLs in App Store Connect → App Information to
`https://snuffle.ai/api/v1/storekit/notifications`, version 2. The Worker verifies Apple's signed envelope and
transaction, then records the latest refund or reversal per environment and transaction. A finished pack's
wallet is adjusted even if the app is closed. A refund that arrives before redemption applies when the pack is
first presented. The Worker discards unrelated notifications and does not store notification bodies.
For sandbox acceptance, buy and finish a pack, restore on the same Apple Account, request its refund in the
StoreKit sandbox, then verify one corresponding credit adjustment. Clearing purchase history is not a refund.

## What is stored

D1 holds App Attest public keys and counters, Pro purchases (original transaction id, product, dates, the account
that owns it), redeemed pack transactions, each account's wallet (its bonus credits and when its cycles start)
and cycles (the limit, the credits used), one metadata row per official run (account, plan, feature, rules version,
route and arm, status, calls, tool names, search count, tokens, cost, credits, latency, 👍 or 👎, error code), one row
per model call and per web search (tokens, cost, credits, timing, outcome; never the query), credit adjustments
(refunds, packs, the owner's grants), the daily spend per pool and feedback. Question, answer, context, tool
output and search text are never stored or logged, except a transcript the person sends as feedback. Logs are one
metadata line per request and per model call; Cloudflare's invocation logs are off. OpenAI is called with
`store: false`.

The admin Worker's cron deletes feedback and the per-call and per-search rows after 30 days, and runs, cycles, credit
adjustments and daily spend after 13 months.

## Quota and rules

Official runs are charged in credits (PROTOCOL.md, "Quota"), as in YouMind: $1 of cost is 1,000 credits, times the
model's multiplier for model calls and `search_multiplier` for web searches. A multiplier above 1 earns, below 1
subsidizes; each model's is set in admin.snuffle.ai › 模型 and applies to the next call. Credits come from the cycle's
allowance, then from packs and grants; a run that fails on our side is given back whole. Cycles run `cycleDays` (30)
from the account's first use.

The rules are a JSON document in `policies` (`src/policy.ts` checks it): the cycle length; per plan the allowance, runs
per UTC day, scheduled tasks, own-key web search and features; per plan and feature the route (model, effort,
searches, or weighted arms for experiments); the pack size and the per-run limits. The owner edits a draft at
admin.snuffle.ai › 规则, sees what it gives more or less and what a cycle buys on the last 7 days of real runs, then
publishes it: it applies to everyone at once, open cycles included. Published versions are kept as history; every
publish, multiplier and valve change is logged in `admin_changes`.

Outside the rules, `valves` take effect on the next request: `paused` (features that start no new runs, or `*`),
`pool_free_usd` and `pool_paid_usd` (each pool's daily spend ceiling; past it the pool's new runs are refused, runs
under way finish), `promised_multiple` (the paywall's promise: every paid plan's allowance is at least this many times the free one; a
rule version that breaks it cannot be published), `search_provider` (`parallel` or `brave`), `search_usd_parallel`,
`search_usd_brave`, `search_multiplier`, `byok_daily_searches`, `feedback_daily`, `test_packs_per_month` and `min_build`. `models` lists the
models the rules may route to, with their prices (USD per million tokens), multiplier, efforts and AskEval results. A model missing
there, or without its provider's key, turns its runs off (503) rather than running them unmetered.

### Test packs

Until `ai.snuffle.ask.pack` is on sale in App Store Connect, TestFlight, development and simulator builds "buy" a
pack for free: the app calls `/api/v1/ask/test-pack` instead of StoreKit, and the server credits a pack row with
environment `test`. App Store builds never offer it. Each account may take `test_packs_per_month` (3) per UTC
month, every request needs App Attest, and the runs still count against the pool's ceiling.

Before the App Store release, or once packs are on sale, set `test_packs_per_month` to 0 in the admin; the app then
sells packs through StoreKit.

## Secrets

| Secret | What |
| --- | --- |
| `ASK_CHALLENGE_KEY` | Base64 of 32 random bytes (`openssl rand -base64 32`); keys the App Attest challenges. Changing it only invalidates outstanding challenges. |
| `SNUFFLE_OPENAI_API_KEY`, `SNUFFLE_ANTHROPIC_API_KEY` | The official model providers. |
| `SNUFFLE_PARALLEL_API_KEY`, `SNUFFLE_BRAVE_API_KEY` | Web search. |
| `ADMIN_EMAIL` (admin Worker) | The owner's address: sign-in links and alerts go there, and nowhere else. It must be a verified destination address of the Cloudflare account (Email Routing). |
| `ADMIN_SESSION_KEY` (admin Worker) | 32+ random characters (`openssl rand -hex 32`); signs the session cookie. Changing it signs everyone out. |

Set them with `npx wrangler secret put <NAME>` (`-c wrangler.admin.jsonc` for the admin's). Both configs list theirs
as required, so a deploy fails while one is missing. GitHub Actions needs `CLOUDFLARE_API_TOKEN` (Workers Scripts and D1 edit, plus the snuffle.ai zone) and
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
  printf 'SNUFFLE_PARALLEL_API_KEY=%s\n' "$(security find-generic-password -s snuffle-parallel-key -w)"
  printf 'SNUFFLE_BRAVE_API_KEY=%s\n' "$(security find-generic-password -s snuffle-brave-key -w)"
} > .dev.vars
pnpm dev                        # builds the site, migrates the local D1, serves http://localhost:8787
```

`wrangler types` output (`worker-configuration.d.ts`) is committed; run `pnpm types` after changing `wrangler.jsonc`.

The admin runs on the same local D1. Emails are not sent: wrangler writes each to a file under `.wrangler/tmp/email`
and logs its path, which is where the local sign-in link is:

```bash
pnpm dev:admin --var "ADMIN_EMAIL:owner@example.com" --var "ADMIN_SESSION_KEY:$(openssl rand -hex 32)" --test-scheduled
curl "http://localhost:8793/__scheduled?cron=*/10+*+*+*+*"    # runs the cron once
```

## Admin

`snuffle-admin` (`admin/`, `wrangler.admin.jsonc`) serves admin.snuffle.ai from the same D1. Pages are server-rendered
HTML without script, every value escaped, posts accepted only from its own origin. The grouped navigation becomes a compact tab row on phones. Search by
account ID prefix across environments from the page header or within the selected environment from the account list.

Overview, accounts and runs default to Production. The environment tabs also show Sandbox (including TestFlight),
local tests (Xcode or install accounts), unknown and all environments. The verified AppTransaction determines the account's latest environment and each run's initial environment. Cycle usage follows the wallet owner's latest environment. Migration 0006 classifies old records once
from consistent purchase or pack evidence, leaving ambiguous records unknown. This changes reporting only.

Purchase counts represent original transactions verified by Ask, grouped by their own StoreKit environment.
Validity reflects the last verified dates. Free test packs appear only under all environments. Shared pool spend,
searches and feedback totals always cover all environments.

- 概览: environment-scoped run cost, change from the preceding period, daily cost and run charts, latency and feature usage
  over 7, 30 (default) or 90 UTC days. Daily rows link to runs. Shared budgets are for today; quota and purchase validity
  reflect current state. Search and feedback detail is available for the last 30 UTC days.
- 规则: the draft editor, its problems, what it gives more or less, credits per run and runs per cycle before and after
  on real usage, the worst monthly cost per plan, publishing, and every version.
- 运行: each route and arm over 7 days (answered, failed and stopped shares, latency, credits, cost, 👍 share, follow-up
  share); the filterable list comes first; a run with its calls, searches, credit adjustments and conversation.
- 账户: accounts by last use with filters; one account's cycles, credit adjustments, runs, purchases, packs and
  feedback, and the owner's actions on it, each with a reason: grant credits, give the cycle back, override its
  allowance, block.
- 反馈: the transcripts people sent, readable step by step; delete one sooner than 30 days.
- 模型: effective chat and scheduled assignments, package overrides and weighted groups, model-call spend across all environments
  for seven UTC days, and the catalogue of prices and credit multipliers. Switch a model and effort for one group to
  publish a policy version for new runs. An outstanding rules draft must be resolved first.
- 设置: safety valves grouped by purpose, model and valve change history, sent alerts and a test email.

Signing in: the page emails a single-use link to `ADMIN_EMAIL`, valid 15 minutes (at most 3 per 15 minutes and 20 a
day, since anyone can ask); opening it shows a button, so mail scanners cannot spend it. The session is an HMAC-signed
cookie for 14 days.

Every 10 minutes the cron applies the retention above, finishes idle runs and emails the owner once per hour (or
day) of each: a pool's spend at 80% and 100% of its ceiling, model calls failing (3+ and 30%+ in 30 minutes, with their
error codes), web search failing or falling back to Brave (with codes like `parallel_402`, an empty balance), and new
feedback. Emails carry counts, codes and links, never question text or account ids. They go out through the
`send_email` binding from admin@snuffle.ai, which needs Email Routing on snuffle.ai.

## Deploy

`.github/workflows/deploy.yml` deploys on every push to `main` that touches `site/`, `server/` or the workflow:
it builds the site, applies D1 migrations, then deploys the Worker and the admin Worker. Never run `wrangler deploy` by
hand.

Before the first deploy, once:

1. `npx wrangler d1 create snuffle` and save the id it prints as the GitHub secret `SNUFFLE_D1_DATABASE_ID`. The
   repository is public, so `wrangler.jsonc` keeps a placeholder and the workflow fills it in (it refuses to deploy
   without the secret).
2. Set the secrets with `npx wrangler secret put`, the admin's with `-c wrangler.admin.jsonc`.

There is one environment. A change is tried locally (Local above, with the app's `SNUFFLE_API_URL` pointed at
`pnpm dev`) before it merges.

The account is on the Workers Paid plan: relaying and metering a model call's stream takes more CPU than the free
plan's 10 ms, and stays far under Paid's 30 s. The `enable_request_signal` compatibility flag lets a model call stop,
uncharged, when the app hangs up.

## Stripe OAuth

The optional Stripe App in `stripe-app/` reads the selected account, charges/refunds, their balance transactions and subscriptions.
The iPhone's system authentication session intercepts `https://snuffle.ai/oauth/stripe` and checks
its random state before exchanging the code. The static fallback requires restarting sign-in on the phone.

`GET /api/v1/stripe/oauth` returns the enabled live client ID (otherwise null) and sandbox availability.
`POST` accepts JSON up to 4 KiB containing `livemode` and either `code` or `refresh_token`.
The Worker only calls Stripe's token endpoint with the matching developer key. It checks the returned
scope and mode, then passes the grant to the phone without caching, logging or writing to D1.
Keep invocation logs and traces off. The phone checks the account, stores the tokens in the shared
Keychain and reads Stripe directly. A revoked grant or a lost single-use refresh response requires sign-in again.

1. Use the Stripe Apps CLI in `stripe-app/` to upload the manifest to the developer account.
   Set the external test version in the Dashboard. Use its sandbox OAuth install link and the
   corresponding managed sandbox's restricted API key with only **Connect OAuth — Write**.
   This permission belongs to the developer key. The user's access is read-only as defined by the manifest.
2. Set the GitHub Actions secret `STRIPE_SANDBOX_KEY` and deploy with the main Deploy workflow.
   Set `SNUFFLE_STRIPE_SANDBOX_LINK` in the local Debug launch environment to the external test link.
   Keep the test link private. Verify sign-in, charges/refunds with expanded balance transactions,
   subscription counts, renewal and reconnection after revocation on a signed iPhone.
3. For public use activate the developer account, obtain Stripe review and publish the Stripe App.
   Set GitHub Actions secrets `STRIPE_LIVE_CLIENT_ID` (from the published OAuth URL)
   and `STRIPE_LIVE_KEY` (live restricted key with only Connect OAuth write) and deploy from main.
   Removing the client ID and deploying hides new sign-ins while allowing existing grants to renew.

[Stripe OAuth](https://docs.stripe.com/stripe-apps/api-authentication/oauth) · [External testing](https://docs.stripe.com/stripe-apps/test-app)
