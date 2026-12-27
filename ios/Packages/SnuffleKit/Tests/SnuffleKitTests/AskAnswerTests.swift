import Foundation
import Testing
@testable import SnuffleKit

@Suite("问问: answers, cards and suggestions")
struct AskAnswerTests {
    // MARK: Text

    @Test func aMarkerCitesTheNumberRightBeforeIt() {
        let runs = AskText.runs("Android 7 日新增 12[1]，上 7 天 41；收入 $1,234[2]。")
        #expect(runs.map(\.text) == ["Android 7 日新增 ", "12", "，上 7 天 41；收入 ", "$1,234", "。"])
        #expect(runs.map(\.card) == [nil, 1, nil, 2, nil])
    }

    @Test func anAnswerThatAsksOffersItsChoicesInPlaceOfFollowUps() throws {
        let asked = try #require(AskAnswer.read(#"{"answer":"看哪个项目？","followUps":["都看"],"choices":[{"label":"Lumen","detail":"网页和 iOS"},{"label":"Atlas","detail":" "},{"label":"Lumen","detail":null},{"label":"Ferry","detail":null},{"label":"Quill","detail":null},{"label":"Moss","detail":null}]}"#, pages: [:]))
        #expect(asked.choices.map(\.label) == ["Lumen", "Atlas", "Ferry", "Quill"], "each once, at most four")
        #expect(asked.choices.map(\.detail) == ["网页和 iOS", nil, nil, nil])
        #expect(asked.followUps.isEmpty)
        let single = try #require(AskAnswer.read(#"{"answer":"好的。","followUps":["接着看"],"choices":[{"label":"Lumen","detail":null}]}"#, pages: [:]))
        #expect(single.choices.isEmpty && single.followUps == ["接着看"], "one option is no choice")
        let saved = try JSONDecoder().decode(AskAnswer.self, from: Data(#"{"answer":"旧的","followUps":["再看看"]}"#.utf8))
        #expect(saved.choices.isEmpty && saved.followUps == ["再看看"])
    }

    @Test func theCitedCardsComeOnceInTheOrderTheTextFirstCitesThem() {
        #expect(AskText.cited("安卓 41 单[2]，iOS 52 单[1]。\n\n安卓又是 41[2]。") == [2, 1])
        #expect(AskText.cited("没有引用的数 12。").isEmpty)
    }

    @Test func aCardDrawsTheDaysBehindItOnlyWhenItStandsForThem() throws {
        let days = [10.0, 14, 12, 20, 6]
        let trend = try #require(AskVisual.trend(days.enumerated().map { AskVisual.Point(label: "2026-12-0\($0.offset + 1)", value: $0.element) }, money: false, partialLast: true))
        #expect(trend.days(behind: 62) == days, "the total")
        #expect(trend.days(behind: 14) == days, "the average whole day")
        #expect(trend.days(behind: 20) == days, "the latest whole day")
        #expect(trend.days(behind: 6) == days, "today so far")
        #expect(trend.days(behind: 14.4) == days, "rounded as a sentence rounds it")
        #expect(trend.days(behind: 41) == nil, "a number the days do not explain")
        let bars = try #require(AskVisual.bars([.init(label: "ios", value: 62), .init(label: "android", value: 3)], money: false))
        #expect(bars.days(behind: 62) == nil, "only a trend has days")
    }

    @Test func aMarkerAfterTheNumbersUnitCitesBoth() {
        let runs = AskText.runs("今天新增 21 人[1]，收入 9,572 美元[2]，共 3次[3]。")
        #expect(runs.map(\.text) == ["今天新增 ", "21 人", "，收入 ", "9,572 美元", "，共 ", "3次", "。"])
        #expect(runs.map(\.card) == [nil, 1, nil, 2, nil, 3, nil])
    }

    @Test func localizedPercentMarkersKeepTheSameTappableNumber() {
        let card = AskCard(label: "Day 30", value: 5.2, format: "percent", source: "posthog")
        for locale in ["de", "fr", "ar", "tr", "es", "zh-Hans", "pt-BR", "ru", "pl", "sv"] {
            let formatted = Format.percent(0.052, locale: Locale(identifier: locale))
            let cited = AskText.runs("Day 30 · \(formatted)[1]").filter { $0.card == 1 }
            #expect(cited.map(\.text) == [formatted])
            #expect(card.agrees(with: formatted))
        }
        #expect(AskText.runs("5 %[1]").first?.card == 1)
        #expect(AskText.runs("٣٫٤٪\u{061c}[1]").first?.card == 1)
        #expect(card.agrees(with: "٥٫٢٪"))
        #expect(!card.agrees(with: "٥٫٣٪"))
        #expect(AskText.runs("From 18 20[1]").last?.text == "20")
        #expect(AskText.runs("Day 30 %5[1]").last?.text == "%5")
        #expect(AskText.runs("5% 30[1]").last?.text == "30")
        #expect(AskText.runs("1\u{202f}200,30\u{a0}€[1]").first?.card == 1)
    }

    @Test func aMarkerAfterWordsOrAnotherMarkerCitesNothing() {
        #expect(AskText.runs("主要是 Android[1]。").map(\.card) == [nil, nil])
        #expect(AskText.runs("iOS 7 日新增[1]").map(\.card) == [nil])
        #expect(AskText.runs("105,424 total users[1]").map(\.card) == [nil])
        #expect(AskText.runs("12[1][2] 人").map(\.text) == ["12", " 人"])
        #expect(AskText.plain("12[1] 和 38%[2]") == "12 和 38%")
        // The space a model puts before a marker goes with it.
        #expect(AskText.runs("than the previous seven days [1]. Next").map(\.text) == ["than the previous seven days", ". Next"])
        #expect(AskText.runs("28,001 [1] people").map(\.card) == [1, nil])
        #expect(AskText.plain("is 42% [2] —that") == "is 42% —that")
        #expect(AskText.plain("line\n[1]") == "line")
        #expect(AskText.plain("涨了。\n[[chart1]]\n\n下一段 [[r2]]") == "涨了。\n\n下一段")
    }

    @Test func markersAreRenumberedAndDroppedOnesGo() {
        #expect(AskText.renumber("a 1[1] b 2[2] c 3[3]", [1: 1, 3: 2]) == "a 1[1] b 2 c 3[2]")
    }

    // MARK: Verifying

    @Test func onlyCardsWhoseNumbersAreWhereTheySayStay() {
        let answer = AskAnswer(
            answer: "新增 58[1]，上周 94[2]，评分 4.6[3]，行业平均 3%[4]。",
            cards: [
                AskCard(label: "7 日新增", value: 58, previous: 94, source: "posthog", callId: "call_a"),
                AskCard(label: "上 7 天", value: 95, source: "posthog", callId: "call_a"),
                AskCard(label: "评分", value: 4.6, format: "rating", source: "context"),
                AskCard(label: "行业平均", value: 3, format: "percent", source: "web")
            ],
            links: []
        )
        let thread = AskEvidenceTests.thread([.init(callId: "call_a", name: "metric_window", arguments: [:],
                                                   output: #"{"total":{"current":58,"previous":94}}"#, source: .posthog)],
                                             context: #"{"stores":[{"rating":4.6}]}"#)
        let verified = answer.verified(in: thread)
        #expect(verified.cards.map(\.label) == ["7 日新增", "评分"])
        #expect(verified.answer == "新增 58[1]，上周 94，评分 4.6[2]，行业平均 3%。")

        var withLinks = answer
        withLinks.links = [AskLink(title: "#482 End the sale", url: "https://github.com/lumen/app/pull/482")]
        #expect(withLinks.verified().cards.isEmpty, "a pull request is not the page a web number came from")
        withLinks.links.append(AskLink(title: "Benchmarks", url: "https://example.com"))
        #expect(withLinks.verified().cards.map(\.source) == ["web"])
    }

    @Test func aMissingReferenceCanUseOneExactMatchButABadReferenceIsNeverRebound() {
        let thread = AskEvidenceTests.thread([
            .init(callId: "call_a", name: "metric_window", arguments: [:], output: #"{"total":{"current":58,"previous":94}}"#, source: .posthog),
            .init(callId: "call_b", name: "metric_window", arguments: [:],
                  output: #"{"columns":["platform","current","previous"],"rows":[["android",12,41],["ios",46,53],["web",58,60]]}"#,
                  source: .posthog)
        ])
        let answer = AskAnswer(
            answer: "Android 12[1]，Web 58[2]，没有的 7[3]。",
            cards: [
                AskCard(label: "Android", value: 12, previous: 41, source: "posthog"),
                AskCard(label: "Web", value: 58, previous: 60, source: "posthog", callId: "call_x"),
                AskCard(label: "没有的", value: 7, source: "posthog")
            ],
            links: []
        )
        let verified = answer.verified(in: thread)
        #expect(verified.cards.map(\.callId) == ["call_b"])
        #expect(verified.cards.first?.previousField == "rows.0.2")
        #expect(verified.answer == "Android 12[1]，Web 58，没有的 7。")
    }

    @Test func chartsPointOnlyAtResultsTheAppCanDraw() throws {
        let answer = try #require(AskAnswer.read(#"{"answer":"涨了。","cards":[],"charts":["call_a"," call_a","call_b","call_c","call_d","call_e"],"followUps":[],"links":[]}"#, pages: [:]))
        #expect(answer.charts == ["call_a", "call_b", "call_c", "call_d"], "four at most, once each")
        #expect(answer.verified(charts: ["call_b": "call_b", "call_c": "call_c"]).charts == ["call_b", "call_c"])
    }

    @Test func figuresStayWhereTheTextPlacesThem() throws {
        let raw = #"{"answer":"新增涨了。\n[[r1]]\n收入也涨了 [[ r2 ]]\n[[r9]]\n差评两条。\n[[r3.1]]\n[[r1]]","cards":[],"reviews":[{"review":"r3.2","reply":null},{"review":"r3.1","reply":"Thanks"}],"followUps":[],"links":[]}"#
        let answer = try #require(AskAnswer.read(raw, pages: [:]))
        let figures: [String: AskFigure] = ["r1": .chart("call_a"), "r2": .chart("call_b"), "r3.1": .review("app_store:1"), "r3.2": .review("app_store:2")]
        let verified = answer.verified(charts: ["r1": "call_a", "r2": "call_b"], reviews: ["r3.1": "app_store:1", "r3.2": "app_store:2"])
        #expect(verified.answer == "新增涨了。\n[[chart1]]\n收入也涨了 [[chart2]]\n\n差评两条。\n[[review1]]")
        #expect(verified.charts == ["call_a", "call_b"])
        #expect(verified.reviews == [AskReviewPick(review: "app_store:1", reply: "Thanks"), AskReviewPick(review: "app_store:2")], "placed first, its draft kept")
        #expect(verified.unplaced == [.review("app_store:2")], "listed only: shown after the text")
        #expect(verified.figure("chart2") == .chart("call_b"))
        #expect(verified.figure("chart3") == nil)
        #expect(verified.figure("review1") == .review("app_store:1"))
        // While it streams the app names the same figures, in the same places, from the run's results.
        let streamed = AskText.figures(in: answer.answer) { figures[$0] }
        #expect(streamed == [.chart("call_a"), .chart("call_b"), nil, .review("app_store:1"), nil])
        #expect(AskText.figures(in: verified.answer) { verified.figure($0) } == streamed.compactMap { $0 })
    }

    @Test func placedFiguresKeepTheirRoomOverListedOnes() {
        let answer = AskAnswer(answer: "a\n[[r1]]\nb\n[[r2]]\nc\n[[r3]]\nd\n[[r4]]\ne\n[[r5]]", charts: ["r6"])
        let names = Dictionary(uniqueKeysWithValues: (1...6).map { ("r\($0)", "call_\($0)") })
        let verified = answer.verified(charts: names)
        #expect(verified.charts == ["call_1", "call_2", "call_3", "call_4"])
        #expect(verified.answer == "a\n[[chart1]]\nb\n[[chart2]]\nc\n[[chart3]]\nd\n[[chart4]]\ne")
        #expect(verified.unplaced.isEmpty)
        #expect(AskText.figures(in: answer.answer) { names[$0].map(AskFigure.chart) }.last == .some(nil), "the fifth has no room while it streams either")
    }

    @Test func reviewsAreShownOnceWithAShortDraft() throws {
        let long = String(repeating: "谢谢反馈。", count: 100)
        let answer = try #require(AskAnswer.read(#"{"answer":"有两条。","cards":[],"charts":[],"reviews":[{"review":"r1.1","reply":"  "},{"review":"r1.1","reply":"again"},{"review":"r1.2","reply":"\#(long)"},{"review":"r1.3"},{"review":"r1.4"}],"followUps":[],"links":[]}"#, pages: [:]))
        #expect(answer.reviews.map(\.review) == ["r1.1", "r1.2", "r1.3"], "three at most, once each")
        #expect(answer.reviews[0].reply == nil, "a blank draft is none")
        #expect(answer.reviews[1].reply?.count == AskReviewPick.maxReply)
        let verified = answer.verified(reviews: ["r1.1": "app_store:1", "call_a.1": "app_store:1", "r1.3": "google_play:3"])
        #expect(verified.reviews == [AskReviewPick(review: "app_store:1"), AskReviewPick(review: "google_play:3")])
    }

    @Test func theMoodIsReadAndDefaultsToCalm() throws {
        #expect(AskAnswer.read(#"{"answer":"First sale!","mood":"cheer"}"#, pages: [:])?.mood == .cheer)
        #expect(AskAnswer.read(#"{"answer":"跌了。","mood":"sad"}"#, pages: [:])?.mood == .calm, "an unknown mood")
        #expect(AskAnswer.read("Users are up 12%.", pages: [:])?.mood == .calm)
        let saved = try JSONDecoder().decode(AskAnswer.self, from: Data(#"{"answer":"好"}"#.utf8))
        #expect(saved.mood == .calm, "answers kept before there were moods")
    }

    /// Claude now and then writes its `answer` call out as text instead of making it, in either of two shapes, as
    /// text or inside the answer it should have filled: what the person sees is the answer, never the markup.
    @Test(arguments: [
        "answer\n<invoke name=\"answer\">\n<parameter name=\"answer\">我想要微焦的。你呢？</parameter>\n<parameter name=\"cards\">[]</parameter>\n<parameter name=\"followUps\">[\"辣的\",\"咸香的\"]</parameter>\n<parameter name=\"mood\">glad</parameter>\n</invoke>\nal",
        "<answer>我想要微焦的。你呢？</answer>\n<parameter name=\"cards\">[]</parameter>\n<parameter name=\"followUps\">[\"辣的\",\"咸香的\"]</parameter>\n<parameter name=\"mood\">glad</parameter>"
    ])
    func anAnswerCallWrittenOutAsTextIsReadAsTheAnswer(_ written: String) throws {
        let inside = String(decoding: try JSONEncoder().encode(["answer": written]), as: UTF8.self)
        for message in [written, inside] {
            let answer = try #require(AskAnswer.read(message, pages: [:]))
            #expect(answer.answer == "我想要微焦的。你呢？")
            #expect(answer.followUps == ["辣的", "咸香的"])
            #expect(answer.mood == .glad)
        }
        #expect(AskAnswer.read("用 <b>粗体</b> 写。", pages: [:])?.answer == "用 <b>粗体</b> 写。", "other tags stay text")
    }

    @Test func anAnswerMissingPartsStillDecodes() throws {
        let answer = try JSONDecoder().decode(AskAnswer.self, from: Data(#"{"answer":"好","cards":[{"label":"x"}]}"#.utf8))
        #expect(answer.answer == "好")
        #expect(answer.cards.isEmpty)
        #expect(answer.followUps.isEmpty)
    }

    @Test func cardsShowTheirNumberAndChange() {
        let card = AskCard(label: "新增", value: 58, previous: 94, source: "posthog")
        #expect(card.text(58) == Format.number(58))
        #expect(abs((card.change ?? 0) + 0.383) < 0.001)
        #expect(AskCard(label: "留存", value: 21, format: "percent", previous: 25, source: "posthog").change == nil)
        #expect(AskCard(label: "x", value: 1, source: "revenuecat").platform == .revenueCat)
        #expect(AskCard(label: "x", value: 1, source: "web").platform == nil)
    }

    // MARK: Suggestions

    @Test func whyIsOfferedOnlyForBigMovesAgainstAComparableWindow() {
        #expect(AskSuggestions.isAnomaly(58, previous: 94))
        // 30% but only 3 people.
        #expect(!AskSuggestions.isAnomaly(7, previous: 10))
        // 10 people but only 10%.
        #expect(!AskSuggestions.isAnomaly(110, previous: 100))
        #expect(!AskSuggestions.isAnomaly(5, previous: 0))
        // A fall is caught at 20%, a rise at 30%.
        #expect(AskSuggestions.isAnomaly(80, previous: 100))
        #expect(!AskSuggestions.isAnomaly(125, previous: 100))
        #expect(AskSuggestions.isAnomaly(130, previous: 100))

        let project = Project(name: "Acme", tint: .ink)
        let snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now,
                                       values: [.newWeek: 58, .totalUsers: 900, .revenueWeek: 300],
                                       previous: [.newWeek: 94, .totalUsers: 400, .revenueWeek: 290])
        let why = AskSuggestions.why(among: [.totalUsers, .newWeek, .revenueWeek], in: snapshot) { $0.title }
        #expect(why.map { $0.metric } == [.newWeek])
        #expect(why.first?.suggestion.kind == .drop)
        #expect(why.first?.suggestion.projectId == project.id)
        #expect(why.first?.suggestion.highlight == Format.percent(36.0 / 94))
        // A total is set against today's start, not a window: never "why".
        #expect(AskSuggestions.why(among: [.totalUsers, .revenueWeek], in: snapshot) { $0.title }.isEmpty)
    }

    @Test func aSuggestionCarriesAShortTagAndWhetherItIsNotable() {
        let project = Project(name: "Acme", tint: .ink)
        let fall = AskSuggestions.why("7 日新增", value: 58, previous: 94)
        #expect(fall.label.hasPrefix("7 日新增"))
        #expect(fall.label.contains(fall.highlight ?? "-"))
        #expect(fall.label.count < fall.text.count)
        #expect(fall.notable)
        // Moved, but not far enough to say something happened.
        #expect(!AskSuggestions.why("活跃", value: 108, previous: 100).notable)
        var cache = RefreshCache()
        cache.snapshots[project.id] = ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now,
                                                      values: [.newWeek: 58], previous: [.newWeek: 94])
        for suggestion in AskSuggestions.make(projects: [project], cache: cache, now: .now) {
            #expect(!suggestion.label.isEmpty)
            if let highlight = suggestion.highlight { #expect(suggestion.label.contains(highlight)) }
        }
    }

    @Test func aCardAsksAboutItsFurthestFallAndItsFurthestRise() {
        let project = Project(name: "Acme", tint: .ink)
        let metrics: [Metric] = [.totalUsers, .activeToday, .activeWeek, .newWeek]
        func asked(_ snapshot: ProjectSnapshot) -> [Metric] {
            AskSuggestions.why(among: metrics, in: snapshot) { $0.title }.map { $0.metric }
        }
        // Today down 25% on yesterday by now, the week up 34% and its new people up 19%: the fall, then the rise.
        var snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now,
                                       values: [.activeToday: 109, .activeWeek: 774, .newWeek: 388],
                                       previous: [.activeToday: 146, .activeWeek: 579, .newWeek: 325])
        #expect(asked(snapshot) == [.activeToday, .activeWeek])
        // Two falls: only the further one.
        snapshot.previous[.newWeek] = 600
        #expect(asked(snapshot) == [.newWeek, .activeWeek])
        // Two rises and no fall far enough: only the further rise.
        snapshot.previous = [.activeToday: 120, .activeWeek: 579, .newWeek: 280]
        #expect(asked(snapshot) == [.newWeek])
        #expect(AskSuggestions.why(among: [], in: snapshot) { $0.title }.isEmpty)
    }

    @Test func suggestionsLeadWithTheBiggestDropAndRise() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var one = Project(name: "One", tint: .ink)
        one.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "One", timeZone: "UTC")
        var two = Project(name: "Two", tint: .coral)
        two.posthog = PostHogLink(connectionId: UUID(), projectId: 2, projectName: "Two", timeZone: "UTC")
        let cache = RefreshCache(
            snapshots: [
                one.id: ProjectSnapshot(projectId: one.id, fetchedAt: now, dayStart: now, values: [.newWeek: 50, .activeWeek: 300], previous: [.newWeek: 100, .activeWeek: 200]),
                two.id: ProjectSnapshot(projectId: two.id, fetchedAt: now, dayStart: now, values: [.newWeek: 40], previous: [.newWeek: 50])
            ],
            reviews: [two.id: [
                Review(storeId: "1", platform: .appStore, projectId: two.id, rating: 1, body: "bad", createdAt: now.addingTimeInterval(-3600)),
                Review(storeId: "2", platform: .appStore, projectId: two.id, rating: 5, body: "good", createdAt: now.addingTimeInterval(-3600)),
                Review(storeId: "3", platform: .appStore, projectId: two.id, rating: 2, body: "old", createdAt: now.addingTimeInterval(-10 * 86_400))
            ]]
        )
        let list = AskSuggestions.make(projects: [one, two], cache: cache, now: now)
        try #require(list.count == 4)
        #expect(list[0].kind == .drop && list[0].projectId == one.id)
        #expect(list[1].kind == .rise && list[1].projectId == one.id)
        #expect(list[2].kind == .reviews && list[2].highlight == Format.number(1))
        #expect(list[3].kind == .compare)
        // Asked about every project, a question names its project.
        #expect(list[0].question(in: [one, two], scoped: false).hasPrefix("One"))
        #expect(list[0].question(in: [one, two], scoped: true) == list[0].text)
    }

    @Test func aQuietProjectGetsGeneralQuestions() {
        var project = Project(name: "Quiet", tint: .ink)
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Quiet", timeZone: "UTC")
        let list = AskSuggestions.make(projects: [project], cache: RefreshCache(), now: .now, limit: 3)
        #expect(list.count == 2)
        #expect(list.allSatisfy { $0.kind == .general && $0.projectId == project.id })
    }

    // MARK: Context

    @Test func theContextCarriesWhatTheLastRefreshRead() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var project = Project(name: "Acme", tint: .ink)
        project.zoneOverride = .postHog
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Acme", timeZone: "Asia/Shanghai", baseCurrency: "CNY")
        project.appStore = AppStoreLink(connectionId: nil, appId: "1", appName: "Acme", bundleId: "a.b")
        let cache = RefreshCache(
            snapshots: [project.id: ProjectSnapshot(projectId: project.id, fetchedAt: now, dayStart: now, values: [.newWeek: 58, .online: 3], previous: [.newWeek: 94], dailyActive: [1, 2, 3], failures: [SourceFailure(connector: .appStore, message: "x", kind: .unauthorized)])],
            reviews: [project.id: [Review(storeId: "1", platform: .appStore, projectId: project.id, rating: 2, body: "meh", createdAt: now.addingTimeInterval(-60))]]
        )
        let json = AskContext.make(projects: [project], cache: cache, now: now)
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let described = try #require(value["projects"]?.items?.first)
        #expect(described["id"]?.string == AskContext.id(project))
        #expect(AskContext.id(project).count == 8)
        #expect(AskContext.project(AskContext.id(project).uppercased(), in: [project])?.id == project.id)
        #expect(described["timeZone"]?.string == "Asia/Shanghai")
        #expect(described["currency"]?.string == "CNY")
        #expect(described["notConnected"]?.items?.compactMap(\.string).sorted() == ["github", "googlePlay", "linear", "revenueCat", "stripe"])
        let numbers = described["numbers"]?.items ?? []
        // People online are not a number to reason about.
        #expect(numbers.count == 1)
        #expect(numbers.first?["value"]?.double == 58)
        #expect(numbers.first?["previous"]?.double == 94)
        #expect(described["dailyActive"]?["complete"] == ["2027-01-13": 1, "2027-01-14": 2])
        #expect(described["dailyActive"]?["partial"]?["value"] == 3)
        #expect(described["failing"]?.items?.first?["signIn"] == .bool(FailureKind.unauthorized.needsSignIn))
        let store = described["stores"]?.items?.first
        #expect(store?["lowReviewsLast7Days"]?.double == 1)
        // Sorted keys: the same refresh gives the same text, which the server can cache.
        #expect(json == AskContext.make(projects: [project], cache: cache, now: now))
    }

    @Test func activityContextKeepsTheIncompleteRefreshDayOutOfFullDays() throws {
        var project = Project(name: "Test", tint: .ink)
        project.zoneOverride = .postHog
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Test", timeZone: "America/New_York")
        let start = try #require(ISO8601DateFormatter().date(from: "2026-03-09T04:00:00Z"))
        let refreshed = start.addingTimeInterval(3_000)
        let now = start.addingTimeInterval(172_800)
        func context(_ series: [Int]) -> JSONValue {
            let snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: refreshed, dayStart: start, dailyActive: series,
                                           platforms: [.init(name: "ios", count: 2_001)])
            return AskContext.describe(project, cache: RefreshCache(snapshots: [project.id: snapshot]), now: now) { _, _ in "Test" }
        }
        let fields = context(Array(0...26))
        let whole = try #require(fields["dailyActive"]?["complete"])
        #expect(whole.fields?.count == 13)
        #expect(whole["2026-02-24"] == 13 && whole["2026-03-08"] == 25)
        #expect(whole["2026-02-28"] == 17 && whole["2026-03-01"] == 18)
        #expect(whole["2026-03-09"] == nil)
        #expect(fields["dailyActive"]?["partial"] == ["day": "2026-03-09", "value": 26])
        #expect(fields["lifetimeUsersByPlatform"]?["ios"] == 2_001)
        #expect(fields["activeLast14Days"] == nil && fields["totalUsersByPlatform"] == nil)
        #expect(context([1])["dailyActive"]?["complete"] == nil)
        #expect(context([])["dailyActive"] == nil)
    }

    @Test func datedActivityPreviewIsBoundedAcrossProjectsAndKeepsTheNewestDays() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-02T12:00:00Z"))
        let projects = (0..<60).map { Project(name: "Project \($0)", tint: .ink) }
        let snapshots = projects.map { ProjectSnapshot(projectId: $0.id, fetchedAt: now, dayStart: now, dailyActive: Array(1...14)) }
        let cache = RefreshCache(snapshots: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.projectId, $0) }))
        for count in [1, 4, 5, 52, 60] {
            let text = AskContext.make(projects: Array(projects.prefix(count)), cache: cache, now: now)
            let results = try #require(JSONValue.parse(text)?["projects"]?.items)
            #expect(results.count == count)
            let samples = min(13, 52 / count)
            for result in results {
                #expect(result["dailyActive"]?["partial"]?["value"] == 14)
                let days = result["dailyActive"]?["complete"]?.fields ?? [:]
                #expect(days.count == samples)
                #expect(days.values.compactMap(\.int).sorted() == Array((14 - samples)..<14))
            }
        }
    }

    @Test func aSurfacesNumberCarriesTheCardsNameAndItsSurfaceCanBeAskedAbout() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var project = Project(name: "Acme", tint: .ink)
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Acme", timeZone: "UTC")
        project.metrics.surfaces = [
            ProjectSurface(id: "ios", rule: .app(library: "posthog-ios", systems: ["iOS"])),
            ProjectSurface(id: "site", rule: .web(hosts: ["acme.com"], visitors: true), role: .alone)
        ]
        let week = Metric.surface("site", .week)
        let cache = RefreshCache(snapshots: [project.id: ProjectSnapshot(projectId: project.id, fetchedAt: now, dayStart: now, values: [week: 40], previous: [week: 60])])
        let name: (Metric, Project) -> String = { metric, _ in metric == week ? "官网活跃" : metric.title }

        let json = AskContext.make(projects: [project], cache: cache, now: now, name: name)
        let described = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))["projects"]?.items?.first)
        #expect(described["counting"]?["watchedAlone"]?.items?.compactMap(\.string) == ["site"])
        let number = described["numbers"]?.items?.first
        #expect(number?["label"]?.string == "官网活跃")
        #expect(number?["surface"]?.string == "site")
        #expect(AskSuggestions.make(projects: [project], cache: cache, now: now, name: name).first?.text.hasPrefix("官网活跃") == true)

        // Its people are counted nowhere else, so a question kept to it counts it.
        #expect(AskQueries.counting(project.metrics, platform: "site").surfaces?.counted.map(\.id) == ["ios", "site"])
        #expect(AskQueries.counting(project.metrics, platform: "ios") == project.metrics)
        #expect(AskQueries.counting(project.metrics, platform: nil) == project.metrics)
    }
}

private extension JSONValue {
    var items: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }
}
