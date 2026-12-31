import ImageIO
import UIKit
import SnuffleKit
import XCTest
@testable import Snuffle

/// Reading the server's account and the providers' refusals (`server/PROTOCOL.md`).
@MainActor
final class AskClientTests: XCTestCase {
    func testComparisonSelectionNamesBothPeriodsAndDistinguishesADailyAverage() throws {
        let chart = AskAttachment.screenChart(id: "orders", title: "Revenue", about: "", values: [:],
                                              visual: nil, project: nil, readAt: .now)
        func label(_ average: Bool) throws -> String {
            let selected = chart.focusedOnComparison(currentFrom: "2026-12-01", currentTo: "2026-12-01",
                                                       comparedFrom: "2026-11-24", comparedTo: "2026-11-30",
                                                       metric: "revenue", currency: "USD", source: "revenuecat", dailyAverage: average)
            return try XCTUnwrap(selected.selectionLabel)
        }
        let whole = try label(false), average = try label(true)
        XCTAssertNotEqual(average, whole)
        for day in ["2026-12-01", "2026-11-24", "2026-11-30"] {
            let formatted = AxisText.short(day, .dates(interval: "day"))
            XCTAssertTrue(whole.contains(formatted))
            XCTAssertTrue(average.contains(formatted))
        }
    }

    func testTurnLocationsSurviveReloadAndTaskTrimmingAndDisappearOnDelete() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let task = ScheduledTask(kind: .ask, schedule: .morning, text: "Latest")
        let old = (0..<ScheduledTask.maxRuns).map { AskTurn(question: String($0), status: .done) }
        let before = AskConversation(demo: true, turns: [.init(question: "Delete", status: .done)])
        let chat = AskConversation(demo: true, taskId: task.id, turns: old)
        history.saveInBackground([before, chat])
        let deadline = ContinuousClock.now + .seconds(3)
        while history.load() == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let reopened = AskStore(model: model, directory: folder)
        XCTAssertTrue(reopened.canReadTurn(old[0].id, in: chat.id))
        XCTAssertFalse(reopened.canReadTurn(old[0].id, in: before.id))
        reopened.delete(before.id)
        XCTAssertFalse(reopened.canReadTurn(before.turns[0].id))
        XCTAssertTrue(reopened.canReadTurn(old[1].id, in: chat.id))
        let run = try XCTUnwrap(reopened.ask(for: task))
        XCTAssertEqual(run.conversation, chat.id)
        XCTAssertFalse(reopened.canReadTurn(old[0].id))
        XCTAssertTrue(reopened.canReadTurn(old[1].id, in: chat.id))
        XCTAssertTrue(reopened.canReadTurn(run.turn, in: chat.id))
        reopened.delete(chat.id)
        XCTAssertFalse(reopened.canReadTurn(run.turn))
        let end = ContinuousClock.now + .seconds(3)
        while history.load()?.isEmpty != true && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(history.load()?.count, 0)
        XCTAssertTrue(AskStore(model: model, directory: folder).all.isEmpty)
        try FileManager.default.removeItem(at: folder)
    }

    func testRetryRequiresBothSourcesEvenWhenTheQuestionStillHasAccess() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "askConsent")
        let server = defaults.object(forKey: "askServer")
        defaults.set("http://127.0.0.1:1", forKey: "askServer")
        defaults.set(true, forKey: "askConsent")
        defer {
            defaults.set(previous, forKey: "askConsent")
            defaults.set(server, forKey: "askServer")
        }
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = false }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
        let current = AskAccess(projects: model.projects.filter { !model.isLocked($0) })
        // A previous UI test may have installed the sample projects in this workspace.
        let removedProject = Project(name: "Removed", tint: .ink, links: DemoWorld.projects[0].links)
        let removed = AskAccess(projects: [removedProject])
        XCTAssertFalse(current.includes(removed))
        let first = AskTurn(question: "First", access: current.stamp, status: .done)
        let second = AskTurn(question: "Second", access: removed.stamp, status: .done)
        let checkpoint = FileStore<AskThread>(directory: folder.appending(path: "threads"), name: "\(second.id.uuidString).json")
        checkpoint.save(AskThread(api: .responses, model: "official", question: second.question, context: "{}", history: [],
                                  tools: [], locale: nil, timeZone: nil, access: removed))
        let items = [first, second].map { origin in
            var chart = AskAttachment.screenChart(id: origin.question, title: "Comparison", about: "",
                                                  values: [:], visual: nil, project: nil, readAt: .now)
            chart.originTurn = origin.id
            return chart
        }
        let retry = AskTurn(question: "Why?", attachments: items, access: current.stamp, status: .failed, failure: .interrupted)
        let chat = AskConversation(demo: false, turns: [first, second, retry])
        history.save([chat])
        let ask = AskStore(model: model, directory: folder)
        XCTAssertTrue(ask.canReadTurn(first.id, in: chat.id))
        XCTAssertFalse(ask.canReadTurn(second.id, in: chat.id))
        XCTAssertTrue(ask.canReadTurn(retry.id, in: chat.id))
        XCTAssertNil(ask.ask("Another", about: nil, in: chat.id, attachments: items, from: .followUp))
        XCTAssertEqual(ask.projectIssue?.code, "invalid")
        ask.retry(retry.id)
        XCTAssertEqual(ask.conversation(chat.id)?.turns.last?.failure, .attachment)
        let end = ContinuousClock.now + .seconds(3)
        while history.load()?.first?.turns.last?.failure != .attachment && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(history.load()?.first?.turns.count, 3)
        XCTAssertEqual(history.load()?.first?.turns.last?.failure, .attachment)
        try FileManager.default.removeItem(at: folder)
    }

    func testPickedDatesAreVisibleRemovableAndSpecificToOneConversation() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let project = try XCTUnwrap(model.projects.first)
        let first = try XCTUnwrap(ask.ask(SampleAnalysis.revenue.question, about: project.id, from: .typed))
        let chat = try XCTUnwrap(ask.openId)
        defer { ask.delete(chat) }
        let second = try XCTUnwrap(ask.ask(SampleAnalysis.orders.question, about: project.id, in: chat, from: .followUp))
        let different = try XCTUnwrap(ask.ask(SampleAnalysis.review.question, about: project.id, from: .typed))
        let otherChat = try XCTUnwrap(ask.openId)
        defer { ask.delete(otherChat) }
        ask.open(chat)
        let visual = AskVisual(kind: .trend, points: [.init(label: "2026-12-01", value: 44), .init(label: "2026-12-02", value: 57)])
        func item(_ origin: UUID) -> AskAttachment {
            .answerChart(step: "reused_call", title: "Trend", visual: visual, query: "SELECT 1",
                         project: project.id, at: Date(timeIntervalSinceReferenceDate: 810_000_000), originTurn: origin)
        }
        let pair = [item(first), item(second)]
        var selection = AskChartSelection()
        selection.companionCallId = "paired"
        selection.date = "2026-12-01"
        XCTAssertFalse(ask.attachCharts([item(first), item(different)], selection: selection))
        XCTAssertTrue(ask.attached.isEmpty)
        let permits = AskInputs(ask, scope: project.id)
        XCTAssertFalse(permits.permits([item(first), item(different)], in: ask, conversation: chat))
        XCTAssertTrue(permits.permits(pair, in: ask, conversation: chat))
        ask.attachHere(item(second), from: .answer)
        XCTAssertEqual(ask.attached, [item(second)])
        XCTAssertTrue(ask.attachCharts(pair, selection: selection))
        XCTAssertEqual(ask.attached.map(\.id), pair.map(\.id))
        XCTAssertTrue(ask.attached.allSatisfy { $0.selection?["date"]?.text == selection.date && $0.selectionLabel != nil })
        selection.date = "2026-12-02"
        XCTAssertTrue(ask.attachCharts(pair, selection: selection))
        XCTAssertEqual(ask.attached.count, 2)
        XCTAssertTrue(ask.attached.allSatisfy { $0.thumb(zone: .gmt)?.value == "57" })
        XCTAssertTrue(ask.attached.allSatisfy { $0.selection?["date"]?.text == selection.date })
        ask.clearSelection(for: pair[0].id)
        XCTAssertEqual(ask.attached, pair)
        XCTAssertTrue(ask.attachCharts(pair, selection: selection))
        ask.open(otherChat)
        XCTAssertTrue(ask.attached.isEmpty)
        XCTAssertFalse(ask.attachCharts(pair, selection: selection))
        ask.open(chat)
        XCTAssertTrue(ask.attachCharts(pair, selection: selection))
        ask.goHome()
        XCTAssertTrue(ask.attached.isEmpty)
        ask.open(chat)
        let cards = (0..<3).map { index in
            AskAttachment.screenChart(id: "test-\(index)", title: "Sales", about: "", values: [:],
                                      visual: nil, project: project.id, readAt: .now)
        }
        let picked = cards.compactMap { ask.selectedAttachment($0, in: chat) }
        XCTAssertEqual(picked.count, cards.count)
        ask.setAttached(picked, from: .picker)
        XCTAssertFalse(ask.attachCharts(pair, selection: selection))
        XCTAssertEqual(ask.attached, picked)
        XCTAssertFalse(ask.attachCharts([item(first), item(first)], selection: selection))
        XCTAssertEqual(ask.attached, picked)
    }

    func testEarlierReferencesSurviveStorageWithoutDuplicatingAQueryOrInventingARead() throws {
        let project = UUID()
        let visual = AskVisual(kind: .trend, points: [.init(label: "Day", value: 31)])
        var original = AskTurn(question: "Original", status: .done, answer: .init(answer: "Answer"))
        original.steps = [.init(id: "a", title: "Read", source: .posthog, projectId: project, query: "SELECT 31",
                                visual: visual, name: "r1", done: true)]
        let card = AskCard(label: "Count", value: 31, source: "posthog", callId: "a")
        var followUp = AskTurn(question: "Follow-up", status: .done, answer: .init(answer: "31[1]", cards: [card], charts: ["a"]))
        followUp.references = ["a": .init(turnId: original.id, step: original.steps[0])]
        let conversation = AskConversation(projectId: project, demo: true, turns: [
            original, AskTurn(question: "Failed", status: .failed), followUp
        ])
        let saved = try JSONEncoder().encode(conversation)
        XCTAssertEqual(String(decoding: saved, as: UTF8.self).components(separatedBy: "SELECT 31").count, 2)
        var reopened = try JSONDecoder().decode(AskConversation.self, from: saved)
        reopened.restoreReferences(at: 2)
        let turn = reopened.turns[2]
        XCTAssertTrue(turn.steps.isEmpty)
        XCTAssertEqual(turn.step(for: card)?.query, "SELECT 31")
        XCTAssertEqual(turn.figure(named: "r1"), .chart("a"))
        XCTAssertEqual(turn.chartAttachment("a")?.originTurn, original.id)
        XCTAssertEqual(turn.chartAttachment("a")?.readAt, original.askedAt)
        XCTAssertEqual(turn.chartAttachment("a")?.chart, visual)
        XCTAssertEqual(turn.chartAttachment("a")?.id, original.chartAttachment("a")?.id)
        reopened.turns[0].id = UUID()
        XCTAssertNotEqual(turn.chartAttachment("a")?.id, reopened.turns[0].chartAttachment("a")?.id)
        reopened.restoreReferences(at: 2)
        XCTAssertNil(reopened.turns[2].step(for: card))
        XCTAssertNil(reopened.turns[2].chartAttachment("a"))
    }

    func testTheAccountReadsSharesOfTheAllowanceTheFeaturesAndBothDateForms() throws {
        let pro = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"pro","credits":{"left":1240,"allowance":2000,"today":35,"bonus":0,"pack":1000},"resetsAt":"2026-12-08T03:12:00.123Z","cycleDays":30,"state":"ok","proMultiple":10,"freeAllowance":200,"proAllowance":2000,"features":{"ask":{"protocol":"messages","arm":"default","searches":2},"brief":{"protocol":null,"arm":"rules","searches":0}},"tasks":10,"freeTasks":2,"proTasks":12,"byok":true,"testPacks":null,"redeemed":["2000000123456789"]}"#.utf8))
        XCTAssertEqual(pro.plan, .pro)
        XCTAssertEqual(pro.credits.left, 1240)
        XCTAssertEqual(pro.resetsAt.timeIntervalSince1970, 1_796_699_520.123, accuracy: 0.001)
        XCTAssertEqual(pro.officialAPI, .messages)
        XCTAssertNil(pro.features["brief"]?.protocol)
        XCTAssertEqual(pro.redeemed, ["2000000123456789"])
        XCTAssertFalse(pro.isFree)
        XCTAssertEqual(pro.freeTasks, 2)
        XCTAssertEqual(pro.proTasks, 12)
        XCTAssertEqual(pro.available, 0.62, accuracy: 0.0001)
        XCTAssertEqual(pro.gaugeText, Format.percent(0.62))
        XCTAssertEqual(pro.today, 0.0175, accuracy: 0.0001)
        XCTAssertEqual(pro.pack, 0.5)

        // An API this build does not speak for official questions; no ask feature at all.
        let lifetime = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"lifetime","credits":{"left":2000,"allowance":2000,"today":0,"bonus":0,"pack":1000},"resetsAt":"2027-01-02T00:00:00Z","cycleDays":30,"state":"ok","proMultiple":10,"freeAllowance":200,"proAllowance":2000,"features":{"ask":{"protocol":"realtime","arm":"default","searches":2}},"tasks":10,"byok":true,"testPacks":null,"redeemed":[]}"#.utf8))
        XCTAssertNil(lifetime.officialAPI)
        XCTAssertNil(lifetime.proTasks, "a server from before the paywall's tasks")
        let free = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"free","credits":{"left":0,"allowance":200,"today":80,"bonus":1000,"pack":1000},"resetsAt":"2027-01-02T00:00:00Z","cycleDays":30,"state":"ok","proMultiple":10,"freeAllowance":200,"proAllowance":2000,"features":{},"tasks":1,"byok":false,"testPacks":{"left":2},"redeemed":[]}"#.utf8))
        XCTAssertNil(free.officialAPI)
        XCTAssertEqual(free.testPacks?.left, 2)
        // The allowance is used up and the packs go on: the gauge shows them.
        XCTAssertEqual(free.available, 5)
        // A pack is five free allowances.
        XCTAssertEqual(free.gaugeText, Format.percent(5))

        var toppedUp = pro
        toppedUp.credits.left = 1658
        toppedUp.credits.bonus = 1000
        XCTAssertEqual(toppedUp.gaugeText, Format.percent(1.33))
        XCTAssertEqual(AskQuota.share(toppedUp.left), Format.percent(0.83))
        XCTAssertEqual(AskQuota.share(toppedUp.bonus), Format.percent(0.50))

        // Kept between launches with the client's own encoder.
        let kept = try AskClient.decoder.decode(AskAccount.self, from: AskClient.encoder.encode(pro))
        XCTAssertEqual(kept.resetsAt.timeIntervalSince1970, pro.resetsAt.timeIntervalSince1970, accuracy: 1)
    }

    func testAQuotaRefusalSaysWhenTheAllowanceComesBack() throws {
        let failure = try AskClient.decoder.decode(AskFailure.self, from: Data(#"{"code":"quota","message":"no credits left this cycle","resetsAt":"2026-12-08T03:12:00Z"}"#.utf8))
        XCTAssertEqual(failure.code, "quota")
        XCTAssertNotNil(failure.resetsAt)
        XCTAssertNil(try AskClient.decoder.decode(AskFailure.self, from: Data(#"{"code":"busy"}"#.utf8)).resetsAt)
    }

    func testSharesReadAsWholePercents() {
        XCTAssertEqual(AskQuota.share(0.624), Format.percent(0.62))
        XCTAssertEqual(AskQuota.share(0), Format.percent(0))
        XCTAssertNotEqual(AskQuota.share(0.003), Format.percent(0))
    }

    func testCameraPhotoIsOrientedBoundedAndContainsNoOriginalMetadata() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let raw = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1000), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1000))
        }
        let oriented = UIImage(cgImage: try XCTUnwrap(raw.cgImage), scale: 1, orientation: .right)
        let photo = try AskPhoto(image: oriented)
        XCTAssertLessThanOrEqual(photo.jpeg.count, AskPhoto.byteLimit)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(photo.jpeg as CFData, nil))
        let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(info[kCGImagePropertyPixelHeight] as? Int, 1600)
        XCTAssertLessThan(try XCTUnwrap(info[kCGImagePropertyPixelWidth] as? Int), 1600)
        XCTAssertNil(info[kCGImagePropertyGPSDictionary])
        XCTAssertThrowsError(try AskPhoto(image: UIImage()))
    }

    func testAProvidersRefusalSaysWhatToFix() {
        let refused = AskOwnModels.failure(status: 401, Data(#"{"error":{"message":"Incorrect API key provided"}}"#.utf8))
        XCTAssertEqual(refused, AskFailure(code: "key", message: "Incorrect API key provided"))
        // Gemini wraps its error in a list.
        let limited = AskOwnModels.failure(status: 429, Data(#"[{"error":{"code":429,"message":"Quota exceeded"}}]"#.utf8))
        XCTAssertEqual(limited, AskFailure(code: "limit", message: "Quota exceeded"))
        XCTAssertEqual(AskOwnModels.failure(status: 500, Data("oops".utf8)), AskFailure(code: "provider", message: "HTTP 500"))
    }

    func testAnOwnModelNeedsAnEndpoint() {
        XCTAssertEqual(AskOwnModel(provider: .deepseek, model: "deepseek-chat").baseURL?.absoluteString, "https://api.deepseek.com")
        XCTAssertNil(AskOwnModel(provider: .custom, model: "m", base: "ftp://x").baseURL)
        XCTAssertEqual(AskOwnModel(provider: .custom, model: "m", base: " http://192.168.1.2:11434/v1 ").baseURL?.absoluteString, "http://192.168.1.2:11434/v1")
        XCTAssertEqual(AskOwnModel(provider: .openrouter, model: "x/y").transcriptName, "openrouter:x/y")
    }

    func testIdentityCoalescesConcurrentAttestationsAndSkipsAlreadyReplacedKey() async {
        @MainActor final class State {
            var attempts = 0
            var persisted: [String] = []
        }
        let state = State()
        let identity = AskIdentity(installId: UUID(), keyId: nil) { state.persisted.append($0) }
        async let first = identity.attest {
            state.attempts += 1
            try? await Task.sleep(for: .milliseconds(30))
            return "key-1"
        }
        async let second = identity.attest {
            state.attempts += 1
            return "key-2"
        }
        let results = await [first, second]
        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(state.attempts, 1, "concurrent callers share one attestation")
        XCTAssertEqual(identity.currentKeyId, "key-1")
        XCTAssertEqual(state.persisted, ["key-1"])

        // A retry carrying an older failed key skips re-attestation once another request already rotated it.
        let skipped = await identity.attest(replacing: "key-0") {
            state.attempts += 1
            return "key-3"
        }
        XCTAssertTrue(skipped)
        XCTAssertEqual(state.attempts, 1)
        XCTAssertEqual(identity.currentKeyId, "key-1")

        // A retry carrying the current key rotates it once.
        let rotated = await identity.attest(replacing: "key-1") {
            state.attempts += 1
            return "key-2"
        }
        XCTAssertTrue(rotated)
        XCTAssertEqual(state.attempts, 2)
        XCTAssertEqual(identity.currentKeyId, "key-2")
        XCTAssertEqual(state.persisted, ["key-1", "key-2"])
    }

    func testIdentityAllowsRetryAfterFailedAttestation() async {
        @MainActor final class State { var attempts = 0 }
        let state = State()
        let identity = AskIdentity(installId: UUID(), keyId: nil)
        let first = await identity.attest {
            state.attempts += 1
            return nil
        }
        XCTAssertFalse(first)
        XCTAssertNil(identity.currentKeyId)

        let second = await identity.attest {
            state.attempts += 1
            return "key-recovered"
        }
        XCTAssertTrue(second)
        XCTAssertEqual(state.attempts, 2)
        XCTAssertEqual(identity.currentKeyId, "key-recovered")
    }

    func testStopAndDeleteDoNotKeepThreadAndManualRetryStartsFreshAndTracksStart() {
        XCTAssertFalse(AskStore.keepsThread(for: .stopped))
        XCTAssertFalse(AskStore.keepsThread(for: nil))
        XCTAssertTrue(AskStore.keepsThread(for: .failed))
        XCTAssertTrue(AskStore.keepsThread(for: .running))

        let projects = Array(DemoWorld.projects.prefix(2))
        let access = AskAccess(projects: projects)
        let reduced = AskAccess(projects: [projects[0]])
        var kept = AskThread(api: .responses, model: "official", question: "q", context: #"{"projects":[]}"#,
                             history: [], tools: [], locale: nil, timeZone: nil, access: access)
        func fresh(_ turn: AskTurn, scope: AskAccess? = nil, memory: String? = nil, model: String = "official") -> Bool {
            AskStore.startsFreshOnRetry(turn, kept: kept, currentModel: model, access: scope ?? access, memory: memory)
        }
        var stopped = AskTurn(question: "q")
        stopped.status = .stopped
        kept.attemptedAt = stopped.askedAt
        XCTAssertTrue(fresh(stopped))
        XCTAssertTrue(AskStore.tracksRetryStart(for: stopped))

        var interrupted = AskTurn(question: "q")
        interrupted.status = .failed
        interrupted.failure = .interrupted
        kept.attemptedAt = interrupted.askedAt
        XCTAssertFalse(fresh(interrupted))
        XCTAssertTrue(AskStore.startsFreshOnRetry(interrupted, kept: kept, currentModel: "official", access: access,
                                                  memory: nil, after: interrupted.askedAt))
        XCTAssertFalse(AskStore.tracksRetryStart(for: interrupted))
        XCTAssertTrue(fresh(interrupted, scope: reduced))
        kept.access = nil
        XCTAssertTrue(fresh(interrupted), "A legacy checkpoint has no proof of project access.")
        kept.access = reduced
        kept.memory = "Old note"
        XCTAssertTrue(fresh(interrupted, scope: reduced))
        XCTAssertTrue(fresh(interrupted, scope: reduced, memory: "New note"))
        XCTAssertFalse(fresh(interrupted, scope: reduced, memory: "Old note"))
        kept.access = access
        kept.memory = nil

        var failed = AskTurn(question: "q")
        failed.status = .failed
        failed.failure = .offline
        kept.attemptedAt = failed.askedAt
        XCTAssertFalse(fresh(failed))
        XCTAssertTrue(AskStore.tracksRetryStart(for: failed))
        XCTAssertTrue(fresh(failed, model: "other"))
        failed.failure = AskFailure(code: "state")
        XCTAssertTrue(fresh(failed))
    }

    func testAutomaticResumeRequiresTheSameUnfinishedReadOnlyAttempt() throws {
        let access = AskAccess(projects: [DemoWorld.projects[0]])
        let instant = Date(timeIntervalSinceReferenceDate: 815_123_456.1234567)
        var turn = AskTurn(question: "q", askedAt: instant, access: access.stamp, status: .failed, failure: .interrupted)
        var thread = AskThread(api: .responses, model: "official", question: "q", context: "{}", history: [],
                               tools: [], locale: nil, timeZone: nil, access: access)
        thread.attemptedAt = turn.askedAt
        func resume(_ kept: AskThread?, memory: String? = nil) -> Bool {
            let fresh = AskStore.startsFreshOnRetry(turn, kept: kept, currentModel: "official", access: access, memory: memory)
            return AskStore.mayResumeAutomatically(turn, kept: kept, fresh: fresh, access: access.stamp)
        }
        // The two files save independently. Matching the exact attempt must survive both trips to disk.
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let conversations = FileStore<[AskConversation]>(directory: directory, name: "conversations.json")
        let checkpoint = FileStore<AskThread>(directory: directory, name: "thread.json")
        conversations.save([AskConversation(demo: false, turns: [turn])])
        checkpoint.save(thread)
        turn = try XCTUnwrap(conversations.load()?.first?.turns.first)
        thread = try XCTUnwrap(checkpoint.load())
        XCTAssertEqual(turn.askedAt, instant)
        XCTAssertEqual(thread.attemptedAt, instant)
        XCTAssertTrue(resume(thread), "A known first call can resume even before it received its first token.")
        XCTAssertFalse(resume(nil))
        XCTAssertFalse(resume(thread, memory: "Changed while away"))
        thread.attemptedAt = turn.askedAt.addingTimeInterval(-1)
        XCTAssertFalse(resume(thread))
        thread.attemptedAt = turn.askedAt
        turn.access = nil
        XCTAssertFalse(resume(thread))
        turn.access = access.stamp
        turn.tasks = [UUID()]
        XCTAssertFalse(resume(thread))
        turn.tasks = nil
        turn.memory = [MemoryChange(.init(note: MemoryNote(text: "Saved", fromChat: true), kind: .saved))]
        XCTAssertFalse(resume(thread))
        turn.memory = nil
        turn.changes = [AskChange(id: "a", projectId: nil, verb: .update, object: .card, name: "Test", summary: "Test", confirm: false)]
        XCTAssertFalse(resume(thread))
        turn.changes = nil
        turn.steps = [AskStep(id: "call", title: "Read")]
        XCTAssertFalse(resume(thread), "An unrecorded step might be a partially completed write.")
        for name in [TaskTools.list, TaskTools.create, TaskTools.update, TaskTools.delete, "app_change", "unknown"] {
            let step = #"{"callId":"call","name":"\#(name)","arguments":{},"output":"{}"}"#
            thread.steps = [try JSONDecoder().decode(AskThread.Step.self, from: Data(step.utf8))]
            XCTAssertEqual(resume(thread), name == TaskTools.list, name)
            XCTAssertEqual(AskStore.onlyRead(turn, thread: thread), name == TaskTools.list, name)
        }
        thread.steps = []
        turn.steps = []
        thread.items.append(["type": "message", "role": "assistant"])
        XCTAssertFalse(resume(thread), "A completed answer might already have saved notes.")
    }

    func testChangedCountingAndAnUnverifiedCheckpointRequireAFreshAttempt() throws {
        let project = DemoWorld.projects[0]
        let grants = AskAccess(projects: [project])
        let initial = try XCTUnwrap(AskCounting(projects: [project]).stamp)
        var turn = AskTurn(question: "Counts?", access: grants.stamp, counting: initial, status: .failed, failure: .interrupted)
        var kept = AskThread(api: .responses, model: "official", question: turn.question, context: "OLD",
                             history: [], tools: [], locale: nil, timeZone: nil, access: grants, counting: initial)
        kept.attemptedAt = turn.askedAt
        func fresh(_ counting: Data?) -> Bool {
            AskStore.startsFreshOnRetry(turn, kept: kept, currentModel: "official", access: grants, memory: nil, counting: counting)
        }
        XCTAssertFalse(fresh(initial))
        var changed = project
        changed.metrics.activityEvent = "other_activity"
        let current = AskCounting(projects: [changed]).stamp
        XCTAssertNotEqual(initial, current)
        XCTAssertTrue(fresh(current))
        XCTAssertFalse(AskStore.mayResumeAutomatically(turn, kept: kept, fresh: fresh(current), access: grants.stamp))
        kept.counting = nil
        XCTAssertTrue(fresh(initial))
        turn.counting = nil
        XCTAssertTrue(fresh(initial))
        XCTAssertFalse(fresh(nil), "A project with no tracked metrics needs no additional proof.")
        kept.counting = Data()
        turn.counting = Data()
        XCTAssertTrue(fresh(initial), "A mixed turn stays invalid after undo.")
    }

    func testEarlierDataExpiresWhenCountingChangesButOrdinaryConversationRemains() throws {
        let projects = [DemoWorld.projects[0]]
        let access = AskAccess(projects: projects).stamp
        let current = try XCTUnwrap(AskCounting(projects: projects).stamp)
        var prior = AskTurn(question: "Earlier", access: access, status: .done, steps: [.init(id: "s", title: "Read")],
                            answer: AskAnswer(answer: "Earlier result"))
        let chat = AskTurn(question: "Hello", access: access, status: .done, answer: AskAnswer(answer: "Hi"))
        func history() throws -> [UUID] {
            let conversation = AskConversation(demo: false, turns: [prior, chat])
            let data = try JSONEncoder().encode(conversation)
            let saved = try JSONDecoder().decode(AskConversation.self, from: data)
            XCTAssertEqual(saved.turns.first?.answer?.answer, prior.answer?.answer)
            return AskStore.history(before: 2, in: saved, projects: projects, access: access, counting: current).compactMap(\.turnId)
        }
        XCTAssertEqual(try history(), [chat.id])
        prior.counting = Data([0])
        XCTAssertEqual(try history(), [chat.id])
        prior.counting = current
        XCTAssertEqual(try history(), [prior.id, chat.id])
        prior.steps = []
        prior.photoCount = 1
        prior.counting = nil
        XCTAssertEqual(try history(), [chat.id])
    }

    func testHistoryDoesNotReplayOldScopeOrUnverifiedPhotos() {
        let projects = Array(DemoWorld.projects.prefix(2))
        let scope = AskAccess(projects: [projects[0]]).stamp
        var first = AskTurn(question: "Earlier", photoCount: 2, access: scope, status: .done, answer: AskAnswer(answer: "Earlier answer"))
        var restricted = AskTurn(question: "Private", photoCount: 1, access: AskAccess(projects: projects).stamp, status: .done, answer: AskAnswer(answer: "Private answer"))
        let last = AskTurn(question: "Now", photoCount: 1, access: scope, status: .done, answer: AskAnswer(answer: "Current answer"))
        func history() -> [AskHistoryTurn] {
            let conversation = AskConversation(demo: false, turns: [first, restricted, last])
            return AskStore.history(before: conversation.turns.count, in: conversation, projects: [projects[0]], access: scope)
        }
        XCTAssertEqual(history().map(\.turnId), [last.id])
        restricted.access = nil
        XCTAssertEqual(history().map(\.turnId), [last.id])
        restricted.access = scope
        XCTAssertEqual(history().map(\.turnId), [first.id, restricted.id, last.id])
        let previous = AskConversation(demo: false, turns: [first, restricted, last])
        XCTAssertTrue(AskStore.history(before: 3, in: previous, projects: [projects[0]], access: scope, after: last.askedAt).isEmpty)
        first.access = nil
        XCTAssertEqual(history().map(\.photoCount), [1, 1])
    }

    func testLegacyPermissionOnlyMigratesForInstallsWithNoModelSelection() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = AskOwnModels.consentKey
        XCTAssertNil(AskOwnModels.consent(in: defaults, usedOwnModel: false))
        defaults.set(true, forKey: key)
        XCTAssertEqual(AskOwnModels.consent(in: defaults, usedOwnModel: false), AskOwnModels.official)
        XCTAssertEqual(defaults.data(forKey: key), AskOwnModels.official)
        defaults.set(Data("null".utf8), forKey: "askOwnModel")
        defaults.set(true, forKey: key)
        XCTAssertEqual(AskOwnModels.consent(in: defaults, usedOwnModel: false), AskOwnModels.official)
        defaults.set(true, forKey: key)
        XCTAssertNil(AskOwnModels.consent(in: defaults, usedOwnModel: true))
        defaults.set(Data("{}".utf8), forKey: "askOwnModel")
        defaults.set(true, forKey: key)
        XCTAssertNil(AskOwnModels.consent(in: defaults, usedOwnModel: false))
        XCTAssertNil(defaults.object(forKey: key))
        let own = Data(repeating: 1, count: 32)
        defaults.set(own, forKey: key)
        XCTAssertEqual(AskOwnModels.consent(in: defaults, usedOwnModel: false), own)
        XCTAssertNotEqual(own, AskOwnModels.official)
    }

    func testChangingRecipientBlocksNewAndScheduledSendsUntilConfirmed() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = UserDefaults.standard
        let key = AskOwnModels.consentKey
        let previous = defaults.object(forKey: key)
        let photo = defaults.object(forKey: "askPhotoConsent")
        defaults.set(Data(repeating: 1, count: 32), forKey: key)
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let mode = model.settings.demoMode
        defer {
            defaults.set(previous, forKey: key)
            defaults.set(photo, forKey: "askPhotoConsent")
            model.update { $0.demoMode = mode }
            try? FileManager.default.removeItem(at: folder)
        }
        model.update { $0.demoMode = false }
        let store = AskStore(model: model, directory: folder)
        XCTAssertTrue(store.hasSharingConsent)
        XCTAssertFalse(store.consented)
        XCTAssertFalse(store.canSend)
        XCTAssertNil(store.ask(for: ScheduledTask(kind: .ask, schedule: .morning, projects: [], text: "Report")))
        XCTAssertNil(store.ask("Draft", about: nil, from: .typed))
        XCTAssertTrue(store.all.isEmpty)
        let pending = try XCTUnwrap(store.acceptConsent())
        XCTAssertTrue(store.acceptsDestination(of: pending))
        XCTAssertTrue(store.canSend)
        XCTAssertEqual(defaults.data(forKey: key), store.destination)
        XCTAssertTrue(AskStore(model: model, directory: folder).consented)
    }

    func testRecipientProofSeparatesRelayModelEndpointAndAccount() {
        let provider = AskOwnModel(provider: .custom, model: "same", base: "https://first.example/v1")
        let stamp = provider.destination(revision: "a")
        XCTAssertEqual(stamp.count, 32)
        XCTAssertEqual(stamp, provider.destination(revision: "a"))
        XCTAssertNotEqual(stamp, AskOwnModels.official)
        XCTAssertNotEqual(stamp, provider.destination(revision: "b"))
        var changed = provider
        changed.base = "https://second.example/v1"
        XCTAssertNotEqual(stamp, changed.destination(revision: "a"))
        changed = provider
        changed.model = "new"
        XCTAssertNotEqual(stamp, changed.destination(revision: "a"))
        let direct = AskOwnModel(provider: .openai, model: "same")
        let custom = AskOwnModel(provider: .custom, model: "same", base: direct.baseURL?.absoluteString)
        XCTAssertNotEqual(direct.destination(revision: "a"), custom.destination(revision: "a"))
    }

    func testCheckpointAndVisibleHistoryMustBothMatchTheRecipient() throws {
        let projects = [DemoWorld.projects[0]]
        let grants = AskAccess(projects: projects)
        let first = Data([1]), second = Data([2])
        var turn = AskTurn(question: "Note", photoCount: 1, access: grants.stamp, destination: first, status: .failed, failure: .interrupted)
        var saved = AskThread(api: .chat, model: "same", question: turn.question, context: "{}",
                              history: [], tools: [], locale: nil, timeZone: nil, access: grants, destination: first)
        saved.attemptedAt = turn.askedAt
        func canResume(_ destination: Data) -> Bool {
            let fresh = AskStore.startsFreshOnRetry(turn, kept: saved, currentModel: "same", access: grants,
                                                    memory: nil, destination: destination)
            return AskStore.mayResumeAutomatically(turn, kept: saved, fresh: fresh, access: grants.stamp)
        }
        XCTAssertTrue(canResume(first))
        XCTAssertFalse(canResume(second))
        saved.destination = nil
        XCTAssertFalse(canResume(first))
        saved.destination = first
        turn.destination = nil
        XCTAssertFalse(canResume(first))
        turn.status = .done
        turn.answer = AskAnswer(answer: "Answer")
        func history(_ stamp: Data) -> [AskHistoryTurn] {
            AskStore.history(before: 1, in: AskConversation(demo: false, turns: [turn]), projects: projects,
                             access: grants.stamp, destination: stamp)
        }
        XCTAssertTrue(history(first).isEmpty)
        turn.destination = first
        XCTAssertEqual(history(first).first?.photoCount, 1)
        XCTAssertTrue(history(second).isEmpty)
    }

    func testResumeCandidatesAreBoundedAndExpireIndependentlyOfHistory() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var index = AskStore.Interruptions()
        let turns = (0...AskStore.keep).map { offset in
            AskTurn(question: "Interrupted", askedAt: now.addingTimeInterval(-Double(offset)), status: .failed, failure: .interrupted)
        }
        for turn in turns.reversed() { index.track(turn, now: now) }
        let recent = index.candidates(now: now)
        XCTAssertEqual(recent.count, AskStore.keep)
        XCTAssertFalse(recent.contains(turns.last!.id))
        index.remove(turns[0].id)
        var completed = turns[1]
        completed.status = .done
        index.track(completed, now: now)
        XCTAssertEqual(index.candidates(now: now).count, AskStore.keep - 2)
        XCTAssertTrue(index.candidates(now: now.addingTimeInterval(600)).isEmpty)
    }

    func testCachedMetricExplanationsUseTheSameSourceCountingAndConsent() throws {
        var project = DemoWorld.projects[0]
        let access = AskAccess(projects: [project]).stamp
        let counting = try XCTUnwrap(AskCounting(projects: [project]).stamp)
        var turn = AskTurn(question: "How?", access: access, status: .done, answer: AskAnswer(answer: "Source A"), topic: "metric")
        func matches(demo: Bool = false, after revocation: Date = .distantPast) -> Bool {
            let chat = AskConversation(demo: demo, turns: [turn])
            return AskStore.explanation("metric", in: [chat], demo: demo, projects: [project], after: revocation) == chat.id
        }
        XCTAssertFalse(matches(), "An old explanation without a counting stamp needs a fresh read.")
        turn.counting = counting
        XCTAssertTrue(matches())
        turn.attachments = [.screenChart(id: "old", title: "Old", about: "", values: [:],
                                         visual: nil, project: project.id, readAt: .now)]
        XCTAssertFalse(matches())
        turn.attachments = nil
        XCTAssertFalse(matches(after: turn.askedAt))
        project.name = "Renamed"
        XCTAssertTrue(matches())
        let zone = project.posthog?.timeZone == "UTC" ? "Asia/Tokyo" : "UTC"
        project.posthog?.timeZone = zone
        XCTAssertFalse(matches())
        turn.counting = AskCounting(projects: [project]).stamp
        XCTAssertTrue(matches())
        project.posthog?.projectId += 1
        turn.counting = AskCounting(projects: [project]).stamp
        XCTAssertFalse(matches(), "Matching counting cannot authorize another resource.")
        turn.access = nil
        turn.counting = nil
        XCTAssertFalse(matches(demo: true))
        turn.byRules = true
        XCTAssertTrue(matches(demo: true))
        let other = AskTurn(question: "Other", status: .done, answer: AskAnswer(answer: "Other"))
        let long = AskConversation(demo: true, turns: [other] + Array(repeating: turn, count: 500))
        let opening = AskConversation(demo: true, turns: [turn, other])
        func cached(_ history: [AskConversation]) -> UUID? {
            AskStore.explanation("metric", in: history, demo: true, projects: [project], after: .distantPast)
        }
        XCTAssertNil(cached([long]))
        XCTAssertEqual(cached([opening, long]), opening.id)
        XCTAssertNil(cached([opening] + Array(repeating: long, count: AskStore.keep)))
    }

    func testAScopedBriefStoresTheCountingForItsOwnProject() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let store = AskStore(model: model, directory: folder)
        let project = try XCTUnwrap(model.projects.first)
        var task = ScheduledTask(kind: .brief, schedule: .morning)
        let all = await Brief.make(task, projects: model.projects) { call in
            AskToolResult(callId: call.id, output: "{}", title: "Local")
        }
        let original = store.deliver(all, question: "All", seconds: 0, for: task, projects: model.projects)
        task.projects = [project.id]
        let brief = await Brief.make(task, projects: model.projects) { call in
            AskToolResult(callId: call.id, output: "{}", title: "Local")
        }
        let delivered = store.deliver(brief, question: "Brief", seconds: 0, for: task, projects: model.projects)
        XCTAssertNotEqual(delivered.conversation, original.conversation)
        XCTAssertEqual(store.conversation(ofTask: task)?.projectId, project.id)
        let deadline = ContinuousClock.now + .seconds(3)
        while history.load()?.count != 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let saved = try XCTUnwrap(history.load()?.first(where: { $0.id == delivered.conversation })?.turns.last)
        XCTAssertEqual(saved.id, delivered.turn)
        XCTAssertEqual(saved.counting, AskCounting(projects: [project]).stamp)
        XCTAssertNotEqual(saved.counting, AskCounting(projects: model.projects).stamp)
        XCTAssertEqual(saved.access, AskAccess(projects: [project]).stamp)
        XCTAssertEqual(saved.destination, store.destination)
        try FileManager.default.removeItem(at: folder)
    }

    func testMemoryChangeReadsLegacyRowsAndRoundTripsCorrections() throws {
        let old = MemoryNote(text: "Previous", fromChat: true)
        var corrected = old
        corrected.text = "Current"
        let legacy = MemoryChange(.init(note: old, kind: .saved))
        let update = MemoryChange(.init(note: corrected, kind: .saved, previous: old))
        let data = try JSONEncoder().encode([legacy, update])
        let restored = try JSONDecoder().decode([MemoryChange].self, from: data)
        XCTAssertNil(restored[0].previous)
        XCTAssertEqual(restored[1].operation, update.operation)
    }

    func testFeedbackExcludesMemoryWrites() throws {
        var answer = AskAnswer(answer: "OK", remember: [AskNote(text: "Private preference")], forget: ["abcd12"])
        answer.summaryParagraphs = 1
        answer.explorations = [AskExploration(callId: "old", panel: .init(style: .split, labels: ["A"], rows: []),
                                              detail: .init(question: "Closed?", answer: "Not displayed."))]
        let result = AskStore.reportedAnswer(answer)
        XCTAssertNil(result["explorations"])
        XCTAssertNil(result["summaryParagraphs"])
        XCTAssertEqual(result["answer"]?.string, "OK")
        XCTAssertEqual(result["remember"]?.items, [])
        XCTAssertEqual(result["forget"]?.items, [])
    }

    func testMemoryScopesKeepDuplicateNamesAndMissingProjectsDistinct() {
        let one = Project(name: "Twin", tint: .ink, links: [])
        let two = Project(name: "Twin", tint: .ink, links: [])
        let reserved = Project(name: String(localized: "全部项目"), tint: .ink, links: [])
        let scopes = MemoryScopes(projects: [one, two, reserved], canRead: { $0.id == one.id })
        XCTAssertNotEqual(scopes.label(for: reserved.id), scopes.label(for: nil))
        XCTAssertNotEqual(scopes.label(for: one.id), scopes.label(for: two.id))
        XCTAssertNotEqual(scopes.label(for: UUID()), scopes.label(for: nil))
        XCTAssertEqual(scopes.choices, [one.id])
        XCTAssertFalse(scopes.allows(two.id))
    }

    func testDeferredCountingKeepsTheWorkspaceThatNamedEachProject() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previous = model.settings.demoMode
        defer { model.update { $0.demoMode = previous } }
        model.update { $0.demoMode = true }
        let memory = MemoryStore(model: model)
        let before = model.projects
        let first = memory.scopes
        var changed = try XCTUnwrap(before.first)
        XCTAssertEqual(first.label(for: changed.id), changed.name)
        XCTAssertTrue(memory.scopes === first)
        changed.name = "Renamed"
        changed.metrics.activityEvent = "new_event"
        model.save(project: changed)
        let next = memory.scopes
        XCTAssertFalse(first === next)
        XCTAssertEqual(next.label(for: changed.id), changed.name)
        XCTAssertEqual(first.counting.stamp, AskCounting(projects: before).stamp)
        XCTAssertNotEqual(first.counting.stamp, next.counting.stamp)
        XCTAssertEqual(next.counting.stamp, AskCounting(projects: model.projects).stamp)
    }

    func testReconfirmingASourceOnlyAppliesToTheDisplayedVersion() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let memory = ask.memory
        let project = try XCTUnwrap(model.projects.first)
        let id = project.id
        var old = project
        old.posthog?.projectId += 10
        let fact = "Activation means \(UUID())"
        let answer = AskAnswer(answer: "Saved", remember: [.init(text: fact, definition: .event, quote: fact)])
        let change = try XCTUnwrap(memory.apply(answer, projects: [old], scope: id, question: fact)?.first)
        defer { memory.delete(change.note.id) }
        XCTAssertTrue(memory.canUndo(MemoryChange(change)))
        XCTAssertNotNil(memory.scopes.warning(for: change.note))
        XCTAssertNotEqual(memory.context(for: [project])?.contains(fact), true)
        XCTAssertFalse(memory.save(fact, projectId: nil, replacing: change.note))
        XCTAssertFalse(memory.save(fact, projectId: id, replacing: change.note, confirmedSource: change.note.basis?.stamp))
        let current = try XCTUnwrap(memory.scopes.counting.basis(for: .event, in: id))
        XCTAssertTrue(memory.save(fact, projectId: id, replacing: change.note, confirmedSource: current))
        let edited = try XCTUnwrap(memory.note(change.note.id))
        XCTAssertNil(memory.scopes.warning(for: edited))
        XCTAssertEqual(edited.created, change.note.created)
        XCTAssertFalse(memory.canUndo(MemoryChange(change)))
        XCTAssertEqual(memory.context(for: [project])?.contains(fact), true)
        XCTAssertEqual(memory.notes.filter { $0.text == fact }.count, 1)
    }

    func testAQuestionRejectsExternalMetricChangesAndAllowsOnlyItsApprovedEdit() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let project = try XCTUnwrap(model.projects.first)
        let before = AskInputs(ask, scope: project.id)
        let all = AskInputs(ask, scope: nil)
        var edit = project
        edit.metrics.activityEvent = "changed_active"
        model.saveEdits(edit, from: project, source: .manual)
        XCTAssertThrowsError(try before.validate(in: ask))
        XCTAssertThrowsError(try all.validate(in: ask))
        all.acceptApprovedCounting(in: ask, project: UUID())
        XCTAssertThrowsError(try all.validate(in: ask))
        all.acceptApprovedCounting(in: ask, project: project.id)
        XCTAssertNoThrow(try all.validate(in: ask))
        XCTAssertEqual(all.counting, Data())
        XCTAssertEqual(all.definitions.stamp, AskCounting(projects: ask.projects(for: nil)).stamp)
        XCTAssertThrowsError(try before.validate(in: ask))
    }

    func testOnlyAnApprovedFirstConnectionCanExpandCountingWithinAQuestion() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let demo = try XCTUnwrap(model.projects.first)
        let github = SourceLink(connector: .github, connectionId: UUID(), resourceId: "example/project", name: "Code")
        var code = demo
        code.links = [github]
        code.metrics = .init(newUsers: .firstSeen, revenue: .none)
        model.saveEdits(code, from: demo, source: .manual)
        let id = code.id
        let first = AskInputs(ask, scope: id)
        XCTAssertNil(first.counting)
        let offer = AppOffer(id: "link", kind: .connect, projectId: id, connector: .posthog,
                             why: "Read analytics", status: .waiting, waits: true)
        let waiting = AskOfferSession(offer, turn: AskTurn(question: "Count new users"), inputs: first)
        XCTAssertTrue(waiting.open())
        var connected = code
        connected.posthog = demo.posthog
        connected.metrics.newUsers = .event("joined")
        model.saveEdits(connected, from: code, source: .manual)
        XCTAssertThrowsError(try first.validate(in: ask))
        XCTAssertFalse(first.acceptApprovedConnection(in: ask, project: id, connector: .stripe))
        XCTAssertFalse(waiting.accept(in: ask))
        waiting.saved(id, .posthog)
        XCTAssertTrue(waiting.accept(in: ask))
        XCTAssertFalse(first.acceptApprovedConnection(in: ask, project: id, connector: .posthog))
        XCTAssertNoThrow(try first.validate(in: ask))
        XCTAssertEqual(first.counting, Data())
        XCTAssertNotNil(first.definitions.basis(for: .event, in: id))
        XCTAssertEqual(first.stamp, AskAccess(projects: [connected]).stamp)

        let next = AskInputs(ask, scope: nil)
        var billing = connected
        billing.links.append(SourceLink(connector: .stripe, connectionId: UUID(), resourceId: "test:example",
                                        name: "Demo", details: ["currency": "USD"]))
        billing.metrics.revenue = .stripe
        var replaced = billing
        replaced.posthog?.projectId += 1
        model.saveEdits(replaced, from: connected, source: .manual)
        XCTAssertFalse(next.acceptApprovedConnection(in: ask, project: id, connector: .stripe))
        XCTAssertThrowsError(try next.validate(in: ask))
        var edited = billing
        edited.metrics.newUsers = .event("another_event")
        model.saveEdits(edited, from: replaced, source: .manual)
        XCTAssertFalse(next.acceptApprovedConnection(in: ask, project: id, connector: .stripe))
        model.saveEdits(billing, from: edited, source: .manual)
        XCTAssertTrue(next.acceptApprovedConnection(in: ask, project: id, connector: .stripe))
        XCTAssertNoThrow(try next.validate(in: ask))
        XCTAssertEqual(next.counting, Data())
        XCTAssertNotNil(next.definitions.basis(for: .revenue, in: id))
    }

    func testMemoryEditsProtectOtherNotesAndMakeAnOldUndoStale() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let memory = ask.memory
        let first = try XCTUnwrap(model.projects.first)
        let second = try XCTUnwrap(model.projects.dropFirst().first)
        let text = "Use local time \(UUID())"
        let saved = memory.apply(AskAnswer(answer: "OK", remember: [AskNote(text: text, quote: text)]),
                                 projects: [first], scope: first.id, question: text)
        let original = try XCTUnwrap(saved?.first)
        defer { memory.delete(original.note.id) }
        XCTAssertTrue(memory.canUndo(MemoryChange(original)))
        XCTAssertFalse(memory.save("Changed", projectId: UUID(), replacing: original.note))
        XCTAssertTrue(memory.save(text, projectId: second.id))
        let another = try XCTUnwrap(memory.notes.last)
        defer { memory.delete(another.id) }
        XCTAssertFalse(memory.save(text, projectId: second.id, replacing: original.note))
        XCTAssertTrue(memory.save("Changed \(text)", projectId: nil, replacing: original.note))
        let edited = try XCTUnwrap(memory.note(original.note.id))
        XCTAssertNil(edited.projectId)
        XCTAssertEqual(edited.created, original.note.created)
        XCTAssertFalse(edited.fromChat)
        XCTAssertFalse(memory.save("Stale form", projectId: first.id, replacing: original.note))
        XCTAssertFalse(memory.canUndo(MemoryChange(original)))
        memory.undo(MemoryChange(original))
        XCTAssertEqual(memory.note(original.note.id), edited)
        XCTAssertEqual(memory.note(another.id), another)
    }

    func testOnlyChangesToVisibleNotesInvalidateAnActiveQuestion() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let visible = try XCTUnwrap(model.projects.first)
        let hidden = try XCTUnwrap(model.projects.dropFirst().first)
        let first = AskInputs(ask, scope: visible.id)
        XCTAssertTrue(ask.memory.save("Unrelated \(UUID())", projectId: hidden.id))
        let hiddenNote = try XCTUnwrap(ask.memory.notes.last)
        defer { ask.memory.delete(hiddenNote.id) }
        XCTAssertNoThrow(try first.validate(in: ask))
        XCTAssertTrue(ask.memory.save("For this question \(UUID())", projectId: visible.id))
        let visibleNote = try XCTUnwrap(ask.memory.notes.last)
        defer { ask.memory.delete(visibleNote.id) }
        XCTAssertThrowsError(try first.validate(in: ask))
        let second = AskInputs(ask, scope: visible.id)
        XCTAssertTrue(second.memory?.contains(visibleNote.text) == true)
        XCTAssertFalse(second.memory?.contains(hiddenNote.text) == true)
        XCTAssertNoThrow(try second.validate(in: ask))
        let chart = AskAttachment.screenChart(id: "private", title: "Private", about: "", values: .null, visual: nil, project: hidden.id, readAt: .now)
        XCTAssertFalse(second.permits([chart], in: ask))
        var aggregate = chart
        aggregate.projectId = nil
        XCTAssertFalse(AskInputs(ask, scope: nil).permits([aggregate], in: ask))
        aggregate.authorization = .init(projects: model.moneyProjects.filter { $0.metrics.revenue != .none })
        XCTAssertFalse(second.permits([aggregate], in: ask))
        XCTAssertTrue(AskInputs(ask, scope: nil).permits([aggregate], in: ask))
        var expired = chart
        expired.projectId = visible.id
        expired.originTurn = UUID()
        XCTAssertFalse(second.permits([expired], in: ask))
        let original = ask.attached
        ask.attachHere(expired, from: .answer)
        XCTAssertEqual(ask.attached, original)
        XCTAssertEqual(ask.projectIssue?.code, "invalid")
        ask.memory.delete(visibleNote.id)
        XCTAssertThrowsError(try second.validate(in: ask))
    }

    func testAnExplanationKeepsItsCacheKeyThroughTheConsentHandoff() throws {
        let defaults = UserDefaults.standard
        let consent = defaults.object(forKey: "askConsent")
        let photos = defaults.object(forKey: "askPhotoConsent")
        defer {
            defaults.set(consent, forKey: "askConsent")
            defaults.set(photos, forKey: "askPhotoConsent")
        }
        defaults.set(false, forKey: "askConsent")
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previous = model.settings.demoMode
        defer { model.update { $0.demoMode = previous } }
        model.update { $0.demoMode = false }
        let ask = AskStore(model: model)
        XCTAssertNil(ask.ask("Explain", about: nil, from: .attached, topic: "explain-test"))
        let pending = try XCTUnwrap(ask.acceptConsent())
        XCTAssertEqual(pending.topic, "explain-test")
        XCTAssertNil(ask.acceptConsent())
    }

    func testOrdinaryAttachmentsCannotAcquireNewGrantsWhilePickingOrAwaitingConsent() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previous = model.settings.demoMode
        defer { model.update { $0.demoMode = previous } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let original = try XCTUnwrap(model.projects.first)
        let raw = AskAttachment.screenChart(id: "chart", title: "Snapshot", about: "Apples", values: ["total": 24],
                                            visual: nil, project: original.id, readAt: .now)
        let picked = try XCTUnwrap(ask.selectedAttachment(raw, in: nil))
        let waiting = AskStore.Waiting(destination: ask.destination, request: .question("Explain", project: original.id, conversation: nil,
                                                         attachments: [picked], photos: [], entry: .attached), topic: "explain")
        let inputs = AskInputs(ask, scope: original.id)
        XCTAssertTrue(inputs.permits([picked], in: ask))
        var other = try XCTUnwrap(model.projects.last)
        other.posthog?.projectId += 5
        model.save(project: other)
        XCTAssertNoThrow(try inputs.validate(in: ask))
        XCTAssertTrue(inputs.permits([picked], in: ask))
        var moved = original
        moved.posthog?.projectId += 10
        model.save(project: moved)
        XCTAssertNil(ask.selectedAttachment(picked, in: nil))
        ask.setAttached([picked], from: .picker)
        XCTAssertTrue(ask.attached.isEmpty)
        XCTAssertFalse(AskInputs(ask, scope: original.id).permits([picked], in: ask))
        guard case let .question(text, id, chat, items, photos, entry) = waiting.request else { return XCTFail() }
        XCTAssertNil(ask.ask(text, about: id, in: chat, attachments: items, photos: photos, from: entry, topic: waiting.topic))
        XCTAssertEqual(ask.projectIssue?.code, "invalid")
        var edited = original
        edited.metrics.activityEvent = "different_activity"
        model.save(project: edited)
        XCTAssertNil(ask.selectedAttachment(picked, in: nil))
        model.save(project: original)
        XCTAssertTrue(inputs.permits([picked], in: ask))
        let sent = try XCTUnwrap(ask.ask(text, about: id, in: chat, attachments: items, photos: photos, from: entry, topic: waiting.topic))
        XCTAssertEqual(ask.all.last?.turns.first?.id, sent)
        XCTAssertEqual(ask.all.last?.turns.first?.topic, "explain")
        if let id = ask.all.last?.id { ask.delete(id) }
    }

    func testCombinedRevenueRejectsALostProjectBeforeSendAndRetry() async throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previous = model.settings.demoMode
        defer { model.update { $0.demoMode = previous } }
        model.update { $0.demoMode = true }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
        let shown = model.moneyProjects.filter { $0.metrics.revenue != .none }
        XCTAssertGreaterThan(shown.count, 1)
        let page = MoneyPage(model: model, period: .month, day: nil, picked: nil)
        let item = page.attachment(by: .country, parts: [], period: .month, picked: nil)
        XCTAssertNil(item.projectId)
        XCTAssertEqual(item.authorization, AskAttachment.Authorization(projects: shown))
        let turn = AskTurn(question: "Why?", attachments: [item], access: AskAccess(projects: model.projects).stamp,
                           counting: AskCounting(projects: model.projects).stamp, status: .failed, failure: .interrupted)
        let chat = AskConversation(demo: true, turns: [turn])
        history.save([chat])
        let ask = AskStore(model: model, directory: folder)
        ask.attach(item, from: .pageMenu)
        XCTAssertEqual(ask.attached, [item])
        XCTAssertFalse(AskInputs(ask, scope: shown.first?.id).permits([item], in: ask))
        XCTAssertTrue(AskInputs(ask, scope: nil).permits([item], in: ask))
        var missing = try XCTUnwrap(shown.last)
        missing.includeInRefresh = false
        model.save(project: missing)
        XCTAssertFalse(AskInputs(ask, scope: nil).permits([item], in: ask))
        XCTAssertNil(ask.ask("Why?", about: nil, attachments: ask.attached, from: .typed))
        XCTAssertEqual(ask.projectIssue?.code, "invalid")
        XCTAssertEqual(ask.all.count, 1)
        ask.retry(turn.id)
        XCTAssertEqual(ask.conversation(chat.id)?.turns.last?.failure, .attachment)
        let deadline = ContinuousClock.now + .seconds(3)
        while history.load()?.first?.turns.last?.failure != .attachment && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let saved = try XCTUnwrap(history.load()?.first?.turns.last)
        XCTAssertEqual(saved.failure, .attachment)
        XCTAssertEqual(saved.attachments?.first?.authorization, item.authorization)
        XCTAssertEqual(saved.questionId, turn.questionId)
        try FileManager.default.removeItem(at: folder)
    }

    func testAnOlderUnverifiedAttachmentStaysLocalEvenWithMatchingTurnGrants() throws {
        let projects = [DemoWorld.projects[0]]
        let grants = AskAccess(projects: projects).stamp
        let counting = AskCounting(projects: projects).stamp
        let legacy = AskAttachment.screenChart(id: "before", title: "Legacy", about: "", values: [:], visual: nil,
                                               project: projects[0].id, readAt: .now)
        let turn = AskTurn(question: "Old", attachments: [legacy], access: grants, counting: counting,
                           status: .done, answer: AskAnswer(answer: "Local answer"))
        let stored = try JSONEncoder().encode(AskConversation(demo: false, turns: [turn]))
        let chat = try JSONDecoder().decode(AskConversation.self, from: stored)
        XCTAssertEqual(chat.turns.first?.answer?.answer, "Local answer")
        XCTAssertEqual(chat.turns.first?.attachments, [legacy])
        XCTAssertTrue(AskStore.history(before: 1, in: chat, projects: projects, access: grants, counting: counting).isEmpty)
    }
}
