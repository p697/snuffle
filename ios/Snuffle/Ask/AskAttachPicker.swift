import SnuffleKit
import SwiftUI

// MARK: The picker

/// What can go with the next question, behind the input's @ and +: the charts this conversation's answers drew, and
/// for the project picked at the top its card's numbers, its dashboards' charts (the shelf's as tabs, any other opened
/// from "全部") and Snuffle's own charts of it, each drawn small as it is. Several can be picked, up to `AskAttachment.limit`, in the order they go with the question;
/// search finds them across every project. Held down, a chart opens large.
struct AskAttachPicker: View {
    /// The projects the question can read.
    var projects: [Project]
    var conversation: AskConversation?
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection = PickSelection()
    @State private var chartPage = AskChartPage()
    @State private var projectId: UUID?
    @State private var searching = false
    @State private var query = ""
    /// Per project, the dashboards opened from "全部" or a search that are not on its shelf, as tabs after the shelf's.
    @State private var opened: [UUID: [DashboardRef]] = [:]
    /// Per project, the tab shown, kept while another project is looked at.
    @State private var tabs: [UUID: AskAttachProject.Tab] = [:]
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if !searching, projects.count > 1 { projectChips }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if chartPage.hasEarlier || chartPage.offset > 0 { chartControls }
                    if searching {
                        AskAttachSearch(projects: projects, answerCharts: chartPage.items, opened: opened, query: query, picking: picking) { ref, project in
                            open(ref, in: project)
                        }
                    } else if let project {
                        AskAttachProject(
                            project: project, answerCharts: chartPage.items, opened: opened[project.id] ?? [], picking: picking,
                            tab: Binding { tabs[project.id] } set: { tabs[project.id] = $0 },
                            open: { open($0, in: project) }
                        )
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AskAttachTray(selection: selection) {
                ask.setAttached(selection.picked, from: .picker)
                dismiss()
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.paper)
        .disableVerticalToolbarIfAvailable()
        .sensoryFeedback(.warning, trigger: selection.refused)
        .onAppear {
            selection.picked = ask.attached
            chartPage = AskChartPage(conversation?.turns ?? [])
            projectId = projectId ?? conversation?.projectId.flatMap { id in projects.first { $0.id == id }?.id } ?? projects.first?.id
        }
        .onChange(of: conversation?.turns.last?.answer?.charts) {
            // A running answer can finish while the person browses.
            if chartPage.offset == 0 { chartPage = AskChartPage(conversation?.turns ?? []) }
        }
    }

    private var project: Project? { projects.first { $0.id == projectId } ?? projects.first }

    private var picking: AskPicking {
        let selection = selection
        let feedback = model.feedback
        let store = ask
        let chat = conversation?.id
        let close = dismiss
        return AskPicking(
            order: { id in selection.order(of: id) },
            toggle: { item in
                // Removal stays available after a grant is lost, including while this sheet is open.
                if selection.order(of: item.id) != nil {
                    selection.toggle(item)
                } else if let selected = store.selectedAttachment(item, in: chat) {
                    guard selection.toggle(selected) else { return }
                } else {
                    // Reveal the reason on the composer instead of silently ignoring a stale tile.
                    close()
                    return
                }
                feedback.select()
            }
        )
    }

    /// Shows a dashboard's charts as a tab of its project, after the shelf's when it is not on it.
    private func open(_ ref: DashboardRef, in project: Project) {
        let shown = (model.shelf(for: project) ?? []) + (opened[project.id] ?? [])
        if !shown.contains(where: { $0.id == ref.id }) { opened[project.id, default: []].append(ref) }
        tabs[project.id] = .board(ref)
        projectId = project.id
        query = ""
        searching = false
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
                .accessibilityIdentifier("askAttachSearch")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var projectChips: some View {
        let scopes = ask.memory.scopes
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(projects) { item in
                    let selected = item.id == project?.id
                    let label = scopes.label(for: item.id)
                    Button {
                        model.feedback.select()
                        withAnimation(.snappy(duration: 0.22)) { projectId = item.id }
                    } label: {
                        HStack(spacing: 7) {
                            ProjectBadge(project: item, size: 22)
                            Text(verbatim: label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(selected ? Palette.paper : Palette.ink)
                        .padding(.leading, 8)
                        .padding(.trailing, 14)
                        .frame(height: 38)
                        .background(selected ? Palette.ink : Palette.card, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.96))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("askAttachProject-\(label)")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 12)
    }

    /// Back and forth replaces a single page. Search and project tabs keep using that page.
    private var chartControls: some View {
        HStack(spacing: 12) {
            if chartPage.hasEarlier {
                Button {
                    chartPage = AskChartPage(conversation?.turns ?? [], offset: chartPage.offset + 1)
                } label: {
                    Label("更早的图", systemImage: "chevron.backward")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("askEarlierCharts")
            }
            Spacer(minLength: 0)
            if chartPage.offset > 0 {
                Button {
                    chartPage = AskChartPage(conversation?.turns ?? [], offset: chartPage.offset - 1)
                } label: {
                    HStack(spacing: 6) {
                        Text("较新的图")
                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("askNewerCharts")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Palette.ink2)
        .buttonStyle(.plain)
    }
}

/// Build thumbnails only for the current page, once per page change, independent of transcript length.
/// Twelve turns with up to four charts and one companion each also fit the picker's 60 search results.
struct AskChartPage {
    let offset: Int
    let hasEarlier: Bool
    let items: [AskAttachment]

    init(_ turns: [AskTurn] = [], offset: Int = 0) {
        let count = AskThread.maxHistory
        let page = max(0, min(offset, (turns.count - 1) / count))
        let end = turns.count - page * count
        let start = max(0, end - count)
        self.offset = page
        hasEarlier = start > 0
        var seen = Set<String>()
        var items: [AskAttachment] = []
        for turn in turns[start..<end].reversed() {
            for id in (turn.answer?.charts ?? []).prefix(AskFigure.Kind.chart.limit) {
                if let item = turn.chartAttachment(id), seen.insert(item.id).inserted {
                    items.append(item)
                }
                if let companion = turn.exploration(for: id)?.companionCallId,
                   let item = turn.chartAttachment(companion), seen.insert(item.id).inserted {
                    items.append(item)
                }
            }
        }
        self.items = items
    }
}

/// Isolated selection state so toggling a tile updates only the tray and the affected tile, not the entire picker.
@MainActor
@Observable
private final class PickSelection {
    var picked: [AskAttachment] = []
    var refused = 0

    func order(of id: String) -> Int? {
        picked.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    @discardableResult
    func toggle(_ item: AskAttachment) -> Bool {
        if let index = picked.firstIndex(where: { $0.id == item.id }) {
            picked.remove(at: index)
            return true
        } else if picked.count < AskAttachment.limit {
            picked.append(item)
            return true
        } else {
            refused += 1
            return false
        }
    }
}

/// Isolated bottom selection tray so `selection.picked` changes never re-evaluate `AskAttachPicker.body`.
private struct AskAttachTray: View {
    var selection: PickSelection
    var done: () -> Void
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model

    private var showsTray: Bool { !selection.picked.isEmpty || !ask.attached.isEmpty }

    var body: some View {
        Group {
            if showsTray {
                HStack(spacing: 6) {
                    ForEach(selection.picked) { item in
                        let project = item.projectLabel(among: selection.picked, in: ask)
                        let spoken = project.map { $0 + " · " + item.title } ?? item.title
                        Button {
                            if selection.toggle(item) { model.feedback.select() }
                        } label: {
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
                        .buttonStyle(TactilePressStyle(scale: 0.92))
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                        .accessibilityLabel(Text("移除 \(spoken)"))
                    }
                    if !selection.picked.isEmpty {
                        Text(verbatim: "\(Format.number(selection.picked.count)) / \(Format.number(AskAttachment.limit))")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.mute)
                            .contentTransition(.numericText(value: Double(selection.picked.count)))
                            .padding(.leading, 4)
                    }
                    Spacer(minLength: 8)
                    Button {
                        model.feedback.tap()
                        done()
                    } label: {
                        Group {
                            if selection.picked.isEmpty { Text("附上") } else { Text("附上 \(selection.picked.count) 个") }
                        }
                        .contentTransition(.numericText(value: Double(selection.picked.count)))
                        .padding(.horizontal, 12)
                    }
                    .buttonStyle(WideButtonStyle())
                    .fixedSize()
                    .disabled(selection.picked.isEmpty && ask.attached.isEmpty)
                    .accessibilityIdentifier("askAttachDone")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .animation(.snappy(duration: 0.22), value: selection.picked)
                .background {
                    Palette.paper.ignoresSafeArea()
                        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.38, bounce: 0.18), value: showsTray)
    }
}

/// How a tile asks whether it is picked, and picks or drops it.
struct AskPicking {
    var order: (String) -> Int?
    var toggle: (AskAttachment) -> Void
}

// MARK: One project

/// A project's page in the picker: this conversation's charts, its card's numbers, then one tab per dashboard on its
/// shelf and per one opened here, one for Snuffle's own charts of it, and "全部" for every dashboard it has.
private struct AskAttachProject: View {
    var project: Project
    var answerCharts: [AskAttachment]
    var opened: [DashboardRef]
    var picking: AskPicking
    @Binding var tab: Tab?
    var open: (DashboardRef) -> Void
    @Environment(AppModel.self) private var model
    @State private var listed: [DashboardRef]?
    @State private var showsAll = false
    @Namespace private var tabLine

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
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .id(answerCharts.first?.id)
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
            // Read once a session: the shelf needs it until any dashboard was starred, and "全部" counts it.
            guard project.posthog != nil else { return }
            listed = (try? await model.listDashboards(project))?.map(\.ref) ?? []
        }
        .sheet(isPresented: $showsAll) {
            NavigationStack {
                AllBoardsView(project: project) { ref in
                    open(ref)
                    showsAll = false
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showsAll = false } label: { Image(systemName: "xmark") }
                            .accessibilityLabel(Text("关闭"))
                            .accessibilityIdentifier("askAttachAllBoardsClose")
                    }
                }
            }
        }
    }

    private var tabs: [Tab] {
        let shelf = project.posthog == nil ? [] : (model.shelf(for: project) ?? listed ?? [])
        let more = opened.filter { ref in !shelf.contains { $0.id == ref.id } }
        return (shelf + more).map(Tab.board) + (model.isLocked(project) ? [] : [.snuffle])
    }

    /// Every dashboard of the project, once listed; none without PostHog.
    private var allCount: Int? {
        project.posthog == nil ? nil : model.dashboardLists[project.id]?.count
    }

    private func tabBar(_ tabs: [Tab], shown: Tab) -> some View {
        HStack(spacing: 0) {
            tabStrip(tabs, shown: shown)
            if let allCount, allCount > 0 {
                // Kept in sight however many tabs scroll beside it.
                Button { showsAll = true } label: {
                    HStack(spacing: 3) {
                        Text("全部 \(allCount)")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.leading, 14)
                    .frame(minHeight: 44)
                    .background(alignment: .leading) {
                        LinearGradient(colors: [Palette.paper.opacity(0), Palette.paper], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18)
                            .offset(x: -18)
                    }
                    .background(Palette.paper)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("askAttachAllBoards")
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    private func tabStrip(_ tabs: [Tab], shown: Tab) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 18) {
                    ForEach(tabs, id: \.self) { item in
                        let selected = item == shown
                        Button {
                            model.feedback.select()
                            withAnimation(.snappy(duration: 0.24)) { tab = item }
                        } label: {
                            Group {
                                switch item {
                                case .board(let ref): Text(verbatim: DashboardShelf.name(ref.name, in: project.name))
                                case .snuffle: Text(verbatim: "Snuffle")
                                }
                            }
                            .font(.system(size: 14, weight: selected ? .bold : .semibold))
                            .foregroundStyle(selected ? Palette.ink : Palette.mute)
                            .lineLimit(1)
                            .padding(.vertical, 10)
                            .overlay(alignment: .bottom) {
                                if selected {
                                    Rectangle()
                                        .fill(Palette.ink)
                                        .frame(height: 2)
                                        .matchedGeometryEffect(id: "tabUnderline", in: tabLine)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(TactilePressStyle(scale: 0.96))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier(item == .snuffle ? "askAttachTab-snuffle" : "askAttachTab")
                        .id(item)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
            }
            .scrollIndicators(.hidden)
            .padding(.leading, -16)
            // A dashboard just opened from "全部" sits at the end, maybe out of sight.
            .onAppear { proxy.scrollTo(shown) }
            .onChange(of: shown) { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(shown, anchor: .center) } }
        }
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
                    .fixedSize(horizontal: false, vertical: true)
                case .charts(let tiles):
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(tiles) { tile in AskPickTileItem(project: project, run: run, tile: tile, compact: false, picking: picking) }
                        if tiles.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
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
        .buttonStyle(CardPressStyle())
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
        .task(id: RevenueDetailSource(project)) {
            // 收入's days are read while that tab is in front; read them here too when they are missing or stale.
            await model.readRevenueDetails(for: project.id)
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
        .buttonStyle(CardPressStyle())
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
/// project's shelf or opened here, and of Snuffle's pages; then every dashboard whose name matches, to open. Shelves
/// not yet read are read as the search opens; other dashboards only by name, so the search costs one list per project.
private struct AskAttachSearch: View {
    var projects: [Project]
    var answerCharts: [AskAttachment]
    var opened: [UUID: [DashboardRef]]
    var query: String
    var picking: AskPicking
    var open: (DashboardRef, Project) -> Void
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @State private var reading = 0
    @State private var remoteInsights: [UUID: [InsightSearchHit]] = [:]
    @State private var remoteLoading = false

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
            ForEach(groups, id: \.project?.id) { group in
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
                    if let project = group.project {
                        ForEach(Array(group.boards.enumerated()), id: \.element.id) { index, board in
                            if index > 0 || !group.rows.isEmpty { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 88) }
                            boardRow(board, in: project)
                        }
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
            } else if remoteLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在搜索…").font(.system(size: 14)).foregroundStyle(Palette.mute)
                }
                .padding(.vertical, 8)
            } else if !words.isEmpty, groups.isEmpty {
                Text("没有找到").font(.system(size: 15)).foregroundStyle(Palette.mute).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task { await readShelves() }
        .task(id: words) { await searchRemote(words) }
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

    /// A dashboard whose name matches: opens as a tab of its project, its charts to pick from.
    private func boardRow(_ board: DashboardSummary, in project: Project) -> some View {
        Button { open(board.ref, project) } label: {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.grid.2x2")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 64, height: 48)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: DashboardShelf.name(board.name, in: project.name))
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                    Text("看板").font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.mute)
                    .frame(width: 22, height: 22)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("askAttachBoard-\(board.id)")
    }

    private func found(_ words: String) -> [(title: String, project: Project?, rows: [Found], boards: [DashboardSummary])] {
        let terms = SearchTerms(words)
        let scopes = ask.memory.scopes
        func matches(_ primary: [String], secondary: [String] = []) -> Bool {
            SearchMatch.evaluate(terms, primary: primary, secondary: secondary.map { ($0, false) }) != nil
        }
        var left = Self.limit
        var groups: [(title: String, project: Project?, rows: [Found], boards: [DashboardSummary])] = []
        let conversation = answerCharts.filter { matches([$0.title], secondary: [$0.subtitle]) }.prefix(left)
        if !conversation.isEmpty {
            groups.append((String(localized: "这次对话"), nil, conversation.map { Found(item: $0, place: $0.subtitle, thumb: $0.thumb(in: model)) }, []))
            left -= conversation.count
        }
        for project in projects where left > 0 {
            var rows: [Found] = []
            for item in AskAttachment.cardNumbers(project, model: model) where matches([item.title]) {
                rows.append(Found(item: item, place: String(localized: "卡片上的数"), thumb: item.thumb(in: model)))
            }
            for item in AskAttachment.pageCharts(project, model: model) where matches([item.title], secondary: [item.about ?? ""]) {
                rows.append(Found(item: item, place: "Snuffle", thumb: item.thumb(in: model)))
            }
            let boards = project.posthog == nil ? [] : (model.shelf(for: project) ?? []) + (opened[project.id] ?? [])
            var seenBoards = Set<Int>()
            var seenTiles = Set<Int>()
            for ref in boards where seenBoards.insert(ref.id).inserted {
                let run = model.dashboardRun(for: project, ref)
                for tile in run.tiles where rows.count < left && tile.kind != .text {
                    let display = run.name(of: tile)
                    let secondary = [tile.detail ?? "", tile.tags.joined(separator: " "), ref.name, SearchTerms.kindKeywords(for: tile.kind).joined(separator: " ")]
                    guard matches([display, tile.name], secondary: secondary), seenTiles.insert(tile.id).inserted else { continue }
                    let item = AskAttachment.dashboardChart(tile, name: display, result: run.results[tile.id], project: project.id)
                    rows.append(Found(item: item, place: ref.name, thumb: run.shapes[tile.id].map { AskThumb($0, zone: project.zone) }, tile: (tile, run, project)))
                }
            }
            if project.posthog != nil {
                let byId = Dictionary((model.dashboardLists[project.id] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for hit in remoteInsights[project.id] ?? [] where rows.count < left && hit.tile.kind != .text && seenTiles.insert(hit.id).inserted {
                    let tile = hit.tile
                    let boardName = tile.dashboards.compactMap { byId[$0]?.name }.first ?? (tile.dashboard.id > 0 ? tile.dashboard.name : nil)
                    let item = AskAttachment.dashboardChart(tile, name: tile.name, result: hit.cachedResult, project: project.id)
                    let thumb = hit.cachedResult.map { AskThumb($0.shape(for: tile, currency: project.posthog?.baseCurrency), zone: project.zone) }
                    rows.append(Found(item: item, place: boardName ?? String(localized: "独立图表"), thumb: thumb))
                }
            }
            rows = Array(rows.prefix(left))
            left -= rows.count
            // Dashboards by name, description and tags, generated ones last: what is opened most often comes first.
            let named = project.posthog == nil ? [] : (model.dashboardLists[project.id] ?? []).filter {
                matches([$0.name], secondary: [$0.description ?? "", $0.tags.joined(separator: " ")])
            }
                .sorted { ($0.generated ? 1 : 0, $1.lastSeen ?? .distantPast) < ($1.generated ? 1 : 0, $0.lastSeen ?? .distantPast) }
                .prefix(left)
            left -= named.count
            if !rows.isEmpty || !named.isEmpty {
                groups.append((scopes.label(for: project.id), project, rows, Array(named)))
            }
        }
        return groups
    }

    private func searchRemote(_ words: String) async {
        let terms = SearchTerms(words)
        guard terms.allowsRemote else {
            remoteInsights = [:]
            remoteLoading = false
            return
        }
        remoteLoading = true
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        let posthogProjects = projects.filter { $0.posthog != nil }
        let provider = model.provider
        var found: [UUID: [InsightSearchHit]] = [:]
        await withTaskGroup(of: (UUID, [InsightSearchHit]).self) { group in
            for project in posthogProjects {
                group.addTask {
                    let hits = (try? await provider.searchInsights(terms: terms, for: project, limit: 15)) ?? []
                    return (project.id, hits)
                }
            }
            for await (id, hits) in group {
                if !hits.isEmpty { found[id] = hits }
            }
        }
        guard !Task.isCancelled else { return }
        remoteInsights = found
        remoteLoading = false
    }

    /// Reads each shelf's dashboards not read yet: their charts' names and what PostHog last computed, nothing run.
    private func readShelves() async {
        let posthogProjects = projects.filter { $0.posthog != nil }
        await withTaskGroup(of: Void.self) { group in
            for project in posthogProjects {
                group.addTask { _ = try? await model.listDashboards(project) }
            }
        }
        guard !Task.isCancelled else { return }
        var boards: [(Project, DashboardRef)] = []
        for project in posthogProjects {
            for ref in model.shelf(for: project) ?? [] where model.dashboardRun(for: project, ref).detail == nil {
                boards.append((project, ref))
            }
        }
        reading = boards.count
        guard !boards.isEmpty else { return }
        // Load up to 4 shelf dashboards concurrently so search populates immediately without overwhelming PostHog.
        let concurrency = 4
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            for _ in 0..<min(concurrency, boards.count) {
                let (project, ref) = boards[next]
                next += 1
                group.addTask { await model.dashboardRun(for: project, ref).load(project, provider: model.provider) }
            }
            for await _ in group {
                reading = max(0, reading - 1)
                guard !Task.isCancelled, next < boards.count else { continue }
                let (project, ref) = boards[next]
                next += 1
                group.addTask { await model.dashboardRun(for: project, ref).load(project, provider: model.provider) }
            }
        }
    }
}
