import Foundation
import Testing
@testable import SnuffleKit

@Suite("Naming and finding projects")
struct WorkspaceTests {
    @Test func foundSurfacesAreKeptOnce() {
        let account = UUID()
        var project = Project(name: "Lumen", tint: .ink, posthog: PostHogLink(connectionId: account, projectId: 1, projectName: "Lumen", timeZone: "UTC"))
        project.metrics.excludedSurfaces = [.visitors]
        var workspace = Workspace(projects: [project])
        let found = [ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil)), ProjectSurface(id: "other", rule: .other)]
        let adopted = workspace.adopt(found, for: project.id)
        #expect(adopted)
        #expect(workspace.projects[0].metrics.surfaces == found && workspace.projects[0].metrics.excludedSurfaces == nil)
        let again = workspace.adopt([ProjectSurface(id: "other", rule: .other)], for: project.id)
        #expect(!again, "kept once")
        let nothing = workspace.adopt(nil, for: project.id)
        #expect(!nothing)
    }

    @Test func storeNamesLoseTheirTagline() {
        #expect(Project.shortName("Isaac Codex: TBOI Guide & Wiki") == "Isaac Codex")
        #expect(Project.shortName("Clawket - AI Pocket Coder") == "Clawket")
        #expect(Project.shortName("YouMind｜AI 创作") == "YouMind")
        #expect(Project.shortName("  Lumen Notes  ") == "Lumen Notes")
        // Too short to stand alone: keep the whole name.
        #expect(Project.shortName("Go: Run Tracker") == "Go: Run Tracker")
    }

    @Test func aStoreOnlyProjectIsFoundByItsPostHogTwin() {
        let account = UUID()
        let saved = Project(name: "Isaac Codex", tint: .ink, appStore: AppStoreLink(connectionId: nil, appId: "6811008944", appName: "Isaac Codex: TBOI Guide & Wiki", bundleId: "com.isaaccodex.app"))
        let other = Project(name: "Clawket", tint: .coral, posthog: PostHogLink(connectionId: account, projectId: 2, projectName: "Clawket", timeZone: "UTC"))
        let workspace = Workspace(projects: [saved, other])

        let incoming = Project(name: "Isaac Codex", tint: .ocean, posthog: PostHogLink(connectionId: account, projectId: 1, projectName: "Isaac Codex", timeZone: "UTC"))
        #expect(workspace.sameProduct(as: incoming)?.id == saved.id)

        // A project that already reads PostHog cannot take a second one.
        let clawket = Project(name: "Clawket", tint: .ocean, posthog: PostHogLink(connectionId: account, projectId: 3, projectName: "Clawket", timeZone: "UTC"))
        #expect(workspace.sameProduct(as: clawket) == nil)

        // Package names count as names.
        let play = Project(name: "", tint: .ink, googlePlay: GooglePlayLink(connectionId: account, packageName: "com.isaaccodex.app"))
        #expect(workspace.sameProduct(as: play)?.id == saved.id)

        // Short names never match.
        let app = Project(name: "App", tint: .ink, posthog: PostHogLink(connectionId: account, projectId: 4, projectName: "App", timeZone: "UTC"))
        #expect(workspace.sameProduct(as: app) == nil)
    }

    @Test func twoLookalikesAreLeftAlone() {
        let first = Project(name: "Lumen", tint: .ink, appStore: AppStoreLink(connectionId: nil, appId: "1", appName: "Lumen", bundleId: "a.lumen"))
        let second = Project(name: "Lumen Pro", tint: .ink, appStore: AppStoreLink(connectionId: nil, appId: "2", appName: "Lumen Pro", bundleId: "a.lumenpro"))
        let incoming = Project(name: "Lumen", tint: .ink, posthog: PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Lumen", timeZone: "UTC"))
        #expect(Workspace(projects: [first, second]).sameProduct(as: incoming) == nil)
    }

    @Test func projectsReadingASourceAreFound() {
        let saved = Project(name: "Clawket", tint: .ink, posthog: PostHogLink(connectionId: UUID(), projectId: 337, projectName: "Default project", timeZone: "UTC"))
        let workspace = Workspace(projects: [saved])
        #expect(workspace.project(reading: .posthog, id: "337")?.id == saved.id)
        #expect(workspace.project(reading: .posthog, id: "338") == nil)
        #expect(workspace.project(reading: .appStore, id: "337") == nil)
    }

    /// One RevenueCat key reads one RevenueCat project; two products linked to it would show the same revenue twice.
    @Test func projectsSharingASourceAreFound() {
        let account = UUID()
        let clawket = Project(name: "Clawket", tint: .ink, revenueCat: RevenueCatLink(connectionId: account, projectId: "proj_c", projectName: "Clawket"))
        var isaac = Project(name: "Isaac Codex", tint: .ink, revenueCat: RevenueCatLink(connectionId: account, projectId: "proj_c", projectName: "Clawket"))
        let workspace = Workspace(projects: [clawket, isaac])
        #expect(workspace.project(sharing: .revenueCat, with: isaac)?.id == clawket.id)
        #expect(workspace.project(sharing: .revenueCat, with: clawket)?.id == isaac.id)
        #expect(workspace.project(sharing: .posthog, with: isaac) == nil, "not connected")
        isaac.revenueCat?.projectId = "proj_i"
        #expect(Workspace(projects: [clawket, isaac]).project(sharing: .revenueCat, with: isaac) == nil)
    }

    @Test func aSecondProjectForTheSameProductMergesIntoTheFirst() {
        let account = UUID()
        let store = Project(name: "Isaac Codex", tint: .ocean, appStore: AppStoreLink(connectionId: nil, appId: "1", appName: "Isaac Codex", bundleId: "a.isaac"), iconVersion: 2)
        var counting = MetricSettings.standard
        counting.activityEvent = "app_opened"
        counting.revenue = .posthogEvent(event: "purchase", valueProperty: "value")
        let tile = InsightTile(id: 9, name: "DAU", kind: .trends, query: .object([:]), dashboard: DashboardRef(id: 1, name: "Launch"))
        let incoming = Project(
            name: "Isaac Codex", tint: .coral,
            posthog: PostHogLink(connectionId: account, projectId: 5, projectName: "Isaac Codex", timeZone: "UTC"),
            revenueCat: RevenueCatLink(connectionId: account, projectId: "rc", projectName: "Isaac Codex"),
            metrics: counting, cardCharts: [tile], dashboardChecked: true
        )
        let merged = store.merging(incoming)
        #expect(merged.id == store.id)
        #expect(merged.tint == .ocean)
        #expect(merged.iconVersion == 2)
        #expect(merged.connectors == [.posthog, .revenueCat, .appStore])
        #expect(merged.metrics.activityEvent == "app_opened")
        // Revenue already counted from PostHog events stays so; RevenueCat does not take over.
        #expect(merged.metrics.revenue == .posthogEvent(event: "purchase", valueProperty: "value"))
        #expect(merged.cardCharts == [tile])
        #expect(merged.dashboardChecked)
        // The store-only card grows the people numbers the new source brings.
        #expect(merged.card == CardLayout.standard(for: merged))
        #expect(merged.card != store.card)
    }

    @Test func demoDashboardsCountThePeopleChartsTheWayARealOneDoes() async throws {
        let provider = DemoProvider(world: nil, latency: .zero) { _ in }
        let lumen = DemoWorld.projects[0]
        let list = try await provider.dashboards(for: lumen)
        #expect(list.prefix(2).map(\.name) == ["Product health", "Growth"])
        #expect(list.first?.primary == true)
        let detail = try await provider.dashboard(list[0].ref, for: lumen)
        let counting = try #require(DashboardReading.counting(detail))
        #expect(counting.activityEvent == "app_opened")
        #expect(counting.conditions == ["properties['environment'] = 'production'"])
        #expect(counting.isDeliberate)
        // A tile of every kind, each drawing something, and each already computed once.
        #expect(Set(detail.tiles.map(\.kind)) == [.text, .trends, .funnel, .retention, .lifecycle, .stickiness, .paths, .table])
        let charts = detail.tiles.filter(\.canDraw)
        #expect(charts.count == detail.tiles.count - 3)
        for tile in charts {
            let cached = try #require(detail.cachedResult(for: tile), "\(tile.name)")
            #expect(cached.fetchedAt < Date(), "computed a while ago")
            let result = try await provider.run(tile, for: lumen)
            #expect(result.shape(for: tile) != .empty, "\(tile.name)")
        }
        #expect(detail.tiles.filter { !$0.canDraw }.allSatisfy { detail.cachedResult(for: $0) == nil })
        let daily = try await provider.run(detail.tiles[1], for: lumen)
        guard case .chart(let chart) = daily.shape(for: detail.tiles[1]) else {
            Issue.record("expected a chart")
            return
        }
        #expect(chart.style == .stackedBars)
        #expect(chart.labels.count == 7)
        #expect(!chart.series.isEmpty)
    }
}
