import Foundation

/// Reads an account's captured payments and successful refunds. Refunds have their own dates and pagination.
public struct StripeClient: Sendable {
    let key: String
    let http: HTTPClient
    static let pageLimit = 20

    public init(key: String, http: HTTPClient = HTTPClient()) {
        self.key = key
        self.http = http
    }

    public init(credential: Credential, http: HTTPClient = HTTPClient()) throws {
        switch credential {
        case .token(let key): self.init(key: key.value, http: http)
        case .oauth(let token):
            guard let access = token.accessToken, !access.isEmpty else { throw SourceError.unauthorized(.stripe) }
            self.init(key: access, http: http)
        case .signingKey: throw SourceError.missingCredential(.stripe)
        }
    }

    public static func accepts(_ key: String) -> Bool {
        isSandboxKey(key) || key.hasPrefix("rk_live_")
    }

    public static func isSandboxKey(_ key: String) -> Bool {
        key.hasPrefix("rk_test_") || key.hasPrefix("rkcs_test_")
    }

    public struct Account: Decodable, Sendable {
        public let id: String
        let default_currency: String
        struct Profile: Decodable { let name: String? }
        let business_profile: Profile?
        public var name: String { business_profile?.name ?? "Stripe" }
        public var currency: String { default_currency.uppercased() }

        public func link(connectionId: UUID?, sandbox: Bool) -> SourceLink {
            SourceLink(connector: .stripe, connectionId: connectionId, resourceId: (sandbox ? "test:" : "live:") + id,
                       name: name + (sandbox ? " (Sandbox)" : ""), details: ["currency": .string(currency)])
        }
    }

    public func verify() async throws -> Account {
        async let account = http.decode(Account.self, request("account"), connector: .stripe)
        async let charges = page("charges", [.init(name: "limit", value: "1")])
        async let refunds = page("refunds", [.init(name: "limit", value: "1")])
        return try await (account, charges, refunds).0
    }

    func request(_ path: String, _ query: [URLQueryItem] = []) -> URLRequest {
        let url = URL(string: "https://api.stripe.com/v1/")!.appendingPathComponent(path)
        var request = URLRequest(url: query.isEmpty ? url : url.appendingQuery(query))
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("2025-09-30.clover", forHTTPHeaderField: "Stripe-Version")
        return request
    }

    private struct Payment: Decodable {
        struct Balance: Decodable { let amount, net: Int; let currency: String }
        struct Billing: Decodable {
            struct Address: Decodable { let country: String? }
            let address: Address?
        }
        let id, currency: String
        let created, amount: Int
        let status: String?
        let captured: Bool?
        let amount_captured: Int?
        let charge: String?
        let billing_details: Billing?
        let balance_transaction: Balance?
    }

    private struct Page: Decodable { let data: [Payment]; let has_more: Bool }

    private func page(_ path: String, _ query: [URLQueryItem]) async throws -> Page {
        try await http.decode(Page.self, request(path, query + [.init(name: "expand[]", value: "data.balance_transaction")]), connector: .stripe)
    }

    /// An indexed created-time interval on each endpoint, at most 2,000 objects per endpoint. A truncated read
    /// fails as a whole so the refresh can keep the last good totals.
    func days(project: Project, ending end: Date, count: Int, orders: Bool, byCountry: Bool = false) async throws -> [RevenueDetail.Day] {
        guard (1...AskSpan.maxDays).contains(count) else { throw SourceError.invalidResponse(.stripe, "date range") }
        let last = AskDay(end, in: .gmt).start(in: .gmt)
        let first = last.addingTimeInterval(-Double(count - 1) * 86400)
        let start = Int(first.timeIntervalSince1970)
        return try await buckets(project: project, from: first, to: end, count: count, pageLimit: Self.pageLimit, orders: orders, byCountry: byCountry) { created in
            count - 1 - (created - start) / 86400
        }
    }

    /// Every UTC month from `RevenueMonths.earliest` through `now`'s, split by country; at most `monthPageLimit` pages
    /// per endpoint, past which the read fails rather than undercount.
    func months(project: Project, now: Date) async throws -> RevenueMonths {
        let starts = RevenueMonths.monthStarts(now: now, in: .gmt)
        guard let first = starts.last else { throw SourceError.invalidResponse(.stripe, "date range") }
        let bounds = starts.map { Int($0.timeIntervalSince1970) }
        let days = try await buckets(project: project, from: first, to: now, count: starts.count, pageLimit: Self.monthPageLimit, orders: false, byCountry: true) { created in
            bounds.firstIndex { $0 <= created }
        }
        let byMonth = Dictionary(uniqueKeysWithValues: zip(starts, days).map { (RevenueMonths.key($0.0, in: .gmt), $0.1) })
        return RevenueMonths.from(byMonth, projectId: project.id, now: now, in: .gmt)
    }

    /// Pages a month's read may take per endpoint: 5,000 payments and 5,000 refunds.
    static let monthPageLimit = 50

    /// Payments and refunds created from `first` through `end`, added into `count` buckets by `bucket` (from the
    /// creation time).
    private func buckets(project: Project, from first: Date, to end: Date, count: Int, pageLimit: Int, orders: Bool, byCountry: Bool, bucket: @escaping @Sendable (Int) -> Int?) async throws -> [RevenueDetail.Day] {
        let query = [URLQueryItem(name: "created[gte]", value: String(Int(first.timeIntervalSince1970))),
                     URLQueryItem(name: "created[lte]", value: String(Int(end.timeIntervalSince1970))),
                     URLQueryItem(name: "limit", value: "100")]
        func read(_ path: String, refunds: Bool) async throws -> [RevenueDetail.Day] {
            var empty = RevenueDetail.Day(proceeds: 0)
            empty.refundSummary = .init(revenue: 0, orders: 0)
            var days = Array(repeating: empty, count: count)
            var cursor: String?
            for _ in 0..<pageLimit {
                try Task.checkCancellation()
                let next = cursor.map { [URLQueryItem(name: "starting_after", value: $0)] } ?? []
                let result = try await page(path, query + next)
                for payment in result.data where payment.status == "succeeded" && (refunds || payment.captured == true) {
                    guard payment.created >= Int(first.timeIntervalSince1970), payment.created <= Int(end.timeIntervalSince1970) else { continue }
                    guard let index = bucket(payment.created), days.indices.contains(index) else { continue }
                    let currency = project.revenueCurrency
                    let divisor = Self.divisor(currency)
                    let amount: Double
                    let net: Double?
                    if let balance = payment.balance_transaction, balance.currency.uppercased() == currency {
                        amount = Double(balance.amount) / divisor
                        net = Double(balance.net) / divisor
                    } else if payment.currency.uppercased() == currency {
                        amount = Double(refunds ? -payment.amount : payment.amount_captured ?? payment.amount) / divisor
                        net = nil
                    } else {
                        throw SourceError.invalidResponse(.stripe, String(localized: "无法按账户币种汇总这笔交易", bundle: .module))
                    }
                    let country = payment.billing_details?.address?.country ?? "unknown"
                    days[index].revenue += amount
                    if refunds {
                        days[index].refundSummary?.orders += 1
                        days[index].refundSummary?.revenue -= amount
                    } else {
                        days[index].orders += 1
                    }
                    days[index].proceeds = days[index].proceeds.flatMap { sum in net.map { sum + $0 } }
                    if orders || byCountry {
                        var slice = days[index].split[.country]?[country] ?? .init(revenue: 0, orders: 0)
                        slice.revenue += amount
                        slice.orders += refunds ? 0 : 1
                        days[index].split[.country, default: [:]][country] = slice
                    }
                    if orders {
                        var order = Order(id: payment.id, projectId: project.id, date: Date(timeIntervalSince1970: Double(payment.created)),
                                          amount: amount, product: nil, country: country == "unknown" ? nil : country, store: "stripe", proceeds: net)
                        order.stripeChargeId = refunds ? payment.charge : payment.id
                        days[index].sales.append(order)
                    }
                }
                if !result.has_more { return days }
                guard let last = result.data.last?.id, last != cursor else { throw SourceError.invalidResponse(.stripe, "pagination") }
                cursor = last
            }
            throw SourceError.invalidResponse(.stripe, String(localized: "该时段的交易超过读取上限", bundle: .module))
        }
        async let payments = read("charges", refunds: false)
        async let refunds = read("refunds", refunds: true)
        var days = try await payments
        for (index, day) in try await refunds.enumerated() {
            days[index].add(day)
            if orders { days[index].sales.sort { $0.date > $1.date } }
        }
        return days
    }

    /// Stripe charges in minor units. ISK and UGX use two decimal places in the API for backwards compatibility.
    static func divisor(_ currency: String) -> Double {
        switch currency {
        case "BIF", "CLP", "DJF", "GNF", "JPY", "KMF", "KRW", "MGA", "PYG", "RWF", "VND", "VUV", "XAF", "XOF", "XPF": 1
        case "BHD", "JOD", "KWD", "OMR", "TND": 1000
        default: 100
        }
    }
}
