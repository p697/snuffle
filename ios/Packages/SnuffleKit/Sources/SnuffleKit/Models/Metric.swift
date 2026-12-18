import Foundation

/// A number a project card, the totals strip or a widget can show. Every one is read from a connected source; none
/// is computed from another.
public enum Metric: Hashable, Sendable, Identifiable {
    /// Counted the way the project's `MetricSettings.newUsers` says.
    case newUsers
    /// People who used the product today, and over the last 7 and 30 days counting today (whole days in the
    /// project's time zone, as PostHog's own charts count them).
    case activeToday, activeWeek, activeMonth
    /// People who started using the product in the last 7 days counting today, the way new users are counted.
    case newWeek
    /// Everyone who ever used the product (since the counting's first day).
    case totalUsers
    /// People with an event in the last minute.
    case online
    /// Visits today: PostHog sessions begun today (`PostHogTraffic.visitKey`), on the web and in apps. Kept as
    /// `pageviews`, the stored name.
    case pageviews
    /// One PostHog event today: the people who sent it, or how many times it was sent.
    case event(String, people: Bool)
    /// Revenue today, and over the last 7 and 30 days counting today, as the project's `MetricSettings.revenue`
    /// says: whole days in the project's time zone for PostHog, UTC dates for RevenueCat.
    case revenue, revenueWeek, revenueMonth
    /// Revenue over the last 12 months counting the current one, and since the first month with any: whole months
    /// in the source's calendar (`RevenueMonths`), read hourly.
    case revenueYear, revenueTotal
    /// How many sales made that revenue, over the same days: paid events, or RevenueCat's transactions.
    case orders, ordersWeek, ordersMonth
    /// RevenueCat's subscription overview.
    case mrr, activeSubscriptions, activeTrials, revenueLast28Days
    case reviewsToAnswer
    /// A number taken from one of the project's PostHog dashboard charts.
    case chart(ChartNumber)
    /// One surface's people (`ProjectSurface.id`): read with the rows the card shows per surface, so it costs no
    /// query of its own.
    case surface(String, SurfaceNumber)
    /// A number a connector reads (`NumberSpec`), by its id; what it is and how it reads come from the registry.
    case reading(String)

    /// The App Store's average rating in the app's storefronts (`AppStoreConnector`).
    public static let rating = Metric.reading(AppStoreConnector.ratingId)
    /// Google Play's Android vitals (`GooglePlayConnector`).
    public static let crashRate = Metric.reading(GooglePlayConnector.crashRateId)
    public static let anrRate = Metric.reading(GooglePlayConnector.anrRateId)

    /// PostHog's install event; shown as "安装" rather than by its name.
    public static let installs = Metric.event(MetricSettings.installEvent, people: false)

    /// How often a number changes: hourly ones are read at most once an hour, so a refresh stays as cheap as reading
    /// today's events.
    public static let hourlyInterval: TimeInterval = 3600

    // MARK: Identity

    /// Stable name for storage and analytics. Event metrics carry the event name after the colon, chart numbers what
    /// they are as JSON.
    public var id: String {
        switch self {
        case .newUsers: "new_users"
        case .activeToday: "active_today"
        case .activeWeek: "active_week"
        case .activeMonth: "active_month"
        case .newWeek: "new_week"
        case .totalUsers: "total_users"
        case .online: "online"
        case .pageviews: "pageviews"
        case .event(let name, let people): (people ? "event_people:" : "event_count:") + name
        case .revenue: "revenue"
        case .revenueWeek: "revenue_7d"
        case .revenueMonth: "revenue_30d"
        case .revenueYear: "revenue_12m"
        case .revenueTotal: "revenue_all"
        case .orders: "orders"
        case .ordersWeek: "orders_7d"
        case .ordersMonth: "orders_30d"
        case .mrr: "mrr"
        case .activeSubscriptions: "active_subscriptions"
        case .activeTrials: "active_trials"
        case .revenueLast28Days: "revenue_28d"
        case .reviewsToAnswer: "reviews_to_answer"
        case .reading(let id): id
        case .chart(let number): "chart:" + Self.chartJSON(number)
        case .surface(let id, let number): "surface:\(number.rawValue):\(id)"
        }
    }

    private static let chartEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private static let chartDecoder = JSONDecoder()
    private static let fixedById: [String: Metric] = Dictionary(uniqueKeysWithValues: fixed.map { ($0.id, $0) })

    private static func chartJSON(_ number: ChartNumber) -> String {
        (try? chartEncoder.encode(number)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public init?(id: String) {
        if let json = id.dropPrefix("chart:") {
            guard let number = try? Self.chartDecoder.decode(ChartNumber.self, from: Data(json.utf8)) else { return nil }
            self = .chart(number)
            return
        }
        if let name = id.dropPrefix("event_people:") {
            self = .event(name, people: true)
            return
        }
        if let name = id.dropPrefix("event_count:") {
            self = .event(name, people: false)
            return
        }
        if let rest = id.dropPrefix("surface:"), let colon = rest.firstIndex(of: ":"), let number = SurfaceNumber(rawValue: String(rest[..<colon])) {
            self = .surface(String(rest[rest.index(after: colon)...]), number)
            return
        }
        if let found = Self.fixedById[id] {
            self = found
        } else if Connectors.number(id) != nil {
            self = .reading(id)
        } else {
            return nil
        }
    }

    /// The numbers Snuffle reads itself, in library order.
    public static let fixed: [Metric] = [
        .newUsers, .activeToday, .activeWeek, .activeMonth, .newWeek, .totalUsers, .online, .pageviews,
        .revenue, .revenueWeek, .revenueMonth, .revenueYear, .revenueTotal, .orders, .ordersWeek, .ordersMonth, .mrr, .activeSubscriptions, .activeTrials, .revenueLast28Days,
        .reviewsToAnswer
    ]

    /// Every number a card can show except per-project ones (events, charts, surfaces): Snuffle's own, then every
    /// connector's about a product.
    public static let library: [Metric] = fixed + Connectors.numbers.filter { $0.owner == .product }.map { .reading($0.id) }

    /// The numbers `connector` can put on a card, in library order: what a connection to it is for.
    public static func offered(by connector: ConnectorID) -> [Metric] {
        library.filter { metric in
            switch metric.source {
            case .posthog: connector == .posthog
            case .revenueCat: connector == .revenueCat
            case .revenueSetting: connector == .posthog || connector == .revenueCat || connector == .stripe
            case .stores: connector == .appStore || connector == .googlePlay
            case .connector(let id): id == connector
            }
        }
    }

    /// The connector number this is (`reading`).
    public var spec: NumberSpec? {
        if case .reading(let id) = self { return Connectors.number(id) }
        return nil
    }

    /// What analytics may say about a choice: the kind, never an event name the person typed.
    public var analyticsName: String {
        if case .event = self { return self == .installs ? "installs" : "event" }
        if case .chart = self { return "chart" }
        if case .surface(_, let number) = self { return "surface_\(number.rawValue)" }
        return id
    }

    // MARK: Behaviour

    public enum Source: Sendable, Equatable {
        case posthog, revenueCat, stores
        /// Revenue and orders come from whichever source the project counts revenue with.
        case revenueSetting
        /// A connector number's own connector; none for an id this build does not know.
        case connector(ConnectorID?)
    }

    public var source: Source {
        switch self {
        case .newUsers, .activeToday, .activeWeek, .activeMonth, .newWeek, .totalUsers, .online, .pageviews, .event, .chart, .surface: .posthog
        case .revenue, .revenueWeek, .revenueMonth, .revenueYear, .revenueTotal, .orders, .ordersWeek, .ordersMonth: .revenueSetting
        case .mrr, .activeSubscriptions, .activeTrials, .revenueLast28Days: .revenueCat
        case .reviewsToAnswer: .stores
        case .reading: .connector(spec?.connector)
        }
    }

    /// The sources this number is read from in `project`: one, or each store that tells the reviews to answer.
    public func connectors(in project: Project) -> [ConnectorID] {
        switch source {
        case .posthog: [.posthog]
        case .revenueCat: [.revenueCat]
        case .connector(let id): id.map { [$0] } ?? []
        case .stores: [project.appStore?.hasKey == true ? .appStore : nil, project.googlePlay != nil ? .googlePlay : nil].compactMap { $0 }
        case .revenueSetting:
            switch project.metrics.revenue {
            case .posthogEvent: [.posthog]
            case .stripe: [.stripe]
            case .revenueCat: [.revenueCat]
            case .none: []
            }
        }
    }

    /// Whether `project` has what this number is read from.
    public func isAvailable(in project: Project) -> Bool {
        if case .chart(let number) = self { return project.posthog != nil && project.cardCharts.contains { $0.id == number.tile } }
        if case .surface(let id, let number) = self { return project.posthog != nil && project.scopes(number.metric).contains { $0.id == id } }
        return switch source {
        case .posthog: project.posthog != nil
        case .revenueCat: project.revenueCat != nil
        case .stores: project.answersReviews
        case .connector: spec?.isRead(in: project) ?? false
        case .revenueSetting:
            switch project.metrics.revenue {
            case .posthogEvent: project.posthog != nil
            case .stripe: project.stripe != nil
            case .revenueCat: project.revenueCat != nil
            case .none: false
            }
        }
    }

    /// Read at most once an hour (`hourlyInterval`): the 30-day window, and numbers the source itself only
    /// recalculates now and then (Google posts vitals once a day). Everything else is read on every refresh.
    public var isHourly: Bool {
        switch self {
        case .activeMonth, .mrr, .activeSubscriptions, .activeTrials, .revenueLast28Days, .revenueYear, .revenueTotal, .surface(_, .month): true
        case .reading: spec?.hourly ?? false
        default: false
        }
    }

    /// A connector number (`reading`), read once per connection for every project (`NumberPlan`).
    public var isReading: Bool {
        if case .reading = self { return true }
        return false
    }

    /// A number taken from a dashboard chart (`chart`).
    public var isChart: Bool {
        if case .chart = self { return true }
        return false
    }

    public var isMoney: Bool { Self.revenues.contains(self) || Self.history.contains(self) || self == .mrr || self == .revenueLast28Days || spec?.unit == .money }

    /// A share of people (0.0109 is 1.09%), shown with two decimals as Play Console does.
    public var isRate: Bool { spec?.unit == .rate }

    /// A line past which the number is marked, such as Google Play's bad behavior threshold.
    public var threshold: Double? { spec?.threshold }

    /// Counted only on the users' surfaces (`ProjectSurface.counted`). Event metrics, sign-up and revenue events are
    /// what they name, wherever they were sent from.
    public var isScoped: Bool {
        switch self {
        case .activeToday, .activeWeek, .activeMonth, .newWeek, .totalUsers, .online, .pageviews: true
        default: false
        }
    }

    /// Changes meaning when the project's counting or scope (`MetricSettings`) changes.
    public var followsCounting: Bool {
        if case .surface = self { return true }
        return isScoped || self == .newUsers || source == .revenueSetting
    }

    /// The project-wide number this one counts on a single surface, or itself.
    public var base: Metric {
        if case .surface(_, let number) = self { return number.metric }
        return self
    }

    /// Whether this is some surface's `number`.
    public func isSurface(_ number: SurfaceNumber) -> Bool {
        if case .surface(_, number) = self { return true }
        return false
    }

    /// What a number is set against, so it never stands alone.
    public enum Reference: Sendable {
        /// "今天 +6": how much of it arrived today.
        case today
        /// "昨天此时 54": the same count yesterday up to the same time of day.
        case sameTimeYesterday
        /// "▲ 20.7%": the window before this one, e.g. the 7 days before the last 7.
        case previousPeriod
        /// "阈值 1.09%": Google Play's bad behavior threshold (`threshold`), marked once the number is past it.
        case threshold
    }

    /// The reference `ProjectSnapshot.previous` holds for this metric, if any.
    public var reference: Reference? {
        switch self {
        case .totalUsers, .surface(_, .total): .today
        case .newUsers, .activeToday: .sameTimeYesterday
        case .activeWeek, .newWeek, .revenueWeek, .revenueMonth, .revenueYear, .surface(_, .week): .previousPeriod
        case .chart(let number): number.pick == .total ? nil : .previousPeriod
        case .reading: spec?.reference
        default: nil
        }
    }

    /// The same everywhere, so a card layout can carry it to every project. An event or a chart number is one
    /// project's own. The widgets add their own list of these up across projects.
    public var isShared: Bool {
        switch self {
        case .event, .chart, .surface: false
        default: true
        }
    }

    /// What going up means: worth celebrating, worth a mark only (a new review to answer), or nothing (people online
    /// come and go; a 28-day rate moves a little every day, and its threshold says whether that matters).
    public enum Rise: Sendable { case celebrate, note, ignore }

    public var rise: Rise {
        switch self {
        case .reviewsToAnswer: .note
        case .online: .ignore
        case .reading: spec?.rise ?? .ignore
        default: .celebrate
        }
    }

    /// Today's sales. A window's total also moves when RevenueCat settles an earlier day, so only today's rise is a sale.
    public var isSale: Bool { self == .revenue || self == .orders }

    /// Revenue today, over 7 days and over 30 days, and the orders behind each, in that order.
    public static let revenues: [Metric] = [.revenue, .revenueWeek, .revenueMonth]
    public static let ordersByWindow: [Metric] = [.orders, .ordersWeek, .ordersMonth]
    /// Everything the 收入 tab shows, read on every refresh of a project that counts revenue.
    public static let sales: [Metric] = revenues + ordersByWindow
    /// Revenue over 12 months and all time, read by the month (`RevenueMonths`) only when something shows them.
    public static let history: [Metric] = [.revenueYear, .revenueTotal]

    /// Money counted the way the project's revenue setting says, in its revenue currency.
    public var isRevenue: Bool { Self.revenues.contains(self) || Self.history.contains(self) }

    // MARK: Text

    /// The short name on pills, strips and widgets.
    public var title: String {
        switch self {
        case .newUsers: String(localized: "新增用户", bundle: .module)
        case .activeToday: String(localized: "今日活跃", bundle: .module)
        case .activeWeek: String(localized: "7 日活跃", bundle: .module)
        case .activeMonth: String(localized: "30 日活跃", bundle: .module)
        case .newWeek: String(localized: "7 日新增", bundle: .module)
        case .totalUsers: String(localized: "累计用户", bundle: .module)
        case .online: String(localized: "此刻在线", bundle: .module)
        case .pageviews: String(localized: "来访次数", bundle: .module)
        case .event(let name, let people):
            if self == .installs { String(localized: "安装", bundle: .module) }
            else if people { String(localized: "\(name) 人数", bundle: .module) }
            else { name }
        case .revenue: String(localized: "收入", bundle: .module)
        case .revenueWeek: String(localized: "近 7 天收入", bundle: .module)
        case .revenueMonth: String(localized: "近 30 天收入", bundle: .module)
        case .revenueYear: String(localized: "近 12 个月收入", bundle: .module)
        case .revenueTotal: String(localized: "累计收入", bundle: .module)
        case .orders: String(localized: "订单", bundle: .module)
        case .ordersWeek: String(localized: "近 7 天订单", bundle: .module)
        case .ordersMonth: String(localized: "近 30 天订单", bundle: .module)
        case .mrr: String(localized: "MRR", bundle: .module)
        case .activeSubscriptions: String(localized: "活跃订阅", bundle: .module)
        case .activeTrials: String(localized: "试用中", bundle: .module)
        case .revenueLast28Days: String(localized: "近 28 天收入", bundle: .module)
        case .reviewsToAnswer: String(localized: "待回复评论", bundle: .module)
        case .chart(let number): number.name
        case .surface(_, let number): number.metric.title
        case .reading(let id): spec?.title ?? id
        }
    }

    public func format(_ value: Double, revenueCurrency: String) -> String {
        isRevenue ? Format.money(value, currency: revenueCurrency) : format(value)
    }

    /// The number as shown: dollars for money, "0.27%" for a rate, "4.7" for a rating, whole counts otherwise.
    public func format(_ value: Double) -> String {
        if case .chart(let number) = self { return number.format.text(value) }
        if let spec { return spec.format(value) }
        if isMoney { return Format.money(value) }
        return Format.number(Int(value.rounded()))
    }
}

/// What a per-surface number counts (`Metric.surface`): everyone first seen there (a users' surface only), or the
/// people active today, over 7 or over 30 days.
public enum SurfaceNumber: String, Hashable, Sendable, CaseIterable {
    case total, today, week, month

    /// The project-wide number it counts on one surface.
    public var metric: Metric {
        switch self {
        case .total: .totalUsers
        case .today: .activeToday
        case .week: .activeWeek
        case .month: .activeMonth
        }
    }

    public init?(_ metric: Metric) {
        guard let number = Self.allCases.first(where: { $0.metric == metric }) else { return nil }
        self = number
    }
}

/// A place on a project card: a big number, a smaller one by row and position, or the empty place at the end of a
/// row that has room, where `row == rows.count` starts a new row.
public enum CardSlot: Hashable, Sendable {
    case big(Int)
    case small(row: Int, index: Int)
    case add(row: Int)
}

/// Which numbers a project card shows: one or two big ones, up to two rows of one to three smaller ones beneath, and
/// whether the last 14 days of activity and the platform split are drawn.
public struct CardLayout: Codable, Hashable, Sendable {
    public var big: [Metric]
    /// The rows of smaller numbers, top first. Never holds an empty row.
    public var rows: [[Metric]]
    /// Bars of the last 14 days' active people beside the big number.
    public var trend: Bool
    /// A row per surface when two or more were used (`Project.surfaceRows(in:)`).
    public var split: Bool
    /// What each surface's row shows: people active today, over 7 days or over 30 days.
    public var perSurface: Metric
    /// The person's names for the numbers on the card, by metric id; a number without one shows its standard name.
    public var names: [String: String]

    public static let maxBig = 2
    public static let maxRows = 2
    public static let perRow = 3
    /// Saved with every layout; layouts from builds before it are replaced by the standard one.
    static let version = 2

    /// A metric appears once: repeats are dropped, as are numbers past a row's room and rows past the last.
    public init(big: [Metric], rows: [[Metric]] = [], trend: Bool = true, split: Bool = true, perSurface: Metric = .activeToday, names: [String: String] = [:]) {
        var seen = Set<Metric>()
        func take(_ metrics: [Metric], upTo limit: Int) -> [Metric] {
            var kept: [Metric] = []
            for metric in metrics where kept.count < limit && seen.insert(metric).inserted { kept.append(metric) }
            return kept
        }
        self.big = take(big, upTo: Self.maxBig)
        self.rows = Array(rows.map { take($0, upTo: Self.perRow) }.filter { !$0.isEmpty }.prefix(Self.maxRows))
        self.trend = trend
        self.split = split
        self.perSurface = Self.perSurfaceChoices.contains(perSurface) ? perSurface : .activeToday
        self.names = names
    }

    public static let perSurfaceChoices: [Metric] = [.activeToday, .activeWeek, .activeMonth]

    /// The smaller numbers, row after row.
    public var small: [Metric] { rows.flatMap(\.self) }
    public var metrics: [Metric] { big + small }

    /// The legacy default PostHog traffic row whose metrics are all natively presented by the overview traffic curve module.
    public static let defaultTrafficRow: [Metric] = [.activeToday, .activeWeek, .newWeek]

    /// Rows drawn beneath the card's surfaces. When the traffic curve module is visible (`deduplicatingTraffic`),
    /// drops the unmodified legacy default traffic row (`activeToday / activeWeek / newWeek`) so those numbers never
    /// appear twice, while preserving every custom row and non-traffic connector row.
    public func displayRows(deduplicatingTraffic: Bool) -> [[Metric]] {
        guard deduplicatingTraffic else { return rows }
        return rows.filter { $0 != Self.defaultTrafficRow }
    }

    public subscript(slot: CardSlot) -> Metric? {
        switch slot {
        case .big(let index): big.indices.contains(index) ? big[index] : nil
        case .small(let row, let index): rows.indices.contains(row) && rows[row].indices.contains(index) ? rows[row][index] : nil
        case .add: nil
        }
    }

    /// Every number's place, in reading order.
    public var slots: [CardSlot] {
        big.indices.map { .big($0) } + rows.indices.flatMap { row in rows[row].indices.map { .small(row: row, index: $0) } }
    }

    /// The empty places a number can go: the end of each row with room, then a new row while there is room for one.
    public var openings: [CardSlot] {
        rows.indices.filter { rows[$0].count < Self.perRow }.map { .add(row: $0) } + (rows.count < Self.maxRows ? [.add(row: rows.count)] : [])
    }

    public func slot(of metric: Metric) -> CardSlot? {
        slots.first { self[$0] == metric }
    }

    /// `metric`, picked from the library, in `slot`. One already elsewhere on the card trades places with the number
    /// in `slot`, or moves when `slot` is empty, so nothing shows twice.
    public func placing(_ metric: Metric, at slot: CardSlot) -> CardLayout {
        if let from = self.slot(of: metric) { return moving(from: from, to: slot) ?? self }
        var copy = self
        switch slot {
        case .big, .small:
            guard self[slot] != nil else { return self }
            copy.put(metric, at: slot)
        case .add(let row):
            guard openings.contains(slot) else { return self }
            if row == rows.count { copy.rows.append([metric]) } else { copy.rows[row].append(metric) }
        }
        return copy
    }

    /// The number in `from` dropped on `to`: two numbers trade places, and one dropped on an empty place moves to
    /// the end of that row. Nil when nothing can move there, as when it would take the card's only big number.
    public func moving(from: CardSlot, to: CardSlot) -> CardLayout? {
        guard let metric = self[from] else { return nil }
        if from == to { return self }
        if let other = self[to] {
            var copy = self
            copy.put(other, at: from)
            copy.put(metric, at: to)
            return copy
        }
        guard case .add(let row) = to, openings.contains(to) else { return nil }
        var big = big
        var rows = rows
        switch from {
        case .big(let index):
            guard big.count > 1 else { return nil }
            big.remove(at: index)
        case .small(let fromRow, let index):
            rows[fromRow].remove(at: index)
        case .add:
            return nil
        }
        if row == rows.count { rows.append([metric]) } else { rows[row].append(metric) }
        return CardLayout(big: big, rows: rows, trend: trend, split: split, perSurface: perSurface, names: names)
    }

    /// Without the number in `slot`. The only big number stays.
    public func removing(_ slot: CardSlot) -> CardLayout {
        var big = big
        var rows = rows
        switch slot {
        case .big(let index) where big.count > 1 && big.indices.contains(index):
            big.remove(at: index)
        case .small(let row, let index) where self[slot] != nil:
            rows[row].remove(at: index)
        default:
            return self
        }
        return CardLayout(big: big, rows: rows, trend: trend, split: split, perSurface: perSurface, names: names)
    }

    /// With `metric` named `name`; an empty name, or its `standard` one, goes back to that.
    public func naming(_ metric: Metric, _ name: String, standard: String) -> CardLayout {
        var copy = self
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.names[metric.id] = name.isEmpty || name == standard ? nil : name
        return copy
    }

    private mutating func put(_ metric: Metric, at slot: CardSlot) {
        switch slot {
        case .big(let index): big[index] = metric
        case .small(let row, let index): rows[row][index] = metric
        case .add: break
        }
    }

    /// The layout as drawn for `project`: numbers from sources it does not have are left out, a card with no big
    /// number left promotes its first small one, and bars and split need PostHog.
    public func visible(in project: Project) -> CardLayout {
        var big = big.filter { $0.isAvailable(in: project) }
        var rows = rows.map { $0.filter { $0.isAvailable(in: project) } }.filter { !$0.isEmpty }
        if big.isEmpty, !rows.isEmpty { big = [rows[0].removeFirst()] }
        if big.isEmpty { big = CardLayout.standard(for: project).big }
        let people = project.posthog != nil
        return CardLayout(big: big, rows: rows, trend: trend && people, split: split && people, perSurface: perSurface, names: names)
    }

    /// The card a project starts with. With PostHog: everyone counted, with today's, the week's and the week's new
    /// people beneath; otherwise the reviews waiting for a reply, the App Store rating when no store tells those, or
    /// the last 30 days' revenue (a day's is often nothing), unless only a connection such as GitHub has anything to
    /// show. Then each connection the project reads adds its row (`ReadsNumbers.cardRow`) while there is room.
    public static func standard(for project: Project) -> CardLayout {
        let readers = Connectors.readers.filter { !project.links($0.id).isEmpty && !$0.cardRow.isEmpty }
        let store: Metric? = project.answersReviews ? .reviewsToAnswer : Metric.rating.isAvailable(in: project) ? .rating : nil
        var layout: CardLayout
        if project.posthog != nil {
            layout = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]])
        } else if store != nil || project.revenueCat != nil || project.stripe != nil || readers.isEmpty {
            layout = CardLayout(big: [store ?? .revenueMonth], rows: project.revenueCat != nil && store != nil ? [[.mrr]] : [])
        } else {
            // Read only through a connection such as GitHub: its numbers lead the card.
            let row = readers[0].cardRow.map(Metric.reading)
            layout = CardLayout(big: [row[0]], rows: [Array(row.dropFirst())])
        }
        for reader in readers {
            layout.add(reader.cardRow.map(Metric.reading))
        }
        return layout
    }

    /// Puts `metrics` on the card as a project starts reading what they come from: a row of their own, or as many as
    /// fit at the end of the last row; nothing when one of them is on the card already.
    public mutating func add(_ metrics: [Metric]) {
        guard !metrics.isEmpty, !metrics.contains(where: self.metrics.contains) else { return }
        if rows.count < Self.maxRows {
            rows.append(Array(metrics.prefix(Self.perRow)))
        } else if let last = rows.indices.last {
            rows[last] += metrics.prefix(Self.perRow - rows[last].count)
        }
    }

    // Stored as metric ids so a renamed case never breaks saved layouts; unknown ids are dropped. Layouts saved
    // before rows keep their one row under `small`.
    enum CodingKeys: String, CodingKey { case big, rows, small, trend, split, perSurface, names, v }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try container.decodeIfPresent([[String]].self, forKey: .rows)
            ?? [try container.decodeIfPresent([String].self, forKey: .small) ?? []]
        self.init(
            big: try container.decode([String].self, forKey: .big).compactMap(Metric.init(id:)),
            rows: rows.map { $0.compactMap(Metric.init(id:)) },
            trend: try container.decodeIfPresent(Bool.self, forKey: .trend) ?? true,
            split: try container.decodeIfPresent(Bool.self, forKey: .split) ?? true,
            perSurface: try container.decodeIfPresent(String.self, forKey: .perSurface).flatMap(Metric.init(id:)) ?? .activeToday,
            names: try container.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(big.map(\.id), forKey: .big)
        try container.encode(rows.map { $0.map(\.id) }, forKey: .rows)
        try container.encode(trend, forKey: .trend)
        try container.encode(split, forKey: .split)
        if perSurface != .activeToday { try container.encode(perSurface.id, forKey: .perSurface) }
        // Names of numbers taken off the card go with them.
        let named = names.filter { name in metrics.contains { $0.id == name.key } }
        if !named.isEmpty { try container.encode(named, forKey: .names) }
        try container.encode(Self.version, forKey: .v)
    }

    /// Whether a saved layout comes from this version's cards.
    struct Version: Decodable {
        var v: Int?
    }
}

/// One event a project sent in the last 7 days, for picking what to count.
public struct EventStat: Hashable, Sendable, Identifiable {
    public var name: String
    public var people: Int
    public var times: Int

    public var id: String { name }

    public init(name: String, people: Int, times: Int) {
        self.name = name
        self.people = people
        self.times = times
    }

    /// Names that look like a sign-up, listed first when choosing how to count new users.
    public var looksLikeSignup: Bool {
        let lower = name.lowercased()
        return ["sign_up", "signup", "signed_up", "sign up", "signed up", "register", "account_created", "account created", "user_created"]
            .contains { lower.contains($0) }
    }

    /// PostHog's bookkeeping events, which say nothing about use.
    public static let hidden: Set<String> = ["$set", "$identify", "$groupidentify", "$create_alias", "$feature_flag_called", "$merge_dangerously", "$pageleave", "$web_vitals", "$snapshot", "$exception", "$feature_view", "$feature_interaction"]
}

/// Revenue and orders today and over the last 7 and 30 days counting today (`Metric.sales`), with the 7 and 30 days
/// before as the windows' references, added up from daily totals.
public struct SalesWindows: Equatable, Sendable {
    /// Days of daily totals needed: the last 30 and the 30 before.
    public static let lookbackDays = 60

    public var values: [Metric: Double]
    public var previous: [Metric: Double]

    /// `newestFirst` starts today and reaches `lookbackDays` back; missing days count as nothing. Orders are left out
    /// when the source does not count them (nil).
    public init(newestFirst days: [(revenue: Double, orders: Double?)]) {
        func revenue(_ range: Range<Int>) -> Double { days[range.clamped(to: days.indices)].reduce(0) { $0 + $1.revenue } }
        values = [.revenue: revenue(0..<1), .revenueWeek: revenue(0..<7), .revenueMonth: revenue(0..<30)]
        if days.contains(where: { $0.orders != nil }) {
            func orders(_ count: Int) -> Double { days.prefix(count).reduce(0) { $0 + ($1.orders ?? 0) } }
            values[.orders] = orders(1)
            values[.ordersWeek] = orders(7)
            values[.ordersMonth] = orders(30)
        }
        previous = [.revenueWeek: revenue(7..<14), .revenueMonth: revenue(30..<Self.lookbackDays)]
    }
}

extension String {
    fileprivate func dropPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
