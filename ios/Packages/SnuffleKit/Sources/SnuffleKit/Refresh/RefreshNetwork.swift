import Foundation

/// Shared by overlapping rounds in this process. Limits individual HTTP transfers, including paging,
/// token renewals and requests nested in connector task groups. Queue time precedes URLSession timeouts.
actor RefreshQueue {
    static let shared = RefreshQueue()
    static let limit = 8

    enum Lane: Hashable {
        case posthog(URL), appleLookup, applePage

        var limit: Int {
            switch self {
            case .posthog: 3
            case .appleLookup: PublicAppStoreClient.width
            case .applePage: PublicAppStoreClient.pageWidth
            }
        }
    }

    private struct Slot {
        let lane: Lane?
        let background: Bool
    }

    private struct Waiter {
        let id: UUID
        let slot: Slot
        let resume: CheckedContinuation<Void, any Error>
    }

    private var running = 0
    private var background = 0
    private var inLane: [Lane: Int] = [:]
    private var waiting: [Waiter] = []

    func transfer<T: Sendable>(lane: Lane?, background: Bool, _ send: @Sendable () async throws -> T) async throws -> T {
        let slot = Slot(lane: lane, background: background)
        try Task.checkCancellation()
        if available(slot) {
            take(slot)
        } else {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { resume in
                    waiting.append(Waiter(id: id, slot: slot, resume: resume))
                }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }
        defer { release(slot) }
        try Task.checkCancellation()
        return try await send()
    }

    private func available(_ slot: Slot) -> Bool {
        guard running < Self.limit, !slot.background || background < 4 else { return false }
        return slot.lane.map { inLane[$0, default: 0] < $0.limit } ?? true
    }

    private func take(_ slot: Slot) {
        running += 1
        if slot.background { background += 1 }
        if let lane = slot.lane { inLane[lane, default: 0] += 1 }
    }

    private func release(_ slot: Slot) {
        running -= 1
        if slot.background { background -= 1 }
        if let lane = slot.lane {
            inLane[lane, default: 0] -= 1
            if inLane[lane] == 0 { inLane[lane] = nil }
        }
        // A saturated PostHog project must never block unrelated transfers behind it.
        let next = waiting.firstIndex { !$0.slot.background && available($0.slot) }
            ?? waiting.firstIndex { available($0.slot) }
        if let next {
            let waiter = waiting.remove(at: next)
            take(waiter.slot)
            waiter.resume.resume()
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).resume.resume(throwing: CancellationError())
    }
}

/// Read reuse is local to one refresh and its subsequent store listings. Never share across credentials,
/// rounds or writes. Only small successful reads are retained, in memory, for queued duplicate projects.
public actor RefreshNetwork {
    @TaskLocal static var current: RefreshNetwork?
    @TaskLocal static var background = false

    let date: Date?

    public init(date: Date? = nil) { self.date = date }

    private struct Key: Hashable {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data?
    }

    private var active: [Key: Task<Data, any Error>] = [:]
    private var completed: [Key: Data] = [:]
    private var remaining = 2 * 1024 * 1024

    func read(_ request: URLRequest, connector: ConnectorID, send: @escaping @Sendable () async throws -> Data) async throws -> Data {
        try Task.checkCancellation()
        let background = Self.background
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let query = connector == .posthog && method == "POST" && url.path.hasSuffix("/query")
        let vital = connector == .googlePlay && url.path.hasSuffix(":query")
        // The query URL includes the instance and project, independent of the credential.
        let lane: RefreshQueue.Lane?
        switch url.host {
        case "apps.apple.com": lane = .applePage
        case "itunes.apple.com": lane = .appleLookup
        default: lane = query ? .posthog(url) : nil
        }
        let transfer = {
            try await RefreshQueue.shared.transfer(lane: lane, background: background, send)
        }
        guard method == "GET" || query || vital else { return try await transfer() }

        let key = Key(url: url, method: method, headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody)
        if let saved = completed[key] { return saved }
        if let pending = active[key] { return try await pending.value }
        let task = Task { try await transfer() }
        active[key] = task
        defer { active[key] = nil }
        let data = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        let cost = data.count + (key.body?.count ?? 0)
        if !background, completed.count < 256, cost <= 64 * 1024, cost <= remaining {
            completed[key] = data
            remaining -= cost
        }
        return data
    }

    /// Child tasks inherit both values, including the background jobs started after cards have landed.
    @MainActor public func scheduleBackground(_ work: () -> Void) {
        Self.$current.withValue(self) {
            Self.$background.withValue(true, operation: work)
        }
    }
}
