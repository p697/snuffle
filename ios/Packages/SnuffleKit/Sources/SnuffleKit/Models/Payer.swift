import Foundation

/// The RevenueCat customer behind an order, found by `RevenueCatClient.payers(of:projectId:)`. Read when an order is
/// opened and kept only in memory: it can carry the customer's email.
public struct Payer: Hashable, Sendable, Identifiable {
    /// RevenueCat's customer id: the app's user id, or one RevenueCat made up.
    public var id: String
    /// The `$email` and `$displayName` attributes, when the app sets them.
    public var email: String?
    public var name: String?
    public var firstSeen: Date
    public var lastSeen: Date?
    /// ISO alpha-2, where the app was last opened.
    public var country: String?
    /// "iOS", "android"…, as RevenueCat records it, and the app's version there.
    public var platform: String?
    public var appVersion: String?
    /// Everything the customer paid, got back or started a trial with, newest first.
    public var payments: [Payment]
    /// The payment that is the order.
    public var order: Payment
    /// Whether the subscription the order belongs to is set to renew, as its latest event says; nil for a one-time
    /// purchase or when nothing says.
    public var renewing: Bool?

    public init(
        id: String, email: String? = nil, name: String? = nil, firstSeen: Date, lastSeen: Date?, country: String?, platform: String?,
        appVersion: String?, payments: [Payment], order: Payment, renewing: Bool?
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.country = country
        self.platform = platform
        self.appVersion = appVersion
        self.payments = payments
        self.order = order
        self.renewing = renewing
    }

    /// Paid in all, in USD, refunds taken off.
    public var paid: Double { payments.reduce(0) { $0 + $1.amount } }

    public struct Payment: Hashable, Sendable, Identifiable {
        public enum Kind: String, Hashable, Sendable {
            /// The first payment of a subscription; `trial` is a free trial starting, which pays nothing.
            case first, trial, renewal, change, purchase, refund
        }

        public var id: String
        public var kind: Kind
        public var date: Date
        /// In USD; negative for a refund.
        public var amount: Double
        /// What the customer paid in their own currency (ISO 4217).
        public var local: Double?
        public var currency: String?
        /// The store's product id.
        public var product: String?
        /// The store: "app_store", "play_store"…
        public var store: String?
        public var country: String?
        /// When what it bought runs out.
        public var expires: Date?

        public init(
            id: String, kind: Kind, date: Date, amount: Double, local: Double? = nil, currency: String? = nil, product: String? = nil,
            store: String? = nil, country: String? = nil, expires: Date? = nil
        ) {
            self.id = id
            self.kind = kind
            self.date = date
            self.amount = amount
            self.local = local
            self.currency = currency
            self.product = product
            self.store = store
            self.country = country
            self.expires = expires
        }
    }

    /// How far looking for an order's customers has got: customers listed, then customers checked of those it could be.
    public enum Progress: Hashable, Sendable {
        case listing(Int)
        case checking(Int, of: Int)
    }

    /// What looking for an order's customers came to.
    public enum Lookup: Hashable, Sendable {
        /// One customer per order of the row.
        case found([Payer])
        /// The key may not read customers: RevenueCat's "Customer information" permission is off.
        case notAllowed
        /// More customers than are looked through (`RevenueCatClient.maxCustomers`).
        case tooMany
        /// No customer, or not one per order, fits.
        case notFound
    }
}
