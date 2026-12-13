import Foundation
import Testing
@testable import SnuffleKit

struct AskVersionTests {
    @Test func demoReadsTheExecutingCodeAtTheRequestedVersion() async throws {
        let project = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        func read(_ ref: String, repo: String = "lumen/app") async throws -> JSONValue {
            let arguments: JSONValue = ["repository": .string(repo), "path": .string(DemoCode.sharePath), "ref": .string(ref)]
            let result = await AskToolsTests.demo("code", arguments.json, project: project)
            return try #require(JSONValue.parse(result.output))
        }
        let before = try await read("v3.1.0")
        let after = try await read("v3.2.0")
        #expect(before["ref"] == "v3.1.0" && after["ref"] == "v3.2.0")
        #expect(before["text"]?.string?.contains("guard completed") == false)
        #expect(after["text"]?.string?.contains("guard completed") == true)
        let missing = try await read("v19.0")
        #expect(missing["error"] == "not_found" && missing["ref"] == "v19.0" && missing["text"] == nil)
        #expect(try await read("v3.2.0", repo: "elsewhere/app")["error"] == "invalid")
    }

    @Test func versionArgumentsAreBoundedAndSearchCannotSilentlyIgnoreThem() {
        for ref in ["", "a..b", "main~1", "-test", "name^", "a//b", ".bad/ref", "x&key=y", "a.lock", String(repeating: "a", count: 201)] {
            let args: JSONValue = ["path": "source.txt", "ref": .string(ref)]
            #expect(AskToolsTests.refusal("code", args.json) != nil)
        }
        #expect(AskToolsTests.refusal("code", #"{"search":"event","ref":"v1.0"}"#) != nil)
        #expect(AskToolsTests.refusal("code", #"{"path":"","ref":"release/1.0"}"#) == nil)
        #expect(AskToolsTests.refusal("code", #"{"path":"../source.swift","ref":"v1"}"#) != nil)
        let (snippet, note) = CodeTool.excerpt(Array(repeating: "trigger", count: 1_000), around: "trigger")
        #expect(snippet.count < CodeTool.fileCharacters && !snippet.contains("1000\t"))
        #expect(note != nil)
    }

    @Test func versionsHaveTheirOwnFreshnessAndSurviveOldCacheReads() throws {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let legacy = try JSONDecoder().decode(StoreListing.self, from: Data(#"{"regions":[],"version":"1","readAt":1000000}"#.utf8))
        #expect(!legacy.hasFreshVersion(at: now))
        var listing = legacy
        var app = PublicApp(id: "demo", name: "", bundleId: "", ratingCount: 12, version: "2", released: now)
        listing.take(["jp": app], at: now)
        #expect(listing.versionCountry == "jp" && listing.hasFreshVersion(at: now))
        #expect(!listing.hasFreshVersion(at: now.addingTimeInterval(-60)))
        let later = now.addingTimeInterval(StoreListing.readInterval)
        app.version = nil
        listing.take(["jp": app], at: later)
        #expect(listing.readAt == later && listing.versionReadAt == now)
        #expect(listing.version == "2" && !listing.hasFreshVersion(at: later))
        let project = AskToolsTests.project(appStore: true)
        let cache = RefreshCache(listings: [project.id: StoreListings(appStore: listing)])
        #expect(AskContext.stores(project, cache: cache, now: later).first?["versionStale"] == true)
        #expect(AskReviews.rating(.appStore, listing: listing, zone: .gmt, now: later).json["versionStale"] == .bool(true))
        app.version = "3"
        app.released = nil
        listing.take(["jp": app], at: later)
        #expect(listing.updated == nil, "The old release date must not be attributed to the new version")
    }

    @Test func coverageDistinguishesEmptyFromMissingAndPreRelease() throws {
        let project = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let day = try #require(AskDay("2026-12-01"))
        let span = AskSpan(first: day, last: day, zone: .gmt, today: day)
        func changes(_ reads: [WorkRead], _ failures: [WorkFailure] = []) throws -> JSONValue {
            let result = AskWork.changes(project: project, span: span, words: [], reads: reads, failures: failures)
            return try #require(JSONValue.parse(result.json.text))
        }
        let empty = WorkRead(source: .github, items: [], places: ["lumen/app"])
        #expect(try changes([empty])["status"] == "empty")
        let partial = try changes([empty], [WorkFailure(source: .linear, error: SourceError.rateLimited(.linear))])
        #expect(partial["read"] == ["github: lumen/app"] && partial["status"] == "partial")
        #expect(partial["unread"]?.items?.first?["error"] == "rate_limited")
        let release = WorkItem(source: .github, kind: .release, place: "lumen/app", ref: "v3-rc", title: "Preview",
                               state: "prerelease", closed: span.start.addingTimeInterval(1))
        let found = try changes([WorkRead(source: .github, items: [release])])
        #expect(found["status"] == "found" && found["changes"]?.items?.first?["state"] == "prerelease")
        let total = try changes([WorkRead(source: .github, items: [], more: true, counted: ["merged": 10]),
                                 WorkRead(source: .github, items: [], more: true, counted: ["merged": 12])])
        #expect(total["counts"]?["merged"] == 22 && total["status"] == "partial")
    }
}

// Use the serialized suite because all live-provider tests share StubProtocol.
extension LiveProviderTests {
    @Test func contentsReadsOneRefAndNeverRetriesAtHead() async throws {
        let client = GitHubClient(http: provider(store: store).http, token: "test")
        let route = "api.github.com/repos/example/app/contents/Source.swift"
        let file = #"{"type":"file","encoding":"base64","content":"YWJj","sha":"demo-blob"}"#
        StubProtocol.reset([route: (200, file)])
        let read = try await client.codeFile("Source.swift", repository: "example/app", ref: "release/1.2")
        #expect(read == .file(repository: "example/app", path: "Source.swift", text: "abc", url: nil, blob: "demo-blob"))
        let url = try #require(StubProtocol.seen.first?.url)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "ref", value: "release/1.2")])
        StubProtocol.reset([route: (404, "{}")])
        #expect(try await client.codeFile("Source.swift", repository: "example/app", ref: "v100") == nil)
        #expect(StubProtocol.seen.count == 1)
        StubProtocol.reset([route: (200, #"{"type":"file","encoding":"none","content":""}"#)])
        let unreadable = try await client.codeFile("Source.swift", repository: "example/app")
        #expect(unreadable == .file(repository: "example/app", path: "Source.swift", text: nil, url: nil))
        let defaultURL = try #require(StubProtocol.seen.first?.url)
        let components = try #require(URLComponents(url: defaultURL, resolvingAgainstBaseURL: false))
        let items = components.queryItems ?? []
        #expect(items.isEmpty)
    }

    @Test func searchDoesNotReturnOtherRepositoriesAndReportsPartialResults() async throws {
        let client = GitHubClient(http: provider(store: store).http, token: "test")
        let route = "api.github.com/search/code"
        StubProtocol.reset([route: (200, #"{"total_count":1,"items":[{"path":"main","repository":{"full_name":"other/app"}}]}"#)])
        await #expect(throws: SourceError.self) { try await client.codeSearch(["event"], repositories: ["example/app"]) }
        StubProtocol.reset([route: (200, #"{"total_count":0,"items":[],"incomplete_results":true}"#)])
        #expect(try await client.codeSearch(["event"], repositories: ["example/app"]).partial)
    }

    @Test func currentStorefrontAndSubmissionRemainSeparate() async throws {
        var project = AskToolsTests.project(appStore: true)
        let live = provider(store: MemoryCredentialStore())
        let now = live.now()
        var listing = StoreListing(release: AppRelease(version: "2.5", state: .inReview), releaseReadAt: now)
        listing.take(["us": PublicApp(id: "demo", name: "", bundleId: "", version: "2.4")], at: now)
        func read() async throws -> JSONValue {
            let cache = RefreshCache(listings: [project.id: StoreListings(appStore: listing)])
            let result = try await AppReleaseTool().live((), project: project, provider: live, cache: cache)
            return try #require(JSONValue.parse(result.json.text))
        }
        StubProtocol.reset([:])
        let authorized = try await read()
        #expect(authorized["version"] == "2.5" && authorized["state"] == "inReview")
        #expect(authorized["storefront"]?["version"] == "2.4" && authorized["storefront"]?["fresh"] == true)
        project.appStore?.connectionId = nil
        let publicOnly = try await read()
        #expect(publicOnly["version"] == .null && publicOnly["state"] == .null && publicOnly["reviewError"] == "not_connected")
        #expect(publicOnly["storefront"]?["version"] == "2.4" && StubProtocol.seen.isEmpty)
    }

    @Test func inaccessibleRepositoriesAndMissingLinearPagesCannotReportNoChanges() async throws {
        let http = provider(store: store).http
        let client = GitHubClient(http: http, token: "test")
        let span = DateInterval(start: Date(), duration: 86_400)
        StubProtocol.reset(["api.github.com/graphql": (200, #"{"data":{"nodes":[null]}}"#)])
        await #expect(throws: SourceError.self) { try await client.changes(repositories: ["repo"], qualified: false, span: span, words: []) }
        let linear = LinearClient(http: http, token: "test")
        StubProtocol.reset(["api.linear.app/graphql": (200, #"{"data":{"done":{"nodes":[]},"filed":null}}"#)])
        let partial = try await linear.changes(teams: ["T"], span: span, words: [])
        #expect(partial.incomplete.first?.part == "filed")
        StubProtocol.reset(["api.linear.app/graphql": (200, #"{"data":{"done":null,"filed":null}}"#)])
        await #expect(throws: SourceError.self) { try await linear.changes(teams: ["T"], span: span, words: []) }
    }
}
