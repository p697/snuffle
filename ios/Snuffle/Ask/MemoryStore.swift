import SnuffleKit
import SwiftUI

/// What 问问 keeps in mind (`MemoryNote`), on this phone only (demo mode keeps its own): sent with every question,
/// kept by 问问 when the person tells it something lasting, and seen, added and deleted in the list.
@MainActor
@Observable
final class MemoryStore {
    let model: AppModel
    /// Oldest first, as the model reads them.
    private(set) var notes: [MemoryNote] = []
    /// The list of notes is open.
    var listShown = false

    @ObservationIgnored private var demo: Bool
    @ObservationIgnored private var store: FileStore<[MemoryNote]>

    init(model: AppModel) {
        self.model = model
        demo = model.settings.demoMode
        store = Self.store(demo: demo)
        notes = store.load() ?? []
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-resetState") {
            for demo in [false, true] { Self.store(demo: demo).remove() }
            notes = []
        }
        #endif
    }

    private static func store(demo: Bool) -> FileStore<[MemoryNote]> {
        FileStore(directory: URL.applicationSupportDirectory.appending(path: "Ask"), name: demo ? "memory-demo.json" : "memory.json")
    }

    /// Demo mode went on or off: the other mode's notes come in.
    func followMode() {
        guard model.settings.demoMode != demo else { return }
        demo = model.settings.demoMode
        store = Self.store(demo: demo)
        notes = store.load() ?? []
    }

    func note(_ id: UUID) -> MemoryNote? { notes.first { $0.id == id } }

    var isFull: Bool { notes.count >= MemoryNote.limit }

    /// The notes a question about `projects` reads, as the model gets them: those for every project and those about
    /// one of these. A note about a project the question cannot read stays out.
    func context(for projects: [Project]) -> String? {
        MemoryBook.context(notes, projects: projects, full: isFull)
    }

    // MARK: Changing

    /// What an answer asked to keep and drop.
    func apply(_ answer: AskAnswer, projects: [Project], scope: UUID?) -> [MemoryBook.Change] {
        var book = MemoryBook(notes: notes)
        let changes = book.apply(answer, projects: projects, scope: scope)
        let mutated = book.notes != notes
        notes = book.notes
        if mutated { store.saveInBackground(notes) }
        for change in changes {
            switch change.kind {
            case .saved: Analytics.askMemory(.saved, notes: notes.count)
            case .forgotten: Analytics.askMemory(.forgotten, notes: notes.count)
            case .full: break
            }
        }
        return changes
    }

    /// Typed into the list. False when there is nothing to keep or no room.
    @discardableResult
    func add(_ text: String, projectId: UUID? = nil) -> Bool {
        let text = MemoryNote.clean(text)
        guard !text.isEmpty, !isFull else { return false }
        guard !notes.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame && $0.projectId == projectId }) else { return true }
        notes.append(MemoryNote(text: text, projectId: projectId, fromChat: false))
        changed(.added)
        return true
    }

    func delete(_ id: UUID) {
        guard notes.contains(where: { $0.id == id }) else { return }
        notes.removeAll { $0.id == id }
        changed(.deleted)
    }

    func canUndo(_ change: MemoryChange) -> Bool {
        MemoryBook(notes: notes).canUndo(change.operation)
    }

    func undo(_ change: MemoryChange) {
        var book = MemoryBook(notes: notes)
        guard book.undo(change.operation) else { return }
        notes = book.notes
        changed(.undone)
    }

    func clear() {
        guard !notes.isEmpty else { return }
        notes = []
        changed(.cleared)
    }

    private func changed(_ action: Analytics.MemoryAction) {
        store.saveInBackground(notes)
        Analytics.askMemory(action, notes: notes.count)
    }
}

/// A note 问问 kept or dropped while answering, shown under the answer with an undo.
nonisolated struct MemoryChange: Codable, Hashable {
    var note: MemoryNote
    /// Kept rather than dropped.
    var saved: Bool
    /// Asked to be kept while memory was full, so not kept.
    var full: Bool?
    /// Missing in older transcripts and when the note was added or removed on its own.
    var previous: MemoryNote?

    init(_ change: MemoryBook.Change) {
        note = change.note
        saved = change.kind != .forgotten
        full = change.kind == .full ? true : nil
        previous = change.previous
    }

    var operation: MemoryBook.Change {
        MemoryBook.Change(note: note, kind: full == true ? .full : saved ? .saved : .forgotten, previous: previous)
    }
}
