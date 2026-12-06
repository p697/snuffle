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

        #expect(AskThumb(.table(columns: ["event", "count"], rows: [["a", "1"], ["b", "2"]]), zone: .gmt).figure == .table(columns: 2))
        #expect(AskThumb(.table(columns: ["count"], rows: [["42"]]), zone: .gmt) == AskThumb(value: "42"))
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
