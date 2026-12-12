import Foundation

/// One kind of thing waiting for the person in 待你处理, across their projects and connections: reviews to answer, PRs
/// waiting for their review. Only what they can act on counts: reviews from a store read without a key cannot be
/// answered, and analytics or revenue never wait for anyone.
public struct ToDo: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Store reviews waiting for a reply (`RefreshCache.waitsForReply`), answered on the 商店 tab: every project's,
        /// or (`project`) one project's.
        case reviews(project: UUID?)
        /// A number a connection reads for the person (`NumberSpec.Owner.person`), such as an inbox.
        case number(id: String, connection: UUID)
    }

    public var kind: Kind
    /// What waits: the person's name for it (`ToDoLayout.names`) or the standard one.
    public var title: String
    /// Whose it is, where the title alone would not say: the account when two share a service, the project of one
    /// project's reviews. Nil once the person named the cell.
    public var source: String?
    /// The services it comes from, in registry order: both stores for reviews.
    public var connectors: [ConnectorID]
    /// How many wait; zero once all are done.
    public var count: Int
    /// `count` as it reads ("250+").
    public var text: String
    /// Of those, how many came in since the person last looked: reviews not seen on the 商店 tab, or how much a
    /// number rose since the refresh before.
    public var new: Int
    /// Latest outstanding arrival, for the inbox badge only. Opening the inbox never marks store reviews read.
    public var newestReview: Date?
    public var arrival: Date? {
        guard new > 0, failure == nil else { return nil }
        return newestReview ?? readAt
    }
    /// Where a number's cell opens on the service (`NumberSpec.link(for:)`); nil for reviews, answered on 商店.
    public var link: URL?
    /// On the card unless the person takes it off: false for what only splits one of the others (one project's
    /// reviews), offered under 可以加.
    public var standard: Bool
    /// Why a number's last read failed, so `count` is the one before; nil once it reads again, and for reviews.
    public var failure: SourceFailure?
    /// When a number was last read.
    public var readAt: Date?

    public init(
        kind: Kind, title: String, source: String? = nil, connectors: [ConnectorID], count: Int, text: String? = nil,
        new: Int = 0, newestReview: Date? = nil, link: URL? = nil, standard: Bool = true, failure: SourceFailure? = nil, readAt: Date? = nil
    ) {
        self.kind = kind
        self.title = title
        self.source = source
        self.connectors = connectors
        self.count = count
        self.text = text ?? Format.number(count)
        self.new = min(new, count)
        self.newestReview = newestReview
        self.link = link
        self.standard = standard
        self.failure = failure
        self.readAt = readAt
    }

    /// Kept in `ToDoLayout`, so it stays the same across launches.
    public var id: String {
        switch kind {
        case .reviews(nil): "reviews"
        case .reviews(let project?): "reviews|\(project.uuidString)"
        case .number(let id, let connection): "\(id)|\(connection.uuidString)"
        }
    }

    public var isDone: Bool { count == 0 }
}

public enum ToDos {
    /// Everything that could be a cell of 待你处理, in standard order: by service in registry order, a project's own
    /// reviews right after every project's. Empty when nothing connected can give the person something to do (someone
    /// who reads only PostHog), so 总览 shows no card at all. `ToDoLayout.arrange` makes the card from it.
    ///
    /// `projects`: those refreshed, so reviews of a project locked on the free plan are left out.
    /// `connections`: the person's, whose own numbers (`NumberSpec.Owner.person`) are in `cache.readings`.
    public static func list(projects: [Project], connections: [Connection], cache: RefreshCache, now: Date) -> [ToDo] {
        var list: [(rank: Int, todo: ToDo)] = []
        let rank = Dictionary(uniqueKeysWithValues: Connectors.ids.enumerated().map { ($0.element, $0.offset) })
        let title = String(localized: "待回复评论", bundle: .module)

        let answering = projects.filter(\.answersReviews)
        func stores(_ projects: [Project]) -> [ConnectorID] {
            Connectors.ordered(projects.flatMap { project in [ConnectorID.appStore, .googlePlay].filter { project.answers($0) } })
        }
        func reviews(_ project: Project?) -> (count: Int, new: Int, latest: Date?) {
            let waiting = (project.map { [$0] } ?? answering).flatMap { cache.waitingForReply($0.id, at: now) }
            var unread = 0
            var latest: Date?
            for review in waiting where !cache.seenReviews.contains(review.id) {
                unread += 1
                latest = max(latest ?? review.createdAt, review.createdAt)
            }
            return (waiting.count, unread, latest)
        }
        if !answering.isEmpty {
            let all = stores(answering)
            let waiting = reviews(nil)
            list.append((rank[all[0]] ?? .max, ToDo(kind: .reviews(project: nil), title: title, connectors: all, count: waiting.count, new: waiting.new, newestReview: waiting.latest)))
            // One project's own only splits the others' when there are others.
            if answering.count > 1 {
                for project in answering {
                    let own = stores([project])
                    let waiting = reviews(project)
                    list.append((rank[all[0]] ?? .max, ToDo(
                        kind: .reviews(project: project.id), title: title, source: project.name, connectors: own,
                        count: waiting.count, new: waiting.new, newestReview: waiting.latest, standard: false
                    )))
                }
            }
        }

        for connection in connections {
            guard let reader = Connectors[connection.connector] as? any ReadsNumbers else { continue }
            let readings = cache.readings.personal(connection.id)
            let failure = cache.readings.failure(of: connection)
            // Two accounts on one service tell their cells apart by account.
            let twin = connections.contains { $0.id != connection.id && $0.connector == connection.connector }
            for spec in reader.numbers where spec.owner == .person {
                // Not read yet: no cell until there is something true to show.
                guard let reading = readings[spec.id] else { continue }
                let count = max(0, Int(reading.value.rounded()))
                list.append((rank[connection.connector] ?? .max, ToDo(
                    kind: .number(id: spec.id, connection: connection.id),
                    title: spec.title, source: twin ? connection.title : nil,
                    connectors: [connection.connector], count: count, text: spec.format(Double(count)),
                    new: reading.previous.map { max(0, count - Int($0.rounded())) } ?? 0,
                    link: spec.link(for: connection), failure: failure,
                    readAt: cache.readings.personal[connection.id]?[spec.id]?.readAt
                )))
            }
        }

        return list.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element.todo)
    }
}

/// How 待你处理 sits on 总览 and what it holds: the person's choices, kept with the workspace. Choices about cells
/// that are gone (a connection removed) stay harmless and come back with it.
public struct ToDoLayout: Codable, Hashable, Sendable {
    /// Under every project card (`slot`), wherever projects are added.
    public static let bottom = Int.max

    /// Taken off 总览 (长按 › 隐藏); back from 设置 › 总览.
    public var hidden: Bool
    /// How many project cards come before it: 0 is the top; past the last project, under them all.
    public var slot: Int
    /// Cells the person put in order, by `ToDo.id`; any other follows, in standard order.
    public var order: [String]
    /// Cells put on (true) or taken off (false) the card, by `ToDo.id`; any other is on when `ToDo.standard`.
    public var shown: [String: Bool]
    /// The person's names for cells, by `ToDo.id`.
    public var names: [String: String]
    /// The card leaves 总览 while nothing waits. Off, it stays with every cell ticked.
    public var foldsWhenClear: Bool

    public init(hidden: Bool = false, slot: Int = 0, order: [String] = [], shown: [String: Bool] = [:], names: [String: String] = [:], foldsWhenClear: Bool = true) {
        self.hidden = hidden
        self.slot = slot
        self.order = order
        self.shown = shown
        self.names = names
        self.foldsWhenClear = foldsWhenClear
    }

    /// Every key is optional, so a choice added later never resets the others.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = ToDoLayout()
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? standard.hidden
        slot = try container.decodeIfPresent(Int.self, forKey: .slot) ?? standard.slot
        order = try container.decodeIfPresent([String].self, forKey: .order) ?? standard.order
        shown = try container.decodeIfPresent([String: Bool].self, forKey: .shown) ?? standard.shown
        names = try container.decodeIfPresent([String: String].self, forKey: .names) ?? standard.names
        foldsWhenClear = try container.decodeIfPresent(Bool.self, forKey: .foldsWhenClear) ?? standard.foldsWhenClear
    }

    /// `all` (`ToDos.list`) split into the card's cells, in the person's order and with their names, and the ones
    /// they could add (可以加), in standard order.
    public func arrange(_ all: [ToDo]) -> (card: [ToDo], more: [ToDo]) {
        let position = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let named = all.map { todo in
            guard let name = names[todo.id] else { return todo }
            var todo = todo
            todo.title = name
            todo.source = nil
            return todo
        }
        let card = named.enumerated()
            .filter { shown[$0.element.id] ?? $0.element.standard }
            .sorted { (position[$0.element.id] ?? .max, $0.offset) < (position[$1.element.id] ?? .max, $1.offset) }
            .map(\.element)
        return (card, named.filter { !(shown[$0.id] ?? $0.standard) })
    }

    /// Whether 总览 shows the card holding `cells`: something to show, not hidden, and while it folds when clear,
    /// something waiting.
    public func shows(_ cells: [ToDo]) -> Bool {
        !hidden && !cells.isEmpty && (!foldsWhenClear || cells.contains { !$0.isDone })
    }

    /// Where the card goes among `projects` project cards.
    public func index(among projects: Int) -> Int { min(max(slot, 0), projects) }

    /// Puts the card at `index` among `projects` project cards; past the last, it stays under any added later.
    public mutating func place(at index: Int, among projects: Int) {
        slot = index >= projects ? Self.bottom : max(index, 0)
    }

    /// The card's cells now in `cells` order (编辑卡片).
    public mutating func reorder(_ cells: [ToDo]) {
        order = cells.map(\.id)
    }

    /// Puts `todo` on the card, after the others, or takes it off.
    public mutating func show(_ todo: ToDo, _ on: Bool, after cells: [ToDo]) {
        shown[todo.id] = on == todo.standard ? nil : on
        if on {
            order = cells.map(\.id).filter { $0 != todo.id } + [todo.id]
        } else {
            order.removeAll { $0 == todo.id }
        }
    }

    /// The person's name for `todo`; an empty one, or its standard title, goes back to the standard name.
    public mutating func rename(_ todo: ToDo, to name: String, standard: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[todo.id] = name.isEmpty || name == standard ? nil : name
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
