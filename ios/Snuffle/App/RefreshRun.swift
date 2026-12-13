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

/// When a refresh's cards lift and land. Cards take their turns in display order: a card lifts on its turn, whether
/// or not its read is back, and its lift goes only as its numbers land, so the stroke never leaves a card whose numbers
/// have not changed yet. A card whose read hangs past `patience` stays lifted while the cards after it go on in order,
/// and lands the moment its read is back. Pure and clock-driven, so it can be tested without waiting.
struct RevealPlan<Value> {
    enum Action {
        case lift(Int)
        case land(Int, Value)
    }

    struct Timing {
        /// The first card stays lifted at least this long into the round, so its lift is seen.
        var firstLanding: Duration = .milliseconds(650)
        /// A first read of a product of the person's own: the cat sniffs two beats longer before it lands.
        var meetingLanding: Duration = .milliseconds(2400)
        /// After a card lands, the eye stays on its rolling digits for this long before the next card lifts.
        var settle: Duration = .milliseconds(200)
        /// Each later card stays lifted at least this long.
        var lift: Duration
        /// How long a card's turn waits for its read before the cards after it go on.
        var patience: Duration = .seconds(5)

        init(count: Int) {
            lift = switch count {
            case ...3: .milliseconds(450)
            case 4...5: .milliseconds(300)
            default: .milliseconds(220)
            }
        }
    }

    private let count: Int
    private let meetings: Set<Int>
    private let timing: Timing
    private let start: ContinuousClock.Instant
    private var arrived: [Int: Value] = [:]
    /// The card whose turn it is, and when it lifted.
    private var turn = 0
    private var lifted: ContinuousClock.Instant?
    private var lastLanding: ContinuousClock.Instant?
    /// Cards passed over while their reads hang: they stay lifted and land as soon as they come.
    private var passed: Set<Int> = []
    /// The reads ended (cancelled): a missing read no longer holds the cards after it.
    private var ended = false

    init(count: Int, meetings: Set<Int> = [], timing: Timing? = nil, start: ContinuousClock.Instant) {
        self.count = count
        self.meetings = meetings
        self.timing = timing ?? Timing(count: count)
        self.start = start
    }

    var isDone: Bool { turn >= count && passed.isEmpty }

    mutating func arrive(_ value: Value, at index: Int) { arrived[index] = value }

    mutating func end() { ended = true }

    /// What happens now, and when to ask again if nothing arrives first.
    mutating func advance(now: ContinuousClock.Instant) -> (actions: [Action], wake: ContinuousClock.Instant?) {
        var actions: [Action] = []
        for index in passed.sorted() {
            guard let value = arrived.removeValue(forKey: index) else { continue }
            passed.remove(index)
            actions.append(.land(index, value))
        }
        if ended { passed = [] }
        while turn < count {
            guard let liftedAt = lifted else {
                let liftAt = lastLanding.map { $0 + timing.settle } ?? start
                guard now >= liftAt else { return (actions, liftAt) }
                lifted = now
                actions.append(.lift(turn))
                continue
            }
            if let value = arrived[turn] {
                var earliest = turn == 0 ? start + timing.firstLanding : liftedAt + timing.lift
                if meetings.contains(turn) { earliest = max(earliest, start + timing.meetingLanding) }
                guard now >= earliest else { return (actions, earliest) }
                arrived[turn] = nil
                actions.append(.land(turn, value))
                lastLanding = now
            } else if ended {
                // Nothing will come for it; the lift goes with the round.
            } else {
                // Passing over only helps when a later card has its numbers; otherwise its read lands it.
                let giveUp = liftedAt + timing.patience
                guard now >= giveUp else { return (actions, giveUp) }
                guard arrived.keys.contains(where: { $0 > turn }) else { return (actions, nil) }
                passed.insert(turn)
                lastLanding = lastLanding ?? now
            }
            turn += 1
            lifted = nil
        }
        return (actions, nil)
    }
}

extension RefreshRun {
    /// The batch's reads as the refresh shows them: lifts and landings in display order, each at its time.
    static func reveals(_ events: AsyncStream<RefreshBatch.Event>, count: Int, meetings: Set<Int> = [],
                        timing: RevealPlan<RefreshResult>.Timing? = nil) -> AsyncStream<RevealPlan<RefreshResult>.Action> {
        enum Input: Sendable { case ready(Int, RefreshResult), tick, end }
        return AsyncStream { output in
            let worker = Task {
                let (inbox, post) = AsyncStream.makeStream(of: Input.self)
                let forward = Task {
                    for await event in events {
                        if case .ready(let index, let result) = event { post.yield(.ready(index, result)) }
                    }
                    post.yield(.end)
                }
                var alarm: Task<Void, Never>?
                defer {
                    forward.cancel()
                    alarm?.cancel()
                    output.finish()
                }
                var plan = RevealPlan<RefreshResult>(count: count, meetings: meetings, timing: timing, start: .now)
                // One alarm at a time: the next moment the plan has something to do without a new read.
                @MainActor func pump() {
                    let (actions, wake) = plan.advance(now: .now)
                    for action in actions { output.yield(action) }
                    alarm?.cancel()
                    alarm = wake.map { wake in
                        Task {
                            guard (try? await Task.sleep(until: wake, clock: .continuous)) != nil else { return }
                            post.yield(.tick)
                        }
                    }
                }
                pump()
                guard !plan.isDone else { return }
                for await input in inbox {
                    guard !Task.isCancelled else { return }
                    switch input {
                    case .ready(let index, let result): plan.arrive(result, at: index)
                    case .tick: break
                    case .end: plan.end()
                    }
                    pump()
                    if plan.isDone { return }
                }
            }
            output.onTermination = { _ in worker.cancel() }
        }
    }
}
