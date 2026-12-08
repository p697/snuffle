import Foundation

extension DemoWorld {
    /// A made-up Lumen Notes reader for one of its orders, the same each time it is opened: what they paid before,
    /// where they came from and what they use most.
    static func person(of order: Order, now: Date = Date()) -> Payer.Lookup {
        guard order.count == nil else { return .notFound }
        var random = seeded(order.id)
        let joined = order.date.addingTimeInterval(-.random(in: 3...420, using: &random) * 86_400)
        let earlier = Int.random(in: 0...3, using: &random)
        let paid = Payer.Payment(id: order.id, kind: .purchase, date: order.date, amount: order.amount, product: order.product, country: order.country)
        let before = (0..<earlier).map { index in
            let date = joined.addingTimeInterval(order.date.timeIntervalSince(joined) * Double(index + 1) / Double(earlier + 1))
            return Payer.Payment(
                id: "\(order.id):\(index)", kind: .purchase, date: date, amount: 20,
                product: PostHogQueries.planName("Pro", yearly: false), country: order.country
            )
        }
        let cities = ["US": "San Francisco", "JP": "Tokyo", "HK": "Hong Kong", "SG": "Singapore", "DE": "Berlin", "GB": "London", "KR": "Seoul", "TW": "Taipei", "FR": "Paris", "CA": "Toronto"]
        let payer = Payer(
            id: String(format: "0192%012llx", random.next() >> 16),
            email: Bool.random(using: &random) ? "reader\(Int.random(in: 100...999, using: &random))@example.com" : nil,
            name: ["Mia Chen", "Leo Park", "Sam Rivera", nil].randomElement(using: &random)!,
            firstSeen: joined, lastSeen: nil, country: order.country, platform: nil, appVersion: nil,
            payments: [paid] + before.reversed(), order: paid, renewing: nil,
            city: order.country.flatMap { cities[$0] }, source: ["$direct", "google.com", "producthunt.com", "newsletter"].randomElement(using: &random)!
        )
        return .person(payer)
    }

    /// The year of the reader who paid `order` (`person(of:)`).
    static func activity(of order: Order, in project: Project, now: Date = Date()) -> PayerActivity? {
        guard order.count == nil, case .person(let payer) = person(of: order, now: now) else { return nil }
        var random = seeded(order.id + ":activity")
        let span = max(1, Int(now.timeIntervalSince(payer.firstSeen) / 86_400))
        let days = max(1, Int(Double(min(span, PayerActivity.days)) * .random(in: 0.25...0.8, using: &random)))
        let events = days * .random(in: 9...40, using: &random)
        let names = ["note_created", "note_edited", "ai_summary_used", "search_used", "share_link_created", "pdf_exported", "template_applied"]
        var left = Double(events) * 0.8
        let top = names.prefix(PostHogQueries.payerTopEvents).map { name in
            let count = Int(left * .random(in: 0.3...0.5, using: &random))
            left -= Double(count)
            return PayerActivity.Tally(name: name, count: count)
        }
        var share = 0.97
        let surfaces = (project.metrics.surfaces ?? surfaces(project.id)).filter(\.counted).prefix(.random(in: 1...2, using: &random)).map { surface in
            defer { share = 1 - share }
            return PayerActivity.Use(title: surface.title, icon: surface.shownIcon, count: Int(Double(events) * share))
        }
        return PayerActivity(
            firstSeen: max(payer.firstSeen, now.addingTimeInterval(-Double(PayerActivity.days) * 86_400)),
            lastSeen: now.addingTimeInterval(-.random(in: 120...(30 * 3600), using: &random)), events: events,
            sessions: days * .random(in: 1...3, using: &random), activeDays: days,
            recentDays: min(days, PayerActivity.recentDays, .random(in: 4...28, using: &random)),
            surfaces: Array(surfaces), top: top.sorted { $0.count > $1.count }
        )
    }

    private static func seeded(_ text: String) -> SplitMix64 {
        var seed: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { seed = (seed ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return SplitMix64(seed: seed)
    }
}
