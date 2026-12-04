import Foundation
import Testing
@testable import SnuffleKit

@Suite("问问's memory")
struct AskMemoryTests {
    static let ferry = ScheduledTaskTests.ferry
    static let lumen = ScheduledTaskTests.lumen
    static let now = Date(timeIntervalSince1970: 1_796_000_000)

    static func apply(_ book: inout MemoryBook, remember: [AskNote] = [], forget: [String] = [], scope: UUID? = nil) -> [MemoryBook.Change] {
        book.apply(AskAnswer(answer: "OK", remember: remember, forget: forget), projects: [ferry, lumen], scope: scope, now: now)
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
        _ = Self.apply(&book, remember: [AskNote(text: "Weeks start on Monday", project: "nope")])
        #expect(book.notes.last?.projectId == nil, "an unknown project is the question's, here every project's")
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

    @Test func forgetsANoteByTheStartOfItsIdThenKeepsTheNewOne() {
        let note = MemoryNote(text: "Android does not count", projectId: Self.ferry.id, fromChat: true)
        var book = MemoryBook(notes: [note, MemoryNote(text: "Keep answers short", fromChat: false)])
        #expect(Self.apply(&book, forget: ["nope"]).isEmpty)
        #expect(Self.apply(&book, forget: [""]).isEmpty, "an empty id names every note, so none")
        let changes = Self.apply(&book, remember: [AskNote(text: "Android counts too", project: AskRun.id(of: Self.ferry))], forget: [MemoryBook.shortId(note)])
        #expect(changes.map(\.kind) == [.forgotten, .saved])
        #expect(changes.first?.note == note)
        #expect(book.notes.map(\.text) == ["Keep answers short", "Android counts too"])
    }

    @Test func comesFromTheAnswerOnly() throws {
        let answer = try #require(AskAnswer.read(#"""
        {"answer":"记住了。","cards":[],"followUps":[],"links":[],"mood":"calm",
         "remember":[{"text":"3.2 shipped\non Dec 1","project":"p1"},{"text":"  ","project":null},{"text":"3.2 shipped on Dec 1","project":null}],
         "forget":["AB12CD"," ab12cd ",""]}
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
    }
}
