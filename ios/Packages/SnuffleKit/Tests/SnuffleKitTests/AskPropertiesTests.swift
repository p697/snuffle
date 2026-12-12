import Foundation
import Testing
@testable import SnuffleKit

@Suite("Event properties")
struct AskPropertiesTests {
    /// Rows as `AskQueries.catalog` returns them: property, sends, distinct values, rare values, top values ([value,
    /// sends, people]), the sends read, and how many distinct values are numbers, true or false, lists or objects.
    static let rows: [[JSONValue]] = [
        ["$lib", 400, 2, 1, [["backend", 390, 120], ["rare", 10, 1]], 400, 0, 0, 0],
        ["deck", 400, 4, 0, [["Spanish", 160, 90], ["Kanji", 80, 40], ["Solo", 3, 1]], 400, 0, 0, 0],
        ["score", 400, 37, 11, [["80", 60, 40], ["90", 50, 30]], 400, 37, 0, 0],
        ["passed", 400, 2, 0, [["true", 350, 120], ["false", 50, 30]], 400, 0, 2, 0],
        ["user_ref", 400, 380, 370, [], 400, 12, 0, 0],
        ["answers", 400, 10, 0, [], 400, 0, 0, 10]
    ]
    static let catalog = EventCatalog.read(rows, event: "review_finished")

    static func filters(_ json: String) throws(ToolInvalid) -> [AskFilter] {
        try ToolArguments(AskToolsTests.arguments(json)).filters()
    }

    @Test func readsWhatAnEventCarries() throws {
        let catalog = Self.catalog
        #expect(catalog.sampled == 400 && catalog.properties.map(\.name) == ["deck", "score", "passed", "user_ref"], "lists and objects are left out")
        #expect(catalog.reportingSDKs == [.init(value: "backend", sends: 390)])
        #expect(catalog["$lib"] == nil)
        #expect(catalog["score"]?.kind == .number && catalog["passed"]?.kind == .boolean && catalog["deck"]?.kind == .text)
        #expect(catalog["deck"]?.top.map(\.value) == ["Spanish", "Kanji"], "a value one person sent is never listed")
        #expect(catalog["score"]?.top.first == EventProperty.Value(value: "80", sends: 60))
        #expect(catalog["deck"]?.splittable == true && catalog["passed"]?.splittable == true)
        #expect(catalog["user_ref"]?.splittable == false && catalog["score"]?.splittable == false, "ids and many numbers never split counts")
        #expect(EventProperty.kind(values: 3, numbers: 1, booleans: 2, nested: 0) == .text && EventProperty.kind(values: 0, numbers: 0, booleans: 0, nested: 0) == nil)
        #expect(EventCatalog.read([[1234]], event: "opened") == EventCatalog(event: "opened", sampled: 1234, properties: []), "no names: only the sends read")
    }

    @Test func checksConditionsAgainstTheEvent() throws {
        let catalog = Self.catalog
        let checked = try catalog.check(try Self.filters(#"{"where":[{"property":"score","op":">=","value":"60"},{"property":"passed","op":"=","value":"TRUE"},{"property":"deck","op":"!=","value":3}]}"#))
        #expect(checked.map(\.value) == [.number(60), .bool(true), .text("3")], "values held to the property's kind")
        #expect(throws: ToolInvalid.self) { try catalog.check(try Self.filters(#"{"where":[{"property":"level","op":"=","value":1}]}"#)) }
        do {
            _ = try catalog.property("level")
        } catch {
            #expect(error.detail.contains("deck, score, passed, user_ref"), "names what it carries")
        }
        do {
            _ = try catalog.property("$app_version")
        } catch {
            #expect(error.detail.contains("breakdowns of metric_daily"), "points PostHog's own properties to the breakdowns")
        }
        #expect(throws: ToolInvalid.self, "text compares for equality only") { try catalog.check([AskFilter(property: "deck", op: .greater, value: .text("a"))]) }
        #expect(throws: ToolInvalid.self) { try catalog.check([AskFilter(property: "passed", op: .less, value: .bool(true))]) }
        #expect(throws: ToolInvalid.self) { try catalog.check([AskFilter(property: "score", op: .equals, value: .text("high"))]) }
        #expect(throws: ToolInvalid.self) { try catalog.split("user_ref") }
        let empty = EventCatalog(event: "nothing", sampled: 0, properties: [])
        do {
            _ = try empty.property("x")
        } catch {
            #expect(error.detail.contains("not sent"))
        }
        #expect(throws: ToolInvalid.self, "at most three") {
            try Self.filters(#"{"where":[{"property":"a","value":1},{"property":"a","value":1},{"property":"a","value":1},{"property":"a","value":1}]}"#)
        }
        #expect(throws: ToolInvalid.self) { try Self.filters(#"{"where":[{"property":"a","value":null}]}"#) }
        #expect(try Self.filters(#"{"where":[{"property":"a","value":1}]}"#).first?.op == .equals, "= by default")
    }

    @Test func refusesPropertiesWhereTheyDoNotApply() {
        #expect(AskToolsTests.refusal("metric_window", #"{"metric":"active_users","where":[{"property":"a","op":"=","value":1}]}"#)?.contains("event-defined new_users") == true)
        #expect(AskToolsTests.refusal("metric_window", #"{"metric":"event","event":"e","breakdown":"property"}"#)?.contains("\"property\"") == true)
        #expect(AskToolsTests.refusal("metric_daily", #"{"metric":"event","event":"e","breakdown":"country","property":"deck"}"#) != nil)
        #expect(AskToolsTests.refusal("property_stats", #"{"event":"e"}"#)?.contains("\"property\" is required") == true)
        #expect(AskToolsTests.refusal("property_stats", #"{"event":"e","property":"a","by":"a"}"#) != nil)
        #expect(AskToolsTests.refusal("event_properties", "{}") != nil)
        #expect(AskToolsTests.refusal("funnel", #"{"steps":["a",{"event":"b","where":[{"property":"c","op":"=","value":"d"}]}]}"#) == nil)
        #expect(AskToolsTests.refusal("funnel", #"{"steps":["a",{"where":null}]}"#) != nil)
    }

    @Test func readsPropertyArgumentsLeniently() throws {
        // A property alone splits by it.
        let split = try AskToolsTests.read(MetricWindowTool(), #"{"metric":"event","event":"review_finished","property":"deck"}"#)
        #expect(split.breakdown == .property && split.measure.property == "deck")
        let funnel = try AskToolsTests.read(FunnelTool(), #"{"steps":["review_finished",{"event":"review_shared","where":[{"property":"card","op":"=","value":"score"}]}]}"#)
        #expect(funnel.steps == ["review_finished", AskStep(event: "review_shared", filters: [AskFilter(property: "card", op: .equals, value: .text("score"))])])
        #expect(funnel.steps[1].label == "review_shared (card = 'score')")
    }

    /// Names and values reach HogQL only as literals, so a quote ends nothing.
    @Test func writesNamesAndValuesAsLiterals() {
        let sneaky = AskFilter(property: "deck') OR 1=1 --", op: .equals, value: .text("x' OR '1'='1"))
        let condition = AskQueries.condition(sneaky)
        #expect(condition == #"toString(properties['deck\') OR 1=1 --']) = 'x\' OR \'1\'=\'1'"#)
        #expect(AskQueries.condition(AskFilter(property: "score", op: .greaterOrEqual, value: .number(59.5))) == "toFloat(properties['score']) >= 59.5")
        #expect(AskQueries.condition(AskFilter(property: "passed", op: .equals, value: .bool(false))) == "toString(properties['passed']) = 'false'")
        #expect(AskQueries.sends(of: "a'b", [sneaky]).hasPrefix(#"event = 'a\'b' AND "#))
    }

    @Test func boundsThePropertyQueries() throws {
        let catalog = AskQueries.catalog(event: "review_finished", names: ["deck", "it's"], clock: AskToolsTests.clock)
        #expect(catalog.contains("ORDER BY timestamp DESC LIMIT \(EventCatalog.sample)") && catalog.hasSuffix("LIMIT \(EventCatalog.limit + 1)"))
        #expect(catalog.contains("x.3 >= 2"), "values two people sent")
        #expect(catalog.contains(#"tuple('it\'s', toString(properties['it\'s']))"#) && !catalog.contains("JSONExtractKeys(properties)"),
                "each property read by name: PostHog refuses to compute on the whole properties column")
        let sdkOnly = AskQueries.catalog(event: "review_finished", names: [], clock: AskToolsTests.clock)
        #expect(sdkOnly.contains("tuple('$lib',") && sdkOnly.contains("ORDER BY timestamp DESC LIMIT \(EventCatalog.sample)"))
        let span = try AskSpan.resolve(AskRange(), defaultDays: 30, now: AskToolsTests.now, zone: TimeZone(identifier: "UTC")!)
        let score = try #require(Self.catalog["score"]), passed = try #require(Self.catalog["passed"]), deck = try #require(Self.catalog["deck"])
        let filters = [AskFilter(property: "deck", op: .equals, value: .text("Kanji"))]
        let spread = AskQueries.propertyStats(event: "review_finished", property: score, filters: filters, by: nil, span: span)
        #expect(spread.contains("GROUP BY ROLLUP(g)") && spread.contains("quantile(0.9)(v)") && spread.hasSuffix("LIMIT 40"))
        #expect(spread.contains("toString(properties['deck']) = 'Kanji'") && spread.contains("timestamp >= \(PostHogQueries.at(span.start))"))
        let byDeck = AskQueries.propertyStats(event: "review_finished", property: passed, filters: [], by: "deck", span: span)
        #expect(byDeck.contains("countIf(v = 'true')") && byDeck.hasSuffix("LIMIT \(AskQueries.windowTop + 2)"))
        #expect(!AskQueries.propertyStats(event: "e", property: deck, filters: [], by: nil, span: span).contains("OVER"))
        let funnel = AskQueries.funnel(steps: ["a", AskStep(event: "b", filters: filters)], span: span, windowDays: 7, mode: 1,
                                       clock: AskToolsTests.clock, settings: AskToolsTests.project().metrics)
        #expect(funnel.contains("event = 'b' AND toString(properties['deck']) = 'Kanji')") && funnel.contains("event IN ('a', 'b')"))
    }

    @Test func readsTheSpreadOfANumber() {
        // Rows of a number's buckets: the total comes empty or null, buckets in any order.
        let rows: [[JSONValue]] = [
            ["10", 162, 36, 11.8, 12, 14, 10, 14, 0, 5], [.null, 1152, 93, 5.906, 5, 13, 0, 35, 0, 5],
            ["0", 574, 72, 2.1, 2, 4, 0, 4, 0, 5], ["5", 340, 56, 6.7, 6.5, 9, 5, 9, 0, 5], ["35", 1, 1, 35, 35, 35, 35, 35, 0, 5]
        ]
        let read = PropertyStats.read(rows, buckets: true)
        #expect(read.total.sends == 1152 && read.width == 5 && read.rows.map(\.value) == ["0", "5", "10", "35"])
        #expect(PropertyStats.width(low: 0, high: 100, whole: true) == 10 && PropertyStats.width(low: 1, high: 15, whole: true) == 1)
        #expect(PropertyStats.width(low: 0, high: 2.4, whole: false) == 0.5 && PropertyStats.width(low: 3, high: 3, whole: false) == 1)
        let property = EventProperty(name: "answered", kind: .number, sends: 1152, distinctValues: 30, rare: 3, top: [])
        let span = try! AskSpan.resolve(AskRange(), defaultDays: 30, now: AskToolsTests.now, zone: TimeZone(identifier: "UTC")!)
        let outcome = AskOutput.propertyStats(read, event: "quit", property: property, filters: [], by: nil, project: AskToolsTests.project(), span: span, query: nil)
        let json = try! AskToolsTests.object(outcome.json.text)
        #expect((json["total"] as? [String: Any])?["median"] as? Int == 5)
        let distribution = json["distribution"] as? [String: Any]
        #expect(distribution?["bucketWidth"] as? Int == 5 && (distribution?["rows"] as? [[Any]])?.first?[2] as? Double == 49.8)
        // Bars in order, neighbours drawn together past eight.
        #expect(outcome.visual?.points.map(\.label) == ["0–4", "5–9", "10–14", "35–39"])
        let many = (0..<20).map { PropertyStats.Row(value: String($0 * 5), sends: 1, people: 1) }
        #expect(AskOutput.buckets(many, width: 5).map(\.label) == ["0–14", "15–29", "30–44", "45–59", "60–74", "75–89", "90–99"])
    }

    // MARK: Demo

    static let lumen = DemoWorld.projects[0]

    @Test func demoListsTheReviewsProperties() async throws {
        let result = await AskToolsTests.demo("event_properties", #"{"event":"review_finished"}"#, project: Self.lumen)
        let json = try AskToolsTests.object(result.output)
        let rows = try #require(json["rows"] as? [[Any]])
        #expect(Set(rows.compactMap { $0.first as? String }) == ["deck", "passed", "score", "cards"])
        let unknown = try AskToolsTests.object(await AskToolsTests.demo("property_stats", #"{"event":"review_finished","property":"grade"}"#, project: Self.lumen).output)
        #expect(unknown["error"] as? String == "invalid" && (unknown["detail"] as? String)?.contains("deck") == true)
    }

    /// The four kinds of question the properties are for, answered from the demo's flashcard reviews.
    @Test func demoAnswersQuizQuestions() async throws {
        // Which deck passes least.
        let passed = try AskToolsTests.object(await AskToolsTests.demo("property_stats", #"{"event":"review_finished","property":"passed","by":"deck"}"#, project: Self.lumen).output)
        let decks = try #require(passed["rows"] as? [[Any]])
        let lowest = decks.min { ($0[4] as? Double ?? 0) < ($1[4] as? Double ?? 0) }
        #expect(lowest?.first as? String == "Kanji N4" && lowest?[4] as? Double == 61)
        // The average score.
        let score = try AskToolsTests.object(await AskToolsTests.demo("property_stats", #"{"event":"review_finished","property":"score"}"#, project: Self.lumen).output)
        let total = try #require(score["total"] as? [String: Any])
        #expect((total["mean"] as? Double).map { $0 > 60 && $0 < 90 } == true && score["distribution"] != nil)
        // Where people stop.
        let quit = try AskToolsTests.object(await AskToolsTests.demo("property_stats", #"{"event":"review_quit","property":"answered"}"#, project: Self.lumen).output)
        #expect((quit["total"] as? [String: Any])?["median"] as? Int == 4)
        // Shared after finishing, and counts that keep only some sends or split by a property.
        let funnel = try AskToolsTests.object(await AskToolsTests.demo("funnel", #"{"steps":["review_finished",{"event":"review_shared","where":[{"property":"card","op":"=","value":"score"}]}],"by":"none"}"#, project: Self.lumen).output)
        let people = try #require((funnel["total"] as? [String: Any])?["people"] as? [Int])
        #expect(people[0] > 0 && people[1] > 0 && people[1] < people[0] / 10)
        let kanji = try AskToolsTests.object(await AskToolsTests.demo("metric_window", #"{"metric":"event","event":"review_finished","count":"times","where":[{"property":"deck","op":"=","value":"Kanji N4"}]}"#, project: Self.lumen).output)
        let all = try AskToolsTests.object(await AskToolsTests.demo("metric_window", #"{"metric":"event","event":"review_finished","count":"times","property":"deck"}"#, project: Self.lumen).output)
        let kanjiNow = try #require((kanji["total"] as? [String: Any])?["current"] as? Int)
        let row = try #require((all["rows"] as? [[Any]])?.first { $0.first as? String == "Kanji N4" })
        #expect(abs(Double(row[1] as? Int ?? 0) / Double(kanjiNow) - 1) < 0.01, "a condition and a split count the same sends, rounded apart")
        #expect(all["columns"] as? [String] == ["deck", "current", "previous", "changePercent"] && all["property"] as? String == "deck")
        #expect((kanji["definition"] as? String)?.contains("only sends where deck = 'Kanji N4'") == true)
    }
}
