import CryptoKit
import Foundation

/// Local definitions, independent of permission to read an older result. A rename or a refresh never
/// invalidates a follow-up. No project, connector or event names are retained in the proof.
public struct AskCounting: Sendable {
    public enum Kind: String, Codable, Sendable { case event, revenue }

    private struct Entry: Sendable {
        let rules: Data
        let event: Data?
        let revenue: Data?
    }
    private let entries: [UUID: Entry]
    public let stamp: Data?

    public init(projects: [Project]) {
        var entries: [UUID: Entry] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for project in projects {
            guard let entry = Self.entry(project, encoder: encoder) else { continue }
            entries[project.id] = entry
        }
        self.entries = entries
        if entries.isEmpty { stamp = nil }
        else {
            var hash = SHA256()
            for rules in entries.values.map(\.rules).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                hash.update(data: rules)
            }
            stamp = Data(hash.finalize())
        }
    }

    /// Ordinary notes have no basis. An event alias follows its PostHog resource, while a revenue
    /// definition follows its own billing source, measure, time zone and currency.
    public func basis(for kind: Kind, in id: UUID) -> Data? {
        guard let entry = entries[id] else { return nil }
        return kind == .event ? entry.event : entry.revenue
    }

    /// Additional projects can become available during an approved connection. A changed definition
    /// in a project already included in the request must not be silently mixed with its old reads.
    public func agrees(with other: Self, in ids: Set<UUID>) -> Bool {
        ids.allSatisfy { entries[$0]?.rules == other.entries[$0]?.rules }
    }

    private static func entry(_ project: Project, encoder: JSONEncoder) -> Entry? {
        let people = project.posthog
        guard people != nil || project.revenueConnector != nil else { return nil }
        func digest(_ fields: [String]) -> Data {
            Data(SHA256.hash(data: JSONValue.array(fields.map(JSONValue.string)).wireData))
        }
        func encoded<T: Encodable>(_ value: T) -> String {
            guard let data = try? encoder.encode(value) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        func link(_ source: ConnectorID) -> [String]? {
            guard source != .posthog || people != nil, let link = project.link(source),
                  let connection = link.connectionId, !link.resourceId.isEmpty else { return nil }
            return [project.id.uuidString, source.rawValue, connection.uuidString, link.resourceId]
        }
        let event = link(.posthog).map(digest)
        let revenue = project.revenueConnector.flatMap(link).map { identity in
            digest(identity + [encoded(project.metrics.revenue), project.askRevenueCurrency ?? "",
                               project.revenueConnector == .posthog ? project.reportingTimeZone ?? "" : "UTC"])
        }
        guard event != nil || revenue != nil else { return nil }
        var rules = [project.id.uuidString, event?.base64EncodedString() ?? "", revenue?.base64EncodedString() ?? ""]
        if let people {
            var metrics = project.metrics.inEffect
            // MetricSettings contains an unordered set and a dashboard name. Keep the query inputs only.
            let excluded = metrics.excludedSurfaces?.map(\.rawValue).sorted() ?? []
            let watched = project.metrics.surfaces?.filter { $0.role == .alone }.map(\.id).sorted() ?? []
            let dashboard = metrics.dashboard?.id
            metrics.excludedSurfaces = nil
            metrics.dashboard = nil
            metrics.conditions.sort()
            let payments = (project.payments?.events ?? []).map { item in
                encoded([item.event, item.amount ?? ""] + item.surfaces.sorted())
            }.sorted()
            rules += [project.reportingTimeZone ?? "", people.baseCurrency ?? "", encoded(metrics), encoded(excluded),
                      encoded(watched), encoded(dashboard), encoded(payments)]
        }
        return Entry(rules: digest(rules), event: event, revenue: revenue)
    }
}
