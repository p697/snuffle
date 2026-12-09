import SnuffleKit
import SwiftUI

/// Colours for the series of a dashboard chart: platforms keep theirs, anything else takes the next in a fixed order.
enum SeriesStyle {
    static let palette: [Color] = [
        Palette.ink,
        Color(light: 0x2F6FDB, dark: 0x4F84E8),
        Color(light: 0xD2691E, dark: 0xD06E22),
        Color(light: 0x1E8C6E, dark: 0x22A07B),
        Color(light: 0x7B4BA8, dark: 0x9A6CCB),
        Color(light: 0x8A8A80, dark: 0x6E6E66)
    ]

    /// One colour per series, in order: names can repeat (several empty breakdown values), places cannot.
    static func colors(_ names: [String]) -> [Color] {
        var next = 0
        return names.map { name in
            if ["ios", "ipados", "android", "web"].contains(name.lowercased()) { return PlatformStyle.color(name) }
            defer { next += 1 }
            return palette[next % palette.count]
        }
    }
}

extension AppModel {
    /// A saved chart's page in PostHog; nil for one 问问 drew without saving it.
    func posthogURL(_ tile: InsightTile, in project: Project) -> URL? {
        guard tile.id > 0, let link = project.posthog, let account = workspace.connection(link.connectionId) else { return nil }
        // Accounts are labelled with their region when connected.
        let host = account.subtitle == PostHogOAuth.Region.eu.label ? PostHogOAuth.Region.eu.host : PostHogOAuth.Region.us.host
        return tile.url(host: host, projectId: link.projectId)
    }
}

/// A tile from the project's PostHog dashboard: a chart drawn from its own query's result, or a text card.
struct InsightCard: View {
    var project: Project
    var tile: InsightTile
    /// What the chart's last result draws (`InsightResult.shape`); nil until one lands.
    var shape: InsightResult.Shape?
    var failure: String?
    /// The name to show, when shorter than the chart's own.
    var name: String?
    /// The result `shape` was drawn from, which a question about the chart carries.
    var result: InsightResult?
    /// Under an answer: the chart as that answer drew it, which the bubble in its corner attaches to the next follow-up.
    var fromAnswer: AskAttachment?
    /// Hide the corner ask pill inside `TileSheet`, which shows a bottom-pinned ask button instead.
    var showsAskCorner = true
    /// Called before taking the chart to 问问, e.g. to dismiss a sheet hosting the card.
    var onAsk: (() -> Void)?
    @Environment(AppModel.self) private var model
    /// None in a picture (`ShareCardView.image`), where nothing is tapped.
    @Environment(AskStore.self) private var ask: AskStore?
    @Environment(\.pageTab) private var pageTab
    @Environment(\.openURL) private var openURL
    @Environment(\.stillFigures) private var still
    @State private var pinning = false
    static let corner: CGFloat = 20

    /// A chart PostHog keeps; one 问问 drew without saving has no id, nothing to pin or open.
    private var saved: Bool { tile.id > 0 }

    /// The numbers this chart can put on the project's card.
    private var choices: [ChartChoice] {
        guard saved, project.posthog != nil, let shape else { return [] }
        return shape.choices(zone: project.zone, people: tile.countsPeople)
    }

    /// What a number from this chart is called at first: its name, and the series it is taken from when several are
    /// side by side.
    private var pinName: String {
        let base = name ?? tile.name
        guard case .chart(let chart)? = shape, let lead = chart.leadSeries else { return base }
        return "\(base) · \(lead)"
    }

    /// The chart as the days of a surface row on the card, when it is a count by day and the card has such rows.
    private var days: [Int]? {
        guard saved, !project.surfaceRows(in: model.snapshot(project.id)).isEmpty else { return nil }
        return shape?.surfaceDays(zone: project.zone)
    }

    var body: some View {
        if tile.kind == .text {
            DashboardTextView(text: tile.text ?? "")
                .padding(.horizontal, 4)
                .padding(.top, 8)
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: name ?? tile.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if fromAnswer != nil, !still {
                    AskAttachButton(attached: isAttached) { askAbout() }
                        .padding(.top, -10)
                        .padding(.trailing, saved ? -10 : -10)
                } else if saved, !still, showsAskCorner {
                    AskPillButton(accessibilityLabel: "问问这张图", pullCorner: false) { askAbout() }
                        .padding(.top, -10)
                        .padding(.trailing, -12)
                        .accessibilityIdentifier("chartAsk-\(tile.id)")
                }
                if saved, !still {
                    Menu {
                        menuItems
                    } label: {
                        MenuGlyph()
                    }
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("chartMenu-\(tile.id)")
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .contextMenu {
            if saved, !still, fromAnswer == nil { menuItems }
        }
        .sheet(isPresented: $pinning) {
            PinSheet(project: project, tile: tile, name: pinName, choices: choices, days: days)
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("问问这张图", image: .askBubble) { askAbout() }
        if saved, !choices.isEmpty || days != nil {
            Button("放到总览", systemImage: "rectangle.stack.badge.plus") { pinning = true }
        }
        if let url = posthogURL {
            Button("在 PostHog 打开", systemImage: "safari") { openURL(url) }
        }
    }

    private var isAttached: Bool { fromAnswer.map { item in ask?.attached.contains { $0.id == item.id } ?? false } ?? false }

    /// Takes the chart to 问问 as the person sees it: under an answer, to the next follow-up; from a dashboard, to a
    /// new question, or to the one being typed when 问问 is where it is shown.
    private func askAbout() {
        onAsk?()
        if let fromAnswer { return ask?.attachHere(fromAnswer, from: .answer) ?? () }
        let item = AskAttachment.dashboardChart(tile, name: name ?? tile.name, result: result, project: project.id)
        ask?.take(item, suggestions: Self.suggestions(for: shape), from: .chartMenu, onAsk: pageTab == .ask)
    }

    /// Ways in to a chart: why its line moved, how it is counted, a filter, a split.
    static func suggestions(for shape: InsightResult.Shape?) -> [String] {
        guard case .chart(let chart)? = shape, case .dates = chart.axis, let lead = chart.series.first?.values, lead.count >= 4 else {
            return [String(localized: "这张图是怎么算的？"), String(localized: "去掉模拟器和测试账号"), String(localized: "按平台拆开看")]
        }
        var ways = AskWays.days(lead)
        if ways.count < 3 { ways.insert(String(localized: "去掉模拟器和测试账号"), at: ways.count - 1) }
        return ways
    }

    private var posthogURL: URL? { model.posthogURL(tile, in: project) }

    @ViewBuilder
    private var content: some View {
        if !tile.canDraw {
            Text("这种图先不在手机上画，点右上角在 PostHog 里看。").font(.system(size: 13)).foregroundStyle(Palette.ink2)
        } else if let shape {
            draw(shape)
            if let failure {
                Text("这次没读到，显示的是上次的结果：\(failure)").font(.system(size: 12)).foregroundStyle(Palette.bad)
            }
        } else if let failure {
            ErrorText(text: failure)
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    @ViewBuilder
    private func draw(_ shape: InsightResult.Shape) -> some View {
        switch shape {
        case .numbers(let numbers, let format): NumbersView(numbers: numbers, format: format)
        case .split(let parts, let format): SplitView(parts: parts, format: format)
        case .ranking(let items, let format): RankingView(items: items, format: format)
        case .chart(let chart): SeriesChartView(chart: chart, title: tile.name)
        case .table(let columns, let rows): TableView(columns: columns, rows: rows)
        case .funnel(let funnel): FunnelView(funnel: funnel)
        case .retention(let retention): RetentionView(retention: retention, title: tile.name, id: tile.id)
        case .lifecycle(let lifecycle): LifecycleView(lifecycle: lifecycle, title: tile.name)
        case .paths(let paths): PathsView(paths: paths)
        case .empty: Text("这张图现在没有数据").font(.system(size: 13)).foregroundStyle(Palette.ink2)
        }
    }
}
