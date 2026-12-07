import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class ToDoReadsTests: XCTestCase {
    /// 待你处理 shows each cell being read from the moment a refresh starts until its source lands; reviews keep the
    /// count they had until then, and a stop ends it all.
    func testCellsReadUntilTheirSourcesLand() async throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        await model.refreshAll()
        await settle(model)
        let before = try XCTUnwrap(model.toDos.card.first { $0.kind == .reviews(project: nil) })

        model.tapRefresh()
        XCTAssertTrue(model.toDoReads.reviews)
        XCTAssertEqual(model.toDoReads.connections, [DemoWorld.demoAccount])
        XCTAssertEqual(model.toDos.card.filter(model.toDoReads.contains).count, model.toDos.card.count, "every cell is read")
        XCTAssertEqual(model.toDos.card.first { $0.id == before.id }, before, "reviews hold until they land")

        await model.refreshAll()
        await settle(model)
        XCTAssertEqual(model.toDoReads, ToDoReads())

        model.tapRefresh()
        XCTAssertNotEqual(model.toDoReads, ToDoReads())
        model.tapRefresh()
        XCTAssertEqual(model.toDoReads, ToDoReads(), "a stop ends every read")
    }

    /// Account numbers can land after the last card.
    private func settle(_ model: AppModel) async {
        let deadline = ContinuousClock.now + .seconds(4)
        while model.toDoReads != ToDoReads() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
