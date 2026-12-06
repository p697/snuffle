import Foundation

/// A signed-in account or a key on one service. Its secret lives in the Keychain under its id (`Credential`), never here.
public struct Connection: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var connector: ConnectorID
    /// What the person recognises: an email, a team name, a key name.
    public var title: String
    /// One line of context, e.g. "美国区" or "密钥 S59L…".
    public var subtitle: String
    public var createdAt: Date
    /// Where the account's pages are on the service, for links that depend on it (a Linear workspace's).
    public var home: URL?
    /// Stable service identity for credentials whose display name can change.
    public var accountRef: String?

    public init(id: UUID = UUID(), connector: ConnectorID, title: String, subtitle: String, createdAt: Date = .now, home: URL? = nil, accountRef: String? = nil) {
        self.id = id
        self.connector = connector
        self.title = title
        self.subtitle = subtitle
        self.createdAt = createdAt
        self.home = home
        self.accountRef = accountRef
    }
}

extension Connection {
    public func matches(_ other: Connection) -> Bool {
        guard connector == other.connector else { return false }
        if accountRef != nil || other.accountRef != nil { return accountRef == other.accountRef }
        return title == other.title && subtitle == other.subtitle
    }
}

/// What one project reads on one service: a resource there (a PostHog project, an app, a repository), through one of
/// the person's connections. A project binds any number of resources, each once.
public struct SourceLink: Codable, Hashable, Sendable, Identifiable {
    public var connector: ConnectorID
    /// The connection it is read with; nil for what is read without signing in (an App Store app found by search).
    public var connectionId: UUID?
    /// The resource's id on the service, as the service writes it.
    public var resourceId: String
    /// Its name there, to recognise it by.
    public var name: String
    /// What the connector keeps about the resource besides, by key (a PostHog project's time zone).
    public var details: [String: JSONValue]

    public init(connector: ConnectorID, connectionId: UUID?, resourceId: String, name: String, details: [String: JSONValue] = [:]) {
        self.connector = connector
        self.connectionId = connectionId
        self.resourceId = resourceId
        self.name = name
        self.details = details
    }

    public var id: String { "\(connector.rawValue):\(resourceId)" }

    enum CodingKeys: String, CodingKey { case connector, connectionId, resourceId, name, details }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connector = try container.decode(ConnectorID.self, forKey: .connector)
        connectionId = try container.decodeIfPresent(UUID.self, forKey: .connectionId)
        resourceId = try container.decode(String.self, forKey: .resourceId)
        name = try container.decode(String.self, forKey: .name)
        details = try container.decodeIfPresent([String: JSONValue].self, forKey: .details) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(connector, forKey: .connector)
        try container.encodeIfPresent(connectionId, forKey: .connectionId)
        try container.encode(resourceId, forKey: .resourceId)
        try container.encode(name, forKey: .name)
        if !details.isEmpty { try container.encode(details, forKey: .details) }
    }
}

extension Project {
    /// The services this project reads, in registry order.
    public var connectors: [ConnectorID] { Connectors.ordered(links.map(\.connector)) }

    /// Every connection this project reads with, so removing one can tell which projects it breaks.
    public var connectionIds: Set<UUID> { Set(links.compactMap(\.connectionId)) }

    public func links(_ connector: ConnectorID) -> [SourceLink] {
        links.filter { $0.connector == connector }
    }

    /// The first resource this project reads on `connector`.
    public func link(_ connector: ConnectorID) -> SourceLink? {
        links.first { $0.connector == connector }
    }

    /// Reads `link` instead of whatever it read on that connector; nil reads nothing there.
    public mutating func setLink(_ connector: ConnectorID, _ link: SourceLink?) {
        if let index = links.firstIndex(where: { $0.connector == connector }) {
            links.removeAll { $0.connector == connector }
            if let link { links.insert(link, at: index) }
        } else if let link {
            links.append(link)
        }
    }

    /// What this project reads on `connector`, by the service's own id; nil when it reads nothing there.
    public func linkId(_ connector: ConnectorID) -> String? {
        link(connector)?.resourceId
    }

    /// What this project reads on `connector`, by name; nil when it reads nothing there.
    public func linkName(_ connector: ConnectorID) -> String? {
        link(connector)?.name
    }

    /// Stops reading `connector`, undoing the counting that relied on it.
    public mutating func unlink(_ connector: ConnectorID) {
        links.removeAll { $0.connector == connector }
        connector.connector?.unbound(&self)
    }

    /// Stops reading what it read with a connection that is going away; a service left with nothing to read is
    /// unlinked (`unlink`).
    public mutating func unlink(connection id: UUID) {
        let lost = Set(links.filter { $0.connectionId == id }.map(\.connector))
        links.removeAll { $0.connectionId == id }
        for connector in lost where link(connector) == nil { connector.connector?.unbound(&self) }
    }
}
