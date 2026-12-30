import Foundation

/// What one refresh brought from one project since the refresh before.
public struct RefreshFind: Hashable, Sendable {
    public var project: UUID
    public var users: Int
    public var orders: Int
    /// In the project's revenue currency. Below zero after a refund.
    public var money: Double
    /// The stars of each review that came in.
    public var stars: [Int]
    /// Good news from a project that counts neither new users nor sales, by `Metric.id`.
    public var others: [String: Double]

    public init(project: UUID, users: Int = 0, orders: Int = 0, money: Double = 0, stars: [Int] = [], others: [String: Double] = [:]) {
        self.project = project
        self.users = users
        self.orders = orders
        self.money = money
        self.stars = stars
        self.others = others
    }

    public var isSale: Bool { money > 0 || orders > 0 }
    public var isGain: Bool { users > 0 || isSale || !stars.isEmpty || !others.isEmpty }
    var isNothing: Bool { users == 0 && orders == 0 && money == 0 && stars.isEmpty && others.isEmpty }
}

/// One refresh in a day's receipt.
public struct RefreshLook: Hashable, Sendable, Identifiable {
    /// Which refresh of its day, from 1.
    public var id: Int
    public var at: Date
    /// Where the phone was, so the time reads as it did then.
    public var zone: TimeZone
    public var place: RefreshRecord.Place
    /// Minutes past midnight there.
    public var minute: Int
    public var finds: [RefreshFind]

    /// It brought something: new users, a sale or a review.
    public var isHit: Bool { finds.contains(where: \.isGain) }
    public var isSale: Bool { finds.contains(where: \.isSale) }
    public var users: Int { finds.reduce(0) { $0 + $1.users } }
    public var stars: [Int] { finds.flatMap(\.stars) }
    /// Money by project.
    public var money: [UUID: Double] { Self.money(finds) }

    static func money(_ finds: [RefreshFind]) -> [UUID: Double] {
        finds.reduce(into: [:]) { sums, find in if find.money != 0 { sums[find.project, default: 0] += find.money } }
    }
}

/// A day of refreshes, oldest first.
public struct DayRecap: Hashable, Sendable {
    /// The day's start on the calendar it is shown in.
    public var date: Date
    public var looks: [RefreshLook]

    public init(date: Date, looks: [RefreshLook] = []) {
        self.date = date
        self.looks = looks
    }

    /// A line of the receipt.
    public enum Line: Hashable, Sendable {
        case look(RefreshLook)
        /// Refreshes in a row that brought nothing.
        case dry([RefreshLook])
    }

    public var hits: Int { looks.count(where: \.isHit) }
    public var users: Int { looks.reduce(0) { $0 + $1.users } }
    public var sales: Int { looks.count(where: \.isSale) }
    public var money: [UUID: Double] { RefreshLook.money(looks.flatMap(\.finds)) }

    /// Newest first. A refresh that only took something back (a refund) keeps its own line, so the lines add up to
    /// the total.
    public var lines: [Line] {
        var lines: [Line] = []
        for look in looks {
            if !look.finds.isEmpty {
                lines.append(.look(look))
            } else if case .dry(let run) = lines.last {
                lines[lines.count - 1] = .dry(run + [look])
            } else {
                lines.append(.dry([look]))
            }
        }
        return lines.reversed()
    }

    /// The most refreshes in a row that brought nothing.
    public var longestDry: [RefreshLook] {
        var longest: ArraySlice<RefreshLook> = []
        for run in looks.split(whereSeparator: \.isHit) where run.count > longest.count { longest = run }
        return Array(longest)
    }

    /// A refresh worth a line on the picture shared.
    public struct Moment: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case first, firstSale, best, crowd, dry(Int), last }
        public var kind: Kind
        public var look: RefreshLook
    }

    /// The day in five lines at most: its first and last refresh, the first sale, the best one, the longest dry run
    /// and the most new users if there is room.
    public var moments: [Moment] {
        guard let first = looks.first, let last = looks.last else { return [] }
        var picked: [Int: Moment] = [:]
        func add(_ kind: Moment.Kind, _ look: RefreshLook?) {
            guard let look, picked[look.id] == nil else { return }
            picked[look.id] = Moment(kind: kind, look: look)
        }
        add(.firstSale, looks.first(where: \.isSale))
        if hits > 1 {
            // Most money, then most users; the earlier of two alike.
            add(.best, looks.filter(\.isHit).reduce(nil) { best, look in
                guard let best else { return look }
                let money = look.money.values.reduce(0, +), record = best.money.values.reduce(0, +)
                return money > record || (money == record && look.users > best.users) ? look : best
            })
        }
        let dry = longestDry
        if dry.count > 2 { add(.dry(dry.count), dry.first) }
        add(.first, first)
        add(.last, last)
        // The first sale was the best as well: room for the one that brought the most people.
        if picked.count < 5, let crowd = looks.max(by: { $0.users < $1.users }), crowd.users > 1 { add(.crowd, crowd) }
        return picked.values.sorted { $0.look.id < $1.look.id }
    }
}

/// Seven days of refreshes, in the calendar's order.
public struct WeekRecap: Hashable, Sendable {
    public var days: [DayRecap]

    public init(days: [DayRecap]) {
        self.days = days
    }

    public var date: Date { days[0].date }
    public var count: Int { days.reduce(0) { $0 + $1.looks.count } }
    public var hits: Int { days.reduce(0) { $0 + $1.hits } }
    public var users: Int { days.reduce(0) { $0 + $1.users } }
    public var money: [UUID: Double] { RefreshLook.money(days.flatMap(\.looks).flatMap(\.finds)) }
}

/// The refresh log read back as days: what each refresh brought, told apart from what was already there.
public struct RefreshHistory: Sendable {
    public private(set) var days: [Date: DayRecap] = [:]
    public var calendar: Calendar

    /// `records` oldest first, best from a couple of days before the first day shown: a day's first refresh is
    /// measured from the one before it. `utcSales` are the projects whose sales are counted by UTC date
    /// (RevenueCat, Stripe), whatever day the project itself keeps.
    public init(_ records: [RefreshRecord] = [], utcSales: Set<UUID> = [], calendar: Calendar = .current) {
        self.calendar = calendar
        var reader = Reader(utcSales: utcSales)
        for record in records {
            let zone = TimeZone(identifier: record.zone) ?? calendar.timeZone
            var there = Calendar(identifier: .gregorian)
            there.timeZone = zone
            let parts = there.dateComponents([.year, .month, .day, .hour, .minute], from: record.at)
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            let finds = record.projects.map { reader.find($0, at: record.at) }.filter { !$0.isNothing }
            guard let date = gregorian.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day)) else { continue }
            days[date, default: DayRecap(date: date)].looks.append(RefreshLook(
                id: (days[date]?.looks.count ?? 0) + 1, at: record.at, zone: zone, place: record.place,
                minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0), finds: finds
            ))
        }
    }

    /// The day `date` is in, empty when nothing was refreshed.
    public func day(_ date: Date) -> DayRecap {
        let start = calendar.startOfDay(for: date)
        return days[start] ?? DayRecap(date: start)
    }

    public func week(_ date: Date) -> WeekRecap {
        let start = Self.weekStart(date, calendar: calendar)
        return WeekRecap(days: (0..<7).map { day(calendar.date(byAdding: .day, value: $0, to: start)!) })
    }

    public static func weekStart(_ date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let past = (calendar.component(.weekday, from: day) - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -past, to: day)!
    }

    /// Keeps each project's numbers as the refresh before left them.
    private struct Reader {
        struct Seen {
            var day: Date
            /// Metrics already counted into that day.
            var known: Set<String>
            var sales: [String: Double] = [:]
            var salesDay: Int
        }

        var utcSales: Set<UUID>
        var seen: [UUID: Seen] = [:]
        static let users = Metric.newUsers.id, money = Metric.revenue.id, orders = Metric.orders.id

        mutating func find(_ entry: RefreshRecord.ProjectEntry, at: Date) -> RefreshFind {
            let utcDay = Int((at.timeIntervalSince1970 / 86_400).rounded(.down))
            let before = seen[entry.id]
            let sameDay = before?.day == entry.day
            var next = sameDay ? before! : Seen(day: entry.day, known: [], salesDay: utcDay)
            // The log's first line of a project that was already being refreshed: only what moved is new.
            if before == nil, entry.outcome != .unknown { next.known = [Self.users, Self.money, Self.orders] }

            func gain(_ id: String) -> Double {
                if next.known.contains(id) { return entry.changes[id] ?? 0 }
                return entry.values[id] ?? 0
            }
            var money = gain(Self.money), orders = gain(Self.orders)
            if utcSales.contains(entry.id), let before {
                // The project's midnight does not start these over, and UTC's does in the middle of its day.
                func moved(_ id: String) -> Double {
                    guard let now = entry.values[id] else { return 0 }
                    return before.salesDay == utcDay ? now - (before.sales[id] ?? now - (entry.changes[id] ?? 0)) : now
                }
                money = moved(Self.money)
                orders = moved(Self.orders)
            }
            next.sales = before?.sales ?? [:]
            next.salesDay = utcDay
            for id in [Self.money, Self.orders] { if let value = entry.values[id] { next.sales[id] = value } }

            var find = RefreshFind(project: entry.id, users: Int(gain(Self.users).rounded()), orders: Int(orders.rounded()),
                                   money: abs(money) < 0.005 ? 0 : (money * 100).rounded() / 100, stars: entry.reviews.map(\.stars))
            next.known.formUnion(entry.values.keys)
            seen[entry.id] = next

            let counts = [Self.users, Self.money, Self.orders]
            if entry.outcome == .moved, counts.allSatisfy({ entry.values[$0] == nil }) {
                find.others = entry.changes.filter { id, change in
                    change > 0 && Metric(id: id).map { $0.rise == .celebrate } == true
                }
            }
            return find
        }
    }
}
