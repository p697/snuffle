import Foundation
import SnuffleKit

/// One visible refresh. Pulls can wait for a single project or the whole run, even when the button stops it.
@MainActor
final class RefreshRun {
    enum Selection {
        case all(first: UUID?)
        case projects([Project])
    }

    let selection: Selection
    let trigger: Analytics.RefreshTrigger
    var task: Task<Void, Never>?
    private(set) var completed: Set<UUID> = []
    private var finished = false
    private var waiters: [UUID?: [CheckedContinuation<Void, Never>]] = [:]

    init(_ selection: Selection, trigger: Analytics.RefreshTrigger) {
        self.selection = selection
        self.trigger = trigger
    }

    func wait(until project: UUID? = nil) async {
        guard !finished else { return }
        if let project, completed.contains(project) { return }
        await withCheckedContinuation { waiters[project, default: []].append($0) }
    }

    func landed(_ project: UUID) {
        completed.insert(project)
        waiters.removeValue(forKey: project)?.forEach { $0.resume() }
    }

    func finish() {
        finished = true
        task = nil
        waiters.values.joined().forEach { $0.resume() }
        waiters = [:]
    }
}
