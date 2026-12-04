import Foundation
import Testing
@testable import SnuffleKit

/// Numbers a card takes from a dashboard chart (`Metric.chart`). Names and values are made up.
@Suite("Chart numbers")
struct ChartNumberTests {
    let utc = TimeZone(identifier: "UTC")!
    let now = ISO8601.parse("2026-12-02T10:00:00Z")!

    func local(_ text: String.LocalizationValue) -> String {
        String(localized: text, bundle: .module)
    }

    let ref = DashboardRef(id: 1, name: "Mobile")

    func tile(_ id: Int) -> InsightTile {
        InsightTile(id: id, name: "每日新增", kind: .trends, query: .null, dashboard: ref)
    }

    /// Daily values ending today, 2026-12-02.
    func daily(_ values: [Double], format: ValueFormat = .number) -> InsightResult.Shape {
        let labels = ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02"].suffix(values.count).map(\.self)
        return .chart(InsightResult.Chart(style: .lines, axis: .dates(interval: "day"), labels: labels, series: [.init(name: "New", values: values)], format: format))
    }

    let number = ChartNumber(tile: 7, pick: .latest, name: "移动端新增", format: ValueFormat(unit: .money, currency: "USD"), source: "Mobile › 每日新增")

    @Test func aChartNumberKeepsWhatItIsInItsId() {
        let metric = Metric.chart(number)
        #expect(metric.id.hasPrefix("chart:"))
        #expect(Metric(id: metric.id) == metric)
        #expect(Metric(id: "chart:{broken") == nil)
        #expect(metric.title == "移动端新增")
        #expect(metric.analyticsName == "chart")
        #expect(!metric.isShared && !metric.isHourly && !metric.followsCounting)
        #expect(metric.reference == .previousPeriod)
        var total = number
        total.pick = .total
        #expect(Metric.chart(total).reference == nil)
    }

    @Test func aCardKeepsItsChartNumbers() throws {
        let layout = CardLayout(big: [.totalUsers], rows: [[.activeToday, .chart(number)]])
        let decoded = try JSONDecoder().decode(CardLayout.self, from: JSONEncoder().encode(layout))
        #expect(decoded == layout)
    }

    @Test func aDailyChartOffersTodayYesterdayAndItsSum() {
        let choices = daily([5, 6, 7, 8]).choices(zone: utc, now: now)
        #expect(choices.map(\.pick) == [.latest, .previous, .total])
        #expect(choices.map(\.label) == [local("今天"), local("昨天"), ChartChoiceLabels.span(4)])
        #expect(choices.map(\.reading) == [ChartReading(value: 8, before: 7), ChartReading(value: 7, before: 6), ChartReading(value: 26)])
    }

    @Test func sharesDurationsAndPeopleDoNotAddUp() {
        #expect(daily([0.2, 0.3], format: .percent).choices(zone: utc, now: now).map(\.pick) == [.latest, .previous])
        #expect(daily([4]).choices(zone: utc, now: now).map(\.pick) == [.latest])
        #expect(daily([5, 6]).choices(zone: utc, now: now, people: true).map(\.pick) == [.latest, .previous])
        func trends(_ math: String) -> InsightTile {
            InsightTile(id: 1, name: "Active", kind: .trends, query: .object(["kind": .string("TrendsQuery"), "series": .array([.object(["event": .string("app_opened"), "math": .string(math)])])]), dashboard: ref)
        }
        #expect(trends("dau").countsPeople && trends("weekly_active").countsPeople)
        #expect(!trends("total").countsPeople && !trends("first_time_for_user").countsPeople)
    }

    @Test func otherChartsGiveTheirOneNumber() {
        let numbers = InsightResult.Shape.numbers([.init(name: "Signups", value: 42, previous: 40)], .number)
        #expect(numbers.choices(zone: utc, now: now).map(\.reading) == [ChartReading(value: 42, before: 40)])
        let funnel = InsightResult.Shape.funnel(.init(steps: [.init(name: "A", count: 200), .init(name: "B", count: 50)]))
        #expect(funnel.choices(zone: utc, now: now).map(\.reading) == [ChartReading(value: 0.25)])
        #expect(funnel.choices(zone: utc, now: now).first?.format.unit == .fraction)
        #expect(InsightResult.Shape.empty.choices(zone: utc, now: now).isEmpty)
        #expect(InsightResult.Shape.table(columns: ["a"], rows: [["1"], ["2"]]).choices(zone: utc, now: now).isEmpty)
    }

    @Test func readingsComeFromEachChartRunOnce() {
        var yesterday = number
        yesterday.pick = .previous
        let read = ChartNumber.readings([number, yesterday], shapes: [7: daily([5, 6, 7])])
        #expect(read.values == [.chart(number): 7, .chart(yesterday): 6])
        #expect(read.previous == [.chart(number): 6, .chart(yesterday): 5])
        #expect(ChartNumber.readings([number], shapes: [:]).values.isEmpty)
    }

    @Test func aChartNumberNeedsItsChartAndPostHog() {
        var project = Project(name: "Acme", tint: .ink)
        #expect(!Metric.chart(number).isAvailable(in: project))
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Acme", timeZone: "UTC")
        project.cardCharts = [tile(7)]
        #expect(Metric.chart(number).isAvailable(in: project))
        project.unlink(.posthog)
        #expect(project.cardCharts.isEmpty)
    }

    @Test func chartsNoNumberIsTakenFromAreDropped() {
        var project = Project(name: "Acme", tint: .ink, card: CardLayout(big: [.totalUsers], rows: [[.chart(number)]]))
        project.cardCharts = [tile(7), tile(8)]
        project.keepCardChartsInUse()
        #expect(project.cardCharts.map(\.id) == [7])
    }

    @Test func aNumberGoesInTheFirstFreePlaceOrReplacesItsOlderSelf() throws {
        let card = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]])
        let placed = try #require(card.pinning(number))
        #expect(placed.rows == [[.activeToday, .activeWeek, .newWeek], [.chart(number)]])
        var renamed = number
        renamed.name = "新增（移动）"
        #expect(placed.pinning(renamed)?.rows == [[.activeToday, .activeWeek, .newWeek], [.chart(renamed)]], "the same number of the same chart is renamed in place")
        var total = number
        total.pick = .total
        #expect(placed.pinning(total)?.rows.last == [.chart(number), .chart(total)])
        let full = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek], [.activeMonth, .newUsers, .pageviews]])
        #expect(full.pinning(number) == nil)
    }

    @Test func aDailyCountEndingTodayCanStandForASurface() {
        let values = (1...20).map(Double.init)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd"
        let labels = (0..<20).map { formatter.string(from: now.addingTimeInterval(Double($0 - 19) * 86_400)) }
        let chart = InsightResult.Shape.chart(InsightResult.Chart(style: .lines, axis: .dates(interval: "day"), labels: labels, series: [.init(name: "DAU", values: values)], format: .number))
        #expect(chart.surfaceDays(zone: utc, now: now) == Array(7...20))
        let yesterday = now.addingTimeInterval(86_400)
        #expect(chart.surfaceDays(zone: utc, now: yesterday) == nil, "a chart that stops before today")
        #expect(daily([0.2, 0.3], format: .percent).surfaceDays(zone: utc, now: now) == nil)
        let lines = InsightResult.Shape.chart(InsightResult.Chart(style: .lines, axis: .dates(interval: "day"), labels: labels, series: [.init(name: "iOS", values: values), .init(name: "Android", values: values)], format: .number))
        #expect(lines.surfaceDays(zone: utc, now: now) == nil, "lines side by side are not one count")
        #expect(lines.choices(zone: utc, now: now).first?.label == "iOS · " + local("今天"), "a number from one of them says which")
        let weekly = InsightResult.Shape.chart(InsightResult.Chart(style: .lines, axis: .dates(interval: "week"), labels: ["2026-11-30"], series: [.init(name: "WAU", values: [3])], format: .number))
        #expect(weekly.surfaceDays(zone: utc, now: now) == nil)
    }

    @Test func aSurfaceKeepsItsChartAndItsRowShowsIt() throws {
        let surface = ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"]), chart: 7)
        let decoded = try JSONDecoder().decode(ProjectSurface.self, from: JSONEncoder().encode(surface))
        #expect(decoded.chart == 7)
        let own = try JSONEncoder().encode(ProjectSurface(id: "ios", rule: .other))
        #expect(!String(decoding: own, as: UTF8.self).contains("chart"), "saved as before without one")
        #expect(try JSONDecoder().decode(ProjectSurface.self, from: own).chart == nil)
        #expect(surface.counting == ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"])).counting, "a chart changes no people number")

        let row = SurfaceNumbers(id: "ios", daily: [1, 2, 3], week: 5, month: 9, board: [4, 5, 6])
        #expect(row.value(.activeToday) == 6 && row.days == [4, 5, 6])
        #expect(row.value(.activeWeek) == 5 && row.value(.activeMonth) == 9, "a chart only has days")
        #expect(SurfaceNumbers(id: "ios", daily: [1, 2, 3], week: 5).value(.activeToday) == 3)

        var project = Project(name: "Acme", tint: .ink, metrics: MetricSettings(newUsers: .firstSeen, revenue: .none, surfaces: [surface]))
        project.cardCharts = [tile(7), tile(8)]
        project.keepCardChartsInUse()
        #expect(project.cardCharts.map(\.id) == [7], "a surface's chart is kept")
    }

    @Test func aChartThatFailedKeepsTheDaysLastNumber() {
        let projectId = UUID()
        let day = ISO8601.parse("2026-12-02T00:00:00Z")!
        var before = ProjectSnapshot(projectId: projectId, fetchedAt: now, dayStart: day)
        before.values[.chart(number)] = 314
        before.previous[.chart(number)] = 523
        let after = ProjectSnapshot(projectId: projectId, fetchedAt: now.addingTimeInterval(600), dayStart: day).fillingGaps(from: before)
        #expect(after.values[.chart(number)] == 314)
        #expect(after.previous[.chart(number)] == 523)
        let tomorrow = ProjectSnapshot(projectId: projectId, fetchedAt: now.addingTimeInterval(86_400), dayStart: day.addingTimeInterval(86_400)).fillingGaps(from: before)
        #expect(tomorrow.values[.chart(number)] == nil)
    }
}

/// The span label as the code writes it, in the language the tests run in.
enum ChartChoiceLabels {
    static func span(_ count: Int) -> String { InsightResult.Shape.span(count, interval: "day") }
}
