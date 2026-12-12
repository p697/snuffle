import Foundation

/// Stripe Search expands a count of at most 10,000 without enumerating customers or subscription items.
public struct StripeSubscriptions: Hashable, Sendable {
    public var active: Int
    public var trialing: Int
    public var readAt: Date

    static let limit = 10_000
    static let sample = Self(active: 8, trialing: 2, readAt: .distantPast)

    public static func text(_ count: Int) -> String {
        Format.number(count) + (count >= limit ? "+" : "")
    }
}

extension StripeClient {
    enum Status: String, CaseIterable, Sendable {
        case active, trialing, unpaid, canceled, incomplete, paused
        case pastDue = "past_due"
        case incompleteExpired = "incomplete_expired"
    }

    func subscriptionCount(_ status: Status) async throws -> Int {
        struct Matches: Decodable { let total_count: Int }
        let query = [URLQueryItem(name: "query", value: "status:'\(status.rawValue)'"),
                     URLQueryItem(name: "limit", value: "1"), URLQueryItem(name: "expand[]", value: "total_count")]
        let matches = try await http.decode(Matches.self, request("subscriptions/search", query), connector: .stripe)
        return matches.total_count
    }

    func subscriptions(at now: Date) async throws -> StripeSubscriptions {
        async let active = subscriptionCount(.active)
        async let trialing = subscriptionCount(.trialing)
        return try await StripeSubscriptions(active: active, trialing: trialing, readAt: now)
    }
}

extension StripeConnector: ReadsNumbers {
    public var numbers: [NumberSpec] {
        [(Self.active, String(localized: "有效订阅数", bundle: .module)), (Self.trials, Metric.activeTrials.title)].map { key, title in
            NumberSpec(id: key, connector: id, shelf: .revenue, hourly: true, cap: StripeSubscriptions.limit,
                       title: title, detail: { _ in "Stripe · " + title })
        }
    }

    private static let active = "stripe.active_subscriptions"
    private static let trials = "stripe.trialing_subscriptions"

    private func readings(_ counts: StripeSubscriptions, request: NumberRequest) -> NumberValues {
        let readings = [Self.active: Reading(Double(counts.active)), Self.trials: Reading(Double(counts.trialing))]
        var result = NumberValues()
        for (link, wanted) in request.links { result.links[link.id] = readings.filter { wanted.contains($0.key) } }
        return result
    }

    public func read(_ request: NumberRequest, context: NumberContext) async throws -> NumberValues {
        guard let id = request.connectionId, case .token(let token) = try await context.tokens.credential(id, for: .stripe) else {
            throw SourceError.missingCredential(.stripe)
        }
        let counts = try await StripeClient(key: token.value, http: context.http).subscriptions(at: context.now)
        return readings(counts, request: request)
    }

    public func demo(_ request: NumberRequest, at now: Date) -> NumberValues { readings(.sample, request: request) }
}

struct StripeSubscriptionsTool: SourceTool {
    let name = "stripe_subscriptions"
    let summary = "Count Stripe subscriptions by status (including past_due). Without status, active and trialing. Search results can lag and counts cap at 10,000. Requires Subscriptions read permission."
    let parameters = [ToolParameter("status", ToolParameter.string("Stripe subscription status.", values: StripeClient.Status.allCases.map(\.rawValue)))]
    let shapes: [ToolResultShape] = [.numbers]
    let doc = ToolDoc(arguments: "`project`, optional `status`", result: "Count for the requested Stripe status, or active and trialing. Search can lag; counts cap at 10,000.")
    func offered(to project: Project) -> Bool { project.stripe != nil }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> StripeClient.Status? {
        try read.has("status") ? read.choice("status", StripeClient.Status.self, default: nil) : nil
    }
    func title(_ arguments: StripeClient.Status?, project: Project?) -> String { "Stripe · " + String(localized: "订阅", bundle: .module) }
    func source(_ arguments: StripeClient.Status?, project: Project?) -> ConnectorID? { .stripe }
    func live(_ arguments: StripeClient.Status?, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        do {
            let client = try await provider.stripe(project)
            if let arguments { return output(arguments, count: try await client.subscriptionCount(arguments)) }
            return output(try await client.subscriptions(at: provider.now()))
        }
        catch { return AskRun.failed(.stripe, error) }
    }
    func demo(_ arguments: StripeClient.Status?, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        guard project.stripe != nil else { return AskRun.notAvailable(.stripe, "Connect Stripe to this project.") }
        guard let arguments else { return output(.sample) }
        let counts: [StripeClient.Status: Int] = [.active: StripeSubscriptions.sample.active, .trialing: StripeSubscriptions.sample.trialing, .pastDue: 3]
        return output(arguments, count: counts[arguments] ?? 0)
    }

    private func output(_ status: StripeClient.Status, count: Int) -> AskOutcome {
        AskOutcome(json: .obj([
            "status": .string(status.rawValue), "count": .int(count), "countCap": .int(StripeSubscriptions.limit),
            "definition": status == .pastDue
                ? "Overdue payment snapshot. Recovery is possible. Retry settings, final status and churn are unknown from this count."
                : nil
        ]), source: .stripe)
    }

    private func output(_ counts: StripeSubscriptions) -> AskOutcome {
        AskOutcome(json: .obj(["active": .int(counts.active), "trialing": .int(counts.trialing), "countCap": .int(StripeSubscriptions.limit)]), source: .stripe)
    }
}
