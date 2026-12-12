import SnuffleKit
import XCTest
@testable import Snuffle

/// Every scheduled question here runs on the phone in demo mode.
@MainActor
final class AskTaskScopeTests: XCTestCase {
    func testChangingATasksProjectChoosesTheMatchingHistoryEvenAfterReload() async throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let first = try XCTUnwrap(model.projects.first)
        let second = try XCTUnwrap(model.projects.dropFirst().first)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = FileStore<[AskConversation]>(directory: folder, name: "conversations.json")
        let store = AskStore(model: model, directory: folder)
        var task = ScheduledTask(kind: .ask, schedule: .morning, text: "All projects")
        let original = try XCTUnwrap(store.ask(for: task))
        XCTAssertNil(store.conversation(ofTask: task)?.projectId)
        task.projects = [first.id]
        task.text = "First question"
        XCTAssertNil(store.conversation(ofTask: task))
        let firstRun = try XCTUnwrap(store.ask(for: task))
        XCTAssertNotEqual(firstRun.conversation, original.conversation)
        XCTAssertEqual(store.conversation(ofTask: task)?.projectId, first.id)
        XCTAssertEqual(store.conversation(ofTask: task)?.turns.map(\.question), ["First question"])
        task.projects = [second.id]
        task.text = "Second question"
        let secondRun = try XCTUnwrap(store.ask(for: task))
        XCTAssertNotEqual(secondRun.conversation, firstRun.conversation)
        XCTAssertEqual(store.conversation(ofTask: task)?.projectId, second.id)
        XCTAssertEqual(store.conversation(ofTask: task)?.turns.map(\.question), ["Second question"])
        task.projects = [first.id]
        task.text = "First again"
        let again = try XCTUnwrap(store.ask(for: task))
        XCTAssertEqual(again.conversation, firstRun.conversation)
        let deadline = ContinuousClock.now + .seconds(3)
        while history.load()?.first(where: { $0.id == again.conversation })?.turns.last?.id != again.turn,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let loaded = AskStore(model: model, directory: folder)
        XCTAssertEqual(loaded.conversation(ofTask: task)?.turns.map(\.question), ["First question", "First again"])
        task.projects = []
        XCTAssertEqual(loaded.conversation(ofTask: task)?.id, original.conversation)
        XCTAssertEqual(loaded.conversation(ofTask: task)?.turns.map(\.question), ["All projects"])
        task.projects = [first.id, second.id]
        XCTAssertNil(loaded.ask(for: task), "A subset must never become an all-project question")
    }
}
