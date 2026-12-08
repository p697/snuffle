import Foundation

/// Who paid an order: a possible RevenueCat customer, matched by `RevenueCatClient.payers(of:projectId:)`, or the
/// PostHog person whose event the order is (`PostHogClient.payer`). Read when an order is opened and kept only in
/// memory: it can carry the customer's email.
public struct Payer: Hashable, Sendable, Identifiable {
    /// RevenueCat's customer id (the app's user id, or one RevenueCat made up), or PostHog's person id.
    public var id: String
    /// RevenueCat's `$email` and `$displayName` attributes, or the person's `email` and `name`, when the app sets them.
    public var email: String?
    public var name: String?
    /// When RevenueCat first saw the customer, or PostHog made the person.
    public var firstSeen: Date
    public var lastSeen: Date?
    /// ISO alpha-2, where the app was last opened.
    public var country: String?
    /// PostHog only: the city of the person's last event, and where they first came from: a campaign's
    /// `utm_source`, a referring domain, or "$direct".
    public var city: String?
    public var source: String?
    /// Whether `payments` lists all of them, so their count, sum and the order's place among them are known.
    public var complete: Bool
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
        appVersion: String?, payments: [Payment], order: Payment, renewing: Bool?, city: String? = nil, source: String? = nil,
        complete: Bool = true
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
        self.city = city
        self.source = source
        self.complete = complete
    }

    /// The order's place among the payments, oldest first ("第 3 次"), when all are listed.
    public var ordinal: Int? {
        guard complete, let index = payments.firstIndex(where: { $0.id == order.id }) else { return nil }
        return payments[index...].filter { $0.amount > 0 }.count
    }

    /// Paid in all, refunds taken off: in USD from RevenueCat, in the project's revenue currency from PostHog.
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

    /// What looking for an order's customers came to.
    public enum Lookup: Hashable, Sendable {
        /// The person whose event the order is (PostHog): certain, not a guess.
        case person(Payer)
        /// One possible payer per order of the row.
        case found([Payer])
        /// The key lacks read access to audiences or customer information.
        case notAllowed
        /// The cohort is too large or its preview is incomplete.
        case tooMany
        /// No customer, or not one per order, fits.
        case notFound
    }
}

/// What a PostHog payer did on the product in the last year (`PostHogQueries.payerActivity`), read beside the payer
/// because it scans the project's year of events and can take seconds.
public struct PayerActivity: Hashable, Sendable {
    public static let days = 365
    public static let recentDays = 30

    public var firstSeen: Date?
    public var lastSeen: Date?
    public var events: Int
    /// The days with an event, each as days before today in the project's zone (0 is today, at most `days - 1`).
    public var used: Set<Int>
    /// Gregorian in the project's zone, and the start of today there: what `used` counts from.
    public var calendar: Calendar
    public var today: Date
    /// The project's shown surfaces and the person's events on each, most first: those they never used last, at 0
    /// (only for a project whose surfaces were found).
    public var surfaces: [Use]
    /// The person's own events (PostHog's `$` events left out), most sent first.
    public var top: [Tally]

    public var activeDays: Int { used.count }
    public var recentDays: Int { used.count { $0 < Self.recentDays } }

    /// Days from `date`'s day to today in the project's zone.
    public func daysAgo(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
    }

    /// Days with an event after `start`'s day up to and including `end`'s; nil when `start` is before the year read.
    public func used(after start: Date, through end: Date) -> Int? {
        let from = daysAgo(start), to = daysAgo(end)
        guard from < Self.days else { return nil }
        return used.count { $0 < from && $0 >= to }
    }

    public struct Tally: Hashable, Sendable {
        public var name: String
        public var count: Int

        public init(name: String, count: Int) {
            self.name = name
            self.count = count
        }
    }

    /// A surface of the project: its title and picture as the project's card shows them, and the person's events there.
    public struct Use: Hashable, Sendable {
        public var title: String
        public var icon: SurfaceIcon
        public var count: Int

        public init(title: String, icon: SurfaceIcon, count: Int) {
            self.title = title
            self.icon = icon
            self.count = count
        }
    }

    public init(
        firstSeen: Date?, lastSeen: Date?, events: Int, used: Set<Int>, calendar: Calendar, today: Date, surfaces: [Use], top: [Tally]
    ) {
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.events = events
        self.used = used
        self.calendar = calendar
        self.today = today
        self.surfaces = surfaces
        self.top = top
    }
}
