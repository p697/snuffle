#if DEBUG
import Foundation
import SnuffleKit

/// Deterministic, synthetic projections for layout, share and source checks. No network or model.
enum AskPanelFixture {
    static func conversation(_ style: String, demo: Bool, project: UUID) -> AskConversation {
        let primary = String(localized: "新增")
        let revenue = String(localized: "收入")
        let platforms = ["iOS", "Android"]
        let counts = [[210, 305, 239, 356, 284, 394, 147], [167, 182, 148, 201, 236, 271, 98]]
        let days = style == "fortnight" ? 14 : 7
        let daily = (1...days).map { index in
            let iso = index < 10 ? "2026-03-0\(index)" : "2026-03-\(index)"
            return AskExploration.Row(label: iso, values: counts.map { Double($0[(index - 1) % 7]) })
        }
        let split = AskExploration.Panel(style: .split, labels: [primary], rows: [
            .init(label: String(localized: "直接访问"), values: [297]),
            .init(label: "Google", values: [211]), .init(label: "GitHub", values: [157])
        ])
        let change = AskExploration.Panel(style: .change, labels: [String(localized: "昨天"), String(localized: "今天")], rows: [
            .init(label: "iOS", values: [183.31, 244.21]),
            .init(label: "Android", values: [109.88, 81.13]),
            .init(label: "Web", values: [67.18, 70.23])
        ], money: true, currency: "USD")
        let stages = AskExploration.Panel(style: .stages, labels: [String(localized: "新用户")], rows: [
            .init(label: String(localized: "首次打开"), values: [863]),
            .init(label: String(localized: "登录"), values: [497]),
            .init(label: String(localized: "开始试用"), values: [112])
        ], partialLast: style == "partial")
        let reached: [[(Int, Int, Int)]] = [[(1, 641, 5691), (3, 402, 5691), (7, 177, 5691), (14, 98, 4120), (30, 21, 1507)],
                                            [(1, 2431, 22993), (3, 1288, 22993), (7, 470, 22993), (14, 236, 17804), (30, 52, 6310)]]
        let sides = reached.map { $0.map { AskVisual.RetentionDay(day: $0.0, returned: $0.1, eligible: $0.2) } }
        let rates = AskExploration.Panel(style: .rates, labels: platforms, rows: sides[0].indices.map { index in
            .init(label: String(sides[0][index].day), values: sides.map { $0[index].rate }, people: sides.map { $0[index] })
        }, period: "Day")
        let versus = AskExploration.Panel(style: .versus, labels: platforms, rows: [
            .init(label: String(localized: "首次打开"), values: [5691, 22993]), .init(label: String(localized: "登录"), values: [3315, 9870]),
            .init(label: String(localized: "搜索"), values: [1204, 988]), .init(label: String(localized: "分享"), values: [310, 0])
        ])
        let paired = ["days", "fortnight", "history", "rates", "versus"].contains(style)
        let panel: AskExploration.Panel = switch style {
        case "rates": rates
        case "versus": versus
        case "change": change
        case "split": split
        case "stages", "partial": stages
        default: .init(style: .days, labels: platforms, rows: daily, partialLast: true, title: primary)
        }
        func read(_ id: String, _ title: String, _ panel: AskExploration.Panel, column: Int = 0) -> AskStep {
            let points = panel.rows.map { AskVisual.Point(label: $0.label, value: $0.values[column]) }
            var chart = AskVisual(kind: panel.style == .days ? .trend : .bars, points: points,
                                  money: panel.money, currency: panel.currency, partialLast: panel.partialLast)
            if panel.style == .rates {
                chart = AskVisual(kind: .retention, points: [], retention: .init(period: "Day", rows: [], mean: []))
                chart.retentionDays = sides[column]
            }
            let header = panel.labels == platforms ? title + " · " + platforms[column] : title
            return AskStep(id: id, title: header, source: .posthog, projectId: project, query: "SELECT '\(id)'",
                           visual: chart, done: true, readAt: .now)
        }

        let title = panel.style == .change ? revenue : primary
        let detail = panel.style == .days ? AskExploration.Detail(
            question: UserDefaults.standard.string(forKey: "askPanelQuestion") ?? String(localized: "更多"),
            answer: [String(localized: "全部"), Format.number(665)].joined(separator: " · "), panel: split, callId: "sources") : nil
        let text = UserDefaults.standard.string(forKey: "askPanelAnswer") ?? title
        let body = text + "\n[[chart1]]"
        var answer = AskAnswer(answer: body, charts: ["a"])
        answer.explorations = [AskExploration(callId: "a", panel: panel, detail: detail, companionCallId: paired ? "b" : nil)]
        if style == "split" {
            answer.cards = panel.rows.enumerated().map { index, item in
                var card = AskCard(label: item.label, value: item.values[0], source: "posthog", callId: "a")
                card.field = "rows.\(index).1"
                return card
            }
        }
        var turn = AskTurn(question: title, status: .done, answer: answer)
        turn.steps = [read("a", title, panel, column: panel.style == .change ? 1 : 0)]
        if paired { turn.steps.append(read("b", title, panel, column: 1)) }
        if panel.style == .days {
            turn.steps.append(read("sources", String(localized: "搜索"), split))
        }
        turn.seconds = 1.4
        if style == "history" {
            var earlier = turn
            earlier.id = UUID()
            earlier.questionId = UUID()
            earlier.answer = AskAnswer(answer: title, charts: ["a", "b"])
            let between = (1..<AskThread.maxHistory).map { _ in
                AskTurn(question: title, status: .done, answer: .init(answer: title))
            }
            return AskConversation(projectId: project, demo: demo, turns: [earlier] + between + [turn])
        }
        return AskConversation(projectId: project, demo: demo, turns: [turn])
    }
}
#endif
