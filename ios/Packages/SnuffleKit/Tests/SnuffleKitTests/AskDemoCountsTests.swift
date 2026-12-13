import Foundation
import Testing
@testable import SnuffleKit

/// The demo assigns disjoint shares. These exact sums do not apply to live people counts.
struct AskDemoCountsTests {
    private let lumen = DemoWorld.projects[0]
    private static func provider(hour: Int) -> DemoProvider {
        var random = SplitMix64(seed: 2026)
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: hour, minute: 30))!
        return DemoProvider(world: DemoWorld.make(now: now, random: &random), latency: .zero) { _ in }
    }

    private func read(_ arguments: String, tool: String = "metric_window", project: Project? = nil, hour: Int = 15) async throws -> JSONValue {
        let provider = Self.provider(hour: hour)
        let result = await provider.ask(AskToolsTests.call(tool, "{\(arguments)}"), projects: [project ?? lumen], cache: RefreshCache())
        let body = try #require(JSONValue.parse(result.output))
        try #require(body["error"] == nil, "\(result.output.prefix(300))")
        return body
    }

    private func values(_ table: JSONValue, _ column: String) throws -> [String: Int] {
        let index = try #require(table["columns"]?.items?.firstIndex(of: .string(column)))
        let rows = try #require(table["rows"]?.items)
        var result: [String: Int] = [:]
        for row in rows {
            let cells = try #require(row.items)
            try #require(cells.indices.contains(index))
            let name = try #require(cells.first?.text)
            let count = try #require(cells[index].int)
            result[name] = count
        }
        return result
    }

    @Test(arguments: [("new_users", "today"), ("new_users", "last_7_days"),
                      ("active_users", "last_7_days"), ("active_users", "last_14_days")])
    func versionFollowUpsKeepThePlatformTotal(_ metric: String, _ window: String) async throws {
        let scope = #""metric":"\#(metric)","window":"\#(window)""#
        let platforms = try await read(#"\#(scope),"breakdown":"platform""#)
        for (platform, newest, old, older) in [("ios", "3.2.0", "3.1.4", "3.1.0"), ("android", "3.4.1", "3.4.0", "3.3.2")] {
            let versions = #"\#(scope),"platform":"app:\#(platform)","breakdown":"app_version""#
            let group = #""groups":[{"label":"earlier","values":["\#(old)","\#(older)"]}]"#
            let plain = try await read(versions)
            let grouped = try await read("\(versions),\(group)")
            let selected = try await read(#"\#(versions),\#(group),"groups_only":true"#)
            for period in ["current", "previous"] {
                let byPlatform = try values(platforms, period)
                let all = try #require(byPlatform[platform])
                let separate = try values(plain, period)
                let combined = try values(grouped, period)
                let latest = try #require(separate[newest])
                let oldCount = try #require(separate[old])
                let olderCount = try #require(separate[older])
                let earlier = oldCount + olderCount
                #expect(byPlatform.values.reduce(0, +) == platforms["total"]?[period]?.int)
                #expect(plain["total"]?[period]?.int == all)
                #expect(latest + earlier == all, "rounding a version independently can invent a person")
                #expect(grouped["total"]?[period]?.int == all)
                #expect(combined["earlier"] == earlier && combined[AskQueries.other] == latest)
                #expect(selected["total"]?[period]?.int == earlier)
                #expect(try values(selected, period) == ["earlier": earlier])
            }
        }
    }

    @Test func dailyVersionFamiliesUseTheSameWholeCountsAsIndividualVersions() async throws {
        let scope = #""metric":"new_users","whole_days":14,"platform":"app:ios","breakdown":"app_version""#
        let plain = try await read(scope, tool: "metric_daily")
        let grouped = try await read(#"\#(scope),"groups":[{"label":"earlier","values":["3.1.*"]}],"groups_only":true"#, tool: "metric_daily")
        let latest = try #require(plain["columns"]?.items?.firstIndex(of: "3.2.0"))
        let rows = try #require(plain["rows"]?.items)
        let selected = try #require(grouped["rows"]?.items)
        try #require(rows.count == 14 && selected.count == rows.count)
        for (before, after) in zip(rows, selected) {
            let all = try #require(before.items)
            let subset = try #require(after.items)
            try #require(all.count == 5 && subset.count == 3)
            let total = try #require(all[1].int)
            #expect(all.dropFirst(2).compactMap(\.int).reduce(0, +) == total)
            #expect(all[0] == subset[0] && subset[1] == subset[2])
            let earlier = try #require(subset[1].int)
            let newest = try #require(all[latest].int)
            #expect(earlier + newest == total)
        }
    }

    @Test func groupedPropertiesPreserveDistinctPeopleAndOccurrences() async throws {
        var project = lumen
        project.metrics.newUsers = .event("review_finished")
        let scope = #""event":"review_finished","metric":"event","property":"deck","window":"last_7_days""#
        let group = #""groups":[{"label":"study","values":["Kanji N4","Biology 101"]}],"groups_only":true"#
        let plain = try await read(scope, project: project)
        let selected = try await read("\(scope),\(group)", project: project)
        let times = try await read(#"\#(scope),\#(group),"count":"times""#, project: project)
        for period in ["current", "previous"] {
            for column in [period, period + "Events"] {
                let counts = try values(plain, column)
                let kanji = try #require(counts["Kanji N4"])
                let biology = try #require(counts["Biology 101"])
                let expected = kanji + biology
                #expect(counts.values.reduce(0, +) == plain["total"]?[column]?.int)
                #expect(selected["total"]?[column]?.int == expected)
                #expect(try values(selected, column) == ["study": expected])
            }
            #expect(times["total"]?[period] == selected["total"]?[period + "Events"])
        }
    }

    @Test func wholeDayEventTotalsKeepTheirExistingBreakdownAcrossTools() async throws {
        let scope = #""metric":"event","event":"review_finished","count":"times","property":"deck","from":"2026-11-10","to":"2026-11-16""#
        let daily = try await read(scope, tool: "metric_daily")
        let window = try await read(scope)
        let columns = try #require(daily["columns"]?.items)
        let rows = try #require(daily["rows"]?.items)
        let totals = try values(window, "current")
        try #require(rows.count == 7 && columns.count == totals.count + 2)
        for (i, column) in columns.enumerated().dropFirst(2) {
            let deck = try #require(column.text)
            let occurrences = rows.compactMap { $0.items?[i].int }
            #expect(occurrences.reduce(0, +) == totals[deck])
        }
    }

    @Test(arguments: [(2, "subscription_purchased", "period"), (0, "trial_activated", "started_on"),
                      (0, "review_finished", "deck"), (0, "review_shared", "card")])
    func discoveryAndPropertiesUseTheSameCalendarAsWindows(_ index: Int, _ event: String, _ property: String) async throws {
        let project = DemoWorld.projects[index]
        let input = #""event":"\#(event)","property":"\#(property)","from":"2026-11-03","to":"2026-12-02""#
        for hour in [1, 15] {
            let window = try await read(#""metric":"event",\#(input)"#, project: project, hour: hour)
            let listed = try await read(#""days":30,"search":["\#(event)"]"#, tool: "events", project: project, hour: hour)
            let catalog = try await read(#""event":"\#(event)""#, tool: "event_properties", project: project, hour: hour)
            let stats = try await read(input, tool: "property_stats", project: project, hour: hour)
            let people = try #require(window["total"]?["current"]?.int)
            let times = try #require(window["total"]?["currentEvents"]?.int)
            let groups = try values(window, "currentEvents")
            #expect(try values(listed, "times")[event] == times)
            #expect(try values(listed, "people")[event] == people)
            #expect(catalog["sampled"]?.int == min(times, EventCatalog.sample))
            #expect(stats["total"]?["people"]?.int == people)
            #expect(stats["total"]?["sends"]?.int == times)
            #expect(try values(stats, "sends") == groups)
            let members = try values(window, "current")
            #expect(try values(stats, "people") == members)
            #expect(groups.values.reduce(0, +) == times)
            if times <= EventCatalog.sample {
                let row = try #require(catalog["rows"]?.items?.first { $0.items?.first?.text == property })
                let top = try #require(row.items?.last?.items)
                #expect(top.count == groups.count)
                for value in top {
                    let name = try #require(value.items?.first?.text)
                    #expect(value.items?.last?.int == groups[name])
                }
            }
        }
    }

    @Test func eventSearchKeepsOneRowPerNameAndRanksBeforeTruncation() async throws {
        let project = DemoWorld.projects[2]
        let table = try await read(#""days":30"#, tool: "events", project: project)
        let rows = try #require(table["rows"]?.items)
        #expect(rows.count == AskQueries.eventsLimit)
        #expect(Set(rows.compactMap { $0.items?.first?.text }).count == rows.count)
        let first = try #require(rows.first { $0.items?.first == "map_opened" })
        let window = try await read(#""metric":"event","event":"map_opened","from":"2026-11-03","to":"2026-12-02""#, project: project)
        #expect(first.items?.last == window["total"]?["currentEvents"])
    }

    @Test func groupedRatesAndNumberBinsCoverTheSameSends() async throws {
        let event = #""event":"review_finished","from":"2026-11-03","to":"2026-12-02""#
        let deck = try await read(#"\#(event),"property":"deck""#, tool: "property_stats")
        let rate = try await read(#"\#(event),"property":"passed","by":"deck""#, tool: "property_stats")
        for column in ["sends", "people"] {
            let expected = try values(deck, column)
            #expect(try values(rate, column) == expected)
        }
        let yes = try values(rate, "true")
        #expect(yes.values.reduce(0, +) == rate["total"]?["true"]?.int)
        let score = try await read(#"\#(event),"property":"score""#, tool: "property_stats")
        let buckets = try #require(score["distribution"]?["rows"]?.items)
        #expect(buckets.compactMap { $0.items?[1].int }.reduce(0, +) == deck["total"]?["sends"]?.int)
    }

    @Test func senderAliasesCoverEventDiscoveryAndEngagement() async throws {
        let atlas = DemoWorld.projects[2]
        func purchases(_ sender: String) async throws -> JSONValue {
            let table = try await read(#""platform":"\#(sender)","search":["purchase"]"#, tool: "events", project: atlas)
            return try #require(table["rows"])
        }
        let native = try await purchases("ios")
        #expect(native.items?.first?.items?.first == "subscription_purchased")
        let mobile = try await purchases("app:mobile")
        let ios = try await purchases("app:ios")
        let android = try await purchases("app:android")
        #expect(mobile == native && ios == native && android == [])
        let shared = try await read(#""platform":"app:mobile","search":["review_quit"]"#, tool: "events")
        #expect(shared["rows"]?.items?.first?.items?.first == "review_quit")
        func engagement(_ sender: String) async throws -> [JSONValue] {
            let table = try await read(#""platform":"\#(sender)""#, tool: "engagement")
            let rows = try #require(table["rows"]?.items)
            try #require(rows.count == 1)
            let cells = try #require(rows[0].items)
            try #require(cells.count > 6 && cells[0].text == sender)
            return cells
        }
        let plain = try await engagement("ios")
        let alias = try await engagement("app:ios")
        let both = try await engagement("app:mobile")
        #expect(plain.dropFirst() == alias.dropFirst())
        #expect(both[6] == plain[6] && (both[1].int ?? 0) > (plain[1].int ?? 0))
    }

    @Test func retentionUsesTheSameSendersForBothStages() async throws {
        func result(_ returning: String, _ platform: String) async throws -> JSONValue {
            try await read(#""start":"user_signed_up","start_platform":"ios","returning":"\#(returning)","return_platform":"\#(platform)","from":"2026-11-10","to":"2026-11-16""#, tool: "retention")
        }
        let plain = try await result("review_finished", "ios")
        let alias = try await result("review_finished", "app:ios")
        let inclusive = try await result("review_finished", "app:mobile")
        #expect(plain["rows"] == alias["rows"] && alias["rows"] == inclusive["rows"])
        #expect((plain["cohortPeople"]?.int ?? 0) > 0)
        let server = try await result("trial_activated", "app:mobile")
        #expect(server["averagePercent"]?["day1"] == 0)
    }

    @Test(arguments: [(0, "review_quit", "deck", "Biology 101"), (0, "trial_activated", "started_on", "browser"),
                      (2, "subscription_purchased", "period", "yearly")])
    func propertyFiltersUseTheSameBucketsAsBreakdowns(_ index: Int, _ event: String, _ property: String, _ value: String) async throws {
        let project = DemoWorld.projects[index]
        let input = #""metric":"event","event":"\#(event)","from":"2026-11-12","to":"2026-11-27""#
        let split = #""property":"\#(property)""#
        let condition = #""where":[{"property":"\#(property)","value":"\#(value)"}]"#
        let all = try await read("\(input),\(split)", project: project)
        let subset = try await read("\(input),\(condition)", project: project)
        let stats = try await read(#""event":"\#(event)","from":"2026-11-12","to":"2026-11-27",\#(split),\#(condition)"#,
                                   tool: "property_stats", project: project)
        #expect(stats["total"]?["sends"] == subset["total"]?["currentEvents"])
        #expect(stats["total"]?["people"] == subset["total"]?["current"])
        let narrowed = try await read("\(input),\(split),\(condition)", project: project)
        for dimension in ["platform", "app_version", "country"] {
            let other = try await read(#"\#(input),\#(condition),"breakdown":"\#(dimension)""#, project: project)
            #expect(other["total"] == subset["total"])
        }
        for column in ["current", "previous", "currentEvents", "previousEvents"] {
            let byValue = try values(all, column)
            let expected = try #require(byValue[value])
            #expect(expected > 0)
            #expect(subset["total"]?[column]?.int == expected)
            #expect(try values(narrowed, column) == [value: expected])
        }
        let counts = #"\#(input),"count":"times""#
        let daily = try await read("\(counts),\(split)", tool: "metric_daily", project: project)
        let selected = try await read("\(counts),\(condition)", tool: "metric_daily", project: project)
        let column = try #require(daily["columns"]?.items?.firstIndex(of: .string(value)))
        let days = try #require(daily["rows"]?.items)
        let filtered = try #require(selected["rows"]?.items)
        try #require(days.count == 16 && filtered.count == days.count)
        for (actual, row) in zip(filtered, days) {
            #expect(actual.items?.last == row.items?[column])
        }
        #expect(filtered.compactMap { $0.items?.last?.int }.reduce(0, +) == subset["total"]?["currentEvents"]?.int)
    }

    @Test func smallCountrySharesStillAccountForTheWholeWindow() async throws {
        let split = try await read(#""metric":"new_users","breakdown":"country","window":"last_7_days""#, project: DemoWorld.projects[1])
        try #require(split["more"] == nil)
        for period in ["current", "previous"] {
            let countries = try values(split, period)
            #expect(countries.values.reduce(0, +) == split["total"]?[period]?.int)
        }
    }

    @Test(arguments: [(0, "review_shared", 15), (1, "Application Opened", 1), (2, "route_saved", 1)])
    func scarceEventsStillCoverTheirSenders(_ index: Int, _ event: String, _ hour: Int) async throws {
        let project = DemoWorld.projects[index]
        let scope = #""metric":"event","event":"\#(event)","window":"today""#
        for split in [#""breakdown":"platform""#, #""breakdown":"app_version""#, #""breakdown":"country""#,
                      #""breakdown":"app_version","groups":[{"label":"mobile","values":["1.*","2.*","3.*"]}],"groups_only":true"#] {
            let people = try await read("\(scope),\(split)", project: project, hour: hour)
            let sends = try await read(#"\#(scope),\#(split),"count":"times""#, project: project, hour: hour)
            for period in ["current", "previous"] {
                #expect(people[period]?["until"] != nil)
                let audience = try values(people, period)
                let events = try values(people, period + "Events")
                for (name, count) in audience {
                    let occurrences = try #require(events[name])
                    #expect(count >= 0 && occurrences >= count)
                    #expect((count == 0) == (occurrences == 0))
                }
                #expect(people["total"]?[period + "Events"] == sends["total"]?[period])
                if people["more"] == nil {
                    #expect(try values(sends, period) == events)
                    #expect(events.values.reduce(0, +) == sends["total"]?[period]?.int)
                }
            }
        }
    }
}
