import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class GlobalSearchStoreTests: XCTestCase {
    func testRetentionSearchFindsChartsAcrossProjectsAndDescriptions() async {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }

        let store = GlobalSearchStore()
        store.search("留存", model: model, immediate: true)
        await waitUntil { !store.isLoadingRemote }

        let groups = store.groups(model: model)
        let titles = groups.flatMap(\.items).map(\.title)
        XCTAssertTrue(titles.contains("Weekly retention"), "Expected English retention chart via Chinese synonym: \(titles)")
        XCTAssertTrue(titles.contains("Web · Daily retention"), "Expected non-shelf retention chart via remote PostHog search: \(titles)")
        XCTAssertGreaterThanOrEqual(groups.count, 2, "Expected retention matches across multiple demo projects")
    }

    func testSyncSearchCombinesGitHubLinearReviewsAndExplicitCodeSearch() async {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }

        let store = GlobalSearchStore()
        store.search("sync", model: model, immediate: true)
        await waitUntil { !store.isLoadingRemote }

        let items = store.groups(model: model).flatMap(\.items)
        XCTAssertTrue(items.contains {
            if case .work(let work, _) = $0.payload { return work.source == .github && work.ref.contains("#470") }
            return false
        }, "Expected GitHub PR #470")
        XCTAssertTrue(items.contains {
            if case .work(let work, _) = $0.payload { return work.source == .linear && work.ref == "LUM-212" }
            return false
        }, "Expected Linear issue LUM-212")

        // Code search must never run automatically on keystroke.
        XCTAssertFalse(store.codeTriggered)
        XCTAssertTrue(store.codeHits.isEmpty)

        // Explicit trigger searches DemoCode.
        store.search("paywall", model: model, immediate: true)
        await waitUntil { !store.isLoadingRemote }
        store.runCodeSearch(model: model)
        await waitUntil { !store.codeLoading }
        XCTAssertTrue(store.codeTriggered)
        XCTAssertTrue(store.codeHits.flatMap(\.hits).contains { $0.path.contains("Paywall") })
    }

    func testRecentSearchesDeduplicateAndClear() {
        let store = GlobalSearchStore()
        store.clearRecent()
        store.recordRecent("留存")
        store.recordRecent("sync")
        store.recordRecent("留存")
        XCTAssertEqual(store.recent, ["留存", "sync"])
        store.removeRecent("sync")
        XCTAssertEqual(store.recent, ["留存"])
        store.clearRecent()
        XCTAssertTrue(store.recent.isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
