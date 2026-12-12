import Foundation
import Testing
@testable import SnuffleKit

/// In the live refresh suite, which runs one test at a time: the stub routes are shared.
extension LiveProviderTests {
    func ask(_ name: String, _ json: String = "{}", project: Project? = nil) async -> AskToolResult {
        await provider(store: store).ask(AskToolsTests.call(name, json), projects: [project ?? self.project], cache: RefreshCache())
    }

    static let query = "us.posthog.com/api/projects/42/query"

    @Test func asksPostHogOnceAndReadsTheRows() async throws {
        StubProtocol.reset([Self.query: (200, #"{"results":[[58,94]]}"#)])
        let ferry = project
        let window = await ask("metric_window", #"{"metric":"new_users"}"#, project: ferry)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_window"], "one query")
        let object = try AskToolsTests.object(window.output)
        #expect((object["total"] as? [String: Any])?["current"] as? Int == 58 && (object["total"] as? [String: Any])?["changePercent"] as? Double == -38.3)
        let local = AskToolsTests.local
        #expect(window.detail == local("\(Format.number(58))，上 \(7) 天 \(Format.number(94))"))
        #expect(window.title == local("\(local("\(7) 日\(local("新增"))"))，对比上 \(7) 天") && window.source == .posthog)
        #expect(window.query?.contains("event = 'user_signed_up'") == true && window.projectId == ferry.id)

        // A day per row, each day's total (empty value) and its platforms, the rest folded into one.
        StubProtocol.reset([Self.query: (200, #"{"results":[["2026-11-19","",50],["2026-11-19","ios",30],["2026-11-19","android",22],["2026-11-20","",8],["2026-11-20","ios",8]]}"#)])
        let daily = try AskToolsTests.object(await ask("metric_daily", #"{"metric":"active_users","breakdown":"platform","from":"2026-11-19"}"#).output)
        #expect(daily["columns"] as? [String] == ["day", "total", "ios", "android"])
        #expect((daily["rows"] as? [[Any]])?.map { $0.compactMap { $0 as? Int } } == [[50, 30, 22], [8, 8, 0]])
        #expect(daily["partialDay"] as? String == "2026-11-20")

        StubProtocol.reset([Self.query: (200, #"{"results":[["$pageview",120,800],["user_signed_up",17,17]]}"#)])
        let events = try AskToolsTests.object(await ask("events", #"{"days":1}"#).output)
        #expect((events["rows"] as? [[Any]])?.count == 2)
    }

    @Test func attributesBusinessEventsAcrossSendersUsingTheirOwnField() async throws {
        let names = #"{"results":[{"property":"origin_device"},{"property":"$lib"}]}"#
        let rows = #"{"results":[["$lib",60,2,0,[["server",50,49],["iphone-sdk",10,10]],60,0,0,0],["origin_device",60,2,0,[["phone",40,39],["browser",20,20]],60,0,0,0]]}"#
        StubProtocol.reset([
            Self.query + "#snuffle_ask_property_names": (200, names),
            Self.query + "#snuffle_ask_properties": (200, rows),
            Self.query + "#snuffle_ask_daily": (200, #"{"results":[["2026-11-19",39]]}"#)
        ])
        let event = "trial_confirmed"
        let catalog = try AskToolsTests.object(await ask("event_properties", #"{"event":"trial_confirmed"}"#).output)
        #expect((catalog["reportingSDKs"] as? [[Any]])?.count == 2)
        let result = await ask("metric_daily", #"{"metric":"event","event":"trial_confirmed","where":[{"property":"origin_device","op":"=","value":"phone"}],"from":"2026-11-19","to":"2026-11-19"}"#)
        let sql = try #require(result.query)
        #expect(sql.contains("uniqExact(person_id)") && sql.contains(event) && sql.contains("properties['origin_device']") && sql.contains("'phone'"))
        #expect(!sql.contains("$lib") && !sql.contains("$os"), "keep both sources of the attributed event")
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_property_names", "snuffle_ask_properties", "snuffle_ask_daily"])
    }

    @Test func filteredNewUsersKeepsTheConfiguredEventAndPeopleUnit() async throws {
        var project = self.project
        project.metrics.newUsers = .event("signup_confirmed")
        let names = #"{"results":[{"property":"entry_client"}]}"#
        // Forty phone sends by 39 people; repeated registration reports must count once per person.
        let catalog = #"{"results":[["entry_client",60,2,0,[["phone",40,39],["web",20,20]],60,0,0,0]]}"#
        StubProtocol.reset([
            Self.query + "#snuffle_ask_property_names": (200, names),
            Self.query + "#snuffle_ask_properties": (200, catalog),
            Self.query + "#snuffle_ask_daily": (200, #"{"results":[["2026-11-19",39]]}"#),
            Self.query + "#snuffle_ask_window": (200, #"{"results":[[39,20]]}"#)
        ])
        let args = #"{"metric":"new_users","where":[{"property":"entry_client","op":"=","value":"phone"}],"from":"2026-11-19","to":"2026-11-19"}"#
        for name in ["metric_daily", "metric_window"] {
            let result = await ask(name, args, project: project)
            let output = try AskToolsTests.object(result.output)
            let sql = try #require(result.query)
            #expect(output["metric"] as? String == "new_users" && output["count"] as? String == "people")
            #expect(sql.contains("uniqExact") && sql.contains("person_id") && sql.contains("signup_confirmed"))
            #expect(sql.contains("properties['entry_client']") && !sql.contains("$lib"))
        }
        project.metrics.newUsers = .firstSeen
        let refused = try AskToolsTests.object(await ask("metric_daily", args, project: project).output)
        #expect(refused["error"] as? String == "invalid")
    }

    /// An event's properties are read once, then every call on it checks its names against them without asking again.
    @Test func readsAnEventsPropertiesOnceAndChecksEveryCallAgainstThem() async throws {
        let names = #"{"results":[{"property":"$os","sample_count":2,"sample_values":["iOS"]},{"property":"deck","sample_count":4,"sample_values":["Kanji"]},{"property":"score","sample_count":37,"sample_values":["80"]},{"property":"passed","sample_count":2,"sample_values":["true"]}]}"#
        let catalog = #"{"results":[["deck",400,4,0,[["Kanji",80,40]],400,0,0,0],["score",400,37,11,[],400,37,0,0],["passed",400,2,0,[],400,0,2,0]]}"#
        let routes = [Self.query + "#snuffle_ask_property_names": (200, names), Self.query: (200, catalog)]
        StubProtocol.reset(routes)
        let listed = try AskToolsTests.object(await ask("event_properties", #"{"event":"live_review_finished"}"#).output)
        #expect((listed["rows"] as? [[Any]])?.count == 3)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_property_names", "snuffle_ask_properties"])
        let read = try #require(StubProtocol.seen.last.flatMap { $0.httpBodyStream.map(Data.init(reading:)) ?? $0.httpBody }.flatMap { String(data: $0, encoding: .utf8) })
        #expect(read.contains("deck") && !read.contains("$os"), "PostHog's own properties are not read")

        StubProtocol.reset([Self.query: (200, #"{"results":[["",400,120,0,0,0,0,0,330,0],["Kanji",80,40,0,0,0,0,0,50,0]]}"#)])
        let stats = await ask("property_stats", #"{"event":"live_review_finished","property":"passed","by":"deck"}"#)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_property_stats"], "the properties are not read again")
        let object = try AskToolsTests.object(stats.output)
        #expect((object["total"] as? [String: Any])?["truePercent"] as? Double == 82.5)
        #expect((object["rows"] as? [[Any]])?.first?[4] as? Double == 62.5)

        StubProtocol.reset([Self.query: (200, #"{"results":[[12,9]]}"#)])
        let refused = try AskToolsTests.object(await ask("metric_window", #"{"metric":"event","event":"live_review_finished","where":[{"property":"level","value":3}]}"#).output)
        #expect(refused["error"] as? String == "invalid" && StubProtocol.seen.isEmpty, "a name it does not carry is refused before any query")
        let window = await ask("metric_window", #"{"metric":"event","event":"live_review_finished","property":"deck","where":[{"property":"score","op":">=","value":"60"}]}"#)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_window"])
        #expect(window.query?.contains("toFloat(properties['score']) >= 60") == true && window.query?.contains("properties['deck']") == true)

        // An event the catalog has not read yet is read first, once.
        StubProtocol.reset(routes)
        _ = await ask("funnel", #"{"steps":["live_review_started",{"event":"live_review_shared","where":[{"property":"deck","value":"Kanji"}]}]}"#)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_property_names", "snuffle_ask_properties", "snuffle_ask_funnel"])
    }

    @Test func distinguishesGitHubThrottlingFromMissingPermission() async throws {
        let route = "api.github.com/search/code"
        let url = try #require(URL(string: "https://" + route))
        let client = provider(store: store).http
        StubProtocol.reset([route: (403, #"{"message":"API rate limit exceeded"}"#)])
        await #expect(throws: SourceError.rateLimited(.github)) { try await client.send(URLRequest(url: url), connector: .github) }
        let throttle = AskRun.failed(.github, SourceError.rateLimited(.github))
        #expect(throttle.failure?.kind == .rateLimited && throttle.json.text.contains("rate_limited"))
        StubProtocol.reset([route: (403, #"{"message":"Resource not accessible"}"#)])
        await #expect(throws: SourceError.forbidden(.github, "Resource not accessible")) { try await client.send(URLRequest(url: url), connector: .github) }
        let limited = Data(#"{"data":null,"errors":[{"type":"RATE_LIMITED","message":"Try again later"}]}"#.utf8)
        #expect(throws: SourceError.rateLimited(.github)) { try GitHubClient.data(from: limited) }
    }

    @Test func countsOverlappingEventAudiencesOnceInTheTotal() async throws {
        StubProtocol.reset([Self.query: (200, #"{"results":[["",3,1,5,2],["web",2,1,3,2],["android",2,0,2,0]]}"#)])
        let result = await ask("metric_window", #"{"metric":"event","event":"lesson_finished","count":"people","breakdown":"platform"}"#)
        let sql = try #require(result.query)
        #expect(sql.contains("uniqExactIf(person_id") && sql.contains("countIf(") && sql.contains("GROUP BY ROLLUP(b)"))
        let object = try AskToolsTests.object(result.output)
        let total = try #require(object["total"] as? [String: Any])
        #expect(total["current"] as? Int == 3 && total["currentEvents"] as? Int == 5)
        #expect(total["previous"] as? Int == 1 && total["previousEvents"] as? Int == 2)
        let rows = try #require(object["rows"] as? [[Any]])
        #expect(rows.compactMap { $0[1] as? Int } == [2, 2] && rows.compactMap { $0[4] as? Int } == [3, 2])
    }

    @Test func readsTheWeekStartForRetentionAndFunnels() async throws {
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/": (200, #"{"timezone":"UTC","week_start_day":1}"#),
            Self.query: (200, #"{"results":[["2026-11-09",40,null],["2026-11-09",0,40],["2026-11-09",1,12],["2026-11-16",0,9]]}"#)
        ])
        let retention = await ask("retention", #"{"weeks":4}"#)
        #expect(retention.query?.contains("toStartOfWeek(d0, 1)") == true, "Monday weeks")
        let object = try AskToolsTests.object(retention.output)
        #expect(object["currentWeek"] as? String == "2026-11-16")
        let rows = try #require(object["rows"] as? [[Any]])
        #expect(rows.count == 4 && rows[2].first as? String == "2026-11-09" && rows[2][1] as? Int == 40 && rows[2][2] as? Int == 12)
        #expect(rows[3][2] is NSNull, "next week has not come")
        // Drawn as a dashboard's retention: shares of each cohort, the current week's in its row but not the mean.
        let cohorts = try #require(retention.visual?.retention)
        #expect(retention.visual?.kind == .retention && cohorts.period == "Week")
        #expect(cohorts.rows.map(\.size) == [0, 0, 40, 9] && cohorts.rows[2].date == InsightResult.day("2026-11-09"))
        #expect(cohorts.rows[2].rates == [1, 0.3, nil, nil] && cohorts.rows[0].rates == [nil, nil, nil, nil])
        #expect(cohorts.mean == [1, nil, nil, nil], "this week's cell is partial")
        #expect(cohorts.rows.map(\.partial) == [3, 2, 1, nil])

        // By day: each day N over the cohort's people whose day N is over, pooled across cohorts.
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/": (200, #"{"timezone":"UTC","week_start_day":1}"#),
            Self.query: (200, #"{"results":[["2026-11-02",0,50,0],["2026-11-02",1,50,10],["2026-11-02",7,50,5],["2026-11-09",0,40,0],["2026-11-09",1,40,6],["2026-11-09",7,20,1]]}"#)
        ])
        let daily = await ask("retention", #"{"weeks":4,"period":"day","platform":"ios"}"#)
        let byDay = try AskToolsTests.object(daily.output)
        #expect(byDay["columns"] as? [String] == ["cohort", "new", "day1", "day3", "day7", "day14", "day30"])
        let dayRows = try #require(byDay["rows"] as? [[Any]])
        #expect(dayRows.count == 2 && dayRows[0][1] as? Int == 50 && dayRows[0][2] as? [Int] == [10, 50, 20] && dayRows[0][3] is NSNull)
        #expect(dayRows[1][4] as? [Int] == [1, 20, 5], "the seven-day denominator is smaller than this cohort")
        let averages = try #require(byDay["averagePercent"] as? [String: Any])
        #expect(averages["day1"] as? Double == 17.8 && averages["day7"] as? Double == 8.6, "16 of 90, 6 of 70")
        let definition = try #require(byDay["definition"] as? String)
        #expect(definition.contains("first seen") && definition.components(separatedBy: "sender: iOS").count == 3)
        #expect(byDay["cohortPeople"] as? Int == 90)
        #expect((byDay["returnedPeople"] as? [String: Int])?["day7"] == 6)
        #expect((byDay["averageOverPeople"] as? [String: Int])?["day7"] == 70)
        let days = try #require(daily.visual?.retention)
        #expect(days.period == "Day" && days.rows.count == 2 && days.rows[1].rates[1] == 0.15 && days.rows[1].rates[7] == 0.05)
        #expect(days.rows[1].partial == 2 && days.rows[1].rates[2] == nil, "nobody's day 2 is over yet")

        StubProtocol.reset([
            "us.posthog.com/api/projects/42/": (200, #"{"week_start_day":0}"#),
            Self.query: (200, #"{"results":[["2026-11-08",100,25],["2026-11-15",40,4]]}"#)
        ])
        let funnelResult = await ask("funnel", #"{"steps":["paywall_viewed","purchase"]}"#)
        let funnel = try AskToolsTests.object(funnelResult.output)
        let total = try #require(funnel["total"] as? [String: Any])
        #expect(total["people"] as? [Int] == [140, 29] && total["conversionPercent"] as? Double == 20.7)
        #expect(funnelResult.visual?.kind == .funnel)
        #expect(funnelResult.visual?.funnel?.steps.map(\.name) == ["paywall_viewed", "purchase"])
        #expect(funnelResult.visual?.funnel?.steps.map(\.count) == [140, 29])
        #expect((funnel["definition"] as? String)?.contains("Sunday") == true)
    }

    @Test func turnsPostHogErrorsIntoSignInOrFailed() async throws {
        StubProtocol.reset([Self.query: (401, #"{"detail":"Invalid personal API key."}"#)])
        let signIn = await ask("events")
        #expect(try AskToolsTests.object(signIn.output)["error"] as? String == "sign_in")
        #expect(signIn.failure?.kind?.needsSignIn == true && signIn.query?.hasPrefix("SELECT event") == true)

        StubProtocol.reset([Self.query: (500, #"{"detail":"Query timed out"}"#)])
        let failed = await ask("metric_daily", #"{"metric":"active_users"}"#)
        #expect(try AskToolsTests.object(failed.output)["error"] as? String == "failed" && failed.source == .posthog)
    }

    @Test func readsRevenueCatsOverviewAndCharts() async throws {
        let charts = "api.revenuecat.com/v2/projects/proj1/charts/"
        let day = 1795132800 // 2026-11-20
        StubProtocol.reset([
            "api.revenuecat.com/v2/projects/proj1/metrics/overview": (200, #"{"metrics":[{"id":"mrr","value":90.12},{"id":"active_subscriptions","value":48},{"id":"revenue","value":133.94}]}"#),
            charts + "revenue": (200, #"{"measures":[{"display_name":"Revenue"},{"display_name":"Transactions"}],"values":[{"cohort":\#(day),"measure":0,"value":9.98},{"cohort":\#(day),"measure":1,"value":2}]}"#),
            charts + "customers_new": (200, #"{"measures":[{"display_name":"New Customers"}],"values":[{"cohort":\#(day),"measure":0,"value":25}]}"#),
            charts + "actives": (200, #"{"measures":[{"display_name":"Actives"}],"values":[{"cohort":\#(day),"measure":0,"value":48}]}"#),
            charts + "mrr": (200, #"{"measures":[{"display_name":"MRR"}],"values":[{"cohort":\#(day),"measure":0,"value":90.12}]}"#),
            charts + "refunds": (500, #"{"message":"Internal error"}"#)
        ])
        let result = await ask("revenue", #"{"from":"2026-11-19"}"#)
        let object = try AskToolsTests.object(result.output)
        #expect(object["overview"] as? [String: Double] == ["mrr": 90.12, "activeSubscriptions": 48, "revenueLast28Days": 133.94])
        #expect(object["columns"] as? [String] == ["day", "revenue", "transactions", "newCustomers", "activeSubscriptions", "mrr"], "refunds left out")
        #expect(object["unavailable"] as? [String] == ["refunds"])
        let rows = try #require(object["rows"] as? [[Any]])
        #expect(rows.count == 2 && rows[0][1] is NSNull && rows[1][1] as? Double == 9.98 && rows[1][3] as? Int == 25)
        #expect((object["sums"] as? [String: Double])?.isEmpty == true)
        #expect(object["incompleteSums"] as? [String] == ["revenue", "transactions", "newCustomers"])
        #expect(result.visual == nil)
        #expect(result.detail?.hasPrefix("MRR") == true && result.source == .revenueCat)
        #expect(result.query?.contains("GET https://api.revenuecat.com/v2/projects/proj1/charts/revenue?start_date=2026-11-19&end_date=2026-11-20") == true)
        #expect(result.query?.contains("sk_test") == false, "never the key")
        #expect(StubProtocol.seen.filter { $0.url?.host() == "api.revenuecat.com" }.count == 6, "the overview and five charts")

        StubProtocol.reset([charts: (401, #"{"message":"Invalid API key"}"#)])
        let signIn = await ask("revenue")
        #expect(try AskToolsTests.object(signIn.output)["error"] as? String == "sign_in" && signIn.failure?.kind?.needsSignIn == true)
    }

    @Test func readsReviewsWithoutTheNetwork() async throws {
        StubProtocol.reset([:])
        var withStore = project
        withStore.appStore = AppStoreLink(connectionId: nil, appId: "1", appName: "Ferry", bundleId: "com.example.ferry")
        let review = Review(storeId: "1", platform: .appStore, projectId: withStore.id, rating: 1, body: "Crashes", author: "Jane", createdAt: ISO8601.parse("2026-11-19T00:00:00Z")!)
        let result = await provider(store: store).ask(AskToolsTests.call("reviews"), projects: [withStore], cache: RefreshCache(reviews: [withStore.id: [review]]))
        #expect(StubProtocol.seen.isEmpty)
        #expect(result.output.contains("Crashes") && !result.output.contains("Jane"))
        #expect(result.source == .appStore && result.title == AskToolsTests.local("近 \(30) 天的评论"))
    }
}
