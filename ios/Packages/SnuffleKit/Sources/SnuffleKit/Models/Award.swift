import Foundation

/// A milestone of one of the person's products that the cat brings on a certificate after a refresh, and keeps on the
/// wall in 设置 (`AwardBook`). Only what the phone already reads: a round number reached, the first money, the most
/// new users in a day, the first five stars.
public struct Award: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: Codable, Hashable, Sendable {
        /// Total users reached this round number (100, 200, 500, 1,000…).
        case users(Int)
        /// The first money the product made: as much as Snuffle saw come in, when it saw how much.
        case firstRevenue(Double?)
        /// MRR reached this round amount (100, 1,000, 10,000…).
        case mrr(Int)
        /// Active subscriptions reached this round number (10, 100, 1,000…).
        case subscriptions(Int)
        /// More new users in a day than on any day since Snuffle began watching, on `since`.
        case bestDay(Int, since: Date)
        /// The first five-star rating on the App Store.
        case firstFiveStar
        /// Ratings on a store reached this round number (100, 1,000, 10,000…).
        case ratings(Int, store: ConnectorID)

        /// The kind's name for analytics, never its number.
        public var name: String {
            switch self {
            case .users: "users"
            case .firstRevenue: "first_revenue"
            case .mrr: "mrr"
            case .subscriptions: "subscriptions"
            case .bestDay: "best_day"
            case .firstFiveStar: "first_five_star"
            case .ratings: "ratings"
            }
        }

        /// The same for the same milestone of a product, so none is given twice; each best day is its own.
        var key: String {
            switch self {
            case .users(let mark): "users:\(mark)"
            case .firstRevenue: "first_revenue"
            case .mrr(let mark): "mrr:\(mark)"
            case .subscriptions(let mark): "subscriptions:\(mark)"
            case .bestDay(_, let since): "best_day:\(Int(since.timeIntervalSince1970))"
            case .firstFiveStar: "first_five_star"
            case .ratings(let mark, let store): "ratings:\(store.rawValue):\(mark)"
            }
        }

        /// Which one the cat brings when several come at once: money first, then users, then the stores, best day
        /// last; within a kind, the bigger.
        var rank: (Int, Double) {
            switch self {
            case .firstRevenue(let amount): (6, amount ?? 0)
            case .mrr(let mark): (5, Double(mark))
            case .users(let mark): (4, Double(mark))
            case .subscriptions(let mark): (3, Double(mark))
            case .ratings(let mark, _): (2, Double(mark))
            case .firstFiveStar: (1, 0)
            case .bestDay(let users, _): (0, Double(users))
            }
        }
    }

    public var kind: Kind
    public var projectId: UUID
    /// The product's name when it was earned, for one removed since.
    public var projectName: String
    /// The currency of a money milestone.
    public var currency: String?
    public var date: Date
    /// The refresh it came with, counting all of them (`CatMemory.refreshes`).
    public var refresh: Int?
    /// Brought on its certificate, or put straight on the wall beside a bigger one.
    public var shown = false

    public var id: String { "\(projectId):\(kind.key)" }

    public init(kind: Kind, projectId: UUID, projectName: String, currency: String? = nil, date: Date, refresh: Int? = nil, shown: Bool = false) {
        self.kind = kind
        self.projectId = projectId
        self.projectName = projectName
        self.currency = currency
        self.date = date
        self.refresh = refresh
        self.shown = shown
    }
}

/// Every award earned, and what Snuffle has seen of each product to know when the next one is: the highest number
/// read so far, so a number that dips and comes back is not given twice. The first time a number is read only sets
/// where it stands, so nothing already reached before Snuffle watched is given. Kept on the phone in the app group;
/// the app's and the widget's refreshes both add to it, and only a refresh the person starts brings one.
public struct AwardBook: Codable, Sendable, Equatable {
    /// Oldest first.
    public private(set) var awards: [Award] = []
    var watched: [UUID: Watch] = [:]
    /// When an award was last brought: at most one a day.
    var broughtAt: Date?

    /// What Snuffle has seen of one product.
    struct Watch: Codable, Sendable, Equatable {
        var users: Double?
        var mrr: Double?
        var subscriptions: Double?
        /// Whether it had made money when first read; nil before any money number was read.
        var earned: Bool?
        /// Whether it had a five-star rating on the App Store when first read.
        var fiveStar: Bool?
        var ratings: [ConnectorID: Double] = [:]
        /// How users are counted, so a change of counting starts the users over instead of looking like a leap.
        var counting: MetricSettings?
        /// The start of the last day read, and the total before it.
        var day: Date?
        var dayTotal: Double?
        /// The first day counted, how many full days since, and the most new users any of them could have had.
        var since: Date?
        var days = 0
        var best: Double?
        var bestAt: Date?
    }

    public init() {}

    /// Ladders: users and ratings go 100, 200, 500, 1,000…; MRR 100, 1,000, 10,000…; subscriptions 10, 100, 1,000….
    static func decade(from before: Double, to after: Double, first: Int) -> Int? {
        guard after > before else { return nil }
        var best: Int?
        var mark = first
        while Double(mark) <= after, mark <= 1_000_000_000 {
            if before < Double(mark) { best = mark }
            mark *= 10
        }
        return best
    }

    /// A number this much higher than the last read, and past `floor`, is a recount (another source or account),
    /// not growth: it sets where the number stands without an award.
    static func leap(from before: Double, to after: Double, floor: Double) -> Bool {
        after > max(before * 4, floor)
    }

    /// The days needed before a best day counts, and how far apart two may be.
    static let bestDayAfter = 14
    static let bestDayEvery: TimeInterval = 7 * 86_400

    /// Reads a refresh's numbers for `project`, adding an award for each milestone reached.
    public mutating func observe(_ snapshot: ProjectSnapshot, of project: Project, refresh: Int?, now: Date = .now) {
        var watch = watched[project.id] ?? Watch()
        var earned: [Award.Kind] = []
        let values = snapshot.values

        if let total = values[.totalUsers] {
            if watch.counting != snapshot.countedAs || watch.users.map({ Self.leap(from: $0, to: total, floor: 500) }) == true {
                // Users counted another way, or by another source, are other numbers: start them over.
                watch = Watch(mrr: watch.mrr, subscriptions: watch.subscriptions, earned: watch.earned, fiveStar: watch.fiveStar, ratings: watch.ratings, counting: snapshot.countedAs)
            }
            if let before = watch.users, let mark = CatGift.milestone(from: before, to: total) { earned.append(.users(mark)) }
            watch.users = max(watch.users ?? 0, total)
            if let best = Self.bestDay(&watch, snapshot: snapshot, total: total, now: now) { earned.append(best) }
        }

        let money: [Metric] = [.revenue, .revenueWeek, .revenueMonth, .revenueLast28Days, .mrr, .orders, .ordersWeek, .ordersMonth, .activeSubscriptions]
        let read = money.compactMap { values[$0] }
        if !read.isEmpty {
            let made = read.contains { $0 > 0 }
            if watch.earned == false, made {
                let amount = [Metric.revenue, .revenueWeek, .revenueMonth, .revenueLast28Days, .mrr].lazy.compactMap { values[$0] }.first { $0 > 0 }
                earned.append(.firstRevenue(amount))
            }
            watch.earned = (watch.earned ?? false) || made
        }

        if let mrr = values[.mrr] {
            if let before = watch.mrr, !Self.leap(from: before, to: mrr, floor: 1_000), let mark = Self.decade(from: before, to: mrr, first: 100) {
                earned.append(.mrr(mark))
            }
            watch.mrr = max(watch.mrr ?? 0, mrr)
        }
        if let subscriptions = values[.activeSubscriptions] {
            if let before = watch.subscriptions, !Self.leap(from: before, to: subscriptions, floor: 50), let mark = Self.decade(from: before, to: subscriptions, first: 10) {
                earned.append(.subscriptions(mark))
            }
            watch.subscriptions = max(watch.subscriptions ?? 0, subscriptions)
        }

        watched[project.id] = watch
        add(earned, for: project, refresh: refresh, now: now)
    }

    /// The most new users in a day: each new day closes the days before it with the total's growth across them, a
    /// bound on any one of them, so a day missed in between can never be beaten by mistake. Today beats them once
    /// Snuffle has watched `bestDayAfter` days, at most once every `bestDayEvery`.
    private static func bestDay(_ watch: inout Watch, snapshot: ProjectSnapshot, total: Double, now: Date) -> Award.Kind? {
        guard let before = snapshot.previous[.totalUsers] else { return nil }
        if let day = watch.day, snapshot.dayStart <= day {
            // Still the same day.
        } else {
            if let day = watch.day, let dayTotal = watch.dayTotal {
                watch.best = max(watch.best ?? 0, before - dayTotal)
                watch.days += max(1, Int((snapshot.dayStart.timeIntervalSince(day) / 86_400).rounded()))
            }
            if watch.since == nil { watch.since = snapshot.dayStart }
            watch.day = snapshot.dayStart
            watch.dayTotal = before
        }
        let today = total - before
        guard watch.days >= bestDayAfter, let best = watch.best, let since = watch.since, today > best, today > 0,
              watch.bestAt.map({ now.timeIntervalSince($0) >= bestDayEvery }) ?? true else { return nil }
        watch.bestAt = now
        return .bestDay(Int(today.rounded()), since: since)
    }

    /// Reads a product's store listings: its first five-star rating and round numbers of ratings.
    public mutating func observe(_ listings: StoreListings, of project: Project, refresh: Int?, now: Date = .now) {
        var watch = watched[project.id] ?? Watch()
        var earned: [Award.Kind] = []
        if let stars = listings.appStore?.stars, stars.count == 5 {
            let five = stars[4] > 0
            if watch.fiveStar == false, five { earned.append(.firstFiveStar) }
            watch.fiveStar = (watch.fiveStar ?? false) || five
        }
        for store in [ConnectorID.appStore, .googlePlay] {
            guard let count = listings[store]?.ratingCount.map(Double.init) else { continue }
            if let before = watch.ratings[store], !Self.leap(from: before, to: count, floor: 500), let mark = CatGift.milestone(from: before, to: count) {
                earned.append(.ratings(mark, store: store))
            }
            watch.ratings[store] = max(watch.ratings[store] ?? 0, count)
        }
        watched[project.id] = watch
        add(earned, for: project, refresh: refresh, now: now)
    }

    private mutating func add(_ kinds: [Award.Kind], for project: Project, refresh: Int?, now: Date) {
        for kind in kinds {
            let award = Award(
                kind: kind, projectId: project.id, projectName: project.name,
                currency: kind.isMoney ? project.revenueCurrency : nil, date: now, refresh: refresh
            )
            guard !awards.contains(where: { $0.id == award.id }) else { continue }
            awards.append(award)
        }
    }

    /// The award to bring at the end of a refresh the person started: the biggest of those not shown yet from the
    /// last week, the others put straight on the wall. None on a day one was brought already; those wait for the next.
    public mutating func bring(now: Date = .now, calendar: Calendar = .current) -> Award? {
        let waiting = awards.indices.filter { !awards[$0].shown }
        guard !waiting.isEmpty, !(broughtAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false) else { return nil }
        let recent = waiting.filter { now.timeIntervalSince(awards[$0].date) < 7 * 86_400 }
        let best = recent.max { awards[$0].kind.rank < awards[$1].kind.rank }
        for index in waiting { awards[index].shown = true }
        guard let best else { return nil }
        broughtAt = now
        return awards[best]
    }
}

// Each field is read if present, so a field added later never empties the wall.
extension Award {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        projectId = try container.decode(UUID.self, forKey: .projectId)
        projectName = try container.decodeIfPresent(String.self, forKey: .projectName) ?? ""
        currency = try container.decodeIfPresent(String.self, forKey: .currency)
        date = try container.decode(Date.self, forKey: .date)
        refresh = try container.decodeIfPresent(Int.self, forKey: .refresh)
        shown = try container.decodeIfPresent(Bool.self, forKey: .shown) ?? true
    }
}

extension AwardBook {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        awards = try container.decodeIfPresent([Award].self, forKey: .awards) ?? []
        watched = try container.decodeIfPresent([UUID: Watch].self, forKey: .watched) ?? [:]
        broughtAt = try container.decodeIfPresent(Date.self, forKey: .broughtAt)
    }
}

extension AwardBook.Watch {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        users = try container.decodeIfPresent(Double.self, forKey: .users)
        mrr = try container.decodeIfPresent(Double.self, forKey: .mrr)
        subscriptions = try container.decodeIfPresent(Double.self, forKey: .subscriptions)
        earned = try container.decodeIfPresent(Bool.self, forKey: .earned)
        fiveStar = try container.decodeIfPresent(Bool.self, forKey: .fiveStar)
        ratings = try container.decodeIfPresent([ConnectorID: Double].self, forKey: .ratings) ?? [:]
        counting = try container.decodeIfPresent(MetricSettings.self, forKey: .counting)
        day = try container.decodeIfPresent(Date.self, forKey: .day)
        dayTotal = try container.decodeIfPresent(Double.self, forKey: .dayTotal)
        since = try container.decodeIfPresent(Date.self, forKey: .since)
        days = try container.decodeIfPresent(Int.self, forKey: .days) ?? 0
        best = try container.decodeIfPresent(Double.self, forKey: .best)
        bestAt = try container.decodeIfPresent(Date.self, forKey: .bestAt)
    }
}

#if DEBUG
extension AwardBook {
    /// Debug builds launched with `-catAward`: a milestone as if just reached, kept like a real one.
    public mutating func reach(_ kind: Award.Kind, for project: Project, refresh: Int?, now: Date = .now) {
        add([kind], for: project, refresh: refresh, now: now)
    }
}
#endif

extension Award.Kind {
    /// MRR or the first money: shown in the product's revenue currency.
    public var isMoney: Bool {
        switch self {
        case .firstRevenue, .mrr: true
        default: false
        }
    }
}

extension FileStore where Value == AwardBook {
    /// Reads the book, changes it and saves it, so the app's and the widget's refreshes both add to it.
    @discardableResult
    public func update<T>(_ change: (inout AwardBook) -> T) -> T {
        var book = load() ?? AwardBook()
        let result = change(&book)
        save(book)
        return result
    }
}
