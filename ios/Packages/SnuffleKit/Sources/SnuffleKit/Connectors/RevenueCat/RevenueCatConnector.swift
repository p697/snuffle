import Foundation

extension ConnectorID {
    public static let revenueCat = ConnectorID(rawValue: "revenueCat")
}

/// RevenueCat: revenue, subscriptions and MRR, read with a secret key that belongs to one RevenueCat project.
public struct RevenueCatConnector: Connector {
    public let id = ConnectorID.revenueCat
    public let name = "RevenueCat"
    public var purpose: String { String(localized: "收入、订阅和 MRR", bundle: .module) }
    public let wireName = "revenuecat"
    public var sendsToModel: String { String(localized: "收入、订单和订阅的汇总，不含任何一个客户", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-revenuecat", isSquare: true)

    public init() {}

    /// Revenue counted by RevenueCat stops being counted rather than counting nothing.
    public func unbound(_ project: inout Project) {
        if project.metrics.revenue == .revenueCat { project.metrics.revenue = .none }
    }
}

/// The RevenueCat project a project reads.
public struct RevenueCatLink: Hashable, Sendable {
    public var connectionId: UUID
    public var projectId: String
    public var projectName: String

    public init(connectionId: UUID, projectId: String, projectName: String) {
        self.connectionId = connectionId
        self.projectId = projectId
        self.projectName = projectName
    }

    init?(_ link: SourceLink) {
        guard let connectionId = link.connectionId else { return nil }
        self.init(connectionId: connectionId, projectId: link.resourceId, projectName: link.name)
    }

    public var sourceLink: SourceLink {
        SourceLink(connector: .revenueCat, connectionId: connectionId, resourceId: projectId, name: projectName)
    }
}

extension Project {
    public var revenueCat: RevenueCatLink? {
        get { link(.revenueCat).flatMap(RevenueCatLink.init) }
        set { setLink(.revenueCat, newValue?.sourceLink) }
    }
}

extension TokenBroker {
    public func revenueCatKey(_ connectionId: UUID) throws -> String {
        guard case .token(let key) = try credential(connectionId, for: .revenueCat) else { throw SourceError.missingCredential(.revenueCat) }
        return key.value
    }
}
