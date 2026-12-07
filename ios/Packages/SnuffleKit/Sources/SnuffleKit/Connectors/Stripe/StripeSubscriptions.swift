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
    func subscriptions(at now: Date) async throws -> StripeSubscriptions {
        struct Matches: Decodable { let total_count: Int }
        func count(_ status: String) async throws -> Int {
            let query = [URLQueryItem(name: "query", value: "status:'\(status)'"),
                         URLQueryItem(name: "limit", value: "1"), URLQueryItem(name: "expand[]", value: "total_count")]
            let matches = try await http.decode(Matches.self, request("subscriptions/search", query), connector: .stripe)
            return matches.total_count
        }
        async let active = count("active")
        async let trialing = count("trialing")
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
    let summary = "Current counts of active and trialing Stripe subscriptions. Search results can lag and counts cap at 10,000. Requires Subscriptions read permission."
    let parameters: [ToolParameter] = []
    let shapes: [ToolResultShape] = [.numbers]
    let doc = ToolDoc(arguments: "`project`", result: "Current active and trialing Stripe subscription counts, each capped at 10,000.")
    func offered(to project: Project) -> Bool { project.stripe != nil }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) {}
    func title(_ arguments: Void, project: Project?) -> String { "Stripe · " + String(localized: "订阅", bundle: .module) }
    func source(_ arguments: Void, project: Project?) -> ConnectorID? { .stripe }
    func live(_ arguments: Void, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        do { return output(try await provider.stripe(project).subscriptions(at: provider.now())) }
        catch { return AskRun.failed(.stripe, error) }
    }
    func demo(_ arguments: Void, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome { output(.sample) }

    private func output(_ counts: StripeSubscriptions) -> AskOutcome {
        AskOutcome(json: .obj(["active": .int(counts.active), "trialing": .int(counts.trialing), "countCap": .int(StripeSubscriptions.limit)]), source: .stripe)
    }
}
