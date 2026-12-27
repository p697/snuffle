import Foundation

/// A local reporting preference. Keep the original PostHog zone on its link even when it isn't used.
public enum ReportingZone: Codable, Hashable, Sendable {
    case postHog
    case fixed(String)

    public static let utc = Self.fixed("UTC")

    public func identifier(source: String?) -> String {
        let name: String
        switch self {
        case .postHog: name = source ?? "UTC"
        case .fixed(let id): name = id
        }
        return TimeZone(identifier: name) == nil ? "UTC" : name
    }
}

extension Project {
    public var reportingTimeZone: String? {
        guard let link = posthog else { return nil }
        return (zoneOverride ?? workspaceZone).identifier(source: link.timeZone)
    }

    func inheriting(_ zone: ReportingZone) -> Project {
        var copy = self
        copy.workspaceZone = zone
        copy.rebaseFirstDay(from: self)
        return copy
    }

    /// Preserve the chosen calendar date of the first day when its midnight moves.
    public mutating func rebaseFirstDay(from old: Project) {
        guard let date = metrics.since, date == old.metrics.since,
              let before = old.reportingTimeZone, let after = reportingTimeZone, before != after,
              let zone = TimeZone(identifier: after) else { return }
        let key = ProjectClock(now: date, timeZoneIdentifier: before).dayKey(date)
        metrics.since = DashboardReading.Counting.dayStart(key, in: zone) ?? date
    }

    /// Preserve the positions of available choices when copying a row to another project.
    public var foldedMetrics: [Metric] {
        guard posthog != nil else { return [] }
        let defaults: [Metric] = [.newUsers, .activeToday, Metric.revenue.isAvailable(in: self) ? .revenue : .totalUsers]
        guard let ids = foldedMetricIDs else { return defaults }
        var used = Set<Metric>()
        var slots = defaults.indices.map { i -> Metric? in
            guard ids.indices.contains(i), let metric = Metric(id: ids[i]), metric.isShared,
                  metric.isAvailable(in: self), used.insert(metric).inserted else { return nil }
            return metric
        }
        for i in slots.indices where slots[i] == nil {
            let candidates = [defaults[i], .totalUsers] + defaults
            slots[i] = candidates.first { used.insert($0).inserted }
        }
        return slots.compactMap { $0 }
    }

    public mutating func placeFolded(_ metric: Metric, at index: Int) {
        var row = foldedMetrics
        guard row.indices.contains(index), metric.isShared, metric.isAvailable(in: self) else { return }
        if let other = row.firstIndex(of: metric) { row.swapAt(other, index) } else { row[index] = metric }
        foldedMetricIDs = row.map(\.id)
    }

    public var cardNumbers: [Metric] { card.metrics + (card.trend ? foldedMetrics : []) }
}

extension RefreshCache {
    /// Also works on pre-preference caches, which recorded the actual start instant.
    public mutating func discardMismatchedDays(for projects: [Project]) -> [Project] {
        projects.filter { project in
            guard let zone = project.reportingTimeZone, let old = snapshots[project.id],
                  ProjectClock(now: old.fetchedAt, timeZoneIdentifier: zone).todayStart != old.dayStart else { return false }
            snapshots[project.id] = nil
            overviewMarks[project.id] = nil
            return true
        }
    }
}
