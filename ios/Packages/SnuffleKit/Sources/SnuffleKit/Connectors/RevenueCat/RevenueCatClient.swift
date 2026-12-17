import Foundation

public struct RevenueCatProject: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// RevenueCat API v2 with a secret key. Charts & Metrics allow 25 requests a minute, so a refresh makes one revenue call
/// (the daily chart, which holds every window) and reads the overview at most once an hour.
public struct RevenueCatClient: Sendable {
    public static let base = URL(string: "https://api.revenuecat.com/v2/")!
    public var secretKey: String
    public var http: HTTPClient

    public init(secretKey: String, http: HTTPClient = HTTPClient()) {
        self.secretKey = secretKey
        self.http = http
    }

    public func projects() async throws -> [RevenueCatProject] {
        struct Page: Decodable {
            struct Item: Decodable { let id: String; let name: String }
            let items: [Item]
        }
        let page: Page = try await http.decode(Page.self, request("projects", query: [URLQueryItem(name: "limit", value: "100")]), connector: .revenueCat)
        return page.items.map { RevenueCatProject(id: $0.id, name: $0.name) }
    }

    /// The default Revenue chart measure and transactions on one UTC calendar date, in USD.
    public struct DaySales: Equatable, Sendable {
        public var revenue: Double = 0
        /// Nil when the chart has no transactions measure.
        public var transactions: Double?
    }

    /// Revenue and transactions per UTC calendar date from the Charts API, keyed "yyyy-MM-dd". One request for the
    /// whole range; today, still incomplete, holds its running total, as the revenue metric does.
    public func dailySales(projectId: String, from: String, to: String) async throws -> [String: DaySales] {
        let chart: Chart = try await http.decode(Chart.self, request(Self.chartPath(.revenue, projectId: projectId), query: Self.chartQuery(from: from, to: to)), connector: .revenueCat)
        return Self.dailySales(from: chart)
    }

    struct Chart: Decodable {
        struct Measure: Decodable { let display_name: String }
        struct Segment: Decodable { let display_name: String; let is_total: Bool? }
        /// `cohort` is the day's start; a chart of how things stand now has none. `segment` points into `segments`.
        struct Value: Decodable { let cohort: Double?; let measure: Int; let segment: Int?; let value: Double? }
        let measures: [Measure]?
        let segments: [Segment]?
        let values: [Value]

        /// The index of the measure named `name`, any case.
        func latestCount(_ name: String) -> Int? {
            guard let index = measure(name), let value = values.last(where: { $0.measure == index })?.value else { return nil }
            return Int(value.rounded())
        }

        func measure(_ name: String) -> Int? {
            measures?.firstIndex { $0.display_name.lowercased() == name }
        }
    }

    /// Values come as one row per day and measure, found by name; revenue falls back to the first measure.
    static func dailySales(from chart: Chart) -> [String: DaySales] {
        let revenueMeasure = chart.measure("revenue") ?? 0
        let transactionsMeasure = chart.measure("transactions")
        var byDay: [String: DaySales] = [:]
        for value in chart.values {
            guard let cohort = value.cohort else { continue }
            let day = utcDate(Date(timeIntervalSince1970: cohort))
            if value.measure == revenueMeasure {
                byDay[day, default: DaySales()].revenue += value.value ?? 0
            } else if value.measure == transactionsMeasure {
                byDay[day, default: DaySales()].transactions = (byDay[day]?.transactions ?? 0) + (value.value ?? 0)
            }
        }
        return byDay
    }

    /// The windows (`SalesWindows`) of the UTC dates through `today`, from `dailySales` reaching
    /// `SalesWindows.lookbackDays` back.
    static func windows(_ byDay: [String: DaySales], today: Date) -> SalesWindows {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = (0..<SalesWindows.lookbackDays).map { byDay[utcDate(calendar.date(byAdding: .day, value: -$0, to: today)!)] ?? DaySales() }
        let counted = days.contains { $0.transactions != nil }
        return SalesWindows(newestFirst: days.map { ($0.revenue, counted ? $0.transactions ?? 0 : nil) })
    }

    public func overview(projectId: String) async throws -> SubscriptionOverview {
        Self.overview(from: try await overviewMetrics(projectId: projectId))
    }

    /// Every number of the overview by its id, in USD: `mrr`, `active_subscriptions`, `active_trials`, `revenue` (28
    /// days), `new_customers` (28 days), `active_users` (28 days), as RevenueCat lists them.
    public func overviewMetrics(projectId: String) async throws -> [(id: String, value: Double)] {
        struct Response: Decodable {
            struct Metric: Decodable { let id: String; let value: Double }
            let metrics: [Metric]
        }
        let response: Response = try await http.decode(Response.self, request(Self.overviewPath(projectId), query: [
            URLQueryItem(name: "currency", value: "USD")
        ]), connector: .revenueCat)
        return response.metrics.map { ($0.id, $0.value) }
    }

    static func overviewPath(_ projectId: String) -> String { "projects/\(projectId)/metrics/overview" }

    /// The Charts API's charts 问问 reads, by their API name.
    public enum ChartName: String, CaseIterable, Sendable {
        /// Revenue and transactions.
        case revenue
        case customersNew = "customers_new"
        /// Active subscriptions.
        case actives
        case mrr
        /// Refunded revenue and refunded transactions.
        case refunds
    }

    /// One chart per UTC calendar date from `from` through `to` (days, `resolution` 0), each day's value of every
    /// measure by its lowercased display name ("revenue", "transactions", "refunded revenue").
    public func chart(_ name: ChartName, projectId: String, from: String, to: String) async throws -> [String: [String: Double]] {
        let chart: Chart = try await http.decode(Chart.self, request(Self.chartPath(name, projectId: projectId), query: Self.chartQuery(from: from, to: to)), connector: .revenueCat)
        return Self.measures(from: chart)
    }

    static func chartPath(_ name: ChartName, projectId: String) -> String { "projects/\(projectId)/charts/\(name.rawValue)" }

    static func chartQuery(from: String, to: String, monthly: Bool = false) -> [URLQueryItem] {
        [
            URLQueryItem(name: "start_date", value: from),
            URLQueryItem(name: "end_date", value: to),
            URLQueryItem(name: "resolution", value: monthly ? monthResolution : "0"),
            URLQueryItem(name: "currency", value: "USD")
        ]
    }

    /// The request as 问问 shows it under "口径": path and query, never the key.
    static func described(_ path: String, query: [URLQueryItem] = [URLQueryItem(name: "currency", value: "USD")]) -> String {
        "GET " + base.appending(path: path).appendingQuery(query).absoluteString
    }

    static func measures(from chart: Chart) -> [String: [String: Double]] {
        let names = chart.measures?.map { $0.display_name.lowercased() } ?? []
        var byDay: [String: [String: Double]] = [:]
        for value in chart.values {
            guard let cohort = value.cohort, let number = value.value, names.indices.contains(value.measure) else { continue }
            // A segmented chart also lists each day's total, which the segments already add up to.
            if let index = value.segment, chart.segments?.indices.contains(index) == true, chart.segments?[index].is_total == true { continue }
            byDay[utcDate(Date(timeIntervalSince1970: cohort)), default: [:]][names[value.measure], default: 0] += number
        }
        return byDay
    }

    static func overview(from metrics: [(String, Double)]) -> SubscriptionOverview {
        let byId = Dictionary(metrics, uniquingKeysWith: { first, _ in first })
        return SubscriptionOverview(
            mrr: byId["mrr"],
            activeSubscriptions: byId["active_subscriptions"].map { Int($0) },
            activeTrials: byId["active_trials"].map { Int($0) },
            revenueLast28Days: byId["revenue"]
        )
    }

    // MARK: The 收入 tab

    /// The 收入 tab's `RevenueDetail.span` UTC dates through `today`: revenue split by country, plan length, kind
    /// and store, and proceeds by country, five charts read together, each day's orders worked out from the splits
    /// (`OrderMatching`). The names of the parts are read once per launch.
    public func salesDays(projectId: String, for project: UUID, today: Date, breakdownOnly: Bool = false) async throws -> [RevenueDetail.Day] {
        let from = Self.utcDate(today.addingTimeInterval(-Double(RevenueDetail.span - 1) * 86_400)), to = Self.utcDate(today)
        async let names = Self.options.names(for: projectId) { try await revenueOptions(projectId: projectId) }
        async let country = revenue(projectId: projectId, by: "country", from: from, to: to)
        async let plan = revenue(projectId: projectId, by: "product_duration", from: from, to: to)
        async let kind = revenue(projectId: projectId, by: "transaction_type", from: from, to: to)
        async let store = revenue(projectId: projectId, by: "store", from: from, to: to)
        async let proceeds = breakdownOnly ? [:] : revenue(projectId: projectId, by: "country", from: from, to: to, proceeds: true)
        return Self.days(
            splits: [.country: try await country, .plan: try await plan, .kind: try await kind, .store: try await store],
            proceeds: try await proceeds, names: try await names, project: project, today: today, breakdownOnly: breakdownOnly
        )
    }

    /// The option ids of the revenue chart's filters ("country", "store", "product_duration", "transaction_type"), by
    /// the name RevenueCat shows: a split chart names its parts only by those names.
    public func revenueOptions(projectId: String) async throws -> [String: [String: String]] {
        struct Response: Decodable {
            struct Filter: Decodable { let id: String; let options: [Option]? }
            struct Option: Decodable { let id: String; let display_name: String }
            let filters: [Filter]
        }
        let response: Response = try await http.decode(Response.self, request("projects/\(projectId)/charts/revenue/options", query: []), connector: .revenueCat)
        return Dictionary(response.filters.map { filter in
            (filter.id, Dictionary((filter.options ?? []).map { ($0.display_name, $0.id) }, uniquingKeysWith: { first, _ in first }))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Revenue (or `proceeds`, what is left after the store's fee and taxes) and transactions per UTC date and part of
    /// `segment`, keyed "yyyy-MM-dd" and then by the part's name. The total is left out.
    public func revenue(projectId: String, by segment: String, from: String, to: String, proceeds: Bool = false, monthly: Bool = false) async throws -> [String: [String: DaySales]] {
        var query = [URLQueryItem(name: "segment", value: segment)]
        if proceeds { query.append(URLQueryItem(name: "selectors", value: #"{"revenue_type":"proceeds"}"#)) }
        let chart: Chart = try await http.decode(Chart.self, request("projects/\(projectId)/charts/revenue", query: query + [
            URLQueryItem(name: "start_date", value: from),
            URLQueryItem(name: "end_date", value: to),
            URLQueryItem(name: "resolution", value: monthly ? Self.monthResolution : "0"),
            URLQueryItem(name: "currency", value: "USD")
        ]), connector: .revenueCat)
        return Self.segmentedSales(from: chart)
    }

    static func segmentedSales(from chart: Chart) -> [String: [String: DaySales]] {
        let revenueMeasure = chart.measure("revenue") ?? 0
        let transactionsMeasure = chart.measure("transactions")
        let segments = chart.segments ?? []
        var byDay: [String: [String: DaySales]] = [:]
        for value in chart.values {
            guard let cohort = value.cohort, let index = value.segment, segments.indices.contains(index), segments[index].is_total != true else { continue }
            let day = utcDate(Date(timeIntervalSince1970: cohort)), name = segments[index].display_name
            var sales = byDay[day]?[name] ?? DaySales()
            if value.measure == revenueMeasure {
                sales.revenue += value.value ?? 0
            } else if value.measure == transactionsMeasure {
                sales.transactions = (sales.transactions ?? 0) + (value.value ?? 0)
            } else {
                continue
            }
            byDay[day, default: [:]][name] = sales
        }
        return byDay
    }

    /// `RevenueDetail`'s days from the revenue `splits` and the `proceeds` by country (each keyed by UTC date, then
    /// by the name RevenueCat shows, which `names` turns into option ids), newest first, with each day's orders.
    static func days(
        splits: [RevenueDetail.Split: [String: [String: DaySales]]], proceeds: [String: [String: DaySales]], names: [String: [String: String]],
        project: UUID, today: Date, breakdownOnly: Bool = false
    ) -> [RevenueDetail.Day] {
        let filters: [RevenueDetail.Split: String] = [.country: "country", .plan: "product_duration", .kind: "transaction_type", .store: "store"]
        func id(_ name: String, in split: RevenueDetail.Split) -> String {
            let id = names[filters[split]!]?[name] ?? name
            if id.lowercased() == "unknown" { return "unknown" }
            return split == .kind ? Order.Kind(revenueCat: id).rawValue : id
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let ways: [RevenueDetail.Split] = [.country, .plan, .kind, .store]
        return (0..<RevenueDetail.span).map { offset in
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -offset, to: today)!)
            let key = utcDate(start)
            var split: [RevenueDetail.Split: [String: RevenueDetail.Slice]] = [:]
            for way in ways {
                for (name, sales) in splits[way]?[key] ?? [:] {
                    var slice = split[way]?[id(name, in: way)] ?? RevenueDetail.Slice(revenue: 0, orders: 0)
                    slice.revenue += sales.revenue
                    slice.orders += Int((sales.transactions ?? 0).rounded())
                    split[way, default: [:]][id(name, in: way)] = slice
                }
            }
            split = split.mapValues { $0.filter { abs($0.value.revenue) > 0.004 || $0.value.orders != 0 } }
            let countries = split[.country] ?? [:]
            let net = (proceeds[key] ?? [:]).reduce(into: [String: Double]()) { $0[id($1.key, in: .country), default: 0] += $1.value.revenue }
            var day = RevenueDetail.Day(
                revenue: OrderMatching.rounded(countries.values.reduce(0) { $0 + $1.revenue }),
                orders: countries.values.reduce(0) { $0 + $1.orders },
                proceeds: OrderMatching.rounded(net.values.reduce(0, +)),
                split: split
            )
            day.ordersKnown = !ways.contains { way in
                splits[way]?[key]?.values.contains(where: { $0.transactions == nil }) == true
            }
            if breakdownOnly {
                day.proceeds = nil
                return day
            }
            if let pieces = OrderMatching.pieces(ways.map { split[$0] ?? [:] }) {
                day.sales = pieces.map { piece in
                    let country = piece.keys[0], countryRevenue = countries[country]?.revenue ?? 0
                    // A country's proceeds shared by its orders in proportion: exact when it has one.
                    let share = abs(countryRevenue) > 0.004 ? net[country].map { OrderMatching.rounded($0 * piece.amount / countryRevenue) } : nil
                    func known(_ key: String) -> String? { key == "unknown" ? nil : key }
                    return Order(
                        id: "rc:\(key):\(piece.keys.joined(separator: ":")):\(Int((piece.amount * 100).rounded()))", projectId: project, date: start,
                        amount: piece.amount, product: nil, country: known(country), kind: Order.Kind(rawValue: piece.keys[2]), plan: known(piece.keys[1]),
                        store: known(piece.keys[3]), proceeds: share, count: piece.count > 1 ? piece.count : nil, dayOnly: true
                    )
                }
                .sorted { $0.amount > $1.amount }
            } else if day.orders > 0 || abs(day.revenue) > 0.004 {
                // Orders that cannot be told apart: one row for the day.
                day.sales = [Order(id: "rc:\(key):all", projectId: project, date: start, amount: day.revenue, product: nil, country: nil, proceeds: day.proceeds, count: day.orders, dayOnly: true)]
            }
            return day
        }
    }

    // MARK: Months

    /// The Charts API's resolution for calendar months (0 is days).
    static let monthResolution = "2"

    /// Revenue and transactions in each UTC month from `RevenueMonths.earliest` through `today`'s, one chart; with
    /// `splits`, four charts read together, each month split by country, plan length, kind and store.
    public func months(projectId: String, for project: UUID, today: Date, splits: Bool) async throws -> RevenueMonths {
        let utc = TimeZone(identifier: "UTC")!
        let from = Self.utcDate(RevenueMonths.monthStarts(now: today, in: utc).last ?? today), to = Self.utcDate(today)
        guard splits else {
            let chart: Chart = try await http.decode(Chart.self, request(Self.chartPath(.revenue, projectId: projectId), query: Self.chartQuery(from: from, to: to, monthly: true)), connector: .revenueCat)
            let byMonth = Self.dailySales(from: chart).reduce(into: [String: RevenueDetail.Day]()) { months, entry in
                var month = months[String(entry.key.prefix(7)), default: RevenueDetail.Day()]
                month.revenue += entry.value.revenue
                month.orders += Int((entry.value.transactions ?? 0).rounded())
                month.ordersKnown = month.ordersKnown && entry.value.transactions != nil
                months[String(entry.key.prefix(7))] = month
            }
            return RevenueMonths.from(byMonth, projectId: project, now: today, in: utc)
        }
        async let names = Self.options.names(for: projectId) { try await revenueOptions(projectId: projectId) }
        async let country = revenue(projectId: projectId, by: "country", from: from, to: to, monthly: true)
        async let plan = revenue(projectId: projectId, by: "product_duration", from: from, to: to, monthly: true)
        async let kind = revenue(projectId: projectId, by: "transaction_type", from: from, to: to, monthly: true)
        async let store = revenue(projectId: projectId, by: "store", from: from, to: to, monthly: true)
        let byKey = Self.splitDays(
            splits: [.country: try await country, .plan: try await plan, .kind: try await kind, .store: try await store], names: try await names
        )
        let byMonth = byKey.reduce(into: [String: RevenueDetail.Day]()) { months, entry in months[String(entry.key.prefix(7)), default: RevenueDetail.Day()].add(entry.value) }
        return RevenueMonths.from(byMonth, projectId: project, now: today, in: utc)
    }

    /// Each date's money from the revenue `splits` (keyed by date, then by the name RevenueCat shows, which `names`
    /// turns into option ids): totals from the countries, no orders listed.
    static func splitDays(splits: [RevenueDetail.Split: [String: [String: DaySales]]], names: [String: [String: String]]) -> [String: RevenueDetail.Day] {
        let ways: [RevenueDetail.Split] = [.country, .plan, .kind, .store]
        let keys = Set(splits.values.flatMap(\.keys))
        return Dictionary(uniqueKeysWithValues: keys.map { key in
            var split: [RevenueDetail.Split: [String: RevenueDetail.Slice]] = [:]
            for way in ways {
                for (name, sales) in splits[way]?[key] ?? [:] {
                    let id = partId(name, in: way, names: names)
                    var slice = split[way]?[id] ?? RevenueDetail.Slice(revenue: 0, orders: 0)
                    slice.revenue += sales.revenue
                    slice.orders += Int((sales.transactions ?? 0).rounded())
                    split[way, default: [:]][id] = slice
                }
            }
            split = split.mapValues { $0.filter { abs($0.value.revenue) > 0.004 || $0.value.orders != 0 } }
            let countries = split[.country] ?? [:]
            var day = RevenueDetail.Day(
                revenue: OrderMatching.rounded(countries.values.reduce(0) { $0 + $1.revenue }),
                orders: countries.values.reduce(0) { $0 + $1.orders },
                split: split
            )
            day.ordersKnown = !ways.contains { way in splits[way]?[key]?.values.contains(where: { $0.transactions == nil }) == true }
            return (key, day)
        })
    }

    /// The option id of a part RevenueCat names `name` in `split`'s filter; kinds as `Order.Kind`.
    static func partId(_ name: String, in split: RevenueDetail.Split, names: [String: [String: String]]) -> String {
        let filters: [RevenueDetail.Split: String] = [.country: "country", .plan: "product_duration", .kind: "transaction_type", .store: "store"]
        let id = names[filters[split]!]?[name] ?? name
        if id.lowercased() == "unknown" { return "unknown" }
        return split == .kind ? Order.Kind(revenueCat: id).rawValue : id
    }

    /// Subscriptions now, and over the `RevenueDetail.span` UTC dates through `today` (the MRR from a day earlier, so
    /// it reaches 30 days back): three charts read together.
    public func subscriptions(projectId: String, today: Date) async throws -> RevenueDetail.Subscriptions {
        async let status = subscriptionStatus(projectId: projectId)
        async let movement = self.movement(projectId: projectId, ending: today, days: RevenueDetail.span)
        async let mrr = chart("mrr", projectId: projectId, query: Self.range(ending: today, days: RevenueDetail.span + 1) + [URLQueryItem(name: "currency", value: "USD")])
        return Self.subscriptions(status: try await status, movement: try await movement, mrr: try await mrr, today: today)
    }

    static func range(ending today: Date, days: Int) -> [URLQueryItem] {
        [
            URLQueryItem(name: "start_date", value: Self.utcDate(today.addingTimeInterval(-Double(days - 1) * 86_400))),
            URLQueryItem(name: "end_date", value: Self.utcDate(today)),
            URLQueryItem(name: "resolution", value: "0")
        ]
    }

    func movement(projectId: String, ending today: Date, days: Int) async throws -> Chart {
        try await chart("actives_movement", projectId: projectId, query: Self.range(ending: today, days: days))
    }

    func subscriptionStatus(projectId: String) async throws -> Chart {
        try await chart("subscription_status", projectId: projectId, query: [])
    }

    private func chart(_ name: String, projectId: String, query: [URLQueryItem]) async throws -> Chart {
        try await http.decode(Chart.self, request("projects/\(projectId)/charts/\(name)", query: query), connector: .revenueCat)
    }

    static func subscriptions(status: Chart, movement: Chart, mrr: Chart, today: Date) -> RevenueDetail.Subscriptions {
        let started = zip(daily(movement, "new actives", today: today), daily(movement, "resubscription actives", today: today)).map { Int(($0 + $1).rounded()) }
        return RevenueDetail.Subscriptions(
            active: status.latestCount("total active subscriptions") ?? 0,
            renewing: status.latestCount("active subscriptions set to renew") ?? 0,
            cancelling: status.latestCount("active subscriptions set to cancel") ?? 0,
            billingIssue: status.latestCount("active subscriptions billing issue") ?? 0,
            mrr: daily(mrr, "mrr", today: today, days: RevenueDetail.span + 1),
            started: started,
            // A churn RevenueCat takes back later shows as a negative day: only a range adds up.
            churned: daily(movement, "churned actives", today: today).map { Int($0.rounded()) },
            readAt: today
        )
    }

    /// A measure's value on each of the `days` UTC dates through `today`, today first; nothing is 0.
    static func daily(_ chart: Chart, _ name: String, today: Date, days: Int = RevenueDetail.span) -> [Double] {
        guard let measure = chart.measure(name) else { return Array(repeating: 0, count: days) }
        var byDay: [String: Double] = [:]
        for value in chart.values where value.measure == measure {
            guard let cohort = value.cohort else { continue }
            byDay[utcDate(Date(timeIntervalSince1970: cohort))] = value.value ?? 0
        }
        return (0..<days).map { byDay[utcDate(today.addingTimeInterval(-Double($0) * 86_400))] ?? 0 }
    }

    /// The names of each RevenueCat project's chart options, read once per launch: they change only when RevenueCat
    /// adds one.
    static let options = OptionNames()

    actor OptionNames {
        private var byProject: [String: [String: [String: String]]] = [:]

        func names(for projectId: String, read: @Sendable () async throws -> [String: [String: String]]) async throws -> [String: [String: String]] {
            if let names = byProject[projectId] { return names }
            let names = try await read()
            byProject[projectId] = names
            return names
        }
    }

    func request(_ path: String, query: [URLQueryItem]) -> URLRequest {
        var request = URLRequest(url: Self.base.appending(path: path).appendingQuery(query))
        request.setValue("Bearer \(secretKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        return request
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// RevenueCat reports by UTC calendar date.
    public static func utcDate(_ date: Date) -> String {
        let parts = utcCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}
