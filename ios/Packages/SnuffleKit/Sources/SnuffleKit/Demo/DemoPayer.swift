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

    /// The year of the reader who paid `order` (`person(of:)`): more days used lately, and every day they paid.
    static func activity(of order: Order, in project: Project, now: Date = Date()) -> PayerActivity? {
        guard order.count == nil, case .person(let payer) = person(of: order, now: now) else { return nil }
        var random = seeded(order.id + ":activity")
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.posthog?.timeZone)
        let calendar = clock.calendar
        let joined = calendar.dateComponents([.day], from: calendar.startOfDay(for: payer.firstSeen), to: clock.todayStart).day ?? 0
        let span = min(joined, PayerActivity.days - 1)
        let keen = Double.random(in: 0.35...0.85, using: &random)
        var used = Set((0...span).filter { ago in Double.random(in: 0...1, using: &random) < keen * (1 - 0.5 * Double(ago) / Double(PayerActivity.days)) })
        used.formUnion(payer.payments.map { calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.date), to: clock.todayStart).day ?? 0 }.filter { $0 <= span })
        used.insert(0)
        let events = used.count * .random(in: 9...40, using: &random)
        let names = ["note_created", "note_edited", "ai_summary_used", "search_used", "share_link_created", "pdf_exported", "template_applied"]
        var left = Double(events) * 0.8
        let top = names.prefix(PostHogQueries.payerTopEvents).map { name in
            let count = Int(left * .random(in: 0.3...0.5, using: &random))
            left -= Double(count)
            return PayerActivity.Tally(name: name, count: count)
        }
        let shown = (project.metrics.surfaces ?? surfaces(project.id)).filter(\.shown)
        let reached = Int.random(in: 1...max(1, min(3, shown.count)), using: &random)
        var share = 1.0
        let surfaces = shown.enumerated().map { index, surface in
            let part = index >= reached ? 0 : index == reached - 1 ? share : share * .random(in: 0.7...0.92, using: &random)
            share -= part
            return PayerActivity.Use(title: surface.title, icon: surface.shownIcon, count: Int(Double(events) * part))
        }
        return PayerActivity(
            firstSeen: max(payer.firstSeen, clock.historyStart(days: PayerActivity.days)),
            lastSeen: max(payer.payments.map(\.date).max() ?? now, now.addingTimeInterval(-.random(in: 120...(20 * 3600), using: &random))), events: events,
            used: used, calendar: calendar, today: clock.todayStart,
            surfaces: surfaces.sorted { $0.count > $1.count }, top: top.sorted { $0.count > $1.count }
        )
    }

    private static func seeded(_ text: String) -> SplitMix64 {
        var seed: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { seed = (seed ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return SplitMix64(seed: seed)
    }
}
