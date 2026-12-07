import Foundation
import Testing
@testable import SnuffleKit

/// Connector numbers (`NumberSpec`), the plan that reads each connection once (`NumberPlan`) and the readings kept
/// between refreshes (`ReadingStore`).
struct NumberTests {
    private let google = UUID()
    private let now = ISO8601.parse("2026-12-04T09:00:00Z")!

    private func play(_ package: String, through connection: UUID? = nil) -> GooglePlayLink {
        GooglePlayLink(connectionId: connection ?? google, packageName: package)
    }

    @Test func everyNumberIsRegisteredOnceByItsConnector() {
        let ids = Connectors.numbers.map(\.id)
        #expect(Set(ids).count == ids.count)
        for reader in Connectors.readers {
            #expect(!reader.numbers.isEmpty)
            for spec in reader.numbers {
                #expect(spec.connector == reader.id)
                #expect(Connectors.number(spec.id)?.connector == reader.id)
                #expect(!spec.title.isEmpty)
                #expect(Metric.fixed.allSatisfy { $0.id != spec.id }, "never the id of one of Snuffle's own")
            }
        }
        #expect(Connectors.number("fromANewerBuild") == nil && Metric(id: "fromANewerBuild") == nil)
    }

    /// Card layouts and widgets saved before connectors read these by id.
    @Test func storeNumbersKeepTheirIds() throws {
        #expect([Metric.rating, .crashRate, .anrRate].map(\.id) == ["app_store_rating", "crash_rate", "anr_rate"])
        for metric in [Metric.rating, .crashRate, .anrRate] { #expect(Metric(id: metric.id) == metric) }
        let saved = #"{"big":["app_store_rating"],"rows":[["crash_rate","anr_rate"]],"trend":true,"split":true,"v":2}"#
        let layout = try JSONDecoder().decode(CardLayout.self, from: Data(saved.utf8))
        #expect(layout.metrics == [.rating, .crashRate, .anrRate])
        #expect(Metric.crashRate.isRate && Metric.crashRate.threshold == 0.0109 && Metric.crashRate.reference == .threshold)
        #expect(Metric.crashRate.isHourly && Metric.rating.isHourly && Metric.crashRate.rise == .ignore)
        #expect(Metric.crashRate.format(0.0127) == Format.rate(0.0127) && Metric.rating.format(4.25) == Format.rating(4.25))
        #expect(Array(Metric.library.drop { $0 != .rating }.prefix(3)) == [.rating, .crashRate, .anrRate], "after the fixed numbers, in registry order")
        #expect(Metric.offered(by: .googlePlay) == [.reviewsToAnswer, .crashRate, .anrRate])
        #expect(Metric.offered(by: .revenueCat).contains(.mrr) && Metric.offered(by: .revenueCat).contains(.revenue))
        #expect(!Metric.offered(by: .posthog).contains(.mrr) && Metric.offered(by: .posthog).contains(.revenue))
    }

    @Test func availabilityFollowsTheLinks() {
        var project = Project(name: "Atlas", tint: .ink, googlePlay: play("com.atlas"))
        #expect(Metric.crashRate.isAvailable(in: project) && Metric.crashRate.connectors(in: project) == [.googlePlay])
        #expect(!Metric.rating.isAvailable(in: project))
        project.appStore = AppStoreLink(connectionId: nil, appId: "1", appName: "Atlas", bundleId: "b")
        #expect(!Metric.rating.isAvailable(in: project), "an app on no storefront yet has no rating")
        project.appStore?.countries = ["us"]
        #expect(Metric.rating.isAvailable(in: project))
    }

    @Test func capsShowAPlus() {
        let spec = NumberSpec(id: "test.inbox", connector: .googlePlay, shelf: .work, cap: 250, title: "Inbox", detail: { _ in "" })
        #expect(spec.format(12) == "12")
        #expect(spec.format(250) == Format.number(250) + "+")
        #expect(spec.rise == .celebrate)
        #expect(NumberSpec(id: "t", connector: .googlePlay, shelf: .work, better: .down, title: "t", detail: { _ in "" }).rise == .note)
    }

    // MARK: Plan

    @Test func aResourceTwoProjectsLinkIsReadOnce() throws {
        let other = UUID()
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: play("com.atlas"))
        let atlasLite = Project(name: "Atlas Lite", tint: .ink, googlePlay: play("com.atlas"))
        let lumen = Project(name: "Lumen", tint: .ink, googlePlay: play("com.lumen", through: other))
        let plan = NumberPlan(
            projects: [(atlas, [.crashRate]), (atlasLite, [.anrRate, .totalUsers]), (lumen, [.crashRate])],
            store: ReadingStore(), now: now
        )
        #expect(plan.requests.count == 2, "one request per connection")
        let mine = try #require(plan.requests.first { $0.connectionId == google })
        #expect(mine.links.count == 1)
        #expect(mine.links.values.first == [GooglePlayConnector.crashRateId, GooglePlayConnector.anrRateId])
        #expect(NumberPlan(projects: [(atlas, [.totalUsers, .rating])], store: ReadingStore(), now: now).isEmpty, "nothing a connector reads")
    }

    @Test func hourlyNumbersWaitForTheirHour() {
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: play("com.atlas"))
        let link = atlas.googlePlay!.sourceLink
        var store = ReadingStore()
        store.land(NumberResults(at: now, outcomes: [.init(
            request: NumberRequest(connector: .googlePlay, connectionId: google, links: [link: [GooglePlayConnector.crashRateId]]),
            values: NumberValues(links: [link.id: [GooglePlayConnector.crashRateId: Reading(0.01)]])
        )]))
        #expect(NumberPlan(projects: [(atlas, [.crashRate])], store: store, now: now.addingTimeInterval(1800)).isEmpty)
        #expect(!NumberPlan(projects: [(atlas, [.crashRate])], store: store, now: now.addingTimeInterval(1800), force: true).isEmpty)
        #expect(!NumberPlan(projects: [(atlas, [.crashRate])], store: store, now: now.addingTimeInterval(3600)).isEmpty)
        #expect(!NumberPlan(projects: [(atlas, [.anrRate])], store: store, now: now.addingTimeInterval(60)).isEmpty, "never read yet")
    }

    // MARK: Store

    @Test func readingsLandLinkByLinkAndFailuresKeepThem() {
        let ios = play("com.lumen.ios").sourceLink
        let android = play("com.lumen.android").sourceLink
        let crash = GooglePlayConnector.crashRateId
        let request = NumberRequest(connector: .googlePlay, connectionId: google, links: [ios: [crash], android: [crash]])
        var store = ReadingStore()
        store.land(NumberResults(at: now, outcomes: [.init(request: request, values: NumberValues(links: [ios.id: [crash: Reading(0.01)], android.id: [crash: Reading(0.03)]]))]))

        // An hour on, Google answers for one app and has nothing for the other's rate; then fails altogether.
        let later = now.addingTimeInterval(3600)
        store.land(NumberResults(at: later, outcomes: [.init(request: request, values: NumberValues(links: [ios.id: [:]]))]))
        #expect(store.links[ios.id]?[crash] == ReadingStore.Kept(reading: nil, readAt: later), "read, with nothing to show")
        #expect(store.links[android.id]?[crash]?.reading == Reading(0.03), "left out: could not be read, keeps its reading")
        let failure = SourceFailure(connector: .googlePlay, message: "503", kind: .serverError)
        store.land(NumberResults(at: later, outcomes: [.init(request: request, failure: failure)]))
        #expect(store.failures[request.key] == failure && store.links[android.id]?[crash]?.reading == Reading(0.03))
        store.land(NumberResults(at: later, outcomes: [.init(request: request, values: NumberValues())]))
        #expect(store.failures.isEmpty, "gone once it reads again")
    }

    @Test func aProjectsRateIsItsFirstLinks() {
        let ios = play("com.lumen.ios")
        let android = play("com.lumen.android")
        var project = Project(name: "Lumen", tint: .ink, googlePlay: ios)
        project.links.append(android.sourceLink)
        let count = "test.count"
        var store = ReadingStore()
        store.links[ios.sourceLink.id] = [GooglePlayConnector.crashRateId: .init(reading: Reading(0.01), readAt: now), count: .init(reading: Reading(3, previous: 1), readAt: now)]
        store.links[android.sourceLink.id] = [GooglePlayConnector.crashRateId: .init(reading: Reading(0.03), readAt: now), count: .init(reading: Reading(4), readAt: now)]
        #expect(store.reading(GooglePlayConnector.crashRateId, in: project) == Reading(0.01), "the first link's rate stands for the project")
        #expect(store.reading(count, in: project) == nil, "not a number this build knows")
        #expect(store.reading(GooglePlayConnector.anrRateId, in: project) == nil)

        let kept = [Project(name: "Lumen", tint: .ink, googlePlay: ios)]
        let removed = store.prune(projects: kept, connections: [])
        let prunedAgain = store.prune(projects: kept, connections: [])
        #expect(removed)
        #expect(!prunedAgain)
        #expect(store.links.keys.sorted() == [ios.sourceLink.id])
    }

    @Test func aFailureMarksOnlyTheProjectsItReadFor() {
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: play("com.atlas"))
        let lumen = Project(name: "Lumen", tint: .ink, googlePlay: play("com.lumen"))
        let failure = SourceFailure(connector: .googlePlay, message: "403", kind: .forbidden)
        let request = NumberRequest(connector: .googlePlay, connectionId: google, links: [atlas.googlePlay!.sourceLink: [GooglePlayConnector.crashRateId]])
        let results = NumberResults(at: now, outcomes: [.init(request: request, failure: failure)])
        #expect(results.failures(for: atlas) == [failure])
        #expect(results.failures(for: lumen).isEmpty, "same connection, but none of its numbers were read")

        var snapshot = ProjectSnapshot(projectId: atlas.id, fetchedAt: now, dayStart: now, failures: [failure])
        snapshot.take(ReadingStore(), results, for: atlas)
        #expect(snapshot.failures == [failure], "a connector already failing is not told twice")
    }

    // MARK: Demo

    @Test func stoppingABatchCancelsProjectsAndTheSharedRead() async {
        let provider = DemoProvider(world: nil, latency: .seconds(10)) { _ in }
        let reads = DemoWorld.projects.map { ProjectRead(project: $0, metrics: [.crashRate]) }
        let batch = provider.refreshBatch(reads, readings: ReadingStore(), now: Date())
        let started = ContinuousClock.now
        batch.cancel()
        for await event in batch.events {
            if case .ready = event { Issue.record("A canceled read landed") }
        }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    /// 待你处理 shows a cell being read until its own numbers land: alone, or with the card whose request carries them.
    @Test func aBatchSaysWhereTheAccountsOwnNumbersAreRead() throws {
        let provider = DemoProvider(world: nil, latency: .seconds(10)) { _ in }
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let alone = provider.refreshBatch([ProjectRead(project: lumen, metrics: [.crashRate])], personal: DemoWorld.connections, readings: ReadingStore(), now: now)
        alone.cancel()
        #expect(alone.accountConnections == [DemoWorld.demoAccount] && alone.cardConnections.isEmpty)

        let issues = Metric.reading(LinearConnector.openIssues)
        let carried = provider.refreshBatch(
            [ProjectRead(project: lumen, metrics: [.crashRate]), ProjectRead(project: lumen, metrics: [issues])],
            personal: DemoWorld.connections, readings: ReadingStore(), now: now
        )
        carried.cancel()
        #expect(carried.accountConnections.isEmpty, "the same API call reads them")
        #expect(carried.cardConnections == [1: [DemoWorld.demoAccount]])

        let none = provider.refreshBatch([ProjectRead(project: lumen, metrics: [.crashRate])], readings: ReadingStore(), now: now)
        none.cancel()
        #expect(none.accountConnections.isEmpty && none.cardConnections.isEmpty)
    }

    /// The demo's store numbers, as its cards showed them before they moved to their connectors.
    @Test func demoStoreNumbersAreWhatTheyWere() async throws {
        let provider = DemoProvider(world: nil, latency: .zero) { _ in }
        var atlas = try #require(DemoWorld.projects.first { $0.id == DemoWorld.atlasId })
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        atlas.card = CardLayout(big: [.crashRate], rows: [[.anrRate]])
        var cache = RefreshCache()
        let reads = [ProjectRead(project: atlas, metrics: [.crashRate, .anrRate]), ProjectRead(project: lumen, metrics: [.crashRate])]
        var results: [Int: RefreshResult] = [:]
        for await event in provider.refreshBatch(reads, readings: cache.readings, now: Date()).events {
            if case .ready(let index, let result) = event { results[index] = result }
        }
        let atlasSnapshot = cache.land(try #require(results[0]), for: atlas)
        #expect(lumen.links(.googlePlay).allSatisfy { cache.readings.links[$0.id] == nil })
        let lumenSnapshot = cache.land(try #require(results[1]), for: lumen)
        #expect(atlasSnapshot[.crashRate] == 0.0127 && atlasSnapshot[.anrRate] == 0.0021)
        #expect(lumenSnapshot[.crashRate] == 0.0031)
        var rated = lumen
        rated.appStore?.countries = ["us", "jp"]
        #expect(try await provider.measure(rated, metrics: [.rating], previous: nil)[.rating] == DemoWorld.rating(DemoWorld.appStoreRegions["1"]!))
    }
}
