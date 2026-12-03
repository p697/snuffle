import Foundation
import Testing
@testable import SnuffleKit

@Suite("问问's memory")
struct AskMemoryTests {
    static let ferry = ScheduledTaskTests.ferry
    static let lumen = ScheduledTaskTests.lumen
    static let now = Date(timeIntervalSince1970: 1_796_000_000)

    static func run(_ book: inout MemoryBook, _ name: String, _ json: String, scope: UUID? = nil, fromTask: Bool = false) throws -> (json: [String: Any], outcome: MemoryBook.Outcome) {
        let outcome = book.run(ScheduledTaskTests.call(name, json), projects: [ferry, lumen], scope: scope, fromTask: fromTask, now: now)
        return (try AskToolsTests.object(outcome.result.output), outcome)
    }

    @Test func savesANoteForTheProjectNamedOrInScope() throws {
        var book = MemoryBook(notes: [])
        let (json, outcome) = try Self.run(&book, MemoryTools.save, #"{"text":"Released 3.2 on Dec 1\nwith offline sync","project":"\#(AskRun.id(of: Self.lumen))"}"#)
        let note = try #require(book.notes.first)
        #expect(note.text == "Released 3.2 on Dec 1 with offline sync", "one line")
        #expect(note.projectId == Self.lumen.id)
        #expect(note.fromChat)
        #expect(outcome.saved == note)
        #expect(json["saved"] as? String == MemoryTools.shortId(note))
        #expect(outcome.result.detail == note.text)

        _ = try Self.run(&book, MemoryTools.save, #"{"text":"Keep answers short"}"#, scope: Self.ferry.id)
        #expect(book.notes.last?.projectId == Self.ferry.id, "with no project given, the question's")
        _ = try Self.run(&book, MemoryTools.save, #"{"text":"Weeks start on Monday"}"#)
        #expect(book.notes.last?.projectId == nil, "and with none in scope, every project's")
    }

    @Test func keepsTheSameNoteOnce() throws {
        var book = MemoryBook(notes: [])
        _ = try Self.run(&book, MemoryTools.save, #"{"text":"Keep answers short"}"#)
        let (json, outcome) = try Self.run(&book, MemoryTools.save, #"{"text":"keep answers short "}"#)
        #expect(book.notes.count == 1)
        #expect(json["kept"] as? String == MemoryTools.shortId(book.notes[0]))
        #expect(outcome.saved == nil)
    }

    @Test func refusesWhatItCannotKeep() throws {
        var book = MemoryBook(notes: [])
        #expect(try Self.run(&book, MemoryTools.save, #"{"text":"  "}"#).json["error"] as? String == "invalid")
        #expect(try Self.run(&book, MemoryTools.save, #"{"text":"A note","project":"nope"}"#).json["error"] as? String == "invalid")
        #expect(try Self.run(&book, MemoryTools.save, #"{"text":"A note"}"#, fromTask: true).json["error"] as? String == "not_allowed")
        #expect(book.notes.isEmpty)

        var full = MemoryBook(notes: (0..<MemoryNote.limit).map { MemoryNote(text: "Note \($0)", fromChat: false) })
        #expect(try Self.run(&full, MemoryTools.save, #"{"text":"One more"}"#).json["error"] as? String == "limit")
        #expect(full.notes.count == MemoryNote.limit)
        #expect(MemoryNote.clean(String(repeating: "长", count: 300)).count == MemoryNote.maxLength)
    }

    @Test func forgetsANoteByTheStartOfItsId() throws {
        let note = MemoryNote(text: "Android does not count", projectId: Self.ferry.id, fromChat: true)
        var book = MemoryBook(notes: [note, MemoryNote(text: "Keep answers short", fromChat: false)])
        #expect(try Self.run(&book, MemoryTools.forget, #"{"id":"nope"}"#).json["error"] as? String == "invalid")
        #expect(try Self.run(&book, MemoryTools.forget, #"{"id":"x"}"#, fromTask: true).json["error"] as? String == "not_allowed")
        let (json, outcome) = try Self.run(&book, MemoryTools.forget, #"{"id":"\#(MemoryTools.shortId(note).uppercased())"}"#)
        #expect(json["forgot"] as? String == MemoryTools.shortId(note))
        #expect(outcome.forgotten == note)
        #expect(book.notes.map(\.text) == ["Keep answers short"])
    }

    @Test func goesWithTheQuestionAsMemory() throws {
        #expect(MemoryTools.context([], projects: [Self.ferry]) == nil)
        let note = MemoryNote(text: "Released 3.2", projectId: Self.lumen.id, created: Self.now, fromChat: true)
        let context = try #require(MemoryTools.context([note, MemoryNote(text: "Short answers", fromChat: false)], projects: [Self.ferry, Self.lumen]))
        let notes = try #require(JSONSerialization.jsonObject(with: Data(context.utf8)) as? [[String: Any]])
        #expect(notes.count == 2)
        #expect(notes[0]["id"] as? String == MemoryTools.shortId(note))
        #expect(notes[0]["note"] as? String == "Released 3.2")
        #expect(notes[0]["project"] as? String == AskRun.id(of: Self.lumen))
        #expect((notes[0]["saved"] as? String)?.count == 10)
        #expect(notes[1]["project"] == nil)

        let opening = AskPrompt.opening(context: "{}", memory: context, question: "Why?", locale: "en", timeZone: "UTC").joined(separator: "\n")
        #expect(opening.contains("<memory>\n\(context)\n</memory>"))
        #expect(!AskPrompt.opening(context: "{}", question: "Why?", locale: "en", timeZone: "UTC").joined().contains("<memory>"))
    }

    @Test func showsItsStepByName() {
        let call = AskToolCall(id: "c1", name: MemoryTools.save, arguments: [:])
        #expect(call.title(in: [Self.ferry]) == MemoryTools.title(MemoryTools.save))
    }
}
