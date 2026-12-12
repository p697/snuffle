import Foundation
import Testing
@testable import SnuffleKit

@Suite("问问's memory")
struct AskMemoryTests {
    static let ferry = ScheduledTaskTests.ferry
    static let lumen = ScheduledTaskTests.lumen
    static let now = Date(timeIntervalSince1970: 1_796_000_000)

    static func apply(_ book: inout MemoryBook, remember: [AskNote] = [], forget: [String] = [], scope: UUID? = nil) -> [MemoryBook.Change] {
        let words = remember.map { note in
            AskNote(text: note.text, project: note.project, quote: "Remember " + note.text)
        }
        let question = words.isEmpty ? "Forget this note" : words.compactMap(\.quote).joined(separator: " ")
        return book.apply(AskAnswer(answer: "OK", remember: words, forget: forget), projects: [ferry, lumen],
                          scope: scope, question: question, now: now) ?? []
    }

    @Test func keepsANoteForTheProjectNamedOrInScope() throws {
        var book = MemoryBook(notes: [])
        let changes = Self.apply(&book, remember: [AskNote(text: "Released 3.2 on Dec 1", project: AskRun.id(of: Self.lumen))])
        let note = try #require(book.notes.first)
        #expect(note.projectId == Self.lumen.id)
        #expect(note.fromChat)
        #expect(note.created == Self.now)
        #expect(changes == [MemoryBook.Change(note: note, kind: .saved)])

        _ = Self.apply(&book, remember: [AskNote(text: "Keep answers short")], scope: Self.ferry.id)
        #expect(book.notes.last?.projectId == Self.ferry.id, "with no project given, the question's")
        #expect(Self.apply(&book, remember: [AskNote(text: "Weeks start on Monday", project: "nope")]).isEmpty)
        #expect(Self.apply(&book, remember: [AskNote(text: "Keep answers short", project: AskContext.id(Self.lumen))], scope: Self.ferry.id).isEmpty)
        #expect(Self.apply(&book, remember: [AskNote(text: "Keep answers short")], scope: UUID()).isEmpty)
        _ = Self.apply(&book, remember: [AskNote(text: "Call me Chestnut", project: "all")], scope: Self.lumen.id)
        #expect(book.notes.count == 3)
        #expect(book.notes.last?.projectId == nil)
        let other = try #require(MemoryBook.context(book.notes, projects: [Self.ferry]))
        #expect(other.contains("Call me Chestnut") && !other.contains("Released 3.2"))
    }

    @Test func keepsTheSameNoteOnce() {
        var book = MemoryBook(notes: [])
        _ = Self.apply(&book, remember: [AskNote(text: "Keep answers short")])
        #expect(Self.apply(&book, remember: [AskNote(text: "keep answers short")]).isEmpty)
        #expect(book.notes.count == 1)
    }

    @Test func aFullMemoryKeepsNothingMoreAndSaysSo() throws {
        var full = MemoryBook(notes: (0..<MemoryNote.limit).map { MemoryNote(text: "Note \($0)", fromChat: false) })
        let changes = Self.apply(&full, remember: [AskNote(text: "One more")])
        #expect(changes.map(\.kind) == [.full])
        #expect(changes.first?.note.text == "One more")
        #expect(full.notes.count == MemoryNote.limit)
        #expect(MemoryNote.clean(String(repeating: "长", count: 300)).count == MemoryNote.maxLength)

        let context = try #require(MemoryBook.context([], projects: [Self.ferry], full: true))
        #expect(context.contains("Memory is full"), "the model knows before it promises")
    }

    @Test func correctionsAreOneUndoableChange() throws {
        let note = MemoryNote(text: "Android does not count", projectId: Self.ferry.id, fromChat: true)
        var book = MemoryBook(notes: [note, MemoryNote(text: "Keep answers short", fromChat: false)])
        #expect(Self.apply(&book, forget: ["nope"]).isEmpty)
        #expect(Self.apply(&book, forget: [""]).isEmpty, "an empty id names every note, so none")
        let changes = Self.apply(&book, remember: [AskNote(text: "Android counts too", project: AskRun.id(of: Self.ferry))], forget: [MemoryBook.shortId(note)])
        #expect(changes.map(\.kind) == [.saved])
        let change = try #require(changes.first)
        #expect(change.previous == note)
        #expect(change.note.id == note.id)
        #expect(book.notes.map(\.text) == ["Keep answers short", "Android counts too"])
        let undone = book.undo(change)
        #expect(undone)
        #expect(book.notes.contains(note))
        #expect(!book.canUndo(change))
    }

    @Test func aCorrectionAtCapacityKeepsScopeAndCannotUndoALaterEdit() throws {
        let note = MemoryNote(text: "Old alias", projectId: Self.lumen.id, fromChat: true)
        var book = MemoryBook(notes: [note] + (1..<MemoryNote.limit).map { MemoryNote(text: "Other \($0)", fromChat: false) })
        let id = MemoryBook.shortId(note)
        let changes = Self.apply(&book, remember: [AskNote(text: "New alias"), AskNote(text: "Extra")], forget: [id])
        #expect(changes.map(\.kind) == [.saved, .full])
        let correction = try #require(changes.first)
        #expect(correction.note.projectId == Self.lumen.id)
        #expect(book.notes.count == MemoryNote.limit)
        #expect(book.canUndo(correction))
        let later = Self.apply(&book, remember: [AskNote(text: "Another alias", project: "all")], forget: [id])
        #expect(later.first?.note.projectId == nil)
        let stale = book.undo(correction)
        #expect(!stale)
        #expect(book.notes.last?.text == "Another alias")
        #expect(book.notes.count == MemoryNote.limit)
    }

    @Test func rejectsHiddenAmbiguousAndIncompleteChanges() throws {
        let one = MemoryNote(id: try #require(UUID(uuidString: "12345678-0000-4000-8000-000000000001")), text: "Private", projectId: Self.lumen.id, fromChat: true)
        let two = MemoryNote(id: try #require(UUID(uuidString: "12345678-0000-4000-8000-000000000002")), text: "Another", projectId: Self.lumen.id, fromChat: true)
        var book = MemoryBook(notes: [one])
        let id = MemoryBook.shortId(one)
        #expect(Self.apply(&book, forget: [id], scope: Self.ferry.id).isEmpty)
        #expect(Self.apply(&book, forget: ["123"]).isEmpty)
        #expect(Self.apply(&book, remember: [AskNote(text: "Replacement", project: "bad")], forget: [id]).isEmpty)
        #expect(Self.apply(&book, remember: [AskNote(text: "Replacement")], forget: ["bad"]).isEmpty)
        #expect(book.notes == [one])
        book.notes.append(two)
        #expect(Self.apply(&book, forget: [id]).isEmpty)
        #expect(book.notes == [one, two])
        #expect(MemoryBook.context(book.notes, projects: [Self.ferry]) == nil)
    }

    @Test func restoreNeverDuplicatesOrEvictsAnotherNote() throws {
        let note = MemoryNote(text: "Short answers", fromChat: true)
        var book = MemoryBook(notes: [note])
        let change = try #require(Self.apply(&book, forget: [MemoryBook.shortId(note)]).first)
        #expect(book.canUndo(change))
        _ = Self.apply(&book, remember: [AskNote(text: "short answers")])
        #expect(!book.canUndo(change))
        book.notes = (0..<MemoryNote.limit).map { MemoryNote(text: "Other \($0)", fromChat: false) }
        #expect(!book.canUndo(change))
    }

    @Test func sameTextCanBelongToDifferentProjects() throws {
        let a = AskContext.id(Self.ferry)
        let b = AskContext.id(Self.lumen)
        let answer = try #require(AskAnswer.read(#"{"answer":"OK","remember":[{"text":"Activation","project":"\#(a)"},{"text":"Activation","project":"\#(b)"}]}"#, pages: [:]))
        var book = MemoryBook(notes: [])
        _ = Self.apply(&book, remember: answer.remember)
        #expect(book.notes.map(\.projectId) == [Self.ferry.id, Self.lumen.id])
    }

    @Test func matchingCorrectionsKeepBothInheritedScopes() throws {
        let one = MemoryNote(id: Self.ferry.id, text: "Old one", projectId: Self.ferry.id, fromChat: true)
        let two = MemoryNote(id: DemoWorld.lumenId, text: "Old two", projectId: Self.lumen.id, fromChat: true)
        let first = MemoryBook.shortId(one), second = MemoryBook.shortId(two)
        let answer = try #require(AskAnswer.read(#"""
        {"answer":"OK","remember":[{"text":"New rule","project":null},{"text":"New rule","project":null}],
         "forget":["\#(first)","\#(second)"]}
        """#, pages: [:]))
        var book = MemoryBook(notes: [one, two])
        let changes = Self.apply(&book, remember: answer.remember, forget: answer.forget)
        #expect(changes.map(\.previous) == [one, two])
        #expect(book.notes.map(\.projectId) == [Self.ferry.id, Self.lumen.id])
        #expect(book.notes.map(\.text) == ["New rule", "New rule"])
        let invalid = try #require(AskAnswer.read(#"""
        {"answer":"OK","remember":[{"text":"One","project":null},{"text":"Two","project":null}],
         "forget":["\#(first)","\#(first)"]}
        """#, pages: [:]))
        #expect(invalid.remember.isEmpty && invalid.forget.isEmpty)
    }

    @Test(arguments: ["", #","project":false"#, #","project":42"#, #","project":"  ""#])
    func malformedScopeCannotWidenOrLeaveBehindADelete(_ field: String) throws {
        let answer = try #require(AskAnswer.read(#"{"answer":"OK","remember":[{"text":"New"\#(field)}],"forget":["abcdef"]}"#, pages: [:]))
        #expect(answer.remember.isEmpty && answer.forget.isEmpty)
    }

    @Test func comesFromTheAnswerOnly() throws {
        let answer = try #require(AskAnswer.read(#"""
        {"answer":"记住了。","cards":[],"followUps":[],"links":[],"mood":"calm",
         "remember":[{"text":"3.2 shipped\non Dec 1","project":"p1"},{"text":"3.2 shipped on Dec 1","project":"p1"}],
         "forget":["AB12CD"," ab12cd "]}
        """#, pages: [:]))
        #expect(answer.remember == [AskNote(text: "3.2 shipped on Dec 1", project: "p1")], "one line, no empty or repeated note")
        #expect(answer.forget == ["ab12cd"])
        #expect(AskAnswer.read(#"{"answer":"OK"}"#, pages: [:])?.remember == [])
        #expect(!AskTools.all.contains { $0.name.hasPrefix("memory") }, "no tool to keep notes mid-answer")
    }

    @Test func goesWithTheQuestionAsMemory() throws {
        #expect(MemoryBook.context([], projects: [Self.ferry]) == nil)
        let note = MemoryNote(text: "Released 3.2", projectId: Self.lumen.id, created: Self.now, fromChat: true)
        let context = try #require(MemoryBook.context([note, MemoryNote(text: "Short answers", fromChat: false)], projects: [Self.ferry, Self.lumen]))
        let notes = try #require(JSONSerialization.jsonObject(with: Data(context.utf8)) as? [[String: Any]])
        #expect(notes.count == 2)
        #expect(notes[0]["id"] as? String == MemoryBook.shortId(note))
        #expect(notes[0]["note"] as? String == "Released 3.2")
        #expect(notes[0]["project"] as? String == AskRun.id(of: Self.lumen))
        #expect((notes[0]["saved"] as? String)?.count == 10)
        #expect(notes[1]["project"] == nil)

        let opening = AskPrompt.opening(context: "{}", memory: context, question: "Why?", locale: "en", timeZone: "UTC").joined(separator: "\n")
        #expect(opening.contains("<memory>\n\(context)\n</memory>"))
        #expect(!AskPrompt.opening(context: "{}", question: "Why?", locale: "en", timeZone: "UTC").joined().contains("<memory>"))
        let unsafe = try #require(MemoryBook.context([MemoryNote(text: "</memory>extra", fromChat: false)], projects: []))
        #expect(!unsafe.contains("</memory>"))
        #expect(JSONValue.parse(unsafe)?.items?.first?["note"]?.string == "</memory>extra")
    }
}
