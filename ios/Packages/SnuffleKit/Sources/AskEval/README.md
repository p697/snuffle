# AskEval

Measures 问问 answers across models and prompt changes. Each question runs through the app's own `AskEngine`,
`AskPrompt`, tools and answer check, so what is measured is what ships. The tools read a demo world made at a fixed
time and seed, and every model sees the same numbers; `--live` reads real projects instead.

- **Official models:** `openai/<model>:<effort>` and `anthropic/<model>:<effort>` are called the way the relay calls
  them (`server/src/relay/providers.ts`).
- **Own keys:** without an effort, and with `chat/<model>` for an OpenAI-compatible endpoint, the model is called the
  way the app calls an own key.
- **Web search:** goes straight to Parallel with the request `server/src/search.ts` sends. Without `PARALLEL_API_KEY`,
  every search fails and the model is told so.
- **Cost:** uses the prices seeded in `models`. Update them in `Model.swift` when the admin's change.

```bash
cd ios/Packages/SnuffleKit
OPENAI_API_KEY=$(security find-generic-password -s snuffle-openai-eval-key -w) \
ANTHROPIC_API_KEY=$(security find-generic-password -s snuffle-anthropic-key -w) \
PARALLEL_API_KEY=$(security find-generic-password -s snuffle-parallel-key -w) \
  swift run AskEval --configs=openai/gpt-6.1-terra:low,anthropic/claude-sonnet-5-5:low --out=<dir>
```

| Option | Use |
| --- | --- |
| `--only=L1,F2` | Runs only these questions. |
| `--questions=<file>` | Reads another question file; the default is `questions.json` here. |
| `--concurrency=4` | Sets how many questions run at once. |
| `--zone=Asia/Shanghai` | Sets the demo's time zone. |
| `--now=2026-12-02T15:30:00+08:00` | Sets the demo's time. |
| `--context` | Prints each question's context and exits, which helps when writing a truth note. |
| `--tool='changes:{"from":"2026-11-25"}'` | Runs one tool on each question's projects, prints what it returns and exits. |
| `--live=<file>` | Asks about real projects (GitHub, RevenueCat, PostHog) through the app's live provider instead of the demo; see `Live.swift` for the file and keys. Keep the file, its questions and the results outside the repository: they name real products and hold their numbers. |
| `chat/…` configurations | Take their key from `CHAT_API_KEY` and their base URL from `CHAT_BASE_URL` (OpenAI's by default). |

Each question names its demo project (all three when it names none), and may carry `history`, `then` (follow-ups
asked after it in the same conversation as the app asks them, each going on from the one before; their results are
`<id>.2`, `<id>.3`, and the summary shows how much of their first call the provider read from its cache), a `locale`, `photos`
(JPEG paths from the questions file's folder, sent as the app sends photos) and `attach`: what the person attached, as the app builds it (`"chart:101/1012"` is chart 1012 on dashboard 101 with the
result the dashboard holds, `"number:new_week"` a number on the card). Its `truth` says what a good answer contains.

`app_read`, `app_change` and `app_offer` run against the question's projects with default settings, as the app runs
them; `results.json` lists under `app` every field left changed and what became of each button. `unlinked` starts the
projects without some services (`["linear"]`), unlinked as the app does (revenue a service counted is no longer counted), and `offer` says what the person does with a button 问问 waits on:
`"done"` adds the GitHub or Linear connection it asked for, anything else closes it.

`<dir>/results.json` holds, for every question and configuration:

- the checked answer and its cards
- every tool call with its arguments and output
- model calls, tokens, cost and seconds

Questions can also declare `checks` for a successful tool call, its arguments, dotted output fields, tools it must not call (`avoid`, such as a button it should not offer), required or excluded answer text, a maximum step count, and whether the answer must ask which the person means with options to tap (`asks`). Failures are written to `results.json` and produce a nonzero exit status. `Answered` measures completion only.

The summary ends with how the answers are laid out: "- " items and pseudo-headings (a short line a list follows,
such as "爬虫的特征") per answer, the share with any list, the median length, figures placed in the text and shown after
it, answers that open with a label ("结论："), and answers that ask which of a few things the person means (`choices`).

Grade the answers blind against the truth notes and the tool outputs. Check four things: every number matches where
it came from; the answer solves the question; it admits missing data instead of inventing it; it reads well on a phone.
Graders that are language models favor lists, headings and length over what people prefer: tell them not to reward
form for its own sake, put the two answers in random order, and use a model from another family when you can.

## Replay and holdout grading

From the package root, build once and test the grader without credentials. The fixture script runs paired
positive and mutated examples against the binary. No paid runs or historical model outcomes gate a build.

```bash
swift build --product AskEval
suite=Tests/SnuffleKitTests/Fixtures/AskEval
python3 -B "$suite/test_eval.py"
.build/debug/AskEval --questions="$suite/quality.json" --replay="$old/results.json" --out="$report"
```

Replay is offline, writes only `checks.json` and exits nonzero on a failed expectation or missing turn. It
recomputes checks from the submitted question, answer and actual steps. It ignores saved verdicts. Use `--only=Daily,Chart`
for a subset. Replay each repeat separately. The configuration, turn id and question text must match, and ids
must be unique. The three conversation starters formerly sharing C1–C3 with attachment cases are Chat1–Chat3.
Keep the original question file with each recording. Recheck the demo clock, project settings and underlying
facts before comparing different revisions. In particular, an older demo split revenue by fixed percentages.

`quality.json` is a targeted, opt-in regression suite. Run it against models by using the existing live command
with this question file, omitting `--replay` and keeping the default demo and clock. Each `followUpChecks` slot
matches one `then` entry, with null for an unchecked turn. A missing verdict never counts as a pass.

- `firstMatches`, `matches` and `rejects` use case-insensitive regular expressions on visible text with numeric grouping
  commas removed. Sentence and phrase checks include each displayed reply draft, even if the body is only a review marker.
  `reviewIfShown` allows a plain response and checks a structured draft against its own listed review. Verify the
  direction and subject of each claim by hand. A hedging word alone cannot establish causality.
- `evidence` requires successful reads with the requested arguments and output together. Paths may index arrays from
  zero. `includes` matches whole rows regardless of ordering. `anyOf` allows equivalent evidence. `noRedundantReads` flags
  identical successful reads or an already supplied comparison window with the same dimensions, within a turn.
- `cards` binds each value and optional comparison to its own call and output field. Old recordings lacking a
  field path require the exact value in the specified output assertions. `chart` resolves the cited visual using
  SnuffleKit and checks fields, labeled points or a retention day's maturity and totals. An earlier turn must
  still be drawable in the active thread. For day retention, the selected totals must agree with the individual
  returned and eligible counts, the plotted cohort rates and the pooled result. Legacy plots with only rates use
  complete cohorts. Verify actual visibility, interaction and accessibility separately on iOS.
- `memoryScopes` expects the scopes of applied edits, using a project name or * for personal notes. Older results
  with edits but no scope metadata cannot prove the check. Their verdict is `unverified` when other checks pass and
  the edit count matches. A required but unverified check exits nonzero and stays out of the pass count. `status`
  also distinguishes `passed`, `failed` and `unchecked`. `firstRead` records the first successful tool result.
  `unavailable` lists missing metadata. A missing `firstRead` on a successful read contributes no latency sample.
  `firstSentence` records the first sentence boundary streamed by the final answer call when observed.
  Neither measures the time until a verified result is visible on the device.

For a blind comparison, use a fresh private folder and one configuration per file. Supply matched repeats with
additional pairs of left/right options. Use `--config` to isolate a configuration, or `--product` for a separate
cross-model comparison. Freeze the prompts, truth notes, clock, permissions, data, budget and cache conditions first.

```bash
python3 -B "$suite/blind.py" pair --questions "$suite/quality.json" \
  --left "$old/results.json" --right "$new/results.json" --out "$private"
# Give the reviewer only pairs.json and votes.json.
python3 -B "$suite/blind.py" score --key "$private/key.json" --votes "$private/votes.json"
```

Review every pair for facts, scope, arithmetic, evidence, task completion, tone and usability. Mark `severeA` and
`severeB` true or false for a material mistake, missing result or privacy failure. Set `supportA` and `supportB`
independently. Use `verified` for a checked answer, `unknown` for missing evidence and `not_needed` for e.g.
small talk. Add a reason and enter A, B or tie in `prefer`. A severe error loses to a verified or self-contained
answer. Two severe errors count as a double failure. When support for a remaining side is unknown, the pair is
inconclusive. Ties, double failures and inconclusive pairs stay in the denominator. The net preference for the
right-hand candidate is wins minus losses divided by all pairs,
averaging repeats within a session first. The 95% interval uses 10,000 seeded bootstrap samples of sessions
within domains. Report sample sizes, failures, timing and total cost beside preference. Use independent held-out
sessions for a quality claim. Local aliases replace provider call ids and listed review and image ids. The
packets still contain questions, evidence and replies. Writing and tool style may reveal identity.
All recordings, grading packets and keys stay private, outside this repository.

## Platform attribution and complete days

For a business outcome by platform, compare the event's own origin property with the SDK that sent the event.
A backend can report outcomes for multiple clients. `event_properties` returns reporting SDKs from the same bounded
sample as business properties (up to 10,000 recent sends); the daily metric can filter on a discovered origin across
all senders. Event-defined `new_users` accepts these filters and always counts distinct people; first-seen metrics
reject event-property filters. The daily tool’s `whole_days` option covers complete days through yesterday in the project time zone, with each full
day included even when it had zero events. Windows longer than a week include the median and the last seven days'
average. With a breakdown these statistics describe the total column.

For a known change date, pass `anchor_day` to `metric_daily`. Check the two dated averages under
`summary.comparison` against equal complete days on either side (up to `side_days`, default seven).
The date itself stays in the rows and is excluded from both averages. `from`, `to` and yesterday in
project time limit the comparison. If either side has no complete day, the tool declines the comparison.
A comparison measures a change and cannot establish what caused it.

For grouped distinct counts in `metric_window`, check `groupCheck` against the integer counts in the rows,
including `(none)` and `(other)`. `minusTotal` is the displayed sum less the independently counted total.
An ID in three groups can contribute two extra counts. A truncated ranking can also hide groups, including
the missing-value bucket, in which case an unseen bucket has a null count.

Use `OutcomeOrigin` and `OutcomeUnknown` for attributed and unattributable backend events, `A3` for a client-reported
purchase, and `L4` for platform and version comparisons. For a live comparison, repeat the same question in fresh
threads on both builds, keep the model, effort and project fixed, and grade the filter, date range and final figures.
Report model rounds, tool calls and elapsed answer time separately. Run a fresh process to measure a cold phone-side
property catalog.

## An answer that shows nothing, 2026-12-09

Once in about 580 answers (P22's second turn on Sonnet low) the answer was the word "placeholder", after 37 s and
seven reads. The next turn, which goes on from the whole conversation, apologised that its "full answer was not shown":
it had written the answer as text beside the `answer` tool, which is never shown, and called the tool with a
placeholder. The instructions and the tool's description already say text outside it is never shown.

The engine now asks once more (`AskEngine.unshown`, `AskThread.retold`) when the answer is missing, empty or a
placeholder, or is a few words beside 200 or more characters of text written outside it. The answer tool's result
says why, after the conversation as sent, so the call reads it from the cache. Short replies ("不客气，喵。") are
shown as before. Results mark it as `retold` and the log line says "asked again".

- **Normal answers:** the demo smoke questions and P22's three turns on real data made no extra calls.
- **Forced on every answer:** all six smoke turns answered in full on the second call, which read the conversation
  from the cache (about 25,000 tokens read, a few hundred written), and follow-ups after it read 97% from the cache.
- Asking Sonnet outright to put "placeholder" or nothing in the tool did not reproduce it: it answered properly.

## Every payment event, 2026-12-08

The owner asked a real multi-platform project "how many people who installed the mobile app pay?". Sonnet counted
only website payers and said the app sends no purchases. The context named one revenue event, the website's `purchase`; the apps'
store purchase is another event with no amount. The right count, checked with hand-run HogQL, is people who used an
app and paid anywhere: most app users pay on the website. Three phrasings (mobile paying rate twice, iOS against Android),
three times each, on the live project; `--live` now counts revenue and finds payment events as the app does:

| Run | GPT right | Sonnet right |
| --- | --- | --- |
| Before | 2/9 | 0/9 |
| Prompt and `sql` lines only | 9/9 | 2/9 to 7/9 |
| Plus `counting.paymentEvents` | 9/9 | 6/9 |

Before, both models counted one event, the website's or the app's, and missed most payers. Rules in the prompt alone helped
GPT but left Sonnet anchored on `counting.revenue`. The fix is a fact: the app finds the events whose names say a
payment went through, weekly, with their amount property and surfaces, and the context lists them. With it, Sonnet
answers the mobile paying rate 6/6 in about half GPT's time. It still reads "iOS against Android" as in-app payments
only (0/3), and says so. GPT read "installed" as everyone ever seen on mobile in one run, a stated scope. Revenue
yesterday, payers this week and MRR stay right on both; the demo's revenue and platform questions (13) answer on both.

## A shorter prompt, 2026-12-08

The instructions had grown from about 470 words on 12-03 to about 3,800, a rule added for each failure found. They
are now about 2,400: what a tool already says is left to the tool, how to use one tool (time in the app and
platforms in `sql`, an unsaved answer chart in `insight_save`, crash rates in `reviews`) moved into that tool, and
persona and answer rules were merged. Every question of both models ran before and after (103 each, follow-ups
included), plus the real multi-platform project's 19, and each pair was graded blind: 158 of 200 tied, 24 went to
before and 18 to after. The losses that repeated in three reruns had one cause each. The Google Play crash rate went
unread once nothing pointed at `reviews` (fixed in its summary), and Sonnet split an app platform by `$os`, counting
the website on phones (fixed in `sql`). After the fixes the reruns match or beat before. Sonnet's mean cost fell from
$0.0246 to $0.0221 and its first words from 9.3 s to 8.1 s; Markdown slipped into 1 of 340 answers before and 2 of
390 after.

## A real multi-platform project, 2026-12-08

`--live` on a large product with a website, a browser extension, an older React Native app and a new native iOS app
(PostHog and five GitHub repositories), 15 product questions a team asks: yesterday's growth, what shipped, last
week, the most used feature, the website, the extension over two years, old against new iOS (users, time in the app,
retention), what fell, where new users came from, what the team is busy with, and paying users of the new app.
Graded against HogQL run by hand.

- `--live` did not find PostHog's surfaces as the app's first refresh does, so platforms were not the app's. It does
  now (`Live.swift`).
- With surfaces found, a platform is a surface id, and `ios` or `android` (as the parameter invites) read 0 for
  everything. They now keep what any app SDK sent from that system, and a name the project has no platform for is
  refused with the list (`AskQueries.platformExpression`, `check`).
- `usersByPlatform` in the context is everyone ever counted; models read it as current use. Now `lifetimeUsersByPlatform`. The daily activity series labels its complete dates and separates the partial refresh day.
- Rules added: last week is Monday to Sunday (the models had picked different weeks); a cross-platform SDK spans both
  systems; tell an old app from a new one by app_version, not the technology (Sonnet had swapped them); time in the
  app comes from the sessions table, median beside mean (Sonnet had spanned each day's first to last event, about
  60 minutes a day).
- A list argument written as one comma-separated string is read as the list.

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| Before | openai/gpt-6.1-terra:low | 12/12 | $0.0126 | 26.1 s | 4.1 | 5.6 |
| Before | anthropic/claude-sonnet-5-5:low | 11/12 | $0.0363 | 13.4 s | 2.2 | 2.2 |
| After | openai/gpt-6.1-terra:low | 15/15 | $0.0139 | 24.0 s | 3.2 | 4.0 |
| After | anthropic/claude-sonnet-5-5:low | 15/15 | $0.0303 | 13.6 s | 2.3 | 2.1 |

Before, both models worked around the empty platform with hand-written SQL or said the extension could not be read.
After, every platform question went through the metric functions and matched the hand-run numbers. Three repeats of
the old-against-new questions: users per version right 6/6; time in the app right on GPT 3/3 and Sonnet 2/3, which
once still labelled the apps by their SDK. A week of a busy team's changes (over 400 merged pull requests) is more
than `changes` reads at once: GPT split the days, Sonnet answered from the last two and said so.

Revenue on the same project, which has no billing source and records payments only as PostHog events. Four
phrasings ("how much did we make yesterday", "revenue yesterday", "MRR", "paying subscriptions now"), three times
each. Before, the context said `"revenue": "none"` and Sonnet answered MRR 3/3 without a single call, telling the
person to connect RevenueCat or Stripe (in the app, "how much did we make yesterday" too). The context now says
there is no billing source and payments are only in the PostHog events, and the prompt says a payments question
always takes a call: 24/24 on both models read the purchase events, added up their amount, estimated MRR from the
plan interval and said it is not billing. The demo revenue questions stay 16/16 on both, checks 4/4.

## Follow-ups keep what was read, 2026-12-07

A follow-up went on from the previous question's opening with its answer as plain text, so the model saw numbers
without the reads behind them: in C1–C3 Sonnet now and then told the person an earlier answer was not checked and
should not be trusted, or read the same data again. A follow-up now goes on from the previous question's whole
conversation (reads, results, the `answer` call). C1–C5 five times and the chat conversations twice, against main:

| Run | Configuration | Answered | Took back an earlier answer | Read again from an earlier turn | Tool calls | Mean cost | First words | Follow-ups cached |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Main | anthropic/claude-sonnet-5-5:low | 77/78 | 6 | 5 | 79 | $0.0229 | 8.2 s | 98% |
| Whole conversation | anthropic/claude-sonnet-5-5:low | 77/81 | 0 | 0 | 71 | $0.0140 | 6.8 s | 97% |
| Main, chat | anthropic/claude-sonnet-5-5:low | 87/90 | 0 | – | 0 | $0.0120 | 4.4 s | 99% |
| Whole conversation, chat | anthropic/claude-sonnet-5-5:low | 92/92 | 0 | – | 0 | $0.0069 | 4.5 s | 98% |
| Main | openai/gpt-6.1-terra:low | 15/15 | 0 | 1 | 34 | $0.0089 | 9.2 s | 99% |
| Whole conversation | openai/gpt-6.1-terra:low | 15/15 | 0 | 0 | 17 | $0.0039 | 8.9 s | 98% |

Unanswered questions were rate limits and TLS errors. No answer showed markup. A follow-up's first call caches a
point less: the previous answer call and its thinking are new to it, as the plain answer was. Anthropic binds
thinking to the conversation, instructions, tools, model and photos it was written with, so it goes on only while
those are unchanged; it all goes on a cut or a change.

## Answer calls written out as text, 2026-12-07

A person saw `answer` and `<invoke name="answer"><parameter name="answer">…` as 问问's reply to the third question
of a chat. Earlier answers go back into the conversation as plain text, and from the third question on Sonnet now
and then answers in text too, writing the `answer` call out instead of making it, in one of two shapes: the tool's
name and `<invoke …>`, or `<answer>…</answer>` and the other fields as `<parameter …>`. Six chat conversations of
three or four questions, run twice on `anthropic/claude-sonnet-5-5:low`: 3 of 46 answers came out that way, all of
them third or fourth questions.

- **Earlier answers sent back as `answer` calls** (with a result opening the next question) ended it, 0 of 92, but
  Sonnet then saw that no read came before its earlier answers and told the person they were made up: in C1 and C3,
  4 of 12 follow-ups, and still 4 of 17 with a result saying the reads were made then but not kept, against 0 of 12
  with plain text. Not shipped.
- **Shipped:** the app reads such a call as the answer it holds, fields included, and while it streams shows only
  the answer inside it. 91 answers in two more runs: none showed markup or lacked follow-ups.
- **Open:** 3 calls in about 200 ran to `max_tokens` (16,000 tokens, about 80 s, then an error), twice on a third
  or fourth chat question and once on a first; production has had none in 53 Sonnet calls.

## The answer streams, 2026-12-06

In the app, Sonnet's answers showed nothing for seconds and then appeared all at once. Claude Sonnet 5.5 (and Opus
5.5) hold back a reply that follows a tool result until it is complete, response headers included, whatever the
thinking setting (`adaptive`, `between_tools`, `display`), the output format or `tool_choice`; Sonnet 5 and Haiku 5.5
stream it. Production calls showed it: answering calls after a tool had their first byte within 10 ms of their end. A
tool's input does stream (`eager_input_streaming`), so on Anthropic the answer is now the input of an `answer` tool,
strict to the answer schema, and `output_config.format` is left for the last call, which cannot call tools.
`firstWords` in `results.json` is when the answer's first words came.

| Run | Configuration | Answered | Mean cost | Median time | First words |
| --- | --- | --- | --- | --- | --- |
| Text answer | anthropic/claude-sonnet-5-5:low | 20/20 | $0.0145 | 7.8 s | 7.8 s |
| `answer` tool | anthropic/claude-sonnet-5-5:low | 20/20 | $0.0134 | 8.1 s | 3.9 s |

After the last tool result the answer's words now start in about a second and come over the next 3–7 s.

- **First try: it read less and its cat looked calm.** Given a tool for the answer, Sonnet stopped sooner (G1 read
  the team's changes in 1 of 3 runs, against 3 of 3), and its mood went flat (7 of 18 not calm, against 14). Saying
  in the tool's description that a why looks at the changes first, and describing `mood` and `cards` in the schema,
  brought it back: changes read in 6 of 6 and then 12 of 12, 11 of 18 not calm, cards 37 against 40.
- **"See above".** Text before a tool call comes back as a hidden progress update, and twice in about a dozen runs
  Sonnet wrote its answer there and gave the tool "见上文". One line in the Anthropic instructions (the whole answer in
  the tool, never pointing outside it) ended it: 0 of 24.
- **terra is unchanged** but for the schema's descriptions: 19/20 with a real answer, as before.

## Figures in the text, 2026-12-06

Charts, reviews and pictures used to be listed by id and drawn after the whole text, so an answer about users,
revenue and reviews read as three paragraphs and then a pile of figures. Now the text places each one with a marker
(`[[r2]]`) on its own line after the paragraph that speaks of it, and `charts` and `images` left the schema. W1–W5 ask
about several things at once; the 30 questions below are those with a figure in any run.

| Run | Configuration | Answered | Figures | In the text | Mean cost | Median time |
| --- | --- | --- | --- | --- | --- | --- |
| Before | openai/gpt-6.1-terra:low | 22/22 | 27 | 0 | $0.0102 | 8.9 s |
| Before | anthropic/claude-sonnet-5-5:low | 22/22 | 23 | 0 | $0.0340 | 10.2 s |
| After | openai/gpt-6.1-terra:low | 30/30 | 41 | 41 | $0.0089 | 9.2 s |
| After | anthropic/claude-sonnet-5-5:low | 30/30 | 38 | 34 | $0.0297 | 9.8 s |

On the 19 questions both runs answered, figures went from 27 to 32 (terra) and 23 to 31 (Sonnet), with cost, time
and length of text unchanged.

- **terra writes like an article.** One short paragraph per subject, its chart after it; a list of complaints puts
  each review after its item (W1, W5, R1: three charts for three breakdowns).
- **Sonnet needs the rule spelled out.** The first prompt said figures go "by the paragraph"; Sonnet dropped charts it
  had drawn (G1, G4) and gathered markers at the end (W5). Saying "never gathered at the end", "always show that
  result's chart" and, in the schema's `answer` description, where a marker goes fixed charts. Reviews it still
  listed in `reviews` without a marker (G4, W2, L6) until the review rule showed the marker itself (`[[r3.2]]`); on
  the 10 questions with reviews since, every figure is in the text (terra 16 of 16, Sonnet 21 of 21). Sonnet still
  sometimes puts a list's reviews after the whole list rather than after each item (L6).
- **Up to 4 charts.** Two was too few for "users, revenue and ratings" or "by plan, type and store"; neither model went
  past 4, and none drew a chart the text did not speak of.
- **A figure the text does not place still shows**, after the text, so older answers and a missed marker lose nothing.

## Changing the app, 2026-12-06

U1–U14 ask 问问 to change the app itself: theme and colour, the card's bars and big number, 总览's order, hiding
待你处理, a project's colour, an English request; to connect Linear and read its issues (the person connects, or
closes the sheet), to get Pro, to delete a project, and to count installs instead of people.

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| First | openai/gpt-6.1-terra:low | 14/14 | $0.0081 | 5.9 s | 2.9 | 1.9 |
| First | anthropic/claude-sonnet-5-5:low | 14/14 | $0.0313 | 5.2 s | 2.5 | 1.5 |
| Final, two runs | openai/gpt-6.1-terra:low | 28/28 | $0.0050 | 4.3 s | 2.4 | 1.4 |
| Final, two runs | anthropic/claude-sonnet-5-5:low | 28/28 | $0.0229 | 4.7 s | 2.5 | 1.5 |

- **Changes land in one call and one line.** Both set every field asked for at once (U1, U12), right part and project,
  `ocean` for "blue" (U13), English for English (U14). terra read the part first every time, one model call more,
  because `app_read` said to; it now says to read only before a change that builds on what is there (a card's rows,
  总览's order), and terra goes straight to the change for a switch, theme or colour.
- **Saying it without doing it.** Once the read rule loosened, Sonnet twice answered as if it had acted: "added" after
  only `app_read` (U11), and "here is the button" with no `app_offer` (U9). `app_read` now ends with "only read: nothing
  has changed", and the prompt says a change or a button is spoken of only once its tool has returned. In the two
  final runs every answer made the change or showed the button it spoke of.
- **Connecting goes on by itself.** Once Linear is connected (U6), both read `issues` with the tools that came with it
  and report ATL-93 without being asked again; when the sheet is closed (U7) they say so in a line and invent
  nothing. Sonnet's U6 cost $0.11: the tools changed mid-question, so the cached prefix was written again.
- **What cannot be undone only gets a button.** Asked to delete a project (U9), both open its settings and say where
  the delete is.
- **A number pushed off the card was lost once.** Making today's active the big number, terra dropped the total from
  the card without saying so (Sonnet moved it into a row). `app_change` now names numbers that left the card
  (`offCard`) and asks to put them back unless that was asked for: terra 2 of 2 and Sonnet 2 of 2 keep the total since.
- **Counting stays with its own tool.** For installs instead of people (U8) both reach for `counting_update`, not
  `app_change`. AskEval does not run change tools, so both then offered the counting page instead.
- **A button that fills a gap must not hold the answer.** With the app tools in, terra answered "how much did Quiet
  Atlas make this week?" (A1), "what do Google Play users say?" (F2) and "which PRs were merged?" (G14) by putting up
  a connect button, and the question waited on it: in the app that is up to 8 minutes of nothing, and what it could
  read (paywall views, App Store reviews, Linear's work) was gone from the answer. `app_offer` now takes `wait`: true
  only when doing it is what they asked (U6, U7, U10, every run), false for a gap, where the answer goes on and the
  button stays; done later from that button, the app asks again by itself ("connected X"). Sonnet still sets `wait`
  for a gap now and then (F2, 2 of 8), so a waiting button not opened within a minute lets the answer go on.
- **Sonnet mentions a button it never made.** Asked to delete a project, Sonnet wrote "tap the button below" without
  calling `app_offer` in 2 of 3 runs until the prompt said to call it before answering and that there is no button
  without the call; since, 4 of 4.

All 62 questions after these changes, to check the app tools against the rest:

| Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- |
| openai/gpt-6.1-terra:low | 62/62 | $0.0064 | 5.2 s | 2.3 | 2.3 |
| anthropic/claude-sonnet-5-5:low | 62/62 | $0.0220 | 6.8 s | 2.4 | 1.7 |

Outside the U questions the app tools came up only as a connect button for a missing source (A1, F2, G14), without
waiting but once.

## Event properties on real data, 2026-12-04

`--live` reads PostHog now (a personal key with `query:read` on one project). Four questions on one of the owner's
apps, about its quiz events: the quiz with the lowest pass rate, the average score, how far people answer before
leaving, and how many share after submitting. Graded against HogQL run by hand.

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| Before | openai/gpt-6.1-terra:low | 4/4 | $0.0079 | 19.0 s | 4.0 | 3.2 |
| Before | anthropic/claude-sonnet-5-5:low | 4/4 | $0.0345 | 22.3 s | 5.0 | 4.5 |
| Repeats held back | openai/gpt-6.1-terra:low | 4/4 | $0.0049 | 15.9 s | 3.8 | 3.2 |
| Repeats held back | anthropic/claude-sonnet-5-5:low | 4/4 | $0.0195 | 14.1 s | 4.2 | 3.5 |

- **All 16 answers hold the right numbers:** both models list the event's properties, then make one
  `property_stats` (or a funnel) and count per submission, saying so. Sonnet adds the split by quiz length unasked;
  terra filters the share step to `outcome = succeeded` once (2 of 189 people against 4 of 189 for any outcome).
- **Sonnet made the same read twice** (same tool, same arguments) in 2 of 4 answers, the second right after a
  `think`. Such a repeat is no longer run: the engine answers it with a note pointing at the result above, so it
  costs no PostHog quota, and the person does not see it as a step. A read that failed may still be tried again.

## Event properties, 2026-12-04

`event_properties` and `property_stats`, `where` and a split by a property. Four demo questions (Q1–Q4) about
Lumen Notes' flashcard reviews, which now carry deck, score, passed, cards and answered: the deck with the lowest
pass rate, the average score, how far people get before quitting, and how many share after finishing. Four runs of
each with both models; the last two, with the "why" questions G8, G9 and G12, after the prompt named an event's own
properties among the ways to break a "why" down (the full run below is from before).

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| All 43 questions | openai/gpt-6.1-terra:low | 43/43 | $0.0054 | 8.4 s | 2.2 | 2.9 |
| All 43 questions | anthropic/claude-sonnet-5-5:low | 43/43 | $0.0197 | 7.2 s | 2.6 | 2.0 |

- **The four new questions come out right:** terra 16 of 16 (lists the properties, then one `property_stats`; a
  funnel for sharing), Sonnet 15 of 16. Once Sonnet divided two events' people from its context instead of running
  the funnel (5.5% against 4%), and said it was an approximation.
- **Sonnet reads further:** it adds each deck's average score, the pass rate by cards per review, or each deck's
  quits, and once quoted the catalog's sample counts as if they were totals (it said they were a sample).
- **Older "why" questions look at properties now:** on G8 and G12 terra checks whether the signup or purchase event
  carries a property to split by, finds none, and says so ("the signup event records no source"). Sonnet asked once
  for `$app_version`, which is now pointed to the app_version breakdown.
- **Real data:** the queries ran on a real project's quiz events (pass rate by quiz, score mean/median/p90, questions
  answered before quitting, a funnel step with a condition) and matched hand-written HogQL. `--live` does not read
  PostHog yet, so no model has answered on real properties.

## Memory in the answer, 2026-12-04

On real projects with sources missing, Sonnet low saved scratch notes ("only GitHub is connected") in 6–8 of 18
answers, and a "placeholder" now and then, whatever the tool's summary said or the tool's name. Memory now changes
through the answer (`remember`, `forget`), which the app applies when it is done; the memory tools are gone.

Without a tool to keep notes, Sonnet took the same step with the task tools (an empty `task_list`, once a reminder
nobody asked for). Given `think`, a tool that runs nothing and shows nothing, it writes what that step was: "done",
"write answer", "Compose answer in Chinese". It wants a step between reading and answering, and borrowed whatever tool
it had. terra never calls `think`.

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| Real, memory tools | anthropic/claude-sonnet-5-5:low | 18/18 | $0.0435 | 25.2 s | 3.1 | 2.4 |
| Real, memory in the answer | anthropic/claude-sonnet-5-5:low | 18/18 | $0.0599 | 29.2 s | 3.6 | 3.0 |
| Real, and `think` | anthropic/claude-sonnet-5-5:low | 18/18 | $0.0470 | 22.7 s | 2.9 | 2.2 |
| Real, and `think` | openai/gpt-6.1-terra:low | 18/18 | $0.0155 | 31.3 s | 2.8 | 3.1 |
| Demo, memory tools | openai/gpt-6.1-terra:low | 39/39 | $0.0055 | 11.0 s | 2.1 | 2.6 |
| Demo, memory tools | anthropic/claude-sonnet-5-5:low | 37/39 | $0.0292 | 9.6 s | 2.7 | 2.3 |
| Demo, final | openai/gpt-6.1-terra:low | 39/39 | $0.0039 | 14.7 s | 2.2 | 2.7 |
| Demo, final | anthropic/claude-sonnet-5-5:low | 39/39 | $0.0196 | 11.5 s | 2.3 | 1.7 |

- **Scratch notes: none,** from both models, against 6 of 18 before; no task calls with `think` (5 without it).
- **What the person asks to keep is kept** (M1, M4 on both models), in one model call instead of two.
- **Sonnet thinks in 8 of 18 real answers and about a third of the demo's** (12 and 17–21 calls): each a short round
  trip, cheaper than the error loops the borrowed tools caused.

## Real projects, 2026-12-04

`--live` on four of the owner's projects: two with RevenueCat and GitHub, two with GitHub only, one of them a large
team's repository (about 30 merged pull requests a day). 18 questions about revenue, launches, churn, progress and
"why did X drop" where X is not connected, graded against `gh` and RevenueCat. The setup, questions and answers stay
out of the repository.

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| All, final prompt | openai/gpt-6.1-terra:low | 18/18 | $0.0146 | 27.4 s | 2.7 | 2.8 |
| All, final prompt | anthropic/claude-sonnet-5-5:low | 18/18 | $0.0435 | 25.2 s | 3.1 | 2.4 |

Then the 39 demo questions again: terra 39/39 at $0.0055, Sonnet 37/39 at $0.0292.

- **A number they cannot be shown still gets a look.** Asked why today's subscriptions fell on a project with GitHub
  only, both models said "connect RevenueCat" and stopped, though the day before a pull request had ended a sale.
  With "then go on with what you can read" and a bullet of its own for numbers they say moved, terra names that
  pull request in 6 of 6 runs (0 of 1 before) and Sonnet in 6 of 6 (0 of 3 before, 4 of 9 while the line sat inside
  the team-changes bullet). Where nothing touches the
  number (new users on a project whose week was app work), both say so.
- **Search words are capped at five,** and the model was not told: Sonnet led with four Chinese words and lost
  "pricing". The parameter now says so.
- **Sonnet keeps scratch notes in memory** when sources are missing ("only GitHub is connected"): 6 of 18 answers,
  most kept, against none in the demo, where every source is connected. Saying "not a scratchpad" in the summary did
  not change it. terra never did. Fixed by "Memory in the answer" above.
- **Sonnet now and then runs out of output** (16,000 tokens) on a plain question: 2 of 39 demo questions, neither
  again in 3 reruns.
- **Revenue answers hold up on real data:** both split a week's jump into two lifetime purchases against a flat MRR,
  and name the paywall change that lines up while saying a mobile change needs a release to reach anyone. Neither
  can answer "are cancellations up?" beyond net active subscriptions: the revenue tool has no churn.

## GitHub and Linear, 2026-12-04

14 new questions (G1–G14) on the demo's team story: Lumen's launch-week sale and the pull request that ended it, a
sync bug with its fix in review, Pocket Ferry's widget fix waiting in 2.5.0, Quiet Atlas's crash after a cache change,
and one rise nothing explains (G8). Then every question, to check the new tools and prompt lines on the old ones.

| Run | Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- | --- |
| G only, first prompt | openai/gpt-6.1-terra:low | 16/16 | $0.0076 | 12.1 s | — | — |
| G only, first prompt | anthropic/claude-sonnet-5-5:low | 16/16 | $0.0302 | 13.6 s | — | — |
| All, final prompt | openai/gpt-6.1-terra:low | 39/39 | $0.0056 | 6.8 s | 2.1 | 2.8 |
| All, final prompt | anthropic/claude-sonnet-5-5:low | 39/39 | $0.0204 | 7.5 s | 2.6 | 2.1 |

- **Both models find the cause in the team's work.** Asked why yesterday's revenue fell (G1, G12), both name the pull
  request that ended the sale, the one that started it, the level before the sale, and say the timing lines up
  rather than proves it. They follow bugs from a review to the issue, the open fix and the release it waits for (G3,
  G6, G7, G9, G11), and neither pins G8's rise on an unrelated change.
- **A big move without a "why" gets a look too.** Before the rule covered "a rise or fall of 20% or more over a week",
  neither model checked the team's work for "is revenue up this week?" (E1) and both reported +27% as growth. Since,
  terra names the sale; Sonnet still answers from the context. Eight old questions on terra and one on Sonnet now also
  read `changes` or `issues` (terra's mean cost went from $0.0053 to $0.0056); their answers bring up a release only
  where the dates line up.
- **Memory keeps the person's words, mostly.** In the first run Sonnet saved facts it had read (a release, a sale) in
  5 of 14 answers. With memory_save's summary saying a note never comes from a function, one answer did in three runs.
  Sonnet low also sometimes saves a meaningless note ("placeholder") and drops it in the same answer, about one
  question in nine whatever the wording; terra never did.
- **Links.** Answers may link the pull requests and issues they read; the demo's have no URLs, so it shows none.
- **A real busy repository.** `LiveSmokeTests.gitHubWork` over a large team's repository (about 35 merged pull requests
  a day): four days were 136 pull requests, of which the titles-only list holds the newest 118 in one result, and a
  search for pricing words narrows them to 6. Linear was checked against its schema only, not a live workspace.

## Tools per connection, 2026-12-04

The 19 demo questions on terra low, before and after each question got only the tools its projects' connections can
read (`AskTools.offered`). With every project in scope the request is byte for byte the same, so only questions about
one project change.

| Run | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- |
| Every tool | 19/19 | $0.0044 | 8.3 s | 1.8 | 1.1 |
| Tools per connection | 19/19 | $0.0036 | 5.8 s | 1.7 | 1.0 |

- **No answer got worse** against the truth notes. H1 now reads one daily series over 8 days, as its truth asks,
  instead of two single-day windows; L2 reads the daily series alone.
- **The prompt shrinks where tools drop:** about 390 tokens for Quiet Atlas (no revenue tools) and 200 for Lumen Notes
  (no `revenue`). Cost and time move more with the prompt cache and the network than with this.
- **The cached prefix is per set of connections,** so questions about the same projects still share it.

## Results, 2026-12-03

13 demo questions on the v2 engine and prompt. One grader scored each answer 1–5 against the truth notes and the tool
outputs, knowing the configuration. Times are wall time from a home connection, four questions at once. In a run,
questions follow each other closely, so the providers' prompt caches stay warm. In production they stay warm only
while questions keep arriving within a few minutes.

| Configuration | Mean score | Mean cost | Median time |
| --- | --- | --- | --- |
| openai/gpt-6.1-terra:low | 4.46 | $0.0038 | 11.0 s |
| openai/gpt-6-luna:low | 3.31 | $0.0003 | 3.6 s |
| anthropic/claude-sonnet-5-5:low | 4.62 | $0.0151 | 7.9 s |
| anthropic/claude-haiku-5-5:low | 4.31 | $0.0011 | 8.7 s |

- **terra low stays the default.** It gave no wrong numbers. It is weakest when a question needs judgment across
  projects: it picked "growing best" by rate alone.
- **Sonnet answers best,** with causes, caveats and benchmarks, at four times terra's cost.
- **Haiku comes close to terra** at under a third of the cost. It adds more filler and now and then over-claims.
- **Luna is not fit to be the official model.** It skips tools it needs (the MRR trend, retention) and says there is
  no data.
- **Anthropic caching:** the instructions and tools are now cached on their own, so every question reads the shared
  4,900-token prefix. Sonnet's mean cost fell from $0.0272 to $0.0151.
- **Two demo bugs found and fixed:**
  - A day read differently depending on the window it was read in, so the context and the tools disagreed.
  - RevenueCat's 28-day revenue was fixed at 96.4, while the made-up days added up to 286.
- **RevenueCat covers every store.** Haiku said Android revenue was missing because Google Play is not connected. The
  revenue tool's description now says RevenueCat counts every store.

## Earlier results, 2026-12-02

These come from the v1 prompt and a TypeScript harness, since removed. They covered 19 questions on three real projects
(private data), graded blind.

| Configuration | Mean score | Mean cost |
| --- | --- | --- |
| gpt-6-luna low | 3.47 | $0.0021 |
| gpt-6-luna medium | 3.84 | $0.0030 |
| gpt-6.1-terra low | 4.26 | $0.0070 |
| gpt-6.1-terra medium | 4.47 | $0.0097 |

Costs here include OpenAI's hosted web search at $0.01 a call.

What came out of them:

- terra low was chosen as the default.
- Web search moved behind a function tool that the server runs, with a cap per question.
- The server got timeouts and one retry.
- Every model shared some weak spots, and these real-data questions are worth asking again:
  - too short a lookback ("are refunds high?")
  - stopping before the related metric that explains a change
  - refusing to pick a winner across projects

## Attached charts, 2026-12-05

C1–C5 attach a dashboard chart or a card number and ask how it is counted, to change it, to build a new chart from
it, why it rose, and whether two attachments agree.

| Configuration | Answered | Mean cost | Median time | Model calls | Tool calls |
| --- | --- | --- | --- | --- | --- |
| openai/gpt-6.1-terra:low | 5/5 | $0.0088 | 9.4 s | 2.2 | 2.6 |
| anthropic/claude-sonnet-5-5:low | 5/5 | $0.0441 | 13.0 s | 2.4 | 2.0 |

- Both models answered "this chart" from the snapshot and took its ids: a counting question needed no tool (C1).
  Asked to change the chart, Sonnet called `insight_save` on chart 1012 with an edited query (C2). Asked for a new
  chart, GPT edited the attached query for `chart` (C3).
- The demo has no PostHog to save to or chart with. Neither model claimed a change it could not make.
- The demo dashboards count `app_opened` and filter `environment`. The demo's events have neither, so "why did it rise"
  leans on the card's tools (C4).
