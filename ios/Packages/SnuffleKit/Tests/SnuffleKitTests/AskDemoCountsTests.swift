import Foundation
import Testing
@testable import SnuffleKit

/// The demo assigns disjoint shares. These exact sums do not apply to live people counts.
struct AskDemoCountsTests {
    private let lumen = DemoWorld.projects[0]
    private let provider: DemoProvider = {
        var random = SplitMix64(seed: 2026)
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 15, minute: 30))!
        return DemoProvider(world: DemoWorld.make(now: now, random: &random), latency: .zero) { _ in }
    }()

    private func read(_ arguments: String, tool: String = "metric_window", project: Project? = nil) async throws -> JSONValue {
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
            result[name] = try #require(cells[index].int)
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

    @Test func smallCountrySharesStillAccountForTheWholeWindow() async throws {
        let split = try await read(#""metric":"new_users","breakdown":"country","window":"last_7_days""#, project: DemoWorld.projects[1])
        try #require(split["more"] == nil)
        for period in ["current", "previous"] {
            let countries = try values(split, period)
            #expect(countries.values.reduce(0, +) == split["total"]?[period]?.int)
        }
    }
}
