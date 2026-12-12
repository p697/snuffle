import SnuffleKit
import XCTest
@testable import Snuffle

/// 改动记录: what it keeps of the person's and 问问's changes, and taking them back field by field. Run in demo mode,
/// whose arrangement lives in memory.
@MainActor
final class ChangeLogTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func accent(_ before: String, _ after: String) -> AppEdit {
        AppEdit(part: .appearance, fields: [.init(key: "accent", before: .string(before), after: .string(after))])
    }

    func testThePersonsQuickTapsAreOneChange() {
        var log = ChangeLog()
        log.add(accent("lemon", "mint"), source: .person, at: start)
        log.add(accent("mint", "peach"), source: .person, at: start.addingTimeInterval(30))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].edit.fields, [.init(key: "accent", before: "lemon", after: "peach")])
        log.add(accent("peach", "lemon"), source: .person, at: start.addingTimeInterval(60))
        XCTAssertTrue(log.entries.isEmpty, "back where it started: nothing changed")

        log.add(accent("lemon", "mint"), source: .ask, id: "c1", at: start)
        log.add(accent("mint", "peach"), source: .person, at: start.addingTimeInterval(10))
        XCTAssertEqual(log.entries.map(\.source), [.person, .ask], "问问's change stays its own")
        log.add(accent("peach", "lilac"), source: .person, at: start.addingTimeInterval(10 + ChangeLog.together))
        XCTAssertEqual(log.entries.count, 3, "two minutes later is another change")
    }

    func testKeepsTheLatestForSixtyDays() {
        var log = ChangeLog()
        for index in 0..<(ChangeLog.keep + 5) {
            log.add(accent("lemon", "mint"), source: .ask, id: "\(index)", at: start.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(log.entries.count, ChangeLog.keep)
        XCTAssertEqual(log.entries.first?.id, "\(ChangeLog.keep + 4)")
        log.add(accent("mint", "peach"), source: .ask, id: "late", at: start.addingTimeInterval(Double(ChangeLog.days + 1) * 86_400))
        XCTAssertEqual(log.entries.map(\.id), ["late"])
    }

    func testAPersonsChangeIsKeptAndGoesBack() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        XCTAssertTrue(model.changes.isEmpty)

        model.updateToDos { $0.hidden = true }
        XCTAssertTrue(model.toDoLayout.hidden, "demo mode is arranged in memory")
        let entry = try XCTUnwrap(model.changes.first)
        XCTAssertEqual(entry.source, .person)
        XCTAssertEqual(entry.edit.part, .home)
        XCTAssertEqual(entry.edit.fields.map(\.key), ["todo_hidden"])

        XCTAssertEqual(model.undo(entry.edit, entry: entry.id), ["todo_hidden"])
        XCTAssertFalse(model.toDoLayout.hidden)
        XCTAssertEqual(model.changes.count, 1, "taking back is not another change")
        XCTAssertTrue(try XCTUnwrap(model.changes.first).isUndone)

        model.update { $0.demoMode = false }
        model.update { $0.demoMode = true }
        XCTAssertTrue(model.changes.isEmpty, "demo mode starts again from the samples")
    }

    func testLimitedAskCanHideToDosWithoutMovingTheOtherProjects() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let projects = model.projects
        XCTAssertGreaterThan(projects.count, 1)
        let first = try XCTUnwrap(projects.first)
        var state = model.askArrangement(projects: [first], scope: nil)
        XCTAssertEqual(state.scope, .limited)
        XCTAssertEqual(state.projects.map(\.id), [first.id])
        XCTAssertTrue(state.cells.isEmpty)
        let call = AskToolCall(id: "hide", name: AppTools.change, arguments: ["part": "home", "set": #"{"todo_hidden":true}"#])
        let edit = try XCTUnwrap(AppActions.run(call, state: &state, fromTask: false).edit)
        model.apply(state, edit: edit, by: ChangeAuthor(source: .ask, id: call.id, summary: "Hide", conversationId: nil))
        XCTAssertTrue(model.toDoLayout.hidden)
        XCTAssertEqual(model.projects.map(\.id), projects.map(\.id))
        XCTAssertEqual(model.undo(edit, entry: call.id), ["todo_hidden"])
        XCTAssertFalse(model.toDoLayout.hidden)
        XCTAssertEqual(model.projects.map(\.id), projects.map(\.id))
    }

    func testAsksChangeTakesBackOnlyWhatIsStillSo() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let project = try XCTUnwrap(model.projects.first { $0.posthog != nil })

        var state = model.askArrangement(projects: [project], scope: project.id)
        let call = AskToolCall(id: "c1", name: AppTools.change, arguments: .object([
            "part": "card", "project": .string(AskContext.id(project)), "set": .string(#"{"trend":\#(!project.card.trend),"split":\#(!project.card.split)}"#)
        ]))
        let edit = try XCTUnwrap(AppActions.run(call, state: &state, fromTask: false).edit)
        model.apply(state, edit: edit, by: ChangeAuthor(source: .ask, id: call.id, summary: "Bars off", conversationId: nil))
        let changed = try XCTUnwrap(model.projects.first { $0.id == project.id })
        XCTAssertEqual(changed.card.trend, !project.card.trend)
        XCTAssertEqual(model.change("c1")?.source, .ask)
        XCTAssertEqual(model.change("c1")?.summary, "Bars off")
        XCTAssertFalse(AppEditText.lines(edit, in: model.arrangement()).contains { $0.before == $0.after })

        // The person turns the bars back themselves; only the split is still as 问问 left it.
        var card = changed.card
        card.trend = project.card.trend
        model.saveCard(card, for: changed, everywhere: false)
        XCTAssertEqual(model.undo(edit, entry: "c1"), ["split"])
        XCTAssertEqual(model.projects.first { $0.id == project.id }?.card.split, project.card.split)
        XCTAssertEqual(model.change("c1")?.undone, ["split"])
        XCTAssertEqual(model.changes.first?.source, .person, "the person's own change is kept too")
    }
}
