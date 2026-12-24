import Foundation
import Testing
@testable import SnuffleKit

extension AskAnswer {
    /// The first chart's form: most of these answers place one.
    var exploration: AskExploration? { explorations?.first }
}

@Suite("Ask: constrained native presentations")
struct AskProjectionTests {
    private static let project = UUID()
    private static let visual = AskVisual(kind: .trend, points: [
        .init(label: "2026-02-27", value: 27), .init(label: "2026-02-28", value: 25), .init(label: "2026-03-01", value: 20)
    ])
    private static let days: JSONValue = [
        "columns": ["day", "total", "classic", "next"],
        "rows": [["2026-02-27", 27, 24, 6], ["2026-02-28", 25, 19, 9], ["2026-03-01", 20, 7, 16]],
        "partialDay": "2026-03-01"
    ]
    private static let selection: JSONValue = [
        "ref": "r1", "view": "days", "columns": [2, 3], "labels": ["Classic", "Next"],
        "text": "Distinct opens per edition.", "question": .null
    ]
    private static let note: JSONValue = [
        "ref": "r1", "view": "note", "columns": [], "labels": [],
        "question": "Can I add the bars?", "text": "People who opened both appear twice."
    ]

    private func step(_ output: JSONValue, id: String = "daily", tool: String = "metric_daily", project: UUID = Self.project) throws -> AskThread.Step {
        let text = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
        return .init(callId: id, name: tool, arguments: [:], output: text, visual: Self.visual, source: .posthog, projectId: project)
    }

    private func answer(_ plans: [JSONValue], extra: AskThread.Step? = nil, place: Bool = true) throws -> AskAnswer {
        let raw: JSONValue = ["answer": .string(place ? "Here.\n[[r1]]" : "Only text."), "aboutCharts": .array(plans)]
        let data = try JSONEncoder().encode(raw)
        let read = try #require(AskAnswer.read(String(decoding: data, as: UTF8.self), pages: [:]))
        #expect(read.exploration == nil)
        var steps = [try step(Self.days)]
        if let extra { steps.append(extra) }
        return read.verified(in: AskEvidenceTests.thread(steps))
    }

    @Test func textPropertyDistributionsShowCompleteSendCountsWithRealDates() throws {
        let body: JSONValue = [
            "type": "text", "property": "outcome", "event": "storage_request",
            "from": "2026-06-06", "to": "2026-06-12", "total": ["sends": 25, "people": 18],
            "columns": ["outcome", "sends", "people", "percent"],
            "rows": [["stored_locally", 20, 16, 80], ["queue_expired", 5, 4, 20]]
        ]
        let plan: JSONValue = ["view": "split", "columns": [1], "labels": [], "rowNames": ["Stored", "Expired"]]
        func show(_ table: JSONValue, _ selection: JSONValue) -> AskExploration.Panel? {
            AskProjection.panel(selection, tool: "property_stats", body: table)
        }
        let presented = try #require(show(body, plan))
        #expect(presented.rows.map(\.label) == ["Stored", "Expired"])
        #expect(presented.rows.map(\.values) == [[20], [5]])
        let incompatible: [(String, JSONValue)] = [
            ("type", "boolean"), ("more", true), ("truncated", true),
            ("total", ["sends": 26]), ("columns", ["outcome", "people", "sends", "percent"])
        ]
        for (key, value) in incompatible {
            var changed = body
            changed.set(key, value)
            #expect(show(changed, plan) == nil)
        }
        let unsupported: [JSONValue] = [[0], [2], [3], [1, 2]]
        for column in unsupported {
            var other = plan
            other.set("columns", column)
            #expect(show(body, other) == nil)
        }
        let raw = #"""
        {"answer":"25[1] events, 5[2] expired.\n[[r1]]","cards":[
          {"source":"posthog","value":25,"format":"count","label":"Total","callId":"r1.total.sends"},
          {"source":"posthog","value":5,"format":"count","label":"Expired","callId":"r1.rows.1.1"}]}
        """#
        let answer = try #require(AskAnswer.read(raw, pages: [:]))
        let thread = AskEvidenceTests.thread([try step(body, tool: "property_stats")])
        let checked = answer.verified(in: thread)
        #expect(checked.exploration?.panel.rows.map(\.values) == [[20], [5]])
        #expect(checked.cards.count == 2)
        #expect(checked.cards.allSatisfy { $0.period?.from == "2026-06-06" && $0.period?.to == "2026-06-12" })
        #expect(AskAnswer(answer: "25 events.").verified(in: thread).exploration == nil)
        var partial = body
        partial.set("partialDay", "2026-06-12")
        let next = answer.verified(in: AskEvidenceTests.thread([try step(partial, tool: "property_stats")]))
        #expect(next.cards.count == 2 && next.cards.allSatisfy { $0.period == nil })
        #expect(next.exploration?.panel.partialLast == true)
    }

    @Test func captionsDescribeMeasuresWithoutIntroducingClaimsOrChangingGroups() throws {
        var selection = Self.selection
        selection.set("title", "People who sent a message")
        #expect(try answer([selection]).exploration?.panel.title == "People who sent a message")
        for bad: JSONValue in ["2 people", "https://site.invalid", "open_app", "Hi\nHello", "[[r3]]", .null] {
            selection.set("title", bad)
            let panel = try #require(answer([selection]).exploration?.panel)
            #expect(panel.title == nil && panel.rows.last?.values == [7, 16])
        }
        let body: JSONValue = ["columns": ["key", "count"], "rows": [["record_saved", 16], ["record_discarded", 7]]]
        var split: JSONValue = ["view": "split", "columns": [1], "labels": ["Saved", "Discarded"]]
        let rows = try #require(AskProjection.panel(split, tool: "sql", body: body)?.rows)
        #expect(rows.map(\.label) == ["Saved", "Discarded"] && rows.map(\.values) == [[16], [7]])
        split.set("labels", ["record_discarded", "record_saved"])
        #expect(AskProjection.panel(split, tool: "sql", body: body) == nil)
        let funnel: JSONValue = ["steps": ["Visit", "Activate"], "total": ["people": [30, 21]]]
        let inverted: JSONValue = ["view": "stages", "columns": [], "labels": ["Activate", "Visit"]]
        #expect(AskProjection.panel(inverted, tool: "funnel", body: funnel) == nil)
    }

    @Test func translateTechnicalRowsWhileKeepingAllNumbersAndPeriodsFromTheRead() throws {
        let body: JSONValue = [
            "columns": ["result", "current", "previous"], "breakdown": "property",
            "rows": [["stored_locally", 23, 24], ["write_failed", 5, 3]],
            "current": ["from": "2026-04-02", "to": "2026-04-02"],
            "previous": ["from": "2026-04-01", "to": "2026-04-01"]
        ]
        var change: JSONValue = ["view": "change", "columns": [], "labels": [], "rowNames": ["Saved", "Failed"]]
        let panel = try #require(AskProjection.panel(change, tool: "metric_window", body: body))
        #expect(panel.rows.map(\.label) == ["Saved", "Failed"] && panel.rows.map(\.values) == [[24, 23], [3, 5]])
        #expect(panel.labels.last == AskCard.Period(body["current"])?.label)
        change.set("rowNames", ["Saved 999", "Failed"])
        #expect(AskProjection.panel(change, tool: "metric_window", body: body)?.rows.first?.label == "stored_locally")
        let steps: JSONValue = [
            "steps": ["open_detail (platform = 'app:ios', edition starts_with 'long_condition')", "save_item"],
            "total": ["people": [93, 80]]
        ]
        var stages: JSONValue = ["view": "stages", "columns": [], "labels": [], "rowNames": ["Open details", "Save"]]
        #expect(AskProjection.panel(stages, tool: "funnel", body: steps)?.rows.map(\.label) == ["Open details", "Save"])
        stages.set("rowNames", [])
        #expect(AskProjection.panel(stages, tool: "funnel", body: steps)?.rows.map(\.label) == ["open detail", "save item"])
    }

    @Test func groupedDaysRemainSeparateThroughPersistence() throws {
        let answer = try answer([Self.selection, Self.note])
        let display = try #require(answer.exploration)
        #expect(answer.charts == ["daily"] && display.callId == "daily")
        #expect(display.panel.style == .days && display.panel.labels == ["Classic", "Next"])
        #expect(display.panel.rows.map(\.values) == [[24, 6], [19, 9], [7, 16]])
        #expect(display.panel.rows.last?.day == AskDay("2026-03-01")?.start(in: .gmt))
        #expect(display.panel.partialLast && display.detail?.question == "Can I add the bars?")
        #expect(display.panel.caption == "Distinct opens per edition.")
        let encoded = try JSONEncoder().encode(answer)
        #expect(JSONValue.parse(encoded)?["plan"] == nil)
        #expect(try JSONDecoder().decode(AskAnswer.self, from: encoded) == answer)
        #expect(try JSONDecoder().decode(AskAnswer.self, from: Data(#"{"answer":"Legacy"}"#.utf8)).exploration == nil)
    }

    @Test func aSecondLocalPanelMustBeAuthorizedAndRelevant() throws {
        let split: JSONValue = ["ref": "r2", "view": "split", "columns": [1], "labels": ["Calls"],
                                "question": "Which step failed?", "text": "Most failures happened before recording."]
        let rows: JSONValue = ["columns": ["step", "count"], "rows": [["Start", 12], ["Upload", 2]]]
        let trusted = try step(rows, id: "failures", tool: "sql")
        let result = try answer([Self.selection, split], extra: trusted)
        #expect(result.charts == ["daily"])
        #expect(result.exploration?.detail?.callId == "failures")
        #expect(result.exploration?.detail?.panel?.rows.map(\.values) == [[12], [2]])
        let foreign = try step(rows, id: "failures", tool: "sql", project: UUID())
        #expect(try answer([Self.selection, split], extra: foreign).exploration?.detail == nil)
        #expect(try answer([Self.selection, split]).exploration?.detail == nil)
        #expect(try answer([Self.selection], place: false).exploration == nil)
    }

    @Test func secondaryReadsRemainBoundToTheirRetainedTurn() throws {
        let historical = UUID()
        let steps = [try step(Self.days), try step(Self.days, id: "second"), try step(Self.days, id: "unused")]
        let prior = AskEvidenceTests.thread(steps)
        var next = AskEvidenceTests.thread([])
        next.history = [.init(question: "Daily", answer: "Done", turnId: historical)]
        next.earlier = prior.outputs
        next.origins = prior.reads.mapValues { origin in
            var kept = origin
            kept.turnId = historical
            return kept
        }
        var detail = Self.note
        detail.set("ref", "r2")
        detail.set("columns", [0, 1])
        detail.set("text", "There were {value} in all.")
        let complete: JSONValue = ["columns": ["day", "total"], "rows": [["2026-02-27", 27]]]
        next.earlier?["second"] = AskContext.encode(complete)
        let raw: JSONValue = ["answer": "Here.\n[[r1]]", "aboutCharts": .array([Self.selection, detail])]
        let input = try #require(AskAnswer.read(AskContext.encode(raw), pages: [:]))
        let checked = input.verified(in: next)
        #expect(checked.exploration?.detail?.callId == "second")
        #expect(Set(next.citedEarlier(by: checked).keys) == ["daily", "second"])
        next.earlier?.removeValue(forKey: "second")
        #expect(input.verified(in: next).exploration?.detail == nil)
        next.history = []
        #expect(input.verified(in: next).exploration == nil)
    }

    @Test func theLocalAnswerCanQuoteOneMeasuredCell() throws {
        var plan = Self.note
        plan.set("ref", "r2")
        plan.set("columns", [0, 0])
        plan.set("text", "I would wait. {value} people still rely on it.")
        let rows: JSONValue = ["columns": ["repeat_only"], "rows": [[39]]]
        let read = try step(rows, id: "repeat", tool: "sql")
        let result = try answer([Self.selection, plan], extra: read)
        #expect(result.exploration?.detail?.answer == "I would wait. \(Format.number(39)) people still rely on it.")
        #expect(result.exploration?.detail?.callId == "repeat")
        let other = try step(rows, id: "repeat", tool: "sql", project: UUID())
        #expect(try answer([Self.selection, plan], extra: other).exploration?.detail == nil)
        for (name, value): (String, JSONValue) in [
            ("columns", [1, 0]), ("columns", [0, 3]), ("columns", [0.3, 0]),
            ("text", "{value} or {value}."), ("text", "{value} of 87."), ("action", "delete")
        ] {
            var bad = plan
            bad.set(name, value)
            #expect(try answer([Self.selection, bad], extra: read).exploration?.detail == nil)
        }
        for (name, value): (String, JSONValue) in [
            ("columns", ["person_id"]), ("rows", [[.null]]), ("rows", [["99"]]), ("truncated", true), ("more", true)
        ] {
            var edited = rows
            edited.set(name, value)
            let bad = try step(edited, id: "edited", tool: "sql")
            #expect(try answer([Self.selection, plan], extra: bad).exploration?.detail == nil)
        }
    }

    @Test func trendsRequireComparableSeriesAndTheProjectCalendar() throws {
        let context: JSONValue = ["projects": [[
            "id": .string(String(Self.project.uuidString.lowercased().suffix(8))), "timeZone": "Asia/Tokyo"
        ]]]
        let contextString = AskContext.encode(context)
        let node: JSONValue = ["kind": "EventsNode", "event": "session", "math": "dau"]
        let query: JSONValue = ["kind": "TrendsQuery", "series": [node, node], "interval": "day"]
        let series: JSONValue = [["label": "Phone", "values": [7, 9, 12]], ["label": "Web", "values": [19, 22, 14]]]
        let result: JSONValue = ["computedAt": "2026-04-02T16:40:00Z", "labels": ["2026-04-01", "2026-04-02", "2026-04-03"], "series": series]
        func view(_ q: JSONValue, _ data: JSONValue) throws -> AskAnswer {
            let output: JSONValue = ["kind": "trends", "query": .string(AskContext.encode(q)), "result": data]
            let read = try step(output, tool: "chart")
            return AskAnswer(answer: "Look.\n[[r1]]").verified(in: AskEvidenceTests.thread([read], context: contextString))
        }
        let display = try #require(view(query, result).exploration)
        #expect(display.panel.partialLast)
        #expect(display.panel.labels == ["Phone", "Web"] && display.panel.rows.last?.values == [12, 14])
        for (key, value): (String, JSONValue) in [
            ("interval", "week"), ("series", [node, ["kind": "EventsNode", "event": "session", "math": "total"]]),
            ("trendsFilter", ["formula": "A+B"]), ("breakdownFilter", ["breakdown": "country"])
        ] {
            var invalid = query
            invalid.set(key, value)
            let rejected = try view(invalid, result)
            #expect(rejected.exploration == nil && rejected.charts == ["daily"])
        }
        for (key, value): (String, JSONValue) in [
            ("moreSeries", 5), ("computedAt", "2026-04-01T00:00:00Z"),
            ("series", [["label": "New", "values": [2, 3, 4]], ["label": "Prior", "values": [1, 1, 1], "previousPeriod": true]])
        ] {
            var invalid = result
            invalid.set(key, value)
            #expect(try view(query, invalid).exploration == nil)
        }
    }

    @Test func autoPairIgnoresOnlyUnclassifiedTailsOfExplicitGroups() throws {
        var body = Self.days
        body.set("columns", ["day", "total", "classic", "next", "(other)"])
        body.set("rows", .array((body["rows"]?.items ?? []).map { .array(($0.items ?? []) + [3]) }))
        let answer = AskAnswer(answer: "Compare.\n[[r1]]")
        #expect(try answer.verified(in: AskEvidenceTests.thread([step(body)])).exploration == nil)
        body.set("groups", [["label": "classic"], ["label": "next"]])
        let result = try answer.verified(in: AskEvidenceTests.thread([step(body)]))
        #expect(result.exploration?.panel.labels == ["classic", "next"])
        #expect(result.exploration?.panel.rows.last?.values == [7, 16])
        for picks: JSONValue in [[1], [1, 2], [8, 99]] {
            var plan = Self.selection
            plan.set("columns", picks)
            let raw: JSONValue = ["answer": "[[r1]]", "aboutCharts": .array([plan])]
            let read = try #require(AskAnswer.read(AskContext.encode(raw), pages: [:]))
            let trusted = try read.verified(in: AskEvidenceTests.thread([step(body)]))
            #expect(trusted.exploration?.panel.rows.last?.values == [7, 16])
        }
    }

    @Test func requestedPlatformsComeFromTheRowsEvenWhenTheModelSelectsTheTotal() throws {
        let result: JSONValue = [
            "breakdown": "platform", "columns": ["day", "total", "web", "ios", "android", "desktop"],
            "labels": ["web": "Web", "ios": "iOS", "android": "Android", "desktop": "Desktop"],
            "rows": [["2026-02-27", 37, 7, 10, 3, 20], ["2026-02-28", 26, 5, 9, 5, 13], ["2026-03-01", 32, 8, 10, 6, 12]]
        ]
        var thread = try AskEvidenceTests.thread([step(result)])
        thread.question = "Compare Android and iOS each day."
        let raw = #"{"answer":"[[r1]]","aboutCharts":[{"ref":"r1","view":"days","columns":[],"labels":[]}]}"#
        let answer = try #require(AskAnswer.read(raw, pages: [:]))
        let display = try #require(answer.verified(in: thread).exploration)
        #expect(display.panel.labels == ["Android", "iOS"])
        #expect(display.panel.rows.first?.values == [3, 10])
        thread.question = "The androids and a biosphere"
        #expect(AskAnswer(answer: "[[r1]]").verified(in: thread).exploration == nil)
        thread.question = "Web vs Desktop vs Android"
        #expect(AskAnswer(answer: "[[r1]]").verified(in: thread).exploration == nil)
    }

    @Test func aLabelTakesTheColumnItNamesWhenTheModelMiscounts() {
        let body: JSONValue = [
            "breakdown": "property", "columns": ["day", "total", "web", "mobile_android", "mobile_ios"],
            "rows": [["2026-02-27", 37, 20, 10, 7], ["2026-02-28", 26, 12, 9, 5], ["2026-03-01", 32, 14, 10, 8]]
        ]
        func show(_ columns: JSONValue, _ labels: JSONValue) -> AskExploration.Panel? {
            AskProjection.panel(["view": "days", "columns": columns, "labels": labels], tool: "metric_daily", body: body)
        }
        for columns: JSONValue in [[3, 2], [4, 3], [2, 3]] {
            #expect(show(columns, ["iOS", "Android"])?.rows.first?.values == [7, 10])
        }
        // A name the data does not have cannot be checked, so the column says what it is.
        #expect(show([2, 4], ["Browser", "iOS"])?.labels == ["web", "iOS"])
        #expect(show([4, 3], ["Phones", "iOS"]) == nil)
        #expect(show([1], ["New users"])?.labels == ["New users"])
    }

    @Test func invalidInstructionsKeepTheOriginalChart() throws {
        for (field, value): (String, JSONValue) in [
            ("view", "script"), ("action", "app_change"), ("values", [900]),
            ("labels", ["Next", "Classic"]), ("labels", ["fake://data", "Team"]), ("labels", ["A", "A"]), ("columns", [1, 2]),
            ("columns", [0, 1]), ("columns", [2, 2]), ("columns", [4, 9]), ("columns", [true, 3]),
            ("columns", [2.5, 3]), ("columns", [3, 4, 5])
        ] {
            var selection = Self.selection
            selection.set(field, value)
            let result = try answer([selection])
            #expect(result.exploration == nil && result.charts == ["daily"])
        }
        // A selection of nothing on the phone leaves the chart as the read itself calls for.
        var unknown = Self.selection
        unknown.set("ref", "r8")
        #expect(try answer([unknown]).exploration?.panel.labels == ["classic", "next"])
        for text in ["There were 900 today", "Visit https://example.org", "a\nb", "[[r4]]", String(repeating: "x", count: 300)] {
            var note = Self.note
            note.set("text", .string(text))
            #expect(try answer([Self.selection, note]).exploration?.detail == nil)
        }
    }

    @Test func gapsMissingValuesAndExcessRowsAreNotZero() throws {
        let selection: JSONValue = ["ref": "r1", "view": "days", "columns": [1], "labels": ["Visits"]]
        let good: [JSONValue] = [["2026-02-27", 0], ["2026-02-28", 8], ["2026-03-01", 2]]
        func projected(_ rows: [JSONValue]) -> AskExploration.Panel? {
            AskProjection.panel(selection, tool: "sql", body: ["columns": ["day", "visits"], "rows": .array(rows)])
        }
        #expect(projected(good)?.rows.first?.values == [0])
        for cell: JSONValue in [.null, .bool(true), "12", -4, 1e16] {
            #expect(projected([good[0], ["2026-02-28", cell], good[2]]) == nil)
        }
        #expect(projected([good[0], good[1], good[1]]) == nil)
        #expect(projected([good[0], good[1], ["2026-03-02", 4]]) == nil)
        #expect(projected(Array(repeating: good, count: 6).flatMap { $0 }) == nil)
        #expect(AskProjection.panel(Self.selection, tool: "code", body: Self.days) == nil)
    }

    @Test func aRevenueFigureUsesTheActualSplitAndCompleteCalendarDates() throws {
        var body: JSONValue = [
            "currency": "EUR", "chartGroup": "byPlan",
            "before": ["from": "2026-11-16", "to": "2026-11-22"],
            "range": ["from": "2026-11-23", "to": "2026-11-29"],
            "byCountry": [["part": "FR", "revenue": 12, "revenueBefore": 13], ["part": "CA", "revenue": 3, "revenueBefore": 2]],
            "byPlan": [["part": "Basic", "revenue": 10, "revenueBefore": 11], ["part": "Pro", "revenue": 5, "revenueBefore": 4]]
        ]
        let original = AskAnswer(answer: "Totals.\n[[r1]]")
        let mapped = try original.verified(in: AskEvidenceTests.thread([step(body, tool: "revenue_breakdown")]))
        let panel = try #require(mapped.exploration?.panel)
        #expect(panel.style == .change && panel.rows.map(\.label) == ["Basic", "Pro"])
        #expect(panel.labels.first == AskCard.Period(body["before"])?.label)
        #expect(panel.labels.last == AskCard.Period(body["range"])?.label)
        body.set("partialDay", "2026-11-29")
        let partial = try original.verified(in: AskEvidenceTests.thread([step(body, tool: "revenue_breakdown")]))
        #expect(partial.exploration == nil && partial.charts == ["daily"])
    }

    @Test func comparisonsAndFunnelUseDeclaredUnitsAndDirection() throws {
        let change: JSONValue = ["ref": "r1", "view": "change", "columns": [], "labels": ["Prior", "Now"]]
        let amounts: JSONValue = ["currency": "EUR", "byProduct": [
            ["part": "Basic", "revenue": 3.43, "revenueBefore": 3.42],
            ["part": "Plus", "revenue": 12, "revenueBefore": 14.25]
        ]]
        let result = try #require(AskProjection.panel(change, tool: "revenue_breakdown", body: amounts))
        #expect(result.rows.map(\.delta) == [0.01, -2.25])
        #expect(result.money && result.currency == "EUR")
        #expect(result.text(3.43) == Format.money(3.43, currency: "EUR"))
        let periods: JSONValue = ["columns": ["platform", "current", "previous", "changePercent"], "rows": [["web", 105, 100, 5], ["app", 4, 5, -20]]]
        let window = try #require(AskProjection.panel(change, tool: "metric_window", body: periods))
        #expect(window.rows.map(\.values) == [[100, 105], [5, 4]])
        for order in ["share", "events_per_person", "events"] {
            var ranked = periods
            ranked.set("orderBy", .string(order))
            #expect(AskProjection.panel(change, tool: "metric_window", body: ranked) == nil)
        }
        var flipped = change
        flipped.set("columns", [1, 2])
        #expect(AskProjection.panel(flipped, tool: "metric_window", body: periods) == nil)
        let stages: JSONValue = ["view": "stages", "columns": [], "labels": ["Open", "Start", "Finish"]]
        let body: JSONValue = ["steps": ["app_open", "start", "done"], "total": ["people": [100, 60, 0]]]
        #expect(AskProjection.panel(stages, tool: "funnel", body: body)?.rows.map(\.values) == [[100], [60], [0]])
        var broken = body
        broken.set("observationComplete", false)
        #expect(AskProjection.panel(stages, tool: "funnel", body: broken)?.partialLast == true)
        broken.set("total", ["people": [100, 60, 61]])
        #expect(AskProjection.panel(stages, tool: "funnel", body: broken) == nil)
    }
    @Test func onlyExplicitShortSummariesAreEligible() throws {
        for count in ["-1", "0", "1", "2", "3", "1.1", "true", "null"] {
            let raw = #"{"answer":"Summary.\n\nDetails.","summaryParagraphs":\#(count)}"#
            let parsed = try #require(AskAnswer.read(raw, pages: [:]))
            let wanted = count == "1" || count == "2" ? Int(count) : nil
            #expect(parsed.summaryParagraphs == wanted)
            let saved = try JSONEncoder().encode(parsed)
            #expect(try JSONDecoder().decode(AskAnswer.self, from: saved).summaryParagraphs == wanted)
        }
    }

    @Test func onlyLikeForLikeAdjacentPlatformChartsShareAnAxis() throws {
        func series(_ name: String, project: UUID = Self.project, timeZone: String = "UTC",
                    arguments: JSONValue = [:]) throws -> AskThread.Step {
            let body: JSONValue = [
                "project": .string(String(project.uuidString.lowercased().suffix(8))), "platform": .string(name),
                "metric": "active_users", "timeZone": .string(timeZone), "columns": ["day", "active_users"],
                "rows": [["2026-02-27", 7], ["2026-02-28", 3], ["2026-03-01", name == "ios" ? 15 : 24]]
            ]
            var read = try step(body, id: name, project: project)
            read.arguments = arguments
            return read
        }
        let first = try series("ios")
        let second = try series("android")
        let text = AskAnswer(answer: "The comparison.\n[[r1]]\n[[r2]]")
        let result = text.verified(in: AskEvidenceTests.thread([first, second]))
        let view = try #require(result.exploration)
        #expect(result.answer == "The comparison.\n[[chart1]]")
        #expect(result.charts == ["ios"] && view.companionCallId == "android")
        #expect(view.panel.labels == ["iOS", "Android"] && view.panel.rows.last?.values == [15, 24])
        for other in [try series("android", project: UUID()), try series("android", timeZone: "America/Chicago"),
                      try series("android", arguments: ["where": [["property": "tier", "value": "pro"]]])] {
            let separate = text.verified(in: AskEvidenceTests.thread([first, other]))
            #expect(separate.charts == ["ios", "android"] && separate.exploration == nil)
        }
        // Written about one at a time, or with only one of them placed, they are still one comparison.
        let narrative = AskAnswer(answer: "First\n[[r1]]\nThen\n[[r2]]").verified(in: AskEvidenceTests.thread([first, second]))
        #expect(narrative.answer == "First\n[[chart1]]\nThen" && narrative.explorations == [view])
        let one = AskAnswer(answer: "Second\n[[r2]]").verified(in: AskEvidenceTests.thread([first, second]))
        #expect(one.charts == ["ios"] && one.explorations == [view])
        #expect(AskEvidenceTests.thread([first, second]).citedEarlier(by: one).isEmpty)
        // A third platform makes it no pair.
        let three = AskAnswer(answer: "All\n[[r1]]\n[[r2]]\n[[r3]]").verified(in: AskEvidenceTests.thread([first, second, try series("web")]))
        #expect(three.charts == ["ios", "android", "web"] && three.explorations == nil)
    }

    private static func retention(_ platform: String, name: String, days: [AskVisual.RetentionDay]?, mean: [Double?] = [1, 0.4, 0.2],
                                  arguments extra: [String: JSONValue] = [:], project: UUID = Self.project) -> AskThread.Step {
        let day = InsightResult.day("2026-11-02")
        let row = InsightResult.Retention.Row(date: day, size: 100, rates: mean, partial: nil)
        var visual = AskVisual(kind: .retention, points: [], retention: .init(period: days == nil ? "Week" : "Day", rows: [row], mean: mean))
        visual.retentionDays = days
        visual.platform = name
        let body: JSONValue = ["project": .string(String(project.uuidString.lowercased().suffix(8)))]
        return .init(callId: platform, name: "retention", arguments: .object(["platform": .string(platform), "from": "2026-11-01"].merging(extra) { $1 }),
                     output: AskContext.encode(body), visual: visual, source: .posthog, projectId: project)
    }

    @Test func retentionOfTwoPlatformsIsOneChartOnTheDaysBothHaveReached() throws {
        let ios = Self.retention("app:ios", name: "iOS", days: [.init(day: 1, returned: 12, eligible: 100), .init(day: 7, returned: 3, eligible: 90)])
        let android = Self.retention("app:android", name: "Android", days: [
            .init(day: 1, returned: 11, eligible: 200), .init(day: 7, returned: 4, eligible: 200), .init(day: 30, returned: 1, eligible: 50)
        ])
        let raw = #"{"aboutCharts":[{"ref":"r2","view":"days","columns":[],"labels":[],"rowNames":[],"title":"Kept coming back","question":"","text":""}],"answer":"Close.\n[[r2]]"}"#
        let answer = try #require(AskAnswer.read(raw, pages: [:])).verified(in: AskEvidenceTests.thread([ios, android]))
        let view = try #require(answer.exploration)
        #expect(answer.charts == ["app:ios"] && view.companionCallId == "app:android")
        #expect(view.panel.style == .rates && view.panel.period == "Day" && view.panel.title == "Kept coming back")
        #expect(view.panel.labels == ["iOS", "Android"] && view.panel.rows.map(\.label) == ["1", "7"])
        #expect(view.panel.rows[1].values == [3.0 / 90, 0.02] && view.panel.rows[1].people?.map(\.eligible) == [90, 200])
        #expect(view.panel.text(3.0 / 90) == Format.percent(0.033))
        #expect(try JSONDecoder().decode(AskAnswer.self, from: JSONEncoder().encode(answer)) == answer)

        let weekly = [Self.retention("app:ios", name: "iOS", days: nil, mean: [1, 0.4, 0.2, nil]),
                      Self.retention("app:android", name: "Android", days: nil, mean: [1, 0.3, 0.1, 0.1])]
        let weeks = try #require(AskProjection.pairs(in: AskEvidenceTests.thread(weekly)).first?.panel)
        #expect(weeks.period == "Week" && weeks.rows.map(\.values) == [[0.4, 0.3], [0.2, 0.1]] && weeks.rows[0].people == nil)

        let where_: JSONValue = [["property": "tier", "value": "pro"]]
        for other in [
            Self.retention("app:android", name: "Android", days: android.visual?.retentionDays, arguments: ["from": "2026-10-01"]),
            Self.retention("app:android", name: "Android", days: android.visual?.retentionDays, arguments: ["start_where": where_]),
            Self.retention("app:android", name: "Android", days: android.visual?.retentionDays, project: UUID()),
            Self.retention("lib:ios", name: "iOS", days: android.visual?.retentionDays),
            Self.retention("app:android", name: "Android", days: nil)
        ] {
            #expect(AskProjection.pairs(in: AskEvidenceTests.thread([ios, other])).isEmpty)
        }
    }

    @Test func retentionOfTwoConditionValuesIsOneChartNamedAfterThem() throws {
        func read(_ id: String, _ value: JSONValue, op: String = "=", name: String? = nil, returns: String? = nil,
                  extra: [JSONValue] = []) -> AskThread.Step {
            var step = Self.retention(id, name: "", days: [.init(day: 1, returned: 12, eligible: 100), .init(day: 7, returned: 3, eligible: 90)])
            step.visual?.platform = name
            step.arguments = ["from": "2026-11-01", "start": "signed_up", "use_activity": true, "return_platform": returns.map(JSONValue.string) ?? .null,
                              "start_where": .array([["property": "client", "op": .string(op), "value": value]] + extra)]
            return step
        }
        func labels(_ steps: AskThread.Step...) throws -> [String]? {
            try AskProjection.pairs(in: AskEvidenceTests.thread(steps)).first?.panel.labels
        }
        let ios = read("a", "mobile_ios", name: "iOS", returns: "app:ios")
        #expect(try labels(ios, read("b", "mobile_android", name: "Android", returns: "app:android")) == ["iOS", "Android"])
        #expect(try labels(read("a", "web"), read("b", "mobile_", op: "starts_with")) == ["web", "mobile"])
        #expect(try labels(read("a", "mobile_ios"), read("b", "mobile_android")) == ["iOS", "Android"])
        #expect(try labels(read("a", "ios_beta"), read("b", "ios_store")) == ["ios_beta", "ios_store"])
        // The legend would hide a second difference, or name the wrong side.
        #expect(try labels(ios, read("b", "beta", name: "Android", returns: "app:android")) == nil)
        #expect(try labels(read("a", "web", returns: "app:ios"), read("b", "mobile", returns: "other")) == nil)
        #expect(try labels(read("a", "web", extra: [["property": "tier", "op": "=", "value": "pro"]]),
                           read("b", "mobile", extra: [["property": "tier", "op": "=", "value": "free"]])) == nil)
        #expect(try labels(read("a", "web"), read("b", "web", op: "!=")) == nil)
        #expect(try labels(read("a", "web"), read("b", "mobile"), read("c", "desktop")) == nil)
        #expect(try labels(read("a", 3), read("b", 4)) == nil)
    }

    @Test func eventsOfTwoPlatformsShareRowsOnlyWhenEveryCountIsKnown() throws {
        func events(_ platform: String, _ rows: [JSONValue], more: Bool = false) -> AskThread.Step {
            var body: JSONValue = ["project": .string(String(Self.project.uuidString.lowercased().suffix(8))),
                                   "columns": ["event", "people", "times"], "rows": .array(rows)]
            if more { body.set("more", true) }
            var visual = AskVisual(kind: .bars, points: [.init(label: "a", value: 2), .init(label: "b", value: 1)])
            visual.platform = platform
            return .init(callId: platform, name: "events", arguments: ["platform": .string(platform), "days": 30],
                         output: AskContext.encode(body), visual: visual, source: .posthog, projectId: Self.project)
        }
        let ios = events("iOS", [["chat_send", 50, 90], ["open_file", 20, 21]])
        let android = events("Android", [["open_file", 60, 80], ["chat_send", 30, 40], ["share", 5, 5]])
        let panel = try #require(AskProjection.pairs(in: AskEvidenceTests.thread([ios, android])).first?.panel)
        #expect(panel.style == .versus && panel.labels == ["iOS", "Android"])
        #expect(panel.rows.map(\.label) == ["open_file", "chat_send", "share"] && panel.rows.map(\.values) == [[20, 60], [50, 30], [0, 5]])
        // The model names the rows of the read it selected; the other read's stay as they are.
        let plan: JSONValue = ["ref": "r1", "view": "split", "columns": [1], "labels": [], "rowNames": ["Send a chat", "Open a file"], "title": "Used most"]
        let named = AskProjection.figures([plan], in: AskEvidenceTests.thread([ios, android]))
        #expect(named["Android"] == named["iOS"] && named["iOS"]?.panel.title == "Used most")
        #expect(named["iOS"]?.panel.rows.map(\.label) == ["Open a file", "Send a chat", "share"])
        #expect(named["iOS"]?.panel.rows.map(\.values) == panel.rows.map(\.values))
        // Cut at its limit, iOS cannot say nobody shared.
        let cut = events("iOS", [["chat_send", 50, 90], ["open_file", 20, 21]], more: true)
        #expect(AskProjection.pairs(in: AskEvidenceTests.thread([cut, android])).isEmpty)
    }

    /// The form a chart has while the answer streams is the one it keeps, for every way a selection can arrive.
    @Test func aChartShowsInItsFinalFormBeforeTheFirstWord() async throws {
        let plan = #"[{"ref":"r1","view":"days","columns":[2,3],"labels":["A \"x\"","B"],"rowNames":[],"title":"Opens","question":"[a], \"b\"]","text":""}]"#
        let answer = #""answer":"Here.\n[[r1]]","cards":[]"#
        let thread = AskEvidenceTests.thread([try step(Self.days)])
        for (message, title) in [("{\"aboutCharts\":\(plan),\(answer)}", "Opens"), ("{\"aboutCharts\":[],\(answer)}", nil), ("{\(answer)}", nil)] {
            for size in [1, 7, 500] {
                var text = AskAnswerText()
                var shown = "", figures: [String: AskExploration]?
                for start in stride(from: 0, to: message.count, by: size) {
                    let part = text.push(String(message.dropFirst(start).prefix(size)))
                    if !part.isEmpty, figures == nil { figures = AskProjection.figures(text.plans, in: thread) }
                    shown += part
                }
                #expect(shown == "Here.\n[[r1]]")
                let final = try #require(AskAnswer.read(message, pages: [:])).verified(in: thread)
                #expect(final.exploration == figures?["daily"] && final.exploration?.panel.title == title)
            }
        }
        // Written after the text, a selection comes too late to change what is on screen.
        let late = try #require(AskAnswer.read("{\(answer),\"aboutCharts\":\(plan)}", pages: [:]))
        let shown = AskProjection.figures([], in: thread)
        #expect(late.verified(in: thread, shown: shown).exploration == shown["daily"])
        #expect(try JSONDecoder().decode(AskAnswer.self, from: Data(#"{"answer":"Old","charts":["a"],"exploration":{"callId":"a","panel":{"style":"split","labels":["n"],"rows":[],"money":false,"partialLast":false}}}"#.utf8)).exploration(of: "a")?.panel.style == .split)
    }

}
