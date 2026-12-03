# Ask protocol (toolset 1)

问问 answers questions about the person's own products. The app asks, snuffle.ai relays to the model, and every
data tool runs on the phone: credentials never leave it, and the server only ever sees the question, the aggregates
the tools return and the answer. Nothing but metadata (counts, tokens, cost, timing, error codes) is stored.

## Requests

JSON over HTTPS. Every request carries:

| Header | Value |
| --- | --- |
| `X-Snuffle-Install` | Install id: a random UUID the app keeps in its Keychain (survives reinstalls). |
| `X-Snuffle-Build` | The app's build number (`CFBundleVersion`), an integer; a preview build's "273.40" sends 273. Below `min_build` → 426 `upgrade`. |
| `X-Snuffle-Key-Id`, `X-Snuffle-Assertion` | App Attest key id and an assertion (both base64) whose client data is the exact request body bytes. Required when the server runs with `ASK_REQUIRE_ATTEST=true`; ignored otherwise. |

Bodies may carry `entitlement`: the JWS (`Transaction.jwsRepresentation`) of the newest verified Pro transaction
(`ai.snuffle.pro.monthly`, `.yearly` or `.lifetime`), or null. One the server cannot use (invalid, expired, or shared
by too many installs) counts as the free plan, not an error.

### App Attest

1. `POST /api/v1/attest/challenge` `{}` → `{ "challenge": "<base64url>" }`, valid for 5 minutes and bound to the
   install id (stateless: an HMAC the server can check).
2. The app creates a key (`DCAppAttestService.generateKey`) and attests it with `clientDataHash = SHA256(challenge
   bytes as UTF-8)`.
3. `POST /api/v1/attest` `{ "keyId", "attestation", "challenge" }` (base64) → 204. The server verifies the
   attestation (Apple App Attestation Root CA, nonce, App ID `<team>.ai.snuffle.app`, counter 0, key id) and stores
   the key for the install, replacing any earlier one.

Any later request answered with 403 `{ "code": "attest" }` makes the app attest again and retry once. Assertions
must carry a counter above the stored one.

## Account

`POST /api/v1/ask/account` `{ "entitlement", "packs": ["<JWS>", …] }` →

```json
{
  "plan": "free",
  "trial": { "used": 2, "limit": 5 },
  "allowance": { "used": 12, "limit": 50, "resetsAt": "2026-12-28T03:12:00Z" },
  "packs": { "left": 0 },
  "testPacks": { "left": 3 },
  "state": "ok",
  "level": 0.76,
  "redeemed": ["2000000123456789"]
}
```

- `plan`: `free`, `subscription` (monthly or yearly Pro) or `lifetime`.
- `trial`: always present; only the free plan asks with it.
- `allowance`: the subscription's questions for the current month of the subscription (months counted from the
  transaction's purchase date, so they follow the billing day), or the lifetime purchase's one-time grant
  (`resetsAt` null). Null on the free plan.
- `packs`: questions bought as packs (consumable `ai.snuffle.ask.pack`) and not yet used. `packs` in the request are
  JWS of pack transactions; each is credited once per transaction id, to the install that sends it first, and listed
  in `redeemed` so the app can finish it.
- `testPacks`: while packs are not on sale, how many free test packs the install can still take this UTC month;
  null when they are off. See Test packs.
- `level`: `min(1, (plan left + packs left) / plan limit)`, rounded to 2 decimals, for the bar the app shows
  instead of counts.
- `state`: `out` when nothing is left to ask with, `low` when `level` is under 0.2, else `ok`.

Questions are taken from: the subscription allowance, then the lifetime grant, then the trial (free plan only),
then packs.

### Test packs

`POST /api/v1/ask/test-pack` `{ "entitlement" }` → the account, with one more pack of `pack_questions` questions.
Attested like every ask endpoint. The app offers it in place of buying a pack only when `testPacks` is not null and
the build is not from the App Store (TestFlight, development and simulator builds). `429 busy` when this month's
`testPacks` are used up, `404 not_found` while they are off (`test_packs_per_month` is 0).

## Asking

`POST /api/v1/ask` answers with `text/event-stream` once the request is admitted. Before that, errors are JSON
`{ "code", "message" }` with an HTTP status.

Start a question:

```json
{
  "questionId": "uuid",
  "entitlement": null,
  "toolset": 1,
  "question": "Clawket 7 日新增为什么跌了 38%？",
  "history": [{ "question": "…", "answer": "…" }],
  "context": "{…}",
  "locale": "zh-Hans",
  "timeZone": "Asia/Shanghai"
}
```

Continue it after running tools:

```json
{
  "questionId": "uuid",
  "entitlement": null,
  "toolset": 1,
  "state": "<opaque>",
  "outputs": [{ "callId": "call_abc", "output": "{…}" }]
}
```

`state` is opaque to the app: the server encrypts the conversation so far (AES-GCM, bound to the question and
install) and the app sends it back unchanged. There is no server-side session.

Stop it: `POST /api/v1/ask/stop` `{ "questionId", "entitlement" }` → the account, as from `/api/v1/ask/account`.
Closing a step's stream stops the question too, but between steps, while the phone runs tools, no stream is open:
without this call its unit would come back only after 10 minutes. Only a running question of this install stops;
anything else is left as it is.

### Events

Each event is `event: <name>` and `data: <json>`.

| Event | Data | |
| --- | --- | --- |
| `progress` | `{ "kind": "thinking" }` or `{ "kind": "searching", "query": "…" }` | Optional, any number. The last one repeats after 15 s without an event, to keep the stream open. |
| `delta` | `{ "text": "…" }` | The next piece of the answer text, as the model writes it. |
| `tools` | `{ "calls": [{ "id", "name", "arguments": {…} }], "state": "…" }` | Run these on the phone and continue. Ends the stream; any `delta` before it is dropped. Optional arguments are absent, never null. |
| `answer` | `{ "answer", "cards", "followUps", "links" }` | The finished answer (below). Its text replaces the deltas: markers are renumbered, Markdown removed, links lose `utm_*`. |
| `done` | `{ "account": {…} }` | The question was charged; the account as it now stands. Ends the stream. |
| `error` | `{ "code", "message" }` | Ends the stream; the question is not charged. |

Error codes (HTTP status before the stream, or an `error` event): `invalid` (400), `trial_over` and `quota` (402),
`attest` (403), `duplicate` and `state` (409: a started question id reused, or a state that does not match),
`upgrade` (426: toolset or build too old), `busy` (429: too many questions from this install today), `unavailable`
(503: the day's spending ceiling, or the model is not configured), `model` (the model call failed; sending the same
request again, a Start with the same `questionId` or the same Continue, picks the question up where it was).

### Charging and limits

- One question costs one unit. It is reserved at start, charged when `done` is sent, and returned on `error`, when
  the app stops the question (closes the stream before `done`, or calls Stop), or when a question is not continued
  for 10 minutes.
- 6 model calls per question (the last may not call tools), at most 8 tool calls per step, 2 web searches per
  question.
- An install starts at most a set number of questions a day, whatever became of them (429 `busy`); past the day's
  spending ceiling no question starts (503 `unavailable`).
- Characters are counted as Swift's `String.count`. Body ≤ 2 MiB; question ≤ 800 characters; history ≤ 4 turns,
  each answer ≤ 2,000 characters; context ≤ 40,000 characters; at most 20 packs of ≤ 16,000 characters each; a
  Continue carries 1–8 outputs of ≤ 24,000 characters (the app truncates), answering exactly the pending call ids
  (else 409 `state`); state ≤ 400 KB.

## Context

`context` is JSON text the app builds from its last refresh, so simple questions need no tool call. It holds only
the projects in scope (one, or all when the person asks about every project):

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

Function tools the model may call; the server sends their schemas, the phone runs them. Arguments are JSON;
outputs are compact JSON text of at most 24,000 characters (a longer list keeps its first rows and the output says
`"truncated": true`). Dates are `YYYY-MM-DD` in the project's time zone (RevenueCat: UTC); a range is at most 92
days, `to` defaults to today and is held there. Today is partial and says so (`"partialDay"`; today's window says
`"until"` with the time it was read to). Every output says what it counted (`"definition"`). A tool that cannot
answer returns `{ "error": "not_available" | "sign_in" | "failed", "source", "detail" }` instead of throwing;
arguments the protocol does not allow return `{ "error": "invalid", "detail" }` (an unknown or shared project id
also lists the valid ids in `"projects"`). `project` may be left out when only one project is in scope. Outputs
never hold a person's id, name, email or any single user's row.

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

The server also gives the model a hosted web search (at most 2 per question) for outside facts: benchmarks,
competitors, platform news.

## Answer

The model's final message is JSON with this shape; the server streams `answer` as `delta` events while it is
written, then sends the whole object as the `answer` event.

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
  a short unit, "21 人[1]"; the app cites the number with its unit).
- `cards` (≤ 6): `format` is `count`, `money`, `percent`, `rating` or `number` (a count or number with a
  `currency` arrives as `money`); `source` is `posthog`,
  `revenuecat`, `app_store`, `google_play`, `web` or `context`; `callId` is the tool call the number came from
  (null for `context` and `web`).
- `followUps`: up to 3 short questions the person might ask next, in their language.
- `links`: the pages a web search answer relied on (from the search's citations), else empty.

The app shows a card only when its `value` appears in the output of `callId` (or in the context), and drops its
`[n]` marker otherwise.
