import Foundation
import Testing
@testable import SnuffleKit

struct ReportingTests {
    private var sample: Project {
        Project(name: "Demo", tint: .ink, posthog: .init(connectionId: UUID(), projectId: 1, projectName: "Demo", timeZone: "Asia/Shanghai"))
    }

    @Test func legacyProjectsUseUTCUntilOverridden() throws {
        var project = sample
        project.metrics.since = Date(timeIntervalSince1970: 1798300800)
        let data = try JSONEncoder().encode([project])
        let legacy = Data("{\"projects\":".utf8) + data + Data("}".utf8)
        var workspace = try JSONDecoder().decode(Workspace.self, from: legacy)
        #expect(workspace.projects.first?.reportingTimeZone == "UTC")
        #expect(workspace.projects.first?.metrics.since == Date(timeIntervalSince1970: 1798329600))
        workspace.projects.append(workspace.projects[0])
        workspace.reportingZone = .postHog
        #expect(workspace.projects.allSatisfy { $0.metrics.since == project.metrics.since })
        workspace.projects[1] = sample
        #expect(workspace.projects.map(\.reportingTimeZone) == ["Asia/Shanghai", "Asia/Shanghai"])
        workspace.projects[0].zoneOverride = .fixed("Europe/Berlin")
        workspace.projects[0].posthog?.timeZone = "Asia/Tokyo"
        workspace.reportingZone = .fixed("America/New_York")
        let saved = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
        #expect(saved == workspace)
        #expect(saved.projects.map(\.reportingTimeZone) == ["Europe/Berlin", "America/New_York"])
        workspace.projects[0].zoneOverride = .postHog
        #expect(workspace.projects[0].reportingTimeZone == "Asia/Tokyo")
        workspace.projects[0].zoneOverride = nil
        #expect(workspace.projects[0].reportingTimeZone == "America/New_York")
    }

    @Test func midnightChangesInvalidateTheOldTallyAndPreserveStartDate() throws {
        var project = sample
        let midnight = try #require(ISO8601DateFormatter().date(from: "2026-12-27T00:00:00Z"))
        project.metrics.since = midnight
        var workspace = Workspace(projects: [project])
        var cache = RefreshCache(snapshots: [project.id: .init(projectId: project.id, fetchedAt: midnight, dayStart: midnight)])
        #expect(cache.discardMismatchedDays(for: workspace.projects).isEmpty)
        workspace.reportingZone = .postHog
        #expect(workspace.projects[0].metrics.since == midnight.addingTimeInterval(-8 * 3600))
        #expect(cache.discardMismatchedDays(for: workspace.projects).count == 1)
        #expect(cache.snapshots.isEmpty)
        let clock = ProjectClock(now: midnight, timeZoneIdentifier: workspace.projects[0].reportingTimeZone)
        #expect(clock.todayStart == midnight.addingTimeInterval(-8 * 3600))
        #expect(PostHogQueries.peopleToday(PeopleScope(project.metrics), clock: clock).contains("fromUnixTimestamp(1798300800)"))
    }

    @Test func foldedSlotsSwapPersistAndReplaceUnavailableSources() throws {
        var project = sample
        let expanded = project.card
        #expect(project.foldedMetrics == [.newUsers, .activeToday, .totalUsers])
        project.metrics.revenue = .posthogEvent(event: "purchase", valueProperty: "amount")
        #expect(project.foldedMetrics == [.newUsers, .activeToday, .revenue])
        project.placeFolded(.activeToday, at: 0)
        project.placeFolded(.activeMonth, at: 1)
        #expect(project.foldedMetrics == [.activeToday, .activeMonth, .revenue])
        #expect(MetricsInUse.forProject(project, widgets: []).contains(.activeMonth))
        #expect(project.card == expanded)
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(saved.foldedMetrics == project.foldedMetrics)
        var other = sample
        other.foldedMetricIDs = saved.foldedMetricIDs
        #expect(other.foldedMetrics == [.activeToday, .activeMonth, .totalUsers])
        other.foldedMetricIDs = ["total_users", "total_users", "missing"]
        #expect(Set(other.foldedMetrics).count == 3)
        other.foldedMetricIDs = nil
        #expect(other.foldedMetrics == sample.foldedMetrics)
    }
}
