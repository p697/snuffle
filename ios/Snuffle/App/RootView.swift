import SnuffleKit
import SwiftUI

enum Tab: String, Hashable {
    // The 商店 tab keeps its old name in analytics and launch arguments.
    case today, money, store = "reviews", ask
}

/// Counts `app_opened` on initial launch and returns from `.background`, ignoring `.inactive -> .active`
/// transitions caused by system overlays (StoreKit, permission prompts, OAuth sheets).
struct AppOpenTracker {
    private var armed = true

    mutating func record(_ phase: ScenePhase) -> Bool {
        switch phase {
        case .background:
            armed = true
            return false
        case .active:
            guard armed else { return false }
            armed = false
            return true
        case .inactive:
            return false
        @unknown default:
            return false
        }
    }
}

/// Mount each tab on its first visit, then keep its scroll position and navigation while it is hidden.
struct RootView: View {
    /// Debug builds launched with `-paywall history` open on the paywall for that reason, so UI tests reach
    /// the entries demo mode leaves unlocked.
    static var launchPaywall: PaywallReason? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "paywall").flatMap(PaywallReason.init(rawValue:))
        #else
        nil
        #endif
    }

    /// Debug builds launched with `-tab money` open on that tab, and with `-refreshAfterLaunch` press the refresh
    /// button two seconds in: `marketing/app-store/capture.sh` uses both to take the App Store screenshots.
    static var launchTab: Tab {
        #if DEBUG
        UserDefaults.standard.string(forKey: "tab").flatMap(Tab.init(rawValue:)) ?? .today
        #else
        .today
        #endif
    }

    var body: some View {
        AdaptiveLayoutHost {
            RootContent()
        }
    }
}

private struct RootContent: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(ReviewTranslator.self) private var translator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.adaptive) private var adaptive
    @State private var tab = RootView.launchTab
    @State private var visitedTabs: Set<Tab> = [RootView.launchTab]
    @State private var sheets = RootSheets(paywall: RootView.launchPaywall)
    /// Start at the standard bar height so frame 1 avoids a scroll-margin jump; `.onGeometryChange` refines it.
    @State private var barHeight: CGFloat = 86
    /// The keyboard is up (`tabs`).
    @State private var typing = false
    /// Avoid running `refreshOnOpenIfNeeded` twice at cold launch (both `.onChange(of: scenePhase)` and `.task`).
    @State private var initialOpenHandled = false
    /// A connect flow opened by a key file from Files or AirDrop.
    @State private var keyFlow = false
    /// An answer that came back while 问问 was not in front, offered above the tab bar for a few seconds.
    @State private var landed: AskStore.Landed?
    /// Its few seconds are up: the cat goes home before the bar does.
    @State private var landedLeaving = false
    /// 「换成战报卡」 after a screenshot, while it is up.
    @State private var screenshot: UUID?
    /// The one cat: where it is and where it jumps to.
    @State private var director = CatDirector()
    /// Play with the cat by holding the refresh button.
    @State private var play = CatPlay()
    /// Proactive contextual speech bubbles offered by the cat behind the refresh button.
    @State private var nudges = CatNudgeCoordinator()
    /// Tracks launch and returns from `.background` so system overlays (StoreKit, permission prompts) do not re-fire `app_opened`.
    @State private var openTracker = AppOpenTracker()
    /// Every conversation, pulled out from the left of 问问's home over the tabs.
    @State private var drawer = AskDrawer()

    var body: some View {
        Group {
            if model.needsOnboarding {
                WelcomeView()
                    .transition(.opacity)
            } else {
                tabs
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.needsOnboarding)
        .onOpenURL { url in
            guard let file = KeyFile(opened: url) else { return }
            model.openedKeyFile = file
            // An open connect flow takes the file itself; otherwise start one on the App Store page.
            if model.openConnectFlows == 0 {
                keyFlow = true
                Analytics.addProjectOpened(.keyFile)
            }
        }
        .modifier(RootSheetHost(keyFlow: $keyFlow))
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                SharedContainer.flushWrites()
                return
            }
            guard phase == .active else { return }
            model.updateCatDay()
            if initialOpenHandled {
                Task { await model.refreshOnOpenIfNeeded() }
            }
            Task { await model.pro.refreshOnOpen() }
            ask.resumeInterrupted()
            tasks.catchUp()
            // Back on screen, maybe on another network: reviews Google missed try again.
            translator.resume()
        }
        // Each mode keeps its own conversations, tasks and memory.
        .onChange(of: model.settings.demoMode) {
            ask.followMode()
            landed = nil
            nudges.resetForModeChange()
            tasks.followMode()
            ask.memory.followMode()
        }
        // Asked from another tab, or by a shortcut that launched the app: 问问 comes to the front on the conversation.
        .onChange(of: ask.showToken, initial: true) { _, token in
            if token > 0 { tab = .ask }
        }
        .onChange(of: tab == .ask && scenePhase == .active, initial: true) { _, visible in ask.isVisible = visible }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if openTracker.record(phase) { Analytics.appOpened() }
            model.reviews.sceneActive(phase == .active)
        }
        .onChange(of: tab) { _, value in
            model.reviews.cancel()
            visitedTabs.insert(value)
            Analytics.tabViewed(value)
        }
        .onChange(of: sheets.reviewsToAnswer) { _, request in
            if request != nil { tab = .store }
        }
        // Reviews that come in while 商店 is open are seen at once, so its dot only lights for ones not looked at.
        .onChange(of: tab == .store && model.hasUnseenReviews, initial: true) { _, unseen in
            if unseen { model.markReviewsSeen() }
        }
        .task {
            initialOpenHandled = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-refreshAfterLaunch") {
                try? await Task.sleep(for: .seconds(2))
                await model.refreshAll()
                return
            }
            #endif
            await model.refreshOnOpenIfNeeded()
        }
        // Outermost, so the sheets presented here can read them too.
        .environment(sheets)
        .environment(director)
        .environment(play)
        .environment(nudges)
        .environment(drawer)
    }

    /// The bar floats over the pages. A bottom safe-area inset does not reach the scroll views inside each tab's
    /// NavigationStack, so every scrolling page adds the bar's measured height itself (`clearsTabBar()`). All of it
    /// slides aside for 问问's drawer.
    private var tabs: some View {
        AskDrawerHost { pages }
    }

    private var pages: some View {
        let hideCompactChrome = typing || (tab == .today && sheets.homeSearching)
        let effectiveClearance: CGFloat = adaptive.chrome == .bottomBar ? barHeight : 0
        return Group {
            switch adaptive.chrome {
            case .leadingRail:
                HStack(spacing: 0) {
                    LeadingNavRail(tab: $tab)
                    ZStack(alignment: .bottom) {
                        tabStack(clearance: 0)
                        FloatingOverlays(
                            tab: $tab,
                            barHeight: 0,
                            landed: $landed,
                            screenshot: $screenshot
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .outerRail(let edge):
                ZStack(alignment: .bottom) {
                    tabStack(clearance: 0)
                    if !hideCompactChrome {
                        FloatingOverlays(
                            tab: $tab,
                            barHeight: 0,
                            landed: $landed,
                            screenshot: $screenshot
                        )
                    }
                }
                .overlay {
                    if !hideCompactChrome {
                        OuterSideRail(tab: $tab, edge: edge, width: adaptive.outerRailWidth)
                            .frame(
                                maxWidth: .infinity,
                                maxHeight: .infinity,
                                alignment: edge == .trailing ? .bottomTrailing : .bottomLeading
                            )
                            .ignoresSafeArea(edges: [edge == .trailing ? .trailing : .leading, .bottom])
                            .transition(.move(edge: edge == .trailing ? .trailing : .leading).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.22), value: hideCompactChrome)
                .ignoresSafeArea(.keyboard, edges: .bottom)
            case .bottomBar:
                ZStack(alignment: .bottom) {
                    tabStack(clearance: effectiveClearance)
                    // The bar stays down while the keyboard is up or global search is open, so the search results and input
                    // get the full screen. Pinned to the screen's foot, it leaves downward from where it was rather than from
                    // above the keys, and so does the cat on its button.
                    Group { if !hideCompactChrome {
                        TabBar(tab: $tab)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                if abs(barHeight - height) > 0.5 { barHeight = height }
                            }
                            .transition(.move(edge: .bottom))
                        FloatingOverlays(
                            tab: $tab,
                            barHeight: barHeight,
                            landed: $landed,
                            screenshot: $screenshot
                        )
                    } }
                    .animation(.easeOut(duration: 0.22), value: hideCompactChrome)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in offerCard() }
        .background { CatCues(tab: tab, typing: typing, landedShown: landed != nil && !landedLeaving) }
        .background {
            CatNudgeWatcher(
                tab: tab,
                typing: typing,
                keyFlow: keyFlow,
                landedShown: landed != nil,
                screenshotShown: screenshot != nil
            )
        }
        // Any touch wakes the cat from a doze, and drops a rating request still waiting to ask.
        .background {
            TouchWatch {
                director.touched()
                model.reviews.touched()
            }
        }
        // Over everything (including side rails), for the cat in the air between two seats.
        .overlayPreferenceValue(CatSpots.self) { CatStage(spots: $0).ignoresSafeArea() }
        // Over that, the cat at play: the dot it chases and what it brought.
        .overlay { CatPlayLayer(tab: $tab).ignoresSafeArea() }
        .coordinateSpace(.named(CatPlay.space))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            typing = true
            director.keyboardPresented = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            director.keyboardPresented = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            typing = false
        }
        // Kept for six seconds; going to 问问 by hand makes it moot.
        .onChange(of: ask.landed) { _, value in
            guard let value, tab != .ask else { return }
            landed = value
            landedLeaving = false
            AccessibilityNotification.Announcement(String(localized: "回答好了")).post()
            Task {
                try? await Task.sleep(for: .seconds(6))
                guard landed == value else { return }
                // The cat jumps home first, then the bar goes.
                landedLeaving = true
                try? await Task.sleep(for: .milliseconds(700))
                if landed == value { landed = nil }
            }
        }
        .onChange(of: tab) { _, value in
            if value == .ask { landed = nil }
            if value != .today, sheets.homeSearching { sheets.homeSearching = false }
        }
    }

    /// A screenshot of the numbers (总览, 收入, 商店) with nothing over them: offer the card instead, for six seconds.
    private func offerCard() {
        guard tab != .ask, sheets.share == nil, play.certificate == nil, sheets.paywall == nil, sheets.sources == nil, sheets.signIn == nil, ScreenshotOffer.Patience.offers, !ShareComposer(model: model).projects().isEmpty else { return }
        let id = UUID()
        screenshot = id
        Analytics.shareOffered(.screenshot)
        Task {
            try? await Task.sleep(for: .seconds(6))
            guard screenshot == id else { return }
            screenshot = nil
            ScreenshotOffer.Patience.ignored()
        }
    }

    private func tabStack(clearance: CGFloat) -> some View {
        ZStack {
            page(.today) { HomeView() }
            page(.money) { MoneyView() }
            page(.store) { StoreView() }
            page(.ask) { AskView() }
        }
        .environment(\.tabBarClearance, clearance)
        .environment(\.keyboardShown, typing)
    }

    @ViewBuilder
    private func page(_ value: Tab, @ViewBuilder content: () -> some View) -> some View {
        if tab == value || visitedTabs.contains(value) {
            content()
                .environment(\.pageTab, value)
                .environment(\.pageShown, tab == value)
                .opacity(tab == value ? 1 : 0)
                .allowsHitTesting(tab == value)
                .accessibilityHidden(tab != value)
        }
    }
}

/// Hosts root-level sheets in a separate modifier so sheet presentation changes never re-evaluate `RootView.pages`.
private struct RootSheetHost: ViewModifier {
    @Binding var keyFlow: Bool
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(RootSheets.self) private var sheets

    func body(content: Content) -> some View {
        @Bindable var sheets = sheets
        content
            .sheet(isPresented: $keyFlow) { AddProjectFlow(model: model, opening: .connect(.appStore)) }
            .sheet(item: $sheets.paywall) { reason in PaywallView(reason: reason) }
            .sheet(item: $sheets.sources) { request in
                AddProjectFlow(model: model, target: .project(request.projectId), locked: true, opening: request.opening)
            }
            .sheet(item: $sheets.signIn) { request in ReconnectSheet(project: request.project, platform: request.platform) }
            .sheet(item: $sheets.share) { request in ShareSheet(request: request) }
            .sheet(isPresented: Binding(get: { tasks.listShown }, set: { shown in
                tasks.listShown = shown
                if !shown { tasks.editing = nil }
            })) { TasksView() }
            .sheet(isPresented: Binding(get: { ask.memory.listShown }, set: { ask.memory.listShown = $0 })) {
                MemoryView().presentationDetents([.medium, .large])
            }
    }
}

/// Floating banners above the tab bar, isolated so `model.notice`, `ask.dictation`, and `ask.openId` do not invalidate `RootView.pages`.
private struct FloatingOverlays: View {
    @Binding var tab: Tab
    var barHeight: CGFloat
    @Binding var landed: AskStore.Landed?
    @Binding var screenshot: UUID?
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @Environment(CatDirector.self) private var director
    @Environment(CatNudgeCoordinator.self) private var nudges
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive

    var body: some View {
        let sideRail = adaptive.usesSideRail
        let baseBottom: CGFloat = sideRail ? 14 : barHeight + 16
        let nudgeBottom: CGFloat = sideRail ? 14 : barHeight + 52
        let maxW: CGFloat = adaptive.isRegularWidth ? AdaptiveMetrics.floatingBarMaxWidth : .infinity
        ZStack(alignment: .bottom) {
            // Clear of the cat's ears at rest; it only comes out further while a refresh runs.
            // Dictating at a conversation's foot, AskView places this above the live draft and its stop button.
            if tab != .ask || ask.dictation.phase == .idle || ask.openId == nil {
                RefreshNoticeBar()
                    .frame(maxWidth: maxW)
                    .padding(.horizontal, 12)
                    .padding(.bottom, baseBottom)
            }
            if let landed {
                AnswerLandedBar(landed: landed) {
                    tab = .ask
                    ask.open(landed.conversationId)
                    self.landed = nil
                }
                .frame(maxWidth: maxW)
                .padding(.horizontal, 16)
                // Above a refresh's note when both are out.
                .padding(.bottom, baseBottom + (model.notice == nil ? 0 : 68))
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            if screenshot != nil, landed == nil {
                ScreenshotOffer {
                    screenshot = nil
                    ScreenshotOffer.Patience.reset()
                    sheets.openShare(.today(project: nil), from: .screenshot)
                } close: {
                    screenshot = nil
                    ScreenshotOffer.Patience.ignored()
                    Analytics.shareOffered(.screenshot, dismissed: true)
                }
                .frame(maxWidth: maxW)
                .padding(.horizontal, 16)
                .padding(.bottom, baseBottom + (model.notice == nil ? 0 : 68))
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            if let nudge = nudges.current, landed == nil, screenshot == nil, model.notice == nil {
                CatNudgeBubble(nudge: nudge) {
                    guard let chosen = nudges.tap() else { return }
                    model.feedback.tap()
                    switch chosen.action {
                    case .ask(let prompt, let projectId):
                        _ = ask.ask(prompt, about: projectId, from: .catNudge)
                    case .acknowledge:
                        director.acknowledgeWarmly()
                    }
                } dismiss: {
                    model.feedback.tap()
                    nudges.dismiss()
                }
                .frame(maxWidth: maxW)
                .padding(.horizontal, 16)
                // On bottom bar, sits above the peeking cat's head; on side rail, hugs the bottom edge beside the cat.
                .padding(.bottom, nudgeBottom)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .snappy(duration: 0.3), value: landed)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .snappy(duration: 0.3), value: screenshot)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.36, dampingFraction: 0.78), value: nudges.current?.id)
    }
}

/// Watches app state in isolation to schedule or suppress proactive cat bubbles and mirror the cat's peek mood.
private struct CatNudgeWatcher: View {
    var tab: Tab
    var typing: Bool
    var keyFlow: Bool
    var landedShown: Bool
    var screenshotShown: Bool
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(RootSheets.self) private var sheets
    @Environment(CatDirector.self) private var director
    @Environment(CatPlay.self) private var play
    @Environment(CatNudgeCoordinator.self) private var nudges
    @Environment(\.scenePhase) private var scenePhase

    private struct Trigger: Equatable {
        var tab: Tab
        var openProjectId: UUID?
        var blocked: Bool
        var lastRefresh: Date?
        var frequency: AppSettings.CatNudgeFrequency
        var demoMode: Bool
        var active: Bool
    }

    var body: some View {
        let openProject = model.openProjects[tab]
        let blocked = tab == .ask
            || scenePhase != .active
            || typing
            || keyFlow
            || sheets.homeSearching
            || model.isRefreshing
            || model.cat.out
            || model.notice != nil
            || landedShown
            || screenshotShown
            || sheets.paywall != nil
            || sheets.share != nil
            || sheets.sources != nil
            || sheets.signIn != nil
            || play.phase != .idle
            || play.certificate != nil
            || tasks.listShown
            || ask.memory.listShown
            || director.panels > 0
            || ask.isAnswering

        let trigger = Trigger(
            tab: tab,
            openProjectId: openProject,
            blocked: blocked,
            lastRefresh: model.lastRefresh,
            frequency: model.settings.catNudges,
            demoMode: model.settings.demoMode,
            active: scenePhase == .active
        )

        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: trigger, initial: true) { _, next in
                guard let surface = next.tab.nudgeSurface else {
                    nudges.suppress()
                    return
                }
                let context = CatNudgeEngine.Context(
                    surface: surface,
                    openProjectId: next.openProjectId,
                    projects: model.projects.filter { !model.isLocked($0) },
                    todos: model.allToDos,
                    cache: model.cache,
                    now: Date(),
                    calendar: .current,
                    frequency: next.frequency
                )
                nudges.evaluate(context: context, blocked: next.blocked) { $0.title(in: $1) }
            }
            .onChange(of: nudges.current?.mood, initial: true) { _, mood in
                director.nudgeMood = mood
            }
    }
}

private extension Tab {
    var nudgeSurface: CatNudgeEngine.Surface? {
        switch self {
        case .today: .today
        case .money: .money
        case .store: .store
        case .ask: nil
        }
    }
}

/// Shared tab button used by `TabBar`, `OuterSideRail`, and `LeadingNavRail` so glyphs, badges, haptics,
/// and UI-test identifiers stay identical across all device forms.
private struct TabNavButton: View {
    @Binding var tab: Tab
    var value: Tab
    var title: String
    var dot: Color? = nil
    var thinking = false
    var compact = false
    @Environment(AskStore.self) private var ask

    var body: some View {
        let selected = tab == value
        Button {
            // Tapped again, 问问 goes back to its home, as a tab's stack goes back to its root.
            if selected, value == .ask { ask.goHome() }
            tab = value
        } label: {
            VStack(spacing: compact ? 2 : 4) {
                icon(selected: selected)
                    .accessibilityHidden(true)
                    .font(.system(size: compact ? 18 : 20, weight: .medium))
                    .foregroundStyle(selected ? Palette.card : thinking ? Palette.ink : Palette.mute)
                    .frame(width: compact ? 48 : 56, height: compact ? 28 : 32)
                    .background(Palette.ink.opacity(selected ? 1 : 0), in: Capsule())
                    .overlay(alignment: .topTrailing) {
                        if !thinking, let dot {
                            // Ringed in the bar's colour so it reads on the capsule's edge too.
                            Circle().fill(dot).frame(width: 7, height: 7)
                                .padding(2)
                                .background(Palette.card, in: Circle())
                                .offset(x: -1, y: -3)
                        }
                    }
                Text(title)
                    .font(.system(size: compact ? 10.5 : 11, weight: selected ? .bold : .medium))
                    .foregroundStyle(selected ? Palette.ink : Palette.mute)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 46 : 50)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: selected)
            .animation(.easeOut(duration: 0.2), value: thinking)
        }
        .buttonStyle(TactilePressStyle(scale: 0.94, dim: 0.9))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tab-\(String(describing: value))")
    }

    @ViewBuilder
    private func icon(selected: Bool) -> some View {
        switch value {
        case .today: Image(systemName: selected ? "house.fill" : "house")
        case .money: TabBarGlyph.coin.image(selected: selected)
        case .store: Image(systemName: selected ? "star.fill" : "star")
        case .ask:
            if thinking {
                TabBarGlyph.thinkingBubble()
            } else {
                TabBarGlyph.trendBubble.image(selected: selected)
            }
        }
    }
}

private struct TabBar: View {
    @Binding var tab: Tab
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TabNavButton(tab: $tab, value: .today, title: String(localized: "总览"))
            TabNavButton(tab: $tab, value: .money, title: String(localized: "收入"))
            Color.clear.frame(width: 104, height: 50)
            // New reviews waiting for a reply, not every unanswered one: one left on purpose stops counting once seen.
            TabNavButton(tab: $tab, value: .store, title: String(localized: "商店"), dot: tab != .store && model.hasUnseenReviews ? Palette.bad : nil)
            // Still answering while another tab is in front; or an answer that landed while its conversation was not
            // on screen.
            TabNavButton(tab: $tab, value: .ask, title: String(localized: "问问"), dot: ask.hasUnread ? Palette.ink : nil, thinking: tab != .ask && ask.isAnswering)
                .accessibilityValue(tab != .ask && ask.isAnswering ? Text("正在回答…") : ask.hasUnread ? Text("有新回答") : Text(verbatim: ""))
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .background {
            Palette.card
                .overlay(alignment: .top) { Palette.line.frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            RefreshButton(tab: tab)
                .offset(y: -34)
        }
        // Room above the bar for the cat's head when it peeks out, so it never covers a card.
        .padding(.top, 26)
        // A crisp tap when the tab changes (not when the open one is tapped again), like the counters' digit ticks.
        .sensoryFeedback(trigger: tab) { _, _ in
            model.settings.haptics ? .impact(flexibility: .rigid, intensity: 0.7) : nil
        }
    }
}

/// iPhone Duo outer-display vertical refresh rail: sits inside iOS 27's asymmetric side strip BELOW the camera,
/// vertical clock, status ring, and pushed `<` back button so the bottom 112pt returns to content while the yellow
/// refresh button lands right in the one-handed bottom-corner thumb zone.
private struct OuterSideRail: View {
    @Binding var tab: Tab
    var edge: HorizontalEdge
    var width: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.adaptive) private var adaptive

    var body: some View {
        let isTrailing = edge == .trailing
        let railHeight = max(360, adaptive.sceneHeight - AdaptiveMetrics.outerRailTopClearance)
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isTrailing ? 24 : 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: isTrailing ? 0 : 24,
            style: .continuous
        )
        VStack(spacing: 4) {
            VStack(spacing: 4) {
                TabNavButton(tab: $tab, value: .today, title: String(localized: "总览"), compact: true)
                TabNavButton(tab: $tab, value: .money, title: String(localized: "收入"), compact: true)
                TabNavButton(tab: $tab, value: .store, title: String(localized: "商店"), dot: tab != .store && model.hasUnseenReviews ? Palette.bad : nil, compact: true)
                TabNavButton(tab: $tab, value: .ask, title: String(localized: "问问"), dot: ask.hasUnread ? Palette.ink : nil, thinking: tab != .ask && ask.isAnswering, compact: true)
                    .accessibilityValue(tab != .ask && ask.isAnswering ? Text("正在回答…") : ask.hasUnread ? Text("有新回答") : Text(verbatim: ""))
            }
            .padding(.top, 10)
            .padding(.horizontal, 6)

            Spacer(minLength: 42)

            RefreshButton(size: 62, tab: tab)
                .padding(.bottom, 18)
        }
        .frame(width: width, height: railHeight)
        .background {
            shape
                .fill(Palette.card)
                .overlay {
                    shape
                        .strokeBorder(Palette.line, lineWidth: 1)
                        .padding(isTrailing ? .trailing : .leading, -1)
                        .padding(.bottom, -1)
                }
                .clipShape(shape)
                .shadow(color: Palette.shadow.opacity(0.06), radius: 10, x: isTrailing ? -3 : 3, y: -2)
        }
        .sensoryFeedback(trigger: tab) { _, _ in
            model.settings.haptics ? .impact(flexibility: .rigid, intensity: 0.7) : nil
        }
    }
}

/// iPhone Duo unfolded inner-display navigation rail: sits along the leading edge with the yellow refresh button and
/// peeking cat anchored in the bottom-left thumb pedestal, well clear of the center fold hinge.
private struct LeadingNavRail: View {
    @Binding var tab: Tab
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        VStack(spacing: 0) {
            Button {
                tab = .today
            } label: {
                VStack(spacing: 5) {
                    Circle()
                        .fill(Palette.ink)
                        .frame(width: 30, height: 30)
                        .overlay(
                            RefreshArrow()
                                .stroke(Palette.paper, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                                .frame(width: 15, height: 15)
                        )
                    Text(verbatim: "Snuffle")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.ink)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .padding(.bottom, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            Spacer(minLength: 8)

            VStack(spacing: 8) {
                TabNavButton(tab: $tab, value: .today, title: String(localized: "总览"))
                TabNavButton(tab: $tab, value: .money, title: String(localized: "收入"))
                TabNavButton(tab: $tab, value: .store, title: String(localized: "商店"), dot: tab != .store && model.hasUnseenReviews ? Palette.bad : nil)
                TabNavButton(tab: $tab, value: .ask, title: String(localized: "问问"), dot: ask.hasUnread ? Palette.ink : nil, thinking: tab != .ask && ask.isAnswering)
                    .accessibilityValue(tab != .ask && ask.isAnswering ? Text("正在回答…") : ask.hasUnread ? Text("有新回答") : Text(verbatim: ""))
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 42)

            RefreshButton(size: 72, tab: tab)
                .padding(.bottom, 18)
        }
        .frame(width: AdaptiveMetrics.leadingRailWidth)
        .frame(maxHeight: .infinity)
        .background {
            Palette.card
                .overlay(alignment: .trailing) { Palette.line.frame(width: 1) }
                .ignoresSafeArea(edges: [.top, .bottom, .leading])
        }
        .sensoryFeedback(trigger: tab) { _, _ in
            model.settings.haptics ? .impact(flexibility: .rigid, intensity: 0.7) : nil
        }
    }
}

/// 「回答好了」 above the tab bar, for an answer that came back while 问问 was not in front. The cat comes to sit on it.
private struct AnswerLandedBar: View {
    var landed: AskStore.Landed
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Text("回答好了").font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.ink).fixedSize()
                Text(landed.question).font(.system(size: 14)).foregroundStyle(Palette.ink2).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.mute)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line))
            .shadow(color: Palette.shadow.opacity(0.14), radius: 16, y: 8)
            .contentShape(Capsule())
            .catPerch(.landed, width: 36, x: 44, cat: CatState(out: true, watching: true), touchable: false)
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("askLanded")
    }
}

/// The sheets any screen can open over the tabs. Screens ask through the environment (`@Environment(RootSheets.self)`)
/// and RootView presents them: a model rather than closures in the environment, which SwiftUI cannot compare and so
/// would redraw every reader on each update.
@MainActor
@Observable
final class RootSheets {
    var paywall: PaywallReason?
    /// A project's sources, from its page or a number that stopped: 添加, kept to that project.
    var sources: SourcesRequest?
    /// Signing in to a source again, from the note about failed sources.
    var signIn: SignInRequest?
    /// Each time 待你处理 sends the person to the reviews waiting for a reply on the 商店 tab: every project's, or one's.
    var reviewsToAnswer: ReviewsRequest?
    /// The share panel (战报卡).
    var share: ShareRequest?
    /// Global search expanded at the top of 总览; hides the floating tab bar while open.
    var homeSearching = false

    init(paywall: PaywallReason? = nil) {
        self.paywall = paywall
    }

    func openPaywall(_ reason: PaywallReason) { paywall = reason }
    /// `opening` goes straight to one source's page, or to connecting a missing one.
    func openSources(_ projectId: UUID, opening: ConnectRoute? = nil) {
        sources = SourcesRequest(projectId: projectId, opening: opening)
        Analytics.addProjectOpened(.project)
    }
    func openSignIn(to platform: ConnectorID, of project: Project) { signIn = SignInRequest(project: project, platform: platform) }
    func openReviewsToAnswer(of project: UUID? = nil) { reviewsToAnswer = ReviewsRequest(project: project) }
    func openShare(_ moment: ShareMoment, from entry: ShareEntry) { share = ShareRequest(moment: moment, entry: entry) }
}

struct ReviewsRequest: Equatable {
    /// A new one each time, so asking twice for the same reviews still scrolls back to them.
    let id = UUID()
    var project: UUID?
}

struct SourcesRequest: Identifiable {
    var projectId: UUID
    var opening: ConnectRoute?
    var id: UUID { projectId }
}

struct SignInRequest: Identifiable {
    var project: Project
    var platform: ConnectorID
    var id: String { project.id.uuidString + platform.rawValue }
}

enum PaywallReason: String, Identifiable {
    case projects, history, widgets, ask, tasks, cat, general
    var id: String { rawValue }
}

extension EnvironmentValues {
    /// Height of the floating tab bar, including the room above it for the cat. Zero outside the tabs.
    @Entry var tabBarClearance: CGFloat = 0
    /// The on-screen keyboard is up, and the tab bar with it is down. Focus alone says nothing: with a hardware
    /// keyboard no keys come up and the bar stays.
    @Entry var keyboardShown = false
    /// The tab a page is on, and whether that tab is in front (hidden tabs stay alive).
    @Entry var pageTab: Tab?
    @Entry var pageShown = true
}

extension View {
    /// For a tab's scroll view or list: its last row can scroll above the tab bar and the refresh button.
    func clearsTabBar() -> some View { modifier(TabBarClearance()) }
}

private struct TabBarClearance: ViewModifier {
    @Environment(\.tabBarClearance) private var clearance

    func body(content: Content) -> some View {
        content.contentMargins(.bottom, clearance, for: .scrollContent)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var filled = true

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, filled: filled)
    }

    /// A view, so it can read whether the button is enabled.
    private struct Label: View {
        var configuration: Configuration
        var filled: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(filled ? Palette.paper : Palette.ink)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(filled ? Palette.ink : Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(filled ? .clear : Palette.line))
                .opacity(!isEnabled ? 0.35 : pressed ? 0.84 : 1)
                .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
                .animation(pressed ? .easeOut(duration: 0.08) : .spring(response: 0.28, dampingFraction: 0.72), value: pressed)
        }
    }
}

/// A white rounded group, the building block of the detail and settings screens.
struct CardGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct SectionLabel: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Large screen title used by every tab, with an optional control on the right of the title line.
struct ScreenTitle<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(title).font(Typeface.title(34)).foregroundStyle(Palette.ink).layoutPriority(1)
                Spacer(minLength: 0)
                trailing
            }
            if let subtitle {
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Palette.ink2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

extension ScreenTitle where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}
