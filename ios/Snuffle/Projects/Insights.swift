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

/// A tile from the project's PostHog dashboard: a chart drawn from its own query's result, or a text card.
struct InsightCard: View {
    var project: Project
    var tile: InsightTile
    /// What the chart's last result draws (`InsightResult.shape`); nil until one lands.
    var shape: InsightResult.Shape?
    var failure: String?
    /// The name to show, when shorter than the chart's own.
    var name: String?
    /// Placed on the project's board, under the dashboard it came from; false inside that dashboard.
    var onBoard = true
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var pinning = false

    /// The numbers this chart can put on the project's card.
    private var choices: [ChartChoice] {
        guard project.posthog != nil, let shape else { return [] }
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
        guard !project.surfaceRows(in: model.snapshot(project.id)).isEmpty else { return nil }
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name ?? tile.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                    if onBoard {
                        Text(verbatim: tile.dashboard.name).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                    }
                }
                Spacer()
                let removable = onBoard && !model.settings.demoMode
                let pinnable = !choices.isEmpty || days != nil
                if posthogURL != nil || removable || pinnable {
                    Menu {
                        if pinnable {
                            Button("放到总览", systemImage: "rectangle.stack.badge.plus") { pinning = true }
                        }
                        if let url = posthogURL {
                            Button("在 PostHog 打开", systemImage: "safari") { openURL(url) }
                        }
                        if removable {
                            Button("从看板拿掉", systemImage: "minus.circle", role: .destructive) {
                                model.pin(project.pins.filter { $0.id != tile.id }, on: project)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Palette.ink2)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("chartMenu-\(tile.id)")
                    .padding(.top, -10)
                    .padding(.trailing, -10)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .sheet(isPresented: $pinning) {
            PinSheet(project: project, tile: tile, name: pinName, choices: choices, days: days)
        }
    }

    private var posthogURL: URL? {
        guard let link = project.posthog, let account = model.workspace.account(link.accountId) else { return nil }
        // Accounts are labelled with their region when connected.
        let host = account.subtitle == PostHogOAuth.Region.eu.label ? PostHogOAuth.Region.eu.host : PostHogOAuth.Region.us.host
        return tile.url(host: host, projectId: link.projectId)
    }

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
        case .retention(let retention): RetentionView(retention: retention)
        case .lifecycle(let lifecycle): LifecycleView(lifecycle: lifecycle, title: tile.name)
        case .paths(let paths): PathsView(paths: paths)
        case .empty: Text("这张图现在没有数据").font(.system(size: 13)).foregroundStyle(Palette.ink2)
        }
    }
}
