import Foundation

/// Something the person asked 问问 to keep in mind: a lasting fact about their products, plans or how they like their
/// answers, in their own words. Kept only on the phone and sent with every question (`<memory>`), so there are few
/// and each is short.
public struct MemoryNote: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    /// The project it is about; nil for every project, or for the person.
    public var projectId: UUID?
    public var created: Date
    /// Saved by 问问 from what the person said, rather than typed into the list.
    public var fromChat: Bool

    public init(id: UUID = UUID(), text: String, projectId: UUID? = nil, created: Date = .now, fromChat: Bool) {
        self.id = id
        self.text = text
        self.projectId = projectId
        self.created = created
        self.fromChat = fromChat
    }

    /// How many notes are kept, and how long one may be: together at most a few hundred tokens a question.
    public static let limit = 40
    public static let maxLength = 200

    /// The text as it is kept: one line, trimmed, at most `maxLength` characters.
    public static func clean(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(line.prefix(maxLength))
    }
}

/// The person's notes as answers read and change them: sent as `<memory>` with every question, changed by an answer's
/// `remember` and `forget`.
public struct MemoryBook: Sendable {
    public var notes: [MemoryNote]

    public init(notes: [MemoryNote]) {
        self.notes = notes
    }

    /// What an answer did to a note: kept it, dropped it, or could not keep it because memory is full.
    public struct Change: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case saved, forgotten, full }
        public var note: MemoryNote
        public var kind: Kind
    }

    /// Applies an answer's `forget`, then its `remember`, for a question about `scope`. A note it already keeps, an id
    /// that names no single note and an unknown project (the note is then about `scope`) change nothing more. The
    /// caller skips this while a task runs: only the person's words become a note.
    public mutating func apply(_ answer: AskAnswer, projects: [Project], scope: UUID?, now: Date = .now) -> [Change] {
        var changes: [Change] = []
        for id in answer.forget {
            let matching = notes.indices.filter { notes[$0].id.uuidString.lowercased().hasPrefix(id) }
            guard matching.count == 1, let index = matching.first else { continue }
            changes.append(Change(note: notes.remove(at: index), kind: .forgotten))
        }
        for asked in answer.remember {
            let projectId = asked.project.flatMap { AskRun.project($0, in: projects)?.id } ?? scope
            guard !notes.contains(where: { $0.text.caseInsensitiveCompare(asked.text) == .orderedSame && $0.projectId == projectId }) else { continue }
            let note = MemoryNote(text: asked.text, projectId: projectId, created: now, fromChat: true)
            guard notes.count < MemoryNote.limit else {
                changes.append(Change(note: note, kind: .full))
                continue
            }
            notes.append(note)
            changes.append(Change(note: note, kind: .saved))
        }
        return changes
    }

    /// How the model names a note: the start of its id.
    public static func shortId(_ note: MemoryNote) -> String { String(note.id.uuidString.lowercased().prefix(6)) }

    /// The notes as the model reads them, oldest first, and a line when memory is full; nil when there is neither.
    public static func context(_ notes: [MemoryNote], projects: [Project], full: Bool = false) -> String? {
        let fullLine = "Memory is full (\(MemoryNote.limit) notes): remember keeps nothing more until the person deletes some."
        guard !notes.isEmpty else { return full ? fullLine : nil }
        let list = AskJSON.array(notes.map { note in
            let project = note.projectId.flatMap { id in projects.first { $0.id == id } }
            return .obj([
                "id": .string(shortId(note)),
                "note": .string(note.text),
                "project": project.map { .string(AskRun.id(of: $0)) },
                "saved": .string(day(note.created))
            ])
        }).text
        return full ? list + "\n" + fullLine : list
    }

    /// "2026-12-04", on the phone's calendar day.
    private static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
