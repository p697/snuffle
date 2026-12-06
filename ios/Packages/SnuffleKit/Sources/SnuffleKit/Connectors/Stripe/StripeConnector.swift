import Foundation

extension ConnectorID {
    public static let stripe = ConnectorID(rawValue: "stripe")
}

public struct StripeConnector: Connector {
    public init() {}

    public let id = ConnectorID.stripe
    public let name = "Stripe"
    public let wireName = "stripe"
    public let logo = ConnectorLogo(asset: "logo-stripe", isSquare: true)
    public var purpose: String { String(localized: "收入和订单", bundle: .module) }
    public var sendsToModel: String { String(localized: "收入、订单和订阅的汇总，不含任何一个客户", bundle: .module) }

    public func unbound(_ project: inout Project) {
        if project.metrics.revenue == .stripe { project.metrics.revenue = .none }
    }
}

extension Project {
    public var stripe: SourceLink? { link(.stripe) }

    public var stripeRevenueLink: SourceLink? { metrics.revenue == .stripe ? stripe : nil }

    /// Open the linked account in the same Stripe environment as the read.
    public var stripeDashboard: URL? {
        guard let parts = stripe?.resourceId.split(separator: ":", maxSplits: 1), parts.count == 2,
              ["live", "test"].contains(parts[0]), parts[1].hasPrefix("acct_") else { return nil }
        let account = URL(string: "https://dashboard.stripe.com")!.appendingPathComponent(String(parts[1]))
        return parts[0] == "test" ? account.appendingPathComponent("test") : account
    }

    public var revenueConnector: ConnectorID? {
        switch metrics.revenue {
        case .none: nil
        case .posthogEvent: .posthog
        case .revenueCat: .revenueCat
        case .stripe: .stripe
        }
    }

    public var revenueCurrency: String {
        switch metrics.revenue {
        case .stripe: stripe?.details["currency"]?.string ?? "USD"
        case .posthogEvent: posthog?.baseCurrency ?? "USD"
        default: "USD"
        }
    }
}

extension LiveProvider {
    func stripe(_ project: Project) async throws -> StripeClient {
        guard let id = project.stripe?.connectionId,
              case .token(let key) = try await tokens.credential(id, for: .stripe) else {
            throw SourceError.missingCredential(.stripe)
        }
        return StripeClient(key: key.value, http: http)
    }
}
