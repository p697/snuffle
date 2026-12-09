import Foundation
import Synchronization
import Testing
@testable import SnuffleKit

/// Count transfers at the URLSession boundary, including nested connector reads.
private final class RefreshProtocol: URLProtocol, @unchecked Sendable {
    struct Traffic {
        var active: [URL: Int] = [:]
        var peak = 0
        var queryPeak = 0
        var requests = 0
        var vitals = 0
    }
    static let traffic = Mutex(Traffic())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let vital = url.host == "playdeveloperreporting.googleapis.com"
        Self.traffic.withLock {
            $0.requests += 1
            $0.active[url, default: 0] += 1
            $0.peak = max($0.peak, $0.active.values.reduce(0, +))
            if url.lastPathComponent == "query" { $0.queryPeak = max($0.queryPeak, $0.active[url]!) }
            if vital { $0.vitals += 1 }
        }
        // One slow app on a shared Play connection. The other apps should finish and refill the queue.
        let delay = vital && url.path.contains("/app0/") ? 0.6 : 0.04
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            Self.traffic.withLock { $0.active[url, default: 0] -= 1 }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            let data = Data(#"{"results":[[]],"reviews":[],"freshnessInfo":{"freshnesses":[]},"timezone":"UTC"}"#.utf8)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite("Refresh scheduling", .serialized)
struct RefreshQueueTests {
    let posthog = UUID()
    let google = UUID()
    let now = Date()

    var provider: LiveProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefreshProtocol.self]
        let http = HTTPClient(session: URLSession(configuration: config))
        let store = MemoryCredentialStore([
            posthog: .token(APIToken(host: "https://us.posthog.com", value: "test")),
            google: .oauth(OAuthToken(clientId: "c", accessToken: "test", refreshToken: "r", expiresAt: .distantFuture))
        ])
        return LiveProvider(tokens: TokenBroker(store: store, http: http), http: http) { now }
    }

    func project(_ index: Int) -> ProjectRead {
        let project = Project(
            name: "App", tint: .ink,
            posthog: PostHogLink(connectionId: posthog, projectId: index + 1, projectName: "App", timeZone: "UTC"),
            googlePlay: GooglePlayLink(connectionId: google, packageName: "app\(index)"),
            metrics: MetricSettings(newUsers: .event("signup"), revenue: .none, surfaces: [])
        )
        return ProjectRead(project: project, metrics: [.totalUsers, .activeMonth, .crashRate])
    }

    @Test(arguments: [1, 3, 10])
    func rollsForwardWithoutWaitingForSlowStore(_ count: Int) async {
        RefreshProtocol.traffic.withLock { $0 = .init() }
        let reads = (0..<count).map(project)
        let batch = provider.refreshBatch(reads, readings: ReadingStore(), now: now)
        var active = Set<Int>()
        var started: [Int] = []
        var finished: [Int] = []
        for await event in batch.events {
            switch event {
            case .started(let index):
                started.append(index)
                active.insert(index)
                #expect(active.count <= 3)
                if index == 3 { #expect(active.contains(0)) }
            case .ready(let index, let result):
                #expect(active.remove(index) != nil)
                #expect(result.snapshot.failures.isEmpty)
                #expect(result.numbers?.outcomes.first?.values != nil)
                finished.append(index)
            }
        }
        #expect(started == Array(0..<count))
        #expect(finished.sorted() == started)
        if count > 1 { #expect(finished.first != 0) }
        let traffic = RefreshProtocol.traffic.withLock { $0 }
        #expect(traffic.peak <= 8)
        #expect(traffic.queryPeak <= 3)
        #expect(traffic.vitals == count)
        #expect(traffic.requests == 10 * count)
    }

    @Test func reusesReadsForDuplicatesAndStoreDetailsButNotAcrossRounds() async throws {
        let live = provider
        let reads = (0..<4).map { _ in project(1) }
        for _ in 0..<2 {
            RefreshProtocol.traffic.withLock { $0 = .init() }
            let batch = live.refreshBatch(reads, readings: ReadingStore(), now: now)
            var finished = 0
            for await event in batch.events {
                if case .ready = event { finished += 1 }
            }
            #expect(finished == 4)
            #expect(RefreshProtocol.traffic.withLock { $0.requests } == 10)
            // The listing also wants ANR. Only the missing metric needs another request.
            let client = GooglePlayClient(http: live.http) { "test" }
            _ = try await RefreshNetwork.$current.withValue(batch.network) {
                try await client.vitals(packageName: "app1", metrics: [.crashRate, .anrRate])
            }
            #expect(RefreshProtocol.traffic.withLock { $0.vitals } == 2)
            let other = GooglePlayClient(http: live.http) { "another credential" }
            _ = try await RefreshNetwork.$current.withValue(batch.network) {
                try await other.vitals(packageName: "app1", metrics: [.crashRate])
            }
            #expect(RefreshProtocol.traffic.withLock { $0.vitals } == 3)
        }
    }

    @Test func separatesAccountOnlyAndBatchedProjectNumbers() async throws {
        let demo = DemoProvider(world: nil, latency: .zero) { _ in }
        let github = Connection(connector: .github, title: "Code", subtitle: "")
        let linear = Connection(connector: .linear, title: "Work", subtitle: "")
        var reads = (0..<3).map { ProjectRead(project: Project(name: String($0), tint: .ink), metrics: []) }
        for index in 1...2 {
            reads[index].project.links.append(SourceLink(connector: .github, connectionId: github.id, resourceId: String(index), name: "Repo"))
            reads[index].metrics.insert(.reading(GitHubConnector.openIssues))
        }
        let batch = demo.refreshBatch(reads, personal: [github, linear], readings: ReadingStore(), now: now)
        var personalCount = 0
        for await event in batch.events {
            guard case .ready(let index, let result) = event else { continue }
            if index == 0 {
                #expect(result.numbers == nil)
                continue
            }
            let outcome = try #require(result.numbers?.outcomes.first)
            #expect(outcome.request.links.keys.map(\.resourceId) == [String(index)])
            #expect(outcome.values?.links.count == 2)
            if !outcome.request.personal.isEmpty { personalCount += 1 }
        }
        #expect(personalCount == 1)
        let account = try #require(batch.personal)
        let result = await account.value
        #expect(result.outcomes.map(\.request.connector) == [.linear])
    }

    @Test func cancelReleasesQueuedAndActiveTransfers() async throws {
        let queue = RefreshQueue()
        let group = Task {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<20 {
                    group.addTask {
                        try? await queue.transfer(lane: nil, background: false) {
                            try await Task.sleep(for: .seconds(10))
                        }
                    }
                }
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        group.cancel()
        await group.value
        let value = try await queue.transfer(lane: nil, background: false) { 1 }
        #expect(value == 1)
    }
}
