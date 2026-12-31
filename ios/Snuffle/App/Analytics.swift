import Foundation
import PostHog
import SnuffleKit
import WidgetKit

/// Anonymous product analytics in PostHog: the only place the app talks to the SDK. The catalog, metric definitions
/// and rules are in `ios/ANALYTICS.md`; change them together with these methods.
///
/// Payloads are small enums, booleans and counts. Never names, emails, keys, ids, numbers read from a source,
/// review text or error messages. Identity is the SDK's anonymous install id; `identify` is never called.
@MainActor
enum Analytics {
    static let schemaVersion = 1
    private static var started = false

    /// Starts the SDK unless there is no project token (forks, local builds) or this is a test run.
    static func start() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard !started,
              let token = info["SnufflePostHogToken"] as? String, token.hasPrefix("phc_"),
              let host = info["SnufflePostHogHost"] as? String, !host.isEmpty,
              !isTestRun else { return }
        let config = PostHogConfig(projectToken: token, host: host)
        // Only the events below: no automatic lifecycle, screen, element or replay capture, no feature flags.
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.enableSwizzling = false
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        config.personProfiles = .never
        config.setDefaultPersonProperties = false
        PostHogSDK.shared.setup(config)
        PostHogSDK.shared.register(baseProperties)
        started = true
    }

    /// Unit tests host the app; UI tests pass `-noAnalytics`. Neither may reach the live project.
    private static var isTestRun: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("-noAnalytics")
    }

    static var baseProperties: [String: Any] {
        ["client_app": "snuffle_ios", "analytics_schema_version": schemaVersion, "app_environment": environment]
    }

    /// `development` for Debug builds and anything signed with a provisioning profile (the owner's own device
    /// builds); `release` for TestFlight and the App Store, which the SDK's `$is_testflight` tells apart.
    private static var environment: String {
        #if DEBUG
        return "development"
        #else
        return Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") == nil ? "release" : "development"
        #endif
    }

    /// Who this install is right now, sent with every later event.
    static func setWorkspace(demoMode: Bool, projectCount: Int) {
        register(["demo_mode": demoMode, "project_count": projectCount])
    }

    static func setPro(_ isPro: Bool) {
        register(["is_pro": isPro])
    }

    private static func registerWidgetCount() async {
        guard started, let widgets = try? await WidgetCenter.shared.currentConfigurations() else { return }
        register(["widget_count": widgets.count])
    }

    private static func register(_ properties: [String: Any]) {
        guard started else { return }
        PostHogSDK.shared.register(properties)
    }

    static func capture(_ event: String, _ properties: [String: Any] = [:]) {
        guard started else { return }
        PostHogSDK.shared.capture(event, properties: properties)
    }

    // MARK: Catalog

    /// The app came to the front. Active installs and retention count this event.
    static func appOpened() {
        Task {
            await registerWidgetCount()
            capture("app_opened")
        }
    }

    static func tabViewed(_ tab: Tab) {
        capture("tab_viewed", ["tab": tab.analyticsName])
    }

    static func demoModeChanged(enabled: Bool) {
        capture("demo_mode_changed", ["enabled": enabled])
    }

    enum AddProjectSource: String {
        case welcome, home, projects
        /// One project's sources: its tiles, its settings, a number that stopped.
        case project
        /// An App Store Connect key file opened in Snuffle.
        case keyFile = "key_file"
        /// 问问's button under an answer (`AppOffer`).
        case ask
        /// Direct connect buttons on the empty 收入 or 商店 tabs.
        case money, store
    }

    static func addProjectOpened(_ source: AddProjectSource) {
        capture("add_project_opened", ["source": source.rawValue])
    }

    enum ConnectMethod: String {
        case oauth, key
        /// The App Store without a key: an app found by search.
        case search
        /// An account already on this phone.
        case saved
        /// An App Store key an agent on the person's computer handed over as a QR code (`AgentKeyPrompt`).
        case agent
    }

    enum AgentPromptVia: String {
        case copy, share
    }

    /// The prompt for an agent on the person's computer was copied or shared, from a platform's connect page.
    static func agentPromptShared(_ platform: ConnectorID, via: AgentPromptVia) {
        capture("agent_prompt_shared", ["platform": platform.analyticsName, "via": via.rawValue])
    }

    enum ConnectOutcome {
        case succeeded, cancelled
        case failed(Error)
    }

    /// One attempt to sign in to or verify a platform account: a tap that reached the platform, and how it ended.
    static func sourceConnectResolved(_ platform: ConnectorID, method: ConnectMethod, newProject: Bool, outcome: ConnectOutcome) {
        var properties: [String: Any] = [
            "platform": platform.analyticsName,
            "method": method.rawValue,
            "flow": newProject ? "new_project" : "existing_project",
        ]
        switch outcome {
        case .succeeded: properties["outcome"] = "succeeded"
        case .cancelled: properties["outcome"] = "cancelled"
        case .failed(let error):
            properties["outcome"] = "failed"
            properties["error_kind"] = FailureKind(error).rawValue
        }
        capture("source_connect_resolved", properties)
    }

    static func projectSaved(_ project: Project, isNew: Bool, projectCount: Int) {
        capture("project_saved", [
            "is_new": isNew,
            "source_count": project.sourceCount,
            "has_posthog": project.posthog != nil,
            "has_stripe": project.stripe != nil,
            "has_revenuecat": project.revenueCat != nil,
            "has_app_store": project.appStore != nil,
            "has_google_play": project.googlePlay != nil,
            "has_github": !project.links(.github).isEmpty,
            "has_linear": !project.links(.linear).isEmpty,
            "project_count": projectCount,
            // How many surfaces the project's PostHog events split into, and how many its people numbers count: counts
            // only, never the surfaces (their hosts and names are the person's).
            "surface_count": project.posthog == nil ? 0 : project.metrics.surfaces?.count ?? 0,
            "counted_surface_count": project.posthog == nil ? 0 : project.metrics.surfaces?.counted.count ?? 0,
        ])
    }

    /// The card editor's "完成". Event metrics are named "event", never by the event the person picked. `dragged`:
    /// whether a number was moved by dragging.
    static func cardLayoutSaved(_ layout: CardLayout, everywhere: Bool, dragged: Bool) {
        capture("card_layout_saved", [
            "big": layout.big.map(\.analyticsName),
            "small": layout.small.map(\.analyticsName),
            "rows": layout.rows.map(\.count),
            "dragged": dragged,
            "trend": layout.trend,
            "split": layout.split,
            "per_surface": layout.perSurface.analyticsName,
            "named": layout.names.keys.filter { id in layout.metrics.contains { $0.id == id } }.count,
            "everywhere": everywhere,
        ])
    }

    static func foldedRangeChanged(rolling: Bool) {
        capture("folded_range_changed", ["range": rolling ? "24h" : "today"])
    }

    static func overviewSurfaceLayout(list: Bool) {
        capture("overview_surface_layout", ["layout": list ? "list" : "cards"])
    }

    static func overviewTrafficChanged(metric: TrafficMetric, range: TrafficRange, surfaceFiltered: Bool) {
        capture("overview_traffic_changed", [
            "metric": metric.rawValue,
            "range": range.rawValue,
            "surface_filtered": surfaceFiltered,
        ])
    }

    /// Where a project's counting came from: its PostHog dashboard, the person's own edits, or Snuffle's standard.
    enum CountingSource: String {
        /// `undo`: taken back from 改动记录 or a change's card.
        case dashboard, manual, standard, ask, undo
    }

    /// The shape of the counting only: whether it has an event, how many conditions, the unit. Never the event, the
    /// conditions or the dashboard themselves.
    static func countingChanged(_ source: CountingSource, settings: MetricSettings) {
        capture("counting_changed", [
            "source": source.rawValue,
            "has_activity_event": settings.activityEvent != nil,
            "condition_count": settings.conditions.count,
            "unit": settings.unit.rawValue,
            "has_platform_property": settings.platformProperty != nil,
            "has_since": settings.since != nil,
        ])
    }

    /// A project's surfaces changed in the card editor or on the counting page. Counts only, never a surface's name,
    /// rule or host.
    static func surfacesChanged(from old: [ProjectSurface], to new: [ProjectSurface]) {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        capture("surfaces_changed", [
            "surfaces": new.count,
            "counted": new.counted.count,
            "alone": new.filter { $0.role == .alone }.count,
            "conditions": new.filter { if case .condition = $0.rule { true } else { false } }.count,
            "merged": new.filter { if case .merged = $0.rule { true } else { false } }.count,
            "renamed": new.filter { $0.name != nil && $0.name != before[$0.id]?.name }.count,
            "split": new.filter(\.splitBySystem).count,
            "charted": new.filter { $0.chart != nil }.count,
        ])
    }

    enum DashboardEntry: String {
        /// A chip on the project's page.
        case chip
        /// A row of every dashboard.
        case all
    }

    /// A dashboard opens on a project's page. Its size in buckets and how it is shown, never its name.
    static func dashboardOpened(_ entry: DashboardEntry, charts: Int, skim: Bool) {
        let size = switch charts {
        case ..<10: "under_10"
        case ..<30: "10_29"
        case ..<100: "30_99"
        default: "100_plus"
        }
        capture("dashboard_opened", ["entry": entry.rawValue, "charts": size, "view": skim ? "skim" : "charts"])
    }

    /// A dashboard is starred or unstarred, adding it to the chips on its project's page or taking it off.
    static func dashboardStarred(_ starred: Bool, count: Int) {
        capture("dashboard_starred", ["starred": starred, "starred_count": count])
    }

    enum ChartPlace: String {
        /// One of its numbers as a small number on the card.
        case number
        /// The days of one of the card's surface rows.
        case surface
    }

    /// "放到总览" puts a dashboard chart on its project's card: where, the kind of chart, and for a small number which
    /// one (`latest`, `previous`, `total`) and whether the person renamed it. Never the chart, its name or a number.
    static func chartPinned(_ place: ChartPlace, kind: InsightTile.Kind, pick: ChartNumber.Pick?, renamed: Bool) {
        var properties: [String: Any] = ["place": place.rawValue, "kind": kind.rawValue]
        if let pick {
            properties["pick"] = pick.rawValue
            properties["renamed"] = renamed
        }
        capture("chart_pinned", properties)
    }

    static func projectDeleted(_ project: Project, projectCount: Int) {
        capture("project_deleted", ["source_count": project.sourceCount, "project_count": projectCount])
    }

    static func accountRemoved(_ platform: ConnectorID) {
        capture("account_removed", ["platform": platform.analyticsName])
    }

    enum RefreshTrigger: String {
        /// The big button or pull to refresh.
        case manual
        /// Coming to the front with "打开 App 时自动刷新" on.
        case open
        /// Right after a project was added.
        case connect
        /// 重试 on the note about failed sources, or on a source in a project's sources.
        case retry
    }

    static func refreshCompleted(trigger: RefreshTrigger, projects: Int, failedProjects: Int, wentUp: Bool, sale: Bool, duration: Duration) {
        capture("refresh_completed", [
            "trigger": trigger.rawValue,
            "projects": projects,
            "failed_projects": failedProjects,
            "went_up": wentUp,
            "sale": sale,
            "duration_ms": Int(duration / .milliseconds(1)),
        ])
    }

    static func deskOpened() {
        capture("desk_opened")
    }

    /// The day's receipt or the week's barcodes came up: the current one, or an earlier one. Never a number on it.
    static func recapViewed(week: Bool, earlier: Bool, entry: RecapEntry) {
        capture("recap_viewed", ["period": week ? "week" : "day", "earlier": earlier, "entry": entry.rawValue])
    }

    /// `status`: the overview's status line; `week_ready`: the same, with last week's dot; `inside`: from the other page.
    enum RecapEntry: String { case status, weekReady = "week_ready", inside }

    static func overviewRefreshReplayed() {
        capture("overview_refresh_replayed")
    }

    enum CatPlayKind: String {
        /// Held until it came out to be petted.
        case pet
        /// Held until it brought a gift.
        case gift
        /// Dragged off the button: the laser dot.
        case chase
    }

    /// Play with the cat behind the refresh button. `gift` is the gift's kind, never what it says.
    static func catPlayed(_ play: CatPlayKind, gift: String? = nil) {
        var properties: [String: Any] = ["play": play.rawValue]
        if let gift { properties["gift"] = gift }
        capture("cat_played", properties)
    }

    /// The person changed the cat's breed/coat, eye colours or accessories (from 设置 › 猫猫的样子 or an award).
    static func catLookSaved(_ look: CatLook, accent: AppSettings.Accent) {
        capture("cat_look_saved", [
            "coat": look.coat.rawValue,
            "breed": look.coat.breed.rawValue,
            "odd_eyes": look.isOddEyes(accent: accent),
            "custom_eyes": look.usesCustomEyes,
            "headwear": look.headwear.rawValue,
            "eyewear": look.eyewear.rawValue,
        ])
    }

    /// The cat brought an award at the end of a refresh. Only its kind, never its number or product.
    static func awardBrought(_ kind: Award.Kind) {
        capture("award_brought", ["kind": kind.name])
    }

    enum ShareWay: String {
        case photos, copy, system
    }

    /// The share panel opened: where from and what the card is about. Never a number on it.
    static func shareOpened(entry: ShareEntry, moment: ShareMoment) {
        capture("share_opened", ["entry": entry.rawValue, "moment": moment.name])
    }

    /// A share card left the app: saved, copied, or sent through the system's share sheet (counted once it was).
    static func shareSent(moment: ShareMoment, style: ShareStyle?, way: ShareWay, masked: Bool, background: ShareBackground) {
        var properties: [String: Any] = ["moment": moment.name, "way": way.rawValue, "masked": masked, "background": background.rawValue]
        if let style { properties["style"] = style.rawValue }
        capture("share_sent", properties)
    }

    /// Something offered a share card by itself: the strip after a screenshot. `shareOpened` counts the ones taken; a ×
    /// closing it is `dismissed`.
    static func shareOffered(_ entry: ShareEntry, dismissed: Bool = false) {
        capture(dismissed ? "share_offer_dismissed" : "share_offered", ["entry": entry.rawValue])
    }

    static func refreshStopped(trigger: RefreshTrigger, completed: Int) {
        capture("refresh_stopped", ["trigger": trigger.rawValue, "completed_projects": completed])
    }

    /// One source that could not be read in a refresh; one event per failing source per refresh.
    static func refreshSourceFailed(_ failure: SourceFailure) {
        capture("refresh_source_failed", ["platform": failure.connector.analyticsName, "error_kind": (failure.kind ?? .other).rawValue])
    }

    static func paywallViewed(_ reason: PaywallReason) {
        capture("paywall_viewed", ["reason": reason.rawValue])
    }

    enum PurchaseOutcome: String { case purchased, pending, cancelled, failed }

    /// Client-observed result of a purchase sheet; revenue, renewals and refunds come from App Store Connect.
    static func purchaseResolved(productId: String, reason: PaywallReason, trial: Bool, outcome: PurchaseOutcome) {
        capture("purchase_resolved", [
            "plan": ProStore.planName(productId),
            "reason": reason.rawValue,
            "trial": trial,
            "outcome": outcome.rawValue,
        ])
    }

    enum RestoreSource: String { case paywall }

    static func restoreResolved(_ source: RestoreSource, restored: Bool) {
        capture("restore_resolved", ["source": source.rawValue, "outcome": restored ? "restored" : "not_found"])
    }

    static func askDictationStarted() {
        capture("ask_dictation_started")
    }

    enum AskSettingsEntry: String {
        case demoChat = "demo_chat"
        case home, settings
        /// The pack button on the low or out notice over the input.
        case notice
    }

    static func askSettingsOpened(_ entry: AskSettingsEntry) {
        capture("ask_settings_opened", ["entry": entry.rawValue])
    }

    /// Where a past conversation was opened from: 最近 on 问问's home, or the list of them all.
    enum AskListEntry: String { case home, list }

    static func askConversationOpened(from entry: AskListEntry) {
        capture("ask_conversation_opened", ["from": entry.rawValue])
    }

    /// The person agreed, once, to send questions to the model.
    static func askConsentRevoked() {
        capture("ask_consent_revoked")
    }

    static func askConsented() {
        capture("ask_consented")
    }

    enum AskEntry: String {
        /// Typed on 问问's home.
        case typed
        /// One of 问问's suggested questions.
        case suggestion
        /// 「为什么？」 next to a number that moved a lot on 总览.
        case why
        /// A project's page.
        case project
        /// The low reviews on 商店.
        case store
        /// A follow-up in a conversation, typed or tapped.
        case followUp = "follow_up"
        /// One of the options an answer asked them to pick between.
        case choice
        /// A question about what was attached on another tab (「问问这个数」, 「问问这张图」), typed or one of its
        /// suggested questions.
        case attached
        /// A shortcut's question: Siri, Spotlight, the Shortcuts app or the Action button (`AskIntent`).
        case shortcut
        /// Asked by itself once the person did what a button under an answer offered without waiting (connected a
        /// service, signed in, started a project, got Pro), so the answer catches up.
        case offer
        /// 待你处理 on 总览.
        case todo
        /// Global search on 总览.
        case search
        /// Proactive cat speech bubble above the refresh button.
        case catNudge = "cat_nudge"
        /// Manual retry of a stopped or failed question (重新问 / 再试一次); background resume does not send `ask_started`.
        case retry
    }

    static func askStarted(_ entry: AskEntry, scoped: Bool, ownKey: Bool, hasPhoto: Bool, attachments: [AskAttachment]) {
        capture("ask_started", [
            "entry": entry.rawValue, "scoped": scoped, "own_key": ownKey, "has_photo": hasPhoto,
            "attachments": attachments.count, "attachment_kinds": Array(Set(attachments.map(\.kind.rawValue))).sorted()
        ])
    }

    /// Where something was attached to a question from.
    enum AttachEntry: String {
        /// 「问问这张图」 on a dashboard chart.
        case chartMenu = "chart_menu"
        /// 「问问这个数」 in a project card's menu.
        case cardMenu = "card_menu"
        /// The input's + menu or typed @ list.
        case picker
        /// The ask button on a chart under an answer.
        case answer
        /// The ask button on a chart, number or tile of a project, 收入 or 商店, or the same held down.
        case pageMenu = "page_menu"
        /// An order or review held down or asked from its card.
        case record
        /// 问问讲讲 or 让问问改 on a number's 口径 page.
        case metricSheet = "metric_sheet"
        /// 问问这单 on an order's detail sheet.
        case orderSheet = "order_sheet"
        /// 问问这张图 on a dashboard tile's detail sheet.
        case tileSheet = "tile_sheet"
        /// 让问问起草 on the review reply sheet.
        case replySheet = "reply_sheet"
        /// A metric, chart or item opened from global search on 总览.
        case search
        /// 追问这个数 on a cited number's detail sheet in an answer.
        case cardSheet = "card_sheet"
    }

    /// The person attached a chart or a number to their next question. Never what it is or shows.
    static func askAttached(_ kind: AskAttachment.Kind, from entry: AttachEntry) {
        capture("ask_attached", ["kind": kind.rawValue, "entry": entry.rawValue])
    }

    enum EvidenceAction: String {
        case openSource = "open_source", selectDay = "select_day", expandCohorts = "expand_cohorts", expandDetail = "expand_detail"
        case changeBaseline = "change_baseline"
        case attachSelection = "attach_selection", removeSelection = "remove_selection"
        case expandReport = "expand_report"
    }

    /// Whether an answer led to a closer look. Never the result, day, metric or source.
    static func askEvidence(_ action: EvidenceAction) {
        capture("ask_evidence", ["action": action.rawValue])
    }

    enum AskOutcome {
        case answered, stopped
        case failed(String)
    }

    /// How a question ended: answered, stopped by the person, or failed with a protocol error code
    /// (`server/PROTOCOL.md`; never the message).
    static func askResolved(_ outcome: AskOutcome, steps: Int, searches: Int, cards: Int = 0, images: Int = 0, seconds: Double? = nil, ownKey: Bool, fromTask: Bool) {
        var properties: [String: Any] = ["steps": steps, "searches": searches, "cards": cards, "images": images, "own_key": ownKey, "from_task": fromTask]
        switch outcome {
        case .answered: properties["outcome"] = "answered"
        case .stopped: properties["outcome"] = "stopped"
        case .failed(let code):
            properties["outcome"] = "failed"
            properties["error_code"] = code
        }
        if let seconds { properties["duration_s"] = Int(seconds.rounded()) }
        capture("ask_resolved", properties)
    }

    enum ChangeOutcome: String {
        case applied, declined, timedOut = "timed_out", failed, undone
    }

    /// What became of a change 问问 made or asked to make: what kind of thing, made, changed or deleted, and whether
    /// the person was asked. Never its name, query or values.
    static func askChange(_ change: AskChange, outcome: ChangeOutcome) {
        capture("ask_change", ["object": change.object.rawValue, "verb": change.verb.rawValue, "asked": change.confirm, "outcome": outcome.rawValue])
    }

    /// What became of a button 问问 put under an answer for what only the person can do (`AppOffer`): its kind, and
    /// whether they did it, closed it, let it wait, or it only opened a screen. Never the service or project.
    static func askOffer(_ kind: AppOffer.Kind, outcome: AppOffer.Status) {
        capture("ask_offer", ["kind": kind.rawValue, "outcome": outcome.rawValue])
    }

    /// The person took back a change from 改动记录: which part of the app, and whether they or 问问 made it.
    static func changeUndone(_ part: AppPart, by source: ChangeLog.Entry.Source) {
        capture("change_undone", ["part": part.rawValue, "by": source.rawValue])
    }

    /// The person picked the model 问问 asks: the official one or a provider for their own key. Never the key or
    /// the model id.
    static func askModelSet(_ provider: String) {
        capture("ask_model_set", ["provider": provider])
    }

    /// The person sent an answer as feedback, with or without a note of their own.
    static func askReported(note: Bool) {
        capture("ask_reported", ["note": note])
    }

    /// Where an App Store rating was asked for: the system dialog at a good moment (`ReviewAsker`), or 设置's row
    /// that opens the App Store.
    enum ReviewSource: String {
        case refresh, award, share, answer, reply, settings
    }

    /// Snuffle asked for a rating. iOS says neither whether the dialog appeared nor what was given.
    static func reviewRequested(_ source: ReviewSource) {
        capture("review_requested", ["source": source.rawValue])
    }

    /// 👍 (1), 👎 (-1) or taken back (0) on an official answer.
    static func askRated(_ rating: Int) {
        capture("ask_rated", ["rating": rating > 0 ? "up" : rating < 0 ? "down" : "cleared"])
    }

    enum TaskVia: String {
        /// Asked for in a conversation; the model made it.
        case chat
        /// A template: the brief suggested on 问问's home or in the task list.
        case template
    }

    /// A scheduled task was made. Never its text or times.
    static func taskCreated(_ kind: ScheduledTask.Kind, via: TaskVia) {
        capture("task_created", ["kind": kind.rawValue, "via": via.rawValue])
    }

    /// A scheduled task ran: at its time, when the app was next opened, by hand, or it could not.
    static func taskRan(_ kind: ScheduledTask.Kind, outcome: TaskRun.Outcome) {
        capture("task_ran", ["kind": kind.rawValue, "outcome": outcome.rawValue])
    }

    static func taskDeleted(_ kind: ScheduledTask.Kind) {
        capture("task_deleted", ["kind": kind.rawValue])
    }

    enum MemoryAction: String {
        /// 问问 kept or dropped a note from what the person said.
        case saved, forgotten
        /// Taken back under the answer that changed it.
        case undone
        /// Added, edited or removed in the list. An edit can move the note to another project.
        case added, edited, deleted, cleared
    }

    /// What 问问 keeps in mind changed, and how many notes it holds now. Never their text or scope.
    static func askMemory(_ action: MemoryAction, notes: Int) {
        capture("ask_memory", ["action": action.rawValue, "notes": notes])
    }

    /// 问问's allowance ran low (under a fifth left) or out, once per cycle and state. Never the shares.
    static func askQuotaReached(_ state: AskAccount.State, plan: AskAccount.Plan) {
        capture("ask_quota_reached", ["state": state.rawValue, "plan": plan.rawValue])
    }

    static func reviewReplyResolved(_ platform: ConnectorID, translated: Bool, drafted: Bool, error: Error?) {
        var properties: [String: Any] = [
            "platform": platform.analyticsName, "translated": translated, "drafted": drafted, "outcome": error == nil ? "succeeded" : "failed"
        ]
        if let error { properties["error_kind"] = FailureKind(error).rawValue }
        capture("review_reply_resolved", properties)
    }

    /// What opening an order came to: who paid it found, or why not.
    enum PayerOutcome: String {
        /// The PostHog person whose event the order is.
        case person
        case possibleMatch = "possible_match"
        case notAllowed = "not_allowed"
        case tooMany = "too_many"
        case notFound = "not_found"
        case failed
        /// An order whose source cannot tell (Stripe), or a row of orders that could not be told apart.
        case none
    }

    /// A cell of 待你处理 on 总览 is opened: `kind` is `reviews` (every project's), `project_reviews` (one project's)
    /// or the id of a connection's number.
    static func toDoOpened(_ todo: ToDo) {
        let kind: String = switch todo.kind {
        case .reviews(nil): "reviews"
        case .reviews: "project_reviews"
        case .number(let id, _): id
        }
        capture("todo_opened", ["kind": kind, "new": todo.new > 0])
    }

    static func inboxOpened(badged: Bool) {
        capture("overview_inbox_opened", ["badged": badged])
    }

    static func reportingZoneChanged(project: Bool) {
        capture("reporting_zone_changed", ["project_override": project])
    }

    static func foldedRowSaved(everywhere: Bool) {
        capture("folded_row_saved", ["everywhere": everywhere])
    }

    static func cardCollapsed(_ collapsed: Bool) {
        capture("overview_card_toggled", ["collapsed": collapsed])
    }

    enum ToDosSource: String { case home, settings }

    /// 待你处理 is taken off 总览 (its menu's 隐藏, or 设置 › 项目) or put back (设置 › 项目).
    static func toDosShown(_ shown: Bool, from source: ToDosSource) {
        capture("todo_card_shown", ["shown": shown, "source": source.rawValue])
    }

    /// 编辑卡片 on 待你处理 is saved: how many cells it holds and how they were changed. Never their names or counts.
    static func toDosEdited(_ cells: [ToDo], layout: ToDoLayout) {
        capture("todo_card_edited", [
            "cells": cells.count,
            "reordered": !layout.order.isEmpty,
            "removed": layout.shown.values.filter { !$0 }.count,
            "added": layout.shown.values.filter { $0 }.count,
            "renamed": layout.names.count,
            "folds_when_clear": layout.foldsWhenClear
        ])
    }

    static func reviewSetAside(_ platform: ConnectorID) {
        capture("review_set_aside", ["platform": platform.analyticsName])
    }

    static func orderOpened(_ platform: ConnectorID, payer: PayerOutcome) {
        capture("order_opened", ["platform": platform.analyticsName, "payer": payer.rawValue])
    }

    enum SearchResultKind: String {
        case project, metric, chart, board, github, linear, review, code
        case askFallback = "ask_fallback"
    }

    /// Global search expanded from 总览's header. Never captures the query.
    static func searchOpened() {
        capture("search_opened")
    }

    /// One result tapped in global search. Never captures the query, item name or value.
    static func searchResultOpened(kind: SearchResultKind, remote: Bool) {
        capture("search_result_opened", ["kind": kind.rawValue, "source": remote ? "remote" : "local"])
    }

    /// Explicit on-demand GitHub code search triggered from global search.
    static func searchCodeTriggered() {
        capture("search_code_triggered")
    }

    enum CatNudgeAction: String {
        case shown, tapped, dismissed
    }

    /// Proactive cat speech bubble shown, tapped, or dismissed. Never captures project names, counts or prompt text.
    static func catNudge(_ action: CatNudgeAction, kind: CatNudge.Kind) {
        capture("cat_nudge", ["action": action.rawValue, "kind": kind.rawValue])
    }

    /// The person changed how often the cat peeks up with proactive questions in 设置.
    static func catNudgeFrequencyChanged(_ frequency: AppSettings.CatNudgeFrequency) {
        capture("cat_nudge_setting_changed", ["frequency": frequency.rawValue])
    }
}

extension ConnectorID {
    var analyticsName: String { connector?.wireName ?? rawValue }
}

extension Tab {
    var analyticsName: String {
        switch self {
        case .today: "today"
        case .money: "money"
        case .store: "reviews"
        case .ask: "ask"
        }
    }
}

extension Project {
    var sourceCount: Int { connectors.count }
}
