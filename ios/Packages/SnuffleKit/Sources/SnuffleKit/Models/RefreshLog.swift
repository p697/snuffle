import Foundation

/// One finished refresh as the person saw it: when, from where, and what each project had just then. The sources can
/// be read again later for a day's numbers, never for the moment someone looked, so it is written down as it happens.
public struct RefreshRecord: Codable, Sendable, Equatable {
    public enum Place: String, Codable, Sendable { case app, widget }

    public var at: Date
    /// The time zone the phone was in, so "23:58" stays 23:58 after a trip.
    public var zone: String
    public var place: Place
    /// What started it (manual, open, connect, retry).
    public var trigger: String
    /// Which refresh it was, all time (`CatMemory.refreshes`), as awards count them (`Award.refresh`).
    public var number: Int
    public var projects: [ProjectEntry]

    public init(at: Date, zone: TimeZone = .current, place: Place, trigger: String, number: Int, projects: [ProjectEntry]) {
        // Whole seconds: that is what the file keeps.
        self.at = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down))
        self.zone = zone.identifier
        self.place = place
        self.trigger = trigger
        self.number = number
        self.projects = projects
    }

    /// One project in a refresh.
    public struct ProjectEntry: Codable, Sendable, Equatable {
        public enum Outcome: String, Codable, Sendable {
            /// Something moved since the refresh before.
            case moved
            /// Everything was read and nothing moved ("+0"). Its numbers are those of the record before, so they are
            /// left out: most refreshes of a heavy day are these.
            case quiet
            /// Nothing to compare with: the project's first read, the first of a day, or a source that failed.
            case unknown
        }

        public var id: UUID
        public var outcome: Outcome
        /// Start of the project's own day: today's numbers start over with it.
        public var day: Date
        /// The card's and the board's numbers and the sales, by `Metric.id`. Empty when quiet.
        public var values: [String: Double]
        /// How much each moved since the refresh before, by `Metric.id`, as the card marked it.
        public var changes: [String: Double]
        /// Reviews that came in with this refresh.
        public var reviews: [NewReview]
        /// Sources that did not answer, by `ConnectorID`.
        public var failed: [String]

        /// `change` is the card's mark (`SnapshotChange.overview`).
        public init(_ project: Project, snapshot: ProjectSnapshot, change: SnapshotChange?, newReviews: [Review] = []) {
            id = project.id
            day = snapshot.dayStart
            reviews = newReviews.map { NewReview(id: $0.id, stars: $0.rating) }
            failed = snapshot.failures.map(\.connector.rawValue).sorted()
            changes = Self.byId(change?.deltas ?? [:])
            outcome = switch change {
            case nil: .unknown
            case SnapshotChange.none?: reviews.isEmpty ? .quiet : .moved
            default: .moved
            }
            let kept = Set(project.cardNumbers + MetricsInUse.board + Metric.sales + [.newUsers])
            values = outcome == .quiet ? [:] : Self.byId(snapshot.values.filter { kept.contains($0.key) })
        }

        init(id: UUID, outcome: Outcome, day: Date, values: [String: Double] = [:], changes: [String: Double] = [:], reviews: [NewReview] = []) {
            self.id = id
            self.outcome = outcome
            self.day = day
            self.values = values
            self.changes = changes
            self.reviews = reviews
            failed = []
        }

        private static func byId(_ numbers: [Metric: Double]) -> [String: Double] {
            Dictionary(uniqueKeysWithValues: numbers.map { ($0.key.id, $0.value) })
        }

        enum CodingKeys: String, CodingKey { case id, outcome, day, values, changes, reviews, failed }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            outcome = try container.decode(Outcome.self, forKey: .outcome)
            day = try container.decode(Date.self, forKey: .day)
            values = try container.decodeIfPresent([String: Double].self, forKey: .values) ?? [:]
            changes = try container.decodeIfPresent([String: Double].self, forKey: .changes) ?? [:]
            reviews = try container.decodeIfPresent([NewReview].self, forKey: .reviews) ?? []
            failed = try container.decodeIfPresent([String].self, forKey: .failed) ?? []
        }

        /// Leaves out what is empty: a quiet project is a few dozen bytes.
        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(outcome, forKey: .outcome)
            try container.encode(day, forKey: .day)
            if !values.isEmpty { try container.encode(values, forKey: .values) }
            if !changes.isEmpty { try container.encode(changes, forKey: .changes) }
            if !reviews.isEmpty { try container.encode(reviews, forKey: .reviews) }
            if !failed.isEmpty { try container.encode(failed, forKey: .failed) }
        }
    }

    public struct NewReview: Codable, Sendable, Equatable {
        /// `Review.id`; its words stay in the cache, as long as the review is kept there.
        public var id: String
        public var stars: Int

        public init(id: String, stars: Int) {
            self.id = id
            self.stars = stars
        }
    }
}

/// Every finished refresh of the person's own numbers, a line of JSON each in a file per month (UTC), so adding one
/// never reads or rewrites the others however long the history gets. Kept on the phone only.
public struct RefreshLog: Sendable {
    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    /// Adds one, from the app or the widget. The line starts with its line break: one cut short by a crash spoils
    /// only itself.
    public func append(_ record: RefreshRecord) {
        do {
            let line = Data("\n".utf8) + (try Self.encoder.encode(record))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // One write at the end of the file, so the app's and the widget's never mix. A new file gets iOS's default
            // protection, the same `FileStore` asks for.
            let file = open(url(for: record.at).path(percentEncoded: false), O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            try handle.write(contentsOf: line)
            try handle.close()
        } catch {
            assertionFailure("Could not log a refresh: \(error)")
        }
    }

    /// The same off the main thread, in order with the app's other file writes (`SharedContainer.flushWrites`).
    public func appendInBackground(_ record: RefreshRecord) {
        FileStoreIO.queue.async { append(record) }
    }

    /// The refreshes from `start` up to `end`, oldest first. Lines that cannot be read are skipped.
    public func records(from start: Date, to end: Date) -> [RefreshRecord] {
        let first = Self.name(for: start), last = Self.name(for: end)
        return files().filter { $0.lastPathComponent >= first && $0.lastPathComponent <= last }
            .flatMap { file in
                Self.lines(of: file).compactMap { line in
                    // Most of a month's lines are other days': the time comes first in a line, so they are passed over.
                    if let at = Self.time(of: line), at < start || at >= end { return nil }
                    return try? Self.decoder.decode(RefreshRecord.self, from: line)
                }
            }
            .filter { $0.at >= start && $0.at < end }
            .sorted { $0.at < $1.at }
    }

    /// When the first refresh kept was; nil with none.
    public var first: Date? {
        for file in files() {
            if let at = Self.lines(of: file).lazy.compactMap({ Self.time(of: $0) }).min() { return at }
        }
        return nil
    }

    /// Takes a deleted project's numbers out of every refresh; the refreshes themselves still happened.
    public func forgetInBackground(project id: UUID) {
        FileStoreIO.queue.async { forget(project: id) }
    }

    func forget(project id: UUID) {
        for file in files() {
            var changed = false
            let lines = Self.lines(of: file).map { line -> Data in
                guard var record = try? Self.decoder.decode(RefreshRecord.self, from: line),
                      record.projects.contains(where: { $0.id == id }) else { return line }
                record.projects.removeAll { $0.id == id }
                guard let kept = try? Self.encoder.encode(record) else { return line }
                changed = true
                return kept
            }
            guard changed else { continue }
            do {
                try FileStoreIO.write(Data(lines.flatMap { Data("\n".utf8) + $0 }), to: file)
            } catch {
                assertionFailure("Could not rewrite \(file.lastPathComponent): \(error)")
            }
        }
    }

    private func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func url(for date: Date) -> URL { directory.appending(path: Self.name(for: date)) }

    private static func lines(of file: URL) -> [Data] {
        ((try? Data(contentsOf: file)) ?? Data()).split(separator: UInt8(ascii: "\n")).map { Data($0) }
    }

    /// The time at the start of a line, `{"at":1798603896,`.
    private static func time(of line: Data) -> Date? {
        let key = Data(#"{"at":"#.utf8)
        guard line.starts(with: key) else { return nil }
        let digits = line.dropFirst(key.count).prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        return Double(String(decoding: digits, as: UTF8.self)).map(Date.init(timeIntervalSince1970:))
    }

    /// "2026-12.jsonl"
    private static func name(for date: Date) -> String {
        date.formatted(.iso8601.year().month()) + ".jsonl"
    }
}
