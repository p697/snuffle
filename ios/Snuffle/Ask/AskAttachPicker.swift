import SnuffleKit
import SwiftUI

// MARK: The picker

/// What can go with the next question, behind the input's @ and +: the charts this conversation's answers drew, and
/// for the project picked at the top its card's numbers, its dashboards' charts and Snuffle's own charts of it, each
/// drawn small as it is. Several can be picked, up to `AskAttachment.limit`, in the order they go with the question;
/// search finds them across every project. Held down, a chart opens large.
struct AskAttachPicker: View {
    /// The projects the question can read.
    var projects: [Project]
    var conversation: AskConversation?
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [AskAttachment] = []
    @State private var projectId: UUID?
    @State private var searching = false
    @State private var query = ""
    @State private var refused = 0
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if !searching, projects.count > 1 { projectChips }
            ScrollView {
                Group {
                    if searching {
                        AskAttachSearch(projects: projects, answerCharts: answerCharts, query: query, picking: picking)
                    } else if let project {
                        AskAttachProject(project: project, answerCharts: answerCharts, picking: picking)
                            .id(project.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Palette.paper)
        .safeAreaInset(edge: .bottom, spacing: 0) { tray }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.paper)
        .sensoryFeedback(.warning, trigger: refused)
        .onAppear {
            picked = ask.attached
            projectId = projectId ?? conversation?.projectId.flatMap { id in projects.first { $0.id == id }?.id } ?? projects.first?.id
        }
    }

    private var project: Project? { projects.first { $0.id == projectId } ?? projects.first }

    private var picking: AskPicking {
        AskPicking(order: { id in picked.firstIndex { $0.id == id }.map { $0 + 1 } }, toggle: toggle)
    }

    private func toggle(_ item: AskAttachment) {
        if let index = picked.firstIndex(where: { $0.id == item.id }) {
            picked.remove(at: index)
        } else if picked.count < AskAttachment.limit {
            picked.append(item)
        } else {
            refused += 1
        }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 10) {
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.metaIcon).foregroundStyle(Palette.ink)
                    TextField("搜索图表和数字", text: $query)
                        .font(.system(size: 16))
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .accessibilityIdentifier("askAttachSearchField")
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Palette.card, in: Capsule())
                .overlay { Capsule().strokeBorder(Palette.ink, lineWidth: 2) }
                Button("取消") {
                    query = ""
                    searching = false
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(height: 44)
            } else {
                RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    .accessibilityIdentifier("askAttachClose")
                Spacer()
                Text("附上")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("askAttachTitle")
                Spacer()
                RoundIconButton(systemName: "magnifyingglass", label: String(localized: "搜索")) {
                    searching = true
                    searchFocused = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var projectChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(projects) { item in
                    let selected = item.id == project?.id
                    Button { projectId = item.id } label: {
                        HStack(spacing: 7) {
                            ProjectBadge(project: item, size: 22)
                            Text(verbatim: item.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(selected ? Palette.paper : Palette.ink)
                        .padding(.leading, 8)
                        .padding(.trailing, 14)
                        .frame(height: 38)
                        .background(selected ? Palette.ink : Palette.card, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("askAttachProject-\(item.name)")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 12)
    }

    // MARK: What goes

    private var tray: some View {
        HStack(spacing: 6) {
            ForEach(picked) { item in
                Button { toggle(item) } label: {
                    Group {
                        if item.kind == .cardNumber, let value = item.number?.text {
                            Text(verbatim: value).font(Typeface.number(15)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.5)
                        } else {
                            AskThumbMark(attachment: item, thumb: item.thumb(in: model))
                        }
                    }
                    .padding(4)
                    .frame(width: 40, height: 40)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("移除 \(item.title)"))
            }
            if !picked.isEmpty {
                Text(verbatim: "\(Format.number(picked.count)) / \(Format.number(AskAttachment.limit))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.mute)
                    .padding(.leading, 4)
            }
            Spacer(minLength: 8)
            Button {
                ask.setAttached(picked, from: .picker)
                dismiss()
            } label: {
                Group {
                    if picked.isEmpty { Text("附上") } else { Text("附上 \(picked.count) 个") }
                }
                .padding(.horizontal, 12)
            }
            .buttonStyle(WideButtonStyle())
            .fixedSize()
            .disabled(picked.isEmpty && ask.attached.isEmpty)
            .accessibilityIdentifier("askAttachDone")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .animation(.snappy(duration: 0.22), value: picked)
        .background {
            Palette.paper.ignoresSafeArea()
                .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
        }
    }

    /// The charts drawn under this conversation's answers, newest first.
    private var answerCharts: [AskAttachment] {
        (conversation?.turns ?? []).reversed().flatMap { turn -> [AskAttachment] in
            let shown = turn.answer?.charts ?? []
            return shown.compactMap { id in
                guard let step = turn.steps.first(where: { $0.id == id }), let visual = step.visual, let project = step.projectId else { return nil }
                return .answerChart(step: step.id, title: step.title, visual: visual, query: step.query, project: project, at: turn.askedAt)
            }
        }
    }
}

/// How a tile asks whether it is picked, and picks or drops it.
struct AskPicking {
    var order: (String) -> Int?
    var toggle: (AskAttachment) -> Void
}

// MARK: One project

/// A project's page in the picker: this conversation's charts, its card's numbers, then one tab per dashboard and one
/// for Snuffle's own charts of it.
private struct AskAttachProject: View {
    var project: Project
    var answerCharts: [AskAttachment]
    var picking: AskPicking
    @Environment(AppModel.self) private var model
    @State private var listed: [DashboardRef]?
    @State private var tab: Tab?

    enum Tab: Hashable {
        case board(DashboardRef)
        case snuffle
    }

    var body: some View {
        let numbers = AskAttachment.cardNumbers(project, model: model)
        let tabs = tabs
        VStack(alignment: .leading, spacing: 10) {
            if !answerCharts.isEmpty {
                AskPickHeading(title: String(localized: "这次对话"))
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(answerCharts) { item in
                            AskPickItem(item: item, picking: picking).frame(width: 160)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -16)
                .padding(.bottom, 10)
            }
            if !numbers.isEmpty {
                AskPickHeading(title: String(localized: "卡片上的数"))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(numbers) { item in AskPickItem(item: item, picking: picking) }
                }
                .padding(.bottom, 10)
            }
            if !tabs.isEmpty {
                let shown = tab.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs[0]
                tabBar(tabs, shown: shown)
                switch shown {
                case .board(let ref): AskPickBoard(project: project, ref: ref, picking: picking).id(ref.id)
                case .snuffle: AskPickPages(project: project, picking: picking)
                }
            }
        }
        .task {
            // The shelf needs the list until any dashboard was starred.
            guard project.posthog != nil, model.shelf(for: project) == nil else { return }
            listed = (try? await model.listDashboards(project))?.map(\.ref) ?? []
        }
    }

    private var tabs: [Tab] {
        let boards = project.posthog == nil ? [] : (model.shelf(for: project) ?? listed ?? [])
        return boards.map(Tab.board) + (model.isLocked(project) ? [] : [.snuffle])
    }

    /// A dashboard's name without the project's name it starts with: "Isaac Codex · Launch" is "Launch" here.
    static func shortName(_ name: String, project: String) -> String {
        guard name.count > project.count, name.lowercased().hasPrefix(project.lowercased()) else { return name }
        let rest = name.dropFirst(project.count).trimmingCharacters(in: CharacterSet(charactersIn: " ·•:：|｜-–—/>›»_,，"))
        return rest.isEmpty ? name : rest
    }

    private func tabBar(_ tabs: [Tab], shown: Tab) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(tabs, id: \.self) { item in
                    let selected = item == shown
                    Button { tab = item } label: {
                        Group {
                            switch item {
                            case .board(let ref): Text(verbatim: Self.shortName(ref.name, project: project.name))
                            case .snuffle: Text(verbatim: "Snuffle")
                            }
                        }
                        .font(.system(size: 14, weight: selected ? .bold : .semibold))
                        .foregroundStyle(selected ? Palette.ink : Palette.mute)
                        .lineLimit(1)
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { if selected { Rectangle().fill(Palette.ink).frame(height: 2) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(item == .snuffle ? "askAttachTab-snuffle" : "askAttachTab")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
        .padding(.top, 4)
        .padding(.bottom, 4)
    }
}

private struct AskPickHeading: View {
    var title: String

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Palette.ink2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A dashboard's charts in the dashboard's order, single numbers three to a row and the rest two: each drawn from what
/// PostHog last computed for it, and run once it comes into view when that is missing or stale, as on the project
/// page.
private struct AskPickBoard: View {
    var project: Project
    var ref: DashboardRef
    var picking: AskPicking
    @Environment(AppModel.self) private var model

    private enum Row: Identifiable {
        case numbers([InsightTile])
        case charts([InsightTile])

        var id: Int {
            switch self {
            case .numbers(let tiles), .charts(let tiles): tiles[0].id
            }
        }
    }

    var body: some View {
        let run = model.dashboardRun(for: project, ref)
        LazyVStack(alignment: .leading, spacing: 10) {
            if run.detail == nil {
                if let error = run.loadError { ErrorText(text: error) } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
            } else if run.chartCount == 0 {
                Text("这个看板还没有图").font(.system(size: 15)).foregroundStyle(Palette.ink2).frame(maxWidth: .infinity, minHeight: 120)
            }
            ForEach(rows(run)) { row in
                switch row {
                case .numbers(let tiles):
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(tiles) { tile in AskPickTileItem(project: project, run: run, tile: tile, compact: true, picking: picking) }
                    }
                case .charts(let tiles):
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(tiles) { tile in AskPickTileItem(project: project, run: run, tile: tile, compact: false, picking: picking) }
                        if tiles.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                    }
                }
            }
        }
        .padding(.top, 6)
        .task {
            guard run.detail == nil else { return }
            await run.load(project, provider: model.provider)
        }
    }

    private func rows(_ run: DashboardRun) -> [Row] {
        var rows: [Row] = []
        var numbers: [InsightTile] = []
        var charts: [InsightTile] = []
        func flushCharts() {
            for start in stride(from: 0, to: charts.count, by: 2) { rows.append(.charts(Array(charts[start..<min(start + 2, charts.count)]))) }
            charts = []
        }
        // Runs of single numbers fill rows of three; what does not fill one goes two to a row with the charts, so no
        // tile is left alone in a row.
        func endNumbers() {
            let whole = numbers.count / 3 * 3
            if whole > 0 {
                flushCharts()
                for start in stride(from: 0, to: whole, by: 3) { rows.append(.numbers(Array(numbers[start..<start + 3]))) }
            }
            charts += numbers[whole...]
            numbers = []
        }
        for tile in run.tiles where tile.kind != .text {
            if tile.display == "BoldNumber", tile.canDraw {
                numbers.append(tile)
            } else {
                endNumbers()
                charts.append(tile)
            }
        }
        endNumbers()
        flushCharts()
        return rows
    }
}

/// A dashboard chart as a tile: picked as it was last drawn, opened large when held.
private struct AskPickTileItem: View {
    var project: Project
    var run: DashboardRun
    var tile: InsightTile
    var compact: Bool
    var picking: AskPicking
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let item = AskAttachment.dashboardChart(tile, name: run.name(of: tile), result: run.results[tile.id], project: project.id)
        let shape = run.shapes[tile.id]
        let order = picking.order(item.id)
        Button { picking.toggle(item) } label: {
            AskPickTile(
                title: run.name(of: tile), thumb: shape.map { AskThumb($0, zone: project.zone) }, status: status(shape),
                compact: compact, order: order
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityIdentifier("askAttachRow-\(item.id)")
        .contextMenu {
            Button(order == nil ? "附上" : "移除", systemImage: order == nil ? "plus" : "minus") { picking.toggle(item) }
            if let url = model.posthogURL(tile, in: project) {
                Button("在 PostHog 打开", systemImage: "safari") { openURL(url) }
            }
        } preview: {
            InsightCard(project: project, tile: tile, shape: shape, failure: run.failures[tile.id], name: run.name(of: tile), result: run.results[tile.id])
                .frame(width: 360)
        }
        // The task belongs to the tile: drawing what lands must not cancel the request that brought it.
        .task(id: run.generation) { await run.need(tile, project: project, provider: model.provider) }
    }

    private func status(_ shape: InsightResult.Shape?) -> AskTileStatus {
        switch run.state(of: tile) {
        case .ready: shape == nil ? .outside : .ready
        case .computing: .computing
        case .waiting: .waiting
        case .failed: .failed
        }
    }
}

/// Snuffle's own charts of a project, as its pages draw them: its days, its platforms, its money and subscriptions,
/// and its stores' ratings.
private struct AskPickPages: View {
    var project: Project
    var picking: AskPicking
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = AskAttachment.pageCharts(project, model: model)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(items) { item in AskPickItem(item: item, picking: picking) }
        }
        .padding(.top, 6)
        .task {
            // 收入's days are read while that tab is in front; read them here too when they are missing or stale.
            if project.metrics.revenue != .none || project.revenueCat != nil || project.stripe != nil { await model.readRevenueDetails() }
        }
    }
}

/// Anything already in hand (a number, an answer's chart, a page's chart) as a tile.
private struct AskPickItem: View {
    var item: AskAttachment
    var picking: AskPicking
    @Environment(AppModel.self) private var model

    var body: some View {
        let order = picking.order(item.id)
        let tile = Button { picking.toggle(item) } label: {
            AskPickTile(title: item.title, thumb: item.thumb(in: model), reference: reference, number: item.kind == .cardNumber, order: order)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityIdentifier("askAttachRow-\(item.id)")
        if item.chart != nil {
            tile.contextMenu {
                Button(order == nil ? "附上" : "移除", systemImage: order == nil ? "plus" : "minus") { picking.toggle(item) }
            } preview: {
                AskAttachmentPreview(attachment: item).frame(width: 360)
            }
        } else {
            tile
        }
    }

    private var reference: (text: String, color: Color)? {
        guard let number = item.number, let reference = Metric(id: number.metric)?.reference(now: number.value, before: number.previous, compact: true) else { return nil }
        return (reference.text, reference.tone.color)
    }
}

extension AskAttachment {
    /// The charts Snuffle's pages draw of `project` that can go with a question, from what the app last read.
    @MainActor
    static func pageCharts(_ project: Project, model: AppModel) -> [AskAttachment] {
        guard !model.isLocked(project) else { return [] }
        var items: [AskAttachment] = []
        if let snapshot = model.snapshot(project.id) {
            if let days = activeDays(project, snapshot: snapshot) { items.append(days) }
            if !snapshot.platforms.isEmpty, let split = AskAttachment.platforms(of: project, snapshot.platforms, readAt: snapshot.fetchedAt) {
                items.append(split)
            }
        }
        if let detail = model.revenueDetails[project.id] {
            let page = MoneyPage(model: model, period: .month, day: nil, picked: project.id)
            if page.scope == project.id, let revenue = page.attachment(period: .month, picked: nil) { items.append(revenue) }
            if let counts = detail.stripeSubscriptions { items.append(counts.attachment(of: project)) }
            if let subscriptions = detail.subscriptions {
                items.append(subscriptions.attachment(of: project, range: page.range, label: RevenuePeriod.month.rangeLabel))
            }
        }
        for platform in [ConnectorID.appStore, .googlePlay] where platform == .appStore ? project.appStore != nil : project.googlePlay != nil {
            if let rating = rating(of: project, platform, listing: model.listings(project.id)?[platform], region: nil) { items.append(rating) }
        }
        return items
    }
}

// MARK: Search

/// What matches the words typed, in every project: numbers, charts of this conversation, of the dashboards on each
/// project's shelf, and of Snuffle's pages. Dashboards not yet read are read as the search opens.
private struct AskAttachSearch: View {
    var projects: [Project]
    var answerCharts: [AskAttachment]
    var query: String
    var picking: AskPicking
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @State private var reading = 0

    /// Rows listed at most, so a short word on many dashboards stays quick.
    static let limit = 60

    private struct Found: Identifiable {
        var item: AskAttachment
        var place: String
        var thumb: AskThumb?
        var tile: (InsightTile, DashboardRun, Project)?
        var id: String { item.id }
    }

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = words.isEmpty ? [] : found(words)
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(groups, id: \.title) { group in
                HStack(spacing: 7) {
                    if let project = group.project { ProjectBadge(project: project, size: 18) }
                    AskPickHeading(title: group.title)
                }
                .padding(.top, 6)
                VStack(spacing: 0) {
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 88) }
                        resultRow(row)
                    }
                }
                .background(Palette.card, in: RoundedRectangle(cornerRadius: Corner.card, style: .continuous))
            }
            if reading > 0 {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("还在读 \(reading) 个看板").font(.system(size: 14)).foregroundStyle(Palette.mute)
                }
                .padding(.vertical, 8)
            } else if !words.isEmpty, groups.isEmpty {
                Text("没有找到").font(.system(size: 15)).foregroundStyle(Palette.mute).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task { await readShelves() }
    }

    private func resultRow(_ row: Found) -> some View {
        let order = picking.order(row.item.id)
        return Button { picking.toggle(row.item) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let value = row.thumb?.value {
                        Text(verbatim: value).font(Typeface.number(17)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.5)
                    }
                    if let figure = row.thumb?.figure {
                        AskThumbFigure(figure: figure).frame(height: row.thumb?.value == nil ? 30 : 12)
                    } else if row.thumb?.value == nil {
                        AskThumbMark(attachment: row.item, thumb: nil)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: 64, height: 48, alignment: .leading)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                    Text(verbatim: row.place).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let order {
                    Text(verbatim: Format.number(order)).font(.system(size: 12, weight: .heavy)).foregroundStyle(Palette.onAccent)
                        .frame(width: 22, height: 22).background(accent, in: Circle())
                } else {
                    Circle().strokeBorder(Palette.faint, lineWidth: 1.5).frame(width: 22, height: 22)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityIdentifier("askAttachRow-\(row.item.id)")
        .task(id: row.id) {
            if let (tile, run, project) = row.tile { await run.need(tile, project: project, provider: model.provider) }
        }
    }

    private func found(_ words: String) -> [(title: String, project: Project?, rows: [Found])] {
        func matches(_ text: String?) -> Bool { text?.localizedStandardContains(words) ?? false }
        var left = Self.limit
        var groups: [(title: String, project: Project?, rows: [Found])] = []
        let conversation = answerCharts.filter { matches($0.title) }.prefix(left)
        if !conversation.isEmpty {
            groups.append((String(localized: "这次对话"), nil, conversation.map { Found(item: $0, place: $0.subtitle, thumb: $0.thumb(in: model)) }))
            left -= conversation.count
        }
        for project in projects where left > 0 {
            var rows: [Found] = []
            for item in AskAttachment.cardNumbers(project, model: model) where matches(item.title) {
                rows.append(Found(item: item, place: String(localized: "卡片上的数"), thumb: item.thumb(in: model)))
            }
            for item in AskAttachment.pageCharts(project, model: model) where matches(item.title) {
                rows.append(Found(item: item, place: "Snuffle", thumb: item.thumb(in: model)))
            }
            for ref in project.posthog == nil ? [] : model.shelf(for: project) ?? [] {
                let run = model.dashboardRun(for: project, ref)
                for tile in run.tiles where rows.count < left && tile.kind != .text && (matches(run.name(of: tile)) || matches(ref.name)) {
                    let item = AskAttachment.dashboardChart(tile, name: run.name(of: tile), result: run.results[tile.id], project: project.id)
                    rows.append(Found(item: item, place: ref.name, thumb: run.shapes[tile.id].map { AskThumb($0, zone: project.zone) }, tile: (tile, run, project)))
                }
            }
            rows = Array(rows.prefix(left))
            left -= rows.count
            if !rows.isEmpty { groups.append((project.name, project, rows)) }
        }
        return groups
    }

    /// Reads each shelf's dashboards not read yet: their charts' names and what PostHog last computed, nothing run.
    private func readShelves() async {
        var boards: [(Project, DashboardRef)] = []
        for project in projects where project.posthog != nil {
            if model.shelf(for: project) == nil { _ = try? await model.listDashboards(project) }
            for ref in model.shelf(for: project) ?? [] where model.dashboardRun(for: project, ref).detail == nil {
                boards.append((project, ref))
            }
        }
        reading = boards.count
        for (project, ref) in boards {
            guard !Task.isCancelled else { return }
            await model.dashboardRun(for: project, ref).load(project, provider: model.provider)
            reading -= 1
        }
    }
}
