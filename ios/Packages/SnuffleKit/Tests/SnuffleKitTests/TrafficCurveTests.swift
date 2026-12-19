import Foundation
import Testing
@testable import SnuffleKit

struct TrafficCurveTests {
    private static let now = Date(timeIntervalSince1970: 1_795_186_800) // 2026-11-20 15:00 UTC
    private static let clock = ProjectClock(now: now, timeZoneIdentifier: "UTC")

    private static let surfaces: [ProjectSurface] = [
        ProjectSurface(id: "web", rule: .web(hosts: ["app.example.com"], visitors: false)),
        ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])),
        ProjectSurface(id: "visitors", rule: .web(hosts: ["example.com"], visitors: true), role: .alone)
    ]

    @Test func hourlyQueryUsesRollupWithLimitAndParsesTotalAndAloneSurfaces() throws {
        let settings = MetricSettings(newUsers: .event("user_signed_up"), revenue: .none, surfaces: Self.surfaces)
        let scope = PeopleScope(settings)
        let sql = PostHogTraffic.hourly(scope, clock: Self.clock, bySurface: true)

        #expect(sql.contains("GROUP BY ROLLUP(h, g, s)"))
        // HogQL resolves an alias only after its definition, and the group refers to the surface.
        let defined = try #require(sql.range(of: " AS s,"))
        let used = try #require(sql.range(of: "if(s IN ("))
        #expect(defined.lowerBound < used.lowerBound)
        #expect(sql.hasSuffix("LIMIT 10000"))
        // A visit counts in each hour it was active in, as a person does in that hour's UV.
        let bucket = PostHogTraffic.hourBucket(clock: Self.clock)
        #expect(sql.contains("uniqExact(\(PostHogTraffic.visitKey))"))
        #expect(sql.contains("\(bucket) AS h"))
        #expect(!sql.contains("user_signed_up"))

        let rows: [[JSONValue]] = [
            [.number(24), .string(""), .string("u"), .number(40), .number(160)],
            [.number(24), .string("web"), .string("u"), .number(28), .number(110)],
            [.number(24), .string("ios"), .string("u"), .number(15), .number(50)],
            [.number(24), .string("visitors"), .string("a"), .number(95), .number(210)],
            [.number(23), .string(""), .string("u"), .number(32), .number(130)],
            // ROLLUP's grand total: no group, so it is not the users' total.
            [.number(0), .string(""), .string(""), .number(500), .number(900)]
        ]
        let parsed = PostHogTraffic.parseHourly(rows, hoursToday: 16)
        #expect(parsed.total.uv.count == 40)
        #expect(parsed.total.uv[24] == 40)
        #expect(parsed.total.pv[24] == 160)
        #expect(parsed.total.uv[0] == 0)
        #expect(parsed.total.uv[23] == 32)
        #expect(parsed.surfaces["web"]?.uv[24] == 28)
        #expect(parsed.surfaces["visitors"]?.uv[24] == 95)
        #expect(parsed.surfaces["visitors"]?.pv[24] == 210)
    }

    @Test func signUpsCountEverySurfaceInTheTotal() {
        let sql = PostHogTraffic.signUps(event: "user_signed_up", surface: "multiIf(1, 'web', 'other')", clock: Self.clock, days: 14)
        #expect(sql.contains("WHERE event = 'user_signed_up' AND timestamp >= "))
        #expect(sql.contains("GROUP BY d, h, s"))
        let days = Self.clock.dayStarts(days: 14)
        let today = Self.clock.dayKey(days[13])
        let earlier = Self.clock.dayKey(days[3])
        let rows: [[JSONValue]] = [
            [.string(earlier), .number(-1), .string("web"), .number(5)],
            [.string(today), .number(30), .string("web"), .number(2)],
            [.string(today), .number(30), .string("server"), .number(7)],
            [.string(today), .number(31), .string("-"), .number(1)]
        ]
        let found = PostHogTraffic.parseSignUps(rows, clock: Self.clock, days: 14)
        #expect(found.daily[3] == 5)
        #expect(found.daily[13] == 10)
        #expect(found.hourly.count == 24 + 16)
        #expect(found.hourly[30] == 9)
        #expect(found.hourly[31] == 1)
        #expect(found.dailyBySurface["web"]?[13] == 2)
        #expect(found.hourlyBySurface["web"]?[30] == 2)
        #expect(found.dailyBySurface["-"] == nil)
    }

    @Test func pageviewsAreUnknownOnlyWhenAFortnightOfPeopleSentNone() {
        func snapshot(uv: [Int], pv: [Int], surface: (uv: [Int], pv: [Int])? = nil) -> TrafficSnapshot {
            func bundle(_ uv: [Int], _ pv: [Int]) -> TrafficBundle {
                TrafficBundle(
                    uv: TrafficSeries(points: Array(uv.suffix(7)), previousPoints: Array(uv.prefix(max(0, uv.count - 7)))),
                    pv: TrafficSeries(points: Array(pv.suffix(7)), previousPoints: Array(pv.prefix(max(0, pv.count - 7))))
                )
            }
            return TrafficSnapshot(
                hourStart: Self.now, hoursToday: 15, week: bundle(uv, pv),
                surfacesWeek: surface.map { ["ios": bundle($0.uv, $0.pv)] } ?? [:]
            )
        }
        let people = Array(repeating: 3, count: 14)
        let none = Array(repeating: 0, count: 14)
        #expect(!snapshot(uv: people, pv: none).tracksPageviews(), "people every day, never a page view: not tracked")
        #expect(snapshot(uv: people, pv: Array(none.dropLast()) + [1]).tracksPageviews(), "one page view today is enough")
        #expect(snapshot(uv: none, pv: none).tracksPageviews(), "a quiet project's 0 is a real 0")
        #expect(snapshot(uv: people, pv: []).tracksPageviews(), "days never read prove nothing")
        let web = snapshot(uv: people, pv: people, surface: (people, none))
        #expect(web.tracksPageviews() && !web.tracksPageviews(surfaceId: "ios"), "a surface without page views is unknown on its own")
        #expect(web.tracksPageviews(surfaceId: "unseen"), "a surface never read proves nothing")
    }

    @Test func surfaceDaysLeaveOutRowsFoundByPageViewsAlone() {
        let active: [JSONValue] = [.number(5), .number(2)] + (0..<14).map { .number(Double($0 % 2)) }
        let viewsOnly: [JSONValue] = Array(repeating: .number(0), count: 16) + [.number(0), .number(0)] + (0..<14).map { _ in .number(7) }
        let rows = PostHogParsing.surfaceDays([("ios", "", active), ("visitors", "", viewsOnly)])
        #expect(rows.map(\.id) == ["ios"])
        #expect(PostHogParsing.surfaceTrafficExtras([("ios", "", active), ("visitors", "", viewsOnly)])["visitors"]?.dailyPV == Array(repeating: 7, count: 14), "its page views still reach its curve")
        // The tail's whole-window visits: the week, the week before, the rolling 24h and yesterday by now.
        let tail = PostHogParsing.surfaceTrafficExtras([("ios", "", active + [.number(3), .number(1)] + (0..<14).map { .number(Double($0)) } + [.number(40), .number(30), .number(9), .number(4)])])["ios"]
        #expect(tail?.weekPV == 40 && tail?.weekBeforePV == 30 && tail?.pv24h == 9 && tail?.pvYesterdaySame == 4)
    }

    @Test func rolling24ExtractsTrailingTwentyFourHours() {
        let hourly = Array(0..<40)
        let rolling = PostHogTraffic.rolling24(hourly, hoursToday: 16)
        #expect(rolling.count == 24)
        #expect(rolling.first == 16)
        #expect(rolling.last == 39)
    }

    @Test func visitsPerPersonDividesTheWindowsExactTotals() {
        let bundle = TrafficBundle(uv: TrafficSeries(total: 202, points: []), pv: TrafficSeries(total: 358, points: []))
        #expect(bundle.visitsPerPerson == 358.0 / 202.0)
        #expect(Format.rating(bundle.visitsPerPerson!, locale: Locale(identifier: "en_US")) == "1.8")
        // No people or no visits: nothing to show rather than 0 or infinity.
        #expect(TrafficBundle(uv: TrafficSeries(total: 0, points: []), pv: TrafficSeries(total: 5, points: [])).visitsPerPerson == nil)
        #expect(TrafficBundle(uv: TrafficSeries(total: 9, points: []), pv: TrafficSeries(total: 0, points: [])).visitsPerPerson == nil)
    }

    @Test func visitsAreSessionsOrViewsSentWithoutOne() {
        // Sessions are the visit; a page or screen view without one is a visit of its own; other events are none.
        #expect(PostHogTraffic.visitKey == "coalesce(nullIf($session_id, ''), if(event IN ('$pageview', '$screen'), toString(uuid), NULL))")
        // A visit counts in every window it had an event in, by the event's own time, as people do in UV.
        #expect(PostHogTraffic.visits(where: "timestamp >= 5") == "uniqExactIf(\(PostHogTraffic.visitKey), timestamp >= 5)")
    }

    @Test func monthQueriesReadTheThirtyDaysBeforeInOneScanEach() {
        let scope = PeopleScope(MetricSettings(newUsers: .firstSeen, revenue: .none, surfaces: Self.surfaces))
        let split = Int(Self.clock.historyStart(days: 30).timeIntervalSince1970)
        let start = Int(Self.clock.historyStart(days: 60).timeIntervalSince1970)
        let totals = PostHogTraffic.monthTotals(scope, clock: Self.clock, bySurface: true)
        #expect(totals.contains("uniqExactIf(person_id, timestamp >= fromUnixTimestamp(\(split))), uniqExactIf(person_id, timestamp < fromUnixTimestamp(\(split)))"))
        #expect(totals.contains("FROM events WHERE timestamp >= fromUnixTimestamp(\(start))"))
        // The month's visits are counted as wholes: a visit active on two days is one visit of the month.
        #expect(totals.contains("uniqExactIf(\(PostHogTraffic.visitKey), timestamp >= fromUnixTimestamp(\(split))), uniqExactIf(\(PostHogTraffic.visitKey), timestamp < fromUnixTimestamp(\(split)))"))
        let days = PostHogTraffic.monthDays(scope, clock: Self.clock, bySurface: true)
        #expect(days.contains("WHERE timestamp >= fromUnixTimestamp(\(start))"))
        #expect(days.contains("uniqExact(\(PostHogTraffic.visitKey))"))
        #expect(PostHogTraffic.monthFirstSeen(scope, clock: Self.clock).contains("WHERE first >= fromUnixTimestamp(\(start))"))
        // An activity event narrows both windows' people, as it does every UV.
        let active = PeopleScope(MetricSettings(newUsers: .firstSeen, revenue: .none, activityEvent: "app_opened"))
        #expect(PostHogTraffic.monthTotals(active, clock: Self.clock, bySurface: false).contains("uniqExactIf(person_id, event = 'app_opened' AND timestamp < fromUnixTimestamp(\(split)))"))
    }

    @Test func monthParsingUsesExactTotalsAndComparesTheThirtyDaysBefore() {
        let starts = Self.clock.dayStarts(days: 60)
        let lastDay = Self.clock.dayKey(starts[59])
        let prevDay = Self.clock.dayKey(starts[58])
        let earlier = Self.clock.dayKey(starts[10])
        let dayRows: [[JSONValue]] = [
            [.string(earlier), .string(""), .string("u"), .number(90), .number(300)],
            [.string(prevDay), .string(""), .string("u"), .number(100), .number(400)],
            [.string(lastDay), .string(""), .string("u"), .number(120), .number(500)],
            [.string(lastDay), .string("web"), .string("u"), .number(80), .number(350)],
            [.string(lastDay), .string("visitors"), .string("a"), .number(300), .number(600)]
        ]
        let totalRows: [[JSONValue]] = [
            [.string(""), .string("u"), .number(185), .number(160)],
            [.string("web"), .string("u"), .number(125), .number(0)],
            [.string("visitors"), .string("a"), .number(490), .number(400)]
        ]
        let firstSeenRows: [[JSONValue]] = [
            [.string(earlier), .string("web"), .number(8)],
            [.string(prevDay), .string("web"), .number(10)],
            [.string(lastDay), .string("web"), .number(14)],
            [.string(lastDay), .string("ios"), .number(6)]
        ]
        let newUsers = PostHogTraffic.parseFirstSeenDays(firstSeenRows, clock: Self.clock, days: 60)
        let month = PostHogTraffic.parseMonth(dayRows: dayRows, totalRows: totalRows, newUsers: newUsers, clock: Self.clock, countedAs: nil)
        #expect(month.total.uv.total == 185)
        #expect(month.total.uv.previousTotal == 160)
        #expect(month.total.uv.points.count == 30)
        #expect(month.total.uv.points[29] == 120)
        #expect(month.total.uv.previousPoints.count == 30)
        #expect(month.total.uv.previousPoints[10] == 90)
        #expect(month.total.pv.total == 900)
        #expect(month.total.pv.previousTotal == 300)
        #expect(month.total.newUsers.total == 30)
        #expect(month.total.newUsers.previousTotal == 8)
        #expect(month.total.newUsers.points[29] == 20)
        // Nothing in the 30 days before: no change and no dashed curve rather than "▲ ∞".
        #expect(month.surfaces["web"]?.uv.total == 125)
        #expect(month.surfaces["web"]?.uv.previousTotal == nil)
        #expect(month.surfaces["web"]?.uv.previousPoints.isEmpty == true)
        #expect(month.surfaces["visitors"]?.uv.total == 490)
        #expect(month.surfaces["visitors"]?.uv.previousTotal == 400)
        #expect(month.surfaces["visitors"]?.pv.points[29] == 600)

        // Counting that starts inside the 30 days before compares nothing.
        let partial = PostHogTraffic.parseMonth(dayRows: dayRows, totalRows: totalRows, newUsers: newUsers, clock: Self.clock, countedAs: nil, compares: false)
        #expect(partial.total.uv.total == 185)
        #expect(partial.total.uv.previousTotal == nil)
        #expect(partial.total.pv.previousPoints.isEmpty)

        // With the month's visits counted as wholes, the total is theirs, not the days' sum (a visit across midnight
        // is on two days).
        let wholeRows: [[JSONValue]] = [
            [.string(""), .string("u"), .number(185), .number(160), .number(870), .number(290)],
            [.string("visitors"), .string("a"), .number(490), .number(400), .number(580), .number(410)]
        ]
        let whole = PostHogTraffic.parseMonth(dayRows: dayRows, totalRows: wholeRows, newUsers: newUsers, clock: Self.clock, countedAs: nil)
        #expect(whole.total.pv.total == 870)
        #expect(whole.total.pv.previousTotal == 290)
        #expect(whole.total.pv.points[29] == 500)
        #expect(whole.surfaces["visitors"]?.pv.total == 580)
    }

    @Test func barBucketsCompressLongSeriesAndKeepShortSeries() {
        let hourly = Array(1...24)
        let bars12 = TrafficSeries(total: 300, points: hourly).barBuckets(count: 12)
        #expect(bars12.count == 12)
        #expect(bars12.first == 2)
        #expect(bars12.last == 24)

        let short = TrafficSeries(total: 50, points: [10, 20, 20]).barBuckets(count: 12)
        #expect(short == [10, 20, 20])
    }

    @Test func cardLayoutDeduplicatesOnlyLegacyDefaultTrafficRowWhenCurveIsShown() {
        let standard = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]])
        #expect(standard.displayRows(deduplicatingTraffic: true).isEmpty)
        #expect(standard.displayRows(deduplicatingTraffic: false) == [[.activeToday, .activeWeek, .newWeek]])

        let withConnector = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek], [.mrr, .reviewsToAnswer]])
        #expect(withConnector.displayRows(deduplicatingTraffic: true) == [[.mrr, .reviewsToAnswer]])

        let custom = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .revenue]])
        #expect(custom.displayRows(deduplicatingTraffic: true) == [[.activeToday, .activeWeek, .revenue]])
    }

    @Test func snapshotChangeTracksPerSurfaceTrafficRisesAndQuietStaysNone() throws {
        let project = Project(
            name: "Lumen",
            tint: .ink,
            posthog: PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Lumen", timeZone: "UTC")
        )
        let beforeTraffic = TrafficSnapshot(
            hourStart: Self.now,
            hoursToday: 16,
            today: TrafficBundle(uv: .init(total: 100), pv: .init(total: 400), newUsers: .init(total: 12)),
            surfacesToday: ["web": TrafficBundle(uv: .init(total: 70), pv: .init(total: 300), newUsers: .init(total: 8))]
        )
        let afterTraffic = TrafficSnapshot(
            hourStart: Self.now,
            hoursToday: 16,
            today: TrafficBundle(uv: .init(total: 114), pv: .init(total: 462), newUsers: .init(total: 15)),
            surfacesToday: ["web": TrafficBundle(uv: .init(total: 81), pv: .init(total: 350), newUsers: .init(total: 10))]
        )
        let old = ProjectSnapshot(
            projectId: project.id, fetchedAt: Self.now, dayStart: Self.clock.todayStart,
            values: [.totalUsers: 1000, .activeToday: 100, .pageviews: 400, .newUsers: 12],
            traffic: beforeTraffic, countedAs: project.metrics.inEffect
        )
        let quiet = ProjectSnapshot(
            projectId: project.id, fetchedAt: Self.now, dayStart: Self.clock.todayStart,
            values: [.totalUsers: 1000, .activeToday: 100, .pageviews: 400, .newUsers: 12],
            traffic: beforeTraffic, countedAs: project.metrics.inEffect
        )
        #expect(SnapshotChange.overview(for: project, from: old, to: quiet) == SnapshotChange.none)

        let risen = ProjectSnapshot(
            projectId: project.id, fetchedAt: Self.now, dayStart: Self.clock.todayStart,
            values: [.totalUsers: 1003, .activeToday: 114, .pageviews: 462, .newUsers: 15],
            traffic: afterTraffic, countedAs: project.metrics.inEffect
        )
        let change = try #require(SnapshotChange.overview(for: project, from: old, to: risen))
        #expect(change[.activeToday] == 14)
        #expect(change[.pageviews] == 62)
        #expect(change[.newUsers] == 3)
        #expect(change.trafficSurfaces["web"] == TrafficSurfaceDelta(uv: 11, pv: 50, newUsers: 2))

        // Codable round-trip preserves trafficSurfaces.
        let encoded = try JSONEncoder().encode(change)
        let decoded = try JSONDecoder().decode(SnapshotChange.self, from: encoded)
        #expect(decoded == change)
    }

    @Test func demoWorldPopulatesHourlyWeekAndMonthTrafficCurves() throws {
        var rng = SystemRandomNumberGenerator()
        let world = DemoWorld.make(now: Self.now, lateInDay: true, random: &rng)
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let snap = try #require(world.snapshot(for: lumen))
        let traffic = try #require(snap.traffic)

        #expect(traffic.today.uv.total == Int(snap.values[.activeToday] ?? 0))
        #expect(traffic.today.uv.points.count == traffic.hoursToday)
        #expect(traffic.today.uv.previousPoints.count == 24)
        #expect(traffic.last24Hours.uv.points.count == 24)
        #expect(traffic.week.uv.points.count == 7)
        #expect(traffic.surfacesToday["visitors"] != nil)

        let month = try #require(world.trafficMonth(for: lumen))
        #expect(month.total.uv.points.count == 30)
        #expect(month.total.pv.points.count == 30)
        #expect(month.total.newUsers.points.count == 30)
        #expect(month.surfaces["visitors"]?.uv.points.count == 30)
        #expect(month.total.uv.previousPoints.count == 30)
        #expect(month.total.uv.previousTotal.map { $0 > 0 && $0 < month.total.uv.total } == true)
    }
}
