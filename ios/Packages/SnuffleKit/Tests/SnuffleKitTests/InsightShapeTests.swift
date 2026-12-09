import Foundation
import Testing
@testable import SnuffleKit

/// Every kind of dashboard tile, read from results shaped like PostHog's, with made-up names and numbers.
@Suite("Insight shapes")
struct InsightShapeTests {
    func json(_ text: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    let ref = DashboardRef(id: 7, name: "Launch")
    let now = ISO8601.parse("2026-11-26T12:00:00Z")!

    func tile(_ kind: InsightTile.Kind, display: String? = nil, query: String = "{}", settings: String? = nil) -> InsightTile {
        InsightTile(id: 1, name: "Chart", kind: kind, display: display, chartSettings: settings.map(json), query: json(query), dashboard: ref)
    }

    // MARK: Dashboard

    @Test func textCardsAndUnplacedTilesKeepTheirPlace() {
        let detail = DashboardReading.detail(json(#"""
        {"tiles":[
          {"id":40,"layouts":{},"insight":{"id":4,"name":"Unplaced","query":{"kind":"InsightVizNode","source":{"kind":"LifecycleQuery","series":[]}}}},
          {"id":10,"layouts":{"sm":{"x":0,"y":0}},"text":{"body":"## Growth\nNew people *this week*."}},
          {"id":30,"layouts":{"sm":{"x":6,"y":2}},"insight":{"id":3,"name":"Paths","query":{"kind":"InsightVizNode","source":{"kind":"PathsQuery"}}}},
          {"id":20,"layouts":{"sm":{"x":0,"y":2}},"insight":{"id":2,"name":"Retention","query":{"kind":"InsightVizNode","source":{"kind":"RetentionQuery","retentionFilter":{"period":"Week"}}}}},
          {"id":50,"insight":{"id":5,"name":"Events","query":{"kind":"DataTableNode","source":{"kind":"EventsQuery","select":["*"]}}}},
          {"id":60,"insight":{"id":6,"name":"Sticky","query":{"kind":"InsightVizNode","source":{"kind":"StickinessQuery","stickinessFilter":{"display":"ActionsBar"}}}}}
        ]}
        """#), ref: ref)
        #expect(detail.tiles.map(\.id) == [-10, 2, 3, 4, 5, 6])
        #expect(detail.tiles.map(\.kind) == [.text, .retention, .paths, .lifecycle, .unsupported, .stickiness])
        #expect(detail.tiles[0].text == "## Growth\nNew people *this week*.")
        #expect(!detail.tiles[0].canDraw && !detail.tiles[4].canDraw)
        #expect(detail.tiles[4].query == nil)
        #expect(detail.tiles[5].display == "ActionsBar")
        #expect(detail.tiles[1].query?["kind"]?.string == "RetentionQuery", "runs the query inside the visualization")
        #expect(DashboardReading.counting(detail) == nil)
    }

    @Test func dashboardsBringTheResultsPostHogAlreadyHas() {
        let detail = DashboardReading.detail(json(#"""
        {"tiles":[
          {"layouts":{"sm":{"x":0,"y":0}},"insight":{"id":1,"name":"Active","last_refresh":"2026-11-26T10:15:00Z","result":[{"label":"Active","data":[],"count":0,"aggregated_value":42}],
            "query":{"kind":"InsightVizNode","source":{"kind":"TrendsQuery","series":[],"trendsFilter":{"display":"BoldNumber"}}}}},
          {"layouts":{"sm":{"x":0,"y":1}},"insight":{"id":2,"name":"Never run","last_refresh":null,"result":null,
            "query":{"kind":"InsightVizNode","source":{"kind":"TrendsQuery","series":[]}}}},
          {"layouts":{"sm":{"x":0,"y":2}},"insight":{"id":3,"name":"Table","last_refresh":"2026-11-26T09:00:00Z","result":[["a",1]],"columns":["name","value"],
            "query":{"kind":"DataVisualizationNode","source":{"kind":"HogQLQuery","query":"SELECT 1"}}}},
          {"layouts":{"sm":{"x":0,"y":3}},"insight":{"id":4,"name":"No columns","last_refresh":"2026-11-26T09:00:00Z","result":[["a",1]],
            "query":{"kind":"DataVisualizationNode","source":{"kind":"HogQLQuery","query":"SELECT 1"}}}},
          {"layouts":{"sm":{"x":0,"y":4}},"insight":{"id":5,"name":"Funnel","last_refresh":"2026-11-26T08:00:00Z","result":[{"name":"a","count":10},{"name":"b","count":4}],
            "query":{"kind":"InsightVizNode","source":{"kind":"FunnelsQuery","series":[]}}}}
        ]}
        """#), ref: ref)
        let cached = detail.tiles.map { detail.cachedResult(for: $0) }
        #expect(cached.map { $0 != nil } == [true, false, true, false, true], "none for a chart never run, nor a table without its columns")
        #expect(cached[0]?.fetchedAt == ISO8601.parse("2026-11-26T10:15:00Z"))
        #expect(cached[0]?.numbers(for: detail.tiles[0]) == [.init(name: "Active", value: 42)])
        #expect(cached[2]?.rows.count == 1)
        #expect(cached[4]?.funnels.first?.map(\.count) == [10, 4])
    }

    // MARK: Trends

    @Test func trendDisplaysKeepTheirOwnChart() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"label":"a","data":[1,2,3],"days":["2026-11-24","2026-11-25","2026-11-26"],"count":6,"compare_label":"current"},
          {"label":"a","data":[2,2,2],"days":["2026-11-21","2026-11-22","2026-11-23"],"count":6,"compare_label":"previous"}
        ]}
        """#), kind: .trends, at: now)
        func chart(_ display: String) -> InsightResult.Chart? {
            if case .chart(let chart) = result.shape(for: tile(.trends, display: display, query: #"{"interval":"day"}"#)) { return chart }
            return nil
        }
        #expect(chart("ActionsLineGraph")?.style == .lines)
        #expect(chart("ActionsLineGraph")?.previous == [.init(name: "a", values: [2, 2, 2])], "the period before, under the line it compares with")
        #expect(chart("ActionsLineGraphCumulative")?.style == .lines)
        #expect(chart("ActionsBar")?.style == .stackedBars)
        #expect(chart("ActionsBar")?.previous == [], "bars do not draw the period before")
        #expect(chart("ActionsUnstackedBar")?.style == .groupedBars)
        #expect(chart("ActionsAreaGraph")?.style == .areas)
        #expect(chart("ActionsLineGraph")?.labels == ["2026-11-24", "2026-11-25", "2026-11-26"])
        #expect(chart("ActionsLineGraph")?.series.count == 1)
        #expect(result.shape(for: tile(.trends, display: "Metric")) == .numbers([.init(name: "a", value: 6, previous: 6)], .number))
        #expect(result.shape(for: tile(.trends, display: "Metric", query: #"{"trendsFilter":{"metricSummary":"average"}}"#)) == .numbers([.init(name: "a", value: 2, previous: 2)], .number))
    }

    /// One event counted two ways (total and people), compared with the period before: labels alike, orders apart.
    @Test func eachSeriesComparesWithItsOwnPeriodBefore() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"label":"opened","action":{"order":0},"data":[10,20],"days":["2026-11-25","2026-11-26"],"aggregated_value":30,"compare_label":"current"},
          {"label":"opened","action":{"order":1},"data":[3,4],"days":["2026-11-25","2026-11-26"],"aggregated_value":5,"compare_label":"current"},
          {"label":"opened","action":{"order":0},"data":[8,9],"days":["2026-11-23","2026-11-24"],"aggregated_value":17,"compare_label":"previous"},
          {"label":"opened","action":{"order":1},"data":[2,2],"days":["2026-11-23","2026-11-24"],"aggregated_value":3,"compare_label":"previous"}
        ]}
        """#), kind: .trends, at: now)
        #expect(result.shape(for: tile(.trends, display: "BoldNumber")) == .numbers([
            .init(name: "opened", value: 30, previous: 17), .init(name: "opened", value: 5, previous: 3)
        ], .number))
        guard case .chart(let chart) = result.shape(for: tile(.trends, display: "ActionsLineGraph")) else {
            Issue.record("expected lines")
            return
        }
        #expect(chart.series.map(\.name) == ["opened", "opened (2)"])
        #expect(chart.previous == [.init(name: "opened", values: [8, 9]), .init(name: "opened (2)", values: [2, 2])], "renamed with their series")
    }

    @Test func breakdownsAreNamedAndRankedValuesComeLargestFirst() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"label":"Opened - US","custom_name":"Opened","order":0,"breakdown_value":["US"],"aggregated_value":30,"data":[]},
          {"label":"Opened - Other","custom_name":"Opened","order":0,"breakdown_value":["$$_posthog_breakdown_other_$$"],"aggregated_value":5,"data":[]},
          {"label":"Opened - none","custom_name":"Opened","order":0,"breakdown_value":["$$_posthog_breakdown_null_$$"],"aggregated_value":2,"data":[]},
          {"label":"Opened - JP","custom_name":"Opened","order":0,"breakdown_value":["JP"],"aggregated_value":40,"data":[]}
        ]}
        """#), kind: .trends, at: now)
        guard case .ranking(let ranking, _) = result.shape(for: tile(.trends, display: "ActionsBarValue")) else {
            Issue.record("expected a ranking")
            return
        }
        #expect(ranking.map(\.value) == [40, 30, 5, 2])
        #expect(result.shape(for: tile(.trends, display: "ActionsBarValue")) == .ranking(ranking, .number))
        #expect(ranking.map(\.name) == ["JP", "US", InsightResult.breakdownName(InsightResult.otherBreakdown), InsightResult.breakdownName(InsightResult.nullBreakdown)])
        #expect(!ranking[2].name.contains("$$"))
        guard case .ranking(let countries, _) = result.shape(for: tile(.trends, display: "WorldMap")) else {
            Issue.record("expected countries")
            return
        }
        #expect(countries.first?.name == Format.place("JP"))

        // Two events broken down: each series says which event it counts.
        let two = InsightResult.parse(json(#"""
        {"results":[
          {"label":"a","custom_name":"Opened","order":0,"breakdown_value":"ios","data":[1],"days":["2026-11-26"]},
          {"label":"b","custom_name":"Paid","order":1,"breakdown_value":"ios","data":[2],"days":["2026-11-26"]}
        ]}
        """#), kind: .trends, at: now)
        #expect(two.series.map(\.label) == ["Opened · ios", "Paid · ios"])
    }

    @Test func manySeriesStayReadable() {
        let items = (1...9).map { #"{"label":"s\#($0)","data":[\#($0),\#($0)],"days":["2026-11-25","2026-11-26"]}"# }.joined(separator: ",")
        let result = InsightResult.parse(json(#"{"results":[\#(items)]}"#), kind: .trends, at: now)
        guard case .chart(let stacked) = result.shape(for: tile(.trends, display: "ActionsBar")),
              case .chart(let lines) = result.shape(for: tile(.trends, display: "ActionsLineGraph")) else {
            Issue.record("expected charts")
            return
        }
        // A stack keeps its totals: the smallest series fold into one.
        #expect(stacked.series.count == 6)
        #expect(stacked.series.last?.values == [10, 10])
        #expect(stacked.series.reduce(0) { $0 + $1.values[0] } == 45)
        // Lines leave the smallest out and say how many.
        #expect(lines.series.count == 6 && lines.hidden == 3)
        #expect(lines.series.map(\.name).contains("s9") && !lines.series.map(\.name).contains("s1"))
    }

    @Test func seriesNamesStayUniqueAndAStackHasOneOther() {
        let other = InsightResult.breakdownName(InsightResult.otherBreakdown)
        let alike = InsightResult.chart(style: .lines, axis: .categories, labels: ["x"], series: [
            .init(name: "a", values: [1]), .init(name: "a", values: [2]), .init(name: "a (2)", values: [3])
        ])
        #expect(Set(alike.series.map(\.name)).count == 3)
        // PostHog's own "other" goes in with the series folded away.
        let many = (1...7).map { InsightResult.NamedSeries(name: "s\($0)", values: [Double($0)]) } + [.init(name: other, values: [100])]
        let stacked = InsightResult.chart(style: .stackedBars, axis: .categories, labels: ["x"], series: many)
        #expect(stacked.series.filter { $0.name == other }.count == 1)
        #expect(stacked.series.count == 6)
        #expect(stacked.series.reduce(0) { $0 + $1.values[0] } == 128, "nothing lost")
    }

    @Test func aHundredPercentStackSkipsPointsWithNothing() {
        let chart = InsightResult.Chart(
            style: .stackedBars, axis: .categories, labels: ["x", "y"], series: [.init(name: "a", values: [0, 1]), .init(name: "b", values: [0, 3])], percentStack: true
        )
        #expect(chart.plotted == [[0, 0.25], [0, 0.75]])
        var plain = chart
        plain.percentStack = false
        #expect(plain.plotted == [[0, 1], [0, 3]])
    }

    @Test func amountsAreInTheProjectsCurrencyOrPlain() {
        let us = Locale(identifier: "en_US")
        #expect(Format.money(12, currency: "EUR", locale: us) == "€12")
        #expect(Format.money(3.5, currency: "USD", locale: us) == "$3.50")
        #expect(!ValueFormat(unit: .money).text(12).contains("$"), "no symbol rather than a wrong one")
        #expect(ValueFormat(unit: .money, currency: "EUR").text(12) == Format.money(12, currency: "EUR"))
        let result = InsightResult.parse(json(#"{"results":[{"label":"Revenue","data":[],"aggregated_value":120}]}"#), kind: .trends, at: now)
        let revenue = tile(.trends, display: "BoldNumber", query: #"{"trendsFilter":{"aggregationAxisFormat":"currency"}}"#)
        #expect(result.shape(for: revenue, currency: "JPY") == .numbers([.init(name: "Revenue", value: 120)], ValueFormat(unit: .money, currency: "JPY")))
    }

    @Test func oddJSONNumbersNeverCrash() {
        #expect(JSONValue.number(1e20).int == nil)
        #expect(JSONValue.number(1e20).string == String(1e20))
        #expect(JSONValue.number(42).string == "42")
        #expect(JSONValue.number(2.5).string == "2.5")
        #expect(!InsightResult.text(.number(1e20)).isEmpty)
        #expect(InsightResult.text(.number(12.5)) == Format.decimal(12.5))
    }

    @Test func numberFormatsComeFromTheChart() {
        #expect(ValueFormat(trends: json(#"{"aggregationAxisFormat":"percentage_scaled","decimalPlaces":1}"#)) == ValueFormat(unit: .fraction, decimals: 1))
        #expect(ValueFormat(trends: json(#"{"aggregationAxisFormat":"duration_ms"}"#)).unit == .milliseconds)
        #expect(ValueFormat(trends: json(#"{"aggregationAxisFormat":"numeric","aggregationAxisPostfix":" s"}"#)) == ValueFormat(suffix: " s"))
        #expect(ValueFormat(column: json(#"{"formatting":{"style":"currency","prefix":"€","decimalPlaces":2}}"#)) == ValueFormat(unit: .money, prefix: "€", decimals: 2))
        #expect(ValueFormat(trends: json(#"{"aggregationAxisFormat":"numeric","aggregationAxisPostfix":"%"}"#)).text(12) == "12%")
        #expect(ValueFormat(unit: .money, prefix: "€", decimals: 2).text(3).hasPrefix("€"))
        #expect(!ValueFormat(unit: .money, prefix: "€", decimals: 2).text(3).contains("$"))

        let us = Locale(identifier: "en_US")
        #expect(Format.decimal(1234, digits: nil, compact: false, locale: us) == "1,234")
        #expect(Format.decimal(12.346, digits: nil, compact: false, locale: us) == "12.35")
        #expect(Format.decimal(12, digits: 1, compact: false, locale: us) == "12.0")
        #expect(Format.decimal(12_500, digits: nil, compact: true, locale: us) == "12.5K")
        #expect(Format.decimal(0.5, digits: nil, compact: false, locale: Locale(identifier: "de_DE")) == "0,5")
        #expect(Format.duration(125, locale: us) == "2m 5s")
        #expect(Format.duration(2 * 86_400 + 3 * 3_600 + 60, locale: us) == "2d 3h")
        #expect(Format.duration(0.25, locale: us) == "0.2s" || Format.duration(0.25, locale: us) == "0.3s")
        let april = ISO8601.parse("2026-04-21T03:00:00Z")!
        #expect(Format.span(from: april, to: ISO8601.parse("2026-08-30T03:00:00Z")!, locale: us) == "4 months")
        #expect(Format.span(from: april, to: april.addingTimeInterval(12 * 86_400), locale: us) == "12 days")
        let minute = ISO8601.parse("2026-11-26T13:05:00Z")!
        #expect(Format.period(minute, interval: "minute", long: false, locale: us) == Format.period(minute, interval: "hour", long: false, locale: us))
        #expect(Format.period(minute, interval: "minute", long: false, locale: us).contains("05"), "a minute's label shows its minute")
    }

    // MARK: Funnels

    @Test func funnelStepsConvertFromTheFirst() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"action_id":"installed","name":"installed","custom_name":null,"order":0,"count":200,"median_conversion_time":null},
          {"action_id":"signed_up","name":"signed_up","custom_name":"Signed up","order":1,"count":80,"median_conversion_time":120.5},
          {"action_id":"paid","name":"paid","order":2,"count":10,"median_conversion_time":86400}
        ]}
        """#), kind: .funnel, at: now)
        guard case .funnel(let funnel) = result.shape(for: tile(.funnel, display: "steps")) else {
            Issue.record("expected a funnel")
            return
        }
        #expect(funnel.steps.map(\.name) == ["installed", "Signed up", "paid"])
        #expect(funnel.steps.map(\.count) == [200, 80, 10])
        #expect(funnel.steps.map(\.medianSeconds) == [nil, 120.5, 86400])
        #expect(funnel.conversion == 0.05)
        #expect(funnel.breakdowns.isEmpty)
    }

    @Test func aFunnelBrokenDownAddsUpAndRanksItsValues() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          [{"name":"a","count":30,"breakdown_value":["web"]},{"name":"b","count":3,"breakdown_value":["web"]}],
          [{"name":"a","count":50,"breakdown_value":["ios"]},{"name":"b","count":20,"breakdown_value":["ios"]}],
          [{"name":"a","count":20,"breakdown_value":["$$_posthog_breakdown_null_$$"]},{"name":"b","count":2,"breakdown_value":["$$_posthog_breakdown_null_$$"]}]
        ]}
        """#), kind: .funnel, at: now)
        guard case .funnel(let funnel) = result.shape(for: tile(.funnel, display: "steps")) else {
            Issue.record("expected a funnel")
            return
        }
        #expect(funnel.steps.map(\.count) == [100, 25])
        #expect(funnel.conversion == 0.25)
        #expect(funnel.breakdowns.map(\.name) == ["ios", "web", InsightResult.breakdownName(InsightResult.nullBreakdown)])
        #expect(funnel.breakdowns.first?.conversion == 0.4)
    }

    @Test func funnelsOverTimeAndTimeToConvertDrawAsCharts() {
        let trends = InsightResult.parse(json(#"{"results":[{"count":3,"data":[40,52.5,61],"days":["2026-11-24","2026-11-25","2026-11-26"],"labels":["24-Nov","25-Nov","26-Nov"]}]}"#), kind: .funnel, at: now)
        guard case .chart(let rate) = trends.shape(for: tile(.funnel, display: "trends")) else {
            Issue.record("expected conversion over time")
            return
        }
        #expect(rate.style == .lines && rate.format.unit == .percent)
        #expect(rate.series.first?.values == [40, 52.5, 61])

        let bins = InsightResult.parse(json(#"{"results":{"bins":[[60,12],[3600,30],[86400,5]],"average_conversion_time":5000}}"#), kind: .funnel, at: now)
        guard case .chart(let time) = bins.shape(for: tile(.funnel, display: "time_to_convert")) else {
            Issue.record("expected time to convert")
            return
        }
        #expect(time.axis == .durations)
        #expect(time.labels == ["60", "3600", "86400"])
        #expect(time.series.first?.values == [12, 30, 5])
    }

    // MARK: Retention

    /// Three daily cohorts on the 26th: the newest has only its first day, and today's cells are still filling up.
    var retentionResult: String {
        #"""
        {"results":[
          {"date":"2026-11-24T00:00:00Z","label":"Day 0","breakdown_value":null,"values":[{"count":100,"label":"Day 0"},{"count":40,"label":"Day 1"},{"count":30,"label":"Day 2"}]},
          {"date":"2026-11-25T00:00:00Z","label":"Day 1","breakdown_value":null,"values":[{"count":50,"label":"Day 0"},{"count":20,"label":"Day 1"},{"count":0,"label":"Day 2"}]},
          {"date":"2026-11-26T00:00:00Z","label":"Day 2","breakdown_value":null,"values":[{"count":10,"label":"Day 0"},{"count":0,"label":"Day 1"},{"count":0,"label":"Day 2"}]}
        ]}
        """#
    }

    @Test func retentionLeavesPeriodsToComeEmptyAndTodayOutOfTheMean() {
        let result = InsightResult.parse(json(retentionResult), kind: .retention, at: now)
        guard case .retention(let retention) = result.shape(for: tile(.retention, query: #"{"retentionFilter":{"period":"Day"}}"#)) else {
            Issue.record("expected retention")
            return
        }
        #expect(retention.period == "Day")
        #expect(retention.rows.map(\.size) == [100, 50, 10])
        #expect(retention.rows.map(\.date) == [ISO8601.parse("2026-11-24T00:00:00Z"), ISO8601.parse("2026-11-25T00:00:00Z"), ISO8601.parse("2026-11-26T00:00:00Z")])
        #expect(retention.rows[0].rates == [1, 0.4, 0.3])
        #expect(retention.rows[1].rates == [1, 0.4, nil])
        #expect(retention.rows[2].rates == [1, nil, nil])
        // The 26th is under way: the first cohort's day 2 and the second's day 1 stay out.
        #expect(retention.mean == [1, 0.4, nil])

        // Read later, the range is over and every cell counts.
        let later = InsightResult.parse(json(retentionResult), kind: .retention, at: ISO8601.parse("2026-12-10T00:00:00Z")!)
        guard case .retention(let finished) = later.shape(for: tile(.retention)) else { return }
        #expect(finished.mean == [1, 60.0 / 150, 0.3])
        guard case .retention(let simple) = later.shape(for: tile(.retention, query: #"{"retentionFilter":{"meanRetentionCalculation":"simple"}}"#)) else { return }
        #expect(simple.mean[1] == 0.4)
    }

    @Test func retentionBrokenDownHasARowPerValue() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"date":"2026-11-01T00:00:00Z","breakdown_value":"ios","values":[{"count":10},{"count":5}]},
          {"date":"2026-11-02T00:00:00Z","breakdown_value":"ios","values":[{"count":30},{"count":0}]},
          {"date":"2026-11-01T00:00:00Z","breakdown_value":"web","values":[{"count":20},{"count":2}]},
          {"date":"2026-11-02T00:00:00Z","breakdown_value":"web","values":[{"count":40},{"count":0}]}
        ]}
        """#), kind: .retention, at: now)
        guard case .retention(let retention) = result.shape(for: tile(.retention)) else {
            Issue.record("expected retention")
            return
        }
        #expect(retention.rows.map(\.label) == ["ios", "web"])
        #expect(retention.rows.map(\.size) == [40, 60])
        #expect(retention.rows[0].rates == [1, 0.5])
        #expect(retention.rows[1].rates == [1, 0.1])
        #expect(retention.mean == [1, 7.0 / 30])
    }

    /// PostHog writes a cohort's start in the project's zone: the 1st in Shanghai is 16:00 on the 31st in UTC.
    @Test func cohortsGoByTheProjectsClock() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"date":"2026-11-25T00:00:00+08:00","values":[{"count":100},{"count":40}]},
          {"date":"2026-11-26T00:00:00+08:00","values":[{"count":50},{"count":0}]}
        ]}
        """#), kind: .retention, at: now)
        #expect(result.cohorts.map(\.date) == [InsightResult.day("2026-11-25"), InsightResult.day("2026-11-26")])
        #expect(result.cohorts.first?.utcOffset == TimeInterval(8 * 3_600))
        #expect(Format.period(result.cohorts[0].date!, interval: "day", long: false, locale: Locale(identifier: "en_US")) == "11/25")
        func mean(at time: String) -> [Double?] {
            let read = InsightResult.parse(json(#"""
            {"results":[
              {"date":"2026-11-25T00:00:00+08:00","values":[{"count":100},{"count":40}]},
              {"date":"2026-11-26T00:00:00+08:00","values":[{"count":50},{"count":0}]}
            ]}
            """#), kind: .retention, at: ISO8601.parse(time)!)
            guard case .retention(let retention) = read.shape(for: tile(.retention)) else { return [] }
            return retention.mean
        }
        // 20:00 on the 26th in Shanghai: the day is under way. 01:00 on the 27th there: it is over.
        #expect(mean(at: "2026-11-26T12:00:00Z") == [1, nil])
        #expect(mean(at: "2026-11-26T17:00:00Z") == [1, 0.4])
    }

    @Test func monthlyCohortsEndWithTheirCalendarMonth() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"date":"2026-10-01T00:00:00Z","values":[{"count":100},{"count":40}]},
          {"date":"2026-11-01T00:00:00Z","values":[{"count":50},{"count":0}]}
        ]}
        """#), kind: .retention, at: ISO8601.parse("2026-12-01T12:00:00Z")!)
        guard case .retention(let retention) = result.shape(for: tile(.retention, query: #"{"retentionFilter":{"period":"Month"}}"#)) else {
            Issue.record("expected retention")
            return
        }
        // November is over on December 1st, though it is not 31 days since it began.
        #expect(retention.mean == [1, 0.4])
    }

    // MARK: Lifecycle, stickiness, paths

    @Test func lifecycleSplitsPeopleByStatus() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"label":"opened - new","status":"new","data":[5,6],"days":["2026-11-17","2026-11-24"]},
          {"label":"opened - dormant","status":"dormant","data":[-3,-4],"days":["2026-11-17","2026-11-24"]},
          {"label":"opened - returning","status":"returning","data":[10,12],"days":["2026-11-17","2026-11-24"]},
          {"label":"opened - resurrecting","status":"resurrecting","data":[1,0],"days":["2026-11-17","2026-11-24"]}
        ]}
        """#), kind: .lifecycle, at: now)
        #expect(result.shape(for: tile(.lifecycle, query: #"{"interval":"week"}"#)) == .lifecycle(.init(
            interval: "week", labels: ["2026-11-17", "2026-11-24"], new: [5, 6], returning: [10, 12], resurrecting: [1, 0], dormant: [-3, -4]
        )))
    }

    @Test func stickinessCountsPeopleByDaysActive() {
        let result = InsightResult.parse(json(#"{"results":[{"label":"opened","data":[50,20,5],"days":[1,2,3],"labels":["1 day","2 days","3 days"],"count":75}]}"#), kind: .stickiness, at: now)
        guard case .chart(let chart) = result.shape(for: tile(.stickiness, query: #"{"interval":"day"}"#)) else {
            Issue.record("expected a chart")
            return
        }
        #expect(chart.axis == .counts(interval: "day"))
        #expect(chart.labels == ["1", "2", "3"])
        #expect(chart.series.first?.values == [50, 20, 5])
    }

    @Test func pathsAreFollowedFromTheirStartBusiestFirst() {
        let result = InsightResult.parse(json(#"""
        {"results":[
          {"source":"1_open","target":"2_home","value":10,"average_conversion_time":3},
          {"source":"1_open","target":"2_search","value":4},
          {"source":"2_home","target":"3_item","value":6},
          {"source":"2_search","target":"3_item","value":3},
          {"source":"3_item","target":"4_share","value":2}
        ]}
        """#), kind: .paths, at: now)
        guard case .paths(let paths) = result.shape(for: tile(.paths)) else {
            Issue.record("expected paths")
            return
        }
        #expect(paths.map(\.steps) == [["open", "home", "item"], ["open", "home"], ["open", "search", "item"], ["open", "home", "item", "share"], ["open", "search"]])
        #expect(paths.map(\.count) == [4, 4, 3, 2, 1])
        // Everyone who started is on exactly one path.
        #expect(paths.reduce(0) { $0 + $1.count } == 14)
    }

    // MARK: HogQL

    @Test func hogQLChartsSplitSeriesByAColumn() {
        let result = InsightResult.parse(json(#"""
        {"columns":["day","plan","revenue"],"results":[
          ["2026-11-25","monthly",10.5],["2026-11-25","yearly",30],["2026-11-26","monthly",8],["2026-11-26",null,1]
        ]}
        """#), kind: .table, at: now)
        let settings = #"{"xAxis":{"column":"day"},"yAxis":[{"column":"revenue","settings":{"formatting":{"style":"currency"}}}],"seriesBreakdownColumn":"plan","stackBars100":true}"#
        guard case .chart(let chart) = result.shape(for: tile(.table, display: "ActionsStackedBar", settings: settings)) else {
            Issue.record("expected a chart")
            return
        }
        #expect(chart.style == .stackedBars && chart.axis == .dates(interval: "day") && chart.percentStack)
        #expect(chart.labels == ["2026-11-25", "2026-11-26"])
        #expect(chart.series == [
            .init(name: "monthly", values: [10.5, 8]), .init(name: "yearly", values: [30, 0]),
            .init(name: InsightResult.breakdownName(InsightResult.nullBreakdown), values: [0, 1])
        ])
        #expect(chart.format.unit == .money)

        // Rows shorter than the columns count as nothing rather than failing.
        let short = InsightResult.parse(json(#"{"columns":["day","plan","revenue"],"results":[["2026-11-25","monthly",10],["2026-11-25"],["2026-11-26","yearly"]]}"#), kind: .table, at: now)
        guard case .chart(let partial) = short.shape(for: tile(.table, display: "ActionsStackedBar", settings: settings)) else {
            Issue.record("expected a chart")
            return
        }
        #expect(partial.series.map(\.values) == [[10, 0], [0, 0], [0, 0]])
        let pie = InsightResult.parse(json(#"{"columns":["people","plan"],"results":[[3,"monthly"],[2,null],[1,null],[0]]}"#), kind: .table, at: now)
        guard case .split(let parts, _) = pie.shape(for: tile(.table, display: "ActionsPie")) else {
            Issue.record("expected parts")
            return
        }
        #expect(parts.map(\.value) == [3, 2, 1, 0])
        #expect(parts.map(\.name) == ["monthly", "–", "–", "–"], "names can repeat: the views tell parts by place")
    }

    @Test func hogQLBarsByCategoryReadAsRowsAndNumbersTakeTheirLabel() {
        let result = InsightResult.parse(json(#"{"columns":["screen","views"],"results":[["home",50],["search",80],["item",20]]}"#), kind: .table, at: now)
        #expect(result.shape(for: tile(.table, display: "ActionsBar", settings: #"{"xAxis":{"column":"screen"},"yAxis":[{"column":"views"}]}"#)) == .ranking([
            .init(name: "home", value: 50), .init(name: "search", value: 80), .init(name: "item", value: 20)
        ], .number), "in the order the query sorts them")
        let lines = result.shape(for: tile(.table, display: "ActionsLineGraph", settings: #"{"xAxis":{"column":"screen"},"yAxis":[{"column":"views"}]}"#))
        guard case .chart(let chart) = lines else {
            Issue.record("expected lines")
            return
        }
        #expect(chart.style == .lines && chart.axis == .categories)

        let total = InsightResult.parse(json(#"{"columns":["count()"],"results":[[1234]]}"#), kind: .table, at: now)
        let labelled = #"{"yAxis":[{"column":"count()","settings":{"display":{"label":"Signups"}}}]}"#
        #expect(total.shape(for: tile(.table, display: "BoldNumber", settings: labelled)) == .numbers([.init(name: "Signups", value: 1234)], .number))
    }

    /// A cohort table written in HogQL, newest first with percentages, draws as retention: oldest first, as shares,
    /// today's cells still filling up and out of the size-weighted mean.
    @Test func hogQLCohortTablesDrawAsRetention() {
        let result = InsightResult.parse(json(#"""
        {"columns":["cohort","cohort_users","D1","D2","D3"],"results":[
          ["2026-12-09",419,null,null,null],
          ["2026-12-08",508,11.6,null,null],
          ["2026-12-07",486,10.5,4.5,null],
          ["2026-12-06",530,12.6,6.4,3.2]
        ]}
        """#), kind: .table, at: now)
        guard case .retention(let retention) = result.shape(for: tile(.table)) else {
            Issue.record("expected retention")
            return
        }
        #expect(retention.period == "Day")
        #expect(retention.rows.map(\.date) == ["2026-12-06", "2026-12-07", "2026-12-08", "2026-12-09"].map(InsightResult.day))
        #expect(retention.rows.map(\.size) == [530, 486, 508, 419])
        #expect(retention.rows[0].rates.map { $0.map { ($0 * 1000).rounded() / 1000 } } == [1, 0.126, 0.064, 0.032])
        #expect(retention.rows[3].rates == [1, nil, nil, nil])
        // The 9th is under way: the 8th's first day, the 7th's second and the 6th's third are still filling up.
        #expect(retention.rows.map(\.partial) == [3, 2, 1, nil])
        let mean = retention.mean.map { $0.map { ($0 * 10000).rounded() / 10000 } }
        #expect(mean[0] == 1)
        let weighted: Double = (0.126 * 530 + 0.105 * 486) / 1016
        #expect(mean[1] == (weighted * 10000).rounded() / 10000)
        #expect(mean[2] == 0.064)
        #expect(mean[3] == nil)
    }

    @Test func hogQLRetentionReadsWeeksFractionsAndLeavesOtherTablesAlone() {
        let weeks = InsightResult.parse(json(#"""
        {"columns":["week_start","week_0","week_1","week_2"],"results":[
          ["2026-11-23",1,0.2,0.1],["2026-11-30",1,0.25,null]
        ]}
        """#), kind: .table, at: now)
        guard case .retention(let retention) = weeks.shape(for: tile(.table)) else {
            Issue.record("expected retention")
            return
        }
        #expect(retention.period == "Week")
        #expect(retention.rows.map(\.size) == [0, 0], "no size column")
        #expect(retention.rows[1].rates == [1, 0.25, nil])
        #expect(retention.rows.map(\.partial) == [nil, nil], "the newest has a week back, so none is known to be under way")
        #expect(retention.mean == [1, 0.225, 0.1], "a plain average without sizes")

        #expect(InsightResult.retentionColumn("D7")! == ("day", 7))
        #expect(InsightResult.retentionColumn("retention_w2")! == ("week", 2))
        #expect(InsightResult.retentionColumn("Month 3")! == ("month", 3))
        #expect(InsightResult.retentionColumn("cohort_users") == nil)
        #expect(InsightResult.retentionColumn("id2") == nil)

        // Gaps (D1, D7) and a chart the person chose keep their own drawing.
        let gaps = InsightResult.parse(json(#"{"columns":["cohort","d1","d7"],"results":[["2026-11-23",20,5]]}"#), kind: .table, at: now)
        if case .retention = gaps.shape(for: tile(.table)) { Issue.record("periods with gaps stay a table") }
        let noDates = InsightResult.parse(json(#"{"columns":["plan","d1","d2"],"results":[["monthly",20,5],["yearly",30,9]]}"#), kind: .table, at: now)
        if case .retention = noDates.shape(for: tile(.table)) { Issue.record("cohorts are dates") }
        let lines = InsightResult.parse(json(#"{"columns":["cohort","d1","d2"],"results":[["2026-11-23",20,5],["2026-11-24",18,4]]}"#), kind: .table, at: now)
        if case .retention = lines.shape(for: tile(.table, display: "ActionsLineGraph")) { Issue.record("a chart the person chose stays") }
    }

    @Test func dateLabelsKnowTheirPeriod() {
        #expect(InsightResult.dateInterval(["2026-11-25", "2026-11-26"]) == "day")
        #expect(InsightResult.dateInterval(["2026-11-17", "2026-11-24", "2026-12-01"]) == "week")
        #expect(InsightResult.dateInterval(["2026-10-01", "2026-11-01"]) == "month")
        #expect(InsightResult.dateInterval(["2026-11-26 13:00:00", "2026-11-26 14:00:00"]) == "hour")
        #expect(InsightResult.dateInterval(["home", "2026-11-26"]) == nil)
        #expect(InsightResult.day("2026-11-26T13:30:00Z") == ISO8601.parse("2026-11-26T13:30:00Z"))
    }
}
