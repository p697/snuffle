import Foundation
import SnuffleKit

/// The inputs the person authorized for one question. After an app offer the phone can gain a project or service
/// while the question runs. A lost grant, on the other hand, makes even a single old tool result unsafe to resend.
@MainActor
final class AskInputs {
    let scope: UUID?
    let projects: [Project]
    let memory: String?
    let destination: Data
    private(set) var counting: Data?
    private(set) var definitions: AskCounting
    private let demo: Bool
    private let projectIds: Set<UUID>
    private let notes: [MemoryNote]
    private(set) var grants: AskAccess
    private var revision: UInt64
    private var pro: Bool
    private(set) var stamp: Data

    init(_ store: AskStore, scope: UUID?) {
        self.scope = scope
        demo = store.model.settings.demoMode
        destination = store.destination
        let projects = store.projects(for: scope)
        self.projects = projects
        projectIds = Set(projects.map(\.id))
        store.memory.followMode()
        notes = store.memory.notes
        let definitions = scope == nil ? store.memory.scopes.counting : AskCounting(projects: projects)
        self.definitions = definitions
        counting = definitions.stamp
        memory = store.memory.context(for: projects, counting: definitions)
        grants = AskAccess(projects: projects)
        stamp = grants.stamp
        revision = store.model.workspaceRevision
        pro = store.model.pro.isPro
    }

    /// Called after entitlement checks and before model calls, web searches, tools and the final write. The common
    /// path compares two counters and the same copy-on-write buffer. Memory checks never exceed 40 notes.
    func validate(in store: AskStore) throws {
        guard store.model.settings.demoMode == demo, store.destination == destination else { throw AskFailure(code: "state") }
        let current = store.memory.notes
        if current != notes,
           MemoryBook(notes: current).visible(in: projectIds, counting: definitions) != MemoryBook(notes: notes).visible(in: projectIds, counting: definitions) {
            throw AskFailure(code: "state")
        }
        guard revision != store.model.workspaceRevision || pro != store.model.pro.isPro else { return }
        let readable = store.projects(for: scope)
        let updated = AskAccess(projects: readable)
        let latest = scope == nil ? store.memory.scopes.counting : AskCounting(projects: readable)
        guard updated.includes(grants), definitions.agrees(with: latest, in: projectIds) else {
            throw AskFailure(code: "state")
        }
        if updated != grants {
            grants = updated
            stamp = updated.stamp
        }
        revision = store.model.workspaceRevision
        pro = store.model.pro.isPro
    }

    /// The next tool sees this approved edit. A mixed turn gets a sentinel that can never match
    /// a real digest, even after the person undoes the edit.
    func acceptApprovedCounting(in store: AskStore, project: UUID) {
        guard projectIds.contains(project) else { return }
        let changed = AskCounting(projects: store.projects(for: scope))
        guard definitions.agrees(with: changed, in: projectIds.subtracting([project])),
              !definitions.agrees(with: changed, in: [project]) else { return }
        counting = Data()
        definitions = changed
    }

    /// An all-project chart is only meaningful in its original all-project scope.
    func permits(_ attachments: [AskAttachment], in store: AskStore, conversation: UUID? = nil) -> Bool {
        attachments.allSatisfy {
            ($0.projectId.map(projectIds.contains) ?? (scope == nil)) && store.canReadAttachment($0, in: conversation)
        }
    }
}
