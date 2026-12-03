import Foundation

/// Who paid an order. RevenueCat lists no transactions, and its customers come in no useful order with no filter, so
/// the order's customer is looked for among every customer: those the order could be (seen by its day, on its store's
/// platform), likeliest first, are checked against their own events until one per order fits. This needs a key with
/// RevenueCat's "Customer information" read permission, and stops past `maxCustomers` customers.
extension RevenueCatClient {
    /// Customers looked through at most: 200 pages, about two minutes' read at worst.
    public static let maxCustomers = 20_000
    /// Customers whose events are read at most for one order. A sale made in the app has a few dozen candidates; a
    /// renewal can have thousands, its customer seldom in the first hundred (measured on a project of 6,000).
    static let checks = 300
    /// Events read at a time, and at most this many each `checkPace`: Customer information allows 480 requests a minute.
    static let checksAtOnce = 8
    static let checkPace: Duration = .milliseconds(1200)

    /// A customer as the list gives it.
    struct Customer: Decodable, Hashable, Sendable {
        let id: String
        let first_seen_at: Double
        let last_seen_at: Double?
        let last_seen_country: String?
        let last_seen_platform: String?
        let last_seen_app_version: String?

        var firstSeen: Date { Date(timeIntervalSince1970: first_seen_at / 1000) }
        var lastSeen: Date? { last_seen_at.map { Date(timeIntervalSince1970: $0 / 1000) } }
    }

    struct Event: Decodable, Sendable {
        struct Body: Decodable, Sendable {
            let price: Double?
            let price_in_purchased_currency: Double?
            let currency: String?
            let product_id: String?
            let new_product_id: String?
            let store: String?
            let country_code: String?
            let environment: String?
            let period_type: String?
            let purchased_at_ms: Double?
            let event_timestamp_ms: Double?
            let expiration_at_ms: Double?
        }

        let id: String
        let type: String
        let occurred_at: Double?
        let body: Body
    }

    /// The customers of a RevenueCat order: one per order of the row, or why not. Only for an order worked out from
    /// RevenueCat's charts, which knows its day, amount and, when told apart, its country and store.
    public func payers(
        of order: Order, projectId: String, progress: @escaping @Sendable (Payer.Progress) -> Void = { _ in }
    ) async throws -> Payer.Lookup {
        let book = Self.customerBook
        let customers: [Customer]?
        do {
            customers = try await book.customers(of: projectId) {
                try await customerList(projectId: projectId) { progress(.listing($0)) }
            }
        } catch SourceError.forbidden(.revenueCat, _) {
            return .notAllowed
        }
        guard let customers else { return .tooMany }
        let wanted = order.orders
        let candidates = Array(Self.candidates(customers, for: order).prefix(Self.checks))
        var found: [(Customer, [Event], Payer.Payment)] = []
        var taken = Set<String>()
        var start = 0
        while found.count < wanted, start < candidates.count {
            progress(.checking(start, of: candidates.count))
            let batch = Array(candidates[start..<min(start + Self.checksAtOnce, candidates.count)])
            start += batch.count
            let paced = ContinuousClock.now + Self.checkPace
            let read: (events: [(Int, [Event])], asked: Bool)
            do {
                read = try await eventsOf(batch, projectId: projectId, book: book)
            } catch SourceError.rateLimited(.revenueCat) {
                try await Task.sleep(for: .seconds(10))
                read = try await eventsOf(batch, projectId: projectId, book: book)
            }
            for (index, events) in read.events where found.count < wanted {
                guard let match = Self.payments(events).first(where: { !taken.contains($0.id) && Self.fits($0, order) }) else { continue }
                taken.insert(match.id)
                found.append((batch[index], events, match))
            }
            if read.asked, found.count < wanted, start < candidates.count { try await Task.sleep(until: paced) }
        }
        guard found.count == wanted else { return .notFound }
        return .found(try await withThrowingTaskGroup(of: (Int, Payer).self) { group in
            for (index, (customer, events, match)) in found.enumerated() {
                group.addTask {
                    let attributes = (try? await attributes(of: customer.id, projectId: projectId)) ?? [:]
                    return (index, Self.payer(customer, events: events, order: match, attributes: attributes))
                }
            }
            var payers: [(Int, Payer)] = []
            for try await item in group { payers.append(item) }
            return payers.sorted { $0.0 < $1.0 }.map(\.1)
        })
    }

    /// The events of a few customers at once, in their order, read once for a while (`CustomerBook`), and whether any
    /// had to be asked for.
    private func eventsOf(_ batch: [Customer], projectId: String, book: CustomerBook) async throws -> (events: [(Int, [Event])], asked: Bool) {
        try await withThrowingTaskGroup(of: (Int, [Event], Bool).self) { group in
            for (index, customer) in batch.enumerated() {
                group.addTask {
                    let (events, asked) = try await book.events(of: customer.id, in: projectId) { try await events(of: customer.id, projectId: projectId) }
                    return (index, events, asked)
                }
            }
            var all: [(Int, [Event], Bool)] = []
            for try await item in group { all.append(item) }
            return (all.sorted { $0.0 < $1.0 }.map { ($0.0, $0.1) }, all.contains { $0.2 })
        }
    }

    /// Every customer of the project, or nil when there are more than `maxCustomers`. Page after page: the list takes
    /// only the last id read to go on from, and gives them in no order of time or id.
    func customerList(projectId: String, read: @Sendable (Int) -> Void = { _ in }) async throws -> [Customer]? {
        struct Page: Decodable {
            let items: [Customer]
            let next_page: String?
        }
        var customers: [Customer] = []
        var after: String?
        while customers.count <= Self.maxCustomers {
            var query = [URLQueryItem(name: "limit", value: "100")]
            if let after { query.append(URLQueryItem(name: "starting_after", value: after)) }
            let page: Page = try await http.decode(Page.self, request("projects/\(projectId)/customers", query: query), connector: .revenueCat)
            customers += page.items
            read(customers.count)
            guard page.next_page != nil, let last = page.items.last else { return customers.count <= Self.maxCustomers ? customers : nil }
            after = last.id
        }
        return nil
    }

    func events(of customerId: String, projectId: String) async throws -> [Event] {
        struct Page: Decodable { let items: [Event] }
        let page: Page = try await http.decode(Page.self, request("projects/\(projectId)/customers/\(customerId)/events", query: [
            URLQueryItem(name: "limit", value: "100")
        ]), connector: .revenueCat)
        return page.items
    }

    /// The customer's attributes by name ("$email", "$displayName").
    func attributes(of customerId: String, projectId: String) async throws -> [String: String] {
        struct Page: Decodable {
            struct Item: Decodable { let name: String; let value: String? }
            let items: [Item]
        }
        let page: Page = try await http.decode(Page.self, request("projects/\(projectId)/customers/\(customerId)/attributes", query: [
            URLQueryItem(name: "limit", value: "100")
        ]), connector: .revenueCat)
        return Dictionary(page.items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Matching

    /// The customers who could have paid `order`, likeliest first: seen before its day ended, on a platform its store
    /// sells on; for a sale made in the app (not a renewal or a refund), also seen on its day or later. The store's
    /// country often isn't where the customer is (a US account used in China), so it only ranks: those last seen in it
    /// come first. Then a sale in the app ranks by the visit (first or last) nearest its day, as new customers buy soon
    /// after they come; a renewal by how near its day of the month is the day the customer came, as most subscribe on
    /// their first day, and then by their last visit.
    static func candidates(_ customers: [Customer], for order: Order) -> [Customer] {
        let start = order.date.timeIntervalSince1970 * 1000, end = start + 86_400_000
        let inApp = !order.isRefund && [Order.Kind.new, .comeback, .purchase].contains(order.kind)
        let renewal = !order.isRefund && order.kind == .renewal
        let day = utc.component(.day, from: order.date)
        func near(_ at: Double) -> Double { at >= start && at < end ? 0 : abs(at - start) }
        func rank(_ customer: Customer) -> (Int, Int, Double) {
            let elsewhere = order.country.map { customer.last_seen_country?.uppercased() != $0.uppercased() } ?? false
            let seen = near(customer.last_seen_at ?? customer.first_seen_at)
            if inApp { return (elsewhere ? 1 : 0, 0, min(seen, near(customer.first_seen_at))) }
            guard renewal else { return (elsewhere ? 1 : 0, 0, seen) }
            let apart = abs(utc.component(.day, from: customer.firstSeen) - day)
            return (elsewhere ? 1 : 0, min(apart, 31 - apart), seen)
        }
        return customers
            .filter { customer in
                guard customer.first_seen_at < end else { return false }
                if inApp, (customer.last_seen_at ?? customer.first_seen_at) < start { return false }
                return sells(order.store, on: customer.last_seen_platform)
            }
            .map { ($0, rank($0)) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Whether a store sells on a platform; either unknown fits.
    static func sells(_ store: String?, on platform: String?) -> Bool {
        guard let store, let platform = platform?.lowercased() else { return true }
        switch store {
        case "play_store": return platform == "android"
        case "app_store", "mac_app_store": return platform != "android"
        default: return true
        }
    }

    /// Whether a payment is (one of) the order: on its UTC day, at its amount each, from its store and country.
    static func fits(_ payment: Payer.Payment, _ order: Order) -> Bool {
        let each = order.amount / Double(max(1, order.orders))
        guard payment.kind != .trial, abs(payment.amount - each) < 0.006 else { return false }
        guard payment.date >= order.date, payment.date < order.date.addingTimeInterval(86_400) else { return false }
        if let store = order.store, let paid = payment.store, store != paid { return false }
        if let country = order.country, let paid = payment.country, country.uppercased() != paid.uppercased() { return false }
        return true
    }

    /// The money a customer's events moved, newest first: purchases, renewals, refunds and free trials starting.
    /// Sandbox ones are left out, as the charts leave them out.
    static func payments(_ events: [Event]) -> [Payer.Payment] {
        events.compactMap { event -> Payer.Payment? in
            let body = event.body
            guard body.environment?.uppercased() != "SANDBOX" else { return nil }
            let price = body.price ?? 0
            let kind: Payer.Payment.Kind
            switch Self.kind(of: event.type) {
            case "INITIAL_PURCHASE": kind = body.period_type?.uppercased() == "TRIAL" && price == 0 ? .trial : .first
            case "RENEWAL": kind = .renewal
            case "NON_RENEWING_PURCHASE": kind = .purchase
            case "PRODUCT_CHANGE" where price != 0: kind = .change
            case "CANCELLATION" where price < 0: kind = .refund
            default: return nil
            }
            let at = (kind == .refund ? body.event_timestamp_ms : body.purchased_at_ms) ?? body.event_timestamp_ms ?? event.occurred_at ?? 0
            return Payer.Payment(
                id: event.id, kind: kind, date: Date(timeIntervalSince1970: at / 1000), amount: OrderMatching.rounded(price),
                local: body.price_in_purchased_currency, currency: body.currency, product: body.new_product_id ?? body.product_id,
                store: body.store?.lowercased(), country: body.country_code, expires: body.expiration_at_ms.map { Date(timeIntervalSince1970: $0 / 1000) }
            )
        }
        .sorted { $0.date > $1.date }
    }

    /// An event's type without RevenueCat's "PURCHASES_" prefix.
    static func kind(of type: String) -> String {
        let upper = type.uppercased()
        return upper.hasPrefix("PURCHASES_") ? String(upper.dropFirst("PURCHASES_".count)) : upper
    }

    static func payer(_ customer: Customer, events: [Event], order: Payer.Payment, attributes: [String: String]) -> Payer {
        Payer(
            id: customer.id, email: attributes["$email"], name: attributes["$displayName"], firstSeen: customer.firstSeen, lastSeen: customer.lastSeen,
            country: customer.last_seen_country, platform: customer.last_seen_platform, appVersion: customer.last_seen_app_version,
            payments: payments(events), order: order, renewing: renewing(events, product: order.product, kind: order.kind)
        )
    }

    /// Whether the subscription to `product` is set to renew, from its latest event that says.
    static func renewing(_ events: [Event], product: String?, kind: Payer.Payment.Kind) -> Bool? {
        guard kind != .purchase else { return nil }
        let latest = events
            .filter { product == nil || $0.body.product_id == product || $0.body.new_product_id == product }
            .compactMap { event -> (Double, Bool)? in
                let at = event.body.event_timestamp_ms ?? event.occurred_at ?? 0
                switch Self.kind(of: event.type) {
                case "INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION", "PRODUCT_CHANGE": return (at, true)
                case "CANCELLATION", "EXPIRATION": return (at, false)
                default: return nil
                }
            }
            .max { $0.0 < $1.0 }
        return latest?.1
    }

    // MARK: The customer list, kept a while

    /// Each project's customers and the events read of them, kept a while: opening one order after another reads the
    /// list once, and a customer checked for one order isn't read again for the next.
    static let customerBook = CustomerBook()

    actor CustomerBook {
        /// How long a list, and the events read with it, are used before they are read again.
        static let stay: TimeInterval = 1800
        private var byProject: [String: (read: Task<[Customer]?, Error>, at: Date, events: [String: [Event]])] = [:]

        func customers(of projectId: String, read: @escaping @Sendable () async throws -> [Customer]?) async throws -> [Customer]? {
            if let kept = byProject[projectId], Date().timeIntervalSince(kept.at) < Self.stay {
                return try await kept.read.value
            }
            let task = Task { try await read() }
            byProject[projectId] = (task, Date(), [:])
            do {
                return try await task.value
            } catch {
                byProject[projectId] = nil
                throw error
            }
        }

        /// A customer's events, and whether they had to be read.
        func events(of customerId: String, in projectId: String, read: @Sendable () async throws -> [Event]) async throws -> ([Event], Bool) {
            if let kept = byProject[projectId]?.events[customerId] { return (kept, false) }
            let events = try await read()
            byProject[projectId]?.events[customerId] = events
            return (events, true)
        }
    }
}
