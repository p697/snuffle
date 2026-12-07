import Foundation

/// Starts projects in display order, and publishes them in completion order.
public struct RefreshBatch: Sendable {
    public enum Event: Sendable {
        case started(Int)
        case ready(Int, RefreshResult)
    }

    public static let projectLimit = 3
    public let events: AsyncStream<Event>
    public let personal: Task<NumberResults, Never>?
    /// The connections whose own numbers (`NumberSpec.Owner.person`) `personal` reads.
    public let accountConnections: Set<UUID>
    /// The connections whose own numbers ride with a card's read, by card index: the same API call reads them.
    public let cardConnections: [Int: Set<UUID>]
    public let network: RefreshNetwork
    fileprivate let cards: Task<Void, Never>

    public func cancel() {
        cards.cancel()
        personal?.cancel()
    }
}

/// A batchable connection is read on admission of its first dependent card. Stores send
/// independent requests per app, so a slow storefront cannot delay another app's rating.
private actor ConnectionReads {
    let personal: [NumberRequest]
    /// Card index → connections whose own numbers travel with that card's request.
    let cardPersonal: [Int: Set<UUID>]
    private let requests: [NumberRequest]
    private let dependencies: [[(Int, NumberRequest)]]
    private var tasks: [Int: Task<NumberResults, Never>] = [:]

    init(plan: NumberPlan, reads: [ProjectRead]) {
        var owners: [String: [Int]] = [:]
        for (index, read) in reads.enumerated() {
            for link in read.project.links { owners[link.id, default: []].append(index) }
        }
        var personal: [NumberRequest] = []
        var requests: [NumberRequest] = []
        var dependencies = Array(repeating: [(Int, NumberRequest)](), count: reads.count)
        var cardPersonal: [Int: Set<UUID>] = [:]
        for source in plan.requests {
            if source.links.isEmpty {
                personal.append(source)
                continue
            }
            let separate = source.connector == .appStore || source.connector == .googlePlay
            let base = NumberRequest(connector: source.connector, connectionId: source.connectionId)
            var parts: [Int: NumberRequest] = [:]
            for (link, wanted) in source.links {
                var single = base
                single.links[link] = wanted
                for index in owners[link.id] ?? [] {
                    guard wanted.contains(where: { reads[index].metrics.contains(.reading($0)) }) else { continue }
                    if separate {
                        dependencies[index].append((requests.count, single))
                    } else {
                        parts[index, default: base].links[link] = wanted
                    }
                }
                if separate { requests.append(single) }
            }
            if separate { continue }
            // Account numbers returned by the same API call travel with a card using that connection.
            if let first = parts.keys.min() {
                parts[first]?.personal = source.personal
                if !source.personal.isEmpty, let id = source.connectionId { cardPersonal[first, default: []].insert(id) }
            }
            for (index, part) in parts { dependencies[index].append((requests.count, part)) }
            requests.append(source)
        }
        self.personal = personal
        self.cardPersonal = cardPersonal
        self.requests = requests
        self.dependencies = dependencies
    }

    func numbers(for index: Int, provider: any DataProvider, now: Date) async -> NumberResults? {
        guard !dependencies[index].isEmpty, !Task.isCancelled else { return nil }
        let pending = dependencies[index].map { key, part in
            let request = requests[key]
            let task = tasks[key] ?? Task { await provider.read(NumberPlan(requests: [request])) }
            tasks[key] = task
            return (task, part)
        }
        return await withTaskCancellationHandler {
            var results = NumberResults(at: now)
            for (task, part) in pending {
                guard var outcome = await task.value.outcomes.first else { continue }
                outcome.request = part
                results.outcomes.append(outcome)
            }
            return results
        } onCancel: {
            // All dependents belong to this same round.
            for (task, _) in pending { task.cancel() }
        }
    }
}

extension DataProvider {
    public func refreshBatch(_ reads: [ProjectRead], personal: [Connection] = [], readings: ReadingStore, now: Date) -> RefreshBatch {
        let plan = NumberPlan(projects: reads.map { ($0.project, $0.metrics) }, personal: personal, store: readings, now: now)
        let connections = ConnectionReads(plan: plan, reads: reads)
        let network = RefreshNetwork(date: now)
        let (events, output) = AsyncStream.makeStream(of: RefreshBatch.Event.self)
        let cards = Task {
            await RefreshNetwork.$current.withValue(network) {
                await withTaskGroup(of: (Int, RefreshResult).self) { group in
                    for (index, read) in reads.enumerated() {
                        if index >= RefreshBatch.projectLimit {
                            guard let (done, result) = await group.next(), !Task.isCancelled else { return }
                            output.yield(.ready(done, result))
                        }
                        guard !Task.isCancelled else { return }
                        output.yield(.started(index))
                        group.addTask {
                            async let numbers = connections.numbers(for: index, provider: self, now: now)
                            var result = await refresh(read.project, metrics: read.metrics, previous: read.previous, kept: read.kept)
                            result.numbers = await numbers
                            return (index, result)
                        }
                    }
                    for await (index, result) in group {
                        guard !Task.isCancelled else { return }
                        output.yield(.ready(index, result))
                    }
                }
            }
            output.finish()
        }
        // Account-only reads have no card dependency. They can finish after the cards.
        let account = connections.personal.isEmpty ? nil : Task {
            await RefreshNetwork.$current.withValue(network) {
                await RefreshNetwork.$background.withValue(true) {
                    await read(NumberPlan(requests: connections.personal))
                }
            }
        }
        output.onTermination = { reason in
            if case .cancelled = reason {
                cards.cancel()
                account?.cancel()
            }
        }
        return RefreshBatch(
            events: events, personal: account,
            accountConnections: account == nil ? [] : Set(connections.personal.compactMap(\.connectionId)),
            cardConnections: connections.cardPersonal, network: network, cards: cards
        )
    }
}
