import Foundation
import Testing
@testable import SnuffleKit

@Suite("Ask: result-bound evidence")
struct AskEvidenceTests {
    static func thread(_ steps: [AskThread.Step], context: String = "{}") -> AskThread {
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: context, history: [],
                               tools: [], locale: nil, timeZone: nil)
        thread.steps = steps
        return thread
    }

    @Test func similarBenchmarksAndTextAreNotRetention() throws {
        let thread = Self.thread([
            .init(callId: "a", name: "benchmarks", arguments: [:],
                  output: #"{"text":"Android 5.15%, iOS 5.2%","averagePercent":{"day30":5.2}}"#),
            .init(callId: "b", name: "retention", arguments: [:],
                  output: #"{"chart":"r2","averagePercent":{"day30":5.2,"day7":11.5},"averageOverPeople":{"day30":95209},"returnedPeople":{"day30":4924}}"#,
                  source: .posthog)
        ])
        let raw = #"{"answer":"D30 5.2%[1]","cards":[{"label":"D30","value":5.2,"format":"percent","source":"posthog","callId":"r2.averagePercent.day30"}]}"#
        var answer = try #require(AskAnswer.read(raw, pages: [:]))
        let card = try #require(answer.verified(in: thread).cards.first)
        #expect(card.callId == "b")
        #expect(card.field == "averagePercent.day30")
        for ref in ["a", "a.averagePercent.day30", "r2.averagePercent.day7", "r2.returnedPeople.day30", "missing"] {
            answer.cards[0].callId = ref
            #expect(answer.verified(in: thread).cards.isEmpty)
        }
        answer.cards[0].callId = nil
        #expect(answer.verified(in: thread).cards == [card])
        answer.cards[0].value = 5.15
        #expect(answer.verified(in: thread).cards.isEmpty)
    }

    @Test func completedActivityFiguresStayWithTheirOwnDayAndProject() throws {
        let context = #"{"projects":[{"dailyActive":{"complete":{"2026-10-31":47,"2026-11-01":85,"invalid":999}}},{"dailyActive":{"complete":{"2026-10-31":47,"2026-11-01":85}}}]}"#
        let thread = Self.thread([], context: context)
        let raw = #"""
        {"answer":"Active 85[1]","cards":[{"label":"Active","value":85,"format":"count","previous":47,"source":"context",
          "callId":"context.projects.0.dailyActive.complete.2026-11-01","previousCallId":"context.projects.0.dailyActive.complete.2026-10-31"}]}
        """#
        var answer = try #require(AskAnswer.read(raw, pages: [:]))
        let checked = try #require(answer.verified(in: thread).cards.first)
        #expect(checked.callId == nil && checked.previousCallId == nil)
        #expect(checked.period?.from == "2026-11-01" && checked.period?.to == "2026-11-01")
        #expect(checked.previousPeriod?.from == "2026-10-31")
        #expect(checked.field == "context.projects.0.dailyActive.complete.2026-11-01")
        #expect(checked.previousField == "context.projects.0.dailyActive.complete.2026-10-31")
        let restored = try JSONDecoder().decode(AskCard.self, from: JSONEncoder().encode(checked))
        #expect(AskEvidence(thread, cards: [restored]).check(restored, linked: false) == checked)

        for ref: String? in [nil, "context.projects.1.dailyActive.complete.2026-10-31", "context.projects.0.dailyActive.complete.2026-11-01"] {
            answer.cards[0].previousCallId = ref
            let single = try #require(answer.verified(in: thread).cards.first)
            #expect(single.previous == nil && single.previousField == nil && single.previousCallId == nil)
        }
        let invalid = AskCard(label: "Active", value: 999, source: "context", callId: "context.projects.0.dailyActive.complete.invalid")
        #expect(AskEvidence(thread, cards: [invalid]).check(invalid, linked: false) == nil)
    }

    @Test func aComputedNumberCannotBorrowEvidenceFromACachedDay() throws {
        let context = #"{"projects":[{"dailyActive":{"complete":{"2026-09-14":24,"2026-09-15":11}},"numbers":[{"value":11},{"value":90}]}]}"#
        var thread = Self.thread([], context: context)
        thread.attached = #"[{"value":32}]"#
        let raw = #"""
        {"answer":"Average 24[1], total 90[2].","cards":[
          {"label":"Average","value":24,"format":"number","source":"context","field":"context.projects.0.dailyActive.complete.2026-09-14","period":{"from":"2026-09-14","to":"2026-09-14"}},
          {"label":"Total","value":90,"format":"count","source":"context"}]}
        """#
        let answer = try #require(AskAnswer.read(raw, pages: [:]))
        let checked = answer.verified(in: thread)
        #expect(checked.answer == "Average 24, total 90[1].")
        #expect(checked.cards.map(\.value) == [90])

        let wrongDay = "context.projects.0.dailyActive.complete.2026-09-15"
        let cards: [AskCard] = [
            .init(label: "Collision", value: 11, source: "context"),
            .init(label: "Average", value: 24, source: "context", callId: wrongDay),
            .init(label: "Total", value: 90, source: "context", callId: wrongDay),
            .init(label: "Total", value: 90, source: "context", callId: "r1"),
            .init(label: "Attachment", value: 32, source: "context", callId: "attached.0.value"),
            .init(label: "Other", value: 11, source: "posthog", callId: wrongDay)
        ]
        #expect(AskAnswer(answer: "Figures", cards: cards).verified(in: thread).cards.isEmpty)
    }

    @Test func aSingleDailyFactUsesTheRequestedCellEvenWhenTheSummaryMatches() throws {
        let output = #"{"metric":"event","columns":["day","total","A"],"rows":[["2026-09-14",18,18]],"summary":{"averageWholeDay":18}}"#
        let thread = Self.thread([.init(callId: "daily", name: "metric_daily", arguments: [:], output: output, source: .posthog)])
        let raw = #"{"answer":"18[1] people.","cards":[{"label":"A","value":18,"format":"count","source":"posthog","callId":"r1.rows.0.2"}]}"#
        var answer = try #require(AskAnswer.read(raw, pages: [:]))
        let checked = answer.verified(in: thread)
        #expect(checked.cards.first?.field == "rows.0.2")
        #expect(checked.cards.first?.period?.from == "2026-09-14")
        #expect(AskText.cited(checked.answer) == [1] && !checked.needsNumberTiles)
        for ref in ["r1", "r1.rows.0.3", "r1.rows.0.0"] {
            answer.cards[0].callId = ref
            #expect(answer.verified(in: thread).cards.isEmpty)
        }
    }

    @Test func dailyZeroIsVerifiableButAPartialDayHasNoFullPeriod() throws {
        let output = #"{"metric":"event","partialDay":"2026-09-15","columns":["day","event"],"rows":[["2026-09-14",0],["2026-09-15",0]]}"#
        let thread = Self.thread([.init(callId: "daily", name: "metric_daily", arguments: [:], output: output, source: .posthog)])
        let raw = AskCard(label: "Count", value: 0, previous: 0, source: "posthog", callId: "r1.rows.1.1", previousCallId: "r1.rows.0.1")
        let card = try #require(AskEvidence(thread, cards: [raw]).check(raw, linked: false))
        #expect(card.period == nil && card.previousPeriod?.to == "2026-09-14")
    }

    @Test func eachComparedValueHasItsOwnCoordinatesAndScope() throws {
        let project = UUID()
        var thread = Self.thread([
            .init(callId: "first", name: "metric_window", arguments: [:],
                  output: #"{"metric":"revenue","currency":"USD","current":{"from":"2026-12-01","to":"2026-12-01"},"total":{"current":1364,"previous":2973.6}}"#,
                  source: .posthog, projectId: project),
            .init(callId: "second", name: "metric_window", arguments: [:],
                  output: #"{"metric":"revenue","currency":"USD","current":{"from":"2026-11-24","to":"2026-11-24"},"total":{"current":3593.6,"previous":3178.22}}"#,
                  source: .posthog, projectId: project)
        ])
        let raw = #"{"answer":"$1,364[1]","cards":[{"label":"Revenue","value":1364,"previous":3593.6,"previousLabel":"Last Tuesday","format":"money","source":"posthog","callId":"r1.total.current","previousCallId":"second.total.current"}]}"#
        var answer = try #require(AskAnswer.read(raw, pages: [:]))
        let card = try #require(answer.verified(in: thread).cards.first)
        #expect(card.callId == "first" && card.field == "total.current")
        #expect(card.previousCallId == "second" && card.previousField == "total.current")
        #expect(card.currency == "USD")
        #expect(card.period?.from == "2026-12-01" && card.previousPeriod?.to == "2026-11-24")
        answer.cards[0].previousCallId = "r1.total.previous"
        let stripped = try #require(answer.verified(in: thread).cards.first)
        #expect(stripped.previous == nil && stripped.previousCallId == nil && stripped.previousLabel == nil)
        answer.cards[0].previousCallId = nil
        #expect(answer.verified(in: thread).cards == [card])
        thread.steps[1].projectId = UUID()
        #expect(answer.verified(in: thread).cards.first?.previous == nil)
        thread.steps[1].projectId = project
        thread.steps[1].source = .stripe
        #expect(answer.verified(in: thread).cards.first?.previous == nil)
        thread.steps[1].source = .posthog
        thread.steps[1].output = #"{"metric":"revenue","currency":"EUR","total":{"current":3593.6}}"#
        #expect(answer.verified(in: thread).cards.first?.previous == nil)
        thread.steps[1].output = #"{"metric":"orders","currency":"USD","total":{"current":3593.6}}"#
        #expect(answer.verified(in: thread).cards.first?.previous == nil)
        answer.cards[0].currency = "EUR"
        #expect(answer.verified(in: thread).cards.isEmpty)
    }

    @Test func aNumberCannotSelectAnUnrelatedProjectOrAnUnrelatedGroup() throws {
        let output = #"{"columns":["platform","current","previous","changePercent"],"rows":[["web",58,94,-38.3],["ios",58,53,9.4]],"current":{"days":7},"note":"42"}"#
        var thread = Self.thread([
            .init(callId: "a", name: "metric_window", arguments: [:], output: output, source: .posthog, projectId: UUID()),
            .init(callId: "b", name: "metric_window", arguments: [:], output: output, source: .posthog, projectId: UUID())
        ])
        var answer = AskAnswer(answer: "Web 58[1]", cards: [.init(label: "Web", value: 58, previous: 53, source: "posthog")])
        #expect(answer.verified(in: thread).cards.isEmpty)
        answer.cards[0].callId = "a"
        #expect(answer.verified(in: thread).cards.isEmpty)
        answer.cards[0].callId = "r1.rows.0.1"
        let card = try #require(answer.verified(in: thread).cards.first)
        #expect(card.field == "rows.0.1" && card.previous == nil)
        answer.cards[0].previous = 94
        #expect(answer.verified(in: thread).cards.first?.previousField == "rows.0.2")
        answer.answer = "Web 59[1]"
        #expect(answer.verified(in: thread).answer == "Web 59")
        answer.answer = "Web"
        answer.cards[0].callId = "a"
        for invalid in [7.0, 42, 58.1] {
            answer.cards[0].value = invalid
            #expect(answer.verified(in: thread).cards.isEmpty)
        }
        answer.cards = [.init(label: "Drop", value: 38.3, format: "percent", source: "posthog", callId: "r1.rows.0.3")]
        #expect(answer.verified(in: thread).cards.isEmpty)
        answer.cards[0].value = -38.3
        #expect(answer.verified(in: thread).cards.count == 1)
        thread.steps[1].callId = "a"
        #expect(answer.verified(in: thread).cards.isEmpty)
    }

    @Test func multiStoreRatingsBelongToTheRowThatNamedTheStore() {
        let thread = Self.thread([
            .init(callId: "both", name: "reviews", arguments: [:],
                  output: #"{"ratings":[{"store":"app_store","rating":4.2},{"store":"google_play","rating":4.6}],"held":{"matching":7}}"#,
                  sources: [.appStore, .googlePlay])
        ])
        let answer = AskAnswer(answer: "Reviews", cards: [
            .init(label: "App Store", value: 4.2, format: "rating", source: "app_store"),
            .init(label: "Google Play", value: 4.2, format: "rating", source: "google_play"),
            .init(label: "All", value: 7, source: "app_store")
        ])
        #expect(answer.verified(in: thread).cards.map(\.field) == ["ratings.0.rating"])
    }

    @Test func cachedContextAndAttachmentsDoNotMatchArbitraryDigits() {
        let thread = Self.thread([], context: #"{"now":"2026-12-01","projects":[{"id":"1234","numbers":[{"metric":"users","value":640,"previous":593}]}]}"#)
        let answer = AskAnswer(answer: "Users", cards: [
            .init(label: "Users", value: 640, previous: 593, source: "context"),
            .init(label: "Year", value: 2026, source: "context"),
            .init(label: "Id", value: 1234, source: "context")
        ])
        let checked = answer.verified(in: thread)
        #expect(checked.cards.map(\.field) == ["context.projects.0.numbers.0.value"])
        #expect(checked.cards.first?.previousField == "context.projects.0.numbers.0.previous")
    }

    @Test func onlyTheSameNumberMayBeMadeTappable() {
        let card = AskCard(label: "Average", value: 3761.7, format: "number", source: "posthog")
        for text in ["3,762", "3.762", "3761,7", "3.76k", "3,761.7", "3.761,7"] {
            #expect(card.agrees(with: text))
        }
        for text in ["3,761", "-3,762", "3,762%", "$3,762"] { #expect(!card.agrees(with: text)) }
    }

    @Test func oldCardsAndStepsStillDecodeWithoutInventedProvenance() throws {
        let card = try JSONDecoder().decode(AskCard.self, from: Data(#"{"label":"Users","value":7,"format":"count","source":"posthog","callId":"a"}"#.utf8))
        #expect(card.field == nil && card.previousCallId == nil)
        let step = try JSONDecoder().decode(AskThread.Step.self, from: Data(#"{"callId":"a","name":"metric_window","output":"{}","arguments":{}}"#.utf8))
        #expect(step.source == nil && step.projectId == nil)
    }

    @Test func theChartCardAndResultUseTheProjectsCurrencyOrAnUnlabelledAmount() throws {
        let span = try AskToolsTests.span("2026-11-14", "2026-11-16")
        let days = span.dayList(in: TimeZone(identifier: "UTC")!)
        let readings = AskOutput.Daily(total: [days[0]: 11.8234, days[1]: 12, days[2]: 14])
        for code in [nil, "KWD"] as [String?] {
            var project = AskToolsTests.project(metrics: AskToolsTests.settings)
            project.posthog?.baseCurrency = code
            let output = AskOutput.daily(readings, measure: AskMeasure(.revenue), project: project,
                                         span: span, breakdown: .none, platform: nil, query: nil)
            let expected = code == nil ? 11.82 : 11.823
            let visual = try #require(output.visual)
            #expect(visual.points.first?.value == expected)
            #expect(visual.currency == code)
            let thread = Self.thread([.init(callId: "daily", name: "metric_daily", arguments: [:], output: output.json.text,
                                            visual: visual, source: .posthog, projectId: project.id)])
            let answer = AskAnswer(answer: "Revenue", cards: [.init(label: "Revenue", value: expected, format: "money",
                                                                     source: "posthog", callId: "r1.rows.0.1")])
            let card = try #require(answer.verified(in: thread).cards.first)
            #expect(card.currency == code && card.text(expected) == visual.text(expected))
            #expect(card.format == (code == nil ? "number" : "money"))
        }
    }

    @Test func onlyAnExplicitCallCanChooseBetweenProjects() {
        let a = UUID(), b = UUID()
        let thread = Self.thread([
            .init(callId: "a", name: "subscription_health", arguments: [:], output: #"{"active":23}"#, source: .revenueCat, projectId: a),
            .init(callId: "b", name: "subscription_health", arguments: [:], output: #"{"active":74}"#, source: .revenueCat, projectId: b)
        ])
        var answer = AskAnswer(answer: "Subscriptions", cards: [.init(label: "Active", value: 23, source: "revenuecat")])
        #expect(answer.verified(in: thread).cards.isEmpty)
        answer.cards[0].callId = "a.active"
        #expect(answer.verified(in: thread).cards.map(\.callId) == ["a"])
    }

    @Test func strictSchemasRequireNullableReferencesAndChatDescribesThem() throws {
        let card = try #require(AskPrompt.answerSchema["properties"]?["cards"]?["items"])
        #expect(Set(card["required"]?.items?.compactMap(\.text) ?? []) == Set(card["properties"]?.fields?.keys ?? [:].keys))
        for key in ["callId", "previousCallId"] {
            #expect(card["properties"]?[key]?["type"] == ["string", "null"])
            #expect(AskPrompt.answerShape.contains(key))
        }
    }

    @Test func minutesKeepOneDecimalAcrossDataChartCardAndFollowUp() throws {
        let project = AskToolsTests.project()
        let span = try AskToolsTests.span("2026-11-14", "2026-11-20")
        let output = AskOutput.engagement([
            .init(platform: "ios", personDays: 40, people: 11, sessions: 76, mean: 11.82, median: 4, p90: 18, short: 4),
            .init(platform: "android", personDays: 60, people: 16, sessions: 86, mean: 6.36, median: 3, p90: 11, short: 8)
        ], project: project, span: span, platform: nil, query: nil)
        let visual = try #require(output.visual)
        #expect(visual.unit == .minutes)
        #expect(visual.points.map(\.value) == [11.8, 6.4])
        let thread = Self.thread([.init(callId: "a", name: "engagement", arguments: [:], output: output.json.text,
                                        visual: visual, source: .posthog, projectId: project.id)])
        let answer = AskAnswer(answer: "11.8[1]", cards: [.init(label: "iOS", value: 11.8, format: "number", source: "posthog", callId: "r1.rows.0.6")])
        let card = try #require(answer.verified(in: thread).cards.first)
        #expect(card.unit == .minutes && card.text(11.8) == visual.text(11.8))
        #expect(visual.text(11.8).contains(Format.decimal(11.8, digits: 1)))
        let origin = UUID()
        let item = AskAttachment.answerChart(step: "a", title: "Minutes", visual: visual, query: nil, project: project.id, at: .now, originTurn: origin)
        let body = try #require(AskAttachment.context([item], projects: [project]))
        #expect(body.contains(#""unit":"minutes""#) && body.contains("11.8"))
        #expect(!body.lowercased().contains(origin.uuidString.lowercased()))
        var attached = Self.thread([])
        attached.attached = body
        let followUp = AskAnswer(answer: "11.8[1]", cards: [.init(label: "iOS", value: 11.8, format: "number", source: "context")])
        #expect(followUp.verified(in: attached).cards.first?.unit == .minutes)
    }

    @Test func attachedPercentBarsCannotBecomeCounts() throws {
        let project = AskToolsTests.project()
        let visual = AskVisual(kind: .bars, points: [.init(label: "A", value: 5.2), .init(label: "B", value: 0)], unit: .percent)
        let item = AskAttachment.answerChart(step: "b", title: "Share", visual: visual, query: nil, project: project.id, at: .now)
        var thread = Self.thread([])
        let body = try #require(AskAttachment.context([item], projects: [project]))
        thread.attached = body
        let share = AskCard(label: "A", value: 5.2, format: "percent", source: "context")
        let count = AskCard(label: "A", value: 5.2, format: "number", source: "context")
        #expect(AskAnswer(answer: "5.2%[1]", cards: [share]).verified(in: thread).cards.first?.format == "percent")
        #expect(AskAnswer(answer: "5.2[1]", cards: [count]).verified(in: thread).cards.isEmpty)
    }

    @Test func dayThirtyUsesOnlyEligiblePeopleAndDoesNotInventInterveningDays() throws {
        let span = try AskToolsTests.span("2026-10-12", "2026-11-22")
        let first = AskDay("2026-10-12")!, second = AskDay("2026-10-19")!
        var read = AskOutput.Retention(days: [
            first: [0: (120, 120), 1: (120, 65), 14: (120, 19), 30: (120, 10)],
            second: [0: (80, 80), 1: (80, 27), 14: (80, 8), 30: (20, 4)]
        ])
        func draw(_ read: AskOutput.Retention) -> AskOutcome {
            AskOutput.retention(read, .init(weeks: 6, byDay: true), project: AskToolsTests.project(), span: span,
                                clock: AskToolsTests.clock, mondays: true, query: nil)
        }
        let result = draw(read)
        let visual = try #require(result.visual)
        let retention = try #require(visual.retention)
        #expect(visual.retentionDays?.last == .init(day: 30, returned: 14, eligible: 140))
        #expect(retention.mean.count == 31 && retention.mean.last == 0.1)
        #expect(retention.mean[15..<30].allSatisfy { $0 == nil })
        #expect(retention.rows.map { $0.rates[30] } == [10.0 / 120, 0.2])
        #expect(AskAttachment.shown(visual).text.contains(#""day":30,"returned":14,"eligible":140,"percent":10"#))
        read.days[first]?[30] = nil
        read.days[second]?[30] = (0, 0)
        let younger = try #require(draw(read).visual)
        #expect(younger.retentionDays?.map(\.day) == [1, 14])
        #expect(younger.retention?.mean[30] == nil)
        let rounded = AskVisual.RetentionDay(day: 30, returned: 1, eligible: 16)
        #expect(rounded.text == Format.percent(0.063), "a 6.25% cell rounds the same as the tool's 6.3%")
    }

    @Test func aSingleCheckedNumberIsEnoughWhenItsSentenceAlreadyShowsTheComparison() {
        let thread = Self.thread([
            .init(callId: "a", name: "metric_window", arguments: [:], output: #"{"total":{"current":58,"previous":94}}"#, source: .posthog)
        ])
        var answer = AskAnswer(answer: "58[1]", cards: [.init(label: "Users", value: 58, source: "posthog")])
        #expect(!answer.verified(in: thread).needsNumberTiles)
        answer.cards[0].previous = 94
        #expect(answer.verified(in: thread).needsNumberTiles)
        answer.answer = "58[1] out of 194."
        #expect(answer.verified(in: thread).needsNumberTiles)
        answer.answer = "58[1], down from 94."
        #expect(!answer.verified(in: thread).needsNumberTiles)
        #expect(answer.needsNumberTiles, "old unverified snapshots keep their existing layout")
    }

    @Test func aPreviousValueMustBeReadableOutsideMarkersAndOtherNumbers() {
        let thread = Self.thread([
            .init(callId: "a", name: "metric_window", arguments: [:], output: #"{"total":{"current":58,"previous":1}}"#, source: .posthog)
        ])
        var answer = AskAnswer(answer: "58[1]", cards: [.init(label: "Users", value: 58, previous: 1, source: "posthog")])
            .verified(in: thread)
        #expect(answer.cards.first?.previous == 1)
        for text in ["58[1]", "58 [[chart1]]", "58, 1.2", "58, 1,000", "58, 1%", "D1: 58", "11/1: 58", "58 + $1"] {
            answer.answer = text
            #expect(answer.needsNumberTiles, "Keep the previous value for \(text)")
        }
        answer.answer = "58[1], up from 1."
        #expect(!answer.needsNumberTiles)
        answer.answer = String(repeating: "12 ", count: 33) + "1"
        #expect(answer.needsNumberTiles, "Fall back to the original comparison on a long list")
    }

    @Test func summariesNameTheirActualWindowsAndLeavePartialSumsUnqualified() throws {
        let body: JSONValue = [
            "metric": "revenue", "currency": "USD", "from": "2026-03-01", "to": "2026-03-13", "partialDay": "2026-03-13",
            "summary": ["wholeDays": ["from": "2026-03-01", "to": "2026-03-12", "days": 12],
                        "sum": 170, "medianWholeDay": 14, "last7WholeDaysAverage": 15]
        ]
        let read = Self.thread([.init(callId: "a", name: "metric_daily", arguments: [:],
                                      output: AskContext.encode(body), source: .posthog)])
        func card(_ field: String, _ value: Double) throws -> AskCard {
            let raw = AskCard(label: "Gross", value: value, format: "money", currency: "USD",
                              source: "posthog", callId: "a.summary.\(field)")
            return try #require(AskAnswer(answer: "Revenue", cards: [raw]).verified(in: read).cards.first)
        }
        let median = try card("medianWholeDay", 14)
        #expect(median.period?.from == "2026-03-01" && median.period?.to == "2026-03-12")
        #expect(try card("last7WholeDaysAverage", 15).period?.from == "2026-03-06")
        #expect(try card("sum", 170).period == nil)
    }

    @Test func restoreOnlyUnambiguousUnitBearingCitations() {
        var day = AskCard(label: "D1", value: 33.6, format: "percent", source: "posthog", callId: "one")
        day.field = "averagePercent.day1"
        var month = day
        month.field = "averagePercent.day30"
        month.value = 5.2
        #expect(AskText.locating([month, day], in: "D1 33.6%, D30 5.2%.\n[[chart1]]") == "D1 33.6%[2], D30 5.2%[1].\n[[chart1]]")
        #expect(AskText.locating([day], in: "33.6% back.[1]") == "33.6%[1] back.")
        #expect(AskText.locating([day], in: "33.6% back.[1]\n[[chart1]]") == "33.6%[1] back.\n[[chart1]]")
        for unsupported in ["33.6", "34%", "33.6% and 33.6%", "33.6%[1]", "-33.6%", "https://site.invalid/33.6%"] {
            #expect(AskText.locating([day], in: unsupported) == unsupported)
        }
        #expect(AskText.locating([day, day], in: "33.6%") == "33.6%")
        month.callId = "other"
        #expect(AskText.locating([day, month], in: "33.6% and 5.2%") == "33.6% and 5.2%")
        day.field = nil
        #expect(AskText.locating([day], in: "33.6%") == "33.6%")
        var money = AskCard(label: "Net", value: 1234.75, format: "money", currency: "USD", source: "stripe", callId: "one")
        money.field = "total.revenue"
        #expect(AskText.locating([money], in: "Net $1,234.75.") == "Net $1,234.75[1].")
        #expect(AskText.locating([money], in: "Net €1.234,75.") == "Net €1.234,75.")
    }

    @Test func aSplitSharingANumberWithTheTotalDoesNotAcquireTheTotalsSparkline() {
        let trend = AskVisual(kind: .trend, points: [12, 18, 11, 7].map { .init(label: "", value: $0) }, partialLast: true)
        var card = AskCard(label: "Users", value: 11, source: "posthog")
        card.field = "rows.2.2"
        #expect(trend.days(behind: card) == nil)
        card.field = "rows.2.1"
        #expect(trend.days(behind: card) == [12, 18, 11, 7])
        card.field = "summary.averageWholeDay"
        card.value = 13.7
        #expect(trend.days(behind: card) == [12, 18, 11])
    }

}
