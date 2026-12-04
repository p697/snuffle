import Foundation

/// One kind of thing waiting for the person in 待你处理, across their projects and connections: reviews to answer, PRs
/// waiting for their review. Only what they can act on counts: reviews from a store read without a key cannot be
/// answered, and analytics or revenue never wait for anyone.
public struct ToDo: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Store reviews waiting for a reply (`RefreshCache.waitsForReply`), answered on the 商店 tab.
        case reviews
        /// A number a connection reads for the person (`NumberSpec.Owner.person`), such as an inbox.
        case number(id: String, connection: UUID)
    }

    public var kind: Kind
    public var title: String
    /// The services it comes from, in registry order: both stores for reviews.
    public var connectors: [ConnectorID]
    /// How many wait; zero once all are done.
    public var count: Int
    /// `count` as it reads ("250+").
    public var text: String
    /// Of those, how many came in since the person last looked: reviews not seen on the 商店 tab, or how much a
    /// number rose since the refresh before.
    public var new: Int
    /// Where a number's cell opens on the service (`NumberSpec.link(for:)`); nil for reviews, answered on 商店.
    public var link: URL?

    public init(kind: Kind, title: String, connectors: [ConnectorID], count: Int, text: String? = nil, new: Int = 0, link: URL? = nil) {
        self.kind = kind
        self.title = title
        self.connectors = connectors
        self.count = count
        self.text = text ?? Format.number(count)
        self.new = min(new, count)
        self.link = link
    }

    public var id: String {
        switch kind {
        case .reviews: "reviews"
        case .number(let id, let connection): "\(id)|\(connection.uuidString)"
        }
    }

    public var isDone: Bool { count == 0 }
}

public enum ToDos {
    /// More would not read at a glance.
    public static let limit = 6

    /// What waits for the person, one cell per kind, in a steady order so a cell stays where the eye left it: those
    /// with something waiting first, done ones after, each in registry order. Empty when nothing connected can give
    /// the person something to do (someone who reads only PostHog), so 总览 shows no card at all.
    ///
    /// `projects`: those refreshed, so reviews of a project locked on the free plan are left out.
    /// `connections`: the person's, whose own numbers (`NumberSpec.Owner.person`) are in `cache.readings`.
    public static func list(projects: [Project], connections: [Connection], cache: RefreshCache, now: Date) -> [ToDo] {
        var list: [(rank: Int, todo: ToDo)] = []
        let rank = Dictionary(uniqueKeysWithValues: Connectors.ids.enumerated().map { ($0.element, $0.offset) })

        let answering = projects.filter(\.answersReviews)
        if !answering.isEmpty {
            let waiting = answering.flatMap { cache.waitingForReply($0.id, at: now) }
            let stores = Connectors.ordered(answering.flatMap { project in [ConnectorID.appStore, .googlePlay].filter { project.answers($0) } })
            list.append((rank[stores[0]] ?? .max, ToDo(
                kind: .reviews, title: String(localized: "待回复评论", bundle: .module), connectors: stores,
                count: waiting.count, new: waiting.count(where: { !cache.seenReviews.contains($0.id) })
            )))
        }

        for connection in connections {
            guard let reader = Connectors[connection.connector] as? any ReadsNumbers else { continue }
            let readings = cache.readings.personal(connection.id)
            // Two accounts on one service tell their cells apart by account.
            let twin = connections.contains { $0.id != connection.id && $0.connector == connection.connector }
            for spec in reader.numbers where spec.owner == .person {
                // Not read yet: no cell until there is something true to show.
                guard let reading = readings[spec.id] else { continue }
                let count = max(0, Int(reading.value.rounded()))
                list.append((rank[connection.connector] ?? .max, ToDo(
                    kind: .number(id: spec.id, connection: connection.id),
                    title: twin ? "\(spec.title) · \(connection.title)" : spec.title,
                    connectors: [connection.connector], count: count, text: spec.format(Double(count)),
                    new: reading.previous.map { max(0, count - Int($0.rounded())) } ?? 0,
                    link: spec.link(for: connection)
                )))
            }
        }

        let ordered = list.enumerated().sorted { a, b in
            (a.element.todo.isDone ? 1 : 0, a.element.rank, a.offset) < (b.element.todo.isDone ? 1 : 0, b.element.rank, b.offset)
        }
        return Array(ordered.map(\.element.todo).prefix(limit))
    }
}

extension Project {
    /// Whether reviews on `store` can be answered from Snuffle: Google Play always, the App Store with a key.
    public func answers(_ store: ConnectorID) -> Bool {
        switch store {
        case .appStore: appStore?.hasKey == true
        case .googlePlay: googlePlay != nil
        default: false
        }
    }
}
