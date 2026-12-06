import Foundation

/// A swipe rereads today's payments and refunds. Recheck earlier days every 15 minutes for captures or refunds
/// whose status settled after their creation. Only daily sums live here, for at most 16 accounts.
actor StripeHistory {
    private struct Entry {
        var readAt: Date
        var currency: String
        var beforeToday: [(revenue: Double, orders: Double?)]
    }

    private var entries: [String: Entry] = [:]

    func windows(project: Project, client: StripeClient, now: Date) async throws -> SalesWindows {
        guard let link = project.stripe else { throw SourceError.missingCredential(.stripe) }
        let key = link.resourceId
        if let entry = entries[key], entry.currency == project.revenueCurrency,
           (0..<900).contains(now.timeIntervalSince(entry.readAt)), AskDay(now, in: .gmt) == AskDay(entry.readAt, in: .gmt) {
            let today = try await client.days(project: project, ending: now, count: 1, orders: false)
            return SalesWindows(newestFirst: today.map { ($0.revenue, Double($0.orders)) } + entry.beforeToday)
        }
        let days = try await client.days(project: project, ending: now, count: SalesWindows.lookbackDays, orders: false)
        let totals = days.map { (revenue: $0.revenue, orders: Optional(Double($0.orders))) }
        if entries[key] == nil, entries.count >= 16, let oldest = entries.min(by: { $0.value.readAt < $1.value.readAt }) {
            entries.removeValue(forKey: oldest.key)
        }
        if entries[key].map({ $0.readAt <= now }) ?? true {
            entries[key] = Entry(readAt: now, currency: project.revenueCurrency, beforeToday: Array(totals.dropFirst()))
        }
        return SalesWindows(newestFirst: totals)
    }
}
