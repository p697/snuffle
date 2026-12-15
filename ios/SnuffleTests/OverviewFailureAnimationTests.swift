import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
@Observable
private final class CardHarnessState {
    var snapshot: ProjectSnapshot?
    var loading = false
    var change: SnapshotChange?
    var fading = false

    init(snapshot: ProjectSnapshot?) {
        self.snapshot = snapshot
    }
}

/// Verifies that a project card preserves view identity and runs digit-roll, yellow highlighter,
/// and delta-chip animations when one connector fails (e.g. Google Play) while PostHog updates,
/// as well as when that connector recovers and on tile-mode surface rows.
@MainActor
final class OverviewFailureAnimationTests: XCTestCase {
    private struct Host: View {
        let project: Project
        let state: CardHarnessState

        var body: some View {
            CardContent(
                project: project,
                editing: nil,
                isPreview: false,
                selected: false,
                collapsed: false,
                snapshot: state.snapshot,
                loading: state.loading,
                change: state.change,
                fading: state.fading,
                unchanged: state.change == SnapshotChange.none,
                locked: false,
                trafficMonth: nil,
                trafficMonthLoading: false,
                trafficMonthError: nil,
                canSeeMonth: true
            )
            .equatable()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    func testPartialFailurePreservesOverviewAnimationsAndRecoversCleanly() async throws {
        let project = try XCTUnwrap(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let dayStart = Calendar.current.startOfDay(for: Date())
        let baseline = makeSnapshot(
            project: project,
            dayStart: dayStart,
            fetchedAt: dayStart.addingTimeInterval(3600),
            totalUsers: 1_200,
            activeToday: 300,
            pageviews: 900,
            newUsers: 40,
            activeWeek: 1_000,
            webUV: 180,
            iosUV: 120,
            failures: []
        )
        let partialFailure = makeSnapshot(
            project: project,
            dayStart: dayStart,
            fetchedAt: dayStart.addingTimeInterval(4200),
            totalUsers: 1_212,
            activeToday: 308,
            pageviews: 935,
            newUsers: 45,
            activeWeek: 1_008,
            webUV: 185,
            iosUV: 123,
            failures: [SourceFailure(connector: .googlePlay, message: "503", kind: .serverError)]
        )
        let recovered = makeSnapshot(
            project: project,
            dayStart: dayStart,
            fetchedAt: dayStart.addingTimeInterval(4800),
            totalUsers: 1_220,
            activeToday: 314,
            pageviews: 960,
            newUsers: 49,
            activeWeek: 1_014,
            webUV: 189,
            iosUV: 125,
            failures: []
        )

        let failureChange = try XCTUnwrap(SnapshotChange.overview(for: project, from: baseline, to: partialFailure))
        XCTAssertEqual(failureChange[.totalUsers], 12)
        XCTAssertEqual(failureChange[.activeToday], 8)
        XCTAssertEqual(failureChange[.pageviews], 35)
        XCTAssertEqual(failureChange[.newUsers], 5)
        XCTAssertEqual(failureChange.trafficSurfaces["web"]?.uv, 5)
        XCTAssertEqual(failureChange.trafficSurfaces["ios"]?.uv, 3)

        let state = CardHarnessState(snapshot: baseline)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let previousListPreference = UserDefaults.standard.object(forKey: ProjectCard.listKey)
        UserDefaults.standard.set(false, forKey: ProjectCard.listKey)

        var rolls: [(String, String)] = []
        var sweeps: [Bool] = []
        var chipEvents: [(String?, Bool)] = []
        Odometer.onRoll = { old, new in rolls.append((old, new)) }
        Highlighter.onSweep = { on in sweeps.append(on) }
        DeltaChip.onVisibilityChange = { text, shown in chipEvents.append((text, shown)) }
        defer {
            Odometer.onRoll = nil
            Highlighter.onSweep = nil
            DeltaChip.onVisibilityChange = nil
            if let previousListPreference {
                UserDefaults.standard.set(previousListPreference, forKey: ProjectCard.listKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ProjectCard.listKey)
            }
            window.isHidden = true
        }

        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let root = Host(project: project, state: state)
            .environment(model)
            .environment(RootSheets())
            .environment(AskStore(model: model))
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        await settle(window)

        // Start refresh: lift card, then land PostHog updates alongside a Google Play failure.
        state.loading = true
        await settle(window)
        rolls.removeAll()
        sweeps.removeAll()
        chipEvents.removeAll()

        state.snapshot = partialFailure
        state.change = failureChange
        state.loading = false
        await settle(window)

        XCTAssertTrue(rolls.contains { $0 == ("1,200", "1,212") }, "Hero Odometer must roll when Google Play fails: \(rolls)")
        XCTAssertTrue(rolls.contains { $0 == ("300", "308") }, "Traffic UV Odometer must roll when Google Play fails: \(rolls)")
        XCTAssertTrue(rolls.contains { $0 == ("180", "185") }, "Surface tile Odometer must roll when Google Play fails: \(rolls)")
        XCTAssertTrue(sweeps.contains(true), "Highlighter must animate on when Google Play fails: \(sweeps)")
        XCTAssertTrue(chipEvents.contains { $0.0 == "+12" && $0.1 }, "Hero DeltaChip must animate in: \(chipEvents)")
        XCTAssertTrue(chipEvents.contains { $0.0 == "+8" && $0.1 }, "Traffic UV DeltaChip must animate in: \(chipEvents)")
        XCTAssertTrue(chipEvents.contains { $0.0 == "+5" && $0.1 }, "Surface tile DeltaChip must animate in: \(chipEvents)")

        // Fade marks out and verify exit animations fire without tearing down the card.
        sweeps.removeAll()
        chipEvents.removeAll()
        state.fading = true
        await settle(window)

        XCTAssertTrue(sweeps.contains(false), "Highlighter must animate out on fade: \(sweeps)")
        XCTAssertTrue(chipEvents.contains { !$0.1 }, "DeltaChip must animate out on fade: \(chipEvents)")

        // Recover Google Play on the next refresh: failures flip from non-empty back to empty.
        let recoveryChange = try XCTUnwrap(SnapshotChange.overview(for: project, from: partialFailure, to: recovered))
        state.change = nil
        state.fading = false
        state.loading = true
        await settle(window)
        rolls.removeAll()
        sweeps.removeAll()
        chipEvents.removeAll()

        state.snapshot = recovered
        state.change = recoveryChange
        state.loading = false
        await settle(window)

        XCTAssertTrue(rolls.contains { $0 == ("1,212", "1,220") }, "Hero Odometer must roll on recovery: \(rolls)")
        XCTAssertTrue(sweeps.contains(true), "Highlighter must animate on recovery: \(sweeps)")
        XCTAssertTrue(chipEvents.contains { $0.0 == "+8" && $0.1 }, "Hero DeltaChip must animate on recovery: \(chipEvents)")
    }

    /// Even with zero connector failures, a 7-digit total-users hero that reflows from side-by-side to stacked when
    /// `+N` (and "为什么？") lands must keep its `Odometer`, `Highlighter` and `DeltaChip` animations intact.
    func testHealthyRefreshPreservesHeroAnimationsAcrossWidthReflow() async throws {
        let project = try XCTUnwrap(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let dayStart = Calendar.current.startOfDay(for: Date())
        let baseline = makeSnapshot(
            project: project,
            dayStart: dayStart,
            fetchedAt: dayStart.addingTimeInterval(3600),
            totalUsers: 1_071_200,
            activeToday: 12_400,
            pageviews: 42_000,
            newUsers: 1_500,
            activeWeek: 80_000,
            webUV: 6_200,
            iosUV: 3_100,
            failures: []
        )
        let risen = makeSnapshot(
            project: project,
            dayStart: dayStart,
            fetchedAt: dayStart.addingTimeInterval(4200),
            totalUsers: 1_071_485,
            activeToday: 12_620,
            pageviews: 42_900,
            newUsers: 1_785,
            activeWeek: 80_220,
            webUV: 6_340,
            iosUV: 3_180,
            failures: []
        )

        let change = try XCTUnwrap(SnapshotChange.overview(for: project, from: baseline, to: risen))
        let state = CardHarnessState(snapshot: baseline)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let previousListPreference = UserDefaults.standard.object(forKey: ProjectCard.listKey)
        UserDefaults.standard.set(false, forKey: ProjectCard.listKey)

        var rolls: [(String, String)] = []
        var sweeps: [Bool] = []
        var chipEvents: [(String?, Bool)] = []
        Odometer.onRoll = { old, new in rolls.append((old, new)) }
        Highlighter.onSweep = { on in sweeps.append(on) }
        DeltaChip.onVisibilityChange = { text, shown in chipEvents.append((text, shown)) }
        defer {
            Odometer.onRoll = nil
            Highlighter.onSweep = nil
            DeltaChip.onVisibilityChange = nil
            if let previousListPreference {
                UserDefaults.standard.set(previousListPreference, forKey: ProjectCard.listKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ProjectCard.listKey)
            }
            window.isHidden = true
        }

        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let root = Host(project: project, state: state)
            .environment(model)
            .environment(RootSheets())
            .environment(AskStore(model: model))
        // Narrow card width (like iPhone Duo leading pane) where resting fits side-by-side but "+285" forces stacked.
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 852)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        await settle(window)

        state.loading = true
        await settle(window)
        rolls.removeAll()
        sweeps.removeAll()
        chipEvents.removeAll()

        state.snapshot = risen
        state.change = change
        state.loading = false
        await settle(window)

        XCTAssertTrue(rolls.contains { $0 == ("1,071,200", "1,071,485") }, "Hero Odometer must roll even when hero reflows: \(rolls)")
        XCTAssertTrue(sweeps.contains(true), "Highlighter must animate on during hero reflow: \(sweeps)")
        XCTAssertTrue(chipEvents.contains { $0.0 == "+285" && $0.1 }, "Hero DeltaChip must animate in during hero reflow: \(chipEvents)")
        XCTAssertTrue(rolls.contains { $0 == ("6,200", "6,340") }, "Tile Odometer must roll on healthy refresh: \(rolls)")
    }

    private func settle(_ window: UIWindow) async {
        window.layoutIfNeeded()
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(40))
            window.layoutIfNeeded()
        }
    }

    private func makeSnapshot(
        project: Project,
        dayStart: Date,
        fetchedAt: Date,
        totalUsers: Int,
        activeToday: Int,
        pageviews: Int,
        newUsers: Int,
        activeWeek: Int,
        webUV: Int,
        iosUV: Int,
        failures: [SourceFailure]
    ) -> ProjectSnapshot {
        let today = TrafficBundle(
            uv: TrafficSeries(total: activeToday, previousTotal: 260, points: [80, 120, activeToday - 200], previousPoints: [70, 100, 90]),
            pv: TrafficSeries(total: pageviews, previousTotal: 800, points: [250, 350, pageviews - 600], previousPoints: [200, 300, 300]),
            newUsers: TrafficSeries(total: newUsers, previousTotal: 32, points: [10, 15, newUsers - 25], previousPoints: [8, 12, 12])
        )
        let webToday = TrafficBundle(
            uv: TrafficSeries(total: webUV, previousTotal: 150, points: [60, 60, webUV - 120]),
            pv: TrafficSeries(total: webUV * 3, previousTotal: 450, points: [180, 180, webUV * 3 - 360]),
            newUsers: TrafficSeries(total: max(0, newUsers - 15), previousTotal: 20, points: [8, 8, max(0, newUsers - 31)])
        )
        let iosToday = TrafficBundle(
            uv: TrafficSeries(total: iosUV, previousTotal: 110, points: [40, 40, iosUV - 80]),
            pv: TrafficSeries(total: iosUV * 2, previousTotal: 220, points: [80, 80, iosUV * 2 - 160]),
            newUsers: TrafficSeries(total: min(15, newUsers), previousTotal: 12, points: [5, 5, max(0, min(15, newUsers) - 10)])
        )
        let traffic = TrafficSnapshot(
            hourStart: fetchedAt,
            hoursToday: 3,
            today: today,
            last24Hours: today,
            week: today,
            surfacesToday: ["web": webToday, "ios": iosToday],
            surfaces24Hours: ["web": webToday, "ios": iosToday],
            surfacesWeek: ["web": webToday, "ios": iosToday]
        )
        let surfaces = [
            SurfaceNumbers(id: "web", daily: Array(repeating: 150, count: 13) + [webUV], week: 700),
            SurfaceNumbers(id: "ios", daily: Array(repeating: 100, count: 13) + [iosUV], week: 450),
        ]
        return ProjectSnapshot(
            projectId: project.id,
            fetchedAt: fetchedAt,
            dayStart: dayStart,
            values: [
                .totalUsers: Double(totalUsers),
                .activeToday: Double(activeToday),
                .pageviews: Double(pageviews),
                .newUsers: Double(newUsers),
                .activeWeek: Double(activeWeek),
                .revenue: 120,
            ],
            previous: [
                .totalUsers: Double(totalUsers - newUsers),
                .activeToday: 260,
                .pageviews: 800,
                .newUsers: 32,
                .activeWeek: 920,
            ],
            dailyActive: Array(repeating: 250, count: 13) + [activeToday],
            traffic: traffic,
            surfaces: surfaces,
            failures: failures,
            readAt: failures.isEmpty
                ? [.posthog: fetchedAt, .googlePlay: fetchedAt]
                : [.posthog: fetchedAt, .googlePlay: dayStart],
            countedAs: project.metrics.inEffect
        )
    }
}
