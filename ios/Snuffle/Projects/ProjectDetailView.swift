import Charts
import SnuffleKit
import SwiftUI

/// One project's board, the phone version of its PostHog dashboard: the four people numbers (tap one for how it is
/// counted), the platform split, a chart per number by platform, everything else it reads, and its sources with the
/// missing ones a tap away. Everything to change sits in one menu. Under the name, chips switch between this overview
/// (核心数据) and the project's PostHog dashboards, each read as it is (`DashboardBoard`).
struct ProjectDetailView: View {
    var project: Project
    /// True when rendered inside HomeView's Master-Detail right pane on iPhone Duo inner landscape.
    var embedded = false
    /// Optional toggle binding to expand the embedded detail pane across the full inner display.
    var fullWidth: Binding<Bool>? = nil
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var askStore
    @Environment(RootSheets.self) private var sheets
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.pageTab) private var pageTab
    @Environment(\.adaptive) private var adaptive
    @State private var containerWidth: CGFloat = 393
    /// The range picked; until then 30 days with Pro, 7 without.
    @State private var picked: Int?
    @State private var loading = false
    @State private var boardError: String?
    @State private var editing = false
    @State private var editingCard = false
    @State private var editingCounting = false
    @State private var connecting: ConnectorID?
    @State private var sheetMetric: Metric?
    /// The PostHog account cannot read dashboards (connected before Snuffle asked to): signing in again allows it.
    @State private var dashboardsNeedAccess = false
    /// Bumped after signing in again, to list the dashboards once more.
    @State private var signedIn = 0
    /// 速览 or 图表 per dashboard, once switched; until then large dashboards open in 速览.
    @State private var skims: [Int: Bool] = [:]
    @State private var showingAll = false
    @State private var openedFrom = Analytics.DashboardEntry.chip

    /// The saved project, which the editors change after this page opened.
    private var current: Project { model.projects.first { $0.id == project.id } ?? project }
    private var snapshot: ProjectSnapshot? { model.snapshot(project.id) }
    /// What went up in the latest refresh, while its marks show.
    private var mark: SnapshotChange? { model.markFade.isFaded(.project(project.id)) ? nil : model.marks[project.id] }
    private var board: ProjectBoard? { model.boards[project.id]?[days] }
    private var canSeeMonth: Bool { model.pro.isPro || model.settings.demoMode }
    private var days: Int { picked ?? (canSeeMonth ? 30 : 7) }
    /// One source or none: what is missing matters more than the charts, so the sources come right after the numbers.
    private var thin: Bool { current.connectors.count <= 1 }
    private var demo: Bool { model.settings.demoMode }
    /// The dashboard shown instead of the overview.
    private var openBoard: DashboardRef? { current.posthog == nil ? nil : model.openBoards[project.id] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if current.posthog != nil { boardChips }
                if let openBoard {
                    let run = model.dashboardRun(for: current, openBoard)
                    DashboardBoard(project: current, run: run, skim: skimBinding(run))
                        .id(openBoard.id)
                } else {
                    overview
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, embedded ? adaptive.paneTopPadding : 16)
            .padding(.bottom, 24)
        }
        // Every project, like the button, with this one first. On a dashboard, the pull computes its charts afresh
        // instead; each chart shows its own progress.
        .pullToRefresh {
            if let openBoard {
                let run = model.dashboardRun(for: current, openBoard)
                Task { await run.reload(current, provider: model.provider) }
            } else {
                model.pull(first: project.id)
            }
        }
        .clearsTabBar()
        .background(Palette.paper)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(containerWidth - width) > 1 { containerWidth = width }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(embedded ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            if !embedded, pageTab != nil, !model.isLocked(current) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        askStore.openHome(scope: current.id)
                    } label: {
                        HStack(spacing: 5) {
                            AskIcon(size: 16)
                            Text("问问").font(.system(size: 14, weight: .bold))
                        }
                    }
                    .accessibilityIdentifier("projectAsk")
                }
            }
            if !embedded, !demo {
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
        }
        .onAppear {
            if let pageTab { model.openProjects[pageTab] = project.id }
            if !demo { model.recentProjectId = project.id }
        }
        .onDisappear { if let pageTab, model.openProjects[pageTab] == project.id { model.openProjects[pageTab] = nil } }
        .sheet(isPresented: $editing) { ProjectEditor(project: current) }
        .sheet(isPresented: $editingCard) { CardEditor(project: current) }
        .sheet(isPresented: $editingCounting) { CountingEditor(project: current) }
        .sheet(item: $connecting, onDismiss: { signedIn += 1 }) { platform in ReconnectSheet(project: current, platform: platform) }
        .sheet(item: $sheetMetric) { metric in MetricSheet(project: current, metric: metric) }
        // Deleted from the editor: leave the page instead of showing an empty one.
        .onChange(of: model.workspace.projects.contains { $0.id == project.id }) { _, exists in
            if !exists { dismiss() }
        }
        // Read again when this project lands, not when the whole refresh ends.
        .task(id: BoardKey(days: days, refreshed: snapshot?.fetchedAt, counting: current.metrics)) { await loadBoard() }
        .task(id: ListKey(link: current.posthog, signedIn: signedIn)) {
            guard current.posthog != nil else { return }
            do {
                try await model.listDashboards(current)
                dashboardsNeedAccess = false
            } catch {
                let kind = FailureKind(error)
                if !Task.isCancelled { dashboardsNeedAccess = kind == .forbidden || kind == .unauthorized }
            }
        }
        .task(id: openBoard) { await loadOpenBoard() }
        .navigationDestination(isPresented: $showingAll) {
            AllBoardsView(project: current) { ref in
                open(ref, from: .all)
                showingAll = false
            }
        }
    }

    /// The overview: the project's numbers, charts and sources.
    @ViewBuilder
    private var overview: some View {
        if dashboardsNeedAccess, !demo, !model.dismissedDashboardOffers.contains(project.id) { reconnectOffer }
        heroes
        // Not inside 设置, where 问问 is behind the sheet.
        if pageTab != nil, !model.isLocked(current) { AskProjectSection(project: current) }
        if thin { sources }
        if let platforms = snapshot?.platforms, !platforms.isEmpty {
            PlatformCard(project: current, platforms: platforms, style: PlatformStyle(current), readAt: snapshot?.fetchedAt ?? .now, edit: current.metrics.surfaces == nil || demo ? nil : { editingCounting = true })
        }
        if current.posthog != nil {
            rangePicker
            charts
        }
        others
        if !thin { sources }
    }

    private struct BoardKey: Equatable { var days: Int; var refreshed: Date?; var counting: MetricSettings }

    // MARK: Dashboards

    /// 核心数据, the starred dashboards (and one opened from the list of all), and every dashboard.
    private var boardChips: some View {
        let shelf = model.shelf(for: current) ?? []
        let chips = shelf + (openBoard.map { open in shelf.contains { $0.id == open.id } ? [] : [open] } ?? [])
        let clipToBounds = adaptive.hasHorizontalSafeAreaStrip || embedded
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: String(localized: "核心数据"), selected: openBoard == nil) { model.openBoards[project.id] = nil }
                    .accessibilityIdentifier("boardChip-overview")
                ForEach(chips, id: \.id) { ref in
                    FilterChip(title: DashboardShelf.name(ref.name, in: current.name), selected: openBoard?.id == ref.id) { open(ref, from: .chip) }
                        .accessibilityIdentifier("boardChip-\(ref.id)")
                }
                FilterChip(
                    title: model.dashboardLists[project.id].map { String(localized: "全部 \($0.count)") } ?? String(localized: "全部"),
                    selected: false, icon: "square.grid.2x2.fill", dashed: true
                ) { showingAll = true }
                    .accessibilityIdentifier("boardChip-all")
            }
            .padding(.horizontal, clipToBounds ? 2 : 16)
        }
        .padding(.horizontal, clipToBounds ? 0 : -16)
        .clipped()
    }

    private func open(_ ref: DashboardRef, from entry: Analytics.DashboardEntry) {
        openedFrom = entry
        model.openBoards[project.id] = ref
    }

    private func skimBinding(_ run: DashboardRun) -> Binding<Bool> {
        Binding(
            get: { skims[run.ref.id] ?? (run.chartCount > DashboardBoard.skimFrom) },
            set: { skims[run.ref.id] = $0 }
        )
    }

    /// Reads the dashboard shown the first time it opens while the app is open; afterwards it shows what it has.
    private func loadOpenBoard() async {
        guard let openBoard else { return }
        let run = model.dashboardRun(for: current, openBoard)
        if run.detail == nil { await run.load(current, provider: model.provider) }
        guard run.detail != nil, !Task.isCancelled else { return }
        Analytics.dashboardOpened(openedFrom, charts: run.chartCount, skim: skims[openBoard.id] ?? (run.chartCount > DashboardBoard.skimFrom))
        openedFrom = .chip
    }
    private struct ListKey: Equatable { var link: PostHogLink?; var signedIn: Int }

    /// The one place to change the project: its card on 总览, its counting (口径), its settings.
    private var menu: some View {
        Menu {
            Button("编辑卡片", systemImage: "rectangle.on.rectangle") { editingCard = true }
                .accessibilityIdentifier("editCard")
            if current.posthog != nil {
                Button("口径", systemImage: "function") { editingCounting = true }
                    .accessibilityIdentifier("editCounting")
            }
            Divider()
            Button("项目设置", systemImage: "gearshape") { editing = true }
                .accessibilityIdentifier("projectSettings")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("更多")
        .accessibilityIdentifier("projectMenu")
    }

    // MARK: Header and numbers

    private var header: some View {
        Group {
            if embedded {
                // Two-row header matching HomeHeader's exact 44pt top button row baseline and full-width status line,
                // keeping title and subtitle crisp on one line with uniform 44×44 glass circular controls.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 10) {
                        ProjectBadge(project: current, size: 38)
                        Text(current.name)
                            .font(Typeface.title(24))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Spacer(minLength: 6)
                        HStack(spacing: 8) {
                            if pageTab != nil, !model.isLocked(current) {
                                RoundIconButton(label: String(localized: "问问")) {
                                    askStore.openHome(scope: current.id)
                                } icon: {
                                    AskIcon(size: 19)
                                }
                                .accessibilityIdentifier("projectAsk")
                            }
                            if let fullWidth {
                                RoundIconButton(
                                    systemName: fullWidth.wrappedValue ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right",
                                    label: fullWidth.wrappedValue ? String(localized: "恢复双栏") : String(localized: "全宽看板")
                                ) {
                                    model.feedback.select()
                                    fullWidth.wrappedValue.toggle()
                                }
                                .accessibilityIdentifier("projectToggleFullWidth")
                            }
                            if !demo {
                                Menu {
                                    Button("编辑卡片", systemImage: "rectangle.on.rectangle") { editingCard = true }
                                        .accessibilityIdentifier("editCard")
                                    if current.posthog != nil {
                                        Button("口径", systemImage: "function") { editingCounting = true }
                                            .accessibilityIdentifier("editCounting")
                                    }
                                    Divider()
                                    Button("项目设置", systemImage: "gearshape") { editing = true }
                                        .accessibilityIdentifier("projectSettings")
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.navIcon)
                                        .foregroundStyle(Palette.ink)
                                        .frame(width: 44, height: 44)
                                        .glassBackground(in: Circle())
                                }
                                .accessibilityLabel("更多")
                                .accessibilityIdentifier("projectMenu")
                            }
                        }
                    }
                    .frame(minHeight: 44)

                    Text(statusLine)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .padding(.leading, 2)
                }
                .padding(.horizontal, 4)
            } else {
                HStack(spacing: 12) {
                    ProjectBadge(project: current, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(current.name)
                            .font(Typeface.title(24))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(statusLine)
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    /// "刚刚更新 · 按 UTC 计日".
    private var statusLine: String {
        if model.stage(project.id) == .loading { return String(localized: "正在刷新…") }
        var parts = [snapshot.map { String(localized: "更新于 \(Format.ago($0.fetchedAt))") } ?? String(localized: "还没刷新过")]
        if let zone = current.dayZoneLabel { parts.append(String(localized: "按 \(zone) 计日")) }
        return parts.joined(separator: " · ")
    }

    /// Above the numbers, when the PostHog account cannot read dashboards: a one-line offer to sign in again, until it
    /// is closed.
    private var reconnectOffer: some View {
        OfferRow(title: String(localized: "重连 PostHog，读取看板"), action: String(localized: "重连"), run: { connecting = .posthog }, close: {
            model.dismissDashboardOffer(for: current)
        })
    }

    /// The four people numbers, or for a project without PostHog whatever its card shows.
    private var heroMetrics: [Metric] {
        let people = MetricsInUse.board.filter { $0.isAvailable(in: current) }
        return people.isEmpty ? Array(current.card.visible(in: current).metrics.prefix(4)) : people
    }

    private var isWideBoard: Bool { containerWidth >= 680 }

    private var tileColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: isWideBoard ? 4 : 2)
    }

    private var heroes: some View {
        LazyVGrid(columns: tileColumns, spacing: 10) {
            ForEach(heroMetrics, id: \.self) { metric in
                Button { sheetMetric = metric } label: {
                    NumberTile(project: current, metric: metric, snapshot: snapshot, rise: mark?[metric], menu: !model.isLocked(current))
                        .refreshLift(model.stage(project.id), cornerRadius: 20)
                }
                    .buttonStyle(.plain)
                    .accessibilityHint("看这个数怎么算")
                    .accessibilityIdentifier("tile-\(metric.id)")
                    .contextMenu { NumberMenuItems(project: current, metric: metric) { sheetMetric = metric } }
                    .overlay(alignment: .topTrailing) {
                        if !model.isLocked(current) {
                            AskItemButton(
                                title: "问问这个数",
                                identifier: "tileMenu-\(metric.id)",
                                item: { metricAttachment(metric) },
                                suggestions: { metricSuggestions(metric) }
                            )
                            .padding(.top, 10)
                            .padding(.trailing, 10)
                        }
                    }
            }
        }
        .marksSeen(.project(project.id), marked: model.marks[project.id] != nil)
    }

    // MARK: Charts

    /// "走势": Snuffle's own charts, apart from the dashboard's, with the range they cover beside the heading.
    private var rangePicker: some View {
        HStack(spacing: 12) {
            Text("走势").font(.system(size: 18, weight: .heavy)).foregroundStyle(Palette.ink)
            Spacer(minLength: 8)
            Picker("范围", selection: Binding(get: { days }, set: select)) {
                Text("7 天").tag(7)
                Text(canSeeMonth ? "30 天" : "30 天 · Pro").tag(30)
            }
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .padding(.leading, 4)
    }

    private func select(_ next: Int) {
        if next == 30 && !canSeeMonth {
            sheets.openPaywall(.history)
            return
        }
        picked = next
    }

    @ViewBuilder
    private var charts: some View {
        if let board {
            let zone = current.zone
            let style = PlatformStyle(current)
            let day = { (date: Date) in StackedChart.Bar.Day(label: Format.day(date, in: zone), iso: AskAttachment.day(date, in: zone)) }
            let chartCols = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: isWideBoard ? 2 : 1)
            LazyVGrid(columns: chartCols, spacing: 12) {
                if board.days.contains(where: { !$0.total.isEmpty }) {
                    StackedChart(
                        title: String(localized: "累计 · 按平台"),
                        note: String(localized: "每天结束时一共有多少，今天到现在为止"),
                        bars: board.days.map { StackedChart.Bar(day: day($0.day), parts: $0.total) },
                        platforms: board.platforms,
                        names: style.names,
                        colors: style.colors,
                        ask: ask("total", about: "Everyone counted up to the end of each day (today so far), by platform: total_users day by day.")
                    )
                }
                StackedChart(
                    title: String(localized: "每日活跃 · 按平台"),
                    note: Metric.activeToday.explanation(in: current),
                    bars: board.days.map { StackedChart.Bar(day: day($0.day), parts: $0.active) },
                    platforms: board.platforms,
                    names: style.names,
                    colors: style.colors,
                    ask: ask("active", about: "People active each day, by platform: active_today day by day.")
                )
                StackedChart(
                    title: String(localized: "每日新增 · 按平台"),
                    note: Metric.newUsers.explanation(in: current),
                    bars: board.days.map { StackedChart.Bar(day: day($0.day), parts: $0.new) },
                    platforms: board.platforms,
                    names: style.names,
                    colors: style.colors,
                    ask: ask("new", about: "New users each day, by platform: new_users day by day.")
                )
                if !board.weeks.isEmpty {
                    StackedChart(
                        title: String(localized: "每周活跃 · 新 / 老"),
                        note: String(localized: "每周用过的里面，第一次来的和回来的；这周还没过完"),
                        bars: board.weeks.map { StackedChart.Bar(day: day($0.start), parts: ["new": $0.new, "returning": $0.returning]) },
                        platforms: ["returning", "new"],
                        names: ["new": String(localized: "新"), "returning": String(localized: "老")],
                        colors: ["new": Palette.ink, "returning": Color(light: 0x8A8A80, dark: 0x6E6E66)],
                        ask: ask("weeks", about: "People active each week (days are the weeks' first days), split into new (first seen that week) and returning; the last week is not over.", split: false)
                    )
                }
                if board.hasRevenue {
                    StackedChart(
                        title: String(localized: "每日收入"),
                        note: Metric.revenue.explanation(in: current),
                        bars: board.days.map { StackedChart.Bar(day: day($0.day), parts: ["revenue": Int(($0.revenue ?? 0).rounded())]) },
                        platforms: ["revenue"],
                        names: ["revenue": Metric.revenue.title],
                        colors: ["revenue": Palette.up],
                        money: true, currency: current.revenueCurrency,
                        ask: ask("revenue", about: "Revenue each day, rounded to whole units, as the project's counting takes revenue.", split: false)
                    )
                }
            }
        } else if loading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 160)
        }
        if let boardError {
            ErrorText(text: boardError)
        }
    }

    /// What 问问这张图 takes from one of the charts above: where it is, what it counts, and the days shown.
    private func ask(_ chart: String, about: String, split: Bool = true) -> StackedChart.Ask {
        let zone = current.posthog?.timeZone ?? TimeZone.current.identifier
        return StackedChart.Ask(
            id: "\(chart)-\(AskContext.id(current))-\(days)",
            projectId: current.id,
            about: "\(about) The last \(days) days, in \(zone); counted the project's way (call counting for how).",
            readAt: snapshot?.fetchedAt ?? .now,
            split: split
        )
    }

    private func loadBoard() async {
        guard current.posthog != nil || current.revenueCat != nil || current.stripe != nil else { return }
        loading = true
        defer { loading = false }
        do {
            try await model.loadBoard(current, days: days)
            boardError = nil
        } catch {
            if !Task.isCancelled { boardError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    // MARK: Everything else

    /// Numbers the project reads besides the four above: revenue, orders, subscriptions, reviews.
    private var otherMetrics: [Metric] {
        let shown = Set(heroMetrics)
        let library = Metric.library.filter { !shown.contains($0) && $0.isAvailable(in: current) && snapshot?[$0] != nil && !$0.isScoped && $0 != .newWeek }
        let card = current.card.metrics.filter { !shown.contains($0) && $0.isAvailable(in: current) }
        var seen = Set<Metric>()
        return (card + library).filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private var others: some View {
        if !otherMetrics.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(String(localized: "其他"))
                LazyVGrid(columns: tileColumns, spacing: 10) {
                    ForEach(otherMetrics, id: \.self) { metric in
                        Button { sheetMetric = metric } label: {
                            NumberTile(project: current, metric: metric, snapshot: snapshot, compact: true, menu: !model.isLocked(current))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("看这个数怎么算")
                        .accessibilityIdentifier("tile-\(metric.id)")
                        .contextMenu { NumberMenuItems(project: current, metric: metric) { sheetMetric = metric } }
                        .overlay(alignment: .topTrailing) {
                            if !model.isLocked(current) {
                                AskItemButton(
                                    title: "问问这个数",
                                    identifier: "tileMenu-\(metric.id)",
                                    item: { metricAttachment(metric) },
                                    suggestions: { metricSuggestions(metric) }
                                )
                                .padding(.top, 10)
                                .padding(.trailing, 10)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Where the numbers come from: four tiles, the missing ones connected right here; a connected one opens when it
    /// was read and what it gives.
    private var sources: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "数据来源"))
            SourceSlots(
                project: current,
                failed: Set(snapshot?.failures.map(\.connector) ?? []),
                open: demo ? nil : { sheets.openSources(project.id, opening: .source($0)) },
                connect: demo ? nil : { sheets.openSources(project.id, opening: .connect($0)) }
            )
        }
        .padding(.top, thin ? 0 : 8)
    }

    private func metricAttachment(_ metric: Metric) -> AskAttachment? {
        guard let snapshot else { return nil }
        return .cardNumber(metric, label: metric.title(in: current), text: metric.text(snapshot[metric], currency: current.revenueCurrency), project: current, snapshot: snapshot)
    }

    private func metricSuggestions(_ metric: Metric) -> [String] {
        metricAttachment(metric).map { AskWays.number($0, in: current, snapshot: snapshot) } ?? AskWays.number
    }
}

/// One dark line at the top of a project's page offering one step, with its button and a way to close it for good.
private struct OfferRow: View {
    var title: String
    var action: String
    var run: () -> Void
    var close: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.stripText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: run) {
                Text(action)
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("offerAction")
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.metaIcon)
                    .foregroundStyle(Palette.stripMuted)
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("不再提示")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Palette.strip, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboardOffer")
    }
}

/// A number on the board: its name, the number and what it is set against.
struct NumberTile: View {
    var project: Project
    var metric: Metric
    var snapshot: ProjectSnapshot?
    var compact = false
    /// How much it went up in the latest refresh, shown as "+N" beside it.
    var rise: Double?
    /// Its ⋯ sits over the top right corner: the name leaves it room.
    var menu = false

    var body: some View {
        let reference = metric.reference(in: snapshot)
        let text = metric.text(snapshot?[metric], currency: project.revenueCurrency)
        VStack(alignment: .leading, spacing: 4) {
            Text(metric.title(in: project)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(1)
                .padding(.trailing, menu ? 28 : 0)
            HStack(spacing: 6) {
                Odometer(text: text, size: NumberSize.fit(text, base: compact ? 30 : 40))
                DeltaChip(text: rise.map { metric.delta($0, currency: project.revenueCurrency) }, visible: rise != nil, size: 13)
            }
            .frame(height: compact ? 32 : 42, alignment: .leading)
            Text(reference?.text ?? (compact ? metric.explanation(in: project) : " "))
                .font(.system(size: 12, weight: reference == nil ? .regular : .semibold))
                .foregroundStyle(reference?.tone.color ?? Palette.ink2)
                .lineLimit(compact ? 2 : 1)
                .minimumScaleFactor(0.85)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: compact ? 104 : 108, alignment: .topLeading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension AskAttachment {
    /// Everyone counted, by platform, as the project page's card shows it.
    static func platforms(of project: Project, _ platforms: [PlatformCount], readAt: Date) -> AskAttachment? {
        let style = PlatformStyle(project)
        let counts = Dictionary(platforms.map { (style.name($0.name), Double($0.count)) }, uniquingKeysWith: +)
        let values = counts.mapValues { JSONValue.number($0) }
        let bars = AskVisual(kind: .bars, points: platforms.map { AskVisual.Point(label: style.name($0.name), value: Double($0.count)) })
        return .screenChart(
            id: "platforms-\(AskContext.id(project))", title: String(localized: "平台占比"),
            about: "Everyone counted (total_users), by platform, as the project counts people (call counting for how).",
            values: .object(["byPlatform": .object(values)]), visual: bars, project: project.id, readAt: readAt
        )
    }
}

/// Everyone counted by platform, large: the bar and each platform's count and share. Tapping it opens the surfaces; its
/// ⋯ asks about it.
private struct PlatformCard: View {
    var project: Project
    var platforms: [PlatformCount]
    var style: PlatformStyle
    var readAt: Date
    var edit: (() -> Void)?

    var body: some View {
        Group {
            if let edit {
                Button(action: edit) { card }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("分端"))
                    .accessibilityIdentifier("platformCard")
            } else {
                card
            }
        }
        .overlay(alignment: .topTrailing) {
            AskItemButton(identifier: "platformMenu", item: { .platforms(of: project, platforms, readAt: readAt) }, suggestions: { [String(localized: "哪个平台涨得最快？"), String(localized: "这张图是怎么算的？")] })
                .padding(.top, 14)
                .padding(.trailing, 14)
        }
        .contextMenu {
            AskThisButton(title: "问问这张图", item: { .platforms(of: project, platforms, readAt: readAt) }, suggestions: { [String(localized: "哪个平台涨得最快？"), String(localized: "这张图是怎么算的？")] })
            if let edit { Button("分端", systemImage: "square.split.2x1", action: edit) }
        }
    }

    private var card: some View {
        let total = max(1, platforms.map(\.count).reduce(0, +))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("平台占比").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                Spacer()
                Text("累计").font(.system(size: 12)).foregroundStyle(Palette.ink2).padding(.trailing, 30)
            }
            SplitBar(platforms: platforms, style: style, height: 12, labels: false)
            HStack(alignment: .top, spacing: 16) {
                ForEach(platforms.prefix(4), id: \.name) { part in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle().fill(style.color(part.name)).frame(width: 9, height: 9)
                            Text(verbatim: style.name(part.name)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                        }
                        Text(Format.number(part.count)).font(Typeface.number(26)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.5)
                        Text(Format.percent(Double(part.count) / Double(total))).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                    }
                }
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// What a number on a project's page offers, from its ⋯ or held down: 问问这个数, having 问问 change how it is counted,
/// and its 口径.
struct NumberMenuItems: View {
    var project: Project
    var metric: Metric
    var counting: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let snapshot = model.snapshot(project.id)
        AskThisButton(title: "问问这个数", item: { item(snapshot) }, suggestions: {
            item(snapshot).map { AskWays.number($0, in: project, snapshot: snapshot) } ?? AskWays.number
        })
        if metric.followsCounting, project.posthog != nil, !model.settings.demoMode {
            AskThisButton(title: "让问问改口径", systemImage: "wand.and.stars", item: { item(snapshot) }, suggestions: { AskWays.counting })
        }
        Button("口径", systemImage: "function", action: counting)
    }

    private func item(_ snapshot: ProjectSnapshot?) -> AskAttachment? {
        guard let snapshot else { return nil }
        return .cardNumber(metric, label: metric.title(in: project), text: metric.text(snapshot[metric], currency: project.revenueCurrency), project: project, snapshot: snapshot)
    }
}

/// Bars stacked by platform (or any parts), with a readout of the day touched, the last one until then.
struct StackedChart: View {
    struct Bar: Hashable {
        /// A day as the chart labels it, and as 问问 reads it ("2026-12-01").
        struct Day: Hashable {
            var label: String
            var iso: String
        }

        var label: String
        var parts: [String: Int]
        var iso: String?
        var total: Int { parts.values.reduce(0, +) }

        init(label: String, parts: [String: Int]) {
            self.label = label
            self.parts = parts
        }

        init(day: Day, parts: [String: Int]) {
            label = day.label
            iso = day.iso
            self.parts = parts
        }
    }

    /// Where the chart is and what it counts, for its 问问这张图 (`AskAttachment.pageDays`).
    struct Ask {
        var id: String
        var projectId: UUID?
        /// What it counts, for the model.
        var about: String
        var readAt: Date
        /// 「按平台拆开看」 among the ways in: the chart is not split already into something else.
        var split = true
    }

    var title: String
    var note: String
    var bars: [Bar]
    /// Parts in stacking order, bottom first.
    var platforms: [String]
    var names: [String: String] = [:]
    var colors: [String: Color] = [:]
    var money = false
    var currency = "USD"
    /// Inside another card: no title, no box of its own.
    var embedded = false
    var ask: Ask?
    @State private var selected: String?

    private func name(_ key: String) -> String { names[key] ?? PlatformStyle.name(key) }
    private func color(_ key: String) -> Color { colors[key] ?? PlatformStyle.color(key) }

    /// Every part any bar has, the given order first.
    private var keys: [String] {
        let all = Set(bars.flatMap(\.parts.keys))
        return platforms.filter(all.contains) + all.subtracting(platforms).sorted()
    }

    var body: some View {
        let shown = bars.first { $0.label == selected } ?? bars.last
        let keys = keys
        VStack(alignment: .leading, spacing: 10) {
            if !embedded {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                        Text(note).font(.system(size: 12)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let ask {
                        Spacer(minLength: 0)
                        AskItemButton(identifier: "chartMenu-\(ask.id)", item: { attachment(ask) }, suggestions: {
                            AskWays.days(bars.map { Double($0.total) }, split: ask.split && keys.count > 1)
                        })
                    }
                }
            }
            if let shown {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(money ? Format.money(Double(shown.total), currency: currency) : Format.number(shown.total)).font(Typeface.number(30)).foregroundStyle(Palette.ink)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shown.label + (shown == bars.last && !embedded ? " · " + String(localized: "进行中") : "")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                        if keys.count > 1 {
                            // One line beside the big number: names and exact counts while they fit, then shortened
                            // counts, then the colored dots alone, which the bars below share.
                            ViewThatFits(in: .horizontal) {
                                legend(shown, compact: false, named: true)
                                legend(shown, compact: true, named: true)
                                legend(shown, compact: false, named: false)
                                legend(shown, compact: true, named: false).minimumScaleFactor(0.75)
                            }
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: keys.map { name($0) + " " + amount(shown.parts[$0] ?? 0, compact: false) }.joined(separator: ", ")))
                        }
                    }
                }
            }
            CategoryChart(labels: bars.map(\.label), selected: $selected) {
                ForEach(bars, id: \.label) { bar in
                    ForEach(keys, id: \.self) { key in
                        BarMark(x: .value("日", bar.label), y: .value("数", bar.parts[key] ?? 0))
                            .foregroundStyle(by: .value("部分", name(key)))
                            .opacity(selected == nil || selected == bar.label ? 1 : 0.45)
                    }
                }
            }
            .chartForegroundStyleScale(domain: keys.map(name), range: keys.map(color))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.line)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(verbatim: money ? Format.compactMoney(number, currency: currency) : Format.compact(Int(number.rounded())))
                        }
                    }
                }
            }
            .frame(height: 150)
            .accessibilityLabel(Text(title))
        }
        .padding(embedded ? 0 : 16)
        .background(embedded ? .clear : Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// The chart as 问问 reads it: each day's total and, stacked, each part's.
    private func attachment(_ ask: Ask) -> AskAttachment {
        let keys = keys
        return .pageDays(
            id: ask.id, title: title, about: ask.about, days: bars.map { $0.iso ?? $0.label },
            parts: keys.map { key in (name(key), bars.map { Double($0.parts[key] ?? 0) }) },
            money: money, extra: money ? ["currency": .string(currency)] : [:], project: ask.projectId, readAt: ask.readAt
        )
    }

    private func amount(_ value: Int, compact: Bool) -> String {
        money
            ? (compact ? Format.compactMoney(Double(value), currency: currency) : Format.money(Double(value), currency: currency))
            : (compact ? Format.compact(value) : Format.number(value))
    }

    private func legend(_ bar: Bar, compact: Bool, named: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(keys, id: \.self) { key in
                HStack(spacing: 4) {
                    Circle().fill(color(key)).frame(width: 7, height: 7)
                    Text(verbatim: (named ? name(key) + " " : "") + amount(bar.parts[key] ?? 0, compact: compact))
                }
            }
        }
    }
}
