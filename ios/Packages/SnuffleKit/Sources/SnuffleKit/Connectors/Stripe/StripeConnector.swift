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
    public var sendsToModel: String { String(localized: "收入和订单汇总", bundle: .module) }

    public func unbound(_ project: inout Project) {
        if project.metrics.revenue == .stripe { project.metrics.revenue = .none }
    }
}

extension Project {
    public var stripe: SourceLink? { link(.stripe) }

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
