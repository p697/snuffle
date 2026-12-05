import Foundation

/// What a refresh reads through each connection (`NumberRequest`), worked out before it starts from the numbers in use:
/// a connection is read once however many projects use it, and an hourly number only once its hour is up.
public struct NumberPlan: Sendable, Equatable {
    public var requests: [NumberRequest]

    /// `projects`: each project with the numbers it shows. `personal`: the connections whose own numbers are shown
    /// (待你处理). `force` reads everything now, hourly numbers too, as when a choice is previewed.
    public init(projects: [(Project, Set<Metric>)], personal: [Connection] = [], store: ReadingStore, now: Date, force: Bool = false) {
        var requests: [String: NumberRequest] = [:]
        // A resource two projects link is read once.
        var seen: [String: SourceLink] = [:]
        for (project, metrics) in projects {
            for metric in metrics {
                guard let spec = metric.spec, spec.isRead(in: project) else { continue }
                for link in project.links(spec.connector) where force || store.isDue(spec, kept: store.links[link.id]?[spec.id], at: now) {
                    let link = seen[link.id] ?? link
                    seen[link.id] = link
                    let key = NumberRequest.key(spec.connector, link.connectionId)
                    requests[key, default: NumberRequest(connector: spec.connector, connectionId: link.connectionId)].links[link, default: []].insert(spec.id)
                }
            }
        }
        for connection in personal {
            guard let reader = Connectors[connection.connector] as? any ReadsNumbers else { continue }
            for spec in reader.numbers where spec.owner == .person && (force || store.isDue(spec, kept: store.personal[connection.id]?[spec.id], at: now)) {
                let key = NumberRequest.key(connection.connector, connection.id)
                requests[key, default: NumberRequest(connector: connection.connector, connectionId: connection.id)].personal.insert(spec.id)
            }
        }
        // Registry order, so reads and failures come out the same way every time.
        let rank = Dictionary(uniqueKeysWithValues: Connectors.ids.enumerated().map { ($0.element, $0.offset) })
        self.requests = requests.values.filter { !$0.isEmpty }.sorted { (rank[$0.connector] ?? .max, $0.key) < (rank[$1.connector] ?? .max, $1.key) }
    }

    public var isEmpty: Bool { requests.isEmpty }
}

/// What reading a `NumberPlan` found: each connection's numbers, or why it could not be read.
public struct NumberResults: Sendable, Equatable {
    public struct Outcome: Sendable, Equatable {
        public var request: NumberRequest
        public var values: NumberValues?
        public var failure: SourceFailure?

        public init(request: NumberRequest, values: NumberValues) {
            self.request = request
            self.values = values
        }

        public init(request: NumberRequest, failure: SourceFailure) {
            self.request = request
            self.failure = failure
        }
    }

    public var at: Date
    public var outcomes: [Outcome]

    public init(at: Date, outcomes: [Outcome] = []) {
        self.at = at
        self.outcomes = outcomes
    }

    /// The failures of the connections `project`'s numbers were read through this time.
    public func failures(for project: Project) -> [SourceFailure] {
        let ids = Set(project.links.map(\.id))
        return outcomes.compactMap { outcome in
            outcome.failure.flatMap { failure in outcome.request.links.keys.contains { ids.contains($0.id) } ? failure : nil }
        }
    }
}

/// The numbers connectors read (`ReadsNumbers`), kept between refreshes: each link's, and each connection's own (the
/// person's). A number not read this time keeps its last reading, so an hourly one waits for its hour and a failing
/// connection leaves its numbers where they were.
public struct ReadingStore: Codable, Sendable, Equatable {
    public struct Kept: Codable, Hashable, Sendable {
        /// Nil when the service had nothing to show (too few people for Google's vitals): it waits for its hour too.
        public var reading: Reading?
        public var readAt: Date

        public init(reading: Reading?, readAt: Date) {
            self.reading = reading
            self.readAt = readAt
        }
    }

    /// By link (`SourceLink.id`), then number id.
    public var links: [String: [String: Kept]]
    /// By connection, then number id.
    public var personal: [UUID: [String: Kept]]
    /// Why each connection (`NumberRequest.key`) failed on its last read; gone once it reads again.
    public var failures: [String: SourceFailure]

    public init(links: [String: [String: Kept]] = [:], personal: [UUID: [String: Kept]] = [:], failures: [String: SourceFailure] = [:]) {
        self.links = links
        self.personal = personal
        self.failures = failures
    }

    /// Whether a refresh at `now` reads `spec` again, given what was kept of it.
    func isDue(_ spec: NumberSpec, kept: Kept?, at now: Date) -> Bool {
        guard spec.hourly, let kept else { return true }
        return now.timeIntervalSince(kept.readAt) >= Metric.hourlyInterval
    }

    /// Keeps what `results` read. A link a connector left out could not be read and keeps its numbers; a number left
    /// out of a link it read had nothing to show.
    public mutating func land(_ results: NumberResults) {
        for outcome in results.outcomes {
            let request = outcome.request
            guard let values = outcome.values else {
                if let failure = outcome.failure { failures[request.key] = failure }
                continue
            }
            failures[request.key] = nil
            for (link, wanted) in request.links {
                guard let read = values.links[link.id] else { continue }
                for id in wanted { links[link.id, default: [:]][id] = Kept(reading: read[id], readAt: results.at) }
            }
            if let connectionId = request.connectionId {
                for id in request.personal { personal[connectionId, default: [:]][id] = Kept(reading: values.personal[id], readAt: results.at) }
            }
        }
    }

    /// `id`'s reading in `project`: added up over what the project links on its service (an iOS and an Android
    /// repository), set against the sum before only when every one of them has one.
    public func reading(_ id: String, in project: Project) -> Reading? {
        guard let spec = Connectors.number(id) else { return nil }
        let readings = project.links(spec.connector).compactMap { links[$0.id]?[id]?.reading }
        guard !readings.isEmpty else { return nil }
        // Ratings and rates do not add up: the first link's stands for the project.
        guard spec.unit == .count || spec.unit == .money else { return readings[0] }
        let previous = readings.allSatisfy { $0.previous != nil } ? readings.compactMap(\.previous).reduce(0, +) : nil
        return Reading(readings.map(\.value).reduce(0, +), previous: previous)
    }

    /// Why the numbers read through `connection` failed on its last read; nil once it reads again.
    public func failure(of connection: Connection) -> SourceFailure? {
        failures[NumberRequest.key(connection.connector, connection.id)]
    }

    /// The person's numbers read through `connection`.
    public func personal(_ connection: UUID) -> [String: Reading] {
        (personal[connection] ?? [:]).compactMapValues(\.reading)
    }

    /// Forget removed links and connections. Return whether the caller needs to publish a changed store.
    @discardableResult
    public mutating func prune(projects: [Project], connections: [Connection]) -> Bool {
        guard !links.isEmpty || !personal.isEmpty || !failures.isEmpty else { return false }
        let sources = projects.flatMap(\.links)
        let linked = Set(sources.map(\.id))
        let ids = Set(connections.map(\.id))
        let keys = Set(sources.map { NumberRequest.key($0.connector, $0.connectionId) } + connections.map { NumberRequest.key($0.connector, $0.id) })
        guard !linked.isSuperset(of: links.keys) || !ids.isSuperset(of: personal.keys) || !keys.isSuperset(of: failures.keys) else { return false }
        links = links.filter { linked.contains($0.key) }
        personal = personal.filter { ids.contains($0.key) }
        failures = failures.filter { keys.contains($0.key) }
        return true
    }
}

extension ProjectSnapshot {
    /// Takes `project`'s connector numbers from `store`, and the failures of the connections they were read through
    /// this time (`results`), into the snapshot the card draws.
    public mutating func take(_ store: ReadingStore, _ results: NumberResults?, for project: Project) {
        for spec in Connectors.numbers where spec.isRead(in: project) {
            let metric = Metric.reading(spec.id)
            guard let reading = store.reading(spec.id, in: project) else { continue }
            values[metric] = reading.value
            previous[metric] = reading.previous
        }
        let failing = Set(failures.map(\.connector))
        for failure in results?.failures(for: project) ?? [] where !failing.contains(failure.connector) {
            failures.append(failure)
        }
    }
}

/// One project's part of a refresh: what it shows, and what was kept from the refreshes before.
public struct ProjectRead: Sendable {
    public var project: Project
    public var metrics: Set<Metric>
    public var previous: ProjectSnapshot?
    public var kept: [Review]

    public init(project: Project, metrics: Set<Metric>, previous: ProjectSnapshot? = nil, kept: [Review] = []) {
        self.project = project
        self.metrics = metrics
        self.previous = previous
        self.kept = kept
    }
}

/// Owns the concurrent reads behind one refresh, including the shared connection request.
public struct RefreshBatch: Sendable {
    public let tasks: [Task<RefreshResult, Never>]
    fileprivate let numbers: Task<[UUID: NumberResults], Never>

    public func cancel() {
        numbers.cancel()
        tasks.forEach { $0.cancel() }
    }
}

extension NumberResults {
    /// Index each requested link once. A card commits only its own links, even when several projects shared
    /// a network request. The first card also commits the account-level numbers.
    func byProject(_ projects: [Project]) -> [UUID: NumberResults] {
        guard let first = projects.first else { return [:] }
        var owners: [String: Set<UUID>] = [:]
        for project in projects {
            for link in project.links { owners[link.id, default: []].insert(project.id) }
        }
        var results: [UUID: NumberResults] = [:]
        for outcome in outcomes {
            var requests: [UUID: NumberRequest] = [:]
            let source = outcome.request
            let base = NumberRequest(connector: source.connector, connectionId: source.connectionId)
            if !source.personal.isEmpty { requests[first.id, default: base].personal = source.personal }
            for (link, wanted) in source.links {
                for id in owners[link.id] ?? [] { requests[id, default: base].links[link] = wanted }
            }
            for (id, request) in requests {
                var part = outcome
                part.request = request
                results[id, default: NumberResults(at: at)].outcomes.append(part)
            }
        }
        return results
    }
}

extension DataProvider {
    /// Projects read concurrently. Each connection is queried once and its results follow the cards they belong to.
    public func refreshBatch(_ reads: [ProjectRead], personal: [Connection] = [], readings: ReadingStore, now: Date) -> RefreshBatch {
        let plan = NumberPlan(projects: reads.map { ($0.project, $0.metrics) }, personal: personal, store: readings, now: now)
        let numbers = Task { plan.isEmpty ? [:] : await read(plan).byProject(reads.map(\.project)) }
        let tasks = reads.map { read in
            Task {
                var result = await refresh(read.project, metrics: read.metrics, previous: read.previous, kept: read.kept)
                result.numbers = await numbers.value[read.project.id]
                return result
            }
        }
        return RefreshBatch(tasks: tasks, numbers: numbers)
    }

    public func refresh(_ reads: [ProjectRead], personal: [Connection] = [], readings: ReadingStore, now: Date) -> [Task<RefreshResult, Never>] {
        refreshBatch(reads, personal: personal, readings: readings, now: now).tasks
    }

    /// `metrics`' connector numbers in `project`, read now: what a choice would show before it is made.
    public func readings(_ metrics: Set<Metric>, of project: Project) async throws -> [Metric: Double] {
        let wanted = metrics.filter { $0.spec != nil }
        guard !wanted.isEmpty else { return [:] }
        let results = await read(NumberPlan(projects: [(project, wanted)], store: ReadingStore(), now: Date(), force: true))
        var store = ReadingStore()
        store.land(results)
        var values: [Metric: Double] = [:]
        for metric in wanted {
            if case .reading(let id) = metric, let reading = store.reading(id, in: project) { values[metric] = reading.value }
        }
        if values.isEmpty, let failure = results.outcomes.compactMap(\.failure).first { throw failure }
        return values
    }
}
