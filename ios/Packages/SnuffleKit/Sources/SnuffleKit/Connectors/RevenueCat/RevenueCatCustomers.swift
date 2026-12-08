import Foundation

extension RevenueCatClient {
    static let candidateLimit = 5

    /// The matched profile with its expanded attributes.
    struct Customer: Decodable, Sendable {
        let id: String
        struct Attributes: Decodable {
            struct Item: Decodable { let name: String; let value: String? }
            let items: [Item]
        }
        let attributes: Attributes?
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

    /// Chart rows carry no transaction identifier. Preview a small cohort and verify each candidate's events.
    /// Incomplete previews and ambiguous payments never resolve to a profile.
    public func payers(of order: Order, projectId: String) async throws -> Payer.Lookup {
        guard (1...Self.candidateLimit).contains(order.orders) else { return .tooMany }
        do {
            let preview = try await http.decode(AudiencePreview.self, previewRequest(for: order, projectId: projectId), connector: .revenueCat)
            let total = preview.stats.total_customers
            guard !preview.stats.is_approximate, total <= Self.candidateLimit,
                  preview.customer_sample.count == total else { return .tooMany }
            let ids = preview.customer_sample.map(\.app_user_id)
            guard Set(ids).count == total, ids.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return .notFound }
            guard total >= order.orders else { return .notFound }

            let matches: [(String, [Event], Payer.Payment)] = try await withThrowingTaskGroup(of: (String, [Event], [Payer.Payment]).self) { group in
                for id in ids {
                    group.addTask {
                        let request = customerRequest(id, projectId: projectId, resource: "events", query: [URLQueryItem(name: "limit", value: "100")])
                        let page = try await http.decode(EventPage.self, request, connector: .revenueCat)
                        return (id, page.items, Self.payments(page.items).filter { Self.fits($0, order) })
                    }
                }
                var matches: [(String, [Event], Payer.Payment)] = []
                for try await (id, events, payments) in group {
                    guard payments.count <= 1 else {
                        group.cancelAll()
                        return []
                    }
                    if let payment = payments.first { matches.append((id, events, payment)) }
                }
                return matches
            }
            guard matches.count == order.orders, Set(matches.map { $0.2.id }).count == order.orders else { return .notFound }

            let payers = try await withThrowingTaskGroup(of: Payer.self) { group in
                for (id, events, match) in matches {
                    group.addTask {
                        let request = customerRequest(id, projectId: projectId, query: [URLQueryItem(name: "expand", value: "attributes")])
                        let customer = try await http.decode(Customer.self, request, connector: .revenueCat)
                        return Self.payer(customer, events: events, order: match)
                    }
                }
                var payers: [Payer] = []
                for try await payer in group { payers.append(payer) }
                return payers.sorted { $0.id < $1.id }
            }
            return .found(payers)
        } catch SourceError.forbidden(.revenueCat, _) {
            return .notAllowed
        }
    }

    private struct AudiencePreview: Decodable {
        struct Stats: Decodable {
            let total_customers: Int
            let is_approximate: Bool
        }
        struct Member: Decodable { let app_user_id: String }
        let stats: Stats
        let customer_sample: [Member]
    }

    private struct EventPage: Decodable { let items: [Event] }

    func previewRequest(for order: Order, projectId: String) throws -> URLRequest {
        let day = Self.utcDate(order.date)
        var dates = ["mostRecentPurchaseAt"]
        if order.isRefund { dates.append("subscriptionOptOutAt") }
        else if order.kind == .renewal { dates.append("mostRecentRenewalAt") }
        else { dates.append("firstPurchaseAt") }

        let groups = dates.map { field in
            var conditions = [["field": field, "operator": "on", "value": day]]
            if let store = order.store { conditions.append(["field": "latestStore", "operator": "is", "value": store]) }
            if let country = order.country { conditions.append(["field": "latestStoreCountry", "operator": "is", "value": country.uppercased()]) }
            return ["conditions": conditions]
        }
        var request = request("projects/\(projectId)/audiences/actions/preview", query: [])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["rules": ["groups": groups]])
        return request
    }

    private func customerRequest(_ id: String, projectId: String, resource: String? = nil, query: [URLQueryItem]) -> URLRequest {
        var request = request("projects/\(projectId)/customers", query: [])
        var url = request.url!.appending(component: id)
        if let resource { url = url.appending(component: resource) }
        request.url = url.appendingQuery(query)
        return request
    }

    /// Whether a payment is (one of) the order: on its UTC day, at its amount each, from its store and country.
    static func fits(_ payment: Payer.Payment, _ order: Order) -> Bool {
        let each = order.amount / Double(max(1, order.orders))
        guard payment.kind != .trial, abs(payment.amount - each) < 0.006 else { return false }
        guard payment.date >= order.date, payment.date < order.date.addingTimeInterval(86_400) else { return false }
        if let store = order.store, store != payment.store { return false }
        if let country = order.country, country.uppercased() != payment.country?.uppercased() { return false }
        if let product = order.product, product != payment.product { return false }
        if order.isRefund { return payment.kind == .refund }
        switch order.kind {
        case .new, .comeback: return payment.kind == .first
        case .purchase: return payment.kind == .purchase
        case .renewal: return payment.kind == .renewal
        case .change: return payment.kind == .change
        case .other, nil: return true
        }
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

    static func payer(_ customer: Customer, events: [Event], order: Payer.Payment) -> Payer {
        let attributes = customer.attributes?.items ?? []
        return Payer(
            id: customer.id, email: attributes.first { $0.name == "$email" }?.value, name: attributes.first { $0.name == "$displayName" }?.value, firstSeen: customer.firstSeen, lastSeen: customer.lastSeen,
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
}
