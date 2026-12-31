# Analytics (PostHog)

Snuffle's own usage analytics: anonymous, per install, in the dedicated PostHog organization and project "Snuffle" (US cloud,
UTC). The project is named in `Config/Shared.xcconfig` by its client token, which is write-only and public by design.
This file is the source of truth for events and metrics; change it together with `Snuffle/App/Analytics.swift`.

## Rules

- Business code calls the typed methods of `Analytics`; nothing else imports `PostHog`.
- Track decisions and outcomes: an entry into a flow, a committed change, an attempt and how it ended. A tap is not a
  success. No automatic lifecycle, screen, element, replay or feature-flag capture; no capture in `body`.
- Payloads are small enums, booleans and counts. Never names, emails, account or project ids, keys, tokens, URLs,
  numbers read from a connected source, review or reply text, or error messages (`FailureKind` is the error).
- Identity is the SDK's anonymous install id. `identify` is never called and no person profiles are processed, so an
  "install" is the unit: a reinstall is a new install.
- Analytics never blocks the app: the SDK queues and retries on its own, and an empty token turns it off.
- Unit tests (the app hosts them) and UI tests (`-noAnalytics`) never start the SDK. Never send synthetic events to
  make a chart look populated.

## Context on every event

| Property | Values |
| --- | --- |
| `client_app` | `snuffle_ios` |
| `analytics_schema_version` | `1`; bump when an event's meaning changes |
| `app_environment` | `development` (Debug, or signed with a provisioning profile, like the owner's device builds) or `release` (TestFlight and App Store) |
| `is_pro`, `demo_mode` | booleans; `is_pro` is missing until the first entitlement check of a fresh install finishes |
| `project_count` | the person's own projects (0 in demo mode until they add one) |
| `widget_count` | Snuffle widgets on the home and lock screens, updated on each `app_opened` |

The SDK adds `$app_version`, `$app_build`, `$os_version`, `$is_testflight`, `$is_emulator` and GeoIP location.

Business charts use `client_app = 'snuffle_ios' AND app_environment = 'release' AND $is_testflight = false`.

## Events

| Event | When | Properties |
| --- | --- | --- |
| `app_opened` | The app becomes active (launch or back from the background) | — |
| `tab_viewed` | The person switches tab | `tab`: today, money, reviews (the 商店 tab), ask (the 问问 tab; projects before it replaced 项目) |
| `demo_mode_changed` | Demo mode turned on or off, from anywhere | `enabled` |
| `add_project_opened` | 添加 opens: connecting a service to a project, or a new project | `source`: welcome, home, projects (设置 › 项目), key_file (a `.p8`, or the QR code link of the agent prompt, opened in Snuffle), project (a project's sources, from its page or a number that stopped), ask (问问's button under an answer: connect a service or start a project), money (direct connect row on the empty 收入 tab), store (direct connect row on the empty 商店 tab) |
| `source_connect_resolved` | A sign-in or key check against a platform ends, or an App Store app found without a key is picked (or its search fails) | `platform`, `method` (oauth and key both apply to Stripe, search, saved, agent: an App Store key an agent on the person's computer handed over as a QR code; `device_code` was GitHub's sign-in until 2026-12), `flow` (new_project, existing_project), `outcome` (succeeded, failed, cancelled), `error_kind` on failure |
| `agent_prompt_shared` | The prompt for an AI agent on the person's computer ("让电脑上的 AI 帮你") is copied or shared from a connect page | `platform` (app_store), `via` (copy, share) |
| `project_saved` | A project is created or edited | `is_new`, `source_count`, `has_posthog`, `has_revenuecat`, `has_stripe`, `has_app_store`, `has_google_play`, `has_github`, `has_linear`, `project_count`, `surface_count` (how many surfaces the PostHog events split into: web, extension, each app…; 0 without PostHog), `counted_surface_count` (how many of them are users', counted in the people numbers) |
| `project_deleted` | A project is deleted | `source_count`, `project_count` |
| `card_layout_saved` | "完成" in the card editor | `big`, `small` (metric kinds in order, rows one after another, e.g. `total_users`, `active_week`, `installs`; any other event is `event`, never its name), `rows` (how many small numbers each row holds, e.g. `[3, 2]`), `trend` (traffic curve module shown), `split` (a row per surface when two or more were used, shown), `per_surface` (what each surface row shows when the traffic curve is off: `active_today`, `active_week`, `active_month`), `named` (how many numbers on the card the person renamed), `everywhere` (applied to every project), `dragged` (a number was moved by dragging). A number taken from a dashboard chart is `chart`; one surface's number is `surface_total`, `surface_today`, `surface_week` or `surface_month` |
| `overview_surface_layout` | Switch platform presentation in Overview | `layout` (`cards` or `list`). No project, platform or metric data. |
| `overview_traffic_changed` | The person switches the traffic curve's range or surface filter on an overview project card | `metric` (`uv`, `pv`, `new`), `range` (`today`, `24h`, `7d`, `30d`), `surface_filtered` (boolean). Never the project or surface name, nor any count |
| `counting_changed` | A project's people counting changes: read from a PostHog dashboard (also automatically when a project is added), edited by hand, or set back to Snuffle's own | `source` (dashboard, manual, standard, ask: 问问 changed it at the person's word, undo: taken back from 改动记录 or the change's card under an answer), `has_activity_event`, `condition_count`, `unit` (person, install), `has_platform_property`, `has_since`. Never the event, the conditions, the property or the dashboard |
| `surfaces_changed` | A project's surfaces change in the card editor or on its counting page ("口径"), saved | `surfaces`, `counted`, `alone` (how many surfaces, how many are users', how many watched alone), `conditions` (added by a condition), `merged`, `renamed` (named in this edit), `split` (split by system), `charted` (rows that show a dashboard chart's days). Never a surface's name, rule or host |
| `dashboard_opened` | A PostHog dashboard opens on a project's page | `entry` (chip: one of the dashboards under the project's name, all: the list of every dashboard), `charts` (under_10, 10_29, 30_99, 100_plus), `view` (skim: one row per chart, charts). Never the dashboard's name |
| `dashboard_starred` | A dashboard is starred or unstarred in the list of every dashboard, adding it to the project page's chips or taking it off | `starred`, `starred_count` (dashboards on the chips after it). Never the dashboard's name |
| `chart_pinned` | "放到总览" on a dashboard chart puts it on its project's card | `place` (number: one of its numbers as a small number; surface: the days of one of the card's surface rows), `kind` (trends, funnel, retention, lifecycle, stickiness, table), and for a number `pick` (latest, previous, total) and `renamed`. Never the chart's or the number's name, nor the number |
| `account_removed` | A connection (an account or key) is removed, from 设置 › 连上的服务 | `platform` |
| `refresh_completed` | All project cards have landed. Duration includes sequential card animations and the final settling pause, and excludes independent account-only reads, store listings, and the cat finale | `trigger` (manual, open, connect, retry), `projects`, `failed_projects`, `went_up`, `sale`, `duration_ms` |
| `desk_opened` | Overview actually presents desk mode after the posture settles. No angle, project, readings or scrub events. | — |
| `overview_refresh_replayed` | The overview replays the last completed refresh’s card marks | — |
| `recap_viewed` | The day's receipt or the week's barcodes of the person's refreshes come up: opened from the overview's status line, or turned to inside | `period` (day, week), `earlier` (not the current one), `entry` (status, week_ready: the status line while last week's dot is on, inside). Never how many refreshes nor what they found |
| `cat_played` | The person plays with the cat behind the refresh button: holds it until the cat comes out to be petted, until it brings a gift, or drags off the button to chase the dot | `play` (pet, gift, chase); for a gift `gift` (milestone, orders, review, ahead, sock). Never what the gift says |
| `cat_nudge` | A proactive cat speech bubble appears above the refresh button, is tapped to act, or is dismissed | `action` (`shown`, `tapped`, `dismissed`), `kind` (`revenue_drop`, `metric_drop`, `low_reviews`, `linear_unread`, `github_reviews`, `metric_rise`, `late_night`). Never project names, numbers or text |
| `cat_nudge_setting_changed` | The person changes how often the cat peeks up with proactive questions in 设置 | `frequency` (`natural`, `important_only`, `off`) |
| `cat_look_saved` | The cat's breed/coat, eye colours or accessories change (committed when leaving 设置 › 猫猫的样子 or wearing a keepsake from an award) | `coat` (one of the 20 coat ids), `breed` (bsh, orange, ragdoll, maine, classic, ash, siamese), `odd_eyes` (two different eye colours), `custom_eyes` (not following the app accent), `headwear`, `eyewear` |
| `award_brought` | A refresh the person started ends on a milestone and the cat brings its award (at most one a day) | `kind` (users, first_revenue, mrr, subscriptions, best_day, first_five_star, ratings). Never the number, the product or the store |
| `share_opened` | The share panel (战报卡) opens | `entry` (gift: 晒一晒 on the cat's gift, card: a project card's menu, order, review, answer, screenshot: the strip after a screenshot, milestone: 晒一晒 on an award's certificate, recap: the day's receipt or the week's barcodes), `moment` (today, week, milestone: a users milestone or an award, sales, order, review, answer, refresh_day, refresh_week). Never a number on the card |
| `share_sent` | A share card left the app: saved to Photos, copied, or sent from the system share sheet (only once the sheet reports it was sent) | `moment`, `way` (photos, copy, system), `masked` (只露涨幅), `background` (accent, ink, paper); for the day's or week's numbers `style` (big, receipt, products) |
| `review_requested` | Snuffle asked for an App Store rating: the system dialog at a good moment (iOS shows it at most three times a year and says neither whether it appeared nor what was given), or 设置's 给 Snuffle 评分 opening the App Store | `source` (refresh: the first smooth refresh after three days in a row, award: an award's certificate closed, share: a share card sent, answer: 👍 on an answer, reply: a review reply published, settings). Never anything about the person's products |
| `share_offered` | Snuffle offered a share card by itself | `entry` (screenshot) |
| `share_offer_dismissed` | The person closed that offer with its × | `entry` |
| `refresh_stopped` | The person stops a refresh before every card has landed | `trigger`, `completed_projects` (cards committed before the stop) |
| `refresh_source_failed` | One source could not be read in a refresh (one per source per refresh) | `platform`, `error_kind` |
| `paywall_viewed` | The paywall opens | `reason`: projects (includes tapping a locked project in the Ask scope menu), history, widgets, ask, tasks, cat, general |
| `purchase_resolved` | The purchase sheet ends | `plan` (monthly, yearly, ask_pack: extra 问问 allowance, lifetime: historical only), `reason`, `trial`, `outcome` (purchased, pending, cancelled, failed) |
| `restore_resolved` | "恢复购买" finishes | `source` (paywall), `outcome` (restored, not_found) |
| `ask_dictation_started` | The microphone started for on-device dictation in Ask | — |
| `ask_consented` | The person accepts the AI sharing notice (existing text-only consent is renewed on the first photo) | — |
| `ask_consent_revoked` | The person confirms stopping AI data sharing in Ask settings | — |
| `ask_started` | A question is sent to 问问, including local sample analyses and individually approved sample questions. A sample send does not fire `ask_consented` | `entry` (typed, suggestion: a question under the input on 问问's home, why: 「为什么？」 on 总览, project: a project's page, store: the low reviews or store overview on 商店, todo: 待你处理 on 总览, search: global search on 总览, cat_nudge: proactive cat speech bubble above the refresh button, attached: a new question about what was attached on another tab (问问这个数, 问问这张图; `quote` before build 410), shortcut: Siri, Spotlight, the Shortcuts app or the Action button (`AskIntent`), follow_up, choice: an option an answer asked them to pick between, offer: asked by itself once the person did what a button under an answer offered without the answer waiting, such as connecting a service, retry: manually retrying a stopped or failed question), `scoped` (about one project rather than all), `own_key` (asked with the person's own model key). `has_photo` (one or more photos attached), `attachments` (how many charts or numbers it carries) and `attachment_kinds` (dashboard_chart, answer_chart, card_number). Never the question, photo or what was attached |
| `ask_attached` | A chart, number or record is accepted for the next question. Project-specific picker ids and permission checks stay local | `kind` (dashboard_chart, answer_chart, card_number, screen_chart: a chart Snuffle draws, record: an order or review), `entry` (chart_menu: 问问这张图 on a dashboard chart, card_menu: 问问这个数 on a 总览 card, page_menu: the ask button on a chart, number or tile of a project, 收入 or 商店, or the same held down, record: an order or review held down or asked from its card, metric_sheet: 问问讲讲 or 让问问改 on a number's sheet, order_sheet: 问问这单 on an order sheet, tile_sheet: 问问这张图 on a dashboard tile sheet, reply_sheet: 让问问起草 on the review reply sheet, card_sheet: 追问这个数 on a cited number sheet, search: global search on 总览, picker: the composer's + menu or a typed @, answer: the ask button on a chart under an answer). Never its name or values |
| `ask_evidence` | A person opens an answer source, switches a day or comparison baseline, expands the cohort table, opens a locally answered follow-up or expands a report. Count the first day change, baseline switch and expansion per presentation, and each explicit addition or removal of a follow-up condition. Never record passive progress. | `action` (open_source, select_day, change_baseline, expand_cohorts, expand_detail, attach_selection, remove_selection, expand_report). No day, number, metric, label, query, project or source. |
| `ask_resolved` | A question ends | `outcome` (answered, stopped, failed), `error_code` on failure (a code from `server/PROTOCOL.md`: offline, model, quota, plan, blocked, paused, busy, region, unavailable, upgrade, attest, state, model_changed, invalid; locally, project_locked or project_removed if a scoped run lost access before sending; for an own key also key, limit, provider), `own_key`, `from_task` (asked by a scheduled task at its time rather than by the person), `steps` (sources read and searches), `searches`, `cards` (numbers kept after checking), `images` (pictures from pull requests and issues the answer shows), `duration_s` when answered by a model. Never the question, the answer or a number in it. Not sent when a question is cut off in the background (it goes on later) |
| `ask_settings_opened` | Opens 问问's sheet (allowance, packs, model, memory) | `entry` (home, demo_chat, settings, notice: the pack button on the low or out notice) |
| `ask_conversation_opened` | Opens a past conversation from a list | `from` (home: the capsule on 问问's home back to a conversation still going or not read, list: the drawer of every conversation, searched or not) |
| `ask_change` | A change 问问 made or proposed in the person's PostHog, counting or the app's own arrangement ends | `object` (chart, dashboard, annotation, projectSettings, counting; in the app: appearance, home, card, project, made at once without asking), `verb` (create, update, delete), `asked` (it waited for the person's go-ahead), `outcome` (applied, declined, timed_out, failed, undone). Never its name, query or values |
| `ask_offer` | A button 问问 put under an answer for what only the person can do settles | `kind` (connect, sign_in, new_project, pro, open: a screen), `outcome` (done: they did it while 问问 waited, closed: they closed its sheet without, expired: not opened within a minute or not finished in time, shown: the answer did not wait (a screen to open, or a gap in the answer to fill)). A button the answer went on without sends done again when they do it from it later. Never the service, project or screen's content |
| `change_undone` | A change is taken back from 设置 › 改动记录 | `part` (appearance, home, card, project, counting), `by` (person, ask: who made the change). Never the fields or values |
| `ask_model_set` | The person picks the model 问问 asks (问问设置 › 问问的模型) | `provider` (official, openai, anthropic, gemini, deepseek, openrouter, custom). Never the key or the model id |
| `ask_reported` | The person confirms sending an answer from the feedback sheet | `note` (whether they wrote one). Never the note or the transcript |
| `ask_rated` | 👍 or 👎 on an official answer, or taken back. A new 👎 opens optional feedback | `rating` (up, down, cleared). Never the question or the answer |
| `ask_memory` | A note changes | `action` (saved or forgotten in a conversation, undone under an answer, added, edited, deleted or cleared in the list), `notes` (total after the change). A correction in chat counts as one save. Editing text or scope or confirming a changed source counts as one edit. No event fires when a note becomes inapplicable. Text, scope and source are excluded. |
| `ask_quota_reached` | 问问's allowance runs low (under a fifth left, packs included) or out, once per cycle and state | `state` (low, out), `plan` (free, trial, pro, lifetime). Never the shares |
| `task_created` | A scheduled task is made | `kind` (brief: yesterday's numbers each morning, ask: a question asked again, reminder), `via` (chat: 问问 made it from what the person asked, template: a template on 问问 or in 定时). Never its text, times or projects |
| `task_ran` | A scheduled task's brief or question runs (reminders are only a notification) | `kind`, `outcome` (on_time: within half an hour of its time, late: caught up when the app was next opened, manual: 现在试一次, failed). Never its text or what it found |
| `task_deleted` | A scheduled task is deleted, from its page, the list or the undo under the answer that made it | `kind` |
| `review_reply_resolved` | A reply is published or fails | `platform`, `translated` (sent in the reviewer's language), `drafted` (started from 问问's draft), `outcome`, `error_kind` on failure |
| `order_opened` | An order opened on the 收入 tab has looked for who paid it | `platform` (revenuecat, posthog, stripe), `payer` (person: PostHog's person of the order's event, possible_match, not_allowed: the key lacks audience or customer read access, too_many: incomplete or oversized candidate set, not_found, failed, none: Stripe or a day's orders that could not be told apart). Never the order or the customer |
| `overview_inbox_opened` | Opening the Overview inbox | `badged` (whether the dot was visible) |
| `reporting_zone_changed` | Changing the local reporting preference | `project_override` (project setting vs workspace). No time zone or offset. |
| `folded_range_changed` | Switching the summary on collapsed overview cards | `range` (`today` or `24h`). No projects, metric choices or values. |
| `folded_row_saved` | Saving changed collapsed card placements | `everywhere` (applied to all projects). No metric choices. |
| `overview_card_toggled` | Collapsing or expanding an Overview project card | `collapsed` (new state) |
| `todo_opened` | A cell of 待你处理 in the inbox or on 总览 is tapped | `kind` (reviews: every project's reviews waiting for a reply, opened on 商店; project_reviews: one project's; otherwise a connector's number by its registry id, such as `github.review_requests`, opened on the service), `new` (some came in since the person last looked). Never the count |
| `todo_card_shown` | 待你处理 is taken off 总览 or put back | `shown`, `source` (home: the card's menu; settings: 设置 › 项目) |
| `todo_card_edited` | 编辑卡片 on 待你处理 is saved | `cells` (how many on the card), `reordered`, `removed` / `added` (cells taken off or added beyond the standard ones), `renamed` (how many renamed), `folds_when_clear`. Never the names or counts |
| `review_set_aside` | 不用回 in a review's menu: a recent unanswered review stops waiting for a reply | `platform`. Never the review |
| `search_opened` | Global search expands from 总览's header | — |
| `search_result_opened` | A result is tapped in global search | `kind` (project, metric, chart, board, github, linear, review, code, ask_fallback), `source` (local, remote). Never the query, names or values |
| `search_code_triggered` | Explicit on-demand GitHub code search is triggered from global search | — |

`platform` is `posthog`, `revenuecat`, `stripe`, `app_store`, `google_play`, `github` or `linear`. `error_kind` is a `FailureKind`:
`unauthorized`, `forbidden`, `rate_limited`, `client_error`, `server_error`, `network`, `invalid_response`,
`invalid_key`, `missing_credential` or `other`.

## Metrics

| Metric | Definition |
| --- | --- |
| DAU / WAU / MAU | Unique installs with `app_opened` in the UTC day / last 7 / last 30 days. Never sum DAU. |
| New installs | Installs by the date of their first `app_opened`; not App Store downloads (those are in App Store Connect). |
| Activation | Within 24 h of the first `app_opened`: `source_connect_resolved` succeeded → `project_saved` with `is_new` → `refresh_completed` with `failed_projects = 0`. |
| Demo first | Share of new installs whose first flow is `demo_mode_changed` enabled with `project_count = 0`. |
| Connect success | `source_connect_resolved` by `platform` and `method`: succeeded / (succeeded + failed); cancellations apart. |
| Refresh health | `refresh_source_failed` per `refresh_completed`, by `platform` and `error_kind`; `unauthorized` means a person must reconnect. |
| Engagement | `refresh_completed` per active install per day, by `trigger`; `tab_viewed` by `tab`; installs with `widget_count > 0`. |
| Metric demand | Installs with `card_layout_saved`; which kinds appear in `big` and `small`, how many use a second row, how often `trend` and `split` are turned off, to choose the defaults; `dragged` shows whether dragging is found. |
| Counting trust | Share of PostHog projects with `counting_changed` from `dashboard` (read automatically or chosen) versus left on Snuffle's own. |
| Surfaces | `project_saved` with `counted_surface_count` ≥ 2 (cards that can show a row per surface); `surfaces_changed` per such project, and which parts people touch (`renamed`, `merged`, `conditions`, `counted`, `alone`), to see whether the detected surfaces hold up. |
| Dashboards on the page | Installs with `dashboard_opened` per week, by `entry` and `charts`: whether people read their dashboards in Snuffle and how large; `view` shows whether the one-row view is used; `dashboard_starred` shows whether the starting chips fit; `chart_pinned` by `place` and `pick` shows which of their numbers people want on the card. |
| Who paid | `order_opened` by `platform` and `payer`: how often RevenueCat's events identify a possible payer, how many keys lack lookup permissions, and how often a PostHog order finds its person. |
| Paywall conversion | Installs with `purchase_resolved` purchased / installs with `paywall_viewed`, by `reason` and `plan`. |
| 问问 | Installs with `ask_consented` / installs with `tab_viewed` ask; `ask_started` per asking install per week, by `entry`, and the share with `attachments` > 0; `ask_attached` by `entry` (which way in to talking about a chart is used); `ask_resolved` answered / all, and failures by `error_code`; median `duration_s`; `cards` = 0 shares (answers without checked numbers); `ask_rated` up / (up + down); `ask_quota_reached` by `state` and `plan` against asking installs, and `paywall_viewed` with `reason` ask after it; `ask_change` applied / proposed by `object` and `verb`, and undone against applied (how often a change was unwanted); `ask_offer` done against all by `kind` (whether the person finishes what 问问 hands them); `change_undone` by `by` against `ask_change` applied for the app's parts. Cost and credits used are on the server (admin.snuffle.ai). |
| 记忆 | Compare installs with `ask_memory` saves to asking installs to measure adoption. Compare undo and edit counts with saves to understand how often people revisit a note. The distribution of `notes` shows how close people come to the 40-note limit. |
| 定时 | Installs with `task_created` / installs with `ask_consented` or `tab_viewed` ask, by `kind` and `via`; `task_ran` per task-holding install per week by `outcome` (on_time against late shows how often the notification brings the person in); `task_deleted` within a week of `task_created`. |
| 战报卡 | Installs with `share_sent` per week, by `moment`, `style` and `way`; `share_opened` by `entry` (which ways in are used); `share_sent` / `share_opened` (cards made against panels opened); `share_offer_dismissed` / `share_offered` by `entry` (whether the offers annoy); `masked` share (whether people hide their numbers). New installs a few days after a `share_sent` are not attributable here: compare the site's visits. |
| 刷新回顾 | Installs with `recap_viewed` per week, by `period` and `entry`; `week_ready` against `status` shows whether the dot brings people to last week's barcodes; `earlier` shows whether people look back; `share_opened` with `entry` recap / `recap_viewed`. |
| Retention | D1 / D7 / D30 return with `app_opened` after the first `app_opened`; hide periods not yet complete. |

`purchase_resolved` is what the phone saw. Revenue, trials converting, renewals and refunds come from App Store
Connect; do not compute them from these events.

## Budget

The organization is on the Free plan: 1,000,000 events a month, after which PostHog drops data rather than charging.
A typical active install sends about 10–20 events a day (a few opens and refreshes, some tab switches), so the
allowance covers roughly 1,500–3,000 daily active installs. Check usage on the organization's billing page after each
release; before 700K events in a cycle, cut `tab_viewed` first. Never add a payment method without the owner.

## Changing events

1. Name the question first and reuse an event when one fits.
2. Change `Analytics.swift`, the call sites and this file together; keep the payload rules above.
3. Check real ingestion: run a Debug build on the simulator, then query the project for the new event with
   `app_environment = 'development'`. A build that compiles is not proof that the event arrives.
4. Update affected insights in PostHog.
