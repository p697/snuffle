import Foundation

/// Published industry benchmarks for judging a number good or bad without a web search: each figure as its source
/// states it, with the source, year and page. Only figures checked against their page are kept; a new one is added
/// the same way.
struct BenchmarksTool: SourceTool {
    static let toolName = "benchmarks"

    struct Arguments: Equatable, Sendable {
        var topic: Topic?
    }

    enum Topic: String, CaseIterable, Sendable {
        case retention, stickiness, conversion, subscriptions
    }

    struct Benchmark: Sendable {
        var topic: Topic
        var metric: String
        var segment: String
        var value: String
        var source: String
        var url: String
    }

    let name = "benchmarks"
    let summary = "Published industry benchmarks with source, year and page: app retention (day 1, 7, 30), stickiness (DAU/MAU), free-to-paid, download-to-paid, paywall and trial conversion, subscription retention. Read it before calling a rate good or bad; web_search only for what it lacks."
    let parameters = [ToolParameter("topic", ToolParameter.string("One topic; default all.", values: Topic.allCases.map(\.rawValue)))]
    let shapes: [ToolResultShape] = []
    let doc = ToolDoc(
        arguments: "`project`, `topic` (`retention`, `stickiness`, `conversion`, `subscriptions`; default all)",
        result: "Rows of topic, metric, segment, value, source with year, and the source's URL; figures as their source states them."
    )

    static let all: [Benchmark] = [
        Benchmark(topic: .retention, metric: "Day 1 / 7 / 30 retention", segment: "mobile apps that use push, average of 12 categories", value: "28.3% / 17.9% / 7.9%",
                  source: "OneSignal 2024", url: "https://onesignal.com/mobile-app-benchmarks-2024"),
        Benchmark(topic: .retention, metric: "Day 1 / 7 / 30 retention", segment: "productivity apps that use push", value: "32.9% / 24.2% / 9.6%",
                  source: "OneSignal 2024", url: "https://onesignal.com/mobile-app-benchmarks-2024"),
        Benchmark(topic: .retention, metric: "Day 7 / 30 retention", segment: "mobile apps, iOS vs Android", value: "iOS 6.89% / 3.10%; Android 5.15% / 2.82%",
                  source: "Pushwoosh 2025", url: "https://www.pushwoosh.com/blog/increase-user-retention-rate/"),
        Benchmark(topic: .retention, metric: "Day 7 return", segment: "2,600+ products on Amplitude", value: "enterprise median 2.1%; top quartile 7% or more",
                  source: "Amplitude 2025", url: "https://amplitude.com/blog/7-percent-retention-rule"),
        Benchmark(topic: .retention, metric: "3-month retention", segment: "B2B technology products", value: "median 2.5%; top performers 15.6%",
                  source: "Amplitude 2025", url: "https://amplitude.com/blog/b2b-technology-product-benchmarks"),
        Benchmark(topic: .stickiness, metric: "stickiness (Mixpanel's daily over monthly use)", segment: "AI products, North America", value: "21%",
                  source: "Mixpanel 2026", url: "https://mixpanel.com/content/benchmarks-2026"),
        Benchmark(topic: .stickiness, metric: "stickiness (Mixpanel's daily over monthly use)", segment: "B2B products, North America", value: "31%",
                  source: "Mixpanel 2026", url: "https://mixpanel.com/content/benchmarks-2026"),
        Benchmark(topic: .stickiness, metric: "DAU/MAU", segment: "generative AI apps vs the best consumer apps", value: "14% vs 60–65%",
                  source: "Sequoia 2023", url: "https://www.sequoiacap.com/article/generative-ai-act-two/"),
        Benchmark(topic: .conversion, metric: "free to paid", segment: "self-serve freemium (mostly B2B SaaS)", value: "good 3–5%, great 6–8%",
                  source: "Lenny's Newsletter 2023", url: "https://www.lennysnewsletter.com/p/what-is-a-good-free-to-paid-conversion"),
        Benchmark(topic: .conversion, metric: "free trial to paid", segment: "B2B SaaS", value: "good 8–12%, great 15–25%",
                  source: "Lenny's Newsletter 2023", url: "https://www.lennysnewsletter.com/p/what-is-a-good-free-to-paid-conversion"),
        Benchmark(topic: .conversion, metric: "share of users who pay", segment: "consumer AI", value: "about 3% (spend over users, an estimate)",
                  source: "Menlo Ventures 2025", url: "https://menlovc.com/perspective/2025-the-state-of-consumer-ai/"),
        Benchmark(topic: .conversion, metric: "download to paid by day 35, median", segment: "subscription apps, all categories", value: "iOS 2.6%, Google Play 0.9%",
                  source: "RevenueCat 2026", url: "https://www.revenuecat.com/state-of-subscription-apps-2026"),
        Benchmark(topic: .conversion, metric: "download to paid by day 35, median", segment: "hard paywall vs freemium apps", value: "10.7% vs 2.1%",
                  source: "RevenueCat 2026", url: "https://www.revenuecat.com/state-of-subscription-apps-2026"),
        Benchmark(topic: .conversion, metric: "download to paid by day 35, median", segment: "AI vs non-AI apps", value: "2.4% vs 2.0%",
                  source: "RevenueCat 2026", url: "https://www.revenuecat.com/state-of-subscription-apps-2026"),
        Benchmark(topic: .conversion, metric: "trial to paid, median", segment: "subscription apps", value: "iOS 32.0%, Google Play 32.5%",
                  source: "RevenueCat 2026", url: "https://www.revenuecat.com/state-of-subscription-apps-2026"),
        Benchmark(topic: .conversion, metric: "paywall view to paid within 30 days", segment: "App Store", value: "US 2.75%, Europe 1.38%",
                  source: "Adapty 2026", url: "https://adapty.io/state-of-paywalls/report"),
        Benchmark(topic: .subscriptions, metric: "paid subscriptions still active after 12 months", segment: "monthly plans, AI vs non-AI apps", value: "6.1% vs 9.5%",
                  source: "RevenueCat 2026", url: "https://www.revenuecat.com/blog/growth/ai-app-retention-study"),
        Benchmark(topic: .subscriptions, metric: "paid subscriptions still active after 12 months", segment: "annual plans, AI apps", value: "21.1%",
                  source: "RevenueCat 2026", url: "https://www.revenuecat.com/blog/growth/ai-app-retention-study")
    ]

    func offered(to project: Project) -> Bool { true }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        Arguments(topic: read.has("topic") ? try read.choice("topic", Topic.self, default: nil) : nil)
    }

    func title(_ arguments: Arguments, project: Project?) -> String { String(localized: "查行业基准", bundle: .module) }
    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { nil }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        Self.outcome(arguments)
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        Self.outcome(arguments)
    }

    static func outcome(_ arguments: Arguments) -> AskOutcome {
        let rows = all.filter { arguments.topic == nil || $0.topic == arguments.topic }
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "columns", value: .array(["topic", "metric", "segment", "value", "source", "url"].map { .string($0) })),
            AskJSON.Field(key: "rows", value: .array(rows.map { row in
                .array([row.topic.rawValue, row.metric, row.segment, row.value, row.source, row.url].map { .string($0) })
            })),
            AskJSON.Field(key: "note", value: "Each source counts its own way (classic day N or any later return, medians or averages, which apps): compare like with like, name the source and year, and treat it as a rough guide.")
        ]
        return AskOutcome(json: .object(fields), detail: String(localized: "\(rows.count) 条", bundle: .module))
    }
}
