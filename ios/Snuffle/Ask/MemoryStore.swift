import SnuffleKit
import SwiftUI

/// The person's on-device notes. Demo has a separate book. Only notes in scope go to the model.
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

    @ObservationIgnored private var labels: (revision: UInt64, pro: Bool, demo: Bool, scopes: MemoryScopes)?

    /// Reuse the name index and definition stamps across all notes and unscoped questions.
    var scopes: MemoryScopes {
        let projects = model.projects
        let pro = model.pro.isPro
        let demo = model.settings.demoMode
        if let labels, labels.revision == model.workspaceRevision, labels.pro == pro, labels.demo == demo {
            return labels.scopes
        }
        let scopes = MemoryScopes(projects: projects) { !model.isLocked($0) }
        labels = (model.workspaceRevision, pro, demo, scopes)
        return scopes
    }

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
    func context(for projects: [Project], counting: AskCounting? = nil) -> String? {
        guard !notes.isEmpty else { return nil }
        return MemoryBook.context(notes, projects: projects, full: isFull, counting: counting)
    }

    // MARK: Changing

    /// What an answer asked to keep and drop.
    func apply(_ answer: AskAnswer, projects: [Project], scope: UUID?, question: String, counting: AskCounting? = nil) -> [MemoryBook.Change]? {
        var book = MemoryBook(notes: notes)
        guard let changes = book.apply(answer, projects: projects, scope: scope, question: question, counting: counting) else { return nil }
        if book.notes != notes {
            notes = book.notes
            store.saveInBackground(notes)
        }
        for change in changes {
            switch change.kind {
            case .saved: Analytics.askMemory(.saved, notes: notes.count)
            case .forgotten: Analytics.askMemory(.forgotten, notes: notes.count)
            case .full: break
            }
        }
        return changes
    }

    func duplicates(_ text: String, projectId: UUID?, excluding id: UUID?) -> Bool {
        let text = MemoryNote.clean(text)
        guard !text.isEmpty else { return false }
        return notes.contains { $0.id != id && $0.projectId == projectId && $0.text.caseInsensitiveCompare(text) == .orderedSame }
    }

    /// An edit may move a note across projects, but a stale form can never overwrite a concurrent correction.
    @discardableResult
    func save(_ text: String, projectId: UUID?, replacing previous: MemoryNote? = nil, confirmedSource: Data? = nil) -> Bool {
        let text = MemoryNote.clean(text)
        guard !text.isEmpty, !duplicates(text, projectId: projectId, excluding: previous?.id) else { return false }
        if let projectId {
            guard let project = model.projects.first(where: { $0.id == projectId }), !model.isLocked(project) else { return false }
        }
        if let previous {
            guard let index = notes.firstIndex(of: previous) else { return false }
            var updated = MemoryNote(id: previous.id, text: text, projectId: projectId, created: previous.created, fromChat: false)
            if let kind = previous.basis?.kind {
                guard let projectId, let stamp = scopes.counting.basis(for: kind, in: projectId),
                      confirmedSource == stamp else { return false }
                updated.basis = .init(kind: kind, stamp: stamp)
            }
            guard text != previous.text || projectId != previous.projectId || updated.basis != previous.basis else { return false }
            notes[index] = updated
            changed(.edited)
        } else {
            guard !isFull else { return false }
            notes.append(MemoryNote(text: text, projectId: projectId, fromChat: false))
            changed(.added)
        }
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

/// The list and both pickers use the same workspace order. Even identical projects remain distinct.
@MainActor
final class MemoryScopes {
    let choices: [UUID]
    /// A picker only needs names. Compute the definitions once from the same revision on first use.
    /// Release the source snapshot as soon as its fixed-size digests are available.
    private var sources: [Project]
    private var definitions: AskCounting?
    var counting: AskCounting {
        if let definitions { return definitions }
        let result = AskCounting(projects: sources)
        sources = []
        definitions = result
        return result
    }
    private let names: [UUID: String]
    private let readable: Set<UUID>

    init(projects: [Project], canRead: (Project) -> Bool) {
        var readableProjects: [Project] = []
        let reserved: Set<String> = [String(localized: "全部项目"), String(localized: "项目已移除")]
        let counts = projects.reduce(into: [String: Int]()) { $0[$1.name, default: 0] += 1 }
        var names: [UUID: String] = [:]
        var choices: [UUID] = []
        for (index, project) in projects.enumerated() {
            var name = project.name
            if reserved.contains(name) || counts[name, default: 0] > 1 {
                name = Format.number(index + 1) + " · " + name
                if let resource = project.links.first?.name, resource != project.name, !resource.isEmpty {
                    name += " · " + resource
                }
            }
            names[project.id] = name
            if canRead(project) {
                choices.append(project.id)
                readableProjects.append(project)
            }
        }
        sources = readableProjects
        self.choices = choices
        self.names = names
        readable = Set(choices)
    }

    func allows(_ project: UUID) -> Bool { readable.contains(project) }

    func warning(for note: MemoryNote) -> String? {
        guard let basis = note.basis, !note.applies(to: counting) else { return nil }
        guard let project = note.projectId, allows(project) else { return String(localized: "所选项目不可用") }
        return counting.basis(for: basis.kind, in: project) == nil
            ? String(localized: "请先连接这个项目的数据来源")
            : String(localized: "来源已变，确认后继续使用")
    }

    func label(for project: UUID?) -> String {
        guard let project else { return String(localized: "全部项目") }
        return names[project] ?? String(localized: "项目已移除")
    }
}
