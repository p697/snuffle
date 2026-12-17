import SnuffleKit
import SwiftUI

/// What the library hands back: a number, the person's name for it on the card, and the dashboard chart it comes from.
struct LibraryPick {
    var metric: Metric
    var name: String?
    var chart: InsightTile?
}

/// One row of the library: the number's name and what it is now, marked when it is already on the card.
private struct LibraryRow: View {
    var title: String
    var value: String?
    var loading = false
    var onCard = false
    var selected = false
    var enabled = true
    var action: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Circle()
                    .fill(onCard ? Palette.ink : .clear)
                    .strokeBorder(onCard ? .clear : Palette.faint, lineWidth: 1.5)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(.system(size: 16, weight: selected ? .bold : .semibold))
                    .foregroundStyle(enabled ? Palette.ink : Palette.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if loading {
                    ProgressView().controlSize(.small)
                } else if let value {
                    Text(verbatim: value)
                        .font(Typeface.number(24))
                        .foregroundStyle(enabled ? Palette.ink : Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 54)
            .background(selected ? accent.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, -10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityElement(children: .combine)
        .accessibilityValue(onCard ? Text("已在卡片上") : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "这个项目还没连 RevenueCat": numbers a source would add, and the way to connect it.
private struct MissingSourceRow: View {
    var titles: String
    var platform: ConnectorID
    /// Why it cannot be read yet, when the source is connected but not the way this number needs.
    var reason: String?
    var connect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: titles).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink2)
                Text(verbatim: reason ?? String(localized: "这个项目还没连 \(platform.displayName)")).font(.system(size: 12)).foregroundStyle(Palette.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("去连接", action: connect)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 1.5))
                .buttonStyle(.plain)
        }
        .frame(minHeight: 68)
    }
}

/// "加一个数": the library for one place on a project's card, in four kinds (users, revenue, stores, dashboards). The
/// users' numbers can be counted on one surface instead. Every row shows this project's number now; the chosen one
/// is named at the bottom and goes on the card from there.
struct CardMetricPicker: View {
    @Binding var project: Project
    /// Shared with the card editor, so the card shows what the library read.
    @Binding var measured: MeasuredNumbers
    var slot: CardSlot
    var layout: CardLayout
    var pick: (LibraryPick) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .shelf(.users)
    /// The surface the users' numbers are counted on; nil for the users.
    @State private var scope: String?
    @State private var chosen: Choice?
    @State private var name = ""
    @State private var loading: Set<Metric> = []
    @State private var connecting: ConnectorID?
    @State private var dashboards: [DashboardSummary]?
    @State private var boardError: String?
    @State private var board: DashboardRef?

    /// A shelf of numbers (`NumberSpec.Shelf`), or the project's PostHog dashboards.
    enum Tab: Hashable { case shelf(NumberSpec.Shelf), board }

    /// The row picked, waiting for its name.
    enum Choice: Equatable {
        case metric(Metric)
        case chart(InsightTile, ChartChoice, suggested: String)
    }

    private enum Route: Hashable { case events }

    private var current: Metric? { layout[slot] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top) {
                        PageTitle(title: current == nil ? String(localized: "加一个数") : String(localized: "换成哪个数"), subtitle: project.name)
                        RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    }
                    ChoiceBar<Tab>(options: tabs, selection: $tab)
                        .accessibilityIdentifier("libraryTabs")
                    switch tab {
                    case .shelf(.users): usersTab
                    case .shelf(.revenue): revenueTab
                    case .shelf(.store): storeTab
                    case .shelf(let shelf): CardGroup { connectorRows(shelf) }
                    case .board: boardTab
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .sheetPage()
            .safeAreaInset(edge: .bottom) {
                if let chosen { nameBar(chosen) }
            }
            .navigationDestination(for: Route.self) { _ in
                EventPicker(project: project, purpose: .metric) { metric in
                    choose(.metric(metric))
                    Task { [project] in
                        if let values = try? await model.provider.measure(project, metrics: [metric], previous: model.snapshot(project.id)) {
                            measured.add(values, countedAs: project.metrics)
                        }
                    }
                }
            }
        }
        .task(id: LibraryKey(counting: project.metrics.inEffect, scope: scope, sources: sources)) { await measure() }
        .task(id: tab) { if tab == .board { await listDashboards() } }
        // A pick belongs to the tab it was made on.
        .onChange(of: tab) {
            chosen = nil
            name = ""
        }
        .sheet(item: $connecting) { platform in ConnectSourceSheet(platform: platform, project: $project) }
    }

    private var tabs: [(value: Tab, label: LocalizedStringKey)] {
        var tabs: [(value: Tab, label: LocalizedStringKey)] = [(.shelf(.users), "用户"), (.shelf(.revenue), "收入"), (.shelf(.store), "商店")]
        // A shelf of its own once some connector reads numbers for it.
        let shelves = Set(Connectors.numbers.filter { $0.owner == .product }.map(\.shelf))
        if shelves.contains(.code) { tabs.append((.shelf(.code), "代码")) }
        if shelves.contains(.work) { tabs.append((.shelf(.work), "任务")) }
        if project.posthog != nil { tabs.append((.board, "看板")) }
        return tabs
    }

    /// Which sources the project has: connecting one from here reads its numbers.
    private var sources: [Bool] {
        [project.posthog != nil, project.revenueCat != nil, project.stripe != nil, project.appStore != nil, project.googlePlay != nil]
    }

    // MARK: Tabs

    @ViewBuilder
    private var usersTab: some View {
        if project.posthog == nil {
            CardGroup {
                MissingSourceRow(titles: String(localized: "新增用户 · 活跃 · 在线 · 事件"), platform: .posthog) { connecting = .posthog }
            }
        } else {
            let surfaces = scopes
            if !surfaces.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        scopeChip(String(localized: "用户"), id: nil)
                        ForEach(surfaces) { scopeChip($0.title, id: $0.id) }
                    }
                }
                .scrollIndicators(.hidden)
            }
            CardGroup {
                if let scope {
                    ForEach(SurfaceNumber.allCases.map { Metric.surface(scope, $0) }.filter { $0.isAvailable(in: project) }, id: \.self) { metric in
                        row(metric)
                    }
                } else {
                    ForEach(peopleMetrics, id: \.self) { row($0) }
                    NavigationLink(value: Route.events) {
                        HStack(spacing: 12) {
                            Image(systemName: "plus").font(.metaIcon).foregroundStyle(Palette.ink2).frame(width: 10)
                            Text("某个事件今天几次").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                        }
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("anyEvent")
                }
            }
        }
    }

    /// The surfaces some people number can be counted on alone.
    private var scopes: [ProjectSurface] {
        let ids = Set(SurfaceNumber.allCases.flatMap { project.scopes($0.metric).map(\.id) })
        return (project.metrics.surfaces ?? []).shown.filter { ids.contains($0.id) }
    }

    /// The project-wide people numbers, then the events already on the card, so a slot's own event shows.
    private var peopleMetrics: [Metric] {
        let events = layout.metrics.filter { if case .event = $0 { true } else { false } }
        return [.totalUsers, .newUsers, .activeToday, .activeWeek, .newWeek, .activeMonth, .online, .pageviews] + events
    }

    private var revenueTab: some View {
        CardGroup {
            if project.posthog == nil && project.revenueCat == nil && project.stripe == nil {
                MissingSourceRow(titles: String(localized: "收入 · MRR · 订阅"), platform: .revenueCat) { connecting = .revenueCat }
            } else {
                ForEach([Metric.revenue, .revenueWeek, .revenueMonth, .revenueYear, .revenueTotal] + (Metric.orders.isAvailable(in: project) ? [.orders] : []), id: \.self) { row($0) }
                if project.revenueCat == nil {
                    MissingSourceRow(titles: [Metric.mrr, .activeSubscriptions, .activeTrials, .revenueLast28Days].map(\.title).joined(separator: " · "), platform: .revenueCat) { connecting = .revenueCat }
                } else {
                    ForEach([Metric.mrr, .activeSubscriptions, .activeTrials, .revenueLast28Days], id: \.self) { row($0) }
                }
            }
            connectorRows(.revenue)
        }
    }

    private var storeTab: some View {
        CardGroup {
            if project.answersReviews {
                row(.reviewsToAnswer)
            } else {
                MissingSourceRow(
                    titles: Metric.reviewsToAnswer.title,
                    platform: .appStore,
                    reason: project.appStore == nil ? nil : String(localized: "App Store 导入密钥后才知道哪些没回复")
                ) { connecting = .appStore }
            }
            connectorRows(.store)
        }
    }

    /// The numbers connectors read for `shelf`, each connector's together: its rows when the project links it, else
    /// what connecting it would add.
    @ViewBuilder
    private func connectorRows(_ shelf: NumberSpec.Shelf) -> some View {
        ForEach(Connectors.readers.map(\.id), id: \.self) { id in
            let specs = Connectors.numbers.filter { $0.connector == id && $0.shelf == shelf && $0.owner == .product }
            if specs.isEmpty {
                EmptyView()
            } else if project.link(id) != nil {
                ForEach(specs.map { Metric.reading($0.id) }, id: \.self) { row($0) }
            } else {
                MissingSourceRow(titles: specs.map(\.title).joined(separator: " · "), platform: id) { connecting = id }
            }
        }
    }

    @ViewBuilder
    private var boardTab: some View {
        if let dashboards {
            let refs = boardRefs(dashboards)
            if refs.isEmpty {
                Text("这个 PostHog 项目里还没有看板。").font(.system(size: 14)).foregroundStyle(Palette.ink2).padding(.horizontal, 6)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(refs, id: \.id) { ref in
                            chip(DashboardShelf.name(ref.name, in: project.name), chosen: ref.id == board?.id) { board = ref }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                if let board {
                    BoardNumbers(project: project, run: model.dashboardRun(for: project, board), chosen: chosen) { choose($0) }
                        .id(board.id)
                }
            }
        } else if let boardError {
            Text(verbatim: boardError).font(.system(size: 14)).foregroundStyle(Palette.ink2).padding(.horizontal, 6)
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    /// The dashboards the project's page offers, else every one.
    private func boardRefs(_ list: [DashboardSummary]) -> [DashboardRef] {
        let shelf = model.shelf(for: project) ?? []
        return shelf.isEmpty ? list.map(\.ref) : shelf
    }

    private func listDashboards() async {
        guard dashboards == nil else { return }
        do {
            let list = try await model.listDashboards(project)
            dashboards = list
            if board == nil { board = boardRefs(list).first }
        } catch {
            boardError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: Rows

    private func row(_ metric: Metric) -> some View {
        let available = metric.isAvailable(in: project)
        // A number already elsewhere on the card trades places with this one; an empty place takes it only when it can
        // move there (the only big number cannot).
        let onCard = layout.metrics.contains(metric)
        let movable = !onCard || layout.placing(metric, at: slot) != layout
        return LibraryRow(
            title: layout.names[metric.id] ?? metric.standardTitle(in: project),
            value: available ? metric.text(value(metric), currency: project.revenueCurrency) : nil,
            loading: loading.contains(metric),
            onCard: onCard,
            selected: chosen == .metric(metric),
            enabled: available && movable && metric != current
        ) { choose(.metric(metric)) }
        .accessibilityIdentifier("metric-\(metric.id)")
    }

    private func scopeChip(_ title: String, id: String?) -> some View {
        chip(title, chosen: scope == id) {
            scope = id
            chosen = nil
        }
        .accessibilityIdentifier("scope-\(id ?? "users")")
    }

    private func chip(_ title: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 14, weight: chosen ? .bold : .semibold))
                .foregroundStyle(chosen ? Palette.paper : Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(chosen ? Palette.ink : Palette.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    // MARK: Naming

    private func standardName(_ choice: Choice) -> String {
        switch choice {
        case .metric(let metric): layout.names[metric.id] ?? metric.standardTitle(in: project)
        case .chart(_, _, let suggested): suggested
        }
    }

    /// "放到卡片上叫": the chosen number's name on the card, and putting it there.
    private func nameBar(_ choice: Choice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("放到卡片上叫").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2)
            HStack(spacing: 10) {
                TextField(text: $name, prompt: Text(verbatim: standardName(choice))) { Text("名字") }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .submitLabel(.done)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityIdentifier("libraryName")
                Button(current == nil ? "加上" : "换上") { commit(choice) }
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 48)
                    .background(Palette.ink, in: Capsule())
                    .accessibilityIdentifier("placeNumber")
            }
        }
        .padding(16)
        .background { Palette.paper.shadow(color: Palette.shadow.opacity(0.12), radius: 12, y: -4).ignoresSafeArea() }
    }

    private func choose(_ choice: Choice) {
        withAnimation(.snappy) { chosen = choice }
        name = ""
    }

    private func commit(_ choice: Choice) {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch choice {
        case .metric(let metric):
            pick(LibraryPick(metric: metric, name: typed.isEmpty ? nil : typed))
        case .chart(let tile, let item, let suggested):
            let dashboard = DashboardShelf.name(tile.dashboard.name, in: project.name)
            let number = ChartNumber(tile: tile.id, pick: item.pick, name: typed.isEmpty ? suggested : typed, format: item.format, source: "\(dashboard) › \(tile.name)")
            measured.add([.chart(number): item.reading.value], countedAs: project.metrics)
            pick(LibraryPick(metric: .chart(number), chart: tile))
        }
        dismiss()
    }

    // MARK: Values

    private func value(_ metric: Metric) -> Double? {
        measured.values(countedAs: project.metrics)[metric] ?? cached[metric]
    }

    /// The cache's numbers that mean the same under the counting being chosen.
    private var cached: [Metric: Double] {
        model.snapshot(project.id)?.values(countedAs: project.metrics) ?? [:]
    }

    private struct LibraryKey: Hashable {
        var counting: MetricSettings
        var scope: String?
        var sources: [Bool]
    }

    /// Reads what neither the cache nor an earlier read has: hourly numbers nobody showed yet, the chosen surface's
    /// numbers, and every number that follows counting once it changed.
    private func measure() async {
        let events = layout.metrics.filter { if case .event = $0 { true } else { false } }
        let rows: [Metric] = scope.map { id in SurfaceNumber.allCases.map { Metric.surface(id, $0) } } ?? (Metric.library + events)
        let settings = project.metrics
        let known = cached.merging(measured.values(countedAs: settings)) { $1 }
        let missing = Set(rows.filter { $0.isAvailable(in: project) && known[$0] == nil })
        guard !missing.isEmpty else { return }
        loading = missing
        let values = try? await model.provider.measure(project, metrics: missing, previous: model.snapshot(project.id))
        // Counting changed meanwhile: a newer read is on its way, and these numbers are for settings left behind.
        guard !Task.isCancelled else { return }
        loading = []
        if let values { measured.add(values, countedAs: settings) }
    }
}

/// A dashboard's single numbers, read as its charts come into view, each with what it shows now.
private struct BoardNumbers: View {
    var project: Project
    var run: DashboardRun
    var chosen: CardMetricPicker.Choice?
    var choose: (CardMetricPicker.Choice) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent

    var body: some View {
        let tiles = run.tiles.filter(shows)
        LazyVStack(alignment: .leading, spacing: 0) {
            if run.detail == nil {
                if let error = run.loadError {
                    Text(verbatim: error).font(.system(size: 14)).foregroundStyle(Palette.ink2).frame(minHeight: 54)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 54)
                }
            } else if tiles.isEmpty {
                Text("这个看板里没有单个的数").font(.system(size: 14)).foregroundStyle(Palette.ink2).frame(minHeight: 54)
            }
            // One lazy row per chart, however many numbers it gives, so a row that grows or goes keeps its place.
            ForEach(tiles) { tile in
                VStack(spacing: 0) { tileRows(tile) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task { if run.detail == nil { await run.load(project, provider: model.provider) } }
    }

    /// A chart still being read, or one read that gives a number; one that gives none or failed takes no room.
    private func shows(_ tile: InsightTile) -> Bool {
        guard tile.canDraw else { return false }
        if let shape = run.shapes[tile.id] { return !shape.choices(zone: project.zone, people: tile.countsPeople).isEmpty }
        if case .failed = run.state(of: tile) { return false }
        return true
    }

    @ViewBuilder
    private func tileRows(_ tile: InsightTile) -> some View {
        let name = run.name(of: tile)
        if let shape = run.shapes[tile.id] {
            let choices = shape.choices(zone: project.zone, people: tile.countsPeople)
            ForEach(choices, id: \.pick) { item in
                let title = choices.count > 1 ? "\(name) · \(item.label)" : name
                let selected = chosen == .chart(tile, item, suggested: title)
                Button { choose(.chart(tile, item, suggested: title)) } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: title)
                            .font(.system(size: 15, weight: selected ? .bold : .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: item.format.text(item.reading.value))
                            .font(Typeface.number(22))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 54)
                    .background(selected ? accent.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, -10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        } else {
            HStack(spacing: 12) {
                Text(verbatim: name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ProgressView().controlSize(.small)
            }
            .frame(minHeight: 54)
            .task { await run.need(tile, project: project, provider: model.provider) }
        }
    }
}

/// Numbers the library read for a project being edited, with the counting they were read under, so a number read
/// before the counting changed is never shown for the new one.
struct MeasuredNumbers {
    private var countedAs: MetricSettings?
    private var values: [Metric: Double] = [:]

    func values(countedAs settings: MetricSettings) -> [Metric: Double] {
        countedAs == settings.inEffect ? values : values.filter { !$0.key.followsCounting }
    }

    mutating func add(_ read: [Metric: Double], countedAs settings: MetricSettings) {
        values = values(countedAs: settings).merging(read) { $1 }
        countedAs = settings.inEffect
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
