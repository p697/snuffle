import Foundation

/// A service Snuffle reads from, by the id its connector goes by. Open, so a connector is added without touching the
/// others. The raw value is kept in saved projects, caches and settings: it never changes once shipped.
public struct ConnectorID: RawRepresentable, Hashable, Sendable, Identifiable, Codable, CodingKeyRepresentable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var id: String { rawValue }

    /// Its connector; nil for an id this build does not know.
    public var connector: (any Connector)? { Connectors[self] }

    /// The service's name as it writes it; the id for one this build does not know.
    public var displayName: String { connector?.name ?? rawValue }
}

/// One service Snuffle connects to. Each lives in its own folder under `Connectors/`: what it is (here), how its
/// credential is renewed, and what it reads. Whatever lists, reads or describes sources goes through `Connectors`,
/// so a new service is a folder and a line in `Connectors.all`.
public protocol Connector: Sendable {
    var id: ConnectorID { get }
    /// The service's own name, never translated.
    var name: String { get }
    /// What a project gets from it, in a few words.
    var purpose: String { get }
    /// Its name in analytics and in 问问's protocol (`server/PROTOCOL.md`).
    var wireName: String { get }
    var logo: ConnectorLogo { get }
    /// What 问问's model is sent from it, in a line, as the privacy page says: on the connection's page.
    var sendsToModel: String { get }
    /// What Snuffle can change there, each time only once the person confirms it; nil when it only reads.
    var writes: String? { get }
    /// A fresh OAuth token for `token`. Connectors that sign in with OAuth implement it; the rest never get one.
    func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken
    /// Undoes what reading the connector set up in `project` beyond its links, once they are gone: the counting
    /// that relied on it goes back to what the project can still read.
    func unbound(_ project: inout Project)
}

extension Connector {
    public var writes: String? { nil }

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        throw SourceError.unauthorized(id)
    }

    public func unbound(_ project: inout Project) {}
}

/// The service's mark in the app's asset catalog.
public struct ConnectorLogo: Sendable, Hashable {
    public var asset: String
    /// Already a rounded square, drawn edge to edge; other marks sit on a white tile.
    public var isSquare: Bool
    /// How much of the tile the mark fills.
    public var scale: Double

    public init(asset: String, isSquare: Bool = false, scale: Double = 1) {
        self.asset = asset
        self.isSquare = isSquare
        self.scale = scale
    }
}

public enum Connectors {
    /// Every connector, in the order sources are listed and read.
    public static let all: [any Connector] = [PostHogConnector(), RevenueCatConnector(), AppStoreConnector(), GooglePlayConnector()]
        // GitHub joins once Snuffle's GitHub App is registered: until then nothing could sign in to it. The change
        // that fills its client id drops the condition and adds GitHub to the privacy page, the terms and the site.
        + (GitHubConnector.isAvailable ? [GitHubConnector()] : [])

    private static let byId: [ConnectorID: any Connector] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static subscript(id: ConnectorID) -> (any Connector)? { byId[id] }

    public static var ids: [ConnectorID] { all.map(\.id) }

    /// `ids` in registry order, unknown ones last.
    public static func ordered(_ ids: some Sequence<ConnectorID>) -> [ConnectorID] {
        let rank = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element.id, $0.offset) })
        return Set(ids).sorted { (rank[$0] ?? .max, $0.rawValue) < (rank[$1] ?? .max, $1.rawValue) }
    }
}
