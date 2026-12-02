import Foundation
import Testing
@testable import SnuffleKit

/// The chips on a project's page and how a large dashboard reads in one row per chart. Names and values are made up.
@Suite("Dashboard shelf")
struct DashboardShelfTests {
    let ref = DashboardRef(id: 1, name: "Launch")

    /// The words in the language the tests run in.
    func local(_ text: String.LocalizationValue) -> String {
        String(localized: text, bundle: .module)
    }

    func json(_ text: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    func day(_ text: String) -> Date { InsightResult.day(text)! }

    @Test func listsTagsTheHomeDashboardAndWhatPostHogMade() {
        let list = DashboardReading.summaries(json(#"""
        {"results":[
          {"id":1,"name":"Home","pinned":true,"tags":["growth"],"last_accessed_at":"2026-11-30T08:00:00Z","creation_mode":"default"},
          {"id":2,"name":"Flag usage","creation_mode":"template","last_viewed_at":"2026-11-29T08:00:00Z","last_accessed_at":"2026-12-01T08:00:00Z"}
        ]}
        """#), primary: 1)
        #expect(list.map(\.id) == [1, 2])
        #expect(list[0].primary && !list[1].primary)
        #expect(list[0].tags == ["growth"] && !list[0].generated && list[1].generated)
        // The person's own last view wins over the team's.
        #expect(list[1].lastSeen == ISO8601.parse("2026-11-29T08:00:00Z"))
        #expect(list[0].lastSeen == ISO8601.parse("2026-11-30T08:00:00Z"))
    }

    @Test func startsWithTheHomeDashboardWhatIsFollowedAndRecentPinnedOnes() {
        let list = [
            DashboardSummary(id: 1, name: "Old pinned", pinned: true, lastSeen: day("2026-10-01")),
            DashboardSummary(id: 2, name: "Home", primary: true),
            DashboardSummary(id: 3, name: "Recent pinned", pinned: true, lastSeen: day("2026-11-30")),
            DashboardSummary(id: 4, name: "Counting"),
            DashboardSummary(id: 5, name: "Flag", pinned: true, generated: true, lastSeen: day("2026-12-01")),
            DashboardSummary(id: 6, name: "Unpinned", lastSeen: day("2026-12-01"))
        ]
        let starters = DashboardShelf.starters(list, following: [DashboardRef(id: 4, name: "Counting"), DashboardRef(id: 2, name: "Home")])
        #expect(starters.map(\.id) == [2, 4, 3, 1])
        let many = (10..<20).map { DashboardSummary(id: $0, name: "P\($0)", pinned: true) }
        #expect(DashboardShelf.starters(many, following: []).count == DashboardShelf.starterCount)
    }

    @Test func dropsTheProjectsNameFromItsDashboards() {
        #expect(DashboardShelf.name("Acme Mobile📱", in: "Acme") == "Mobile📱")
        #expect(DashboardShelf.name("acme · Growth", in: "Acme") == "Growth")
        #expect(DashboardShelf.name("Acme", in: "Acme") == "Acme")
        #expect(DashboardShelf.name("Acmes board", in: "Acme") == "Acmes board")
        #expect(DashboardShelf.name("Acme插件", in: "Acme") == "插件")
        #expect(DashboardShelf.name("Growth", in: "Acme") == "Growth")
    }

    @Test func dropsWhatEveryChartStartsWith() {
        func tile(_ id: Int, _ name: String, kind: InsightTile.Kind = .trends) -> InsightTile {
            InsightTile(id: id, name: name, kind: kind, query: nil, dashboard: ref)
        }
        let shared = DashboardShelf.tileNames([
            tile(1, "App · Daily active"), tile(2, "App · Weekly active"), tile(3, "App · New users"), tile(-4, "## Notes", kind: .text)
        ])
        #expect(shared == [1: "Daily active", 2: "Weekly active", 3: "New users"])
        // A shared first word without a separator after it is part of the names.
        let words = DashboardShelf.tileNames([tile(1, "Paywall seen"), tile(2, "Paying users"), tile(3, "Pages")])
        #expect(words == [1: "Paywall seen", 2: "Paying users", 3: "Pages"])
        // Two charts are too few to tell.
        #expect(DashboardShelf.tileNames([tile(1, "App · A"), tile(2, "App · B")]) == [1: "App · A", 2: "App · B"])
        // A name that is only the shared part keeps it.
        #expect(DashboardShelf.tileNames([tile(1, "App · A"), tile(2, "App · B"), tile(3, "App ·")])[3] == "App ·")
    }

    @Test func aDailyChartReadsAsTodayAgainstYesterday() {
        let utc = TimeZone(identifier: "UTC")!
        let now = ISO8601.parse("2026-12-02T10:00:00Z")!
        let labels = (1...14).map { String(format: "2026-11-%02d", $0 + 18 - 1) }.dropLast(2) + ["2026-12-01", "2026-12-02"]
        let values = (1...14).map(Double.init)
        let chart = InsightResult.Chart(style: .lines, axis: .dates(interval: "day"), labels: Array(labels), series: [.init(name: "Active", values: values)])
        let glance = InsightResult.Shape.chart(chart).glance(zone: utc, now: now)
        #expect(glance.value == Format.decimal(14))
        #expect(glance.note == local("今天") + " · " + local("昨天") + " " + Format.decimal(13))
        #expect(glance.spark == values)
        #expect(glance.parts.isEmpty)
    }

    @Test func stackedPartsAddUpAndSplit() {
        let utc = TimeZone(identifier: "UTC")!
        let now = ISO8601.parse("2026-12-02T10:00:00Z")!
        let chart = InsightResult.Chart(
            style: .stackedBars, axis: .dates(interval: "day"), labels: ["2026-12-01", "2026-12-02"],
            series: [.init(name: "iOS", values: [3, 4]), .init(name: "Android", values: [5, 6])]
        )
        let glance = InsightResult.Shape.chart(chart).glance(zone: utc, now: now)
        #expect(glance.value == Format.decimal(10))
        #expect(glance.spark == [8, 10])
        #expect(glance.parts.map(\.name) == ["Android", "iOS"])
    }

    @Test func periodsAreSaidRelativeToTheProjectsToday() {
        let now = ISO8601.parse("2026-12-02T02:00:00Z")!
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let utc = TimeZone(identifier: "UTC")!
        // 02:00 UTC is already the 2nd in Shanghai and in UTC.
        #expect(InsightResult.Shape.period("2026-12-02", interval: "day", zone: shanghai, now: now) == local("今天"))
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        // But still the 1st in Los Angeles.
        #expect(InsightResult.Shape.period("2026-12-01", interval: "day", zone: pacific, now: now) == local("今天"))
        #expect(InsightResult.Shape.period("2026-11-30", interval: "day", zone: utc, now: now) == Format.period(day("2026-11-30"), interval: "day"))
        #expect(InsightResult.Shape.period("2026-11-30", interval: "week", zone: utc, now: now) == local("这周"))
        #expect(InsightResult.Shape.period("2026-11-01", interval: "month", zone: utc, now: now) == local("上个月"))
        #expect(InsightResult.Shape.period("Chrome", interval: "day", zone: utc, now: now) == "Chrome")
    }

    @Test func otherShapesGlanceAtTheirMainNumber() {
        let utc = TimeZone(identifier: "UTC")!
        let numbers = InsightResult.Shape.numbers([.init(name: "Signups", value: 42, previous: 40)], .number).glance(zone: utc)
        #expect(numbers.value == Format.decimal(42) && numbers.note == local("之前 \(Format.decimal(40))"))
        let funnel = InsightResult.Shape.funnel(.init(steps: [.init(name: "A", count: 200), .init(name: "B", count: 50)])).glance(zone: utc)
        #expect(funnel.value == Format.percent(0.25))
        let retention = InsightResult.Shape.retention(.init(period: "Day", rows: [], mean: [1, 0.125])).glance(zone: utc)
        #expect(retention.value == Format.percent(0.125) && retention.note == local("次日"))
        let table = InsightResult.Shape.table(columns: ["a", "b"], rows: [["1", "2"], ["3", "4"]]).glance(zone: utc)
        #expect(table.value == nil && table.note == local("\(2) 行"))
        #expect(InsightResult.Shape.empty.glance(zone: utc) == Glance())
    }
}
