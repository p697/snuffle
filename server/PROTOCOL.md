# Ask protocol

问问 answers questions about the person's own products. The app runs the whole question on the phone: it builds the
model's input, reads the person's sources when the model calls a tool, and checks the answer. Platform credentials
never leave the phone.

The model is called one of two ways:

- **Official** (counts against the person's questions): through snuffle.ai, which checks the request, puts in the key,
  model and reasoning effort it is configured with, and relays the provider's event stream back as it arrives.
- **Own key** (Pro only, never counts): straight from the phone to the provider the person configured, with their key
  from the Keychain. snuffle.ai never sees these calls.

Web search is a tool like the others; the phone runs it through snuffle.ai either way, so search keys stay on the
server. snuffle.ai stores metadata only (counts, tokens, cost, timing, error codes), never question, context, tool
output, search or answer text, except a transcript the person chooses to send with feedback (kept 30 days).

## Requests

JSON over HTTPS, `POST` only. Every request carries:

| Header | Value |
| --- | --- |
| `X-Snuffle-Install` | Install id: a random UUID the app keeps in its Keychain (survives reinstalls). |
| `X-Snuffle-Build` | The app's build number (`CFBundleVersion`), an integer. Below `min_build` → 426 `upgrade`. |
| `X-Snuffle-Key-Id`, `X-Snuffle-Assertion` | App Attest key id and an assertion (both base64) whose client data is the exact request body bytes. Required on every `/api/v1/ask/*` request when the server runs with `ASK_REQUIRE_ATTEST=true`. |

Every `/api/v1/ask/*` body carries `appTransaction`: the JWS of StoreKit's `AppTransaction.shared`. Its
`appTransactionId` is the **account**: one per Apple Account, the same on every device. Without one the server answers
403 `account`, unless it runs with `ASK_INSTALL_ACCOUNTS=true` (local runs, tests), where the install is the account.

Bodies that need the plan also carry `entitlement`: the JWS (`Transaction.jwsRepresentation`) of the verified Pro
transaction in effect (`ai.snuffle.pro.monthly`, `.yearly` or `.lifetime`; lifetime when it was bought, even over a
subscription that still renews), or null. One the server cannot use (invalid or
expired) counts as the free plan, not an error.

Errors are JSON `{ "code", "message" }` with an HTTP status:

| Code | Status | |
| --- | --- | --- |
| `invalid` | 400 | The body breaks this protocol. |
| `trial_over`, `quota` | 402 | No questions left (free plan, Pro). |
| `pro` | 402 | Own-key search without Pro. |
| `attest`, `account` | 403 | Attest again and retry once; no usable `appTransaction`. |
| `not_found` | 404 | No such endpoint, or test packs are off. |
| `state` | 409 | The question cannot take another model call (answered, out of calls, or another account's). |
| `model_changed` | 409 | The request is for another protocol than the official model now uses. |
| `upgrade` | 426 | This build is too old. |
| `busy` | 429 | A daily or per-question limit. |
| `region` | 451 | The official model's provider does not serve the asker's country: its edge sees where the request to snuffle.ai came from (OpenAI's `unsupported_country_region_territory`). Not charged. |
| `model` | 502 | The provider failed; the same call may be sent again. |
| `unavailable` | 503 | The day's spending ceiling, the model or search is not configured, or both search providers failed. |

### App Attest

1. `POST /api/v1/attest/challenge` `{}` → `{ "challenge": "<base64url>" }`, valid for 5 minutes and bound to the
   install id (stateless: an HMAC the server can check).
2. The app creates a key (`DCAppAttestService.generateKey`) and attests it with `clientDataHash = SHA256(challenge
   bytes as UTF-8)`.
3. `POST /api/v1/attest` `{ "keyId", "attestation", "challenge" }` (base64) → 204. The server verifies the
   attestation (Apple App Attestation Root CA, nonce, App ID `<team>.ai.snuffle.app`, counter 0, key id) and stores
   the key for the install, replacing any earlier one.

Assertions must carry a counter above the stored one.

## Account

`POST /api/v1/ask/account` `{ "appTransaction", "entitlement", "packs": ["<JWS>", …] }` →

```json
{
  "plan": "subscription",
  "trial": { "used": 5, "limit": 5 },
  "allowance": { "used": 12, "limit": 50, "resetsAt": "2026-12-28T03:12:00Z" },
  "packs": { "left": 20 },
  "testPacks": { "left": 3 },
  "state": "ok",
  "level": 0.76,
  "redeemed": ["2000000123456789"],
  "official": { "protocol": "responses" }
}
```

- `plan`: `free`, `subscription` (monthly or yearly Pro) or `lifetime`.
- `trial`: the account's free questions, once per Apple Account; only the free plan asks with them.
- `allowance`: Pro's questions for the current month of the purchase: months count from its purchase date, so a
  subscription's follow its billing day and lifetime's go on forever. Counted per purchase, whichever accounts share
  it. Null on the free plan.
- `packs`: questions bought as packs (consumable `ai.snuffle.ask.pack`, `pack_questions` each) and not yet used.
  `packs` in the request are JWS of pack transactions; each is credited once per transaction id, to the account that
  sends it first, and listed in `redeemed` so the app can finish it.
- `testPacks`: while packs are not on sale, how many free test packs the account can still take this UTC month; null
  when they are off. See Test packs.
- `level`: `min(1, (plan left + packs left) / plan limit)`, rounded to 2 decimals, for the bar the app shows
  instead of counts.
- `state`: `out` when nothing is left to ask with, `low` when `level` is under 0.2, else `ok`.
- `official.protocol`: how official questions talk to the model now: `responses` (OpenAI Responses) or `messages`
  (Anthropic Messages).

Questions are taken from the Pro allowance, then the trial (free plan only), then packs.

### Test packs

`POST /api/v1/ask/test-pack` `{ "appTransaction", "entitlement" }` → the account, with one more pack. The app offers
it in place of buying a pack only when `testPacks` is not null and the build is not from the App Store (TestFlight,
development and simulator builds). 429 `busy` when this month's are used up, 404 `not_found` while they are off
(`test_packs_per_month` is 0).

## Official model calls

`POST /api/v1/ask/model`:

```json
{
  "questionId": "uuid",
  "appTransaction": "<JWS>",
  "entitlement": null,
  "protocol": "responses",
  "request": { "instructions": "…", "input": […], "tools": […], "tool_choice": "auto", "text": { "format": {…} } }
}
```

`request` is the provider's own request body for one model call. The server keeps only these fields of it, and sets
the rest:

| `protocol` | Kept from the app | Set by the server |
| --- | --- | --- |
| `responses` | `instructions`, `input`, `tools` (`function` tools only), `tool_choice` (`auto` or `none`), `text`, `parallel_tool_calls`, `prompt_cache_key` | `model`, `reasoning.effort`, `max_output_tokens` 8,000, `store: false`, `include: ["reasoning.encrypted_content"]`, `stream: true` |
| `messages` | `system`, `messages`, `tools` (custom tools only), `tool_choice` (`auto` or `none`), `output_config.format`, `cache_control` | `model`, `output_config.effort`, `max_tokens` 16,000, `stream: true` |

A question's last allowed call has `tool_choice` set to `none`. A `protocol` other than `official.protocol` is 409
`model_changed`: the app starts the question's conversation again in the new protocol, under the same question id.

Once admitted, the answer is `text/event-stream`: the provider's events exactly as it sends them, then one of the
server's own:

| Event | Data | |
| --- | --- | --- |
| `snuffle.done` | `{ "outcome": "tools" \| "answered", "account": {…} }` | The call finished. `answered` (it called no tools) charged the question. |
| `snuffle.error` | `{ "code", "message" }` | The provider failed or the stream broke; the question is not charged. `model` may be retried. |

### Charging and limits

- One question costs one unit. Its first model call reserves it; the call that ends without calling a tool answers
  the question and charges it. A failed call, the app closing the stream, `POST /api/v1/ask/stop`, or 10 minutes
  without a model call give it back; a later call takes a unit again.
- 6 model calls per question; `question_searches` (2) official web searches per question.
- An account starts at most `account_daily_questions` questions a UTC day, whatever became of them (429 `busy`);
  past the day's spending ceiling (`daily_usd_ceiling`, model and search spend together) no model call starts (503
  `unavailable`).
- Body ≤ 2 MiB.

`POST /api/v1/ask/stop` `{ "questionId", "appTransaction", "entitlement" }` → the account. Between calls, while the
phone runs tools, no stream is open for the server to see close; without this call the unit would come back only
after 10 minutes. Only a running question of this account stops.

## Web search

`POST /api/v1/ask/search` `{ "questionId", "appTransaction", "entitlement", "query", "byok" }` →

```json
{ "results": [{ "title": "…", "url": "https://…", "text": "…" }] }
```

- `query`: 2–300 characters. Up to 3 results with at most 4,000 characters of text each, public http(s) pages only.
- Official (`byok: false`): the question must be running for this account, and has at most `question_searches`
  (429 `busy` past them). Its cost joins the question's.
- Own key (`byok: true`): Pro only (402 `pro`), at most `byok_daily_searches` per account and UTC day (429 `busy`).
- The provider is `search_provider` (Parallel or Brave); a failed Parallel search is tried once on Brave. Neither
  answering is 503 `unavailable`.

## Feedback

`POST /api/v1/ask/feedback` `{ "appTransaction", "questionId", "note", "transcript" }` → 204.

The person chose to send one answer: `transcript` is `{ "question", "context", "model", "steps": [{ "name",
"arguments", "output" }], "answer" }` as the phone had it (`model`: `official` or `<provider>:<model id>` for an own
key), at most 256 KB of JSON; `note` is their own words, at most 1,000 characters, or null. Kept 30 days, then
deleted. At most `feedback_daily` per account and UTC day (429 `busy`).

## The question on the phone

The app keeps one conversation per question in the provider's own format (Responses input items, Messages content
blocks or Chat Completions messages) and appends every model output and tool result to it unchanged, so reasoning
(OpenAI's encrypted items, Anthropic's thinking blocks, DeepSeek's `reasoning_content`) carries from call to call.
Own-key calls use the provider's adapter for its protocol: OpenAI Responses, Anthropic Messages, or OpenAI-compatible
Chat Completions for Gemini, DeepSeek, OpenRouter and custom endpoints.

- At most 6 model calls; the last, or any call once the conversation passes 200,000 characters, may not call tools.
- At most 8 tool calls per model call; more, unknown tools and unreadable arguments are answered with an error
  output without running anything.
- History: up to 4 earlier turns of the conversation, each answer cut to 2,000 characters. Question ≤ 800
  characters, context ≤ 40,000, a tool output ≤ 24,000.

## Context

The first user message holds `<context>`: JSON the app builds from its last refresh, so simple questions need no
tool call. It holds only the projects in scope (one, or all when the person asks about every project):

```json
{
  "now": "2026-12-02T08:00:00Z",
  "projects": [{
    "id": "5f2c9a1e",
    "name": "Clawket",
    "timeZone": "Asia/Shanghai",
    "currency": "USD",
    "sources": ["posthog", "googlePlay"],
    "notConnected": ["revenueCat", "appStore"],
    "counting": { "people": "person", "active": "any event", "newUsers": "first seen", "revenue": "none", "platforms": ["ios", "android"], "watchedAlone": ["site"] },
    "refreshedAt": "2026-12-02T07:58:00Z",
    "numbers": [
      { "metric": "new_users_7d", "label": "7 日新增", "value": 58, "previous": 94, "against": "previous 7 days" },
      { "metric": "surface:week:site", "label": "官网 7 日活跃", "surface": "site", "value": 310, "previous": 280, "against": "the window just before" }
    ],
    "stores": [{ "store": "googlePlay", "rating": 4.6, "ratings": 120, "toAnswer": 2 }],
    "failing": [{ "source": "googlePlay", "signIn": true }]
  }]
}
```

Project ids are the last 8 hex characters of the project's UUID, lowercase. A number's `label` is what the card
calls it (the person may have renamed it); a surface's own number names its `surface`. `counting.platforms` are the
surfaces whose people are the users; `counting.watchedAlone` are shown with their own numbers but never counted as
users, and a tool kept to one of them (`platform`) counts that surface alone.

## Tools

Function tools the model may call, run by the phone. Arguments are JSON; outputs are compact JSON text of at most
24,000 characters (a longer list keeps its first rows and the output says `"truncated": true`). Dates are
`YYYY-MM-DD` in the project's time zone (RevenueCat: UTC); a range is at most 92 days, `to` defaults to today and is
held there. Today is partial and says so (`"partialDay"`; today's window says `"until"` with the time it was read
to). Every output says what it counted (`"definition"`). A tool that cannot answer returns `{ "error":
"not_available" | "sign_in" | "failed" | "limit", "source", "detail" }` instead of throwing; arguments the protocol
does not allow return `{ "error": "invalid", "detail" }` (an unknown or shared project id also lists the valid ids in
`"projects"`). `project` may be left out when only one project is in scope. Outputs never hold a person's id, name,
email or any single user's row. Optional arguments a provider sends as null count as absent.

| Tool | Arguments | Returns |
| --- | --- | --- |
| `events` | `project`, `days` (1–30, default 7) | The project's events in the window, most people first (≤ 60): name, people, count. |
| `metric_daily` | `project`, `metric`, `event`, `count`, `from`, `to` (default the last 14 days), `breakdown`, `platform` | One row per day (≤ 92 days), optionally one column per breakdown value (top 8 and `(other)`). |
| `metric_window` | `project`, `metric`, `event`, `count`, `window` (default `last_7_days`, or `custom` when `from`/`to` are given), `from`, `to`, `breakdown`, `platform` | Distinct people (or totals) over the window and over the one before it, in total and per breakdown value (top 15, `"more"` when there are others). |
| `retention` | `project`, `weeks` (4–12, default 8) | Weekly cohorts of new people (as the project counts new users) and how many came back in each later week; the current week is partial, weeks not yet come are null. Weeks start on the PostHog project's first weekday. |
| `funnel` | `project`, `steps` (2–4 event names), `from`, `to` (default the last 28 days), `windowDays` (1–30, default 7), `by` (`week` or `none`) | People who did the first step in the range and how many then did each later step in order within `windowDays`, per week of the first step, with conversion. |
| `traffic_sources` | `project`, `from`, `to` (default the last 7 days), `breakdown` (`referring_domain`, `utm_source`, `country`) | Web visitors and sessions by the source of each session's first page view (≤ 15 rows); PostHog web page views only. |
| `revenue` | `project`, `from`, `to` (default the last 28 UTC days) | RevenueCat: the overview (MRR, active subscriptions and trials now; revenue, new customers and active users over 28 days; USD) and per UTC day revenue, transactions, new customers, active subscriptions, MRR, refunds and refunded revenue; a chart RevenueCat does not answer is listed in `"unavailable"`. |
| `reviews` | `project`, `store` (`all`, `app_store`, `google_play`), `stars` (list of 1–5), `days` (1–365, default 30), `limit` (1–40, default 20) | Ratings per store, and the reviews the phone holds: store, stars, date, version, territory, language, title, text (≤ 600 characters), whether answered (null when the App Store was read without a key). Never the author. |
| `web_search` | `query` | Web search results (Web search above): title, URL and text of up to 3 pages, for outside facts only. |

`metric` is one of `active_users`, `new_users`, `pageviews`, `event` (needs `event`; `count` is `people` or
`times`, default `people`), `revenue` and `orders` (a PostHog event that carries revenue; for revenue counted by
RevenueCat the model uses `revenue`). `window` is one of `today` (against yesterday up to the same time),
`yesterday`, `last_7_days`, `last_14_days`, `last_28_days`, `last_30_days`, `custom` (with `from` and `to`), each
against the same number of days just before it, or `this_month` (against the same days of the last month) and
`last_month` (against the month before). `breakdown` is `none`, `platform`, `app_version`, `country` or, for revenue
and orders in `metric_window`, `product`; a value an event does not carry is `(none)`. `platform` keeps one platform
as the card names it (`ios`, `android`, `web`, a surface id or a value of the project's platform property).
Every metric counts the way the project's card does (its people unit, activity event and surfaces); event metrics
and event-based new users count from any surface, and split by platform by the platform of that event.

## Answer

The model's final message is JSON of this shape (structured output where the provider has it; Chat Completions
providers get the shape in the instructions, and a fenced or plain-text reply is still read). The app shows `answer` as it streams in, then checks the
whole object:

```json
{
  "answer": "主要是 Android 少了。\n\nAndroid 7 日新增 12[1]，上 7 天 41；iOS 基本持平，46[2] 对 53。",
  "cards": [{
    "label": "Android 7 日新增",
    "value": 12,
    "format": "count",
    "currency": null,
    "previous": 41,
    "previousLabel": "上 7 天",
    "note": null,
    "source": "posthog",
    "callId": "call_abc"
  }],
  "followUps": ["iOS 正常吗？", "Android 留存变了吗？"],
  "links": [{ "title": "…", "url": "https://…" }]
}
```

- `answer`: plain text in the language of the question, conclusion first, short paragraphs or `- ` bullets, no
  headings or tables. `[n]` right after a number refers to `cards[n-1]` (in Chinese the model often puts it after
  a short unit, "21 人[1]"; the app cites the number with its unit). Markdown links and bold are removed.
- `cards` (≤ 6): `format` is `count`, `money`, `percent`, `rating` or `number` (a count or number with a `currency`
  becomes `money`); `source` is `posthog`, `revenuecat`, `app_store`, `google_play`, `web` or `context`; `callId` is
  the tool call the number came from (null for `context` and `web`). The app keeps a card only when its `value`
  appears in that call's output (or in the context), and drops its `[n]` marker otherwise.
- `followUps`: up to 3 short questions the person might ask next, in their language.
- `links` (≤ 5): pages a web search answer relied on. The app keeps only URLs a `web_search` output returned, without
  `utm_*` parameters.

A final message that is not this JSON is shown as a plain answer without cards.
