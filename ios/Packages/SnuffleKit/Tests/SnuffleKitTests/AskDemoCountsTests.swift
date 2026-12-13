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
