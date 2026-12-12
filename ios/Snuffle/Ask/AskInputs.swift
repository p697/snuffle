import Foundation
import SnuffleKit

/// The inputs the person authorized for one question. After an app offer the phone can gain a project or service
/// while the question runs. A lost grant, on the other hand, makes even a single old tool result unsafe to resend.
@MainActor
final class AskInputs {
    let scope: UUID?
    private(set) var projects: [Project]
    let memory: String?
    let destination: Data
    private(set) var counting: Data?
    private(set) var definitions: AskCounting
    private let demo: Bool
    private var projectIds: Set<UUID>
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
        guard updated == grants, definitions.agrees(with: latest, in: projectIds) else {
            throw AskFailure(code: "state")
        }
        revision = store.model.workspaceRevision
        pro = store.model.pro.isPro
    }

    /// The next tool sees this approved edit. A mixed turn gets a sentinel that can never match
    /// a real digest, even after the person undoes the edit.
    func acceptApprovedCounting(in store: AskStore, project: UUID) {
        guard projectIds.contains(project) else { return }
        let current = store.projects(for: scope)
        let changed = AskCounting(projects: current)
        guard definitions.agrees(with: changed, in: projectIds.subtracting([project])),
              !definitions.agrees(with: changed, in: [project]) else { return }
        counting = Data()
        definitions = changed
        if let index = projects.firstIndex(where: { $0.id == project }), let edited = current.first(where: { $0.id == project }) {
            projects[index].metrics = edited.metrics
        }
    }

    /// Only after the person opened and completed this turn's waiting connection offer. Subtract
    /// exactly the requested addition: every pre-existing grant and rule must still match.
    @discardableResult
    func acceptApprovedConnection(in store: AskStore, project id: UUID, connector: ConnectorID) -> Bool {
        guard store.model.settings.demoMode == demo, let before = projects.first(where: { $0.id == id }),
              before.link(connector) == nil else { return false }
        let current = store.projects(for: scope)
        guard let index = current.firstIndex(where: { $0.id == id }),
              let added = current[index].link(connector), !added.resourceId.isEmpty else { return false }
        var prior = current
        prior[index].links.removeAll { $0.connector == connector }
        if current[index].revenueConnector == connector {
            guard before.revenueConnector == nil || before.revenueConnector == connector else { return false }
            prior[index].metrics.revenue = before.metrics.revenue
        }
        guard AskAccess(projects: prior) == grants,
              definitions.agrees(with: AskCounting(projects: prior), in: projectIds) else { return false }
        return adopt(current, in: store)
    }

    /// A completed new-project offer grants just that project. Pro can unlock projects that were
    /// already on this phone when the person opened the offer. Neither widens a scoped question.
    @discardableResult
    func acceptApprovedExpansion(in store: AskStore, newProject id: UUID?, existing: Set<UUID>) -> Bool {
        guard store.model.settings.demoMode == demo else { return false }
        let current = store.projects(for: scope)
        let prior = current.filter { projectIds.contains($0.id) }
        let added = Set(current.map(\.id)).subtracting(projectIds)
        if let id {
            guard !existing.contains(id), scope == nil ? added == [id] : added.isEmpty else { return false }
        } else {
            guard !pro, store.model.pro.isPro, added.isSubset(of: existing) else { return false }
        }
        guard AskAccess(projects: prior) == grants,
              definitions.agrees(with: AskCounting(projects: prior), in: projectIds) else { return false }
        if added.isEmpty { return (try? validate(in: store)) != nil }
        return adopt(current, in: store)
    }

    private func adopt(_ current: [Project], in store: AskStore) -> Bool {
        let next = scope == nil ? store.memory.scopes.counting : AskCounting(projects: current)
        guard MemoryBook(notes: notes).visible(in: projectIds, counting: definitions)
                == MemoryBook(notes: store.memory.notes).visible(in: projectIds, counting: next) else { return false }
        projects = current
        projectIds = Set(current.map(\.id))
        grants = AskAccess(projects: current)
        stamp = grants.stamp
        counting = Data()
        definitions = next
        revision = store.model.workspaceRevision
        pro = store.model.pro.isPro
        return true
    }

    /// An all-project chart is only meaningful in its original all-project scope.
    func permits(_ attachments: [AskAttachment], in store: AskStore, conversation: UUID? = nil) -> Bool {
        attachments.count <= AskAttachment.limit
            && attachments.allSatisfy { $0.projectId.map(projectIds.contains) ?? (scope == nil) }
            && store.canReadAttachments(attachments, in: conversation)
    }
}
