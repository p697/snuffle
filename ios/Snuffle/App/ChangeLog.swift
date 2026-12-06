import Foundation
import SnuffleKit

/// 改动记录: every change to how the app is arranged, by the person in a screen or by 问问 in a conversation, field by
/// field (`AppEdit`), newest first. Any field can be taken back from here while it is still as the change left it.
nonisolated struct ChangeLog: Codable, Equatable {
    struct Entry: Codable, Hashable, Identifiable {
        enum Source: String, Codable { case person, ask }

        /// 问问's tool call id for its changes, so its card and its entry are one change.
        var id: String
        var at: Date
        var source: Source
        var edit: AppEdit
        /// 问问's line for it, in the person's language.
        var summary: String?
        var conversationId: UUID?
        /// Fields taken back since.
        var undone: Set<String> = []

        var isUndone: Bool { edit.fields.allSatisfy { undone.contains($0.key) } }
    }

    private(set) var entries: [Entry] = []

    /// Kept: the latest 300, none older than 60 days.
    static let keep = 300
    static let days = 60
    /// The person's changes to one part within two minutes are one entry: a few taps at a colour, one change.
    static let together: TimeInterval = 120

    mutating func add(_ edit: AppEdit, source: Entry.Source, id: String = UUID().uuidString, summary: String? = nil, conversationId: UUID? = nil, at: Date = .now) {
        guard !edit.fields.isEmpty else { return }
        if source == .person, let last = entries.first, last.source == .person, last.undone.isEmpty, last.edit.part == edit.part,
           last.edit.projectId == edit.projectId, at.timeIntervalSince(last.at) < Self.together {
            let merged = last.edit.merged(with: edit)
            if merged.fields.isEmpty {
                entries.removeFirst()
            } else {
                entries[0].edit = merged
                entries[0].at = at
            }
            return
        }
        entries.insert(Entry(id: id, at: at, source: source, edit: edit, summary: summary, conversationId: conversationId), at: 0)
        let oldest = at.addingTimeInterval(-Double(Self.days) * 86_400)
        entries = Array(entries.prefix(Self.keep).filter { $0.at >= oldest })
    }

    /// Marks `keys` of an entry as taken back.
    mutating func undid(_ keys: [String], of id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].undone.formUnion(keys)
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    /// Entries of projects that are gone have nothing left to take back.
    mutating func forget(project id: UUID) {
        entries.removeAll { $0.edit.projectId == id }
    }
}
