import Charts
import SnuffleKit
import SwiftUI

/// One project's board, the phone version of its PostHog dashboard: how it counts (or the offer to count like its own
/// dashboard), the four people numbers (tap one for how it is counted), the charts brought over from its dashboard, the
/// platform split, a chart per number by platform, everything else it reads, and its sources with the missing ones a
/// tap away. Everything to change sits in one menu. Under the name, chips switch between this overview and the
/// project's PostHog dashboards, each read as it is (`DashboardBoard`).
struct ProjectDetailView: View {
    var project: Project
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.pageTab) private var pageTab
    /// The range picked; until then 30 days with Pro, 7 without.
    @State private var picked: Int?
    @State private var loading = false
    @State private var boardError: String?
    @State private var pinFailures: [Int: String] = [:]
    @State private var editing = false
    @State private var editingCard = false
    @State private var editingCounting = false
    @State private var editingSurfaces = false
    @State private var importing: Analytics.DashboardImportEntry?
    @State private var connecting: Platform?
    @State private var sheetMetric: Metric?
    @State private var offer = DashboardOffer.none
    /// 速览 or 图表 per dashboard, once switched; until then large dashboards open in 速览.
    @State private var skims: [Int: Bool] = [:]
    @State private var showingAll = false
    @State private var openedFrom = Analytics.DashboardEntry.chip

    /// The saved project, which the editors change after this page opened.
    private var current: Project { model.projects.first { $0.id == project.id } ?? project }
    private var snapshot: ProjectSnapshot? { model.snapshot(project.id) }
    /// What went up in the latest refresh, while its marks show.
    private var mark: SnapshotChange? { model.marksFading ? nil : model.marks[project.id] }
    private var board: ProjectBoard? { model.boards[project.id]?[days] }
    private var canSeeMonth: Bool { model.pro.isPro || model.settings.demoMode }
    private var days: Int { picked ?? (canSeeMonth ? 30 : 7) }
    /// One source or none: what is missing matters more than the charts, so the sources come right after the numbers.
    private var thin: Bool { current.platforms.count <= 1 }
    private var demo: Bool { model.settings.demoMode }
    /// Something was brought over from a PostHog dashboard: its counting or its charts.
    private var imported: Bool { current.metrics.dashboard != nil || !current.pins.isEmpty }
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
                } else {
                    overview
                }
            }
            .padding(16)
        }
        .clearsTabBar()
        .background(Palette.paper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !demo { menu }
        }
        // Every project, like the button, with this one first; the pull lets go once it has landed. On a dashboard, the
        // pull computes its charts afresh instead.
        .refreshable {
            if let openBoard {
                await model.dashboardRun(for: current, openBoard).reload(current, provider: model.provider)
            } else {
                await model.refreshAll(first: project.id, until: project.id)
            }
        }
        .onAppear { if let pageTab { model.openProjects[pageTab] = project.id } }
        .onDisappear { if let pageTab, model.openProjects[pageTab] == project.id { model.openProjects[pageTab] = nil } }
        .sheet(isPresented: $editing) { ProjectEditor(project: current) }
        .sheet(isPresented: $editingCard) { CardEditor(project: current) }
        .sheet(isPresented: $editingCounting) { CountingEditor(project: current) }
        .sheet(isPresented: $editingSurfaces) {
            SurfacesSheet(project: current, perSurface: current.card.perSurface) { surfaces, perSurface in
                model.applySurfaces(surfaces, perSurface: perSurface, to: current)
            }
        }
        .sheet(item: $importing) { entry in DashboardImportSheet(project: current, entry: entry) }
        .sheet(item: $connecting) { platform in ReconnectSheet(project: current, platform: platform) }
        .sheet(item: $sheetMetric) { metric in MetricSheet(project: current, metric: metric) }
        // Deleted from the editor: leave the page instead of showing an empty one.
        .onChange(of: model.workspace.projects.contains { $0.id == project.id }) { _, exists in
            if !exists { dismiss() }
        }
        // Read again when this project lands, not when the whole refresh ends.
        .task(id: BoardKey(days: days, refreshed: snapshot?.fetchedAt, counting: current.metrics)) { await loadBoard() }
        .task(id: PinsKey(refreshed: snapshot?.fetchedAt, pins: current.pins.map(\.id))) { await runPins() }
        .task(id: OfferKey(link: current.posthog, counting: current.metrics.dashboard, pins: current.pins.count, dismissed: model.dismissedDashboardOffers.contains(project.id))) {
            offer = demo ? .none : await model.dashboardOffer(for: current)
        }
        .task(id: current.posthog) {
            guard current.posthog != nil else { return }
            try? await model.listDashboards(current)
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
        if current.posthog != nil { counting }
        heroes
        if thin { sources }
        if let platforms = snapshot?.platforms, !platforms.isEmpty {
            PlatformCard(platforms: platforms, style: PlatformStyle(current), edit: current.metrics.surfaces == nil || demo ? nil : { editingSurfaces = true })
        }
        if current.posthog != nil, !current.pins.isEmpty { pins }
        if current.posthog != nil {
            rangePicker
            charts
        }
        others
        if !thin { sources }
    }

    private struct BoardKey: Equatable { var days: Int; var refreshed: Date?; var counting: MetricSettings }

    // MARK: Dashboards

    /// 概览, the starred dashboards (and one opened from the list of all), and every dashboard.
    private var boardChips: some View {
        let shelf = model.shelf(for: current) ?? []
        let chips = shelf + (openBoard.map { open in shelf.contains { $0.id == open.id } ? [] : [open] } ?? [])
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                BoardChip(title: String(localized: "概览"), selected: openBoard == nil) { model.openBoards[project.id] = nil }
                    .accessibilityIdentifier("boardChip-overview")
                ForEach(chips, id: \.id) { ref in
                    BoardChip(title: DashboardShelf.name(ref.name, in: current.name), selected: openBoard?.id == ref.id) { open(ref, from: .chip) }
                        .accessibilityIdentifier("boardChip-\(ref.id)")
                }
                BoardChip(
                    title: model.dashboardLists[project.id].map { String(localized: "全部 \($0.count)") } ?? String(localized: "全部"),
                    selected: false, all: true
                ) { showingAll = true }
                    .accessibilityIdentifier("boardChip-all")
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
        .padding(.horizontal, -16)
    }

    private func open(_ ref: DashboardRef, from entry: Analytics.DashboardEntry) {
        openedFrom = entry
        model.openBoards[project.id] = ref
    }

    private func skimBinding(_ run: DashboardRun) -> Binding<Bool> {
        Binding(
            get: { skims[run.ref.id] ?? (run.charts.count > DashboardBoard.skimFrom) },
            set: { skims[run.ref.id] = $0 }
        )
    }

    /// Reads the dashboard shown the first time it opens while the app is open; afterwards it shows what it has.
    private func loadOpenBoard() async {
        guard let openBoard else { return }
        let run = model.dashboardRun(for: current, openBoard)
        if run.detail == nil { await run.load(current, provider: model.provider) }
        guard run.detail != nil, !Task.isCancelled else { return }
        Analytics.dashboardOpened(openedFrom, charts: run.charts.count, skim: skims[openBoard.id] ?? (run.charts.count > DashboardBoard.skimFrom))
        openedFrom = .chip
    }
    private struct PinsKey: Equatable { var refreshed: Date?; var pins: [Int] }
    private struct OfferKey: Equatable { var link: PostHogLink?; var counting: DashboardRef?; var pins: Int; var dismissed: Bool }

    /// The one place to change the project: its card, its counting, its dashboard, its settings.
    private var menu: some View {
        Menu {
            Button("调整总览里的卡片", systemImage: "slider.horizontal.3") { editingCard = true }
                .accessibilityIdentifier("editCard")
            if current.posthog != nil {
                Button("数字怎么算", systemImage: "chart.bar.xaxis") { editingCounting = true }
                    .accessibilityIdentifier("editCounting")
                if current.metrics.surfaces != nil {
                    Button("分端", systemImage: "square.split.2x2") { editingSurfaces = true }
                        .accessibilityIdentifier("editSurfaces")
                }
                Button(imported ? "管理看板" : "从看板导入", systemImage: "square.grid.2x2") { importing = .menu }
                    .accessibilityIdentifier("menuImportDashboard")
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
        HStack(spacing: 12) {
            ProjectBadge(project: current, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(current.name).font(Typeface.title(24))
                Text(statusLine)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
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

    /// Under the name: the dashboard the numbers follow, or a one-line offer to import the project's dashboards.
    /// Snuffle's own counting needs no line; "数字怎么算" in the menu says it.
    @ViewBuilder
    private var counting: some View {
        if let dashboard = current.metrics.dashboard {
            Button { importing = .counting } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .bold))
                    Text(verbatim: dashboard.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.forward").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.ink2)
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.line))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(demo)
            .accessibilityLabel(Text("按看板「\(dashboard.name)」算"))
            .accessibilityIdentifier("countingChip")
        } else if !demo, offer == .dashboards {
            OfferRow(title: String(localized: "导入 PostHog 看板"), action: String(localized: "导入"), run: { importing = .offer }, close: {
                model.dismissDashboardOffer(for: current)
                Analytics.dashboardImportResolved(.offer, imported: false, charts: 0, followsCounting: false)
            })
        } else if !demo, offer == .needsAccess {
            OfferRow(title: String(localized: "重连 PostHog，导入看板"), action: String(localized: "重连"), run: { connecting = .posthog }, close: {
                model.dismissDashboardOffer(for: current)
            })
        }
    }

    /// The four people numbers, or for a project without PostHog whatever its card shows.
    private var heroMetrics: [Metric] {
        let people = MetricsInUse.board.filter { $0.isAvailable(in: current) }
        return people.isEmpty ? Array(current.card.visible(in: current).metrics.prefix(4)) : people
    }

    private var heroes: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(heroMetrics, id: \.self) { metric in
                Button { sheetMetric = metric } label: {
                    NumberTile(project: current, metric: metric, snapshot: snapshot, rise: mark?[metric])
                        .refreshLift(model.stage(project.id), cornerRadius: 20)
                }
                    .buttonStyle(.plain)
                    .accessibilityHint("看这个数怎么算")
                    .accessibilityIdentifier("tile-\(metric.id)")
            }
        }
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
        .padding(.top, current.pins.isEmpty ? 0 : 8)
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
            if board.days.contains(where: { !$0.total.isEmpty }) {
                StackedChart(
                    title: String(localized: "累计 · 按平台"),
                    note: String(localized: "每天结束时一共有多少，今天到现在为止"),
                    bars: board.days.map { StackedChart.Bar(label: Format.day($0.day, in: zone), parts: $0.total) },
                    platforms: board.platforms,
                    names: style.names,
                    colors: style.colors
                )
            }
            StackedChart(
                title: String(localized: "每日活跃 · 按平台"),
                note: Metric.activeToday.explanation(in: current),
                bars: board.days.map { StackedChart.Bar(label: Format.day($0.day, in: zone), parts: $0.active) },
                platforms: board.platforms,
                names: style.names,
                colors: style.colors
            )
            StackedChart(
                title: String(localized: "每日新增 · 按平台"),
                note: Metric.newUsers.explanation(in: current),
                bars: board.days.map { StackedChart.Bar(label: Format.day($0.day, in: zone), parts: $0.new) },
                platforms: board.platforms,
                names: style.names,
                colors: style.colors
            )
            if !board.weeks.isEmpty {
                StackedChart(
                    title: String(localized: "每周活跃 · 新 / 老"),
                    note: String(localized: "每周用过的里面，第一次来的和回来的；这周还没过完"),
                    bars: board.weeks.map { StackedChart.Bar(label: Format.day($0.start, in: zone), parts: ["new": $0.new, "returning": $0.returning]) },
                    platforms: ["returning", "new"],
                    names: ["new": String(localized: "新"), "returning": String(localized: "老")],
                    colors: ["new": Palette.ink, "returning": Color(light: 0x8A8A80, dark: 0x6E6E66)]
                )
            }
            if board.hasRevenue {
                StackedChart(
                    title: String(localized: "每日收入"),
                    note: Metric.revenue.explanation(in: current),
                    bars: board.days.map { StackedChart.Bar(label: Format.day($0.day, in: zone), parts: ["revenue": Int(($0.revenue ?? 0).rounded())]) },
                    platforms: ["revenue"],
                    names: ["revenue": Metric.revenue.title],
                    colors: ["revenue": Palette.up],
                    money: true
                )
            }
        } else if loading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 160)
        }
        if let boardError {
            ErrorText(text: boardError)
        }
    }

    private func loadBoard() async {
        guard current.posthog != nil || current.revenueCat != nil else { return }
        loading = true
        defer { loading = false }
        do {
            try await model.loadBoard(current, days: days)
            boardError = nil
        } catch {
            if !Task.isCancelled { boardError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    // MARK: Charts from the project's dashboards

    /// The charts brought over from its PostHog dashboards, right under the numbers: they are the person's own view.
    private var pins: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("来自你的看板").font(.system(size: 18, weight: .heavy)).foregroundStyle(Palette.ink)
                    Text(verbatim: ListFormatter.localizedString(byJoining: Array(Set(current.pins.map(\.dashboard.name))).sorted()))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                }
                Spacer()
                if !demo {
                    Button(String(localized: "管理")) { importing = .charts }
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("pickCharts")
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 4)
            ForEach(current.pins) { tile in
                InsightCard(project: current, tile: tile, shape: model.insightResults[tile.id]?.shape, failure: pinFailures[tile.id])
            }
        }
    }

    private func runPins() async {
        guard !current.pins.isEmpty else { return }
        let failures = await model.runPins(current)
        pinFailures = failures.mapValues { ($0 as? LocalizedError)?.errorDescription ?? $0.localizedDescription }
    }

    // MARK: Everything else

    /// Numbers the project reads besides the four above: revenue, orders, subscriptions, reviews.
    private var otherMetrics: [Metric] {
        let shown = Set(heroMetrics)
        let library = Metric.fixed.filter { !shown.contains($0) && $0.isAvailable(in: current) && snapshot?[$0] != nil && !$0.isScoped && $0 != .newWeek }
        let card = current.card.metrics.filter { !shown.contains($0) && $0.isAvailable(in: current) }
        var seen = Set<Metric>()
        return (card + library).filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private var others: some View {
        if !otherMetrics.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(String(localized: "其他"))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(otherMetrics, id: \.self) { metric in
                        NumberTile(project: current, metric: metric, snapshot: snapshot, compact: true)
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
                failed: Set(snapshot?.failures.map(\.platform) ?? []),
                open: { _ in sheets.openSources(project.id) },
                connect: demo ? nil : { connecting = $0 }
            )
        }
        .padding(.top, thin ? 0 : 8)
    }
}

extension Analytics.DashboardImportEntry: Identifiable {
    var id: String { rawValue }
}

/// A chip under the project's name: the overview, a dashboard, or every dashboard (dashed, with a grid).
private struct BoardChip: View {
    var title: String
    var selected: Bool
    var all = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if all { Image(systemName: "square.grid.2x2.fill").font(.system(size: 12, weight: .bold)) }
                Text(verbatim: title).lineLimit(1)
            }
            .font(.system(size: 15, weight: selected ? .bold : .semibold))
            .foregroundStyle(selected ? Palette.card : Palette.ink)
            .padding(.horizontal, 15)
            .frame(height: 40)
            .background(selected ? Palette.ink : all ? Color.clear : Palette.card, in: Capsule())
            .overlay {
                if all { Capsule().strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    .font(.system(size: 12, weight: .bold))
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

    var body: some View {
        let reference = metric.reference(in: snapshot)
        let text = metric.text(snapshot?[metric])
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(metric.title(in: project)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(1)
                Spacer(minLength: 4)
                if !compact {
                    Image(systemName: "info.circle").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                }
            }
            HStack(spacing: 6) {
                Odometer(text: text, size: NumberSize.fit(text, base: compact ? 30 : 40))
                DeltaChip(text: rise.map(metric.delta), visible: rise != nil, size: 13).fixedSize()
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

/// Everyone counted by platform, large: the bar and each platform's count and share. Tapping it opens the surfaces.
private struct PlatformCard: View {
    var platforms: [PlatformCount]
    var style: PlatformStyle
    var edit: (() -> Void)?

    var body: some View {
        if let edit {
            Button(action: edit) { card(chevron: true) }
                .buttonStyle(.plain)
                .accessibilityHint(Text("分端"))
                .accessibilityIdentifier("platformCard")
        } else {
            card(chevron: false)
        }
    }

    private func card(chevron: Bool) -> some View {
        let total = max(1, platforms.map(\.count).reduce(0, +))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("平台占比").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                Spacer()
                Text("累计").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                if chevron { Image(systemName: "chevron.forward").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2) }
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

/// Bars stacked by platform (or any parts), with a readout of the day touched, the last one until then.
struct StackedChart: View {
    struct Bar: Hashable {
        var label: String
        var parts: [String: Int]
        var total: Int { parts.values.reduce(0, +) }
    }

    var title: String
    var note: String
    var bars: [Bar]
    /// Parts in stacking order, bottom first.
    var platforms: [String]
    var names: [String: String] = [:]
    var colors: [String: Color] = [:]
    var money = false
    /// Inside another card: no title, no box of its own.
    var embedded = false
    @State private var selected: String?
    @State private var plotWidth: CGFloat = 300

    private func name(_ key: String) -> String { names[key] ?? PlatformStyle.name(key) }
    private func color(_ key: String) -> Color { colors[key] ?? PlatformStyle.color(key) }

    /// Every part any bar has, the given order first.
    private var keys: [String] {
        let all = Set(bars.flatMap(\.parts.keys))
        return platforms.filter(all.contains) + all.subtracting(platforms).sorted()
    }

    var body: some View {
        let shown = bars.first { $0.label == selected } ?? bars.last
        let placed = Self.axisLabels(bars.map(\.label), plotWidth: plotWidth, labelWidth: labelWidth)
        VStack(alignment: .leading, spacing: 10) {
            if !embedded {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                    Text(note).font(.system(size: 12)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let shown {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(money ? Format.money(Double(shown.total)) : Format.number(shown.total)).font(Typeface.number(30)).foregroundStyle(Palette.ink)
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
            Chart {
                ForEach(bars, id: \.label) { bar in
                    ForEach(keys, id: \.self) { key in
                        BarMark(x: .value("日", bar.label), y: .value("数", bar.parts[key] ?? 0))
                            .foregroundStyle(by: .value("部分", name(key)))
                            .opacity(selected == nil || selected == bar.label ? 1 : 0.45)
                    }
                }
            }
            .chartForegroundStyleScale(domain: keys.map(name), range: keys.map(color))
            .chartLegend(.hidden)
            .chartXSelection(value: $selected)
            .chartXAxis {
                // Charts on iOS 27 labels every category whatever `values` asks for, so the choice is made per mark.
                AxisMarks(values: bars.map(\.label)) { value in
                    if let label = value.as(String.self), let anchor = placed[label] {
                        AxisValueLabel(anchor: anchor)
                    }
                }
            }
            .chartPlotStyle { plot in
                plot.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { plotWidth = $0 }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.line)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(verbatim: money ? Format.compactMoney(number) : Format.compact(Int(number.rounded())))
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

    private func amount(_ value: Int, compact: Bool) -> String {
        money
            ? (compact ? Format.compactMoney(Double(value)) : Format.money(Double(value)))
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

    /// The longest label's width in the axis font.
    private var labelWidth: CGFloat {
        let longest = bars.max { $0.label.count < $1.label.count }?.label ?? ""
        return ceil((longest as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption2)]).width)
    }

    /// The labels under the axis and where each sits on its bar; bars left out get none. Every bar is labeled while
    /// each has room; otherwise every few bars, counted back from the latest, so labels stay well apart however dense
    /// the bars are. A label that would run past the plot's edge is aligned to that edge.
    static func axisLabels(_ labels: [String], plotWidth: CGFloat, labelWidth: CGFloat) -> [String: UnitPoint] {
        guard !labels.isEmpty, plotWidth > 0 else { return [:] }
        let slot = plotWidth / CGFloat(labels.count)
        // Room for two labels pushed toward each other by the edges, and a gap.
        let spacing = slot >= labelWidth + 12 ? slot : max(64, labelWidth * 2 + 12)
        let step = max(1, Int((spacing / slot).rounded(.up)))
        var placed: [String: UnitPoint] = [:]
        for index in stride(from: labels.count - 1, through: 0, by: -step) {
            let center = (CGFloat(index) + 0.5) * slot
            placed[labels[index]] = center < labelWidth / 2 ? .topLeading : center > plotWidth - labelWidth / 2 ? .topTrailing : .top
        }
        return placed
    }
}
