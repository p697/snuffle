import Foundation
import SnuffleKit

/// Local questions and follow-ups share the same numbers and review ids as the demo tabs.
enum SampleAnalysis: CaseIterable {
    case revenue, review, users, sales, orders

    var question: String {
        switch self {
        case .revenue: String(localized: "Lumen Notes 的收入为什么变了？")
        case .review: String(localized: "这条一星评论怎么回？")
        case .users: String(localized: "今天哪个产品新增最多？")
        case .sales: String(localized: "今天哪个产品收入最高？")
        case .orders: String(localized: "订单量也变了吗？")
        }
    }

    static var suggestions: [AskSuggestions.Suggestion] {
        zip([Self.revenue, .review, .users], [AskSuggestions.Kind.drop, .reviews, .compare]).map {
            .init(projectId: nil, text: $0.question, kind: $1, label: $0.question)
        }
    }

    static func match(_ question: String, scope: UUID?) -> Self? {
        allCases.first {
            $0.question == question && (scope == nil || (scope == DemoWorld.lumenId && $0 != .users && $0 != .sales))
        }
    }

    func result(_ world: DemoWorld, scope: UUID?) -> (AskAnswer, [AskStep]) {
        let lumen = DemoWorld.lumenId
        let next = (scope == nil ? [Self.revenue, .review, .users] : [.revenue, .review]).filter { $0 != self }
        switch self {
        case .review:
            let review = world.reviews.first { $0.projectId == lumen && $0.storeId == "d1" }
            // The fixture's customer wrote in English. Keep the draft in their language.
            let draft = "Sorry your notebooks disappeared on iPad. We found an issue moving large notebooks in version 3.2. Your originals should still be there. Please keep the app installed while we work on a fix."
            return (AskAnswer(answer: String(localized: "LUM-212 记录了同样的问题。3.2 升级时跳过了超过 200 MB 的笔记本，原文件还在。修复 #485 尚未合并。"),
                              reviews: review.map { [.init(review: $0.id, reply: $0.reply == nil ? draft : nil)] } ?? [],
                              followUps: next.map(\.question)), [])
        case .users, .sales:
            let money = self == .sales
            let title = money ? String(localized: "收入") : String(localized: "新增")
            let points = DemoWorld.projects.compactMap { project -> AskVisual.Point? in
                guard let book = world.books.first(where: { $0.projectId == project.id }) else { return nil }
                return .init(label: project.name, value: money ? book.revenue : Double(book.newUsers))
            }.sorted { $0.value > $1.value }
            let leader = points.prefix { $0.value == points.first?.value }.map(\.label).joined(separator: " · ")
            let value = points.first?.value ?? 0
            let summary = leader + " · " + title + " " + (money ? Format.money(value) : Format.number(Int(value)))
            let chart = AskVisual(kind: .bars, points: points, money: money, currency: money ? "USD" : nil)
            let step = AskStep(id: "products", title: title, visual: chart, done: true)
            return (AskAnswer(answer: summary, charts: [step.id], followUps: [(money ? Self.users : .sales).question, Self.revenue.question]), [step])
        case .revenue, .orders:
            let money = self == .revenue
            let title = money ? String(localized: "收入") : String(localized: "订单")
            let days = DemoWorld.projects.first(where: { $0.id == lumen }).flatMap { world.revenueDetail(for: $0) }?.days ?? []
            let points = days.indices.dropFirst().prefix(7).reversed().map { index in
                let day = Calendar.current.date(byAdding: .day, value: -index, to: world.dayStart) ?? world.dayStart
                let label = day.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
                return AskVisual.Point(label: label, value: money ? days[index].revenue : Double(days[index].orders))
            }
            let chart = AskVisual(kind: .trend, points: points, money: money, currency: money ? "USD" : nil)
            let step = AskStep(id: "lumen", title: "Lumen Notes · " + title, source: .posthog, projectId: lumen, visual: chart, done: true)
            let card = AskCard(label: String(localized: "昨天") + " · " + title, value: points.last?.value ?? 0,
                               format: money ? "money" : "count", currency: money ? "USD" : nil,
                               previous: points.dropLast().last?.value, previousLabel: String(localized: "前天"), source: "posthog", callId: step.id)
            let labels = [String(localized: "前天"), String(localized: "昨天")]
            let comparison = zip(labels, points.suffix(2)).map { label, point in
                label + " " + (money ? Format.money(point.value) : Format.number(Int(point.value)))
            }.joined(separator: " · ")
            let text = money ? comparison + "\n\n" + String(localized: "昨天 Pro 年费恢复原价，七折活动结束了（#482）。可以对照订单量，看看折扣对销量的影响。")
                : comparison
            let questions = money ? [Self.orders, .review] : next
            return (AskAnswer(answer: text, cards: [card], charts: [step.id], followUps: questions.map(\.question)), [step])
        }
    }
}

/// A clean snapshot never contains local edits to the sample workspace or the person's simulated replies.
struct SampleInputs {
    let projects: [Project]
    let provider: DemoProvider
    let cache: RefreshCache
    let tools: [ToolSpec]
    let context: String

    init(world: DemoWorld, scope: UUID?) {
        var clean = world
        for i in clean.reviews.indices { clean.reviews[i].reply = nil }
        let projects = DemoWorld.projects.filter { scope == nil || scope == $0.id }
        var cache = RefreshCache()
        for project in projects {
            cache.snapshots[project.id] = clean.snapshot(for: project)
            cache.reviews[project.id] = clean.reviews.filter { $0.projectId == project.id }
        }
        self.projects = projects
        self.cache = cache
        provider = DemoProvider(world: clean, latency: .zero, persist: { _ in })
        tools = AskTools.offered(for: projects).filter { $0.readsSource || $0.isThink }
        context = AskContext.make(projects: projects, cache: cache, now: clean.simulatedNow)
    }
}
