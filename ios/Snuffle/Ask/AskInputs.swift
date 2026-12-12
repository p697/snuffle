import Foundation
import SnuffleKit

/// The inputs the person authorized for one question. After an app offer the phone can gain a project or service
/// while the question runs. A lost grant, on the other hand, makes even a single old tool result unsafe to resend.
@MainActor
final class AskInputs {
    let scope: UUID?
    let projects: [Project]
    let memory: String?
    private let projectIds: Set<UUID>
    private let notes: [MemoryNote]
    private(set) var grants: AskAccess
    private var revision: UInt64
    private var pro: Bool
    private(set) var stamp: Data

    init(_ store: AskStore, scope: UUID?) {
        self.scope = scope
        let projects = store.projects(for: scope)
        self.projects = projects
        projectIds = Set(projects.map(\.id))
        store.memory.followMode()
        notes = store.memory.notes
        memory = store.memory.context(for: projects)
        grants = AskAccess(projects: projects)
        stamp = grants.stamp
        revision = store.model.workspaceRevision
        pro = store.model.pro.isPro
    }

    /// Called after entitlement checks and before model calls, web searches, tools and the final write. The common
    /// path compares two counters and the same copy-on-write buffer. Memory checks never exceed 40 notes.
    func validate(in store: AskStore) throws {
        let current = store.memory.notes
        if current != notes, MemoryBook(notes: current).visible(in: projectIds) != MemoryBook(notes: notes).visible(in: projectIds) {
            throw AskFailure(code: "state")
        }
        guard revision != store.model.workspaceRevision || pro != store.model.pro.isPro else { return }
        let updated = AskAccess(projects: store.projects(for: scope))
        guard updated.includes(grants) else { throw AskFailure(code: "state") }
        if updated != grants {
            grants = updated
            stamp = updated.stamp
        }
        revision = store.model.workspaceRevision
        pro = store.model.pro.isPro
    }

    /// An all-project chart is only meaningful in its original all-project scope.
    func permits(_ attachments: [AskAttachment], in store: AskStore, conversation: UUID? = nil) -> Bool {
        attachments.allSatisfy {
            ($0.projectId.map(projectIds.contains) ?? (scope == nil)) && store.canReadAttachment($0, in: conversation)
        }
    }
}
