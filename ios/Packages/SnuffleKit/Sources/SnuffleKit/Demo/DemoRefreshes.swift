import Foundation

/// Made-up refreshes of the demo projects for the days before the person tried the demo, so its receipt and its week
/// have something to show. A day always comes out the same.
public enum DemoRefreshes {
    /// The days from two weeks back up to today, which is left to the person's own demo refreshes unless `today`.
    public static func records(now: Date = Date(), today: Bool = false, calendar: Calendar = .current) -> [RefreshRecord] {
        let start = calendar.startOfDay(for: now)
        return (today ? 0...13 : 1...13).reversed().flatMap { back in
            day(calendar.date(byAdding: .day, value: -back, to: start)!, calendar: calendar)
        }
    }

    /// How often each hour is looked at: mornings, lunch, and most of all late in the evening.
    private static let looks: [Double] = [2.2, 0.7, 0, 0, 0, 0, 0, 0.8, 3, 3.4, 2.6, 1.8, 3, 2, 1.4, 1.6, 1.8, 2.2, 2.6, 3.2, 4.6, 6, 8, 7.4]

    static func day(_ date: Date, calendar: Calendar) -> [RefreshRecord] {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        var random = SplitMix64(seed: UInt64(parts.year! * 10_000 + parts.month! * 100 + parts.day!))
        var minutes: Set<Int> = []
        let count = Int.random(in: 26...52, using: &random)
        while minutes.count < count {
            var pick = Double.random(in: 0..<looks.reduce(0, +), using: &random)
            let hour = looks.firstIndex { weight in pick -= weight; return pick < 0 } ?? 22
            let minute = hour * 60 + Int.random(in: 0..<60, using: &random)
            minutes.insert(minute)
            if minutes.count < count, Double.random(in: 0..<1, using: &random) < 0.35 { minutes.insert(min(1439, minute + Int.random(in: 1...4, using: &random))) }
        }
        let projects = [DemoWorld.lumenId, DemoWorld.ferryId, DemoWorld.atlasId]
        var values = projects.map { _ in [Metric.newUsers.id: 0.0, Metric.revenue.id: 0.0, Metric.orders.id: 0.0] }
        // When each project last had something new.
        var since = projects.map { _ in 0 }
        return minutes.sorted().enumerated().map { index, minute in
            let entries = projects.enumerated().map { place, id in
                let pace = DemoWorld.paces[id]!
                var changes: [String: Double] = [:]
                // Even the busy project often has nothing since a moment ago: that is what makes the demo's dry runs.
                let gap = Double(minute - since[place])
                if index == 0 || gap > 45 || Double.random(in: 0..<1, using: &random) < 0.3 {
                    since[place] = minute
                    let users = (pace.yesterdayTotal * gap / 1440 * Double.random(in: 0.7...1.2, using: &random) + Double.random(in: -0.5...0.5, using: &random)).rounded()
                    if users > 0 { changes[Metric.newUsers.id] = users }
                    let expected = id == DemoWorld.atlasId ? 0 : pace.salesPerMinute * gap * 0.45
                    let sales = expected.rounded(.down) + (Double.random(in: 0..<1, using: &random) < expected - expected.rounded(.down) ? 1 : 0)
                    if sales > 0 {
                        let each = pace.averageOrder * [1, 2, 2, 3.2].randomElement(using: &random)!
                        changes[Metric.revenue.id] = (each * sales * 100).rounded() / 100
                        changes[Metric.orders.id] = sales
                    }
                }
                for (metric, change) in changes { values[place][metric, default: 0] += change }
                let stars = id != DemoWorld.atlasId && Double.random(in: 0..<1, using: &random) < 0.012 ? [RefreshRecord.NewReview(id: "demo-\(parts.day!)-\(index)", stars: 5)] : []
                let quiet = changes.isEmpty && stars.isEmpty
                return RefreshRecord.ProjectEntry(
                    id: id, outcome: index == 0 ? .unknown : quiet ? .quiet : .moved, day: date,
                    values: quiet && index > 0 ? [:] : values[place], changes: index == 0 ? [:] : changes, reviews: stars
                )
            }
            return RefreshRecord(at: calendar.date(byAdding: .minute, value: minute, to: date)!, zone: calendar.timeZone, place: .app, trigger: "manual", number: 0, projects: entries)
        }
    }
}
