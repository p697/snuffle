import Foundation

/// The morning brief, put together on the phone without a model: yesterday's new users, revenue and store reviews of
/// each project against the same weekday a week before, read with 问问's own tools, and the one thing most worth
/// saying. It comes out as an answer with data cards, so it reads and continues like any other.
public enum Brief {
    public typealias Run = @Sendable (AskToolCall) async -> AskToolResult

    public struct Result: Sendable {
        public var answer: AskAnswer
        /// The tool calls it made, as the steps of its turn.
        public var steps: [AskToolResult]
        /// The notification's first line: yesterday's totals.
        public var totals: String
        /// The one thing most worth saying; nil when nothing stands out.
        public var highlight: String?
        /// Sources that did not answer.
        public var failed: Int
    }

    /// A change worth a line, most important first (`rank`), then the larger one.
    struct Finding {
        enum Kind: Int { case drop = 0, high, badReviews, rise, stability }
        var kind: Kind
        var size: Double
        var sentence: String
        var question: String?
        var card: Int?
    }

    /// A drop counts from 20%, a rise from 30%, over at least 20 people or $20 a week before.
    static let dropAt = 0.2, riseAt = 0.3, base = 20.0
    /// Google Play's bad-behavior thresholds, in percent.
    static let crashLine = 1.09, anrLine = 0.47

    public static func make(_ task: ScheduledTask, projects all: [Project], now: Date = .now, run: @escaping Run) async -> Result {
        let projects = task.projects.isEmpty ? all : all.filter { task.projects.contains($0.id) }
        let sections = task.shownSections
        var calls: [(project: Project, section: ScheduledTask.Section, call: AskToolCall)] = []
        for project in projects {
            let zone = AskOutput.zone(project)
            if sections.contains(.newUsers), project.posthog != nil {
                let (from, to) = days(back: 29, in: zone, now: now)
                let breakdown = (project.metrics.surfaces?.count ?? 0) > 1 ? "platform" : "none"
                calls.append((project, .newUsers, AskToolCall(id: "brief-\(calls.count)", name: "metric_daily", arguments: [
                    "project": .string(AskRun.id(of: project)), "metric": "new_users", "from": .string(from), "to": .string(to), "breakdown": .string(breakdown)
                ])))
            }
            if sections.contains(.revenue), project.metrics.revenue == .stripe || project.revenueCat != nil {
                let (from, to) = days(back: 29, in: TimeZone(identifier: "UTC")!, now: now)
                calls.append((project, .revenue, AskToolCall(id: "brief-\(calls.count)", name: project.metrics.revenue == .stripe ? "stripe_revenue" : "revenue", arguments: [
                    "project": .string(AskRun.id(of: project)), "from": .string(from), "to": .string(to)
                ])))
            }
            if sections.contains(.store), project.appStore != nil || project.googlePlay != nil {
                calls.append((project, .store, AskToolCall(id: "brief-\(calls.count)", name: "reviews", arguments: [
                    "project": .string(AskRun.id(of: project)), "days": 2, "limit": 40
                ])))
            }
        }
        let results = await withTaskGroup(of: AskToolResult.self) { group in
            for item in calls { group.addTask { await run(item.call) } }
            var byId: [String: AskToolResult] = [:]
            for await result in group { byId[result.callId] = result }
            return calls.map { byId[$0.call.id] ?? AskToolResult(callId: $0.call.id, output: "{}", title: $0.call.name) }
        }

        let named = projects.count > 1
        var cards: [AskCard] = []
        var findings: [Finding] = []
        var newUsers = 0.0, badReviews = 0
        var revenues: [String: Double] = [:]
        var hasNewUsers = false, hasRevenue = false, hasStore = false
        var failed = 0
        for (item, result) in zip(calls, results) {
            let project = item.project
            guard let output = JSONValue.parse(result.output), output["error"] == nil, result.failure == nil else {
                failed += 1
                continue
            }
            switch item.section {
            case .newUsers:
                guard let read = Daily(output, project: project, day: days(back: 0, in: AskOutput.zone(project), now: now).to) else { failed += 1; continue }
                hasNewUsers = true
                newUsers += read.yesterday
                let label = named ? String(localized: "\(project.name) 新增", bundle: .module, comment: "A brief's card: one project's new users yesterday.")
                    : String(localized: "新增", bundle: .module, comment: "A brief's section: new users.")
                cards.append(card(label, read.yesterday, previous: read.weekAgo, format: "count", source: "posthog", callId: result.callId))
                findings += judge(read, project: project, card: cards.count, money: false)
            case .revenue:
                guard let read = Daily(revenue: output, day: days(back: 0, in: TimeZone(identifier: "UTC")!, now: now).to) else { failed += 1; continue }
                hasRevenue = true
                let stripe = item.call.name == "stripe_revenue"
                let currency = stripe ? project.revenueCurrency : "USD"
                revenues[currency, default: 0] += read.yesterday
                let label = named ? String(localized: "\(project.name) 收入", bundle: .module, comment: "A brief's card: one project's revenue yesterday (UTC).")
                    : String(localized: "收入", bundle: .module, comment: "A brief's section: revenue.")
                cards.append(card(label, read.yesterday, previous: read.weekAgo, format: "money", currency: currency, source: stripe ? "stripe" : "revenuecat", callId: result.callId))
                findings += judge(read, project: project, card: cards.count, money: true, currency: currency)
            case .store:
                hasStore = true
                let zone = AskOutput.zone(project)
                let yesterday = days(back: 0, in: zone, now: now).to
                let bad = (output["reviews"]?.items ?? []).filter { review in
                    review["date"]?.string == yesterday && (review["stars"]?.int ?? 5) <= 2
                }
                badReviews += bad.count
                if !bad.isEmpty {
                    let source = bad.allSatisfy { $0["store"]?.string == AskRun.sourceName(.googlePlay) } ? "google_play" : "app_store"
                    let label = named ? String(localized: "\(project.name) 新差评", bundle: .module, comment: "A brief's card: one project's new 1–2 star reviews yesterday.")
                        : String(localized: "新差评", bundle: .module, comment: "A brief's card: new 1–2 star reviews yesterday.")
                    cards.append(card(label, Double(bad.count), previous: nil, format: "count", source: source, callId: result.callId))
                    findings.append(Finding(
                        kind: .badReviews, size: Double(bad.count),
                        sentence: String(localized: "\(project.name) 有 \(bad.count) 条新差评", bundle: .module, comment: "A brief's highlight: a project got new 1–2 star reviews yesterday."),
                        question: String(localized: "\(project.name) 的差评在说什么？", bundle: .module, comment: "A follow-up question after a brief: what the bad reviews say."),
                        card: cards.count
                    ))
                }
                for rating in output["ratings"]?.items ?? [] where rating["store"]?.string == AskRun.sourceName(.googlePlay) {
                    if let crash = rating["crashRatePercent"]?.double, crash >= crashLine {
                        findings.append(Finding(kind: .stability, size: crash / crashLine, sentence: String(localized: "\(project.name) 在 Google Play 的崩溃率 \(Format.rate(crash / 100))，过了 Google 的不良线", bundle: .module, comment: "A brief's highlight: the Google Play crash rate is past Google's bad-behavior threshold."), question: nil, card: nil))
                    } else if let anr = rating["anrRatePercent"]?.double, anr >= anrLine {
                        findings.append(Finding(kind: .stability, size: anr / anrLine, sentence: String(localized: "\(project.name) 在 Google Play 的 ANR 率 \(Format.rate(anr / 100))，过了 Google 的不良线", bundle: .module, comment: "A brief's highlight: the Google Play ANR rate is past Google's bad-behavior threshold."), question: nil, card: nil))
                    }
                }
            }
        }

        let top = findings.min { ($0.kind.rawValue, -$0.size) < ($1.kind.rawValue, -$1.size) }
        // The cards of the highlight first, at most six.
        var shown = cards
        if let index = top?.card.map({ $0 - 1 }), index > 0 { shown.insert(shown.remove(at: index), at: 0) }
        shown = Array(shown.prefix(6))

        var parts: [String] = []
        if hasNewUsers { parts.append(String(localized: "新增 \(Format.number(Int(newUsers.rounded())))", bundle: .module, comment: "A brief's totals: new users yesterday across its projects.")) }
        for (currency, revenue) in revenues.sorted(by: { $0.key < $1.key }) { parts.append(String(localized: "收入 \(Format.money(revenue, currency: currency))", bundle: .module, comment: "A brief's totals: revenue yesterday across its projects.")) }
        if badReviews > 0 { parts.append(String(localized: "\(badReviews) 条差评", bundle: .module, comment: "A brief's totals: new 1–2 star reviews yesterday.")) }
        if hasStore, badReviews == 0, !hasNewUsers, !hasRevenue { parts.append(String(localized: "没有新差评", bundle: .module, comment: "A brief's totals when it only covers stores and there were no bad reviews.")) }
        let totals = parts.joined(separator: " · ")

        var lines: [String] = []
        if let top {
            let marker = top.card.flatMap { card in shown.firstIndex(of: cards[card - 1]).map { "[\($0 + 1)]" } } ?? ""
            lines.append(top.sentence + marker + String(localized: "。", bundle: .module, comment: "Ends a sentence of a brief."))
        } else if !parts.isEmpty {
            lines.append(String(localized: "昨天各项平稳，和上周同一天差不多。", bundle: .module, comment: "A brief's first line when nothing stands out."))
        }
        if !totals.isEmpty { lines.append(totals) }
        if calls.isEmpty {
            lines.append(String(localized: "这个早报还没有能读的来源：给项目连上 PostHog、RevenueCat、Stripe 或商店后再试。", bundle: .module, comment: "A brief whose projects have no source it can read."))
        } else if failed > 0 {
            lines.append(String(localized: "\(failed) 项没取到。", bundle: .module, comment: "A brief's note: how many sources did not answer."))
        }
        let answer = AskAnswer(answer: lines.joined(separator: "\n"), cards: shown, followUps: top?.question.map { [$0] } ?? [])
        return Result(answer: answer, steps: results, totals: totals, highlight: top?.sentence, failed: failed)
    }

    /// From `back` days before yesterday to yesterday, YYYY-MM-DD in `zone`.
    static func days(back: Int, in zone: TimeZone, now: Date) -> (from: String, to: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        func text(_ offset: Int) -> String {
            let date = calendar.date(byAdding: .day, value: offset, to: today)!
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        }
        return (text(-1 - back), text(-1))
    }

    static func card(_ label: String, _ value: Double, previous: Double?, format: String, currency: String? = nil, source: String, callId: String) -> AskCard {
        AskCard(
            label: label, value: value, format: format, currency: currency, previous: previous,
            previousLabel: previous == nil ? nil : String(localized: "上周同一天", bundle: .module, comment: "A brief card's comparison: the same weekday a week before."),
            note: nil, source: source, callId: callId
        )
    }

    /// One project's daily numbers: yesterday, the same weekday a week before, the 29 days before yesterday, and
    /// per platform yesterday and a week before.
    struct Daily {
        var yesterday: Double
        var weekAgo: Double
        var before: [Double]
        var platforms: [(name: String, yesterday: Double, weekAgo: Double)] = []

        /// From a `metric_daily` output, its row for `day` (yesterday) and the week before it.
        init?(_ output: JSONValue, project: Project, day: String) {
            guard let columns = output["columns"]?.items?.compactMap(\.string), let rows = Self.rows(output, through: day) else { return nil }
            let values = rows.map { row in (row.items ?? []).dropFirst().map { $0.double ?? 0 } }
            guard let last = values.last, let week = values.dropLast(7).last, !last.isEmpty, !week.isEmpty else { return nil }
            yesterday = last[0]
            weekAgo = week[0]
            before = values.dropLast().map { $0.first ?? 0 }
            if columns.count > 2 {
                for (offset, value) in columns.dropFirst(2).enumerated() where value != AskQueries.other && value != AskQueries.missing {
                    platforms.append((AskOutput.platformName(value, in: project), last[safe: offset + 1] ?? 0, week[safe: offset + 1] ?? 0))
                }
            }
        }

        /// From a `revenue` output: the revenue column, through `day`.
        init?(revenue output: JSONValue, day: String) {
            guard let columns = output["columns"]?.items?.compactMap(\.string), let column = columns.firstIndex(of: "revenue"),
                  let rows = Self.rows(output, through: day) else { return nil }
            let values = rows.map { $0.items?[safe: column]?.double ?? 0 }
            yesterday = values[values.count - 1]
            weekAgo = values[values.count - 8]
            before = Array(values.dropLast())
        }

        /// The rows up to the one of `day`, with at least the week before it. A source that has not reached the day
        /// gives none, rather than an older day read as yesterday.
        static func rows(_ output: JSONValue, through day: String) -> [JSONValue]? {
            guard let rows = output["rows"]?.items, let index = rows.lastIndex(where: { $0.items?.first?.string == day }), index >= 7 else { return nil }
            return Array(rows[...index])
        }
    }

    /// What is worth saying about one project's numbers.
    static func judge(_ read: Daily, project: Project, card: Int, money: Bool, currency: String = "USD") -> [Finding] {
        func shown(_ value: Double) -> String { money ? Format.money(value, currency: currency) : Format.number(Int(value.rounded())) }
        var findings: [Finding] = []
        let threshold = base
        func change(_ now: Double, _ then: Double) -> Double? { then >= threshold ? now / then - 1 : nil }
        func sentence(_ drop: Bool, platform: String?, _ amount: String) -> String {
            switch (money, drop, platform) {
            case (true, true, _): String(localized: "\(project.name) 的收入比上周同一天少了 \(amount)", bundle: .module, comment: "A brief's highlight: a project's revenue fell against the same weekday a week before.")
            case (true, false, _): String(localized: "\(project.name) 的收入比上周同一天多了 \(amount)", bundle: .module, comment: "A brief's highlight: a project's revenue rose against the same weekday a week before.")
            case (false, true, let platform?): String(localized: "\(project.name) 的 \(platform) 新增比上周同一天少了 \(amount)", bundle: .module, comment: "A brief's highlight: one platform's new users of a project fell against the same weekday a week before.")
            case (false, true, nil): String(localized: "\(project.name) 的新增比上周同一天少了 \(amount)", bundle: .module, comment: "A brief's highlight: a project's new users fell against the same weekday a week before.")
            case (false, false, let platform?): String(localized: "\(project.name) 的 \(platform) 新增比上周同一天多了 \(amount)", bundle: .module, comment: "A brief's highlight: one platform's new users of a project rose against the same weekday a week before.")
            case (false, false, nil): String(localized: "\(project.name) 的新增比上周同一天多了 \(amount)", bundle: .module, comment: "A brief's highlight: a project's new users rose against the same weekday a week before.")
            }
        }
        let why = money
            ? String(localized: "\(project.name) 的收入为什么变了？", bundle: .module, comment: "A follow-up question after a brief: why a project's revenue changed.")
            : String(localized: "\(project.name) 的新增为什么变了？", bundle: .module, comment: "A follow-up question after a brief: why a project's new users changed.")

        var moves: [(platform: String?, change: Double)] = []
        if let total = change(read.yesterday, read.weekAgo) { moves.append((nil, total)) }
        for platform in read.platforms { if let move = change(platform.yesterday, platform.weekAgo) { moves.append((platform.name, move)) } }
        if let drop = moves.filter({ $0.change <= -dropAt }).min(by: { $0.change < $1.change }) {
            findings.append(Finding(kind: .drop, size: -drop.change, sentence: sentence(true, platform: drop.platform, Format.percent(-drop.change)), question: why, card: card))
        }
        if read.yesterday >= threshold, read.before.count >= 28, read.yesterday > (read.before.max() ?? .infinity) {
            let sentence = money
                ? String(localized: "\(project.name) 的收入 \(shown(read.yesterday))，是 30 天来最高", bundle: .module, comment: "A brief's highlight: a project's revenue yesterday was its highest in 30 days.")
                : String(localized: "\(project.name) 的新增 \(shown(read.yesterday))，是 30 天来最高", bundle: .module, comment: "A brief's highlight: a project's new users yesterday were the most in 30 days.")
            findings.append(Finding(kind: .high, size: read.yesterday, sentence: sentence, question: why, card: card))
        }
        if let rise = moves.filter({ $0.change >= riseAt }).max(by: { $0.change < $1.change }) {
            findings.append(Finding(kind: .rise, size: rise.change, sentence: sentence(false, platform: rise.platform, Format.percent(rise.change)), question: why, card: card))
        }
        return findings
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
