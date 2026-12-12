import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class AskReadScopeTests: XCTestCase {
    /// All requests use a local read closure. Restore the test host's settings and workspace even on failure.
    private func withModel(_ workspace: Workspace? = nil, run: (AppModel) async throws -> Void) async rethrows {
        let priorWorkspace = SharedContainer.workspace.load()
        let priorSettings = SharedContainer.settings.load()
        let defaults = UserDefaults.standard
        let priorConsent = defaults.object(forKey: "askConsent")
        let priorRevocation = defaults.object(forKey: "askConsentRevokedAt")
        defer {
            if let priorWorkspace { SharedContainer.workspace.save(priorWorkspace) } else { SharedContainer.workspace.remove() }
            if let priorSettings { SharedContainer.settings.save(priorSettings) } else { SharedContainer.settings.remove() }
            defaults.set(priorConsent, forKey: "askConsent")
            defaults.set(priorRevocation, forKey: "askConsentRevokedAt")
        }
        if let workspace { SharedContainer.workspace.save(workspace) }
        SharedContainer.settings.save(AppSettings(demoMode: workspace == nil))
        defaults.set(true, forKey: "askConsent")
        defaults.removeObject(forKey: "askConsentRevokedAt")
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        if workspace == nil {
            // On a clean simulator the demo seed lands asynchronously. Let it settle before
            // counting reads, because new sales totals correctly trigger a fresh read.
            let deadline = ContinuousClock.now + .seconds(3)
            while model.moneyProjects.contains(where: { model.snapshot($0.id)?.values.isEmpty != false }),
                  ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        }
        try await run(model)
    }

    func testPickerSkipsUnrelatedProjectsUsesFreshDetailAndRetriesOnlyOnNewDemand() async throws {
        try await withModel { model in
            let first = DemoWorld.ferryId
            var disabled = try XCTUnwrap(model.projects.first { $0.id == DemoWorld.atlasId })
            disabled.includeInRefresh = false
            model.save(project: disabled)
            var calls: [UUID] = []
            let read: AppModel.ReadDetail = { project, _ in
                calls.append(project.id)
                if calls.count == 1 { throw URLError(.timedOut) }
                return RevenueDetail(projectId: project.id, days: [.init(revenue: 42, orders: 1)])
            }
            await model.readRevenueDetails(for: DemoWorld.atlasId, read: read)
            await model.readRevenueDetails(for: UUID(), read: read)
            XCTAssertTrue(calls.isEmpty)
            await model.readRevenueDetails(for: first, read: read)
            XCTAssertEqual(calls, [first])
            XCTAssertNotNil(model.revenueDetailFailures[first])
            await model.readRevenueDetails(for: first, read: read)
            await model.readRevenueDetails(for: first, read: read)
            XCTAssertEqual(calls, [first, first])
            XCTAssertNil(model.revenueDetailFailures[first])
            XCTAssertEqual(Set(model.revenueDetails.keys), [first])
            let project = try XCTUnwrap(model.projects.first { $0.id == first })
            let chart = try XCTUnwrap(AskAttachment.pageCharts(project, model: model).first { $0.id.hasPrefix("screen-revenue-") })
            XCTAssertEqual(chart.projectId, first)
            XCTAssertEqual(chart.chart?.points.last?.value, 42)
            await model.readRevenueDetails(for: nil, read: read)
            XCTAssertEqual(calls, [first, first, DemoWorld.lumenId])
        }
    }

    func testConcurrentPickerAndTabReadsCoalesceAndExtendTheSamePass() async throws {
        let ferry = DemoWorld.ferryId, lumen = DemoWorld.lumenId, atlas = DemoWorld.atlasId
        let requests: [(UUID?, UUID?, [UUID])] = [
            (ferry, ferry, [ferry]), (ferry, lumen, [ferry, lumen]),
            (ferry, nil, [ferry, lumen, atlas]), (nil, lumen, [lumen, ferry, atlas])
        ]
        for (initial, later, expected) in requests {
            try await withModel { model in
                var calls: [UUID] = []
                let (gate, release) = AsyncStream.makeStream(of: Void.self)
                let first = Task {
                    await model.readRevenueDetails(for: initial) { project, _ in
                        calls.append(project.id)
                        if calls.count == 1 { for await _ in gate { break } }
                        return RevenueDetail(projectId: project.id, days: [])
                    }
                }
                defer { release.finish() }
                let deadline = ContinuousClock.now + .seconds(3)
                while calls.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(calls, [expected[0]])
                Task { @MainActor in release.finish() }
                await model.readRevenueDetails(for: later) { _, _ in
                    XCTFail("A second request should join the active pass")
                    return nil
                }
                await first.value
                XCTAssertEqual(calls, expected)
            }
        }
    }

    func testRevenueDetailIdentityFollowsOnlyInputsReadByTheProvider() async throws {
        try await withModel { model in
            var lumen = try XCTUnwrap(model.projects.first { $0.id == DemoWorld.lumenId })
            var ferry = try XCTUnwrap(model.projects.first { $0.id == DemoWorld.ferryId })
            var calls: [UUID] = []
            let read: AppModel.ReadDetail = { project, previous in
                XCTAssertNil(previous, "Do not reuse another connection's subscription counts")
                calls.append(project.id)
                return RevenueDetail(projectId: project.id, days: [])
            }
            await model.readRevenueDetails(for: nil, read: read)
            lumen.posthog?.projectName = "Renamed"
            ferry.posthog?.projectId = 88 // This project's sales and subscriptions use RevenueCat.
            model.save(project: lumen)
            model.save(project: ferry)
            await model.readRevenueDetails(for: nil, read: read)
            XCTAssertEqual(calls, [lumen.id, ferry.id, DemoWorld.atlasId])
            lumen.posthog?.connectionId = UUID()
            model.save(project: lumen)
            XCTAssertNil(model.revenueDetails[lumen.id])
            XCTAssertNotNil(model.revenueDetails[ferry.id])
            await model.readRevenueDetails(for: nil, read: read)
            XCTAssertEqual(calls, [lumen.id, ferry.id, DemoWorld.atlasId, lumen.id])
            ferry.revenueCat?.projectId = "another"
            model.save(project: ferry)
            XCTAssertNil(model.revenueDetails[ferry.id])
            XCTAssertNotNil(model.revenueDetails[lumen.id])
            await model.readRevenueDetails(for: nil, read: read)
            XCTAssertEqual(calls, [lumen.id, ferry.id, DemoWorld.atlasId, lumen.id, ferry.id])
        }
    }

    func testSourceIdentityIncludesPostHogDayBoundariesAndStripeCurrency() throws {
        var project = try XCTUnwrap(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let event = RevenueDetailSource(project)
        let newZone = project.posthog?.timeZone == "UTC" ? "Asia/Tokyo" : "UTC"
        project.posthog?.timeZone = newZone
        XCTAssertNotEqual(RevenueDetailSource(project), event)
        project.metrics.revenue = .stripe
        var link = SourceLink(connector: .stripe, connectionId: UUID(), resourceId: "synthetic", name: "Test")
        project.setLink(.stripe, link)
        let stripe = RevenueDetailSource(project)
        project.posthog?.connectionId = UUID()
        XCTAssertEqual(RevenueDetailSource(project), stripe)
        link.details["currency"] = .string("JPY")
        project.setLink(.stripe, link)
        XCTAssertNotEqual(RevenueDetailSource(project), stripe)
    }

    func testPickerDiscardsBothSuccessAndFailureAfterASourceChangesDuringTheRead() async {
        for fail in [false, true] {
            await withModel { model in
                let id = DemoWorld.ferryId
                let replacement = UUID()
                var calls = 0
                await model.readRevenueDetails(for: id) { project, _ in
                    calls += 1
                    guard calls == 1 else { return nil }
                    var updated = project
                    updated.revenueCat?.connectionId = replacement
                    model.save(project: updated)
                    if fail { throw URLError(.timedOut) }
                    return RevenueDetail(projectId: project.id, days: [])
                }
                XCTAssertEqual(calls, 1)
                XCTAssertNil(model.revenueDetails[id])
                XCTAssertNil(model.revenueDetailFailures[id])
                await model.readRevenueDetails(for: id) { project, previous in
                    XCTAssertEqual(project.revenueCat?.connectionId, replacement)
                    XCTAssertNil(previous)
                    return RevenueDetail(projectId: project.id, days: [])
                }
                XCTAssertNotNil(model.revenueDetails[id])
            }
        }
    }

    func testFreePickerDoesNotReadTheNextRefreshableProjectWhenItsSelectionLosesAccess() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: SharedContainer.appGroup))
        let previous = defaults.object(forKey: ProStore.sharedFlag)
        defer { defaults.set(previous, forKey: ProStore.sharedFlag) }
        defaults.set(false, forKey: ProStore.sharedFlag)
        let account = Connection(connector: .revenueCat, title: "First", subtitle: "")
        let other = Connection(connector: .revenueCat, title: "Other", subtitle: "")
        let disabled = Project(name: "Paused", tint: .ink, includeInRefresh: false, links: [])
        let selected = Project(name: "Second", tint: .ink, revenueCat: .init(connectionId: account.id, projectId: "a", projectName: "A"))
        let locked = Project(name: "Third", tint: .ink, revenueCat: .init(connectionId: other.id, projectId: "b", projectName: "B"))
        await withModel(Workspace(projects: [disabled, selected, locked], connections: [account, other])) { model in
            XCTAssertTrue(model.isLocked(locked))
            XCTAssertEqual(model.moneyProjects.map(\.id), [selected.id, locked.id])
            var calls: [UUID] = []
            let read: AppModel.ReadDetail = { project, _ in
                calls.append(project.id)
                if calls.count == 1 { model.remove(connection: account) }
                return RevenueDetail(projectId: project.id, days: [])
            }
            await model.readRevenueDetails(for: locked.id, read: read)
            XCTAssertTrue(calls.isEmpty)
            await model.readRevenueDetails(for: selected.id, read: read)
            XCTAssertEqual(model.moneyProjects.map(\.id), [locked.id])
            await model.readRevenueDetails(for: selected.id, read: read)
            await model.readRevenueDetails(for: locked.id, read: read)
            XCTAssertEqual(calls, [selected.id])
            XCTAssertTrue(model.revenueDetails.isEmpty)
        }
    }

    func testModeChangeDropsOutstandingRevenueAndItsRequestedScope() async {
        await withModel { model in
            await model.readRevenueDetails(for: DemoWorld.ferryId) { project, _ in
                model.update { $0.demoMode = false }
                return RevenueDetail(projectId: project.id, days: [])
            }
            XCTAssertTrue(model.revenueDetails.isEmpty)
            model.update { $0.demoMode = true }
            await model.readRevenueDetails(for: DemoWorld.lumenId) { project, _ in
                RevenueDetail(projectId: project.id, days: [])
            }
            XCTAssertEqual(Set(model.revenueDetails.keys), [DemoWorld.lumenId])
        }
    }

    func testExpandedWorkspaceRequiresAnIntactMatchingCheckpointEvenAfterTheReadStarts() async throws {
        let connection = Connection(connector: .github, title: "Example", subtitle: "")
        let project = Project(name: "First", tint: .ink, links: [
            SourceLink(connector: .github, connectionId: connection.id, resourceId: "sample", name: "Sample")
        ])
        let workspace = Workspace(projects: [project, Project(name: "Second", tint: .ink)], connections: [connection])
        try await withModel(workspace) { model in
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let image = AskImage(source: .github, connectionId: connection.id, url: try XCTUnwrap(URL(string: "https://example.invalid/test")))
            let step = AskStep(id: "a", title: "Detail", source: .github, projectId: project.id,
                               items: AskItems(.image, ids: [image.id]), done: true)
            let original = AskAccess(projects: [project])
            let turn = AskTurn(question: "Picture", access: original.stamp, status: .done,
                               steps: [step], answer: AskAnswer(answer: "Picture", images: [image.id]))
            let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
            history.save([AskConversation(demo: false, turns: [turn])])
            let store = AskStore(model: model, directory: folder)
            let file = FileStore<AskThread>(directory: folder.appending(path: "threads"), name: "\(turn.id.uuidString).json")
            var checkpoint = AskThread(api: .responses, model: "official", question: "Unrelated", context: "{}",
                                       history: [], tools: [], locale: nil, timeZone: nil, access: original)
            XCTAssertFalse(store.canReadTurn(turn.id))
            file.save(checkpoint)
            XCTAssertFalse(store.canReadTurn(turn.id))
            try Data("{".utf8).write(to: file.url)
            XCTAssertFalse(store.canReadTurn(turn.id))
            checkpoint.question = turn.question
            file.save(checkpoint)
            XCTAssertTrue(store.canReadTurn(turn.id))
            var calls = 0
            let stale = await store.image(image.id, of: turn.id) { _ in
                calls += 1
                file.remove()
                return Data([1])
            }
            XCTAssertNil(stale)
            file.save(checkpoint)
            let current = await store.image(image.id, of: turn.id) { _ in
                calls += 1
                return Data([2])
            }
            XCTAssertEqual(current, Data([2]))
            XCTAssertEqual(calls, 2)
        }
    }

    func testOnlyTheOriginalAuthorizedReadCanRefetchAnImageAndLocalCopiesRemainVisible() async throws {
        for source in [ConnectorID.github, .linear] {
            let connection = Connection(connector: source, title: "Example", subtitle: "")
            let project = Project(name: "Test", tint: .ink, links: [
                SourceLink(connector: source, connectionId: connection.id, resourceId: "test", name: "Test")
            ])
            let workspace = Workspace(projects: [project], connections: [connection])
            try await withModel(workspace) { model in
                let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: folder) }
                let url = try XCTUnwrap(URL(string: "https://example.invalid/test"))
                let first = AskImage(source: source, connectionId: connection.id, url: url)
                let second = AskImage(source: source, connectionId: connection.id, url: url.appending(path: "two"))
                let third = AskImage(source: source, connectionId: connection.id, url: url.appending(path: "three"))
                let detached = AskImage(source: source, connectionId: UUID(), url: url)
                let ids = [first.id, second.id, third.id, detached.id]
                let step = AskStep(id: "a", title: "Detail", source: source, projectId: project.id,
                                   items: AskItems(.image, ids: ids), done: true)
                let valid = AskTurn(question: "Picture", access: AskAccess(projects: [project]).stamp, status: .done,
                                    steps: [step], answer: AskAnswer(answer: "Pictures", images: ids))
                var missingGrant = valid
                missingGrant.id = UUID()
                missingGrant.access = nil
                var unrelated = valid
                unrelated.id = UUID()
                unrelated.steps[0].projectId = UUID()
                // A stale checkpoint for a different access stamp cannot authorize the old answer.
                var stale = valid
                stale.id = UUID()
                stale.access = AskAccess(projects: [project, Project(name: "Removed", tint: .ink)]).stamp
                let checkpoint = FileStore<AskThread>(directory: folder.appending(path: "threads"), name: "\(stale.id.uuidString).json")
                checkpoint.save(AskThread(api: .responses, model: "official", question: stale.question, context: "{}", history: [],
                                          tools: [], locale: nil, timeZone: nil, access: AskAccess(projects: [project])))
                let conversation = AskConversation(projectId: project.id, demo: false, turns: [valid, missingGrant, unrelated, stale])
                let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
                history.save([conversation])
                let store = AskStore(model: model, directory: folder)
                var reads = 0
                let bytes = Data([1, 2, 3])
                let fetch: @MainActor (AskImage) async throws -> Data = { _ in
                    reads += 1
                    return bytes
                }
                let legacy = await store.image(first.id, of: missingGrant.id, fetch: fetch)
                let mismatched = await store.image(first.id, of: stale.id, fetch: fetch)
                let wrong = await store.image(first.id, of: unrelated.id, fetch: fetch)
                let unlinked = await store.image(detached.id, of: valid.id, fetch: fetch)
                XCTAssertNil(legacy)
                XCTAssertNil(mismatched)
                XCTAssertNil(wrong)
                XCTAssertNil(unlinked)
                XCTAssertEqual(reads, 0)
                let turn = valid.id
                async let initial = store.image(first.id, of: turn, fetch: fetch)
                async let joined = store.image(first.id, of: turn, fetch: fetch)
                let results = await [initial, joined]
                XCTAssertEqual(results, [bytes, bytes])
                XCTAssertEqual(reads, 1)
                let interrupted = await store.image(second.id, of: turn) { _ in
                    model.remove(connection: connection)
                    return bytes
                }
                XCTAssertNil(interrupted)
                XCTAssertFalse(store.canReadTurn(turn))
                let cached = await store.image(first.id, of: turn, fetch: fetch)
                let absent = await store.image(second.id, of: turn, fetch: fetch)
                XCTAssertEqual(cached, bytes)
                XCTAssertNil(absent)
                XCTAssertEqual(reads, 1)
                // Once the connection returns, there is still no cached copy of the rejected response.
                SharedContainer.workspace.save(workspace)
                let restored = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
                let replacement = AskStore(model: restored, directory: folder)
                let retried = await replacement.image(second.id, of: turn, fetch: fetch)
                XCTAssertEqual(retried, bytes)
                XCTAssertEqual(reads, 2)
                UserDefaults.standard.set(Date.now.addingTimeInterval(10), forKey: "askConsentRevokedAt")
                let visible = await replacement.image(second.id, of: turn, fetch: fetch)
                let revoked = await replacement.image(third.id, of: turn, fetch: fetch)
                XCTAssertEqual(visible, bytes)
                XCTAssertNil(revoked)
                XCTAssertEqual(reads, 2)
            }
        }
    }
}
