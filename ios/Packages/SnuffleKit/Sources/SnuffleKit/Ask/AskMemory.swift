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

    /// The same limits apply to the whole book, including notes outside this question's scope.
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

    /// A correction keeps its old value for one-step undo. Both values have the same id.
    public struct Change: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case saved, forgotten, full }
        public var note: MemoryNote
        public var kind: Kind
        public var previous: MemoryNote?

        public init(note: MemoryNote, kind: Kind, previous: MemoryNote? = nil) {
            self.note = note
            self.kind = kind
            self.previous = previous
        }
    }

    /// The same visibility rule for reading and writing. The caller passes only projects the question may read.
    public func visible(in ids: Set<UUID>) -> [MemoryNote] {
        notes.filter { $0.projectId.map(ids.contains) ?? true }
    }

    /// A correction pairs a forgotten id and a replacement in order, before any standalone changes. Validate the
    /// entire request before dropping anything, so a bad id or a missing replacement cannot erase a good note.
    public mutating func apply(_ answer: AskAnswer, projects: [Project], scope: UUID?, now: Date = .now) -> [Change] {
        guard !answer.remember.isEmpty || !answer.forget.isEmpty,
              answer.remember.count <= AskNote.limit, answer.forget.count <= MemoryNote.limit else { return [] }
        let projects = scope.map { id in projects.filter { $0.id == id } } ?? projects
        guard scope == nil || projects.count == 1 else { return [] }
        let visible = visible(in: Set(projects.map(\.id)))
        let byId = Dictionary(grouping: visible, by: Self.shortId)
        var removed: [MemoryNote] = []
        for id in answer.forget {
            guard let matches = byId[id], matches.count == 1, !removed.contains(matches[0]) else { return [] }
            removed.append(matches[0])
        }
        var writes: [MemoryNote] = []
        for (index, asked) in answer.remember.enumerated() {
            let text = MemoryNote.clean(asked.text)
            guard !text.isEmpty else { return [] }
            let previous = removed.indices.contains(index) ? removed[index] : nil
            let projectId: UUID?
            switch asked.project {
            case AskNote.allProjects: projectId = nil
            case nil: projectId = previous.map(\.projectId) ?? scope
            case let id?:
                guard let project = AskContext.project(id, in: projects) else { return [] }
                projectId = project.id
            }
            writes.append(MemoryNote(id: previous?.id ?? UUID(), text: text, projectId: projectId, created: now, fromChat: true))
        }
        var changes: [Change] = []
        let dropped = Set(removed.map(\.id))
        notes.removeAll { dropped.contains($0.id) }
        for (index, note) in writes.enumerated() {
            let previous = removed.indices.contains(index) ? removed[index] : nil
            if let previous, previous.matches(note) {
                insert(previous)
                continue
            }
            if notes.contains(where: { $0.matches(note) }) {
                if let previous { changes.append(Change(note: previous, kind: .forgotten)) }
                continue
            }
            guard notes.count < MemoryNote.limit else {
                changes.append(Change(note: note, kind: .full))
                continue
            }
            notes.append(note)
            changes.append(Change(note: note, kind: .saved, previous: previous))
        }
        changes += removed.dropFirst(writes.count).map { Change(note: $0, kind: .forgotten) }
        return changes
    }

    /// An old undo must never remove a later edit, duplicate a note or evict another one to make room.
    public func canUndo(_ change: Change) -> Bool {
        switch change.kind {
        case .full: return false
        case .forgotten:
            return notes.count < MemoryNote.limit && !notes.contains { $0.id == change.note.id || $0.matches(change.note) }
        case .saved:
            guard notes.contains(change.note) else { return false }
            guard let previous = change.previous else { return true }
            return previous.id == change.note.id && !notes.contains { $0.id != previous.id && $0.matches(previous) }
        }
    }

    @discardableResult
    public mutating func undo(_ change: Change) -> Bool {
        guard canUndo(change) else { return false }
        if change.kind == .forgotten {
            insert(change.note)
        } else {
            notes.removeAll { $0.id == change.note.id }
            if let previous = change.previous { insert(previous) }
        }
        return true
    }

    private mutating func insert(_ note: MemoryNote) {
        notes.insert(note, at: notes.firstIndex { $0.created > note.created } ?? notes.endIndex)
    }

    /// How the model names a note: the start of its id.
    public static func shortId(_ note: MemoryNote) -> String { String(note.id.uuidString.lowercased().prefix(6)) }

    /// The notes as the model reads them, oldest first, and a line when memory is full; nil when there is neither.
    public static func context(_ notes: [MemoryNote], projects: [Project], full: Bool = false) -> String? {
        let lookup = Dictionary(projects.map { ($0.id, AskContext.id($0)) }, uniquingKeysWith: { first, _ in first })
        let notes = MemoryBook(notes: notes).visible(in: Set(lookup.keys))
        let fullLine = "Memory is full (\(MemoryNote.limit) notes). Corrections still work, additions need a free slot."
        guard !notes.isEmpty else { return full ? fullLine : nil }
        let list = AskJSON.array(notes.map { note in
            let project = note.projectId.flatMap { lookup[$0] }
            return .obj([
                "id": .string(shortId(note)),
                "note": .string(note.text),
                "project": project.map(AskJSON.string),
                "saved": .string(day(note.created))
            ])
        }).text.replacingOccurrences(of: "</", with: "<\\/")
        return full ? list + "\n" + fullLine : list
    }

    /// "2026-12-04", on the phone's calendar day.
    private static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

extension MemoryNote {
    func matches(_ other: MemoryNote) -> Bool {
        projectId == other.projectId && text.caseInsensitiveCompare(other.text) == .orderedSame
    }
}
