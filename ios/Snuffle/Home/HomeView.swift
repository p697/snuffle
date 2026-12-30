import SnuffleKit
import SwiftUI

/// 总览: one card per project, every number the way the project counts it. The refresh button lives in the tab bar.
struct HomeView: View {
    private enum SettingsSheet: Identifiable {
        case settings, projects
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive
    @Environment(\.layoutDirection) private var direction
    @State private var settingsSheet: SettingsSheet?
    @State private var editingCard: Project?
    @State private var editingCounting: Project?
    @State private var editingToDos = false
    /// The open project: pushed on the overview in one column, shown in the right pane on dual-pane layouts. One
    /// state for both, so folding or unfolding never rewrites a navigation path mid-rotation.
    @State private var path: [UUID] = []
    /// Expands the right detail pane across the full inner display for multi-chart dashboard inspection.
    @State private var detailFullWidth = false
    @State private var searchStore = GlobalSearchStore()
    @AppStorage(InboxPreference.pin) private var pinInbox = false
    @State private var showingInbox = false
    @State private var adding = false
    @FocusState private var searchFocused: Bool

    /// Resolves the project shown in the right detail pane on dual-pane layouts.
    private var activeDetailProject: Project? {
        let unlocked = model.projects.filter { !model.isLocked($0) }
        if let id = path.last, let match = unlocked.first(where: { $0.id == id }) {
            return match
        }
        return unlocked.first
    }

    var body: some View {
        // 待你处理 where the person put it, while it has something to show (`ToDoLayout.shows`).
        let (todos, more) = model.toDos
        let showsToDos = pinInbox && model.toDoLayout.shows(todos)
        let cards = model.homeCards(toDos: showsToDos)
        let canReorder = cards.count > 1
        let projects = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id, $0) })
        let searching = sheets.homeSearching
        let list = { (dualPane: Bool, activeId: UUID?) in
            overviewList(cards: cards, todos: todos, hasSources: !todos.isEmpty || !more.isEmpty, showsToDos: showsToDos, canReorder: canReorder, projects: projects, dualPane: dualPane, activeId: activeId)
        }
        // Two layouts, never nested: a navigation stack inside the overview's bound stack makes SwiftUI compare the
        // two paths when the posture changes, and it traps (`AnyNavigationPath.Error.comparisonTypeMismatch`).
        Group {
            if adaptive.usesDualPane, searching {
                search
            } else if adaptive.usesDualPane, let detailProject = activeDetailProject {
                if detailFullWidth {
                    detail(detailProject)
                        .transition(.opacity)
                } else {
                    HStack(spacing: 0) {
                        list(true, detailProject.id)
                            .frame(width: adaptive.leadingPaneWidth)
                        PaneDivider()
                        detail(detailProject)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .background(Palette.paper)
                }
            } else {
                NavigationStack(path: $path) {
                    Group {
                        if searching { search } else { list(false, nil) }
                    }
                    .navigationDestination(for: UUID.self) { id in
                        if let project = model.projects.first(where: { $0.id == id }) {
                            ProjectDetailView(project: project)
                        }
                    }
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .snappy(duration: 0.34, extraBounce: 0), value: searching)
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .snappy(duration: 0.28), value: detailFullWidth)
        .sheet(item: $settingsSheet) { sheet in
            SettingsView(path: sheet == .projects ? [.projects] : [])
        }
        .sheet(item: $editingCard) { project in CardEditor(project: project) }
        .sheet(item: $editingCounting) { project in CountingEditor(project: project) }
        .sheet(isPresented: $adding) { AddProjectFlow(model: model).disableVerticalToolbarIfAvailable() }
        .sheet(isPresented: $showingInbox) {
            InboxSheet()
                .presentationDetents(adaptive.isShortHeight ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
                .disableVerticalToolbarIfAvailable()
        }
        .sheet(isPresented: $editingToDos) { ToDoEditor(layout: model.toDoLayout).disableVerticalToolbarIfAvailable() }
        .onChange(of: model.settings.demoMode) {
            searchStore.resetForModeChange()
            if sheets.homeSearching { sheets.homeSearching = false }
            path.removeAll()
            detailFullWidth = false
        }
        .onChange(of: adaptive.usesDualPane) { _, dual in
            if !dual { detailFullWidth = false }
        }
        // A project deleted while it sat in the right pane must not come back as an empty page after folding.
        .onChange(of: model.projects.map(\.id)) { _, ids in path.removeAll { !ids.contains($0) } }
        .modifier(DeskPresentation(preferred: path.last))
        #if DEBUG
        // `-openProject "Lumen Notes"` opens that project's page: the site's screenshots use it.
        .task {
            guard let name = UserDefaults.standard.string(forKey: "openProject") else { return }
            try? await Task.sleep(for: .seconds(1))
            if let project = model.projects.first(where: { $0.name == name }) {
                path = [project.id]
            }
        }
        #endif
    }

    private var search: some View {
        VStack(spacing: 0) {
            expandedSearchHeader
            GlobalSearchView(
                store: searchStore,
                openProject: { project, board in
                    closeSearch()
                    model.openBoards[project.id] = board
                    path = [project.id]
                },
                dismissSearch: closeSearch
            )
            .transition(.opacity.combined(with: .offset(y: 10)))
        }
        .readableWidth(720, active: adaptive.isRegularWidth)
        .background(Palette.paper)
    }

    /// The right pane on dual-pane layouts, with its own stack for the project's 全部看板.
    private func detail(_ project: Project) -> some View {
        NavigationStack {
            ProjectDetailView(project: project, embedded: true, fullWidth: $detailFullWidth)
                .id(project.id)
        }
        .background(Palette.paper)
    }

    private func overviewList(
        cards: [HomeCard],
        todos: [ToDo],
        hasSources: Bool,
        showsToDos: Bool,
        canReorder: Bool,
        projects: [UUID: Project],
        dualPane: Bool,
        activeId: UUID?
    ) -> some View {
        let row = adaptive.overviewStatusRow
        let header = HomeHeader(
            todos: todos, hasSources: hasSources, openSearch: openSearch,
            openSettings: { settingsSheet = .settings },
            openInbox: { showingInbox = true },
            editInbox: { editingToDos = true },
            add: {
                adding = true
                Analytics.addProjectOpened(.home)
            },
            reorder: { settingsSheet = .projects }
        )
        return VStack(spacing: 0) {
            if let row {
                header
                    .padding(.horizontal, 16)
                    // The clock stays on the physical right when the app language flips independently.
                    .padding(direction == .rightToLeft ? .leading : .trailing, row.clearance)
                    .padding(.top, row.top)
                    .padding(.bottom, 12)
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    if row == nil { header }
                    ForEach(cards, id: \.self) { card in
                        switch card {
                        case .toDos:
                            HomeToDoRow(todos: todos)
                                .contextMenu {
                                    if !model.settings.demoMode {
                                        toDoMenu(canReorder: canReorder, isLast: cards.last == .toDos)
                                    }
                                }
                                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                        case .project(let id):
                            if let project = projects[id] {
                                projectCard(project, canReorder: canReorder, dualPane: dualPane, selected: dualPane && activeId == project.id)
                            }
                        }
                    }
                    if model.projects.isEmpty {
                        EmptyProjects()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, row == nil ? adaptive.paneTopPadding : 0)
                // Leave a gap above the floating refresh button at the end of the overview.
                .padding(.bottom, 24)
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: showsToDos)
            }
            .scrollIndicators(.hidden)
            .modifier(YieldNudgeOnScroll())
            .pullToRefresh { model.pull() }
            .clearsTabBar()
        }
        .background(Palette.paper)
        .ignoresSafeArea(.container, edges: row == nil ? [] : .top)
    }

    private func openSearch() {
        model.feedback.tap()
        Analytics.searchOpened()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .snappy(duration: 0.34, extraBounce: 0)) {
            sheets.homeSearching = true
        }
        searchFocused = true
    }

    private func closeSearch() {
        searchFocused = false
        searchStore.clearSession()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .snappy(duration: 0.3, extraBounce: 0)) {
            sheets.homeSearching = false
        }
    }

    private var expandedSearchHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.navIcon)
                    .foregroundStyle(Palette.ink)
                TextField("搜索图表、数值、PR、Issue…", text: Binding(
                    get: { searchStore.query },
                    set: { searchStore.search($0, model: model) }
                ))
                .font(.system(size: 16))
                .foregroundStyle(Palette.ink)
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit {
                    searchStore.recordRecent(searchStore.query)
                    searchStore.search(searchStore.query, model: model, immediate: true)
                }
                .accessibilityIdentifier("globalSearchField")
                if !searchStore.query.isEmpty {
                    Button {
                        searchStore.search("", model: model)
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Palette.mute)
                            .frame(width: 28, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除")
                    .accessibilityIdentifier("globalSearchClear")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background {
                Capsule()
                    .fill(Palette.card)
            }
            .overlay { Capsule().strokeBorder(Palette.ink, lineWidth: 2) }

            Button("取消", action: closeSearch)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(height: 44)
                .accessibilityIdentifier("globalSearchCancel")
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func projectCard(_ project: Project, canReorder: Bool, dualPane: Bool, selected: Bool) -> some View {
        Group {
            if model.isLocked(project) {
                Button {
                    sheets.openPaywall(.projects)
                } label: {
                    ProjectCard(project: project)
                }
            } else if dualPane {
                Button {
                    model.feedback.select()
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)) {
                        path = [project.id]
                    }
                } label: {
                    ProjectCard(project: project, selected: selected)
                }
            } else {
                NavigationLink(value: project.id) {
                    ProjectCard(project: project)
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .contextMenu {
            if ShareComposer(model: model).today(project.id) != nil {
                Button("分享", systemImage: "square.and.arrow.up") { sheets.openShare(.today(project: project.id), from: .card) }
                    .accessibilityIdentifier("shareCard")
            }
            AskNumberMenu(project: project)
            // Demo projects are fixed; the person's own can be changed and put in another order.
            if !model.settings.demoMode {
                Button("编辑卡片", systemImage: "rectangle.on.rectangle") { editingCard = project }
                if project.posthog != nil {
                    Button("口径", systemImage: "function") { editingCounting = project }
                }
                if canReorder { reorderButton }
            }
        } preview: {
            // UIKit hosts the context preview outside the scene's SwiftUI environment.
            ProjectCard(project: project, menuPreview: true)
                .environment(model)
                .environment(\.adaptive, adaptive)
                .environment(\.accent, model.settings.accent.color)
                .frame(width: min(380, max(1, (adaptive.overlayWidth ?? adaptive.contentWidth) - 32)))
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false)
        }
    }

    /// 待你处理's menu: what it holds, where it sits, or off 总览 (back from 设置 › 项目).
    @ViewBuilder
    private func toDoMenu(canReorder: Bool, isLast: Bool) -> some View {
        Button("问问待办", image: .askBubble) {
            ask.ask(String(localized: "帮我看看现在待处理的事情，哪些最急？"), about: nil, from: .todo)
        }
        Button("编辑卡片", systemImage: "rectangle.on.rectangle") { editingToDos = true }
        if canReorder { reorderButton }
        if !isLast {
            Button("移到最下面", systemImage: "arrow.down.to.line") { animate { model.moveToDosToBottom() } }
        }
        Button("隐藏", systemImage: "eye.slash") {
            animate { model.updateToDos { $0.hidden = true } }
            Analytics.toDosShown(false, from: .home)
        }
    }

    private var reorderButton: some View {
        Button("调整顺序", systemImage: "arrow.up.arrow.down") {
            settingsSheet = .projects
        }
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, change)
    }
}

/// Isolates `model.toDoReads` observation so sweeping to-do cells never invalidate `HomeView` or sibling project cards.
private struct HomeToDoRow: View {
    var todos: [ToDo]
    @Environment(AppModel.self) private var model

    var body: some View {
        ToDoCard(todos: todos, reads: model.toDoReads)
    }
}

/// Keep refresh status changes local so the list and its to-dos do not rebuild when the title rolls over.
private struct HomeHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var weekNews = RecapWeekNews()
    var todos: [ToDo]
    var hasSources: Bool
    var openSearch: () -> Void
    var openSettings: () -> Void
    var openInbox: () -> Void
    var editInbox: () -> Void
    var add: () -> Void
    var reorder: () -> Void

    /// 总览, the way out of demo mode, then a short muted line with when the last refresh was. While a refresh runs
    /// the title rolls over to its count ("第 12 次") and the line says when the one before it was. Where the title and
    /// the status do not fit on one line (long languages), the status sits under the title instead of shrinking away.
    /// Each layout is sized for the widest the header gets, resting or refreshing, so it never switches mid-refresh.
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            HomeHeadingLayout {
                ZStack(alignment: .leadingFirstTextBaseline) {
                    HomeTitle.rest
                    RefreshCount(count: model.refreshCountToday + 1, measuring: true)
                }
                .hidden()
                .accessibilityHidden(true)
                .overlay(alignment: .leadingFirstTextBaseline) { HomeTitle() }
                if model.marksDemo {
                    LeaveDemoButton()
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                }
                ZStack(alignment: .leading) {
                    statusText(longStatus, arrow: true)
                    statusText(String(localized: "上次 \(Format.ago(.now.addingTimeInterval(-50 * 60)))"))
                }
                .hidden()
                .accessibilityHidden(true)
                .overlay(alignment: .leading) {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        let text = status(now: context.date)
                        if !model.isRefreshing, model.lastRefresh != nil {
                            Button {
                                model.feedback.tap()
                                sheets.recap = RecapRequest(lastWeek: weekNews.ready)
                                weekNews.seen()
                            } label: {
                                statusText(text, arrow: true)
                                    .overlay(alignment: .topTrailing) {
                                        if weekNews.ready {
                                            Circle().fill(accent).stroke(Palette.ink, lineWidth: 1)
                                                .frame(width: 7, height: 7).offset(x: 8, y: -2)
                                        }
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .padding(.vertical, -13)
                            .buttonStyle(StatusButtonStyle())
                            .accessibilityLabel(Text(verbatim: text))
                            .accessibilityValue(weekNews.ready ? Text("上周的条码好了") : Text(verbatim: ""))
                            .accessibilityHint("看今天的小票")
                            .accessibilityIdentifier("refreshStatus")
                        } else {
                            statusText(text)
                                .foregroundStyle(Palette.ink2)
                                .accessibilityIdentifier("refreshStatus")
                        }
                    }
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.86), value: model.isRefreshing)
            if !todos.isEmpty, !model.toDoLayout.hidden {
                InboxButton(todos: todos, demo: model.settings.demoMode, open: openInbox)
            }
            Menu {
                if !model.projects.isEmpty {
                    Button("搜索", systemImage: "magnifyingglass", action: openSearch)
                        .accessibilityIdentifier("homeSearch")
                }
                if !model.settings.demoMode {
                    Button("添加", systemImage: "plus", action: add)
                        .accessibilityIdentifier("homeAddProject")
                    if model.projects.count > 1 {
                        Button("调整顺序", systemImage: "arrow.up.arrow.down", action: reorder)
                    }
                }
                if hasSources {
                    Menu("待你处理", systemImage: "tray") {
                        Button("编辑卡片", systemImage: "slider.horizontal.3", action: editInbox)
                            .accessibilityIdentifier("editInbox")
                        let hidden = model.toDoLayout.hidden
                        Button {
                            model.updateToDos { $0.hidden.toggle() }
                            Analytics.toDosShown(hidden, from: .home)
                        } label: {
                            if hidden {
                                Label("在总览上显示", systemImage: "eye")
                            } else {
                                Label("从总览隐藏", systemImage: "eye.slash")
                            }
                        }
                    }
                }
                if model.projects.contains(where: { $0.card.trend && $0.posthog != nil && !model.isLocked($0) }) {
                    Section("收起时显示") {
                        foldedOption("今日", rolling: false)
                        foldedOption("近 24 小时", rolling: true)
                    }
                }
                Button("设置", systemImage: "gearshape", action: openSettings)
                    .accessibilityIdentifier("settings")
            } label: {
                Image(systemName: "ellipsis")
                    .font(.navIcon)
                    .foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 44)
                    .glassBackground(in: Circle())
            }
            .accessibilityLabel("更多")
            .accessibilityIdentifier("homeMore")
        }
        .padding(.horizontal, 4)
        .task(id: model.lastRefresh) { await weekNews.look(in: model) }
    }

    private func foldedOption(_ title: LocalizedStringKey, rolling: Bool) -> some View {
        Toggle(title, isOn: Binding(
            get: { model.foldedRolling == rolling },
            set: { _ in model.selectFoldedRange(rolling: rolling) }
        ))
    }

    private func statusText(_ text: String, arrow: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: text).lineLimit(1)
            if arrow {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 13))
    }

    /// The longest the status gets, with the failed sources it names.
    private var longStatus: String {
        let base = String(localized: "\(Format.ago(.now.addingTimeInterval(-50 * 60))) · 第 \(88) 次")
        return model.sourceProblem.map { base + " · " + $0.summary } ?? base
    }

    /// Empty before the first refresh: the button says what to do. Names the sources that failed, which stays after
    /// their note is closed. During a refresh, when the one before it was, to the second.
    private func status(now: Date) -> String {
        if model.isRefreshing {
            return model.refreshBefore.map { String(localized: "上次 \(Format.ago($0, now: now, seconds: true))") } ?? ""
        }
        guard let last = model.lastRefresh else { return "" }
        let when = Format.ago(last, now: now)
        let count = model.refreshCountToday
        let base = count > 0 ? String(localized: "\(when) · 第 \(count) 次") : when
        return model.sourceProblem.map { base + " · " + $0.summary } ?? base
    }
}

private struct StatusButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 1.08 : 1, anchor: .leading)
            .foregroundStyle(configuration.isPressed ? Palette.ink : Palette.ink2)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

/// One title, optional demo button and status. Cache their ideal metrics across the sizing proposals
/// a sheet transition sends to the underlying navigation stack.
private struct HomeHeadingLayout: Layout {
    func makeCache(subviews: Subviews) -> [ViewDimensions] {
        subviews.map { $0.dimensions(in: .unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [ViewDimensions]) -> CGSize {
        let ideal = cache.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(max(0, cache.count - 1)) * 10
        let width = proposal.width ?? ideal
        let frames = frames(width: width, metrics: cache)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [ViewDimensions]) {
        for (child, frame) in zip(subviews, frames(width: bounds.width, metrics: cache)) {
            child.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, metrics: [ViewDimensions]) -> [CGRect] {
        // Fill the first line until the next item needs its own. On the second line the status
        // takes the remaining width, including in languages where the demo button wraps with it.
        guard let title = metrics.first else { return [] }
        var firstCount = 1
        var used = title.width
        for metric in metrics.dropFirst() {
            guard used + 10 + metric.width <= width else { break }
            used += 10 + metric.width
            firstCount += 1
        }
        var frames: [CGRect] = []
        var top: CGFloat = 0
        for line in [metrics.prefix(firstCount), metrics.dropFirst(firstCount)] where !line.isEmpty {
            let baseline = line.map { $0[.firstTextBaseline] }.max() ?? 0
            var x: CGFloat = line.startIndex > 0 && line.count == 1 ? 2 : 0
            for metric in line {
                let size = CGSize(width: min(metric.width, max(0, width - x)), height: metric.height)
                frames.append(CGRect(origin: CGPoint(x: x, y: top + baseline - metric[.firstTextBaseline]), size: size))
                x += size.width + 10
            }
            top = frames.map(\.maxY).max() ?? 0
        }
        return frames
    }
}

/// 总览, which fades to this refresh's count while it runs and back when the refresh is done. Only the number rolls,
/// on from the one before; the swap itself is a plain fade so it never reads as a roll of its own.
private struct HomeTitle: View {
    @Environment(AppModel.self) private var model

    static var rest: some View {
        Text("总览")
            .font(Typeface.title(40))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if model.isRefreshing {
                // Read when the count comes in, before this refresh is counted.
                RisingCount(to: model.refreshCountToday + 1).transition(.opacity)
            } else {
                Self.rest.transition(.opacity)
            }
        }
    }
}

/// Comes in showing the count before this refresh, then rolls on to this one. Made anew for each refresh, so it
/// starts from the right number instead of whatever the last refresh left.
private struct RisingCount: View {
    @State private var shown: Int
    @State private var target: Int

    init(to target: Int) {
        _shown = State(initialValue: max(1, target - 1))
        _target = State(initialValue: target)
    }

    var body: some View {
        RefreshCount(count: shown).task {
            guard shown != target else { return }
            try? await Task.sleep(for: .milliseconds(450))
            shown = target
        }
    }
}

/// "第 12 次" in the title's type, the number on odometer columns like the cards' numbers.
private struct RefreshCount: View {
    var count: Int
    var measuring = false

    /// Marks where the number goes in the translated sentence; the number is drawn on its own.
    private static let slot = "\u{2063}"
    private static var gap: some View { Color.clear.frame(width: 10, height: 1) }

    var body: some View {
        let number = Format.number(count)
        let parts = String(localized: "第 \(Self.slot) 次", comment: "The home title while a refresh runs: which refresh of the day this is.")
            // Right-to-left languages get the number wrapped in direction isolates; the number has its own view.
            .filter { !"\u{2066}\u{2067}\u{2068}\u{2069}".contains($0) }
            .components(separatedBy: Self.slot)
        let before = parts[0]
        let after = parts.count > 1 ? parts[1] : ""
        // Spaces beside the number become fixed gaps: right-to-left text drops a space at its end.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: before.trimmingCharacters(in: .whitespaces))
            if before.last?.isWhitespace == true { Self.gap }
            if measuring {
                Text(verbatim: number)
                    .font(Typeface.number(46).monospacedDigit())
                    .frame(height: 46)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 46 * 0.14 }
            } else {
                Odometer(text: number, size: 46)
            }
            if after.first?.isWhitespace == true { Self.gap }
            Text(verbatim: after.trimmingCharacters(in: .whitespaces))
        }
        .font(Typeface.title(40))
        .foregroundStyle(Palette.ink)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: parts.joined(separator: number)))
    }
}

/// "● 示例 退出": says the numbers are made up, and is the way back, where the eye already is.
private struct LeaveDemoButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent

    var body: some View {
        Button {
            model.update { $0.demoMode = false }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text("示例").foregroundStyle(Palette.ink2)
                Text("退出").fontWeight(.bold).foregroundStyle(Palette.ink)
                Image(systemName: "xmark").font(.metaIcon).foregroundStyle(Palette.ink)
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.95, dim: 0.88))
        .fixedSize()
        .accessibilityLabel(model.workspace.projects.isEmpty ? "正在看示例数据，退出并连接真实项目" : "正在看示例数据，退出并回到我的项目")
        .accessibilityIdentifier("leaveDemo")
    }
}

private struct EmptyProjects: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        VStack(spacing: 12) {
            Text("还没有项目")
                .font(.system(size: 17, weight: .bold))
            Text("连上 PostHog 或商店后台，每次刷新都能看到新增用户、收入和评论。")
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.center)
            Button("添加第一个项目") {
                adding = true
                Analytics.addProjectOpened(.home)
            }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .sheet(isPresented: $adding) { AddProjectFlow(model: model) }
    }
}

/// 问问这个数 in a card's menu: each number on the card, ready to take to 问问 with ways into it. A view of its own, so
/// only the menu reads the last refresh.
private struct AskNumberMenu: View {
    var project: Project
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        let numbers = AskAttachment.cardNumbers(project, model: model)
        if !numbers.isEmpty {
            Menu("问问这个数", image: .askBubble) {
                ForEach(numbers) { item in
                    Button("\(item.title) \(item.subtitle)") {
                        ask.attach(item, suggestions: AskWays.number(item, in: project, snapshot: model.snapshot(project.id)), from: .cardMenu)
                    }
                }
            }
        }
        if !model.isLocked(project), let snapshot = model.snapshot(project.id), let trend = AskAttachment.activeDays(project, snapshot: snapshot) {
            Button("问问走势", systemImage: "chart.bar") {
                ask.attach(trend, suggestions: AskWays.days(snapshot.dailyActive.map(Double.init), split: project.surfaceRows(in: snapshot).isEmpty), from: .cardMenu)
            }
        }
    }
}
