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

/// Prefer project order during the first beat. After the deadline, drain buffered cards in
/// display order and let subsequent completions through immediately. Never move the cards.
struct RevealQueue<Value> {
    private var pending: [Int: Value] = [:]
    private var next = 0
    private var released = false
    private let count: Int

    init(count: Int) { self.count = count }

    static func spacing(for count: Int) -> Duration {
        switch count {
        case ...3: .milliseconds(450)
        case 4...5: .milliseconds(300)
        default: .milliseconds(220)
        }
    }

    mutating func insert(_ value: Value, at index: Int) -> [(Int, Value)] {
        if released { return [(index, value)] }
        pending[index] = value
        var batch: [(Int, Value)] = []
        while let item = pending.removeValue(forKey: next) {
            batch.append((next, item))
            next += 1
        }
        return batch
    }

    mutating func release() -> [(Int, Value)] {
        released = true
        // One bounded pass per round, not one scan per completion.
        return (next..<count).compactMap { index in pending.removeValue(forKey: index).map { (index, $0) } }
    }
}

extension RefreshRun {
    /// A single alarm wakes the consumer even if the first read hangs and all others have finished.
    static func reveals(_ events: AsyncStream<RefreshBatch.Event>, count: Int,
                        grace: Duration = .milliseconds(1200)) -> AsyncStream<(Int, RefreshResult)> {
        AsyncStream { output in
            let worker = Task {
                var queue = RevealQueue<RefreshResult>(count: count)
                let alarm = Task {
                    try await Task.sleep(for: grace)
                    for pair in queue.release() { output.yield(pair) }
                }
                defer {
                    alarm.cancel()
                    output.finish()
                }
                for await event in events {
                    guard !Task.isCancelled else { return }
                    if case .ready(let index, let result) = event {
                        for pair in queue.insert(result, at: index) { output.yield(pair) }
                    }
                }
            }
            output.onTermination = { _ in worker.cancel() }
        }
    }
}
