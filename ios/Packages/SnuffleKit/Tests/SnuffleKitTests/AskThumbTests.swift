import Foundation
@testable import SnuffleKit
import Testing

struct AskThumbTests {
    @Test func aSingleNumberIsDrawnAsItsNumberAlone() {
        let thumb = AskThumb(.numbers([.init(name: "Sessions", value: 2431, previous: 2206)], .init()), zone: .gmt)
        #expect(thumb.value == "2,431")
        #expect(thumb.figure == nil)
    }

    @Test func daysKeepTheirLastPeriodsAndTheirStyle() {
        let labels = (1...20).map { String(format: "2026-11-%02d", $0) }
        let values = (1...20).map(Double.init)
        let line = InsightResult.Chart(style: .lines, axis: .dates(interval: "day"), labels: labels, series: [.init(name: "DAU", values: values)])
        #expect(AskThumb(.chart(line), zone: .gmt).figure == .line(Array(values.suffix(AskThumb.periods))))
        var bars = line
        bars.style = .groupedBars
        #expect(AskThumb(.chart(bars), zone: .gmt).figure == .bars(Array(values.suffix(AskThumb.periods))))
        var shares = bars
        shares.series = [.init(name: "iOS", values: [1, 3]), .init(name: "Web", values: [1, 1])]
        shares.percentStack = true
        #expect(AskThumb(.chart(shares), zone: .gmt).figure == .split([.init(name: "iOS", value: 3), .init(name: "Web", value: 1)]))
    }

    @Test func aFunnelARetentionAndATableShowTheirOwnShape() {
        let funnel = InsightResult.Funnel(steps: [.init(name: "Visit", count: 100), .init(name: "Sign up", count: 40), .init(name: "Buy", count: 23)])
        let drawn = AskThumb(.funnel(funnel), zone: .gmt)
        #expect(drawn.figure == .funnel([100, 40, 23]))
        #expect(drawn.value == Format.percent(0.23))

        let rows = (0..<6).map { _ in InsightResult.Retention.Row(size: 10, rates: [1, 0.4, 0.3, 0.2, 0.15, 0.1, 0.05]) }
        let retention = AskThumb(.retention(.init(period: "Week", rows: rows, mean: [1, 0.31])), zone: .gmt)
        #expect(retention.value == Format.percent(0.31))
        #expect(retention.figure == AskThumb.Figure.retention(Array(repeating: [1, 0.4, 0.3, 0.2, 0.15], count: AskThumb.cohorts)))

        #expect(AskThumb(.table(columns: ["event", "count"], rows: [["a", "1"], ["b", "2"]]), zone: .gmt).figure
            == .table(columns: 2, rows: [.init(label: "a", value: "1", numeric: true), .init(label: "b", value: "2", numeric: true)]))
        #expect(AskThumb(.table(columns: ["count"], rows: [["42"]]), zone: .gmt) == AskThumb(value: "42"))
    }

    @Test func multiSeriesLinesKeepTheirSeries() {
        let labels = (1...20).map { String(format: "2026-11-%02d", $0) }
        let a = (1...20).map(Double.init)
        let b = (1...20).map { Double($0) * 0.5 }
        let chart = InsightResult.Chart(
            style: .lines, axis: .dates(interval: "day"), labels: labels,
            series: [.init(name: "Prompts", values: a), .init(name: "Features", values: b)]
        )
        let thumb = AskThumb(.chart(chart), zone: .gmt)
        #expect(thumb.figure == .lines([
            .init(name: "Prompts", values: Array(a.suffix(AskThumb.periods))),
            .init(name: "Features", values: Array(b.suffix(AskThumb.periods)))
        ]))
    }

    @Test func tablePreviewsPickDistinctiveLabelsAndNumbers() {
        // Repeated category column yields to the specific page path beside it, paired with the first numeric column.
        let growth = AskThumb(.table(
            columns: ["content_section", "page_path", "uv_delta", "uv_now"],
            rows: [
                ["Compare", "/compare/notebooklm", "+412", "1,203"],
                ["Features", "/ai-video", "+318", "940"],
                ["Features", "/ai-image", "+205", "812"],
                ["Prompts", "/video-prompts/cat", "+180", "700"]
            ]
        ), zone: .gmt)
        #expect(growth.value == nil)
        #expect(growth.figure == .table(columns: 4, rows: [
            .init(label: "/compare/notebooklm", value: "+412", numeric: true),
            .init(label: "/ai-video", value: "+318", numeric: true),
            .init(label: "/ai-image", value: "+205", numeric: true)
        ]))

        // All-text tables pair the first two columns without marking the trailing text numeric.
        let textOnly = AskThumb(.table(
            columns: ["section", "path"],
            rows: [["Compare", "/compare/notebooklm"], ["Features", "/ai-video"]]
        ), zone: .gmt)
        #expect(textOnly.figure == .table(columns: 2, rows: [
            .init(label: "Compare", value: "/compare/notebooklm", numeric: false),
            .init(label: "Features", value: "/ai-video", numeric: false)
        ]))

        // Single-column tables show just the label.
        let singleCol = AskThumb(.table(columns: ["page"], rows: [["/"], ["/pricing"]]), zone: .gmt)
        #expect(singleCol.figure == .table(columns: 1, rows: [
            .init(label: "/", value: nil, numeric: false),
            .init(label: "/pricing", value: nil, numeric: false)
        ]))

        // Numeric detection handles locale formatting and rejects versions/dates/paths.
        #expect(AskThumb.looksNumeric("10,151"))
        #expect(AskThumb.looksNumeric("1.234,56"))
        #expect(AskThumb.looksNumeric("1\u{202F}234,5"))
        #expect(AskThumb.looksNumeric("-18.5%"))
        #expect(AskThumb.looksNumeric("$1,200"))
        #expect(AskThumb.looksNumeric("12,50 €"))
        #expect(!AskThumb.looksNumeric("2.3.1"))
        #expect(!AskThumb.looksNumeric("2026-12-09"))
        #expect(!AskThumb.looksNumeric("/ai-video"))
        #expect(!AskThumb.looksNumeric("–"))
    }

    @Test func breakdownRetentionAndPathsStillCarryData() {
        let breakdownRows = [
            InsightResult.Retention.Row(label: "iOS", size: 50, rates: [1, 0.5, 0.3]),
            InsightResult.Retention.Row(label: "Web", size: 80, rates: [1, 0.4, 0.2])
        ]
        let retention = AskThumb(.retention(.init(period: "Week", rows: breakdownRows, mean: [1, 0.44])), zone: .gmt)
        #expect(retention.figure == .retention([[1, 0.5, 0.3], [1, 0.4, 0.2]]))

        let paths = AskThumb(.paths([.init(steps: ["Home", "Search", "Item"], count: 420)]), zone: .gmt)
        #expect(paths.value == Format.decimal(420, digits: 0))
        #expect(paths.note == "Home → Search → Item")
        #expect(paths.figure == .paths)
    }

    @Test func aPagesChartsAreDrawnFromWhatThePageShowed() throws {
        let rating = AskVisual(kind: .ratings, points: [], ratings: [.init(platform: .appStore, shown: ShownRating(rating: 4.8, count: 120, stars: [1, 2, 3, 10, 104]))])
        let stars = try #require(AskThumb(rating, zone: .gmt))
        #expect(stars.value == Format.rating(4.8))
        #expect(stars.figure == .stars([1, 2, 3, 10, 104]))

        let platforms = AskVisual(kind: .bars, points: [.init(label: "Web", value: 31), .init(label: "iOS", value: 52), .init(label: "Android", value: 17)])
        let ranked = try #require(AskThumb(platforms, zone: .gmt))
        #expect(ranked.value == "52" && ranked.note == "iOS")
        #expect(ranked.figure == .ranking([52, 31, 17]))

        #expect(AskThumb(AskVisual(kind: .insight, points: []), zone: .gmt) == nil)
    }
}
