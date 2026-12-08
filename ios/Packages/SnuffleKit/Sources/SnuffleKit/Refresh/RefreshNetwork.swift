import CryptoKit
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
    private var cancelledWaiters: Set<UUID> = []

    func transfer<T: Sendable>(lane: Lane?, background: Bool, _ send: @Sendable () async throws -> T) async throws -> T {
        let slot = Slot(lane: lane, background: background)
        try Task.checkCancellation()
        if available(slot) {
            take(slot)
        } else {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled || self.cancelledWaiters.remove(id) != nil {
                        resume.resume(throwing: CancellationError())
                    } else {
                        self.waiting.append(Waiter(id: id, slot: slot, resume: resume))
                    }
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
        if let index = waiting.firstIndex(where: { $0.id == id }) {
            waiting.remove(at: index).resume.resume(throwing: CancellationError())
        } else {
            cancelledWaiters.insert(id)
        }
    }
}

/// Read reuse is local to one refresh and its subsequent store listings. Never share across credentials,
/// rounds or writes. Only small successful reads are retained, in memory, for queued duplicate projects.
public actor RefreshNetwork {
    @TaskLocal static var current: RefreshNetwork?
    @TaskLocal static var background = false

    let date: Date?

    public init(date: Date? = nil) { self.date = date }

    /// Hashed cache key so Authorization headers and tokens are never retained in memory.
    private struct Key: Hashable {
        let digest: Data

        init(url: URL, method: String, headers: [String: String], body: Data?) {
            var hasher = SHA256()
            hasher.update(data: Data(method.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(url.absoluteString.utf8))
            hasher.update(data: Data([0]))
            for name in headers.keys.sorted() {
                hasher.update(data: Data(name.utf8))
                hasher.update(data: Data([0x3A]))
                hasher.update(data: Data((headers[name] ?? "").utf8))
                hasher.update(data: Data([0]))
            }
            if let body { hasher.update(data: body) }
            digest = Data(hasher.finalize())
        }
    }

    private struct SharedTransfer {
        let task: Task<Data, any Error>
        var waiters: Int
    }

    private var active: [Key: SharedTransfer] = [:]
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

        let bodyCount = request.httpBody?.count ?? 0
        let key = Key(url: url, method: method, headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody)
        if let saved = completed[key] { return saved }
        let task: Task<Data, any Error>
        let owner: Bool
        if var existing = active[key] {
            existing.waiters += 1
            active[key] = existing
            task = existing.task
            owner = false
        } else {
            let created = Task { try await transfer() }
            active[key] = SharedTransfer(task: created, waiters: 1)
            task = created
            owner = true
        }
        defer { releaseWaiter(for: key, cancelIfLast: false) }
        let data = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.releaseWaiter(for: key, cancelIfLast: true) }
        }
        if owner {
            let cost = data.count + bodyCount
            if !background, completed.count < 256, cost <= 64 * 1024, cost <= remaining {
                completed[key] = data
                remaining -= cost
            }
        }
        return data
    }

    private func releaseWaiter(for key: Key, cancelIfLast: Bool) {
        guard var entry = active[key] else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            active[key] = nil
            if cancelIfLast { entry.task.cancel() }
        } else {
            active[key] = entry
        }
    }

    /// Child tasks inherit both values, including the background jobs started after cards have landed.
    @MainActor public func scheduleBackground(_ work: () -> Void) {
        Self.$current.withValue(self) {
            Self.$background.withValue(true, operation: work)
        }
    }
}
