import Foundation
import Testing
@testable import SnuffleKit

@Suite("Clock and deltas")
struct ModelTests {
    @Test func todayFollowsTheProjectTimeZone() {
        // 2026-11-20 17:32 in Shanghai is 09:32 UTC.
        let now = ISO8601.parse("2026-11-20T09:32:00Z")!
        let clock = ProjectClock(now: now, timeZoneIdentifier: "Asia/Shanghai")
        #expect(clock.todayStart == ISO8601.parse("2026-11-19T16:00:00Z"))
        #expect(clock.yesterdayStart == ISO8601.parse("2026-11-18T16:00:00Z"))
        #expect(clock.sameTimeYesterday == ISO8601.parse("2026-11-19T09:32:00Z"))
        #expect(clock.hoursSoFar == 18)
        #expect(clock.dayKey(now) == "2026-11-20")
    }

    @Test func sameTimeYesterdayKeepsWallClockAcrossDaylightSaving() {
        // New York falls back on 2026-11-01; 10:00 local on Nov 2 is 15:00 UTC, and 10:00 local on Nov 1 is also 15:00 UTC.
        let now = ISO8601.parse("2026-11-02T15:00:00Z")!
        let clock = ProjectClock(now: now, timeZoneIdentifier: "America/New_York")
        #expect(clock.sameTimeYesterday == ISO8601.parse("2026-11-01T15:00:00Z"))
        #expect(clock.dayStarts(days: 3).map(clock.dayKey) == ["2026-10-31", "2026-11-01", "2026-11-02"])
    }

    @Test func unknownTimeZoneFallsBackToThePhone() {
        let clock = ProjectClock(now: Date(), timeZoneIdentifier: "Not/AZone")
        #expect(clock.timeZone == .current)
    }

    @Test func changeMarksBothDirectionsOnTheSameDay() {
        let id = UUID()
        let day = Date(timeIntervalSince1970: 1_000_000)
        let shown: [Metric] = [.newUsers, .revenue, .orders, .reviewsToAnswer, .online, .activeToday]
        let old = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.newUsers: 10, .revenue: 20, .orders: 1, .online: 3, .activeToday: 50])
        var new = old
        new[.newUsers] = 13
        new[.revenue] = 60
        new[.orders] = 2
        new[.online] = 9
        new[.activeToday] = 70
        let change = SnapshotChange(from: old, to: new, metrics: shown)
        #expect(change.deltas == [.newUsers: 3, .revenue: 40, .orders: 1, .activeToday: 20], "people online come and go: never marked")
        #expect(change.isUp && change.hasSale)
        #expect(SnapshotChange(from: old, to: new, metrics: [.activeToday]).deltas == [.activeToday: 20], "only what is shown")

        var withPrevious = old
        withPrevious[.reviewsToAnswer] = 1
        var newReview = withPrevious
        newReview[.reviewsToAnswer] = 2
        let reviewChange = SnapshotChange(from: withPrevious, to: newReview, metrics: shown)
        #expect(reviewChange[.reviewsToAnswer] == 1 && reviewChange.isNews && !reviewChange.isUp)

        var shrunk = old
        shrunk[.newUsers] = 8
        let fall = SnapshotChange(from: old, to: shrunk, metrics: shown)
        #expect(fall[.newUsers] == -2)
        #expect(fall.increases == .none && !fall.isUp)
        #expect(Format.delta(users: -2) == Format.number(-2))
        #expect(Format.delta(money: -2.50) == Format.money(-2.50))

        var tomorrow = new
        tomorrow.dayStart = day.addingTimeInterval(86_400)
        #expect(SnapshotChange(from: old, to: tomorrow, metrics: shown) == .none)
        #expect(SnapshotChange(from: nil, to: new, metrics: shown) == .none)

        var online = old
        online[.online] = 7
        #expect(SnapshotChange.nothing(from: old, to: online, metrics: shown), "people online come and go")
        #expect(!SnapshotChange.nothing(from: old, to: shrunk, metrics: shown), "a fall is a change too")
        #expect(!SnapshotChange.nothing(from: old, to: withPrevious, metrics: shown), "a number that appears")
        #expect(!SnapshotChange.nothing(from: nil, to: old, metrics: shown), "the first read")
        var sameTomorrow = old
        sameTomorrow.dayStart = tomorrow.dayStart
        #expect(!SnapshotChange.nothing(from: old, to: sameTomorrow, metrics: shown), "a new day")
        var failed = old
        failed.failures = [SourceFailure(connector: .revenueCat, message: "x")]
        #expect(!SnapshotChange.nothing(from: old, to: failed, metrics: shown), "a source that did not answer")

        var total = SnapshotChange.none
        total.add(change)
        total.add(SnapshotChange(deltas: [.newUsers: 2]))
        #expect(total[.newUsers] == 5)
    }

    @Test func eachSurfaceRowMarksItsOwnRise() {
        let day = Date(timeIntervalSince1970: 1_000_000)
        var old = ProjectSnapshot(projectId: UUID(), fetchedAt: day, dayStart: day, values: [.activeToday: 100])
        old.surfaces = [
            SurfaceNumbers(id: "web", daily: [40, 60], week: 90),
            SurfaceNumbers(id: "app", daily: [30, 40], week: 70),
            SurfaceNumbers(id: "app", system: "iOS", daily: [10, 15], week: 30),
        ]
        var new = old
        new.surfaces[0].daily = [40, 56]
        new.surfaces[1].daily = [30, 43]
        new.surfaces[2].daily = [10, 18]
        let change = SnapshotChange(from: old, to: new, metrics: [.activeToday], perSurface: .activeToday)
        #expect(change.surfaces == ["app": 3, "web": -4], "a system's people are part of their surface's row")
        #expect(change.isNews && change.deltas.isEmpty)
        #expect(SnapshotChange(from: old, to: new, metrics: [.activeToday]).surfaces.isEmpty, "no rows on the card")
        #expect(SnapshotChange(from: old, to: new, metrics: [.activeToday], perSurface: .activeWeek) == .none)
        #expect(!SnapshotChange.nothing(from: old, to: new, metrics: [.activeToday], perSurface: .activeToday))
        #expect(SnapshotChange.nothing(from: old, to: new, metrics: [.activeToday], perSurface: .activeWeek))
        var recounted = new
        recounted.countedAs = MetricSettings.standard
        recounted.values[.activeToday] = 150
        #expect(SnapshotChange(from: old, to: recounted, metrics: [.activeToday], perSurface: .activeToday) == .none, "counted another way")
    }

    @Test func surfacesSavedBeforeRolesTakeOne() throws {
        func saved(_ surfaces: [(id: String, rule: SurfaceRule, counted: Bool)]) throws -> Project {
            var project = Project(name: "Codex", tint: .ink)
            project.metrics.surfaces = surfaces.map { ProjectSurface(id: $0.id, rule: $0.rule) }
            // As builds before roles saved it: `counted` in place of `role`.
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as! [String: Any]
            var metrics = json["metrics"] as! [String: Any]
            metrics["surfaces"] = (metrics["surfaces"] as! [[String: Any]]).enumerated().map { index, surface in
                var surface = surface
                surface["role"] = nil
                surface["counted"] = surfaces[index].counted
                return surface
            }
            json["metrics"] = metrics
            return try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let visitors = SurfaceRule.web(hosts: [], visitors: true)
        let android = SurfaceRule.app(library: nil, systems: ["Android"])
        // Visitors counted beside an app are watched alone; what was left out is hidden.
        let app = try saved([("android", android, true), ("visitors", visitors, true), ("other", .other, false)])
        #expect(app.metrics.surfaces?.map(\.role) == [.user, .alone, .hidden])
        // Where people sign in on the website visitors started left out: counted ones were chosen and stay users.
        let signedIn = SurfaceRule.web(hosts: [], visitors: false)
        #expect(try saved([("web", signedIn, true), ("android", android, true), ("visitors", visitors, true)]).metrics.surfaces?.map(\.role) == [.user, .user, .user])
        // A website alone keeps its readers as users; visitors left out are watched alone.
        #expect(try saved([("visitors", visitors, true)]).metrics.surfaces?.map(\.role) == [.user])
        #expect(try saved([("android", android, true), ("visitors", visitors, false)]).metrics.surfaces?.map(\.role) == [.user, .alone])
        // Saved with roles, nothing moves.
        var counting = try saved([("android", android, true), ("visitors", visitors, true)])
        counting.metrics.surfaces?[1].role = .user
        let again = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(counting))
        #expect(again.metrics.surfaces?.map(\.role) == [.user, .user])
    }

    @Test func onlyAChangeToTheNumbersStopsFollowingADashboard() {
        var settings = MetricSettings.standard
        settings.surfaces = [ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"])), ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), role: .alone)]
        settings.dashboard = DashboardRef(id: 7, name: "Launch")
        let moved = settings.edited { $0.surfaces?.reverse() }
        #expect(moved.dashboard != nil, "the order of surfaces that never share events counts for nothing")
        let named = settings.edited { $0.surfaces?[0].name = "App" }
        #expect(named.dashboard != nil)
        let counted = settings.edited { $0.surfaces?[1].role = .user }
        #expect(counted.dashboard == nil)
        let hidden = settings.edited { $0.surfaces?[1].role = .hidden }
        #expect(hidden.dashboard != nil, "watched alone or hidden, the visitors are not counted either way")
    }

    @Test func aSurfacesNumberKeepsItsSurfaceInItsId() {
        let week = Metric.surface("host:example.com", .week)
        #expect(Metric(id: week.id) == week && week.id == "surface:week:host:example.com")
        #expect(week.base == .activeWeek && week.isHourly == false && Metric.surface("ios", .month).isHourly)
        #expect(!week.isShared && week.followsCounting)
        var project = Project(name: "Codex", tint: .ink)
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Codex", timeZone: "UTC")
        project.metrics.surfaces = [ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"])), ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), role: .alone)]
        #expect(project.scopes(.totalUsers).map(\.id) == ["ios"], "the total is tallied on the users' surfaces")
        #expect(project.scopes(.activeWeek).map(\.id) == ["ios", "visitors"])
        #expect(Metric.surface("visitors", .week).isAvailable(in: project) && !Metric.surface("visitors", .total).isAvailable(in: project))
    }

    @Test func aNumbersNameStaysWithTheCard() throws {
        var card = CardLayout(big: [.totalUsers], rows: [[.activeToday]])
        card = card.naming(.totalUsers, " 累计玩家 ", standard: Metric.totalUsers.title).naming(.activeToday, Metric.activeToday.title, standard: Metric.activeToday.title)
        #expect(card.names == ["total_users": "累计玩家"], "its own title is no name")
        card = card.removing(.small(row: 0, index: 0)).naming(.activeToday, "今天", standard: Metric.activeToday.title)
        let decoded = try JSONDecoder().decode(CardLayout.self, from: JSONEncoder().encode(card))
        #expect(decoded.names == ["total_users": "累计玩家"], "a number taken off the card leaves its name behind")
    }

    @Test func onlySurfacesSomebodyUsedGetARow() {
        // A dashboard that counts an app event leaves the website and the catch-alls with nobody.
        var project = Project(name: "Acme", tint: .ink, card: CardLayout(big: [.activeToday]))
        project.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Acme", timeZone: "UTC")
        project.metrics.surfaces = ["visitors", "sites", "android", "ios", "app", "other"].map { ProjectSurface(id: $0, rule: .other) }
        #expect(project.surfaceRows.count == 6, "every counted surface is read")
        let day = Date(timeIntervalSince1970: 1_000_000)
        var snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: day, dayStart: day)
        snapshot.surfaces = [
            SurfaceNumbers(id: "android", daily: [100, 114], week: 700),
            SurfaceNumbers(id: "ios", daily: [50, 58], week: 300),
            SurfaceNumbers(id: "ios", system: "iOS", daily: [50, 58], week: 300),
            SurfaceNumbers(id: "app", daily: [0, 0], week: 0)
        ]
        #expect(project.surfaceRows(in: snapshot).map(\.id) == ["android", "ios"], "two used surfaces get a row each")
        #expect(project.surfaceRows(in: nil).isEmpty)
        snapshot.surfaces.removeFirst()
        #expect(project.surfaceRows(in: snapshot).isEmpty, "one used surface is the total itself")
        snapshot.surfaces.insert(SurfaceNumbers(id: "android", daily: [100, 114], week: 700), at: 0)
        snapshot.surfaces.append(SurfaceNumbers(id: "sites", daily: [], week: 0, board: [0, 3]))
        #expect(project.surfaceRows(in: snapshot).map(\.id) == ["sites", "android", "ios"], "a row its chart counts people on")
        project.card.split = false
        #expect(project.surfaceRows(in: snapshot).isEmpty)
    }

    @Test func failedSourceKeepsLastKnownValuesForTheSameDay() {
        let id = UUID()
        let day = Date(timeIntervalSince1970: 1_000_000)
        let previous = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.newUsers: 10, .revenue: 3.28, .reviewsToAnswer: 6], revenueSource: .revenueCat)
        let partial = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.newUsers: 12], failures: [SourceFailure(connector: .revenueCat, message: "x")])
        let merged = partial.fillingGaps(from: previous)
        #expect(merged.newUsers == 12)
        #expect(merged.revenue == 3.28)
        #expect(merged.reviewsToAnswer == 6)

        var nextDay = partial
        nextDay.dayStart = day.addingTimeInterval(86_400)
        #expect(nextDay.fillingGaps(from: previous).revenue == nil)
    }

    @Test func eachSourceKeepsTheTimeItWasLastRead() throws {
        let ferry = try #require(DemoWorld.projects.first { $0.id == DemoWorld.ferryId })
        let day = Date(timeIntervalSince1970: 1_000_000)
        let later = day.addingTimeInterval(600)
        let down = SourceFailure(connector: .revenueCat, message: "x", kind: .network)
        var cache = RefreshCache()
        cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: ferry.id, fetchedAt: day, dayStart: day, values: [.newUsers: 4, .revenue: 3.28])), for: ferry)
        #expect(cache.snapshots[ferry.id]?.readAt == Dictionary(uniqueKeysWithValues: ferry.connectors.map { ($0, day) }))

        // RevenueCat fails: its revenue stays at the time it was read, and only numbers read from it are held back.
        let failed = cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: ferry.id, fetchedAt: later, dayStart: day, values: [.newUsers: 5], failures: [down])), for: ferry)
        #expect(failed.revenue == 3.28)
        #expect(failed.readAt[.revenueCat] == day)
        #expect(failed.readAt[.posthog] == later)
        #expect(failed.failure(of: .revenue, in: ferry) == down)
        #expect(failed.failure(of: .newUsers, in: ferry) == nil)

        // Failing again keeps the first time.
        let again = cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: ferry.id, fetchedAt: later.addingTimeInterval(600), dayStart: day, failures: [down])), for: ferry)
        #expect(again.readAt[.revenueCat] == day)

        // A cache from before these were kept gives the last refresh in which the source did not fail.
        var old = ProjectSnapshot(projectId: ferry.id, fetchedAt: day, dayStart: day)
        let next = ProjectSnapshot(projectId: ferry.id, fetchedAt: later, dayStart: day, failures: [down])
        #expect(RefreshCache.readAt(next, before: old, connectors: [.revenueCat])[.revenueCat] == day)
        old.failures = [down]
        #expect(RefreshCache.readAt(next, before: old, connectors: [.revenueCat])[.revenueCat] == nil)

        let decoded = try JSONDecoder().decode(ProjectSnapshot.self, from: JSONEncoder().encode(failed))
        #expect(decoded.readAt == failed.readAt)
    }

    @Test func numbersKnowTheSourcesTheyAreReadFrom() throws {
        let ferry = try #require(DemoWorld.projects.first { $0.id == DemoWorld.ferryId })
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        #expect(Metric.revenue.connectors(in: ferry) == [.revenueCat])
        #expect(Metric.revenue.connectors(in: lumen) == [.posthog])
        #expect(Metric.orders.connectors(in: lumen) == [.posthog])
        #expect(Metric.ordersMonth.connectors(in: ferry) == [.revenueCat], "RevenueCat counts transactions")
        #expect(Metric.crashRate.connectors(in: ferry) == [.googlePlay])
        #expect(Metric.reviewsToAnswer.connectors(in: ferry) == [.appStore])
        #expect(Metric.reviewsToAnswer.connectors(in: lumen) == [.appStore, .googlePlay])
    }

    @Test func hourlyMetricsAreReadOnceAnHourAndKeptBetween() {
        let id = UUID()
        let day = Date(timeIntervalSince1970: 1_000_000)
        let read = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.activeMonth: 900, .newUsers: 4], hourlyReadAt: day)
        #expect(!read.needsHourlyRead([.activeMonth, .newUsers], at: day.addingTimeInterval(600)))
        #expect(read.needsHourlyRead([.activeMonth], at: day.addingTimeInterval(3600)), "an hour later")
        #expect(read.needsHourlyRead([.revenueLast28Days], at: day.addingTimeInterval(600)), "newly shown, never read")
        #expect(!read.needsHourlyRead([.activeWeek, .totalUsers], at: day.addingTimeInterval(600)), "the week and the total are read on every refresh")
        #expect(!read.needsHourlyRead([.newUsers], at: day.addingTimeInterval(7200)), "nothing hourly is shown")

        // A refresh that skipped the hourly read keeps the last values, even across midnight.
        let next = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day.addingTimeInterval(86_400), values: [.newUsers: 1])
        let merged = next.fillingGaps(from: read)
        #expect(merged[.activeMonth] == 900)
        #expect(merged.newUsers == 1)
        #expect(merged.hourlyReadAt == day)
    }

    @Test func numbersFollowTheCountingTheyWereReadUnder() throws {
        let id = UUID()
        let day = Date(timeIntervalSince1970: 1_000_000)
        let settings = MetricSettings(newUsers: .firstSeen, revenue: .revenueCat, surfaces: LiveProviderTests.surfaces).inEffect
        var everyone = settings
        everyone.countEverySurface()
        let read = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.activeMonth: 1233, .mrr: 86, .newUsers: 4], hourlyReadAt: day, countedAs: everyone)
        // Shown for the settings it was read under; under others only what does not follow counting.
        #expect(read.values(countedAs: everyone) == read.values)
        #expect(read.values(countedAs: settings) == [.mrr: 86])
        // A refresh under the new scope keeps the hourly MRR, not the old monthly actives or their read time.
        let next = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.newUsers: 3], countedAs: settings)
        let merged = next.fillingGaps(from: read)
        #expect(merged.values == [.newUsers: 3, .mrr: 86])
        #expect(merged.hourlyReadAt == nil)
        #expect(try JSONDecoder().decode(ProjectSnapshot.self, from: JSONEncoder().encode(read)) == read)
        // Naming a surface, picking its icon or splitting it by system reads nothing again; leaving it out does.
        var named = settings
        named.surfaces?[0].name = "Lumen iOS"
        named.surfaces?[0].icon = .tablet
        named.surfaces?[1].splitBySystem = true
        #expect(named.inEffect == settings)
        named.surfaces = named.surfaces?.map { surface in
            var surface = surface
            if surface.id == "ios" { surface.role = .hidden }
            return surface
        }
        #expect(named.inEffect != settings)
    }

    @Test func savedValuesRoundTripByMetricId() throws {
        let day = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = ProjectSnapshot(projectId: UUID(), fetchedAt: day, dayStart: day, values: [.newUsers: 4, .event("paid wall", people: true): 2, .mrr: 87.5])
        let data = try JSONEncoder().encode(snapshot)
        #expect(String(decoding: data, as: UTF8.self).contains(#""event_people:paid wall":2"#))
        #expect(try JSONDecoder().decode(ProjectSnapshot.self, from: data) == snapshot)
        // A cache written before metrics had ids reads as empty, not as a failure; a tally from before platforms is dropped.
        let legacy = #"{"projectId":"\#(snapshot.projectId)","fetchedAt":0,"dayStart":0,"newUsers":4,"hourlyNewUsers":[],"failures":[],"userTally":{"people":9,"before":0}}"#
        let decoded = try JSONDecoder().decode(ProjectSnapshot.self, from: Data(legacy.utf8))
        #expect(decoded.values.isEmpty && decoded.userTally == nil && decoded.previous.isEmpty)
    }

    @Test func cardsFromBeforeTheRedesignStartWithTheStandardCard() throws {
        let account = UUID()
        var base = Project(name: "Old", tint: .ink, posthog: PostHogLink(connectionId: account, projectId: 1, projectName: "x", timeZone: "UTC"), appStore: AppStoreLink(connectionId: account, appId: "1", appName: "x", bundleId: "b"))
        base.card = CardLayout(big: [.mrr], rows: [[.online]], trend: false, split: true)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        // A card this version saved keeps everything, the switches included.
        #expect(try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: json)) == base)
        // One saved before (no version) and one from before cards were customizable start over.
        json["card"] = ["big": ["new_users"], "small": ["revenue", "event_count:Application Installed"]]
        #expect(try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: json)).card == CardLayout.standard(for: base))
        json["card"] = nil
        #expect(try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: json)).card == CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]]))
    }

    @Test func cardsKeepTheirRowWhenRowsArrive() throws {
        // A card saved with one row under `small` reads as its first row; rows are saved as rows.
        let saved = #"{"big":["total_users"],"small":["active_today","mrr"],"trend":true,"split":false,"v":2}"#
        let layout = try JSONDecoder().decode(CardLayout.self, from: Data(saved.utf8))
        #expect(layout == CardLayout(big: [.totalUsers], rows: [[.activeToday, .mrr]], split: false))
        let two = CardLayout(big: [.totalUsers], rows: [[.activeToday], [.mrr, .revenue]])
        #expect(try JSONDecoder().decode(CardLayout.self, from: JSONEncoder().encode(two)) == two)
        // Repeats, empty rows, a fourth number in a row and a third row are dropped.
        let crowded = CardLayout(big: [.mrr], rows: [[], [.mrr, .online, .revenue, .orders, .pageviews], [.online, .newUsers], [.activeMonth]])
        #expect(crowded.rows == [[.online, .revenue, .orders], [.newUsers]])
    }

    @Test func numbersTradePlacesAndMoveToOpenings() throws {
        let layout = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]])
        #expect(layout.openings == [.add(row: 1)], "a full row has no room; a second row can start")
        // A small number dropped on the big one trades places with it.
        #expect(layout.moving(from: .small(row: 0, index: 2), to: .big(0)) == CardLayout(big: [.newWeek], rows: [[.activeToday, .activeWeek, .totalUsers]]))
        // Dropped on the new row, it leaves its row and starts the next.
        let moved = try #require(layout.moving(from: .small(row: 0, index: 0), to: .add(row: 1)))
        #expect(moved.rows == [[.activeWeek, .newWeek], [.activeToday]])
        #expect(moved.openings == [.add(row: 0), .add(row: 1)])
        // The last number of a row leaving it closes the row.
        #expect(moved.moving(from: .small(row: 1, index: 0), to: .add(row: 0))?.rows == [[.activeWeek, .newWeek, .activeToday]])
        // The only big number cannot leave; one of two can.
        #expect(moved.moving(from: .big(0), to: .add(row: 1)) == nil)
        let twoBig = CardLayout(big: [.totalUsers, .mrr], rows: [[.activeToday]])
        #expect(twoBig.moving(from: .big(1), to: .add(row: 0)) == CardLayout(big: [.totalUsers], rows: [[.activeToday, .mrr]]))
        #expect(twoBig.moving(from: .big(1), to: .add(row: 2)) == nil, "only the next row can start")
        #expect(twoBig.removing(.big(1)) == CardLayout(big: [.totalUsers], rows: [[.activeToday]]))
        #expect(twoBig.removing(.big(0)).removing(.big(0)).big == [.mrr], "the last big number stays")
        // From the library: a number on the card swaps or moves; a new one replaces or is added.
        #expect(layout.placing(.totalUsers, at: .small(row: 0, index: 1)) == CardLayout(big: [.activeWeek], rows: [[.activeToday, .totalUsers, .newWeek]]))
        #expect(layout.placing(.mrr, at: .add(row: 1)).rows == [[.activeToday, .activeWeek, .newWeek], [.mrr]])
        #expect(layout.placing(.mrr, at: .small(row: 0, index: 0)).rows == [[.mrr, .activeWeek, .newWeek]])
        #expect(layout.placing(.mrr, at: .add(row: 0)) == layout, "a full row takes no more")
        #expect(moved.slots == [.big(0), .small(row: 0, index: 0), .small(row: 0, index: 1), .small(row: 1, index: 0)])
    }

    @Test func cardsLeaveOutNumbersTheProjectCannotRead() {
        let account = UUID()
        let storeOnly = Project(name: "Store", tint: .ink, appStore: AppStoreLink(connectionId: account, appId: "1", appName: "x", bundleId: "b"))
        #expect(storeOnly.card == CardLayout(big: [.reviewsToAnswer]))
        let layout = CardLayout(big: [.activeToday, .mrr], rows: [[.revenue, .reviewsToAnswer, .reviewsToAnswer]])
        #expect(layout.visible(in: storeOnly) == CardLayout(big: [.reviewsToAnswer], trend: false, split: false), "a small number takes the empty big slot; bars and split need PostHog")
        #expect(Set(Metric.fixed.map(\.id)).count == Metric.fixed.count)
        #expect(Metric.fixed.allSatisfy { Metric(id: $0.id) == $0 })
        #expect(Metric(id: "event_count:a:b") == .event("a:b", people: false))
        #expect(Metric(id: "nope") == nil)
    }

    @Test func settingsKeepEarlierChoicesWhenNewOnesAreAdded() throws {
        let saved = #"{"demoMode":true,"theme":"dark","accent":"mint","haptics":false,"sound":true,"refreshOnOpen":false,"replyTone":"brief","replySignature":"— Liu"}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(saved.utf8))
        #expect(settings.theme == .dark && settings.accent == .mint && !settings.haptics && settings.demoMode)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func refreshOnOpenStartsOffEvenWhereTheOldDefaultWasSaved() throws {
        let old = #"{"refreshOnOpen":true}"#
        #expect(try !JSONDecoder().decode(AppSettings.self, from: Data(old.utf8)).refreshOnOpen)
        let chosen = AppSettings(refreshOnOpen: true)
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(chosen)).refreshOnOpen)
    }

    @Test func rateWithNothingToShowWaitsForTheHourLikeTheRest() throws {
        let id = UUID()
        let day = Date(timeIntervalSince1970: 1_000_000)
        // Google had no crash rate for a small app: read, but nothing to show.
        let read = ProjectSnapshot(projectId: id, fetchedAt: day, dayStart: day, values: [.mrr: 87], hourlyReadAt: day, hourlyRead: [.mrr, .crashRate])
        #expect(!read.needsHourlyRead([.mrr, .crashRate], at: day.addingTimeInterval(600)))
        #expect(read.needsHourlyRead([.anrRate], at: day.addingTimeInterval(600)), "never read")
        #expect(read.fillingGaps(from: nil).hourlyRead == [.mrr, .crashRate])

        let decoded = try JSONDecoder().decode(ProjectSnapshot.self, from: JSONEncoder().encode(read))
        #expect(decoded.hourlyRead == [.mrr, .crashRate])
        // Caches from before it was recorded count the hourly numbers they hold as read.
        let old = #"{"projectId":"\#(id)","fetchedAt":0,"dayStart":0,"values":{"active_month":900,"new_users":4},"hourlyReadAt":0}"#
        #expect(try JSONDecoder().decode(ProjectSnapshot.self, from: Data(old.utf8)).hourlyRead == [.activeMonth])
    }

    @Test func playReviewsAreKeptAfterGoogleStopsReturningThem() {
        let account = UUID()
        var project = Project(name: "Atlas", tint: .ink, appStore: AppStoreLink(connectionId: account, appId: "1", appName: "Atlas", bundleId: "com.example.atlas"), googlePlay: GooglePlayLink(connectionId: account, packageName: "com.example.atlas"))
        let day = Date(timeIntervalSince1970: 1_000_000)
        func review(_ id: String, _ platform: ConnectorID, hoursAgo: Double, replied: Bool = false) -> Review {
            Review(storeId: id, platform: platform, projectId: project.id, rating: 3, body: id, createdAt: day.addingTimeInterval(-hoursAgo * 3600),
                   reply: replied ? ReviewReply(text: "Thanks", date: day, pending: false) : nil)
        }
        func result(_ reviews: [ConnectorID: [Review]]) -> RefreshResult {
            RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: day, dayStart: day), reviews: reviews)
        }
        var cache = RefreshCache()
        cache.land(result([.appStore: [review("a1", .appStore, hoursAgo: 1)], .googlePlay: [review("g1", .googlePlay, hoursAgo: 200), review("g2", .googlePlay, hoursAgo: 2)]]), for: project)

        // A week on, Google returns only the new one and g2 replied; g1 stays, App Store is replaced.
        let snapshot = cache.land(result([.appStore: [review("a2", .appStore, hoursAgo: 1)], .googlePlay: [review("g2", .googlePlay, hoursAgo: 2, replied: true), review("g3", .googlePlay, hoursAgo: 1)]]), for: project)
        #expect(Set(cache.reviews[project.id]!.map(\.storeId)) == ["a2", "g1", "g2", "g3"])
        #expect(cache.reviews[project.id]!.filter { $0.storeId == "g2" }.count == 1)
        #expect(snapshot.reviewsToAnswer == 3, "a2, g1 and g3")
        #expect(cache.snapshots[project.id]?.reviewsToAnswer == 3)

        // A store that fails keeps its reviews; the count covers what is kept.
        let failed = cache.land(result([.appStore: []]), for: project)
        #expect(Set(cache.reviews[project.id]!.map(\.storeId)) == ["g1", "g2", "g3"])
        #expect(failed.reviewsToAnswer == 2)

        // Disconnected, its reviews go.
        project.googlePlay = nil
        cache.land(result([.appStore: []]), for: project)
        #expect(cache.reviews[project.id] == nil)
    }

    @Test func olderUnansweredPlayReviewsAreLookedUpOnceADay() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func review(_ id: String, _ platform: ConnectorID = .googlePlay, daysAgo: Double, replied: Bool = false, checkedHoursAgo: Double? = nil) -> Review {
            Review(storeId: id, platform: platform, projectId: UUID(), rating: 1, body: "", createdAt: now.addingTimeInterval(-daysAgo * 86_400),
                   reply: replied ? ReviewReply(text: "Thanks", date: now, pending: false) : nil,
                   checkedAt: checkedHoursAgo.map { now.addingTimeInterval(-$0 * 3600) })
        }
        let kept = [
            review("recent", daysAgo: 2),                       // still in the week Google lists
            review("answered", daysAgo: 20, replied: true),
            review("store", .appStore, daysAgo: 20),
            review("checkedToday", daysAgo: 20, checkedHoursAgo: 3),
            review("checkedYesterday", daysAgo: 30, checkedHoursAgo: 30),
            review("never1", daysAgo: 9),
            review("never2", daysAgo: 40)
        ]
        let picked = Review.toLookUp(kept, now: now).map(\.storeId)
        #expect(Set(picked.prefix(2)) == ["never1", "never2"], "never looked up comes first")
        #expect(picked.last == "checkedYesterday")
        #expect(Review.toLookUp(kept, now: now, limit: 1).count == 1)
    }

    @Test func playHistoryKeepsTheNewestUpToTheLimit() {
        let project = Project(name: "Busy", tint: .ink, googlePlay: GooglePlayLink(connectionId: UUID(), packageName: "com.example.busy"))
        let day = Date(timeIntervalSince1970: 1_000_000)
        func page(_ range: Range<Int>) -> [Review] {
            range.map { Review(storeId: "g\($0)", platform: .googlePlay, projectId: project.id, rating: 5, body: "", createdAt: day.addingTimeInterval(Double($0))) }
        }
        var cache = RefreshCache()
        cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: day, dayStart: day), reviews: [.googlePlay: page(0..<400)]), for: project)
        cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: day, dayStart: day), reviews: [.googlePlay: page(400..<700)]), for: project)
        let kept = cache.reviews[project.id]!
        #expect(kept.count == GooglePlayClient.reviewLimit)
        #expect(kept.map(\.storeId).contains("g699") && !kept.map(\.storeId).contains("g199"))
    }

    @Test func storeDotOnlyTellsAboutReviewsNotSeenYet() throws {
        let project = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(connectionId: UUID(), packageName: "com.example.atlas"))
        let day = Date(timeIntervalSince1970: 1_000_000)
        func review(_ id: String, replied: Bool = false) -> Review {
            Review(storeId: id, platform: .googlePlay, projectId: project.id, rating: 3, body: id, createdAt: day,
                   reply: replied ? ReviewReply(text: "Thanks", date: day, pending: false) : nil)
        }
        var cache = RefreshCache()
        func land(_ reviews: [Review]) {
            cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: day, dayStart: day), reviews: [.googlePlay: reviews]), for: project)
        }
        #expect(!cache.hasUnseenReviews(at: day))
        land([review("g1"), review("g2", replied: true)])
        #expect(cache.hasUnseenReviews(at: day))

        // Seen and left unanswered, it no longer lights the dot.
        let took = cache.markReviewsSeen()
        #expect(took)
        #expect(!cache.hasUnseenReviews(at: day))
        let tookAgain = cache.markReviewsSeen()
        #expect(!tookAgain, "nothing new to take")

        // A new answered review does not light it; a new unanswered one does.
        land([review("g3", replied: true)])
        #expect(!cache.hasUnseenReviews(at: day))
        land([review("g4")])
        #expect(cache.hasUnseenReviews(at: day))

        // Kept across saves; caches from before have nothing seen.
        cache.markReviewsSeen()
        let decoded = try JSONDecoder().decode(RefreshCache.self, from: JSONEncoder().encode(cache))
        #expect(decoded.seenReviews == Set(cache.reviews[project.id]!.map(\.id)))
        #expect(!decoded.hasUnseenReviews(at: day))
        let old = #"{"snapshots":[],"reviews":[],"refreshCountToday":0}"#
        #expect(try JSONDecoder().decode(RefreshCache.self, from: Data(old.utf8)).seenReviews.isEmpty)
    }

    @Test func refreshCountStartsOverEachDay() {
        var cache = RefreshCache()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let morning = ISO8601.parse("2026-11-20T08:00:00Z")!
        cache.recordRefresh(at: morning, calendar: calendar)
        cache.recordRefresh(at: morning.addingTimeInterval(600), calendar: calendar)
        #expect(cache.refreshCountToday == 2)
        cache.recordRefresh(at: morning.addingTimeInterval(86_400), calendar: calendar)
        #expect(cache.refreshCountToday == 1)
    }

    @Test func workspaceFindsProjectsThatDependOnAnAccount() {
        let account = Connection(connector: .posthog, title: "a", subtitle: "b")
        let using = Project(name: "Uses", tint: .ink, posthog: PostHogLink(connectionId: account.id, projectId: 1, projectName: "x", timeZone: "UTC"))
        let other = Project(name: "Other", tint: .ink)
        let workspace = Workspace(projects: [using, other], connections: [account])
        #expect(workspace.projects(using: account.id).map(\.name) == ["Uses"])
    }
}
