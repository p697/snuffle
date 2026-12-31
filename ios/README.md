# Snuffle for iPhone

SwiftUI app (iOS 18+), a widget extension, and `SnuffleKit`, the package both share.

## Layout

- `Packages/SnuffleKit` — models, the connectors, the demo world and the refresh logic. Builds for macOS too, so its
  tests run with `swift test`. `Connectors/` holds one folder per service (PostHog, RevenueCat, Stripe, the App Store with
  its public reading without a key, Google Play, GitHub, Linear) and `Core/`, which every connector shares: the open `ConnectorID`
  and the registry (`Connectors.all`, the one list of services everything else reads), connections (an account or a
  key; its secret in the Keychain as one of three shapes, `Credential`), the links a project reads through
  (`SourceLink`: any number per project, each connector reading its own through a typed view such as
  `Project.posthog`), token renewal (`TokenBroker`), HTTP and PKCE. A new service is a folder there and a line in
  `Connectors.all`. `LegacyStorage.swift` reads what builds before connectors saved, once. A connector that reads
  numbers (`ReadsNumbers`) declares each one (`NumberSpec`: about a product or about the person, its shelf in the
  card editor, unit, which way is good, hourly or not, a cap such as "2,500+", and for the person's, the page on the
  service that 待你处理 opens) and reads a batch through one connection; a card holds them as `Metric.reading(id)`,
  and a project that starts reading a connector gets its `cardRow` on its card while there is room. Before a refresh, `NumberPlan` (`Refresh/Readings.swift`)
  groups batchable reads by connection and store reads by app. Hourly numbers are read only once their hour is up.
  `ReadingStore` keeps the readings by link and by connection, a failing connection
  keeps its last ones, and each project's snapshot takes its own from there. The App Store's rating and Google
  Play's vitals are read this way. A connector 问问 can read lists its tools (`ProvidesTools`, in `<Name>Tools.swift`
  beside it: a `ToolSpec` each, with its parameters, whether it changes anything, the shapes its results come in and
  how it runs live and in the demo); `AskTools` (`Ask/Tools/`) is the one list, which the request, the checks, the
  steps' titles and `server/PROTOCOL.md`'s tables read, and a question is given only the tools its projects'
  connections can read. What an answer may propose doing with an item a result listed is an `ActionSpec`
  (`AskActions`: the review reply), done only by the person's tap. A tool that changes something outside the
  conversation is a `ChangeTool` (`Ask/AskChange.swift`; PostHog's in `PostHogChangeTools.swift`, counting's in
  `CountingTools.swift`): it reads what it would change first and returns an `AskChange` (each field before and
  after), which the app shows as a card, waits on for the person's go-ahead when it alters or deletes something that
  exists, then makes, with the requests or counting that take it back. A scheduled task's own question is never given
  one.
  `Sources/AskEval` is 问问's evaluation, a macOS command that runs questions through the real engine (its README).
- `Snuffle/` — the app. `App/AppModel.swift` owns state and the refresh choreography (numbers stay on screen; the
  digits that change roll up and the rise is marked, a card that read nothing new says so, and the 总览 title turns
  into the refresh's count while it runs). A button tap or pull admits up to three included projects in display
  order, starting with the open project. Each completed read frees a network slot immediately. On screen, cards lift and reveal their results
  one at a time in that order, without moving (`RevealPlan`). A card lifts on its turn whether or not its read is
  back, and its lift goes only in the same frame as its numbers land. The first card lands no sooner than 650 ms
  into the round; each later card lifts 200 ms after the previous landing and stays lifted at least 450, 300 or
  220 ms for up to three, four to five or more projects. A first meeting waits until 2.4 seconds into the round. A
  card whose read takes over 5 seconds stays lifted while later cards that are back go on, and lands as soon as its
  read returns. Standalone account reads can finish after the cards.
  The app and widget use the same scheduler (`RefreshBatch`). Within each process, `RefreshQueue` allows eight
  refresh HTTP transfers at once, with at most three queries per PostHog project and four background transfers.
  Foreground transfers get the next eligible slot. Apple public lookups and product pages also retain their
  service limits. Identical reads share an in-flight request and small successful responses can be reused during
  the round and its store listing pass (256 entries, 64 KiB each, 2 MiB of payload total). Pulls join an ongoing full
  refresh. No page uses the system refresh control (`.refreshable`): it could stay pinned with a frozen spinner
  after the app left the front or the Duo changed posture mid-refresh. `pullToRefresh` (`Design/PullToRefresh.swift`)
  reads the scroll view's natural overscroll on release. An arrow appears only during the drag, and the list is never
  held down. The cards and refresh button show progress; a project page's pull reads its project first, and on a
  dashboard it reruns the charts, which count what is computing. Tapping the yellow button while reading
  cancels the outstanding reads and saves the cards already revealed. The notice reports how many landed. The
  next tap starts from the beginning. Once all cards land, a tap cuts the cat's finale short and starts again.
  Holding the button plays with the cat instead (`CatPlay`): past 0.45 s it peeks and the lift no longer refreshes;
  at 1.35 s the heart fills and the finger can lift. Around 2 s after touch-down the cat delivers the day's best news from the numbers
  already on the phone (`CatGift`: a total-users milestone, today's orders, a new five-star review, new users ahead
  of yesterday; a sock when there is none). Dragged off the button the finger is a laser dot it pounces on.
  Which projects are read follows the last known Pro status, so a refresh never waits for StoreKit. Only
  what the person starts gets the show (button, pull, 重试, a new connection, or coming back with "打开 App 时自动刷新"
  on); a project read again because its counting, sources, card or followed dashboard changed lands quietly
  (`AppModel.reread`): no cat, no lifted cards, not counted.
  `Design/` holds the odometer, the cat, the refresh button and the icon rules (`Icons.swift`): every icon speaks like
  the tab bar (SF Symbols at medium weight, outlined, filled only while a state is on) in three sizes (`.navIcon` 20 for
  headers and the composer, `.rowIcon` 17 on a `RowIcon` tile, `.metaIcon` 13 for chevrons and small clears; `.primaryIcon` on an ink disc and `.controlIcon` for
  selection circles; inside a label an icon takes the label's font; a row that leads to a tab shows that tab's glyph,
  `RowIcon(glyph:)`, as 问点别的 and 问问设置 do), and a suggested question leads with which way it points
  (`AskSuggestions.Kind.icon`) wherever it is offered. A button stands on glass (`RoundIconButton`, like the navigation bar's
  own), ink (a screen's one primary action) or nothing (secondary actions inside a card). There is one cat in the app: `CatDirector` decides
  where it sits (behind the refresh button, beside 问问's answer while it streams, on 问问's input on its home or while typing, or
  on 「回答好了」)
  and `CatStage` draws it jumping between those seats; between the button and the input, which the keyboard covers
  and uncovers, it ducks behind one and comes up behind the other. On send it rides the composer down until the
  keyboard closes and the newest question reaches its place. A scroll that never settles gets a fade.
  From its first lookup until the words start, `AskToolStage` plays one act all through, chosen by the turn's UUID
  (`AskCatAct`: mostly fishing). `AskCatShow` turns what the agent does into beats rather than changes of act: a
  lookup that starts drops a fish in the water (or another tile into the act), one that comes back is landed on the
  act's next beat and only then joins the stamps, and thinking between lookups keeps the act going with thoughts
  over its head. A show past 25 seconds changes act once, where a bar ends. Reduce Motion keeps the static peek. The
  first words, an approval prompt or cancellation release the stage.
  Turning the lights off or on (`app_change` theme) sends the cat to a lamp that drops in over the answer
  (`AskLampCue`): the setting is made and told to the model at once, but the screen keeps the old theme
  (`AppModel.themeHeld`) until the cat pulls the cord, when `ThemeReveal` draws the light back into the bulb or out
  from it. Off screen or with Reduce Motion the colours cross-fade. The app's own changes (looks, 总览, cards,
  project details) have no card under the answer; 设置 › 改动记录 keeps them to take back.
  When the open conversation finishes answering, the cat returns to the refresh button. Where it sits it lives on its own
  (`CatLife`: blinks, looks about, dozes untouched, purrs when held) and shows how an answer lands, from the
  answer's `mood`. A refresh always tells one story, a sniff, then the biggest news it found (`AppModel.finale`):
  two hops for a sale; for the first read of a product of the person's own, a longer sniff and a slow blink and
  never a celebration; a grin when numbers went up; ears back and a look at the cards when a source failed; a look
  around when nothing changed. A refresh that reaches a milestone (`AwardBook`, in the app group: total users
  100/200/500…, the first money, MRR and subscriptions by tens, the most new users in a day after two weeks watched,
  the first five-star rating, ratings by 100/200/500…; the first read of a number only sets where it stands, a leap
  is a recount) ends on a stare instead: the cat dives into the button and brings the award's card
  (`CatPlay.bring`), which opens a certificate with 晒一晒 (the share panel's `award` moment); one a day, the rest straight to 设置 › 它叼来的. The widget's and
  the listings' reads keep theirs for the next refresh the person starts. Between midnight and five its eyelids
  hang and nothing new gets a yawn. After three
  days without a refresh it is found asleep (two z's) and wakes with a stretch, a yawn and a slow blink before it
  sniffs. It wears a hat on the anniversary of the first refresh and on New
  Year's Day (Lunar New Year too with a Chinese first language), from what it remembers (`CatMemory`: only a date
  and a count). Every finished refresh of the person's own numbers, from the app or the widget, is also written down
  as they saw it (`RefreshLog`, a file per month in the app group: the time, what each project had and how it moved);
  deleting a project takes its numbers out. It never leaves the phone. `Recap/` reads it back (`RefreshHistory`) from
  the overview's status line: the day as a till receipt, the week as barcodes, both with a card for the share panel;
  a dot on the status line says last week's is done. The free version looks back 7 days. The demo's refreshes go to a
  log of their own, after two weeks of made-up ones (`DemoRefreshes`). The widgets draw the same head (`CatFace`) in their top corner, still, as the last refresh left it (`WidgetCatMood`), and a task's notification carries a picture of it peeking up;
  `Cards/` the card editor, the metric library and how numbers are counted (`Definition.swift`). A project's people
  numbers follow its counting (`MetricSettings`): read from its own PostHog dashboard when it has one (automatically
  when the project is added, `DashboardReading`, but only a dashboard that counts people on every surface:
  `SurfaceDetection.reaches`), or Snuffle's own — any event, people, and the surfaces it counts
  (`ProjectSurface`). The first refresh finds a project's surfaces in its last 30 days of events
  (`SurfaceDetection`: website by `$host` and the PostHog project's app URLs, browser extensions, apps by `$lib`
  and `$os`, test hosts, servers). Web events marked `$is_identified = false` go into Web · Anonymous. Other web
  events, including those without the flag, go into Web · Identified. Someone who browses anonymously before the
  site identifies them can appear in both rows. Projects that identify people at sign-in can rename the identified
  row to Web · Signed in. Test hosts and other sites start hidden, as do servers beside a website or app.
  Each event belongs to the first matching surface by rank (`PostHogQueries.surface`). Each surface has a role (`ProjectSurface.role`): its people are users,
  it is watched alone (a website's visitors beside an app's users, kept out of the people numbers) or it is hidden. The
  counting page, 口径 (`Cards/Definition.swift`), sorts and reorders them by role and adds one by a HogQL condition; a
  surface's own sheet (`Cards/Surfaces.swift`) renames it, changes its role showing what that does to the numbers, and
  merges it into another. With 流量曲线 on, the card shows an inline UV / 来访次数 (visits) / New UV curve across Today / 24h / 7d /
  30d, each number with its change on the window before (Today, 7d and 30d also draw that window dashed). 30d is Pro-gated and
  read only when chosen: one 60-day scan per query, cached for an hour, which a refresh reuses. New UV follows the counting: first use, or the sign-up event read
  across every surface, since sign-ups are often sent from a server; a surface row shows "–" for it when sign-ups name
  no surface, and for surfaces watched alone. Visits (the `pageviews` metric, labelled 来访次数, with 人均 N 次 under it: visits over UV for the same window and scope,
  `TrafficBundle.visitsPerPerson`) are PostHog sessions,
  counted in every window they were active in, as people are in UV, so 人均 stays at one or more: a visit going on
  across midnight is one of today's too. Each window's total is counted as a whole (a visit on two days is one visit of
  the week), so the hours and days of a curve can add up to more than it; a
  `$pageview` or `$screen` sent without a session counts as one visit (`PostHogTraffic.visitKey`). Sessions do not
  depend on how a product logs its screens: some send `$screen` once a day per screen to save events, which made a
  count of views fall while people kept coming. They are read beside a custom activity event from that event and the
  page views; a project or surface whose last 14 days had people but no visit shows "–" and says so rather than 0
  (`TrafficSnapshot.tracksPageviews`). A refresh's rises are marked on Today only, the window they add to. With
  每端一行 on, the card shows a row for each users' and alone surface that had people in the last 14 days, when two or
  more did, with a vertical bar chart synced to the active traffic window and tapping a row focusing the curve on that
  surface in place. A people number can also be counted for one surface (`Metric.surface`), and
  each number on the card can be renamed there (`CardLayout.names`). Weeks and months are whole days counting today, as PostHog's charts
  count them; the total reads the whole history once by platform and then adds each day's new people (`UserTally`).
  Snuffle's people queries, charts, comparisons and PostHog event revenue default to UTC, including on upgrade.
  设置 › 统计时区 chooses a fixed zone or follows each PostHog source. 项目设置 can override this or return to the
  workspace default. The source zone stays separate. A preference change recomputes affected days and invalidates
  old readings. RevenueCat and Stripe retain UTC, and native PostHog dashboard tiles keep their source settings.
  In the overview’s More menu, 收起时显示 switches all collapsed summaries between the reporting day (default) and the last 24 hours.
  This preference stays on this device. Expanded charts retain their own ranges. The existing refresh queries read
  both adjacent 86,400-second windows ending at refresh time. Active people, visits and sign-ups are deduplicated
  within each window. Lifetime growth always uses first use. PostHog sales follow the switch, while RevenueCat and
  Stripe sales keep a UTC day label. Switching does no I/O against sources. Older snapshots need one refresh.
  With the traffic curve on, 编辑卡片 › 收起时显示 edits three independent slots. Tap to replace, drag or pick
  another occupied slot to swap. The toggle in this group copies just that row. Missing sources fall back to
  available people metrics. Reset restores the adaptive third slot (revenue when available, otherwise total users).
  Revenue comes from one source per project (收入从哪来, `Money/RevenueSource.swift`), opened from project settings,
  the 口径 page and the top right of the 收入 tab (one project, or a list of them), each choice showing today's amount.
  RevenueCat or Stripe takes over when connected. With PostHog alone, revenue is counted by the event that carries
  money, found without asking (`RevenueEvent`, `PostHogClient.revenueEvents`): the one PostHog's own revenue settings
  name, else the most sent event of the last 7 days with an amount (`value`, `amount`, `revenue`, `price`, `total`)
  and a currency. Projects added before look once on a refresh (`Project.revenueChecked`). An event sent from only
  some surfaces is marked (只含网页); other events with an amount can be picked by hand.
  The + on 总览 opens 添加 (`Connect/AddProjectFlow.swift`): the projects in a row (the one opened last picked, 新项目
  last) over the services as tiles (`SourceSlots`). Beside it in the header, the search button expands the top bar in place into cross-project search (`Search/GlobalSearchView.swift`, `GlobalSearchStore.swift`): instant local matching over projects, card and board numbers (names and explanations), Snuffle charts, cached dashboards and store reviews, plus debounced metadata searches across PostHog saved insights (`GET /insights/?search=…`), GitHub PRs/issues and Linear issues (`SearchTerms` adds bilingual analytics synonyms and exact ticket ref lookup, and GitHub code search runs only on explicit tap to respect its 10/min rate limit). A missing one is connected there and lands in the picked project at
  once. Service entrances use a compact sheet with paired icons, permissions and one primary action.
  Credential help is on demand. App and project pickers expand, as do multi-select repository and team lists.
  The new-project hub keeps inline PostHog login. Public App Store listings can enable replies with
  a personal or team key for the same app, preserving storefronts. A saved account is reused only after the person chooses it, including when there is just one.
  In the hub, a connected one opens its page (`Projects/SourcePage.swift`: account, what
  it reads, signing in again, the reminder, disconnecting). A project's sources, its settings and a number that stopped
  open the same flow locked to that project. A new project connects one source (PostHog follows the counting of its own
  dashboards when they show one, `PostHogLinker`), then shows the card with the sources as tiles; a project that goes by
  the name of a saved one missing those sources is offered to go into it (`Workspace.sameProduct`). The screens explain little in
  words: the tiles, logos and defaults carry it. Store names drop their tagline and the App Store or Google Play icon
  becomes the project's picture automatically (including when a store is connected later or merged in) unless the
  person already picked a picture or reverted to the monogram; the project icon menu also syncs from any connected
  store on demand. `Projects/` holds the board (the people numbers, charts by platform, each number's
  definition, its sources), with everything to change in one menu; one folder per tab. Under a project's name, chips
  switch between that board and its PostHog dashboards (`DashboardBoard.swift`): the starred ones, or until any are
  starred the home dashboard, the ones Snuffle follows and recently opened pinned ones (`DashboardShelf.starters`), plus
  every dashboard (`AllBoards.swift`). Its charts are drawn natively by `InsightCharts.swift` from what
  `InsightShape.swift` reads of each result (trends and SQL charts, funnels, retention, lifecycle, stickiness, paths).
  The board, dashboard series and lifecycle charts, and daily trends in 问问 share `Design/CategoryChart.swift`.
  The x-axis shows as many evenly spaced labels as fit. Tap or drag horizontally to inspect any point,
  including unlabeled days. Tap the same point again to return to the default reading. Daily trends in 问问
  show the highest complete day and the latest day above the bars. The board and dashboards start on the latest point.
  A dashboard opens from PostHog's cached results; a chart without a fresh one is
  run only once it scrolls into view, three at a time (`DashboardRun`), since the query allowance is the whole team's,
  and a pull computes the charts in view afresh. Dashboards over 20 charts open in 速览, one row per chart with its
  latest number (`Glance`). A chart's ⋯ 放到总览 (`PinSheet.swift`) puts it on the card, kept in
  `Project.cardCharts` and run on every refresh: one of its numbers as a small number (`Metric.chart`, today's,
  yesterday's or the span added up, never for people), or, for a count by day, the days of a surface row
  (`ProjectSurface.chart`), which the surface's page switches back; totals across surfaces still count by the rules.
  Google Play only returns the last week's reviews, so
  every refresh (app and widget) lands through `RefreshCache.land`, which keeps the ones read before (newest 500 per
  project), and older ones still waiting for a reply are looked up by id once a day, three per refresh, so a reply
  written in Play Console or a deleted review shows up (`Review.toLookUp`); its crash and ANR rates are Play
  Console's 28-day user-perceived ones, read at most hourly.
  The 商店 tab (`Store/`) puts each project's App Store and Google Play side by side, never merged into one rating:
  `StoreListing` holds what a store shows besides reviews (rating, how the stars split, the rating per region,
  version, Play installs and vitals, the App Store review state with a key). Both stores rate per region and the
  tab can show one region (`RegionsSheet`). The App Store is looked up in all of its ~180 storefronts once a day and in
  the ones with ratings hourly, which also become `AppStoreLink.countries`; without a key its reviews come from
  Apple's public feed, hourly too; a storefront's product page (its star
  split) is read again only once its count moved. Google Play's public page gives each country only its own
  average, and only once enough of its people rated, plus the whole store's count: a few likely countries
  (`GooglePlayRegions`) are read every three days and the ones with a rating every six hours. No Play API gives
  ratings; Play Console's Cloud Storage reports would need a sensitive OAuth scope and the developer account id. A
  store a project lacks is a slot to connect it, which a long press hides for a product not on that platform.
  Ask reads these cached listings without a network call, including for `reviews(limit: 0)`. A rating can
  have no text. The App Store split is available only when all cached storefronts (up to 50) have matching
  totals and five bins. The average weights published storefront averages, which may already be rounded.
  Ask labels the lookup and star-page freshness separately. Play only has regional shares. Review filters
  select written reviews on this phone and leave the cumulative store ratings unchanged.
  Reviews in another language than the app's read translated as they come on screen (`ReviewTranslator`).
  `ReviewLanguage` (SnuffleKit) tells the language from the words, or from what Google Play says when they are too
  few. All automatic translation goes through Google Translate's free endpoints (`GoogleTranslate`: primary
  `translate_a/single` with `clients5.google.com/translate_a/t` fallback on HTTP rejections), combining each review's
  title and body into one request so nothing waits for a download and fewer requests hit per-IP limits.
  A dropped request is tried again at once. When Google still fails, the card shows 翻译 and Google is left alone
  for 30 seconds, then longer each time it keeps failing (up to ten minutes); the missed reviews try again quietly
  when the pause ends, when the app comes back to the screen or is pulled to refresh, or when any request gets
  through. Tapping 翻译 asks Google once more and falls back to the system's translation sheet (straight away after
  three failed pauses).
  The fictional Lumen Notes sync review has a bundled translation and keeps its English original available. An Ask
  draft already in the reader's language is shown as written. A reply can go out translated into the reviewer's
  language the same way.
  A review waits for a reply while it is unanswered, under 30 days old (an answer a month late rarely reaches anyone)
  and not set aside with 不用回 in its menu (`RefreshCache.setAside`, forgotten once no store keeps the review).
  The 总览 toolbar keeps the inbox and a More menu for search, adding, reordering, inbox editing and settings.
  Each unlocked traffic card can fold to a summary without changing the project layout. Fold preferences are local
  and separate from demo mode. Up to four compact platform tiles filter the curve. Longer names and system splits
  keep full rows, and separately watched surfaces stay separate.
  待你处理 in the inbox (`ToDos`, `Home/ToDoCard.swift`) gathers what waits for the person across projects: the reviews
  they can answer (every project's, or one project's as an extra cell), then each connection's numbers that belong to
  them rather than the product (a connector's `.person` numbers, like a review asked of them). What it holds, in what
  order and under which names, where it sits among the project cards and whether it is hidden live in
  `Workspace.toDos` (`ToDoLayout`): its menu edits, moves or hides it (`Home/ToDoEditor.swift`), and 设置 › 项目 lists
  it among the projects to drag and to show again. Opening the inbox acknowledges its dot without marking reviews
  read. Pinning the card on the overview is optional. By default a pinned card shows only while something waits, so someone who
  reads only analytics never sees it; reviews open 商店 on 待回复. Its cells share the card's width evenly (a lone
  one is a single line, four are two by two), and demo mode's made-up Linear account (`DemoWorld.connections`) puts
  its issues and inbox beside the reviews.
  A refresh the person starts shows each cell being read (`AppModel.toDoReads`): a light sweeps across it until its
  source lands. Reviews keep their count until the last project that answers them lands, then roll once; a
  connection's own numbers land with the read that carries them (`RefreshBatch.accountConnections` /
  `cardConnections`), which can be after the last card. A cell that read the same nods its last digit (a tick
  bounces), as an unchanged project number does; one whose connection failed keeps its number in grey with the clock
  of a stopped number.
  设置 › 连上的服务 (`Settings/ConnectionsView.swift`) lists every connection by service: whether it needs signing in
  again, the projects that read through it, the numbers it can put on a card, and what 问问 sends to the model from it
  and may change (`Connector.sendsToModel`, `writes`).
  The 收入 tab (`Money/`) adds up today, 7 or 30 days, or a day picked on its 30-day chart, from the refresh's totals.
  Its 12 个月 and 全部 count by the month (`RevenueMonths`): every month back to the first sale (no further than
  2015), read while one of them is shown, one project at a time. They expire after an hour, or earlier for RevenueCat
  when sales change or a UTC month starts. RevenueCat reads four
  monthly charts split like the days (country, plan, kind, store), PostHog one query by country and product, Stripe
  every payment and refund (50 pages per endpoint at most, past which the read fails rather than undercount). Months
  list no orders and set 12 months against the 12 before only when there was money before them. Cards and widgets can
  show 近 12 个月收入 and 累计收入 (`Metric.revenueYear`, `revenueTotal`): one unsplit monthly read per hour.
  For RevenueCat the card keeps completed months and replaces the current UTC month from the daily chart on each
  refresh. Opening the monthly breakdown also shares its newer totals with the card for that project. Changing
  RevenueCat projects or crossing a UTC month boundary requires a new baseline.
  The 收入 tab requests details (`RevenueDetail`) for its eligible projects. The Snuffle chart picker in 问问
  requests only the selected project. Both share one serial queue and reuse fresh data. Reads follow changes
  to totals, day boundaries and the connected source, with an hourly refresh for subscriptions. The details
  include each day's money split by country, plan, kind of sale and store, its orders, and
  RevenueCat's subscriptions (MRR, set to renew or not, new and churned). RevenueCat gives a secret key no list of
  transactions, so `OrderMatching` works out a day's orders from its splits and keeps them only when exactly one set
  fits; otherwise the day stays one row. PostHog's orders are its payment events, 20 a day at most.
  RevenueCat order details show possible payers. A read-only Audience preview filters by UTC purchase,
  renewal or cancellation day and the available store and store country. Only a complete, exact cohort of up to
  five customers is checked, with one page of up to 100 events per customer. Only matching profiles are read,
  with expanded attributes. A single order takes at most seven requests and a grouped row at most eleven.
  Historical purchases can be missed when a customer's latest purchase changes. A PostHog order's payer is certain:
  the person of its event (`PostHogPayer.swift`). Two queries run side by side, each finding the person by the
  event's uuid within a day of its time: their payment events with their properties (email, name, city, first
  source), and their last year in one row (first and last event, events, the days with one, events per surface,
  most sent events). The second scans the project's year of events, as `person_id` is not in PostHog's sort key:
  about a second warm and up to ten cold on a hundred million events, so the payer shows first. `PersonCard` shows
  the year as a calendar of used and paid days or as a timeline from the first visit to now (the choice is kept),
  with every shown surface, unused ones at 0. Closing the sheet discards its results.
  定时 (`Tasks/`, and `Tasks/` in SnuffleKit) keeps scheduled tasks on the phone (`TaskStore`, a file of its own in
  demo mode): a morning brief, a question asked again, or a reminder. Each task's next times are one-off
  notifications (`TaskNotifications`: 8 per task, 60 in all, redone when tasks change and when the app comes back).
  Nothing wakes the app yet: a brief or a question runs when its notification is opened or the app is next opened
  (`TaskStore.catchUp`, only the latest missed time; within half an hour of it counts as on time) and lands in the
  task's conversation for its current project selection in 问问. Each conversation keeps its last 30 runs.
  Changing the project leaves the earlier conversation on the phone. Returning to that scope reuses it if it
  is still available. The brief (`Brief`) is written on the phone from 问问's
  own tools, without a model: yesterday against the same weekday a week before, led by one finding (a drop of 20% or
  more, a 30-day high, new 1–2 star reviews, a rise of 30% or more, Google Play past its bad-behavior thresholds).
  问问 can list and manage tasks within the question's scope (`TaskTools`). A scheduled question can only list
  them. An all-project question can also manage all-project tasks and move a task between accessible projects. A
  task the plan does not allow gets what the plan can do instead (a reminder at that time) and, under the answer, the
  way to Pro.
  Demo analysis and its suggested follow-ups use the local DemoWorld. Review replies only update the sample.
  Scheduled questions and attachments stay local. A custom text question or retry needs permission for that
  send only. It uses the official model with a clean sample snapshot, no prior thread, personal notes, keys,
  actions or web search. It consumes the current cycle's credits only. Switching modes stops the previous
  mode's in-flight questions and returns to Ask's home. 问问 (`Ask/`) opens on a home with a neutral prompt over the input, which sits a little above the middle
  (`AskHome`, the same input as every conversation's, springing to the foot as one opens), a compact row of quick-action
  pills (@ charts/dashboards, project scope, and the morning brief until a task exists) right below it, and up to three
  suggested questions under a contextual header. The headline can suggest a refresh while available questions retain
  full contrast. The native project menu pairs each name with its saved icon or colored initial and checks the selection.
  Tapping a project that requires Pro opens the
  projects paywall and keeps the current scope and draft. After upgrading, tap the project again to select it. If a chosen project is locked or removed
  before sending, the composer keeps the draft. A capsule above the header leads back to a conversation still going or not read. The top-left button, or
  a swipe to the right, pulls out the drawer of every conversation kept on the phone (`AskDrawer`), today's first,
  each marked by its task, a photo sent in it or the projects its answers read, searched by question or answer and
  deleted by holding. Each conversation opens over the page it came from, with a back button and the left-edge swipe; 问问's
  tab again goes home, and 新对话 goes home with the keyboard up. A sent question flies from the input to the top of the screen and the
  answer streams in under it (`AskProse`: cited numbers drawn with a highlighter, new words fading in; once settled,
  consecutive text blocks between figures and user bubbles render in `AskSelectableText` so selection spans paragraphs
  within the text's bounds and clears on tapping outside or switching tabs). A single checked number opens its
  source in place. Comparisons from separate reads keep both sources, each with its own expandable query.
  VoiceOver and Switch Control keep the focusable number tiles. Only the person
  scrolls the transcript: what the answer brings grows in below the place being read, its figures, cards, buttons and
  next questions rising into place one after another as they land (`Arrival`), and ↓ goes down to the newest once.
  Like an article's illustrations, each figure the answer places
  (`[[r2]]` in its text) shows right after the paragraph that speaks of it, as soon as that paragraph is written, and
  stays there when the answer is done: up to four charts (`AskChartView`: days as bars, a split ranked against the
  window before, a funnel or weekly cohorts drawn as the dashboards draw them, each store's rating as the 商店 tab
  draws it), drawn straight from what the phone read, so no number in a chart passes through the model (`AskVisual`,
  `server/PROTOCOL.md` "Answer"), plus reviews and pictures. Pictures already on the phone remain available
  with their answers. On a cache miss, the original GitHub or Linear read, question, consent and project
  access are checked before fetching and again before saving. Running and finished answers share one
  `AskAnswerView`. One verified chart can use `AskExplorationView` for one or two daily series, signed
  changes between periods, categories or ordered funnel steps. A related question may open a second
  local view. The phone reads up to 14 dates, 8 categories or 6 stages per view from the original results.
  Choosing a day or expanding details never makes another model or source request. A shared image keeps
  the selection. The @ on a paired chart attaches both original reads together, subject to their grants and
  the attachment limit. The picker loads 12 turns at a time, with at most 60 original charts per page.
  Search filters the current page and keeps selections when moving to older or newer answers.
  Inline citations beside a chart avoid repeating the number in a large tile. A missing
  comparison or a verified value without a citation stays accessible in a short row.
  A follow-up may cite a chart or number from a retained earlier turn. Checked
  references resolve locally to the original step, including the original timestamp, without counting as new
  reads. Engagement preserves tenths of a minute. Day retention shows the returned and eligible counts for
  the selected observation day through D30, with a weekly grid on demand. Figures an older answer only
  listed show after its text. An answer about why revenue moved breaks it down by country, plan, kind of
  sale and store against the days before, sums only, never a single order (`AskSales`, read from the 收入 tab's 30
  days). An answer about what
  reviewers say shows up to three of them as the store's cards, each unanswered one with a reply 问问 drafted in the
  reviewer's language (its place kept while the text is written) that opens the reply editor filled in; nothing is published until the person sends it. An answer that lands
  while another tab is in front says 回答好了 above the tab bar. Holding a card on 总览 offers 问问这个数: the number
  rides along with the next question; a dashboard chart's menu offers 问问这张图 the same way, with the chart's id so
  问问 can explain, filter or rebuild it. Charts 问问 draws from PostHog (`chart`, `insight`, `sql`) render as the
  dashboards do. Choosing a day stays local until the person attaches the chart. The input lets them
  remove the selection independently, preserving the original charts. Tapping the same chart after choosing a
  new day updates its selection. Leaving a conversation clears these draft attachments.
  Ordinary attachments retain a local digest of their original project grants and counting. A combined revenue chart
  covers the projects it showed. Adding the same metric or dashboard chart for another project keeps both.
  On send, consent dismissal and retry the app rechecks these grants and asks for a new selection on mismatch.
  An older attachment without source proof remains readable on this phone. A change it makes (`AskChangeCard`) opens the dashboard it touched in a sheet. Every block in a
  conversation is one of a few surfaces (`Design/AskSurfaces.swift`): a card, the same card raised while it waits on
  the person, a one-line strip for what is done or offered in passing, an inset; one set of state marks
  (`StateGlyph`) and three button sizes. A change it asks about shows what moves; once made it folds into a receipt
  with 撤销, and a change to the app is drawn as it looks (`AppEditDiff.swift`: a theme's paper, a colour, a switch)
  there and in 改动记录. A project question can arrange only that project's card and details. All-project questions
  can change appearance and home switches. Reordering home or editing its cells requires access to every project.
  A connection, sign-in, new project or Pro offer resumes the question only after the person completes the
  requested action from its button. Purchases and restores must grant Pro during that presentation.
  问问 keeps in mind what the person tells it to and lasting facts they mention (`MemoryStore`, on the phone
  only, demo mode apart). Each question carries global notes and notes for the projects it may read (`<memory>`).
  When an answer finishes, additions, removals and corrections each get one undo. The same list opens under the answer or in Ask settings.
  A note can apply to all projects or to a single accessible project. The person can edit either its text or
  its scope. Losing access leaves the note local until they explicitly choose a new scope.
  An automatic save copies a short phrase from this very question. One-off choices stay in the conversation.
  A project event definition follows its PostHog connection and resource. A revenue definition follows that
  project's billing source, measure, currency and applicable time zone. When these change, the definition stays
  visible in the same list for confirmation, editing or deletion. Earlier untyped notes stay as written.
  A change to visible notes drops the previous model prefix, preserving the visible conversation. A change
  to project or source access prevents old data from being reused in a follow-up or retry.
  The app also checks the metric definitions for cached results and interrupted questions. A display name or
  refreshed count does not change the check. The original answer and its undo remain available on the phone.
  The + beside the input is a system menu: 拍照, or 从相册选 in the system's picker (no library permission), up to ten
  pictures in one go. An inline library in a sheet was tried and dropped: once loaded, the embedded picker lays
  itself out over the whole screen.
  Ask settings opens from general settings and from the allowance or own-key button on the Ask home and conversation headers. Its balance includes the remaining cycle allowance and unspent top-ups, expressed as a share of one full cycle. When top-ups are held, the sheet shows both balances separately. It also shows the active model provider and local memory. Model provider marks are adapted from LobeHub Icons (see `Snuffle/ProviderIcons-LICENSE.txt`).
  Outside the app, 问问 is an App Shortcut (`AskIntent`: Spotlight, Siri, the Shortcuts app, the Action button) that
  asks the question it carries about every project, or opens 问问 ready to type; its phrases are in
  `AppShortcuts.xcstrings`, checked like the rest by `scripts/localization.py`.
- `SnuffleWidgets/` — home (`systemSmall`, `systemMedium`, `systemLarge`) and lock screen widgets with an in-widget
  refresh button. They also build `Snuffle/Design/CatGeometry.swift` and `CatFace.swift`, so the cat in their corner
  is the app's own.
- A one-time sample send never grants ongoing AI consent. The bolt on Ask home and in a sample
  conversation opens the real allowance and StoreKit purchases. Only this explicit billing flow may read
  the account without AI consent. A top-up is credited when the relay acknowledges its transaction ID.
- `SnuffleUITests/` — end-to-end tests in demo mode.
- `ANALYTICS.md` — the PostHog events, their properties and the metrics built on them.
- `marketing/app-store/logos/snuffle.png` is the full-resolution icon master and the poster logo. From the repository
  root, run `swift ios/scripts/render-icon.swift` to export the three app appearances, the shared in-app mark,
  site icons, admin icon and Stripe app icon. Then run `site/scripts/media.sh --cards-only` to refresh the social cards.
  The interactive cat and widgets still use `Snuffle/Design/CatGeometry.swift`.
- `scripts/localization.py` — syncs, checks and fills the string catalogs (see "Localization").

## Composing a question

The + menu offers the camera, the photo library and the chart or number picker. Typing @ also opens that picker.
The three menu icons use the rounded outlines of the tab bar. Photos and data have separate attachment limits.

The picker (`Ask/AskAttachPicker.swift`) shows one project at a time, switched by the chips at the top: this
conversation's charts, the card's numbers, then a tab per dashboard on the project's shelf and one for Snuffle's own
charts (days, platforms, revenue, subscriptions, ratings). "全部 N", kept at the end of the tabs, lists every dashboard
of the project (`AllBoardsView`, as on the project page); one opened there joins the tabs until the picker closes,
without changing the shelf. Up to four can be picked; the bar at the bottom attaches them in the order picked. Each is
drawn as an `AskThumb` (its number and the chart's shape), the same in the picker, the input and the sent question.
Dashboard charts run as they come into view, like on the project page. Hold one down to see it large. Search looks
across every project: charts of the shelf's dashboards (read if not loaded yet) and of those opened, and every
dashboard by name, which opens as a tab.

### Dictation

With nothing typed or attached, the composer's ink button is the microphone; once there is a draft it becomes Send
and the microphone steps beside it. Tap the microphone to dictate into the current draft. Tap it again to edit, or
tap Send while speaking to include the final words. If finalization stalls for 1.2 seconds, the visible draft stays available
for review. A session ends at the existing 800-character question limit or after two minutes.

From preparation through finalization, the composer takes the cat immediately,
with or without the keyboard. Refreshes and answers cannot move it until dictation ends.
While listening, the cat and five bars follow microphone volume. Each tap samples up to 128 frames,
and only the recording controls read the envelope, at up to 15 Hz. Reduce Motion keeps the ears,
halo and bar heights still. The live preview pins the newest lines to the bottom and underlines
up to ten provisional characters. Stop resumes editing at the end. Cancel restores the original draft.

SpeechAnalyzer transcribes on device as audio arrives, preferring SpeechTranscriber and using DictationTranscriber
where it covers additional devices or languages. First use may download the language asset. On iOS 18 the
app requests on-device recognition from SFSpeechRecognizer. Device and language support vary. Audio stays
in memory and the normal Ask consent applies to sending the text.

## iPhone Duo & Adaptive Layout

Every screen and new feature must work cleanly across standard slab iPhones, iPhone Duo (outer display, unfolded inner
portrait, unfolded inner landscape, partially folded postures) and Split View multitasking. Never check device model
names or hardcode fixed screen dimensions; read `@Environment(\.adaptive)` (`Design/AdaptiveLayout.swift`), published
by `AdaptiveLayoutHost` at `RootView`.

### Chrome modes (`AdaptiveMetrics.Chrome`)

Following Apple's iOS 27 HIG for iPhone Duo, navigation uses two chrome modes driven synchronously by
`AdaptiveLayoutHost`'s wrapping `GeometryReader` and `@Environment(\.toolbarVerticalEdge)` (with an asymmetric
safe-area fallback):

- **Bottom Tab Bar (`.bottomBar`)**: used whenever no vertical system bar is active — standard slab iPhones, Duo
  unfolded inner portrait (`669 × 951 pt`, inner tabs centered to `520 pt` max width inside the full-width bar), and
  compact Split View panes. Hosts the floating `TabBar` with centered `76 pt` yellow `RefreshButton`; scrolling pages
  pad their bottom with `.clearsTabBar()`. Keyboard visibility follows this scene's keyboard-avoiding layout, so a
  missing keyboard notification during a fold cannot strand the navigation bar and refresh button offscreen.
- **Unified Vertical Side Rail (`.verticalRail(edge)`)**: used on **both** iPhone Duo's folded outer display
  (`466 × 678 pt`) **and** unfolded inner landscape (`951 × 669 pt`), occupying iOS 27's asymmetric side vertical strip
  directly below the `234 pt` top clearance reserved for the camera hole, vertical clock, signal ring, and pushed `<`
  back button. Pairs a floating Liquid Glass tab capsule (`68 pt` wide, 4 roomy `56 pt`-tall tabs with `20 pt` icons
  and `12 pt` labels) with an open-air cat peeking stage and a standalone floating `66–68 pt` yellow `RefreshButton` in
  the bottom thumb corner. The capsule and refresh button share the status indicators' axis, normally 48 pt
  from the outer edge. Only the rail overlay uses this alignment. The content and the hinge layout use the
  actual safe area. Keeping tabs inside the system's trailing strip eliminates the empty right column on inner
  landscape and reclaims the full `~867 pt` width for dual-pane content. `VerticalSideRail` stays mounted whenever
  `.verticalRail` is active (never gated on keyboard notifications), and `RootView` keeps a single stable `tabStack` so
  fold/unfold transitions preserve scroll position and navigation state.

### Screen & component guidelines

- **Tabletop on Overview**: a horizontal fold on the wide portrait display opens the desk after 400 ms at
  65–140 degrees. The desk stays until the hinge leaves 50–150 degrees or is no longer partially open.
  Exit with the close button to stay on the normal page until the next fold. The cat sits by the fold and
  returns to the button to refresh. The selected project goes first in the normal manual refresh.
  The optional 15-minute keep-awake switch ends on exit or interruption. There is no extra polling.
  Each refreshable, unlocked project keeps up to 48 readings in memory while the desk is visible, pinning
  the first successful reading (possibly cached) as the timestamped comparison. A new project day, headline,
  counting rule or currency starts a new baseline. Switching tabs or unfolding discards the replay.
- **Dual-pane inner landscape (`adaptive.usesDualPane`, `contentWidth >= 680`, ~`867 pt` after the trailing vertical rail)**:
  - **Unified pane header & button standard**: every top-level pane (left and right) uses `.padding(.top, adaptive.paneTopPadding)` (`14 pt` on Duo / regular width, `8 pt` on standard slab iPhone) so top controls share one horizontal baseline and stay clear of Duo's rounded top corners when the status bar is vertical. All circular header action buttons are uniform `44 × 44 pt` `RoundIconButton`s with `8 pt` spacing — never mix a smaller text capsule beside `44 pt` circles in the same header row. Keep titles and status lines single-line with `.minimumScaleFactor` so names never wrap awkwardly.
  - **Pane sizing**: on a flat screen, subtract the rail and divider before splitting the remaining width equally
    for Overview, Revenue and Store. In a partially folded posture, center the divider and gap on the physical hinge
    for all four tabs. Floating banners stay on the rail side.
  - **Master-Detail selection**: never wrap the selected `ProjectCard` in an outer black stroke border (which doubles up with `refreshLift`'s animated border during refresh). Use soft elevation + a subtle `1 pt` `Palette.line` outline (hidden while `loading`) and highlight the active card's trailing chevron in a `24 × 24 pt` `accent` circle pointing into the detail pane.
  - **总览 (`HomeView`)**: Master-Detail workspace (project list + live `ProjectDetailView` on the
    right, with a one-tap `全宽看板` / `恢复双栏` toggle). One `path` holds the open project in both layouts: pushed in
    one column, shown in the right pane in two, so folding and unfolding keep it without rewriting a path mid-rotation.
    The two layouts are siblings: never put a `NavigationStack` inside the overview's bound stack. SwiftUI compares
    their paths on the posture change and traps (`comparisonTypeMismatch`); `HomeFoldTests` covers it.
  - **收入 (`MoneyView`)**: two-pane split (hero + breakdown left, orders + subscriptions right).
  - **商店 (`StoreView`)**: left pane holds store health, ratings and KPI tiles; right pane shows the
    `待回复 / 全部` segmented filter at the top above the scrollable reviews workbench.
  - **问问 (`AskView`)**: replaces the slide-out drawer with a collapsible history pane (2-line
    readable titles, `sidebar.left` toggle button aligned to `paneTopPadding`, redundant home unread pill hidden while
    open). On a flat display, history uses 34% of available width (272–332 pt). Before the first conversation,
    suggestions use 40% (300–400 pt). Transcript and composer stay centered at `readableWidth(580)`.
  - **Posters (`WelcomeView`, `PaywallView`)**: 50/50 horizontal split with a floating elevated `CatPanel` when the
    container width is `>= 740 pt` (narrower system page sheets remain single-column; always pass
    `ignoresSafeAreaEdges: []` on inverted perk row backgrounds so they never bleed over headers).
  - **Partially folded posture (`DeviceHinge.Status.partiallyOpen`)**: `adaptive.paneGap` expands to `24 pt` around the
    center hinge so interactive controls never straddle the physical crease.
- **Wide single-column inner portrait (`adaptive.usesWideSingleColumn`, `500–679 pt`)**: enjoys the full `669 pt` width
  with the centered bottom `TabBar`; keep dense cards (`ProjectCard`, `ReviewCard`, `MoneyView` breakdown/subscriptions)
  full-width so surface labels, store badges, and financial figures never crush or wrap vertically; expand `ToDoCard` up
  to 4 columns (3×2 for 5–6 items) to use the wider row cleanly.
- **Container-width grids (`ProjectDetailView`, `DashboardBoard`)**: measure their own container width (`>= 680 pt` /
  `>= 660 pt`) to switch to 4-column `NumberTile` rows and 2-column chart grids when full-width.
- **Full-bleed posters, modals & safe-area safety**:
  - Call `.disableVerticalToolbarIfAvailable()` (`toolbarVerticalBehavior(.disabled)` on iOS 27.1+) on full-bleed
    posters and modal sheets (`WelcomeView`, `PaywallView`, `SettingsView`, `AwardCertificate`, `ShareSheet`,
    `TasksView`, `CardEditor`, and `View.sheetPage()`) so they span edge-to-edge without an empty trailing gutter on
    the outer display.
  - Tighten top/bottom clearances when `adaptive.isShortHeight` (`sceneHeight < 710`) so `CatPanel` ears never overlap
    content above them.
  - Never apply negative horizontal bleed (`padding(.horizontal, -16)`) to horizontal scroll strips (`ProjectPicker`,
    `boardChips`) when `adaptive.hasHorizontalSafeAreaStrip` or `adaptive.usesDualPane`; keep them `.clipped()` inside
    the safe area so chips never slide behind the clock, `<` back button, or dual-pane divider.
  - Keep `CatStage` and `CatPlayLayer` on `.ignoresSafeArea()` and clamp floating cards (`CatGiftCard`, `AwardCard`,
    `StreakPaws`) inside the active viewport so side-rail interactions never clip off-screen.

### iPhone Duo QA checklist (for any UI change)

1. Run `AdaptiveLayoutTests` alongside the normal unit tests.
2. Boot an `iPhone Duo` (`iPhone19,4`, iOS 27.2+) simulator and visually verify the changed screen on the outer display
   (Light + Dark mode): no clipped bottom chrome, no trailing gutter on posters/sheets, no horizontal chip bleed under
   the clock or `<` back button, and clean `VerticalSideRail` clearance.
3. Repeat partial fold → fully open → portrait, both after a conversation and after dismissing the keyboard. Verify that
   all tabs and the refresh button remain usable, and that the conversation and draft are retained.
4. Verify regular-width layouts (`usesWideSingleColumn` and `usesDualPane`) and RTL (`testLanguage_ar`) + long strings
   (`testLanguage_de`) whenever adding or reshaping screens.

## Build and test

```bash
cd ios && xcodegen generate
```

```bash
cd ios/Packages/SnuffleKit && swift test
```

Use the verification script from a worktree. It builds once with XcodeGen and Xcode, then uses
`test-without-building` and checks localization. With six or more UI cases, quick verification balances them
by recent duration across up to two idle iOS 27 iPhones on the same runtime. App unit tests and photo
selection run on the first phone. When macOS reports memory pressure, the pressure state is unknown,
another xcodebuild is running, or four or more simulators are already booted, pending tests use one simulator. Full, purchase, explicit `SNUFFLE_SIMULATOR=<UUID>` (including a renamed
Duo) and `--serial` runs use one simulator. Only simulators started by the script are shut down.
Each run leaves its JSON summary and per-device `.xcresult` bundles under `ios/build/verification`.

```bash
scripts/ios-verify.sh quick testNewChatLiftsComposerAboveKeyboard
scripts/ios-verify.sh quick --purchases testPaywallPosterAndPlans
scripts/ios-verify.sh full
scripts/ios-verify.sh full --purchases
```

Quick verification always covers launch, refresh and Ask consent. Pass the UI test names for the changed
screens. For layout changes, include `testLanguage_de` and `testLanguage_ar`. Full regression includes all UI
cases. Each test has a three-minute timeout. In either mode, use `--purchases` for changes to purchasing to
include the StoreKit unit tests. The photo selection test needs at
least ten photos in the simulator library. The regression workflow seeds it with the site's public demo screenshots.

Run quick verification on the final committed source to record reusable checks. Development runs always
execute the selected tests unless given `--reuse`. Internal releases automatically use `--reuse`. The last
24 local reports in the common Git directory are eligible for 24 hours. Matching requires the same iOS
and scripts trees, resolved packages, Xcode, XcodeGen, runtime, model and simulator. Only newly executed
checks earn a timestamp. Failures invalidate earlier matches. Dirty inputs, local build overrides, custom
test runner variables and Duo posture checks do not provide reusable coverage. The simulator build and
localization still run. Skipped or absent selected UI tests block quick verification.

The run scheme uses `Snuffle/Products.storekit`, so purchases work in the simulator without App Store Connect.

## Localization

The app, the widgets and SnuffleKit each have a `Localizable.xcstrings` (permission prompts:
`Snuffle/InfoPlist.xcstrings`). The source language is Simplified Chinese, written directly in the code; the other
18 languages are the ones YouMind ships: en, zh-Hant, ja, ko, de, es, es-419, fr, it, pt-BR, pt-PT, ru, uk, tr, vi,
th, hi, ar. A system language outside the list falls back to English (`CFBundleDevelopmentRegion`).
`UIPrefersShowingLanguageSettings` keeps the per-app Language picker visible in iOS Settings even on single-language
phones, and 设置 shows the active language and jumps straight there (`UIApplication.openSettingsURLString`).

Writing strings:

- `Text("…")`, `Button("…")`, `Toggle`, `Label`, `.accessibilityLabel("…")` and other SwiftUI initializers taking a
  literal are localized. Anything that becomes a `String` first (a computed property, a ternary mixing literals and
  variables, a parameter typed `String`) needs `String(localized: "…")`. In SnuffleKit add `bundle: .module`.
- Interpolate whole values into one localized sentence (`String(localized: "\(count) 个项目")`); never concatenate
  translated fragments into a sentence. Joining finished pieces with " · " is fine.
- Counts: an `Int` interpolation becomes `%lld`; give plural forms where the language needs them (`apply` accepts
  `{"one": …, "other": …}`). Keep one count per string so plurals work. Numbers shown as text go through
  `Format.number` / `Format.money` (Latin digits, local separators, US dollars).
- User content and brand names are not keys: use `Text(verbatim:)` or a `String` variable for them.
- `// l10n-ignore` on a line exempts a literal that must stay as written (demo reviews in Japanese).
- App Shortcut phrases (what people say to Siri) are in `Snuffle/AppShortcuts.xcstrings`, keyed by the phrase with
  `${applicationName}`, which every translation keeps once. A shipped phrase is a promise: add new ones, don't reword.

Translating, after building the app:

```bash
cd ios && python3 scripts/localization.py sync --derived-data build/dd
```

```bash
cd ios && python3 scripts/localization.py todo > /tmp/todo.json
```

Translate every listed key into all languages as `{"key": {"en": "…", "ja": "…", …}}` and merge it with
`python3 scripts/localization.py apply <file>`, then run `check` (also part of CI). Use the official App Store Connect,
Google Play Console and iOS terms of each language, keep placeholders and `**bold**`, and look at long languages
(de, ru) and Arabic (right to left) in the simulator; the `testLanguage_*` UI tests attach a
screenshot of each tab in every language.

## Stripe

Connect a single Stripe account per project in Add or Project Settings. When [Stripe OAuth](../server/README.md#stripe-oauth) is enabled, the same screen also offers read-only
sign-in with Stripe. The app checks the one-time state and account, saves tokens in the shared Keychain and
renews via snuffle.ai before expiry. The app and widgets serialize renewal through a shared file lock.
For a key connection, in the Stripe Dashboard create a restricted
key. Grant read access to the resources for GET /v1/account, /v1/charges and /v1/refunds. Enable Balance read for the expanded settlements used to calculate proceeds. Grant Subscriptions read
access for active and trialing counts. Snuffle verifies the account and both payment endpoints from the phone before
saving the key to Keychain. The account identity includes the environment, so rotating a key preserves its link.

Revenue is captured payments less successful refunds by their own UTC creation dates. Proceeds use the expanded
balance transactions after Stripe fees. The reporting currency is the account default. If neither settlement nor
presentment matches that currency, the read fails instead of combining currencies. The revenue tab switches between
projects when currencies differ. A project with several revenue sources counts only the selected one. Subscription
counts use Stripe Search, which can lag, and display 10,000+ at its count limit. MRR and historical subscription
movements on the revenue tab come from RevenueCat. The Stripe subscription section links to Billing for the account’s own MRR definition. Each Stripe order links to its payment in the matching Dashboard environment.

The phone queries bounded created-time ranges with 100 objects per page, up to 20 pages per endpoint (50 for the
months behind 12 个月, 全部 and the 12-month and all-time card numbers). Between full reads the refresh reuses the prior 59 UTC days for up to 15 minutes and always rereads today. Only aggregates for the last 16 accounts are held in memory. An incomplete
page sequence or a failed endpoint fails the entire revenue read. Ask tools return daily totals, country totals or
subscription counts. Stripe order details stay on the phone.

For an isolated test without an existing account, use the Stripe CLI's claimable sandbox. Create a USD 12.34 test
payment and a USD 2.34 partial refund. The revenue tab should show USD 10 and one paid order, with two entries in
the list. The optional stripeSandbox smoke test reads this fixture through the app's provider and Ask tools using
the test key in SNUFFLE_STRIPE_FIXTURE_KEY.

## Configuration

`Config/Shared.xcconfig` holds runtime values: the iOS OAuth client of the "Snuffle" Google Cloud project, which has
the Google Play Android Developer API (reviews) and the Play Developer Reporting API (listing the account's apps,
Android vitals) enabled. Its consent screen is published for external
users, and every scope the app asks for (`openid`, `email`, `androidpublisher`, `playdeveloperreporting`) is
non-sensitive, so any Google account can sign in with no app verification and no user cap; adding a sensitive scope
would bring both back. The brand is not verified, so the consent screen does not show Snuffle's name or logo.
`SNUFFLE_POSTHOG_TOKEN` is the client token of Snuffle's own PostHog project; leave it empty in `Local.xcconfig` to
build without analytics. Override values in `Config/Local.xcconfig` (git-ignored), e.g.:

```
SNUFFLE_POSTHOG_TOKEN =
```

GitHub's sign-in needs Snuffle's GitHub App client secret in the build (GitHub requires it even with PKCE; why that is
acceptable: `GitHubAuth`). It lives in the owner's login Keychain, never in the repository: `scripts/ios-secrets.sh`
writes the git-ignored `Config/Secrets.xcconfig` from it, and `scripts/ios-build.sh` runs it before every build. A build
without it runs, but its GitHub sign-in says it cannot sign in. The GitHub App (github.com/settings/apps/snuffle-ai)
sends both its callback and its Setup URL (with "Redirect on update") to `https://snuffle.ai/oauth/github`.

## Launch arguments (debug)

- `-demo` starts in demo mode; `-scenario sale|quiet|failure` shapes the next demo refresh.
- `-resetState` clears saved projects, settings and caches.
- `-forcePro` unlocks Pro in debug builds only.
- `-sampleWorkspace` (debug) makes the demo projects the person's own and reads them from the demo world, dashboards
  included, so the project pages, editors and dashboard import can be tried without signing in.
- `-storeShots` hides demo mode's "示例" marks and the cat's hat, uses its daytime refresh animation, and starts a new
  demo day at 21:30; `-tab money|reviews|ask` opens on that tab (`reviews` is 商店); `-refreshAfterLaunch` presses the
  refresh button two seconds in. `marketing/app-store/capture.sh` uses them for the App Store screenshots.
- `-askConsented` skips 问问's first-use notice; `-askQuestion "…"` asks that question once 问问 shows, as if typed,
  for the App Store screenshots; `-askServer <url>` (debug) points 问问 at a local server.
- `-openProject "<name>"` (debug) opens that project's page; `-storeProject "<name>"` (debug, with `-tab reviews`)
  picks that project in 商店 and `-pickRegions` then opens its regions. The website's screenshots use them.
- `-askHistoryFixture` (debug) adds five past conversations, one a day, so 问问's home has 最近 and the list of
  every conversation has something to search.
- `-askAttachFixture` (debug) opens 问问's home with a dashboard chart attached to the next question, its ways in
  under it; `-askAttachedFixture` (debug) opens a conversation whose question carried one.
- `-fakeTranslation` (debug) stands in for Google in UI tests: reviews read as "[译] …", and the Spanish and
  Ukrainian demo reviews act as if Google were out of reach.
- `-noAnalytics` keeps the PostHog SDK and the App Store rating request off (UI tests pass it; unit tests never
  start either).
- `-reviewStreak` (debug) acts as if the person refreshed on the two days before, so today's first smooth refresh of
  their own numbers asks for an App Store rating (`ReviewAsker`; with `-sampleWorkspace`, also in UI tests).

## Release

The App Store record is "Snuffle" (`ai.snuffle.app`, team C8TM82D73W). Pro uses the product IDs in
`Products.storekit`. Build from the latest merged `main`. TestFlight upload requires the owner's go-ahead.

1. Fetch `origin/main` once when the request arrives. Save the full SHA from that fetch and create an
   isolated clean release worktree there. Use that worktree and SHA for the entire release, including retries.
   Compare with the last uploaded build. Pass affected UI cases (including changed purchase, sign-in,
   permission and shared navigation flows) and add `--purchases` when purchasing changed. Use `--smoke-only`
   only when no extra UI cases apply. Complete any required Duo visual QA separately.
2. Before distributing a build to external testers or submitting to App Store review, use full regression for
   the release commit. Start the `iOS full regression` workflow on `main` with
   `gh workflow run ios-regression.yml --ref main`. The UI suite now outgrows its 90-minute run on one
   hosted simulator, so split it across runners or run full verification locally until that is fixed. Add `-f purchases=true` when purchasing changes. Check for a
   successful run with `gh run list --workflow ios-regression.yml --branch main --commit "$commit" --status success --json displayTitle,url`.
   A purchase change needs a run titled `iOS full regression (with purchases)`. For local full verification,
   also run the SnuffleKit tests.
3. For an authorized internal release, run the following from the release worktree under the storage
   guard. Supply the actual affected UI cases. Do not run a separate verification or patch the script.
   The release command checks the local main history without fetching, verifies the selection, checks
   signatures, version stamps, privacy manifests, export compliance and dSYMs, then uploads.

```bash
scripts/ios-build.sh testflight --commit "$commit" testNewChatLiftsComposerAboveKeyboard
# Alternative when only the standard smoke flows apply:
scripts/ios-build.sh testflight --commit "$commit" --smoke-only
```

The archive and private receipt live in the project's protected `deliveries/testflight-<version>-<build>-<sha>`
directory. The receipt includes the pinned SHA, fresh and reused checks, timings and distribution stage.
Resume a status check with `--commit "$commit" --status-only`. An uncertain upload stops. Check Apple and
the worktree's private upload log first. Only when the upload did not land, use `--commit "$commit"
--retry-upload` to retry the same verified archive. Never repeat an accepted upload.

Optional read-only status polling uses `~/.config/snuffle/asc.json` outside the repository. Set `app` to
the numeric app ID, `key` to the key ID, `path` to a private local .p8 path, and `issuer` to the issuer ID
(omit for individual keys). Keep both files private. The check polls every 20 seconds for up to ten minutes
for the exact iOS version and build in the internal Team group with active internal testing. Exit 3 requires
checking TestFlight → Team → Builds in App Store Connect, including when API credentials are unavailable.
Record the observed status in the delivery and report success only after Team shows Testing.
Keep the five newest TestFlight deliveries and remove the release worktree after confirmation.

For a connected device, run `scripts/ios-build.sh device` (this still syncs the primary checkout).

Both stamp the build number with the commit count of main; 问问's server tells builds below its `min_build` to
update, and debug builds (build 1) only work against a local server. Signing uses the Apple ID signed into Xcode. Bump `MARKETING_VERSION` in `project.yml` for a new version.
`ExportOptions.plist` uses `method` `app-store-connect` and `destination` `upload`. `PrivacyInfo.xcprivacy` in each
target declares the App Group defaults; the app's also declares the anonymous analytics (product interaction, other
diagnostic data, a random install id and coarse location) and what 问问's server keeps (the Apple Account's
AppTransaction id, purchases, each run's usage and 👍👎 under product interaction, and reported answers as other user
content); none linked or tracking. Keep it in step
with the App Store privacy answers.
