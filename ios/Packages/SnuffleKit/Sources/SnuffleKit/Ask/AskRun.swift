import Foundation

/// What one tool produced before it becomes an `AskToolResult`.
struct AskOutcome: Sendable {
    var json: AskJSON
    var detail: String?
    var source: Platform?
    var query: String?
    var failure: SourceFailure?
    /// What the app may draw of it under the answer.
    var visual: AskVisual?
    /// The reviews it lists, by `Review.id`, in the order it numbers them (`n`).
    var reviews: [String]?
}

/// The steps every tool call goes through, live or demo: check the arguments, find the project, run, and turn the
/// outcome or the reason it could not run into the JSON the model reads.
enum AskRun {
    /// How a project is named to the model (`AskContext.id`).
    static func id(of project: Project) -> String { AskContext.id(project) }

    /// The project an argument names; with none given, the only project in scope. An id two projects share names
    /// neither: answering for the wrong one would be worse than not answering.
    static func project(_ id: String?, in projects: [Project]) -> Project? {
        let matching = id.map { id in projects.filter { Self.id(of: $0) == normalized(id) } } ?? projects
        return matching.count == 1 ? matching[0] : nil
    }

    static func normalized(_ id: String) -> String { id.trimmingCharacters(in: .whitespaces).lowercased() }

    static func result(
        _ call: AskToolCall, projects: [Project],
        run: (AskRequest, Project) async -> AskOutcome
    ) async -> AskToolResult {
        let title = call.title(in: projects)
        let request: AskRequest
        do {
            request = try AskRequest(call)
        } catch {
            return AskToolResult(callId: call.id, output: invalid(error.detail).text, title: title)
        }
        guard let project = project(request.project, in: projects) else {
            let ids: AskJSON = .array(projects.map { .string(id(of: $0)) })
            let detail = request.project.map { id in
                projects.contains { Self.id(of: $0) == normalized(id) } ? "\"\(id)\" names more than one project." : "Unknown project \"\(id)\"."
            } ?? "Say which project."
            return AskToolResult(callId: call.id, output: invalid(detail, projects: ids).text, title: title)
        }
        let outcome = await run(request, project)
        return AskToolResult(
            callId: call.id, output: outcome.json.fitted(), title: title, detail: outcome.detail,
            source: outcome.source ?? call.source(in: projects), projectId: project.id, query: outcome.query, failure: outcome.failure,
            visual: outcome.visual, reviews: outcome.reviews
        )
    }

    static func invalid(_ detail: String, projects: AskJSON? = nil) -> AskJSON {
        .obj(["error": "invalid", "detail": .string(detail), "projects": projects])
    }

    /// Arguments that only turn out wrong against the project (a range past what is read at once).
    static func invalid(_ error: AskRequest.Invalid) -> AskOutcome {
        AskOutcome(json: invalid(error.detail))
    }

    /// The source a tool needs is not connected to the project.
    static func notAvailable(_ platform: Platform, _ detail: String) -> AskOutcome {
        AskOutcome(
            json: .obj(["error": "not_available", "source": .string(sourceName(platform)), "detail": .string(detail)]),
            detail: String(localized: "没有连接 \(platform.displayName)", bundle: .module),
            source: platform
        )
    }

    static func noPostHog() -> AskOutcome {
        notAvailable(.posthog, "This project has no PostHog connected; connect PostHog to read its events.")
    }

    static func noRevenue() -> AskOutcome {
        notAvailable(.revenueCat, "This project counts no revenue: connect RevenueCat, or pick the PostHog event that carries revenue in the project's counting settings.")
    }

    static func noRevenueCat() -> AskOutcome {
        notAvailable(.revenueCat, "This project has no RevenueCat connected; connect RevenueCat to read subscriptions and store revenue.")
    }

    /// The RevenueCat requests the revenue tool makes, without the key: the overview and each daily chart.
    static func revenueQuery(projectId: String, span: AskSpan) -> String {
        let query = RevenueCatClient.chartQuery(from: span.first.description, to: span.last.description)
        return ([RevenueCatClient.described(RevenueCatClient.overviewPath(projectId))] + RevenueCatClient.ChartName.allCases.map {
            RevenueCatClient.described(RevenueCatClient.chartPath($0, projectId: projectId), query: query)
        }).joined(separator: "\n")
    }

    /// The source answered with an error: signing in again helps, or it may work later.
    static func failed(_ platform: Platform, _ error: Error, query: String? = nil) -> AskOutcome {
        let failure = LiveProvider.failure(platform, error)
        let signIn = failure.kind?.needsSignIn == true
        return AskOutcome(
            json: .obj(["error": .string(signIn ? "sign_in" : "failed"), "source": .string(sourceName(platform)), "detail": .string(failure.message)]),
            detail: signIn
                ? String(localized: "\(platform.displayName) 要重新登录", bundle: .module)
                : String(localized: "\(platform.displayName) 没读到", bundle: .module),
            source: platform,
            query: query,
            failure: failure
        )
    }

    /// A source as the protocol names it.
    static func sourceName(_ platform: Platform) -> String {
        switch platform {
        case .posthog: "posthog"
        case .revenueCat: "revenuecat"
        case .appStore: "app_store"
        case .googlePlay: "google_play"
        }
    }

    /// Why a metric has nothing to read in this project, or nil when it has.
    static func unavailable(_ measure: AskMeasure, in project: Project) -> AskOutcome? {
        guard project.posthog != nil else {
            return notAvailable(.posthog, "This project has no PostHog connected; connect PostHog to count people and events.")
        }
        guard measure.metric.isRevenue else { return nil }
        switch project.metrics.revenue {
        case .posthogEvent: return nil
        case .revenueCat:
            return notAvailable(.posthog, "This project counts revenue with RevenueCat, not a PostHog event: use the revenue tool.")
        case .none:
            return notAvailable(.posthog, "This project counts no revenue: connect RevenueCat, or pick the PostHog event that carries revenue in the project's counting settings.")
        }
    }
}

extension AskToolCall {
    /// The step as the person reads it while it runs: "7 日新增，对比上 7 天". With several projects in scope, the
    /// project's name comes first.
    public func title(in projects: [Project]) -> String {
        if TaskTools.handles(name) { return TaskBook.title(name) }
        if MemoryTools.handles(name) { return MemoryTools.title(name) }
        guard let request = try? AskRequest(self) else { return name }
        let project = AskRun.project(request.project, in: projects)
        let title = request.title(project: project)
        guard projects.count > 1, let project else { return title }
        return "\(project.name) · \(title)"
    }

    /// The source the step reads, for its line under the title.
    public func source(in projects: [Project]) -> Platform? {
        guard let request = try? AskRequest(self) else { return nil }
        switch request.kind {
        case .events, .daily, .window, .retention, .funnel, .traffic: return .posthog
        case .revenue: return .revenueCat
        case .sales:
            switch AskRun.project(request.project, in: projects)?.metrics.revenue {
            case .posthogEvent?: return .posthog
            case .revenueCat?: return .revenueCat
            default: return nil
            }
        case .reviews(let store, _, _, _):
            switch store {
            case .appStore: return .appStore
            case .googlePlay: return .googlePlay
            case .all:
                let project = AskRun.project(request.project, in: projects)
                let stores = [project?.appStore != nil ? Platform.appStore : nil, project?.googlePlay != nil ? .googlePlay : nil].compactMap { $0 }
                return stores.count == 1 ? stores[0] : nil
            }
        }
    }
}

extension AskRequest {
    func title(project: Project?) -> String {
        switch kind {
        case .events(let days):
            return String(localized: "近 \(days) 天的事件", bundle: .module)
        case .daily(let measure, _, let breakdown, let platform):
            let label = Self.on(platform, project: project, String(localized: "每天\(Self.noun(measure))", bundle: .module))
            return Self.split(breakdown, label) ?? label
        case .window(let measure, let window, let range, let breakdown, let platform):
            let label = Self.on(platform, project: project, Self.label(window, range: range, noun: Self.noun(measure)))
            return Self.split(breakdown, label) ?? Self.against(window, range: range, label)
        case .retention(let weeks):
            return String(localized: "近 \(weeks) 周的留存", bundle: .module)
        case .funnel(let steps, _, _, _):
            return String(localized: "\(steps[0]) 到 \(steps[steps.count - 1]) 的转化", bundle: .module)
        case .traffic(_, let breakdown):
            switch breakdown {
            case .referringDomain: return String(localized: "访客从哪些网站来", bundle: .module)
            case .utmSource: return String(localized: "访客的 UTM 来源", bundle: .module)
            case .country: return String(localized: "访客来自哪些国家", bundle: .module)
            }
        case .revenue(_, let chart):
            switch chart {
            case .revenue: return String(localized: "RevenueCat 收入和订阅", bundle: .module)
            case .mrr: return String(localized: "RevenueCat 每天的 MRR", bundle: .module)
            case .activeSubscriptions: return String(localized: "RevenueCat 每天的有效订阅", bundle: .module)
            case .newCustomers: return String(localized: "RevenueCat 每天的新客户", bundle: .module)
            }
        case .sales(let days, _):
            return String(localized: "近 \(days) 天的钱从哪来", bundle: .module)
        case .reviews(_, let stars, let days, _):
            if !stars.isEmpty, stars.isSubset(of: [1, 2]) { return String(localized: "近 \(days) 天的差评", bundle: .module) }
            if !stars.isEmpty, stars.isSubset(of: [4, 5]) { return String(localized: "近 \(days) 天的好评", bundle: .module) }
            return String(localized: "近 \(days) 天的评论", bundle: .module)
        }
    }

    /// What a metric counts, as a word that follows a time: "新增" in "7 日新增".
    static func noun(_ measure: AskMeasure) -> String {
        switch measure.metric {
        case .activeUsers: String(localized: "活跃", bundle: .module)
        case .newUsers: String(localized: "新增", bundle: .module)
        case .pageviews: String(localized: "浏览", bundle: .module)
        case .revenue: String(localized: "收入", bundle: .module)
        case .orders: String(localized: "订单", bundle: .module)
        case .event:
            measure.people
                ? String(localized: "\(measure.event ?? "") 人数", bundle: .module)
                : String(localized: "\(measure.event ?? "") 次数", bundle: .module)
        }
    }

    static func label(_ window: AskWindow, range: AskRange, noun: String) -> String {
        switch window {
        case .today: String(localized: "今日\(noun)", bundle: .module)
        case .yesterday: String(localized: "昨天\(noun)", bundle: .module)
        case .last7, .last14, .last28, .last30: String(localized: "\(window.days!) 日\(noun)", bundle: .module)
        case .thisMonth: String(localized: "本月\(noun)", bundle: .module)
        case .lastMonth: String(localized: "上月\(noun)", bundle: .module)
        case .custom:
            if let from = range.from, let to = range.to {
                String(localized: "\(day(from))–\(day(to)) \(noun)", bundle: .module)
            } else {
                noun
            }
        }
    }

    /// "7 日新增，对比上 7 天".
    static func against(_ window: AskWindow, range: AskRange, _ label: String) -> String {
        switch window {
        case .today: return String(localized: "\(label)，对比昨天此时", bundle: .module)
        case .yesterday: return String(localized: "\(label)，对比前一天", bundle: .module)
        case .thisMonth: return String(localized: "\(label)，对比上月同期", bundle: .module)
        case .lastMonth: return String(localized: "\(label)，对比前一个月", bundle: .module)
        case .last7, .last14, .last28, .last30:
            return String(localized: "\(label)，对比上 \(window.days!) 天", bundle: .module)
        case .custom:
            guard let from = range.from, let to = range.to else { return label }
            return String(localized: "\(label)，对比上 \(from.days(through: to)) 天", bundle: .module)
        }
    }

    /// "7 日新增，按平台拆"; nil without a breakdown. The label leads, as in "7 日新增，对比上 7 天", so a label that
    /// starts with a number or a platform's name needs no space set before it.
    static func split(_ breakdown: AskBreakdown, _ label: String) -> String? {
        switch breakdown {
        case .none: nil
        case .platform: String(localized: "\(label)，按平台拆", bundle: .module)
        case .appVersion: String(localized: "\(label)，按版本拆", bundle: .module)
        case .country: String(localized: "\(label)，按国家拆", bundle: .module)
        case .product: String(localized: "\(label)，按产品拆", bundle: .module)
        }
    }

    /// "Android 每天新增": a metric on one platform.
    static func on(_ platform: String?, project: Project?, _ label: String) -> String {
        guard let platform else { return label }
        let name = project.map { AskOutput.platformName(platform, in: $0) } ?? platform
        return String(localized: "\(name) \(label)", bundle: .module)
    }

    /// "11/26", a day as the person writes it.
    static func day(_ day: AskDay) -> String {
        let utc = TimeZone(identifier: "UTC")!
        return Format.day(day.start(in: utc), in: utc)
    }
}
