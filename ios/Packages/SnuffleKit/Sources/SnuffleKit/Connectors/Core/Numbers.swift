import Foundation

/// A number a connector reads (`ReadsNumbers`): about a product, from what the product links on the service, or about
/// the person, from the connection itself (the reviews and the inbox waiting on them). Its id is kept in card layouts,
/// caches and widget configurations, so it never changes once shipped; new ones start with the connector's id.
public struct NumberSpec: Sendable, Identifiable {
    public enum Owner: Sendable { case product, person }
    public enum Unit: Sendable { case count, money, rate, rating }
    /// Which way is good: a rise of a number that should fall is marked, never celebrated.
    public enum Better: Sendable { case up, down }
    /// Where the card editor lists it.
    public enum Shelf: String, Sendable, CaseIterable { case users, revenue, store, code, work }

    public let id: String
    public let connector: ConnectorID
    public let owner: Owner
    public let shelf: Shelf
    public let unit: Unit
    public let better: Better
    /// Read at most once an hour (`Metric.hourlyInterval`): a number the service itself recalculates now and then.
    public let hourly: Bool
    public let reference: Metric.Reference?
    /// A line past which the number is marked (`Metric.Reference.threshold`).
    public let threshold: Double?
    /// Counted up to this many and no further, so a read stays one request; at it the number shows as "250+".
    public let cap: Int?
    public let rise: Metric.Rise
    /// The short name on cards, pills and widgets.
    public let title: String
    /// Where the person deals with what it counts, on the service: a person's number opens it from 待你处理. A relative
    /// one is a page of the connection's `home` (`link(for:)`).
    public let link: URL?
    private let explain: @Sendable (Project) -> String
    private let reads: @Sendable (Project) -> Bool

    /// `reads`: whether a project has what the number is read from; by default, anything linked on the connector.
    public init(
        id: String, connector: ConnectorID, owner: Owner = .product, shelf: Shelf, unit: Unit = .count, better: Better = .up, hourly: Bool = false,
        reference: Metric.Reference? = nil, threshold: Double? = nil, cap: Int? = nil, rise: Metric.Rise? = nil, title: String, link: URL? = nil,
        detail: @escaping @Sendable (Project) -> String, reads: (@Sendable (Project) -> Bool)? = nil
    ) {
        self.id = id
        self.connector = connector
        self.owner = owner
        self.shelf = shelf
        self.unit = unit
        self.better = better
        self.hourly = hourly
        self.reference = reference
        self.threshold = threshold
        self.cap = cap
        self.rise = rise ?? (better == .up ? .celebrate : .note)
        self.title = title
        self.link = link
        self.explain = detail
        self.reads = reads ?? { !$0.links(connector).isEmpty }
    }

    /// `link` for the person's number read through `connection`; nil when it is relative and the connection has no home.
    public func link(for connection: Connection) -> URL? {
        guard let link else { return nil }
        if link.scheme != nil { return link }
        return connection.home.flatMap { URL(string: link.relativeString, relativeTo: $0)?.absoluteURL }
    }

    /// What it counts in `project`, in a line: under it in the card editor and on its definition.
    public func detail(in project: Project) -> String { explain(project) }

    /// Whether `project` has what this number is read from. A person's number belongs to no project.
    public func isRead(in project: Project) -> Bool {
        owner == .product && reads(project)
    }

    /// The number as shown: dollars, "1.09%" with two decimals as Play Console shows rates, "4.7", or a count with
    /// "+" at its cap.
    public func format(_ value: Double) -> String {
        switch unit {
        case .money: return Format.money(value)
        case .rate: return Format.rate(value)
        case .rating: return Format.rating(value)
        case .count:
            let count = Int(value.rounded())
            if let cap, count >= cap { return Format.number(cap) + "+" }
            return Format.number(count)
        }
    }
}

/// A connector that reads numbers. Everything else (when they are due, batching, failures, keeping them, demo mode)
/// is the kernel's: a connector says what it can read and reads it.
public protocol ReadsNumbers: Connector {
    /// Every number it reads, in the order the card editor lists them.
    var numbers: [NumberSpec] { get }
    /// What a project's card shows from it once the project reads it (`CardLayout.standard`): none by default.
    var cardRow: [String] { get }
    /// Reads `request` through its one connection (or none, for public data), every link at once where the service
    /// allows. Throws when the connection could not be read at all; a number with nothing to show is left out.
    func read(_ request: NumberRequest, context: NumberContext) async throws -> NumberValues
    /// Demo mode's numbers for `request` at `now`: the same for the same day, so cards and widgets agree.
    func demo(_ request: NumberRequest, at now: Date) -> NumberValues
}

extension ReadsNumbers {
    public var cardRow: [String] { [] }
}

/// What reading through one connection takes.
public struct NumberContext: Sendable {
    public var http: HTTPClient
    public var tokens: TokenBroker
    public var now: Date

    public init(http: HTTPClient, tokens: TokenBroker, now: Date) {
        self.http = http
        self.tokens = tokens
        self.now = now
    }
}

/// The numbers wanted through one connection in one refresh: each link's, and the person's.
public struct NumberRequest: Sendable, Hashable {
    public var connector: ConnectorID
    /// Nil for public data, such as the App Store's ratings.
    public var connectionId: UUID?
    /// Each link and the numbers wanted from it.
    public var links: [SourceLink: Set<String>]
    public var personal: Set<String>

    public init(connector: ConnectorID, connectionId: UUID?, links: [SourceLink: Set<String>] = [:], personal: Set<String> = []) {
        self.connector = connector
        self.connectionId = connectionId
        self.links = links
        self.personal = personal
    }

    /// Which connection it reads, as `ReadingStore` keeps its failures.
    public var key: String { Self.key(connector, connectionId) }

    static func key(_ connector: ConnectorID, _ connectionId: UUID?) -> String {
        connector.rawValue + ":" + (connectionId?.uuidString ?? "public")
    }

    public var isEmpty: Bool { links.values.allSatisfy(\.isEmpty) && personal.isEmpty }

    /// Reads each link on its own, all at once, for services with no batch read: a link that fails is left out, so it
    /// keeps its numbers, and the whole read fails only when every link did.
    public func eachLink(_ read: @escaping @Sendable (SourceLink, Set<String>) async throws -> [String: Reading]) async throws -> NumberValues {
        try await withThrowingTaskGroup(of: (String, Result<[String: Reading], Error>).self) { group in
            for (link, wanted) in links {
                group.addTask {
                    do { return (link.id, .success(try await read(link, wanted))) } catch { return (link.id, .failure(error)) }
                }
            }
            var values = NumberValues()
            var firstError: Error?
            for try await (id, result) in group {
                switch result {
                case .success(let read): values.links[id] = read
                case .failure(let error): firstError = firstError ?? error
                }
            }
            if values.links.isEmpty, let firstError { throw firstError }
            return values
        }
    }
}

/// One number as read, with what it is set against when the service tells (`Metric.Reference`).
public struct Reading: Codable, Hashable, Sendable {
    public var value: Double
    public var previous: Double?

    public init(_ value: Double, previous: Double? = nil) {
        self.value = value
        self.previous = previous
    }
}

/// What a connector read for a `NumberRequest`: by link id (`SourceLink.id`) and number id, and the person's.
public struct NumberValues: Sendable, Equatable {
    public var links: [String: [String: Reading]]
    public var personal: [String: Reading]

    public init(links: [String: [String: Reading]] = [:], personal: [String: Reading] = [:]) {
        self.links = links
        self.personal = personal
    }
}

extension Connectors {
    /// The connectors that read numbers, in registry order.
    public static var readers: [any ReadsNumbers] { all.compactMap { $0 as? any ReadsNumbers } }

    private static let numbersById: [String: NumberSpec] = Dictionary(readers.flatMap(\.numbers).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    /// The number with `id`; nil for one this build does not know.
    public static func number(_ id: String) -> NumberSpec? { numbersById[id] }

    /// Every number connectors read, in registry order.
    public static var numbers: [NumberSpec] { readers.flatMap(\.numbers) }
}
