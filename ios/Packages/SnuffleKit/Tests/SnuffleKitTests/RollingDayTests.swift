import Foundation
import Testing
@testable import SnuffleKit

struct RollingDayTests {
    @Test func adjacentWindowsCrossDSTWithoutRoundingOrChangingYesterday() {
        let now = ISO8601.parse("2026-03-08T10:05:17Z")!
        let clock = ProjectClock(now: now, timeZoneIdentifier: "America/New_York")
        let mid = PostHogQueries.at(ISO8601.parse("2026-03-07T10:05:17Z")!)
        let start = PostHogQueries.at(ISO8601.parse("2026-03-06T10:05:17Z")!)
        let scope = PeopleScope(MetricSettings(newUsers: .firstSeen, revenue: .none, activityEvent: "opened", unit: .install))
        let short = PostHogQueries.peopleToday(scope, clock: clock, compareRolling: false)
        #expect(!short.contains("active_previous_24h"))
        #expect(short.contains("FROM events WHERE timestamp >= \(PostHogQueries.at(clock.yesterdayStart))"))
        let sql = PostHogQueries.peopleToday(scope, clock: clock)
        #expect(sql.contains("uniqExactIf(distinct_id, timestamp >= \(mid) AND timestamp < \(PostHogQueries.at(now)) AND event = 'opened') AS active_24h"))
        #expect(sql.contains("timestamp >= \(start) AND timestamp < \(mid) AND event = 'opened') AS active_previous_24h"))
        #expect(sql.contains("timestamp >= \(PostHogQueries.at(clock.yesterdayStart)) AND timestamp < \(PostHogQueries.at(clock.sameTimeYesterday))"))
        #expect(PostHogQueries.firstSeen(scope, clock: clock).contains("countIf(first >= \(start) AND first < \(mid))"))
    }

    @Test func registrationIsDeduplicatedAndSalesKeepTheirOwnAmountsAndCounts() throws {
        let clock = ProjectClock(now: Date(timeIntervalSince1970: 1_800_000_000), timeZoneIdentifier: "UTC")
        let settings = MetricSettings(newUsers: .event("join"), revenue: .posthogEvent(event: "paid", valueProperty: "amount"))
        let query = try #require(PostHogQueries.counts(settings: settings, events: [], week: true, clock: clock, rolling: true))
        let window = "timestamp >= fromUnixTimestamp(1799913600) AND timestamp < fromUnixTimestamp(1800000000)"
        #expect(query.sql.contains("uniqExactIf(person_id, event = 'join' AND \(window))"))
        #expect(query.sql.contains("sumIf(toFloat(properties['amount']), event = 'paid' AND \(window))"))
        #expect(query.sql.contains("countIf(event = 'paid' AND \(window))"))
        let row = Array(repeating: JSONValue.number(1), count: 12) + [11, 99.5, 3, 8, 77, 2].map(JSONValue.number)
        let counts = PostHogParsing.counts(row, columns: query.columns)
        #expect(counts.pair(.newUsers) == RollingPair(11, previous: 8))
        #expect(counts.pair(.revenue) == RollingPair(99.5, previous: 77))
        #expect(counts.pair(.orders) == RollingPair(3, previous: 2))
        #expect(counts.values[.revenue] == 1)
    }

    @Test func firstUseColumnsDoNotShiftDailyAndHourlyPoints() {
        let prefix: [JSONValue] = [.string("ios"), .number(1), .number(2), .number(3), .number(4), .number(5), .number(6)]
        let days = Array(repeating: JSONValue.number(7), count: 14)
        let hours = Array(repeating: JSONValue.number(9), count: 48)
        let parsed = PostHogParsing.firstSeen([prefix + days + hours, [.string("web"), .number(0), .number(0), .number(0), .number(0), .number(3), .number(1)]])
        #expect(parsed.rolling == 8 && parsed.priorRolling == 7)
        #expect(parsed.daily == Array(repeating: 7, count: 14))
        #expect(parsed.hourly.first == 9)
    }

    @Test func oldSnapshotsDoNotInventRollingValues() throws {
        var traffic = TrafficSnapshot(hourStart: Date(), hoursToday: 2)
        func roundTrip() throws -> TrafficSnapshot {
            try JSONDecoder().decode(TrafficSnapshot.self, from: JSONEncoder().encode(traffic))
        }
        #expect(try roundTrip().rollingDay == nil)
        traffic.rollingDay = RollingDay(active: RollingPair(0, previous: 5), firstUsers: 4)
        #expect(try roundTrip() == traffic)
    }
}
