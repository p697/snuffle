import Foundation
import Testing
@testable import SnuffleKit

/// Answers requests from a table keyed by host and path, so a whole refresh runs without the network.
extension Data {
    /// A request body that URLSession handed over as a stream.
    init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            append(buffer, count: count)
        }
    }
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var routes: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var seen: [URLRequest] = []
    static let lock = NSLock()

    static func reset(_ routes: [String: (Int, String)]) {
        lock.withLock {
            self.routes = routes
            seen = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// The name a PostHog query was sent with, so a route can answer one query and not another.
    static func queryName(_ request: URLRequest) -> String? {
        guard let body = request.httpBodyStream.map(Data.init(reading:)) ?? request.httpBody,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return json["name"] as? String ?? (json["variables"] as? [String: Any])?["q"] as? String
    }

    override func startLoading() {
        // Routes may name the query too: "host/path?id=1&country=us".
        let key = (request.url?.host() ?? "") + (request.url?.path() ?? "") + (request.url?.query().map { "?" + $0 } ?? "")
        let name = Self.queryName(request)
        let match = Self.lock.withLock { () -> (Int, String)? in
            Self.seen.append(request)
            // A resource may refuse one bearer and accept its replacement at the same URL.
            if let bearer = request.value(forHTTPHeaderField: "Authorization"), let response = Self.routes[bearer] {
                return response
            }
            // "host/path#name" answers only the query sent with that name; "host/path" answers the rest, the longest
            // matching route first.
            let named = Self.routes.first { route in
                let parts = route.key.split(separator: "#", maxSplits: 1).map(String.init)
                return parts.count == 2 && key.hasPrefix(parts[0]) && name == parts[1]
            }
            return named?.value ?? Self.routes.filter { !$0.key.contains("#") && key.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
        }
        let (status, body) = match ?? (404, #"{"detail":"no stub"}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Live refresh", .serialized)
struct LiveProviderTests {
    let posthogAccount = UUID()
    let revenueCatAccount = UUID()

    /// A refresh of `project` as the app runs one (`DataProvider.refreshBatch`), landed in `cache`.
    func refreshed(_ live: LiveProvider, _ project: Project, metrics: Set<Metric>, cache: inout RefreshCache, at now: Date) async -> (RefreshResult, ProjectSnapshot) {
        let read = ProjectRead(project: project, metrics: metrics, previous: cache.snapshots[project.id], kept: cache.reviews[project.id] ?? [])
        for await event in live.refreshBatch([read], readings: cache.readings, now: now).events {
            if case .ready(_, let result) = event { return (result, cache.land(result, for: project)) }
        }
        preconditionFailure("Missing project result")
    }

    func provider(store: MemoryCredentialStore) -> LiveProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let http = HTTPClient(session: URLSession(configuration: configuration))
        return LiveProvider(tokens: TokenBroker(store: store, http: http), http: http, home: "ua") { ISO8601.parse("2026-11-20T01:30:00Z")! }
    }

    @Test func subscriptionHealthReadsOneChartAndPreservesMissingMeasures() async throws {
        let live = provider(store: MemoryCredentialStore([revenueCatAccount: .token(APIToken(value: "test"))]))
        let path = "api.revenuecat.com/v2/projects/proj1/charts/subscription_status"
        StubProtocol.reset([path: (200, #"{"measures":[{"display_name":"active subscriptions set to cancel"}],"values":[{"measure":0,"value":0}]}"#)])
        let result = try await SubscriptionHealthTool().live(nil, project: project, provider: live, cache: RefreshCache())
        let json = try #require(JSONValue.parse(result.json.text))
        #expect(json["cancelling"] == 0 && json["billingIssue"] == .null)
        #expect(StubProtocol.seen.count == 1)
    }

    @Test func githubReviewRequestsReadTheViewerInOneSearch() async throws {
        let route = "api.github.com/graphql#is:pr is:open archived:false review-requested:@me sort:updated-desc"
        StubProtocol.reset([route: (200, #"{"data":{"search":{"issueCount":9,"nodes":[{"__typename":"PullRequest","number":22,"title":"Fix","state":"OPEN","repository":{"nameWithOwner":"new/app"}}]}}}"#)])
        let client = GitHubClient(http: provider(store: MemoryCredentialStore()).http, token: "test")
        let read = try await client.issues(repositories: ["example"], qualified: true, words: [], state: .open, limit: 1, scope: .reviewRequested, allRepositories: true)
        #expect(read.items.map(\.ref) == ["new/app#22"])
        #expect(read.more && read.issueCount == 9 && StubProtocol.seen.count == 1)
    }

    @Test func stripeSearchReadsOnlyRequestedStatus() async throws {
        StubProtocol.reset(["api.stripe.com/v1/subscriptions/search": (200, #"{"total_count":3}"#)])
        let client = StripeClient(key: "test", http: provider(store: MemoryCredentialStore()).http)
        #expect(try await client.subscriptionCount(.pastDue) == 3)
        let url = try #require(StubProtocol.seen.first?.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(.init(name: "query", value: "status:'past_due'")))
        #expect(query.contains(.init(name: "limit", value: "1")) && StubProtocol.seen.count == 1)
    }

    @Test func appReviewStateUsesOnlyFreshAuthenticatedData() async throws {
        let project = AskToolsTests.project(appStore: true)
        let live = provider(store: MemoryCredentialStore())
        let release = AppRelease(version: "2.5", state: .inReview)
        var listing = StoreListing(version: "2.4", release: release, releaseReadAt: live.now())
        func read() async throws -> AskOutcome {
            try await AppReleaseTool().live((), project: project, provider: live, cache: RefreshCache(listings: [project.id: StoreListings(appStore: listing)]))
        }
        StubProtocol.reset([:])
        let fresh = try await read()
        #expect(fresh.json["state"] == "inReview" && fresh.json["version"] == "2.5" && StubProtocol.seen.isEmpty)
        listing.releaseReadAt = nil
        #expect(try await read().failure != nil, "An older cache without a release timestamp requires a live read")
    }

    @Test func personalLinearIssuesOnlyReadTheViewer() async throws {
        let project = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let connection = try #require(project.links(.linear).first?.connectionId)
        let token = OAuthToken(clientId: "test", accessToken: "test", refreshToken: nil, expiresAt: .distantFuture)
        let live = provider(store: MemoryCredentialStore([connection: .oauth(token)]))
        let teamPage = #"{"nodes":[{"identifier":"LUM-999","title":"Team only"}],"pageInfo":{"hasNextPage":false}}"#
        for mine in [#"[]"#, #"[{"identifier":"LUM-1","title":"Mine"}]"#] {
            let viewerPage = #"{"nodes":\#(mine),"pageInfo":{"hasNextPage":false}}"#
            StubProtocol.reset(["api.linear.app/graphql": (200, #"{"data":{"viewer":{"assignedIssues":\#(viewerPage)},"issues":\#(teamPage)}}"#)])
            let tool = IssuesTool()
            let args = try tool.arguments(ToolArguments(["scope": "mine", "source": "linear"]))
            let result = try await tool.live(args, project: project, provider: live, cache: RefreshCache())
            let json = try #require(JSONValue.parse(result.json.text))
            #expect(json["unread"] == nil && json["scope"] == "mine")
            let items = try #require(json["items"]?.items)
            #expect(items.compactMap { $0["ref"]?.string } == (mine == "[]" ? [] : ["LUM-1"]))
            #expect(StubProtocol.seen.map { $0.url?.host } == ["api.linear.app"])
        }
        #expect(throws: ToolInvalid.self) { try IssuesTool().arguments(ToolArguments(["source": "linear"])) }
    }

    @Test func linearIssuesFilterByLabelAndProject() async throws {
        let project = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let connection = try #require(project.links(.linear).first?.connectionId)
        let token = OAuthToken(clientId: "test", accessToken: "test", refreshToken: nil, expiresAt: .distantFuture)
        let live = provider(store: MemoryCredentialStore([connection: .oauth(token)]))
        StubProtocol.reset(["api.linear.app/graphql": (200, #"{"data":{"issues":{"nodes":[{"identifier":"LUM-7","title":"Crash","labels":{"nodes":[{"name":"Bug"}]}}],"pageInfo":{"hasNextPage":false}}}}"#)])
        let tool = IssuesTool()
        let args = try tool.arguments(ToolArguments(["scope": "project", "label": "bug", "linearProject": "Product 2.0", "state": "all"]))
        #expect(args.source == .linear, "a Linear project reads Linear only")
        let result = try await tool.live(args, project: project, provider: live, cache: RefreshCache())
        let json = try #require(JSONValue.parse(result.json.text))
        #expect(json["label"] == "bug" && json["items"]?.items?.first?["ref"] == "LUM-7")
        let body = try #require(StubProtocol.seen.first.flatMap { $0.httpBodyStream.map(Data.init(reading:)) ?? $0.httpBody })
        let filter = try #require(((JSONSerialization.jsonObject(with: body) as? [String: Any])?["variables"] as? [String: Any])?["filter"] as? [String: Any])
        #expect(((filter["labels"] as? [String: Any])?["some"] as? [String: Any])?["name"] as? [String: String] == ["eqIgnoreCase": "bug"])
        #expect(((filter["project"] as? [String: Any])?["name"] as? [String: String]) == ["containsIgnoreCase": "Product 2.0"])
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["scope": "project", "source": "github", "linearProject": "x"])) }
    }

    @Test func payerLookupBoundsEveryCustomerRead() async throws {
        let base = "api.revenuecat.com/v2/projects/proj1/"
        let preview = base + "audiences/actions/preview"
        let order = PayerTests().order(2.38)
        let client = provider(store: MemoryCredentialStore([revenueCatAccount: .token(APIToken(value: "test"))]))
        for (count, approximate, ids, expected) in [
            (600, false, ["a"], Payer.Lookup.tooMany),
            (1, true, ["a"], .tooMany),
            (2, false, ["a"], .tooMany),
            (0, false, [], .notFound)
        ] {
            let sample = ids.map { #"{"app_user_id":"\#($0)"}"# }.joined(separator: ",")
            StubProtocol.reset([preview: (200, #"{"stats":{"total_customers":\#(count),"is_approximate":\#(approximate)},"customer_sample":[\#(sample)]}"#)])
            #expect(try await client.payers(of: order, in: project) == expected)
            #expect(StubProtocol.seen.count == 1)
        }
        StubProtocol.reset([preview: (403, "{}")])
        #expect(try await client.payers(of: order, in: project) == .notAllowed)
        #expect(StubProtocol.seen.count == 1)

        let sample = #"{"stats":{"total_customers":2,"is_approximate":false},"customer_sample":[{"app_user_id":"a"},{"app_user_id":"b"}]}"#
        let event = #"{"items":[{"id":"e","type":"INITIAL_PURCHASE","body":{"price":2.38,"store":"PLAY_STORE","country_code":"IT","purchased_at_ms":\#(Int(order.date.timeIntervalSince1970 * 1000))}}]}"#
        var routes = [preview: (200, sample), base + "customers/a/events": (200, event),
                      base + "customers/b/events": (200, event), base + "customers/a?expand=attributes": (200, #"{"id":"a","first_seen_at":1000,"attributes":{"items":[]}}"#)]
        StubProtocol.reset(routes)
        #expect(try await client.payers(of: order, in: project) == .notFound)
        #expect(StubProtocol.seen.count == 3)
        routes[base + "customers/b/events"] = (200, #"{"items":[]}"#)
        StubProtocol.reset(routes)
        guard case .found(let payers) = try await client.payers(of: order, in: project) else {
            Issue.record("Expected one possible payer")
            return
        }
        #expect(payers.map(\.id) == ["a"])
        #expect(StubProtocol.seen.count == 4)
    }

    var project: Project {
        Project(
            name: "Pocket Ferry",
            tint: .coral,
            posthog: PostHogLink(connectionId: posthogAccount, projectId: 42, projectName: "Ferry", timeZone: "UTC"),
            revenueCat: RevenueCatLink(connectionId: revenueCatAccount, projectId: "proj1", projectName: "Ferry"),
            metrics: MetricSettings(newUsers: .event("user_signed_up"), revenue: .revenueCat, surfaces: Self.surfaces)
        )
    }

    /// An app on iOS and Android whose website visitors are watched alone, as detection finds it.
    static let surfaces = [
        ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])),
        ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"])),
        ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), role: .alone),
        ProjectSurface(id: "other", rule: .other, role: .hidden)
    ]

    /// `settings` in effect with every surface counted.
    func everySurface(_ settings: MetricSettings) -> MetricSettings {
        var settings = settings
        settings.countEverySurface()
        return settings.inEffect
    }

    var store: MemoryCredentialStore {
        MemoryCredentialStore([
            posthogAccount: .token(APIToken(host: "https://us.posthog.com", value: "phx_test")),
            revenueCatAccount: .token(APIToken(value: "sk_test"))
        ])
    }

    @Test func postHogAuthentication403RenewsOnceAndKeepsPermissionRefusals() async throws {
        let grant = OAuthToken(host: "https://us.posthog.com", clientId: PostHogOAuth.clientId,
                               accessToken: "old", refreshToken: "refresh", expiresAt: .distantFuture)
        let store = MemoryCredentialStore([posthogAccount: .oauth(grant)])
        let live = provider(store: store)
        let invalid = (403, #"{"type":"authentication_error","code":"authentication_failed","detail":"Invalid access token."}"#)
        let tokenEndpoint = "us.posthog.com/oauth/token"
        let query = "us.posthog.com/api/projects/42/query"
        let tokenResponse = (200, #"{"access_token":"new","refresh_token":"rotated","expires_in":3600}"#)
        StubProtocol.reset(["Bearer old": invalid, tokenEndpoint: tokenResponse, query: (200, #"{"results":[[1]]}"#)])
        try await live.withPostHog(posthogAccount) { client in
            let rows = try await client.query(projectId: 42, "SELECT 1", name: "diagnostic")
            #expect(rows == [[.number(1)]])
            _ = try await client.runQuery(projectId: 42, ["kind": "HogQLQuery", "query": "SELECT 1"], name: "second")
        }
        #expect(StubProtocol.seen.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer old", nil, "Bearer new", "Bearer new"])
        guard case .oauth(let saved) = try store.credential(for: posthogAccount) else { Issue.record("Missing grant"); return }
        #expect(saved.refreshToken == "rotated")

        StubProtocol.reset([query: (403, #"{"type":"permission_denied","code":"permission_denied","detail":"Missing scope"}"#)])
        await #expect(throws: SourceError.forbidden(.posthog, "Missing scope")) {
            try await live.withPostHog(posthogAccount) { try await $0.query(projectId: 42, "SELECT 1", name: "forbidden") }
        }
        #expect(StubProtocol.seen.count == 1)

        StubProtocol.reset(["Bearer new": invalid, tokenEndpoint: (400, #"{"error":"invalid_grant","error_description":"Revoked"}"#)])
        await #expect(throws: SourceError.unauthorized(.posthog)) {
            try await live.withPostHog(posthogAccount) { try await $0.get("api/projects/42/") }
        }
        #expect(StubProtocol.seen.count == 2)

        try store.save(.token(APIToken(host: grant.host, value: "old")), for: posthogAccount)
        StubProtocol.reset(["Bearer old": invalid])
        await #expect(throws: SourceError.unauthorized(.posthog)) {
            try await live.withPostHog(posthogAccount) { try await $0.get("api/projects/42/") }
        }
        #expect(StubProtocol.seen.count == 1)
    }

    @Test func listsProjectsFromEveryOrganization() async throws {
        // @me carries projects only for the current organization; the others are read separately, and one the
        // credential cannot open is skipped.
        StubProtocol.reset([
            "us.posthog.com/api/users/@me": (200, #"{"email":"me@example.com","organization":{"id":"org-a","name":"Isaac Codex","teams":[{"id":1,"name":"Isaac Codex","timezone":"UTC"}]},"organizations":[{"id":"org-a","name":"Isaac Codex"},{"id":"org-b","name":"Clawket"},{"id":"org-c","name":"Locked"}]}"#),
            "us.posthog.com/api/organizations/org-b": (200, #"{"id":"org-b","name":"Clawket","teams":[{"id":7,"name":"Clawket","timezone":"Asia/Shanghai"}],"projects":[{"id":7,"name":"Clawket","timezone":"Asia/Shanghai"}]}"#),
            "us.posthog.com/api/organizations/org-c": (403, #"{"detail":"not in scope"}"#)
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let client = PostHogClient(host: URL(string: "https://us.posthog.com")!, http: HTTPClient(session: URLSession(configuration: configuration))) { "token" }
        let account = try await client.account()
        #expect(account.email == "me@example.com")
        #expect(account.projects.map(\.name) == ["Isaac Codex", "Clawket"])
        #expect(account.projects.map(\.organizationName) == ["Isaac Codex", "Clawket"])
        #expect(account.projects.last?.timezone == "Asia/Shanghai")
        #expect(PostHogProject(id: 9, name: "Default project", timezone: nil, organizationName: "Clawket").displayName == "Clawket")
        #expect(PostHogProject(id: 9, name: "Default project", timezone: nil, organizationName: nil).displayName == "Default project")
        #expect(account.projects.first?.displayName == "Isaac Codex")
        #expect(!StubProtocol.seen.contains { $0.url?.path() == "/api/organizations/org-a/" }, "the current organization is not read twice")
    }

    @Test func aQueryCutAtPostHogsDefaultRowsFails() async throws {
        // Without its own LIMIT a HogQL query gets 100 rows and hasMore: read as the whole, the 收入 tab once showed
        // a few of a day's orders.
        StubProtocol.reset([
            "us.posthog.com/api/projects/1/query#cut": (200, #"{"results":[["2026-12-05",3]],"hasMore":true,"limit":100}"#),
            "us.posthog.com/api/projects/1/query#whole": (200, #"{"results":[["2026-12-05",25]],"hasMore":false}"#),
            "us.posthog.com/api/projects/1/query#limited": (200, #"{"results":[["2026-12-05",25]]}"#)
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let client = PostHogClient(host: URL(string: "https://us.posthog.com")!, http: HTTPClient(session: URLSession(configuration: configuration))) { "token" }
        await #expect(throws: SourceError.invalidResponse(.posthog, "cut returned only part of its rows")) {
            try await client.query(projectId: 1, "SELECT 1", name: "cut")
        }
        #expect(try await client.query(projectId: 1, "SELECT 1", name: "whole").first?.last?.int == 25)
        #expect(try await client.query(projectId: 1, "SELECT 1 LIMIT 10", name: "limited").count == 1, "a query with its own LIMIT gets no hasMore")
    }

    @Test func boardTakesDailyRevenueFromRevenueCatCharts() async throws {
        // The shape the Charts API really returns: one row per day and measure (0 = revenue, 1 = transactions).
        StubProtocol.reset([
            "api.revenuecat.com/v2/projects/proj1/charts/revenue": (200, #"{"object":"chart_data","measures":[{"display_name":"Revenue"},{"display_name":"Transactions"}],"values":[{"cohort":1795046400,"incomplete":false,"measure":0,"value":0},{"cohort":1795046400,"incomplete":false,"measure":1,"value":0},{"cohort":1795132800,"incomplete":false,"measure":0,"value":3.28},{"cohort":1795132800,"incomplete":false,"measure":1,"value":1},{"cohort":1795219200,"incomplete":true,"measure":0,"value":null},{"cohort":1795219200,"incomplete":true,"measure":1,"value":0}]}"#)
        ])
        var revenueOnly = project
        revenueOnly.posthog = nil
        let board = try await provider(store: store).board(for: revenueOnly, days: 3, total: nil)
        let clock = ProjectClock(now: ISO8601.parse("2026-11-20T01:30:00Z")!, timeZoneIdentifier: "UTC")
        #expect(board.days.map { clock.dayKey($0.day) } == ["2026-11-18", "2026-11-19", "2026-11-20"])
        #expect(board.days.map(\.revenue) == [0, 0, 3.28], "11-19 is 0, 11-20 has the 3.28 renewal, 11-21 is outside the range")
        #expect(board.days.allSatisfy { $0.new.isEmpty && $0.active.isEmpty })
        let request = try #require(StubProtocol.seen.first?.url?.absoluteString)
        #expect(request.contains("resolution=0") && request.contains("currency=USD") && request.contains("start_date=2026-11-16"))
    }

    @Test func listsPlayAppsSoNobodyTypesAPackageName() async throws {
        StubProtocol.reset([
            "playdeveloperreporting.googleapis.com/v1beta1/apps:search": (200, #"{"apps":[{"name":"apps/com.p697.clawket","packageName":"com.p697.clawket","displayName":"Clawket"},{"name":"apps/com.example.atlas","packageName":"com.example.atlas"}]}"#)
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let client = GooglePlayClient(http: HTTPClient(session: URLSession(configuration: configuration))) { "token" }
        let apps = try await client.apps()
        #expect(apps == [
            GooglePlayApp(packageName: "com.p697.clawket", displayName: "Clawket"),
            GooglePlayApp(packageName: "com.example.atlas", displayName: "com.example.atlas")
        ], "sorted by name; a missing name falls back to the package name")
        #expect(StubProtocol.seen.first?.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        let authorize = GoogleOAuth.authorizeURL(clientId: "1-a.apps.googleusercontent.com", pkce: PKCE())
        #expect(authorize.absoluteString.contains("playdeveloperreporting"))
        let prompt = URLComponents(url: authorize, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "prompt" }?.value
        #expect(prompt == "select_account consent", "the chooser lets another Google account be added")
    }

    @Test func readsPlayVitalsOnceAnHourWithoutTouchingReviews() async throws {
        let google = UUID()
        let store = MemoryCredentialStore([google: .oauth(OAuthToken(clientId: "c", accessToken: "ya29", refreshToken: "r", expiresAt: .distantFuture))])
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(connectionId: google, packageName: "com.example.atlas"))
        let reporting = "playdeveloperreporting.googleapis.com/v1beta1/apps/com.example.atlas/"
        let reviews = "androidpublisher.googleapis.com/androidpublisher/v3/applications/com.example.atlas/reviews"
        let review = #"{"reviews":[{"reviewId":"g1","comments":[{"userComment":{"text":"Crashes on start","lastModified":{"seconds":"1795100000"},"starRating":1}}]}]}"#
        StubProtocol.reset([
            reviews: (200, review),
            reporting + "crashRateMetricSet": (200, #"{"freshnessInfo":{"freshnesses":[{"aggregationPeriod":"DAILY","latestEndTime":{"year":2026,"month":11,"day":19,"timeZone":{"id":"America/Los_Angeles"}}}]}}"#),
            reporting + "crashRateMetricSet:query": (200, #"{"rows":[{"metrics":[{"metric":"userPerceivedCrashRate28dUserWeighted","decimalValue":{"value":"0.0127"}}]}]}"#),
            // Too few people for an ANR rate: Google has posted no day.
            reporting + "anrRateMetricSet": (200, #"{"freshnessInfo":{"freshnesses":[]}}"#)
        ])
        let metrics: Set<Metric> = [.crashRate, .anrRate, .reviewsToAnswer]
        let now = ISO8601.parse("2026-11-20T01:30:00Z")!
        var cache = RefreshCache()
        let (first, snapshot) = await refreshed(provider(store: store), atlas, metrics: metrics, cache: &cache, at: now)
        #expect(snapshot[.crashRate] == 0.0127)
        #expect(snapshot[.anrRate] == nil)
        #expect(cache.readings.links["googlePlay:com.example.atlas"]?.keys.sorted() == ["anr_rate", "crash_rate"], "one with nothing to show waits for its hour too")
        #expect(first.reviews[.googlePlay]?.map(\.storeId) == ["g1"])
        let query = try #require(StubProtocol.seen.first { $0.url?.path().hasSuffix(":query") == true })
        let body = try #require(JSONSerialization.jsonObject(with: query.httpBodyStream.map(Data.init(reading:)) ?? query.httpBody ?? Data()) as? [String: Any])
        let timeline = try #require(body["timelineSpec"] as? [String: Any])
        #expect(body["metrics"] as? [String] == ["userPerceivedCrashRate28dUserWeighted"])
        #expect((timeline["startTime"] as? [String: Any])?["day"] as? Int == 18 && (timeline["endTime"] as? [String: Any])?["day"] as? Int == 19)
        #expect(query.value(forHTTPHeaderField: "Authorization") == "Bearer ya29")

        // Ten minutes on: reviews again, vitals not, even the one with nothing to show.
        StubProtocol.reset([reviews: (200, review)])
        let (_, second) = await refreshed(provider(store: store), atlas, metrics: metrics, cache: &cache, at: now.addingTimeInterval(600))
        #expect(!StubProtocol.seen.contains { $0.url?.host() == "playdeveloperreporting.googleapis.com" })
        #expect(second[.crashRate] == 0.0127)
        #expect(NumberPlan(projects: [(atlas, metrics)], store: cache.readings, now: now.addingTimeInterval(3600)).requests.count == 1, "read again once the hour is up")

        // Vitals that fail never cost the reviews, keep the rates kept, and are tried again on the next refresh.
        StubProtocol.reset([reviews: (200, review), reporting: (403, #"{"error":{"message":"The caller does not have permission"}}"#)])
        let later = now.addingTimeInterval(3600)
        let (failed, kept) = await refreshed(provider(store: store), atlas, metrics: metrics, cache: &cache, at: later)
        #expect(failed.reviews[.googlePlay]?.count == 1)
        #expect(kept.reviewsToAnswer == 1)
        #expect(kept.failures.map(\.connector) == [.googlePlay])
        #expect(kept[.crashRate] == 0.0127)
        #expect(NumberPlan(projects: [(atlas, metrics)], store: cache.readings, now: later.addingTimeInterval(60)).requests.count == 1)
    }

    @Test func olderPlayReviewsAreLookedUpSoRepliesAndDeletionsShow() async throws {
        let google = UUID()
        let store = MemoryCredentialStore([google: .oauth(OAuthToken(clientId: "c", accessToken: "ya29", refreshToken: "r", expiresAt: .distantFuture))])
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(connectionId: google, packageName: "com.example.atlas"))
        let now = ISO8601.parse("2026-11-20T01:30:00Z")!
        func old(_ id: String, checkedHoursAgo: Double? = nil) -> Review {
            Review(storeId: id, platform: .googlePlay, projectId: atlas.id, rating: 2, body: id, createdAt: now.addingTimeInterval(-20 * 86_400),
                   checkedAt: checkedHoursAgo.map { now.addingTimeInterval(-$0 * 3600) })
        }
        let reviews = "androidpublisher.googleapis.com/androidpublisher/v3/applications/com.example.atlas/reviews"
        StubProtocol.reset([
            reviews: (200, #"{"reviews":[{"reviewId":"new","comments":[{"userComment":{"text":"New","lastModified":{"seconds":"1795600000"},"starRating":4}}]}]}"#),
            // Answered in Play Console since; its writer deleted the other.
            reviews + "/answered": (200, #"{"reviewId":"answered","comments":[{"userComment":{"text":"answered","lastModified":{"seconds":"1793900000"},"starRating":2}},{"developerComment":{"text":"Fixed","lastModified":{"seconds":"1795000000"}}}]}"#),
            reviews + "/deleted": (404, #"{"error":{"code":404,"message":"Review not found"}}"#)
        ])
        let kept = [old("answered"), old("deleted"), old("checkedToday", checkedHoursAgo: 2)]
        var cache = RefreshCache(reviews: [atlas.id: kept])
        let result = await provider(store: store).refresh(atlas, metrics: [.reviewsToAnswer], previous: nil, kept: kept)
        #expect(!StubProtocol.seen.contains { $0.url?.path().hasSuffix("/checkedToday") == true }, "looked up today already")
        #expect(result.deletedReviews == ["deleted"])
        let answered = try #require(result.reviews[.googlePlay]?.first { $0.storeId == "answered" })
        #expect(answered.reply?.text == "Fixed" && answered.checkedAt == now)

        let snapshot = cache.land(result, for: atlas)
        #expect(Set(cache.reviews[atlas.id]!.map(\.storeId)) == ["new", "answered", "checkedToday"])
        #expect(snapshot.reviewsToAnswer == 2, "new and checkedToday")
    }

    @Test func combinesSourcesIntoOneSnapshot() async throws {
        let days = (0..<14).map { String($0 * 10) }.joined(separator: ",")
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_counts": (200, #"{"results":[[17,5]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_today": (200, #"{"results":[[50,54,2,900]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_days": (200, #"{"results":[[531,440,\#(days)]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_traffic_hourly": (200, #"{"results":[]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_traffic_sign_ups": (200, #"{"results":[]}"#),
            // Today, 5 days back (in the week), 10 (the week before), 19 (in the month) and 41 (the month before).
            "api.revenuecat.com/v2/projects/proj1/charts/revenue": (200, #"{"object":"chart_data","measures":[{"display_name":"Revenue"},{"display_name":"Transactions"}],"values":[{"cohort":1791590400,"incomplete":false,"measure":0,"value":7},{"cohort":1791590400,"incomplete":false,"measure":1,"value":1},{"cohort":1793491200,"incomplete":false,"measure":0,"value":5},{"cohort":1793491200,"incomplete":false,"measure":1,"value":1},{"cohort":1794268800,"incomplete":false,"measure":0,"value":4},{"cohort":1794268800,"incomplete":false,"measure":1,"value":1},{"cohort":1794700800,"incomplete":false,"measure":0,"value":10},{"cohort":1794700800,"incomplete":false,"measure":1,"value":2},{"cohort":1795132800,"incomplete":false,"measure":0,"value":3.5},{"cohort":1795132800,"incomplete":false,"measure":1,"value":1}]}"#)
        ])
        // Without a row per surface: one scan of the project's days.
        var project = project
        project.card.split = false
        let result = await provider(store: store).refresh(project, metrics: [.newUsers, .revenue, .activeToday, .activeWeek], previous: nil)
        #expect(result.snapshot.newUsers == 17)
        #expect(result.snapshot.hourlyReadAt == nil, "nothing hourly was asked for")
        #expect(result.snapshot.previous[.newUsers] == 5)
        #expect(result.snapshot[.activeToday] == 50 && result.snapshot.previous[.activeToday] == 54)
        #expect(result.snapshot[.activeWeek] == 531 && result.snapshot.previous[.activeWeek] == 440)
        #expect(result.snapshot.online == 2 && result.snapshot[.pageviews] == 900)
        #expect(result.snapshot.dailyActive == (0..<14).map { $0 * 10 })
        #expect(result.snapshot.revenue == 3.5)
        #expect(result.snapshot[.revenueWeek] == 13.5 && result.snapshot.previous[.revenueWeek] == 4)
        #expect(result.snapshot[.revenueMonth] == 22.5 && result.snapshot.previous[.revenueMonth] == 7)
        #expect(result.snapshot.orders == 1 && result.snapshot[.ordersWeek] == 3 && result.snapshot[.ordersMonth] == 5)
        #expect(result.snapshot.revenueSource == .revenueCat)
        #expect(result.snapshot.failures.isEmpty)
        #expect(result.reviews.isEmpty)
        let revenueCall = try #require(StubProtocol.seen.first { $0.url?.host() == "api.revenuecat.com" })
        #expect(revenueCall.value(forHTTPHeaderField: "Authorization") == "Bearer sk_test")
        #expect(revenueCall.url?.query()?.contains("start_date=2026-09-22&end_date=2026-11-20") == true, "one call for 60 days")
    }

    /// A project counted by its own activity event still has its page views by day: 7 days of PV are their own sum
    /// set against the 7 before, never today's PV.
    @Test func aWeeksPageViewsAreReadBesideACustomActivityEvent() async throws {
        let uv = (0..<14).map { String($0 + 1) }.joined(separator: ",")
        let pv = (0..<14).map { String($0 * 10) }.joined(separator: ",")
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_counts": (200, #"{"results":[[17,5,100,80,23,18]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_today": (200, #"{"results":[[50,54,2,211,60,180,400,45,320]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_days": (200, #"{"results":[[231,344,\#(uv),60,48,\#(pv)]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_traffic_hourly": (200, #"{"results":[]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_traffic_sign_ups": (200, #"{"results":[]}"#),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[]}"#)
        ])
        var project = project
        project.revenueCat = nil
        project.metrics.revenue = .none
        project.metrics.activityEvent = "app_opened"
        project.card.split = false
        let result = await provider(store: store).refresh(project, metrics: [.activeToday, .pageviews], previous: nil)
        #expect(result.snapshot.failures.isEmpty)
        let rolling = try #require(result.snapshot.traffic?.rollingDay)
        #expect(rolling.active == RollingPair(60, previous: 45))
        #expect(rolling.visits == RollingPair(400, previous: 320))
        #expect(rolling.newUsers == RollingPair(23, previous: 18))
        #expect(result.snapshot[.newUsers] == 17)
        let week = try #require(result.snapshot.traffic?.week.pv)
        #expect(week.total == 700 && week.previousTotal == 210, "70…130 against 0…60, not today's 211")
        #expect(week.points == (7..<14).map { $0 * 10 })
        #expect(result.snapshot.traffic?.today.pv.total == 211)
        let sent = try #require(StubProtocol.seen.first { StubProtocol.queryName($0) == "snuffle_people_days" })
        let body = try #require(sent.httpBodyStream.map(Data.init(reading:)) ?? sent.httpBody)
        #expect(String(decoding: body, as: UTF8.self).contains("(event = 'app_opened' OR event IN ('$pageview', '$screen'))"))
    }

    @Test func hourlyNumbersReadUnderOtherScopeAreReadAgain() async {
        StubProtocol.reset(["us.posthog.com/api/projects/42/query": (200, #"{"results":[[3,40,120,800]]}"#)])
        let scoped = project
        let now = ISO8601.parse("2026-11-20T01:30:00Z")!
        let queries = { StubProtocol.seen.filter { $0.url?.path().contains("/query") == true }.count }
        func previous(_ countedAs: MetricSettings?) -> ProjectSnapshot {
            ProjectSnapshot(projectId: scoped.id, fetchedAt: now, dayStart: now, values: [.activeMonth: 1233], hourlyReadAt: now.addingTimeInterval(-600), countedAs: countedAs)
        }

        // Read ten minutes ago under the same scope: the monthly number is kept until the hour is up.
        let kept = await provider(store: store).refresh(scoped, metrics: [.activeMonth], previous: previous(scoped.metrics.inEffect))
        #expect(queries() == 5, "today's counts, people, hourly traffic and sign-ups only")
        #expect(kept.snapshot.countedAs == scoped.metrics.inEffect)
        #expect(kept.snapshot.fillingGaps(from: previous(scoped.metrics.inEffect))[.activeMonth] == 1233)

        // Read under other scope, or before scopes were recorded: read again now, and never carried over.
        for other in [nil, everySurface(scoped.metrics)] {
            StubProtocol.reset(["us.posthog.com/api/projects/42/query": (200, #"{"results":[[3,40,120,800]]}"#)])
            let reread = await provider(store: store).refresh(scoped, metrics: [.activeMonth], previous: previous(other))
            #expect(queries() == 6, "and the month")
            #expect(reread.snapshot.fillingGaps(from: previous(other))[.activeMonth] != 1233)
        }
    }

    @Test func totalUsersReadsHistoryOnceThenAddsTheNewDays() async throws {
        let scoped = project
        let now = ISO8601.parse("2026-11-20T01:30:00Z")!
        let today = ProjectClock(now: now, timeZoneIdentifier: "UTC").todayStart
        let names = { StubProtocol.seen.compactMap(StubProtocol.queryName) }
        let firstSeen = #"{"results":[["ios",5,3,40,30,10,7],["android",2,1,20,10,4,6]]}"#

        // First time: everyone before today by platform, and the people new today on top.
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_tally": (200, #"{"results":[["ios",600],["android",300]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_first_seen": (200, firstSeen),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[[]]}"#)
        ])
        let first = await provider(store: store).refresh(scoped, metrics: [.totalUsers], previous: nil)
        #expect(names().contains("snuffle_tally"))
        #expect(first.snapshot.userTally == UserTally(byPlatform: ["ios": 600, "android": 300], before: today))
        #expect(first.snapshot[.totalUsers] == 907)
        #expect(first.snapshot.traffic?.rollingDay?.firstUsers == 14)
        #expect(first.snapshot.traffic?.rollingDay?.newUsers == nil, "no registration count was returned")
        #expect(first.snapshot.previous[.totalUsers] == 900, "the total set against itself before today")
        #expect(first.snapshot.platforms == [PlatformCount(name: "ios", count: 605), PlatformCount(name: "android", count: 302)])

        // Two days later: no history scan; the settled days move the tally, and today adds on top.
        let earlier = ProjectSnapshot(projectId: scoped.id, fetchedAt: now, dayStart: today, values: [.totalUsers: 1000],
                                      countedAs: scoped.metrics.inEffect,
                                      userTally: UserTally(byPlatform: ["ios": 700, "android": 300], before: today.addingTimeInterval(-2 * 86_400)))
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_tally_move": (200, #"{"results":[["ios",20],["android",10]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_first_seen": (200, firstSeen),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[[]]}"#)
        ])
        let next = await provider(store: store).refresh(scoped, metrics: [.totalUsers], previous: earlier)
        #expect(!names().contains("snuffle_tally"))
        #expect(next.snapshot.userTally == UserTally(byPlatform: ["ios": 720, "android": 310], before: today))
        #expect(next.snapshot[.totalUsers] == 1037)

        // Later the same day: the tally is current, so only today's first-timers are read.
        StubProtocol.reset(["us.posthog.com/api/projects/42/query#snuffle_first_seen": (200, firstSeen), "us.posthog.com/api/projects/42/query": (200, #"{"results":[[]]}"#)])
        let same = await provider(store: store).refresh(scoped, metrics: [.totalUsers], previous: next.snapshot)
        #expect(!names().contains { $0.hasPrefix("snuffle_tally") })
        #expect(same.snapshot[.totalUsers] == 1037)

        // A tally kept under another scope is not used: the history is read again.
        var other = earlier
        other.countedAs = everySurface(scoped.metrics)
        StubProtocol.reset(["us.posthog.com/api/projects/42/query": (200, #"{"results":[[]]}"#)])
        _ = await provider(store: store).refresh(scoped, metrics: [.totalUsers], previous: other)
        #expect(names().contains("snuffle_tally"))
    }

    @Test func firstSeenProjectsCountNewUsersFromFirstUse() async throws {
        var seen = project
        seen.metrics = MetricSettings(newUsers: .firstSeen, revenue: .none, surfaces: Self.surfaces)
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_first_seen": (200, #"{"results":[["ios",5,3,40,30,10,7],["android",2,1,20,10,4,6]]}"#),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[[]]}"#)
        ])
        let result = await provider(store: store).refresh(seen, metrics: [.newUsers, .newWeek], previous: nil)
        #expect(result.snapshot.newUsers == 7 && result.snapshot.previous[.newUsers] == 4)
        #expect(result.snapshot.traffic?.rollingDay?.newUsers == RollingPair(14, previous: 13))
        #expect(result.snapshot.traffic?.rollingDay?.firstUsers == 14)
        #expect(result.snapshot[.newWeek] == 60 && result.snapshot.previous[.newWeek] == 40)
        #expect(!StubProtocol.seen.compactMap(StubProtocol.queryName).contains("snuffle_counts"), "nothing is event-based")
    }

    @Test func oneFailingSourceDoesNotBlankTheRest() async {
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[[18,5,1,3]]}"#),
            "api.revenuecat.com": (403, #"{"type":"authorization_error","message":"Missing permission charts_metrics:overview:read"}"#)
        ])
        let result = await provider(store: store).refresh(project, metrics: [.newUsers, .revenue], previous: nil)
        #expect(result.snapshot.newUsers == 18)
        #expect(result.snapshot.revenue == nil)
        #expect(result.snapshot.failures == [SourceFailure(connector: .revenueCat, message: SourceError.forbidden(.revenueCat, "Missing permission charts_metrics:overview:read").localizedDescription, kind: .forbidden)])
    }

    @Test func missingCredentialIsReportedPerSource() async {
        StubProtocol.reset([:])
        let result = await provider(store: MemoryCredentialStore()).refresh(project, metrics: [.newUsers, .revenue], previous: nil)
        #expect(Set(result.snapshot.failures.map(\.connector)) == [.posthog, .revenueCat])
        #expect(result.snapshot.failures.first { $0.connector == .posthog }?.message == SourceError.missingCredential(.posthog).localizedDescription)
    }

    @Test func onlyADashboardCountingTheWholeProductIsFollowed() async throws {
        let chart = #"{"tiles":[{"layouts":{"sm":{"x":0,"y":0}},"insight":{"id":5,"name":"Active installations","query":{"kind":"InsightVizNode","source":{"kind":"TrendsQuery","series":[{"kind":"EventsNode","math":"dau","event":"app_opened"}],"properties":[{"key":"properties.client_app = 'codex_mobile'","type":"hogql"}]}}}}]}"#
        func routes(iosKept: Int) -> [String: (Int, String)] {
            [
                "us.posthog.com/api/projects/42/": (200, #"{"timezone":"UTC","primary_dashboard":9,"app_urls":["https://codex.example"]}"#),
                "us.posthog.com/api/projects/42/dashboards/?": (200, #"{"results":[{"id":9,"name":"Launch"},{"id":10,"name":"Web"}]}"#),
                "us.posthog.com/api/projects/42/dashboards/9": (200, chart),
                "us.posthog.com/api/projects/42/query#snuffle_counting_reach": (200, #"{"results":[["app","posthog-react-native","Android","",900,880],["app","posthog-react-native","iOS","",300,\#(iosKept)],["web","codex.example","","false",600,0]]}"#)
            ]
        }
        // A dashboard that keeps nobody on iOS: the total would leave the iOS app out.
        StubProtocol.reset(routes(iosKept: 0))
        #expect(try await provider(store: store).dashboardCounting(for: project) == nil)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_counting_reach"])
        // The apps' dashboard: the website's readers are only watched alone.
        StubProtocol.reset(routes(iosKept: 290))
        #expect(try await provider(store: store).dashboardCounting(for: project)?.activityEvent == "app_opened")
    }

    @Test func dashboardsAreReadFromCacheAndAChartRunsWhenAsked() async throws {
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/dashboards/9": (200, #"{"tiles":[{"layouts":{"sm":{"x":0,"y":0}},"insight":{"id":5,"name":"Active","last_refresh":"2026-11-20T01:00:00Z","result":[{"label":"Active","data":[],"aggregated_value":12}],"query":{"kind":"InsightVizNode","source":{"kind":"TrendsQuery","series":[],"trendsFilter":{"display":"BoldNumber"}}}}}]}"#),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[{"label":"Active","data":[],"aggregated_value":13}],"last_refresh":"2026-11-20T01:30:00Z","is_cached":false}"#)
        ])
        let live = provider(store: store)
        let detail = try await live.dashboard(DashboardRef(id: 9, name: "Launch"), for: project)
        #expect(StubProtocol.seen.first?.url?.query() == "refresh=force_cache", "reading a dashboard never computes")
        #expect(detail.cachedResult(for: detail.tiles[0])?.series.first?.total == 12)
        #expect(detail.cachedResult(for: detail.tiles[0])?.fetchedAt == ISO8601.parse("2026-11-20T01:00:00Z"))

        let fresh = try await live.run(detail.tiles[0], for: project)
        #expect(fresh.series.first?.total == 13)
        let request = try #require(StubProtocol.seen.last)
        let body = try #require(request.httpBodyStream.map(Data.init(reading:)) ?? request.httpBody)
        #expect(try JSONDecoder().decode(JSONValue.self, from: body)["query"]?["kind"]?.string == "TrendsQuery")
    }

    @Test func aChartOnTheCardRunsOnceForItsNumberAndItsSurfaceRow() async throws {
        let days = (7...20).map { "\"2026-11-\($0)\"" }.joined(separator: ",")
        let values = (1...14).map(String.init).joined(separator: ",")
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_insight": (200, #"{"results":[{"label":"DAU","data":[\#(values)],"days":[\#(days)],"count":105}],"last_refresh":"2026-11-20T01:30:00Z"}"#),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[]}"#)
        ])
        let tile = InsightTile(id: 5, name: "Mobile DAU", kind: .trends, display: "ActionsLineGraph", query: JSONValue.object(["kind": .string("TrendsQuery"), "interval": .string("day")]), dashboard: DashboardRef(id: 9, name: "Mobile"))
        var charted = project
        charted.revenueCat = nil
        charted.metrics.surfaces = [
            ProjectSurface(id: "web", rule: .web(hosts: [], visitors: false)),
            ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"]), chart: 5),
            ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"]))
        ]
        charted.cardCharts = [tile]
        let number = ChartNumber(tile: 5, pick: .latest, name: "移动端活跃", format: .number, source: "Mobile › Mobile DAU")
        let result = await provider(store: store).refresh(charted, metrics: [.chart(number)], previous: nil)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName).filter { $0 == "snuffle_insight" }.count == 1)
        #expect(result.snapshot[.chart(number)] == 14 && result.snapshot.previous[.chart(number)] == 13)
        #expect(result.snapshot.surfaces.first { $0.id == "ios" }?.board == Array(1...14))
        #expect(result.snapshot.surfaces.first { $0.id == "android" }?.board == nil)

        // Surfaces whose days could not be read get no row of the chart's alone, so the last ones are kept.
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_insight": (200, #"{"results":[{"label":"DAU","data":[\#(values)],"days":[\#(days)],"count":105}]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_days_by_surface": (500, "{}"),
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[]}"#)
        ])
        let failed = await provider(store: store).refresh(charted, metrics: [.chart(number)], previous: nil)
        #expect(failed.snapshot[.chart(number)] == 14)
        #expect(failed.snapshot.surfaces.isEmpty)
    }

    @Test func aSurfacesOwnNumbersComeWithItsRow() async throws {
        let days = (0..<14).map(String.init).joined(separator: ",")
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query#snuffle_counts": (200, #"{"results":[[0,0]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_today": (200, #"{"results":[[50,54,2,900]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_people_days_by_surface": (200, #"{"results":[["ios","","u",300,200,\#(days)],["android","","u",250,240,\#(days)],["visitors","","a",90,60,\#(days)],["","","u",531,440,\#(days)],["","","a",90,60,\#(days)],["","","",600,480,\#(days)]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_first_seen": (200, #"{"results":[["ios",3,1,10,8],["android",2,1,5,5]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_tally": (200, #"{"results":[["ios",1000],["android",500]]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_traffic_hourly": (200, #"{"results":[]}"#),
            "us.posthog.com/api/projects/42/query#snuffle_traffic_sign_ups": (200, #"{"results":[]}"#)
        ])
        var project = project
        project.revenueCat = nil
        project.metrics.revenue = .none
        project.card.split = false
        let visitors = Metric.surface("visitors", .week)
        let ios = Metric.surface("ios", .total)
        let result = await provider(store: store).refresh(project, metrics: [.totalUsers, .activeWeek, visitors, ios], previous: nil)
        #expect(result.snapshot.failures.isEmpty)
        #expect(result.snapshot[.activeWeek] == 531, "the users' total leaves the visitors out")
        #expect(result.snapshot[visitors] == 90 && result.snapshot.previous[visitors] == 60)
        #expect(result.snapshot[ios] == 1003 && result.snapshot.previous[ios] == 1000)
        #expect(result.snapshot[.totalUsers] == 1505)
    }

    @Test func aRefreshReadsThePostHogProjectsZoneAndCurrency() async {
        StubProtocol.reset([
            "us.posthog.com/api/projects/42/query": (200, #"{"results":[[18,5,1,3]]}"#),
            "us.posthog.com/api/projects/42/": (200, #"{"timezone":"Asia/Shanghai","week_start_day":1,"base_currency":"EUR"}"#)
        ])
        var posthogOnly = project
        posthogOnly.revenueCat = nil
        let result = await provider(store: store).refresh(posthogOnly, metrics: [.newUsers], previous: nil)
        #expect(result.posthogTimeZone == "Asia/Shanghai")
        #expect(result.posthogCurrency == "EUR")
    }
}
