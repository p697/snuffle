import Foundation
import Testing
@testable import SnuffleKit

/// 问问's view of a team's work: refs and words as the model writes them, GitHub's and Linear's answers as read from
/// real accounts, the timeline `changes` lines up, and the demo's story.
struct AskWorkTests {
    private let zone = TimeZone(identifier: "Asia/Shanghai")!

    @Test func refsReadAsTheModelWritesThem() {
        #expect(WorkRef("#482") == .github(repository: nil, number: 482))
        #expect(WorkRef("482") == .github(repository: nil, number: 482))
        #expect(WorkRef("lumen/app#482") == .github(repository: "lumen/app", number: 482))
        #expect(WorkRef("https://github.com/lumen/app/pull/482/files") == .github(repository: "lumen/app", number: 482))
        #expect(WorkRef("https://github.com/lumen/app/issues/7") == .github(repository: "lumen/app", number: 7))
        #expect(WorkRef("lum-212") == .linear("LUM-212"))
        #expect(WorkRef("https://linear.app/lumen/issue/LUM-212/ipad-notebooks-missing") == .linear("LUM-212"))
        #expect(WorkRef("v3.2.0") == nil && WorkRef("the sale") == nil && WorkRef("https://example.com/482") == nil)
    }

    @Test func wordsBecomeASearchWithoutQualifiers() {
        #expect(AskWork.words("sale, discount 折扣 repo:other is:open sale") == ["sale", "discount", "折扣", "repoother", "isopen"])
        #expect(AskWork.words("a b c d e f g").count == 5, "GitHub takes four ORs")
        #expect(GitHubClient.search("is:pr is:merged", names: ["lumen/app", "lumen/web"], words: ["sale", "promo"])
                == "is:pr is:merged repo:lumen/app repo:lumen/web sort:updated-desc sale OR promo")
        #expect(GitHubClient.search("", names: ["lumen/app"], words: []) == "repo:lumen/app sort:updated-desc")

        let filter = LinearClient.filter(teams: ["T1"], words: ["sale"], ["priority": ["in": [1, 2]]])
        #expect(filter["team"] as? [String: [String: [String]]] == ["id": ["in": ["T1"]]])
        #expect((filter["or"] as? [[String: [String: String]]])?.count == 2, "the word in the title or the description")
        #expect(LinearClient.filter(teams: ["T1"], words: [], [:])["or"] == nil)
    }

    @Test func personalIssuesCombineScopeAndState() async throws {
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        for (scope, state, expected) in [
            ("mine", "open", ["ATL-93", "LUM-208"]),
            ("mine_in_project", "open", ["LUM-208"]),
            ("mine", "closed", ["LUM-210"])
        ] {
            let result = await AskToolsTests.demo("issues", #"{"scope":"\#(scope)","source":"linear","state":"\#(state)"}"#, project: lumen)
            let items = try #require(JSONValue.parse(result.output)?["items"]?.items)
            #expect(items.compactMap { $0["ref"]?.string } == expected)
        }
    }

    @Test func gitHubItemsFromSearchesAndRepositories() throws {
        func node(_ json: String) -> JSONValue { JSONValue.parse(json)! }
        let merged = try #require(GitHubClient.item(node(#"""
        {"__typename":"PullRequest","number":482,"title":"Paywall: end the sale","bodyText":"Turns the promo off.","url":"https://github.com/lumen/app/pull/482",
         "createdAt":"2026-11-30T09:40:00Z","updatedAt":"2026-12-01T01:31:00Z","mergedAt":"2026-12-01T01:30:00Z","baseRefName":"release",
         "repository":{"nameWithOwner":"lumen/app","defaultBranchRef":{"name":"main"}},"labels":{"nodes":[{"name":"pricing"}]}}
        """#), qualified: true))
        #expect(merged.kind == .pullRequest && merged.state == "merged" && merged.ref == "lumen/app#482" && merged.into == "release")
        #expect(merged.closed == ISO8601.parse("2026-12-01T01:30:00Z") && merged.labels == ["pricing"])

        let draft = try #require(GitHubClient.item(node(#"{"__typename":"PullRequest","number":5,"title":"WIP","state":"OPEN","isDraft":true,"baseRefName":"main","repository":{"nameWithOwner":"a/b","defaultBranchRef":{"name":"main"}}}"#), qualified: false))
        #expect(draft.state == "draft" && draft.ref == "#5" && draft.into == nil, "the default branch is not named")
        let issue = try #require(GitHubClient.item(node(#"{"__typename":"Issue","number":9,"title":"Crash","state":"CLOSED","closedAt":"2026-12-01T00:00:00Z","repository":{"nameWithOwner":"a/b"}}"#), qualified: false))
        #expect(issue.kind == .issue && issue.state == "closed")

        let repositories = node(#"""
        [{"nameWithOwner":"lumen/app","defaultBranchRef":{"target":{"history":{"totalCount":250,"nodes":[
            {"abbreviatedOid":"a1b2c3d","committedDate":"2026-12-01T02:00:00Z","messageHeadline":"Hotfix: paywall price","messageBody":"","url":"https://github.com/lumen/app/commit/a1b2c3d","parents":{"totalCount":1},"associatedPullRequests":{"totalCount":0}},
            {"abbreviatedOid":"e4f5a6b","committedDate":"2026-12-01T01:30:00Z","messageHeadline":"Merge pull request #482","parents":{"totalCount":2},"associatedPullRequests":{"totalCount":1}},
            {"abbreviatedOid":"c7d8e9f","committedDate":"2026-12-01T01:00:00Z","messageHeadline":"End the sale","parents":{"totalCount":1},"associatedPullRequests":{"totalCount":1}}]}}},
          "releases":{"nodes":[
            {"name":"","tagName":"v3.2.0","publishedAt":"2026-11-26T03:00:00Z","isDraft":false,"isPrerelease":false,"url":"https://github.com/lumen/app/releases/tag/v3.2.0","description":"Offline sync"},
            {"name":"Next","tagName":"v3.3.0","publishedAt":null,"isDraft":true,"isPrerelease":false}]}},
         {"nameWithOwner":"lumen/web","defaultBranchRef":{"target":{"history":{"totalCount":300,"nodes":[
            {"abbreviatedOid":"0000000","committedDate":"2026-12-01T01:00:00Z","messageHeadline":"Squashed (#91)","parents":{"totalCount":1},"associatedPullRequests":{"totalCount":1}}]}}},"releases":{"nodes":[]}},
         null]
        """#).items!
        let landed = GitHubClient.landed(repositories)
        #expect(landed.items.map(\.ref) == ["a1b2c3d", "v3.2.0"], "a pull request's commits and merges are its pull request's; drafts are not out")
        #expect(landed.items[1].title == "v3.2.0" && landed.items[1].kind == .release)
        #expect(landed.more, "lumen/app takes direct pushes and had more commits than were read")
        #expect(!GitHubClient.landed(Array(repositories.dropFirst())).more, "a branch that only merges pull requests misses none")
    }

    @Test func linearKnowsDoneFromCanceled() throws {
        func item(_ json: String) throws -> WorkItem { try #require(LinearClient.item(JSONValue.parse(json)!)) }
        let done = try item(#"{"identifier":"LUM-210","title":"Turn off the promo","priority":2,"createdAt":"2026-11-22T07:05:00Z","completedAt":"2026-12-01T01:35:00Z","state":{"name":"Done"},"team":{"id":"T","name":"Lumen"},"labels":{"nodes":[{"name":"pricing"}]}}"#)
        let canceled = try item(#"{"identifier":"LUM-211","title":"Old idea","priority":0,"createdAt":"2026-11-22T07:05:00Z","canceledAt":"2026-12-01T01:35:00Z","state":{"name":"Canceled"},"team":{"id":"T","name":"Lumen"}}"#)
        #expect(done.place == "Lumen" && done.priority == 2 && !done.canceled && canceled.canceled && canceled.priority == nil)
        let span = AskSpan(first: AskDay("2026-11-30")!, last: AskDay("2026-12-01")!, zone: zone, today: AskDay("2026-12-01")!)
        #expect(done.event(in: span)?.name == "completed")
        #expect(canceled.event(in: span) == nil, "canceled is not done, and a low-priority issue filed earlier is no event")
    }

    @Test func changesLineUpNewestFirst() throws {
        let project = DemoWorld.projects[0]
        let span = AskSpan(first: AskDay("2026-11-30")!, last: AskDay("2026-12-01")!, zone: zone, today: AskDay("2026-12-02")!)
        func at(_ text: String) -> Date { ISO8601.parse(text)! }
        let github = WorkRead(source: .github, items: [
            WorkItem(source: .github, kind: .pullRequest, place: "lumen/app", ref: "lumen/app#482", title: "Paywall: end the sale", state: "merged", closed: at("2026-12-01T01:30:00Z"),
                     url: URL(string: "https://github.com/lumen/app/pull/482")),
            WorkItem(source: .github, kind: .pullRequest, place: "lumen/web", ref: "lumen/web#88", title: "Docs", state: "merged", closed: at("2026-11-30T05:00:00Z"))
        ], more: true, counted: ["merged": 130])
        let linear = WorkRead(source: .linear, items: [
            WorkItem(source: .linear, kind: .issue, place: "Lumen", ref: "LUM-212", title: "iPad notebooks missing", state: "In Progress", priority: 1, created: at("2026-12-01T06:00:00Z"))
        ])
        let output = AskWork.changes(project: project, span: span, words: [], reads: [github, linear], failures: [])
        let json = try #require(JSONValue.parse(output.json.text))
        #expect(json["changes"]?.items?.map { $0["ref"]?.string } == ["LUM-212", "lumen/app#482", "lumen/web#88"])
        let filed = AskWork.time(at("2026-12-01T06:00:00Z"), zone: AskOutput.zone(project))
        #expect(json["changes"]?.items?.first?["at"]?.string == filed && json["changes"]?.items?.first?["event"] == "filed")
        #expect(json["counts"] == ["merged": 130, "filed": 1], "GitHub's own total when it found more than it read")
        #expect(json["more"] != nil && output.source == nil, "two sources: the step names neither")

        let failure = WorkFailure(source: .linear, error: SourceError.unauthorized(.linear))
        let partial = try #require(JSONValue.parse(AskWork.changes(project: project, span: span, words: [], reads: [github], failures: [failure]).json.text))
        #expect(partial["unread"]?.items?.first?["source"] == "linear" && partial["changes"]?.items?.count == 2)
        let none = AskWork.changes(project: project, span: span, words: [], reads: [], failures: [failure])
        #expect(none.failure?.kind?.needsSignIn == true, "nothing read: the source's error, with signing in again")
    }

    @Test func aBusyWindowListsTitlesOnly() throws {
        let project = DemoWorld.projects[0]
        let span = AskSpan(first: AskDay("2026-12-01")!, last: AskDay("2026-12-03")!, zone: zone, today: AskDay("2026-12-04")!)
        // A big team's three days: 130 pull requests with long descriptions.
        let read = WorkRead(source: .github, items: (1...130).map { n in
            WorkItem(source: .github, kind: .pullRequest, place: "team/app", ref: "#\(n)", title: "fix(area): change number \(n)",
                     text: String(repeating: "Why and how. ", count: 40), state: "merged",
                     closed: ISO8601.parse("2026-12-02T00:00:00Z")!.addingTimeInterval(Double(n) * 600),
                     url: URL(string: "https://github.com/team/app/pull/\(n)"))
        })
        let output = AskWork.changes(project: project, span: span, words: [], reads: [read], failures: [])
        let text = output.json.fitted()
        let json = try #require(JSONValue.parse(text))
        let changes = try #require(json["changes"]?.items)
        #expect(changes.count == 130 && json["truncated"] == nil, "all of them fit")
        #expect(changes.allSatisfy { $0["text"] == nil && $0["where"] == nil } && changes.first?["url"] != nil, "titles and links, no text")

        let quiet = AskWork.changes(project: project, span: span, words: [], reads: [WorkRead(source: .github, items: Array(read.items.prefix(5)))], failures: [])
        #expect(JSONValue.parse(quiet.json.text)?["changes"]?.items?.first?["text"] != nil, "a quiet window keeps the text")
    }

    @Test func answersMayLinkToThePullRequestsRead() {
        let output = #"{"changes":[{"ref":"lumen/app#482","title":"Paywall: end the sale","url":"https://github.com/lumen/app/pull/482"},{"ref":"LUM-1","title":"No link"}]}"#
        #expect(AskEngine.pages(in: output).map(\.url) == ["https://github.com/lumen/app/pull/482"])
        #expect(AskEngine.pages(in: output).first?.title == "lumen/app#482 Paywall: end the sale")
        #expect(AskEngine.pages(in: #"{"ref":"LUM-212","title":"iPad","url":"https://linear.app/lumen/issue/LUM-212"}"#).count == 1, "change_detail's own")
        #expect(AskEngine.pages(in: #"{"results":[{"title":"Benchmarks","url":"https://example.com/a?utm_source=x"}]}"#).map(\.url) == ["https://example.com/a"])
    }

    @Test func theDemoTellsLumensSaleStory() async throws {
        let world = AskToolsTests.world
        let calendar = Calendar.current
        let lumen = DemoWorld.projects.first { $0.id == DemoWorld.lumenId }!
        let pace = world.books.first { $0.projectId == DemoWorld.lumenId }!.pace
        func revenue(_ days: ClosedRange<Int>) -> Double {
            days.reduce(0) { total, offset in
                let day = calendar.date(byAdding: .day, value: offset, to: world.dayStart)!
                return total + DemoWorld.history(DemoWorld.lumenId, day: day, today: world.dayStart, pace: pace).reduce(0) { $0 + $1.amount }
            }
        }
        let sale = revenue(DemoWork.saleDays) / 7, before = revenue(-15 ... -9) / 7
        #expect(sale > before * 1.6, "the sale shows in the revenue")
        #expect(revenue(-1 ... -1) < sale * 0.7, "and its end the day after")

        let changes = await AskToolsTests.demo("changes", #"{"search":"sale"}"#, project: lumen)
        let json = try #require(JSONValue.parse(changes.output))
        let yesterday = AskDay(calendar.date(byAdding: .day, value: -1, to: world.dayStart)!, in: .current)
        #expect(json["changes"]?.items?.contains { $0["ref"] == "lumen/app#482" && $0["at"]?.string?.hasPrefix(yesterday.description) == true } == true)
        #expect(json["changes"]?.items?.allSatisfy { ($0["title"]?.string ?? "").lowercased().contains("sale") || ($0["text"]?.string ?? "").lowercased().contains("sale") } == true)

        let detail = await AskToolsTests.demo("change_detail", ##"{"ref":"#482"}"##, project: lumen)
        #expect(detail.output.contains("Say which repository"), "Lumen reads two repositories")
        let ferry = DemoWorld.projects.first { $0.id == DemoWorld.ferryId }!
        let fix = await AskToolsTests.demo("change_detail", ##"{"ref":"#212"}"##, project: ferry)
        #expect(fix.output.contains("Ships in 2.5.0") && fix.source == .github)
        let atlas = DemoWorld.projects.first { $0.id == DemoWorld.atlasId }!
        #expect(await AskToolsTests.demo("change_detail", ##"{"ref":"#1"}"##, project: atlas).output.contains("no GitHub"))
    }
}
