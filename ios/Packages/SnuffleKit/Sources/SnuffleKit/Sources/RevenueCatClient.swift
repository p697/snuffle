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
        let page: Page = try await http.decode(Page.self, request("projects", query: [URLQueryItem(name: "limit", value: "100")]), platform: .revenueCat)
        return page.items.map { RevenueCatProject(id: $0.id, name: $0.name) }
    }

    /// Gross revenue and transactions on one UTC calendar date, in USD.
    public struct DaySales: Equatable, Sendable {
        public var revenue: Double = 0
        /// Nil when the chart has no transactions measure.
        public var transactions: Double?
    }

    /// Revenue and transactions per UTC calendar date from the Charts API, keyed "yyyy-MM-dd". One request for the
    /// whole range; today, still incomplete, holds its running total, as the revenue metric does.
    public func dailySales(projectId: String, from: String, to: String) async throws -> [String: DaySales] {
        let chart: Chart = try await http.decode(Chart.self, request(Self.chartPath(.revenue, projectId: projectId), query: Self.chartQuery(from: from, to: to)), platform: .revenueCat)
        return Self.dailySales(from: chart)
    }

    struct Chart: Decodable {
        struct Measure: Decodable { let display_name: String }
        struct Value: Decodable { let cohort: Double; let measure: Int; let value: Double? }
        let measures: [Measure]?
        let values: [Value]
    }

    /// Values come as one row per day and measure, found by name; revenue falls back to the first measure.
    static func dailySales(from chart: Chart) -> [String: DaySales] {
        let names = chart.measures?.map { $0.display_name.lowercased() } ?? []
        let revenueMeasure = names.firstIndex(of: "revenue") ?? 0
        let transactionsMeasure = names.firstIndex(of: "transactions")
        var byDay: [String: DaySales] = [:]
        for value in chart.values {
            let day = utcDate(Date(timeIntervalSince1970: value.cohort))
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
        ]), platform: .revenueCat)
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
        let chart: Chart = try await http.decode(Chart.self, request(Self.chartPath(name, projectId: projectId), query: Self.chartQuery(from: from, to: to)), platform: .revenueCat)
        return Self.measures(from: chart)
    }

    static func chartPath(_ name: ChartName, projectId: String) -> String { "projects/\(projectId)/charts/\(name.rawValue)" }

    static func chartQuery(from: String, to: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "start_date", value: from),
            URLQueryItem(name: "end_date", value: to),
            URLQueryItem(name: "resolution", value: "0"),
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
            guard let number = value.value, names.indices.contains(value.measure) else { continue }
            byDay[utcDate(Date(timeIntervalSince1970: value.cohort)), default: [:]][names[value.measure], default: 0] += number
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

    private func request(_ path: String, query: [URLQueryItem]) -> URLRequest {
        var request = URLRequest(url: Self.base.appending(path: path).appendingQuery(query))
        request.setValue("Bearer \(secretKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        return request
    }

    /// RevenueCat reports by UTC calendar date.
    public static func utcDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}
