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

    @Test func eachComparedValueHasItsOwnCoordinatesAndScope() throws {
        let project = UUID()
        var thread = Self.thread([
            .init(callId: "first", name: "metric_window", arguments: [:],
                  output: #"{"metric":"revenue","currency":"USD","total":{"current":1364,"previous":2973.6}}"#,
                  source: .posthog, projectId: project),
            .init(callId: "second", name: "metric_window", arguments: [:],
                  output: #"{"metric":"revenue","currency":"USD","total":{"current":3593.6,"previous":3178.22}}"#,
                  source: .posthog, projectId: project)
        ])
        let raw = #"{"answer":"$1,364[1]","cards":[{"label":"Revenue","value":1364,"previous":3593.6,"previousLabel":"Last Tuesday","format":"money","source":"posthog","callId":"r1.total.current","previousCallId":"second.total.current"}]}"#
        var answer = try #require(AskAnswer.read(raw, pages: [:]))
        let card = try #require(answer.verified(in: thread).cards.first)
        #expect(card.callId == "first" && card.field == "total.current")
        #expect(card.previousCallId == "second" && card.previousField == "total.current")
        #expect(card.currency == "USD")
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

}
