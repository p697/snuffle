import Foundation
import Testing
@testable import SnuffleKit

@Suite("PostHog queries")
struct PostHogTests {
    let clock = ProjectClock(now: ISO8601.parse("2026-11-20T09:32:00Z")!, timeZoneIdentifier: "UTC")

    @Test func defaultsFollowTheEventsAProjectSends() {
        let query = PostHogQueries.eventsSeen([MetricSettings.signupEvent, MetricSettings.installEvent], since: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(query == "SELECT DISTINCT event FROM events WHERE timestamp >= fromUnixTimestamp(1700000000) AND event IN ('user_signed_up', 'Application Installed')")

        let seen = PostHogParsing.eventNames([[.string("Application Installed")], [.null], []])
        #expect(seen == ["Application Installed"])

        // A project without signups counts first-seen people instead of sitting at zero.
        var project = Project(name: "p", tint: .ink, posthog: PostHogLink(connectionId: UUID(), projectId: 1, projectName: "p", timeZone: "UTC"))
        project.adoptDefaults(seenEvents: seen)
        #expect(project.metrics == MetricSettings(newUsers: .firstSeen, revenue: .none))
        #expect(project.card == CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]]))
        project.adoptDefaults(seenEvents: [MetricSettings.signupEvent, MetricSettings.installEvent])
        #expect(project.metrics == .standard)
    }

    @Test func literalsAreEscaped() {
        #expect(PostHogQueries.literal("it's") == "'it\\'s'")
        #expect(PostHogQueries.literal("a\\b") == "'a\\\\b'")
        #expect(PostHogQueries.property("plan tier") == "properties['plan tier']")
    }

    @Test func countsQueryHasNewUsersRevenueThenEvents() throws {
        let settings = MetricSettings(newUsers: .event("user_signed_up"), revenue: .posthogEvent(event: "purchase", valueProperty: "value"))
        let query = try #require(PostHogQueries.counts(settings: settings, events: [.installs, .event("paywall_viewed", people: true)], week: false, clock: clock))
        let sql = query.sql
        // New users are people, not events: someone whose signup is sent twice still counts once.
        #expect(sql.hasPrefix("SELECT uniqExactIf(person_id, event = 'user_signed_up' AND timestamp >= fromUnixTimestamp(1795132800)) AS c0, uniqExactIf(person_id, event = 'user_signed_up' AND timestamp >= fromUnixTimestamp(1795046400)"))
        #expect(sql.contains("sumIf(toFloat(properties['value']), event = 'purchase' AND timestamp >= fromUnixTimestamp(1795132800)) AS c2"))
        // The last 7 days and the 7 before them, the last 30 and the 30 before (from 60 days back).
        #expect(sql.contains("sumIf(toFloat(properties['value']), event = 'purchase' AND timestamp >= fromUnixTimestamp(1794614400)) AS c3"))
        #expect(sql.contains("sumIf(toFloat(properties['value']), event = 'purchase' AND timestamp >= fromUnixTimestamp(1794009600) AND timestamp < fromUnixTimestamp(1794614400)) AS c4"))
        #expect(sql.contains("sumIf(toFloat(properties['value']), event = 'purchase' AND timestamp >= fromUnixTimestamp(1790035200) AND timestamp < fromUnixTimestamp(1792627200)) AS c6"))
        #expect(sql.contains("countIf(event = 'purchase' AND timestamp >= fromUnixTimestamp(1792627200)) AS c9"))
        #expect(sql.contains("countIf(event = 'Application Installed' AND timestamp >= fromUnixTimestamp(1795132800)) AS c10"))
        #expect(sql.contains("uniqExactIf(person_id, event = 'paywall_viewed' AND timestamp >= fromUnixTimestamp(1795132800)) AS c11"))
        #expect(!sql.contains("AS c12"))
        // Only the revenue event is read 60 days back.
        #expect(sql.hasSuffix("WHERE (timestamp >= fromUnixTimestamp(1795046400) AND event IN ('Application Installed', 'paywall_viewed', 'user_signed_up')) OR (timestamp >= fromUnixTimestamp(1790035200) AND event = 'purchase')"))
        #expect(query.columns == [
            .newToday, .newYesterday,
            .metric(.revenue), .metric(.revenueWeek), .previous(.revenueWeek), .metric(.revenueMonth), .previous(.revenueMonth),
            .metric(.orders), .metric(.ordersWeek), .metric(.ordersMonth),
            .metric(.installs), .metric(.event("paywall_viewed", people: true))
        ])
        // Yesterday "by now" ends at the same wall-clock time yesterday.
        #expect(sql.contains("timestamp < fromUnixTimestamp(\(Int(clock.sameTimeYesterday.timeIntervalSince1970)))"))

        // The week's new users scan two weeks: this one and the one before.
        let week = try #require(PostHogQueries.counts(settings: settings, events: [], week: true, clock: clock))
        let start = Int(clock.historyStart(days: 14).timeIntervalSince1970)
        #expect(week.columns.prefix(4) == [.newToday, .newYesterday, .newWeek, .newWeekBefore])
        #expect(week.sql.contains("WHERE (timestamp >= fromUnixTimestamp(\(start)) AND event IN ('user_signed_up'))"))
        let row: [JSONValue] = ([17, 5, 120, 100, 940, 3000, 2500, 9000, 8000, 15, 60, 200] as [Double]).map { .number($0) }
        let counts = PostHogParsing.counts(row, columns: week.columns)
        #expect(counts.values == [.newUsers: 17, .newWeek: 120, .revenue: 940, .revenueWeek: 3000, .revenueMonth: 9000, .orders: 15, .ordersWeek: 60, .ordersMonth: 200])
        #expect(counts.previous == [.newUsers: 5, .newWeek: 100, .revenueWeek: 2500, .revenueMonth: 8000])
    }

    @Test func countsQueryIsSkippedWhenNothingIsEventBased() {
        let settings = MetricSettings(newUsers: .firstSeen, revenue: .revenueCat)
        #expect(PostHogQueries.counts(settings: settings, events: [], week: true, clock: clock) == nil)
    }

    /// Isaac Codex's dashboard counting: installs that opened the release app, by its own platform property.
    var isaac: MetricSettings {
        var settings = MetricSettings(
            newUsers: .firstSeen, revenue: .none, activityEvent: "app_opened",
            conditions: ["properties.app_environment = 'release'", "properties.app_platform IN ('ios','android')"],
            unit: .install, platformProperty: "app_platform", since: ISO8601.parse("2026-09-01T00:00:00Z")
        )
        // Its dashboard's conditions say who counts, on every surface.
        settings.countEverySurface()
        return settings
    }

    /// Snuffle's own counting of an app whose website visitors are left out.
    var apps: MetricSettings {
        MetricSettings(newUsers: .event(MetricSettings.signupEvent), revenue: .none, surfaces: LiveProviderTests.surfaces)
    }

    @Test func peopleNumbersCountTheActivityEventWithinTheConditions() {
        let scope = PeopleScope(isaac)
        #expect(scope.unit == "distinct_id")
        #expect(scope.filter == "(properties.app_environment = 'release') AND (properties.app_platform IN ('ios','android'))")
        #expect(scope.activity == "event = 'app_opened'")
        #expect(scope.platform == "toString(properties['app_platform'])")

        let days = clock.dayStarts(days: 14).map { Int($0.timeIntervalSince1970) }
        // Today and both rolling days share a scan; actives count the activity event, online and views any.
        let today = PostHogQueries.peopleToday(scope, clock: clock)
        #expect(today.hasSuffix("FROM events WHERE timestamp >= \(PostHogQueries.at(clock.now.addingTimeInterval(-172_800))) AND \(scope.filter!)"))
        #expect(today.contains("uniqExactIf(distinct_id, timestamp >= fromUnixTimestamp(1795132800) AND event = 'app_opened') AS active_today"))
        #expect(today.contains("uniqExactIf(distinct_id, timestamp >= now() - INTERVAL 1 MINUTE) AS online"))
        // Today's visits include one that began before midnight and is still going on, as its person is in today's UV.
        #expect(today.contains("uniqExactIf(\(PostHogTraffic.visitKey), timestamp >= fromUnixTimestamp(1795132800)) AS views"))
        let yesterday = "uniqExactIf(\(PostHogTraffic.visitKey), timestamp >= fromUnixTimestamp(1795046400) AND timestamp < \(PostHogQueries.at(clock.sameTimeYesterday))) AS views_yesterday"
        #expect(today.contains(yesterday))
        // The fortnight reads the activity event for people and page views for visits, which the activity event would
        // leave out. The 7 days are whole days counting today, as PostHog's charts count them, not the last 168 hours.
        let fortnight = PostHogQueries.peopleDays(scope, clock: clock)
        #expect(scope.fortnight == "\(scope.filter!) AND (event = 'app_opened' OR event IN ('$pageview', '$screen'))")
        #expect(fortnight.hasSuffix("FROM events WHERE timestamp >= fromUnixTimestamp(\(days[0])) AND \(scope.fortnight!)"))
        #expect(fortnight.hasPrefix("SELECT uniqExactIf(distinct_id, timestamp >= fromUnixTimestamp(\(days[7])) AND event = 'app_opened') AS week, uniqExactIf(distinct_id, timestamp < fromUnixTimestamp(\(days[7])) AND event = 'app_opened') AS week_before"))
        #expect(fortnight.contains("uniqExactIf(distinct_id, timestamp >= fromUnixTimestamp(\(days[13])) AND event = 'app_opened') AS d13"))
        #expect(!fortnight.contains("AS d14"))
        // A visit counts on each day it was active; the week and the week before are counted as wholes, since a visit
        // across midnight is on two days.
        #expect(fortnight.contains("uniqExactIf(\(PostHogTraffic.visitKey), timestamp >= fromUnixTimestamp(\(days[12])) AND timestamp < fromUnixTimestamp(\(days[13]))) AS pv12"))
        #expect(fortnight.contains("uniqExactIf(\(PostHogTraffic.visitKey), timestamp >= fromUnixTimestamp(\(days[7]))) AS pv_week, uniqExactIf(\(PostHogTraffic.visitKey), timestamp < fromUnixTimestamp(\(days[7]))) AS pv_week_before"))
        #expect(fortnight.hasSuffix(") AS pv_yesterday_same FROM events WHERE timestamp >= fromUnixTimestamp(\(days[0])) AND \(scope.fortnight!)"))
        #expect(PostHogQueries.peopleDays(PeopleScope(apps), clock: clock).hasSuffix("AND \(PeopleScope(apps).filter!)"), "without an activity event every event counts already")

        let numbers: [Double] = [531, 440] + (0..<14).map(Double.init) + [60, 48] + (0..<14).map { Double($0 * 3) }
        let people = PostHogParsing.people(today: [50, 54, 2, 900].map { .number($0) }, days: numbers.map { .number($0) })
        #expect(people.values == [.activeToday: 50, .online: 2, .pageviews: 900, .activeWeek: 531])
        #expect(people.previous == [.activeToday: 54, .activeWeek: 440])
        #expect(people.daily == Array(0..<14))
        #expect(people.dailyPV == (0..<14).map { $0 * 3 })
        #expect(people.weekPV == nil, "an older row without the week's visits falls back to the days")
        let withWeek = PostHogParsing.people(today: [], days: (numbers + [170, 150, 60, 20]).map { .number($0) })
        #expect(withWeek.weekPV == 170 && withWeek.weekBeforePV == 150)
    }

    @Test func firstUseIsReadFromTheCountingsFirstDayOrABoundedLookback() {
        let days = clock.dayStarts(days: 14)
        // With a first day, nobody before it counts, and nobody seen since it is new again.
        let isaacSQL = PostHogQueries.firstSeen(PeopleScope(isaac), clock: clock)
        #expect(isaacSQL.contains("argMin(toString(properties['app_platform']), timestamp) AS p FROM events WHERE timestamp >= fromUnixTimestamp(\(Int(isaac.since!.timeIntervalSince1970)))"))
        #expect(isaacSQL.contains("GROUP BY distinct_id) WHERE first >= fromUnixTimestamp(\(Int(days[0].timeIntervalSince1970))) GROUP BY p LIMIT 10000"))
        // Without one, 30 days before the fortnight shown.
        let standard = PostHogQueries.firstSeen(PeopleScope(apps), clock: clock)
        #expect(standard.contains("WHERE timestamp >= fromUnixTimestamp(\(Int(days[0].timeIntervalSince1970) - 30 * 86_400)) AND \(PostHogQueries.scope(LiveProviderTests.surfaces)!) GROUP BY person_id"))
        #expect(!standard.contains("persons"), "anonymous events have no person profile, so first use comes from events")

        let seen = PostHogParsing.firstSeen([
            [.string("ios"), .number(5), .number(3), .number(40), .number(30)],
            [.string("android"), .number(0), .number(1), .number(20), .number(10)]
        ])
        #expect(seen.today == 5 && seen.yesterday == 4 && seen.week == 60 && seen.weekBefore == 40)
        #expect(seen.todayByPlatform == ["ios": 5])
    }

    @Test func totalsTallyByFirstPlatformAndMoveForwardADayAtATime() {
        let scope = PeopleScope(isaac)
        let today = Int(clock.todayStart.timeIntervalSince1970)
        let base = PostHogQueries.tally(before: clock.todayStart, scope)
        #expect(base.contains("WHERE timestamp < fromUnixTimestamp(\(today)) AND timestamp >= fromUnixTimestamp(\(Int(isaac.since!.timeIntervalSince1970)))"))
        #expect(base.hasSuffix("GROUP BY distinct_id) GROUP BY p LIMIT 10000"))
        let since = clock.todayStart.addingTimeInterval(-2 * 86_400)
        let move = PostHogQueries.tallyMove(since: since, PeopleScope(apps), clock: clock)
        #expect(move.contains("WHERE timestamp >= fromUnixTimestamp(\(today - 367 * 86_400)) AND timestamp < fromUnixTimestamp(\(today))"))
        #expect(move.hasSuffix("WHERE first >= fromUnixTimestamp(\(today - 2 * 86_400)) GROUP BY p LIMIT 10000"))
        #expect(PostHogParsing.platformCounts([[.string("ios"), .number(600)], [.null, .number(3)], [.string("ios"), .number(1)]]) == ["ios": 601, "": 3])

        let tally = UserTally(byPlatform: ["ios": 600], before: clock.yesterdayStart).moved(adding: ["ios": 5, "android": 2], to: clock.todayStart)
        #expect(tally.people == 607 && tally.before == clock.todayStart)
        #expect(PlatformCount.sorted(["ios": 5, "android": 9, "null": 1, "web": 0]) == [PlatformCount(name: "android", count: 9), PlatformCount(name: "ios", count: 5), PlatformCount(name: "", count: 1)])
    }

    @Test func monthAndBoardQueriesFollowTheCounting() {
        let scope = PeopleScope(isaac)
        let month = Int(clock.historyStart(days: 30).timeIntervalSince1970)
        #expect(PostHogQueries.month(scope, clock: clock) == "SELECT uniqExact(distinct_id) FROM events WHERE timestamp >= fromUnixTimestamp(\(month)) AND \(scope.activeFilter!)")
        let shanghai = ProjectClock(now: clock.now, timeZoneIdentifier: "Asia/Shanghai")
        #expect(PostHogQueries.boardActive(scope, clock: shanghai, days: 7).hasPrefix("SELECT toString(toDate(toTimeZone(timestamp, 'Asia/Shanghai'))) AS day, toString(properties['app_platform']) AS p, uniqExact(distinct_id)"))
        #expect(PostHogQueries.boardFirstSeen(scope, clock: clock, days: 7).hasSuffix("GROUP BY day, p LIMIT 10000"))
        // Sign-ups are their event wherever they were sent from.
        #expect(!PostHogQueries.boardSignups(event: "user_signed_up", platform: scope.platform, clock: clock, days: 7).contains("app_opened"))
        let weeks = PostHogQueries.weeks(scope, clock: clock, firstWeek: clock.historyStart(days: 77), mode: 0)
        #expect(weeks.contains("toStartOfWeek(toTimeZone(timestamp, \(PostHogQueries.literal(clock.timeZone.identifier))), 0) AS week"))
        #expect(weeks.contains("min(week) OVER (PARTITION BY u) AS fw"))
        #expect(PostHogParsing.dailyByPlatform([[.string("2026-11-20"), .string("ios"), .number(3)], [.string("2026-11-20T00:00:00"), .string("android"), .number(4)]]) == ["2026-11-20": ["ios": 3, "android": 4]])
    }

    @Test func queriesOfManyRowsEndInTheirOwnLimit() throws {
        // HogQL returns 100 rows to a query without a LIMIT. 30 days of orders by country and product, or of people
        // by platform, are more than that.
        let scope = PeopleScope(isaac)
        let many = [
            PostHogQueries.salesDays(event: "purchase", valueProperty: "value", clock: clock, days: 30),
            PostHogQueries.boardActive(scope, clock: clock, days: 30),
            PostHogQueries.boardFirstSeen(scope, clock: clock, days: 30),
            PostHogQueries.boardSignups(event: "user_signed_up", platform: scope.platform, clock: clock, days: 30),
            PostHogQueries.boardRevenue(event: "purchase", valueProperty: "value", clock: clock, days: 30),
            PostHogQueries.firstSeen(scope, clock: clock),
            PostHogQueries.tally(before: clock.todayStart, scope)
        ]
        for sql in many { #expect(sql.hasSuffix(" LIMIT 10000"), "\(sql)") }
        // Orders keep 20 a day, newest first, and all 30 days of them.
        let orders = PostHogQueries.orders(event: "purchase", valueProperty: "value", clock: clock, days: 30)
        #expect(orders.contains("ORDER BY timestamp DESC LIMIT 20 BY ") && orders.hasSuffix(") LIMIT 600"))
    }

    @Test func boardTotalsAreWorkedBackFromToday() {
        let totals = ProjectBoard.totals(now: ["ios": 234, "android": 819], firstSeen: [["ios": 1], ["ios": 15, "android": 42], ["ios": 4, "android": 2]])
        #expect(totals == [["ios": 215, "android": 775], ["ios": 230, "android": 817], ["ios": 234, "android": 819]])
    }

    @Test func eventsArePickedByPeople() {
        let events = PostHogParsing.eventStats([[.string("$set"), .number(9), .number(9)], [.string("user_signed_up"), .number(4), .number(5)]])
        #expect(events == [EventStat(name: "user_signed_up", people: 4, times: 5)])
        #expect(events.first?.looksLikeSignup == true)
    }

    /// A big product: a website on two of its own hosts and a partner's, a browser extension, a cross-platform app
    /// beside a new native one, test hosts and a server.
    let big: [SurfaceSighting] = [
        SurfaceSighting(kind: .web, detail: "example.com", signedIn: false, people: 48_000),
        SurfaceSighting(kind: .web, detail: "example.com", signedIn: true, people: 11_000),
        SurfaceSighting(kind: .web, detail: "app.example.com", signedIn: true, people: 300),
        SurfaceSighting(kind: .web, detail: "partner.example.net", signedIn: true, people: 1_500),
        SurfaceSighting(kind: .web, detail: "tiny.example.org", people: 10),
        SurfaceSighting(kind: .browserExtension, people: 900),
        SurfaceSighting(kind: .test, people: 700),
        SurfaceSighting(kind: .app, detail: "posthog-react-native", system: "Android", people: 2_100),
        SurfaceSighting(kind: .app, detail: "posthog-react-native", system: "iOS", people: 640),
        SurfaceSighting(kind: .app, detail: "posthog-ios", system: "iOS", people: 15),
        SurfaceSighting(kind: .server, people: 9_000)
    ]

    @Test func surfacesAreFoundFromTheSDKsOwnProperties() {
        let found = SurfaceDetection.detect(big, appHosts: ["https://example.com", "https://App.example.com/", "http://localhost:3000"])
        #expect(found.map(\.id) == ["web", "visitors", "host:partner.example.net", "sites", "extension", "lib:posthog-react-native", "lib:posthog-ios", "test", "server", "other"])
        // Counted: signed-in web users on the product's own hosts, the extension and both apps. Passing readers,
        // other sites, test hosts and servers are not users; an SDK the rules do not know was never seen.
        #expect(found.counted.map(\.id) == ["web", "extension", "lib:posthog-react-native", "lib:posthog-ios"])
        #expect(found[id: "web"]?.rule == .web(hosts: ["app.example.com", "example.com"], visitors: false))
        #expect(found[id: "lib:posthog-react-native"]?.splitBySystem == true, "one SDK on two systems")
        #expect(found[id: "lib:posthog-ios"]?.title == SurfaceRule.libraryTitle("posthog-ios"))

        // A small product: a website whose SDK never says who signed in, and an iOS app whose SDK never says the
        // system. Both count.
        let small = SurfaceDetection.detect([
            SurfaceSighting(kind: .web, people: 2_500),
            SurfaceSighting(kind: .app, detail: "posthog-ios", people: 3),
            SurfaceSighting(kind: .server, people: 1)
        ], appHosts: ["https://prompt.example"])
        #expect(small.map(\.id) == ["web", "lib:posthog-ios", "server", "other"])
        #expect(small.counted.map(\.id) == ["web", "lib:posthog-ios"])
        #expect(small[id: "lib:posthog-ios"]?.title == SurfaceRule.libraryTitle("posthog-ios"))

        // An app with a website nobody signs in to: the apps count, the site's readers are watched alone, and the few
        // events without a system add no surface of their own.
        let app = SurfaceDetection.detect(codex)
        #expect(app.counted.map(\.id) == ["android", "ios"])
        #expect(app.shown.map(\.id) == ["android", "ios", "visitors"])
        #expect(app[id: "app"]?.role == .hidden)

        // A website without sign-in keeps its readers; a lone server counts, one beside a website does not.
        #expect(SurfaceDetection.detect([SurfaceSighting(kind: .web, signedIn: false, people: 50)]).counted.map(\.id) == ["visitors"])
        #expect(SurfaceDetection.detect([SurfaceSighting(kind: .server, people: 5)]).counted.map(\.id) == ["server"])
        #expect(SurfaceDetection.detect([SurfaceSighting(kind: .web, signedIn: false, people: 50), SurfaceSighting(kind: .server, people: 5)]).counted.map(\.id) == ["visitors"])
    }

    /// An app with a reference website nobody signs in to.
    let codex = [
        SurfaceSighting(kind: .app, detail: "posthog-react-native", system: "Android", people: 900),
        SurfaceSighting(kind: .app, detail: "posthog-react-native", system: "iOS", people: 300),
        SurfaceSighting(kind: .app, detail: "posthog-react-native", people: 39),
        SurfaceSighting(kind: .web, detail: "codex.example", signedIn: false, people: 600)
    ]

    @Test func aDashboardIsFollowedOnlyWhenItCountsTheWholeProduct() {
        func keeping(_ rows: [SurfaceSighting], _ keep: (SurfaceSighting) -> Bool) -> [SurfaceSighting] {
            rows.map { row in
                var row = row
                if !keep(row) { row.people = 0 }
                return row
            }
        }
        // A dashboard of the apps counts the product: its website's readers are only watched alone. One of a single
        // system leaves the other out.
        #expect(SurfaceDetection.reaches(codex, counted: keeping(codex) { $0.kind == .app }))
        #expect(!SurfaceDetection.reaches(codex, counted: keeping(codex) { $0.kind == .app && $0.system == "Android" }))
        #expect(SurfaceDetection.reaches(codex, counted: codex))
        // Leaving out what Snuffle leaves out anyway (test hosts, servers, other sites) still counts the product.
        #expect(SurfaceDetection.reaches(big, counted: keeping(big) { ![.test, .server].contains($0.kind) && $0.detail != "partner.example.net" }, appHosts: ["example.com"]))
        #expect(!SurfaceDetection.reaches(big, counted: keeping(big) { $0.kind != .browserExtension }, appHosts: ["example.com"]))

        let clock = ProjectClock(now: Date(timeIntervalSince1970: 1_000_000), timeZoneIdentifier: "UTC")
        #expect(PostHogQueries.sightings(clock: clock, reaching: "event = 'app_opened'").contains("uniq(person_id) AS people, uniqIf(person_id, event = 'app_opened') AS kept FROM events"))
        let rows: [[JSONValue]] = [[.string("app"), .string("posthog-ios"), .string("iOS"), .string(""), .number(40), .number(30)]]
        #expect(PostHogParsing.sightings(rows).map(\.people) == [40] && PostHogParsing.sightings(rows, kept: true).map(\.people) == [30])
    }

    @Test func earlierChoicesCarryIntoTheFoundSurfaces() {
        let sightings = [
            SurfaceSighting(kind: .app, detail: "posthog-react-native", system: "iOS", people: 12),
            SurfaceSighting(kind: .app, detail: "posthog-react-native", system: "Android", people: 10),
            SurfaceSighting(kind: .web, signedIn: false, people: 10),
            SurfaceSighting(kind: .server, people: 10)
        ]
        #expect(SurfaceDetection.detect(sightings, legacy: [.visitors]).counted.map(\.id) == ["ios", "android"])
        #expect(SurfaceDetection.detect(sightings, legacy: [.visitors, .android]).counted.map(\.id) == ["ios"])
        // Visitors counted on purpose stay counted; leaving nothing out counts everything.
        #expect(SurfaceDetection.detect(sightings, legacy: [.other]).counted.map(\.id) == ["visitors", "ios", "android"])
        #expect(SurfaceDetection.detect(sightings, legacy: []).allSatisfy { $0.counted })
    }

    @Test func surfacesSeenLaterAreAddedWithoutTakingPeopleFromOthers() {
        var surfaces = SurfaceDetection.detect(Array(big.prefix(5)), appHosts: ["example.com"])
        surfaces = surfaces.merging("host:partner.example.net", into: "web")
        let later = SurfaceDetection.updating(surfaces, with: SurfaceDetection.detect(big, appHosts: ["example.com"]))
        // The extension, the apps, test hosts and the server are new; the partner's site, merged into the website,
        // is not found again.
        #expect(later.map(\.id) == ["web", "visitors", "sites", "extension", "lib:posthog-react-native", "lib:posthog-ios", "test", "server", "other"])
        #expect(later[id: "web"]?.rule == .merged([.web(hosts: ["app.example.com", "example.com"], visitors: false), .web(hosts: ["partner.example.net"], visitors: nil)]))
        #expect(later[id: "web"]?.title == SurfaceRule.web(hosts: ["example.com"], visitors: false).title)

        // A second app SDK on a system an app surface covers stays in it.
        let apps = [ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])), ProjectSurface(id: "other", rule: .other)]
        let native = [ProjectSurface(id: "lib:posthog-ios", rule: .app(library: "posthog-ios", systems: [])), ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"]))]
        #expect(SurfaceDetection.updating(apps, with: native).map(\.id) == ["ios", "android", "other"])
    }

    @Test func mergedSurfacesStayMergedAndSomethingAlwaysCounts() {
        // A website without app URLs: its readers merged into it stay there when its events are looked at again.
        let site = [
            SurfaceSighting(kind: .web, detail: "example.com", signedIn: true, people: 50),
            SurfaceSighting(kind: .web, detail: "example.com", signedIn: false, people: 80)
        ]
        let merged = SurfaceDetection.detect(site).merging("visitors", into: "web")
        #expect(SurfaceDetection.updating(merged, with: SurfaceDetection.detect(site)).map(\.id) == ["web", "other"])
        // App URLs set later name a partner's site, which takes nobody from a website that had every host.
        let partner = site + [SurfaceSighting(kind: .web, detail: "partner.example.net", signedIn: true, people: 40)]
        let found = SurfaceDetection.detect(partner, appHosts: ["https://www.example.com"])
        #expect(found.map(\.id) == ["web", "visitors", "host:partner.example.net", "sites", "other"])
        #expect(SurfaceDetection.updating(SurfaceDetection.detect(site), with: found).map(\.id) == ["web", "visitors", "other"])
        // The app URLs' subdomains are the product's too.
        let app = SurfaceDetection.detect([SurfaceSighting(kind: .web, detail: "app.example.com", signedIn: true, people: 9)], appHosts: ["https://www.example.com"])
        #expect(app[id: "web"]?.rule == .web(hosts: ["app.example.com"], visitors: false))

        // A product seen only on test hosts so far counts them rather than nobody.
        let testing = SurfaceDetection.detect([SurfaceSighting(kind: .test, people: 3)])
        #expect(testing.map(\.id) == ["test", "other"] && testing.counted.count == testing.count)
        let before = SurfaceDetection.detect([SurfaceSighting(kind: .test, people: 3)], legacy: [.visitors])
        #expect(before.counted.count == before.count)
    }

    @Test func movingSurfacesKeepsTheCounting() {
        let web = ProjectSurface(id: "web", rule: .web(hosts: [], visitors: false))
        let ios = ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"]))
        let android = ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"]))
        let first = ProjectSurface(id: "c:1", rule: .condition("properties.a = 1"))
        let second = ProjectSurface(id: "c:2", rule: .condition("properties.b = 1"))
        var settings = MetricSettings.standard
        settings.surfaces = [web, ios, android, first, second]
        var moved = settings
        moved.surfaces = [android, first, ios, web, second]
        moved.surfaces?[0].name = "Play"
        #expect(moved.inEffect == settings.inEffect)
        var swapped = settings
        swapped.surfaces = [web, ios, android, second, first]
        #expect(swapped.inEffect != settings.inEffect, "the first condition that takes an event wins")
    }

    @Test func projectsCountAsBeforeUntilTheirSurfacesAreFound() {
        let before = MetricSettings.standard
        #expect(PeopleScope(before).filter?.hasSuffix(" IN ('web', 'ios', 'android', 'other')") == true, "website visitors left out")
        #expect(before.inEffect.excludedSurfaces == [.visitors])
        var everyone = before
        everyone.excludedSurfaces = []
        #expect(PeopleScope(everyone).filter == nil)
        var found = before
        found.surfaces = [ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil)), ProjectSurface(id: "other", rule: .other)]
        #expect(found.inEffect.excludedSurfaces == nil && PeopleScope(found).filter == nil)
    }

    @Test func eachEventBelongsToTheFirstSurfaceThatTakesIt() {
        var surfaces = SurfaceDetection.detect(big, appHosts: ["example.com"])
        surfaces.insert(ProjectSurface(id: "c:desktop", rule: .condition("properties.platform = 'desktop'"), icon: .desktop), at: surfaces.count - 1)
        let expression = PostHogQueries.surface(surfaces)
        // The person's conditions first, the extension and test hosts before the website, catch-alls last, and
        // whatever no rule takes in "其他来源".
        #expect(expression.hasPrefix("multiIf((properties.platform = 'desktop'), 'c:desktop', length(lower(ifNull(toString(properties.$host), ''))) IN (32, 36) AND match("))
        let order = ["'c:desktop'", "'extension'", "'test'", "'web'", "'host:partner.example.net'", "'sites'", "'lib:posthog-react-native'", "'server'"]
        let positions = order.map { expression.range(of: ", \($0)")!.lowerBound }
        #expect(positions == positions.sorted())
        #expect(expression.hasSuffix(", 'other')"))
        #expect(expression.contains("ifNull(toString(properties.$is_identified), '') != 'false'"), "a visit the SDK says nothing about is not a visitor's")

        #expect(PostHogQueries.scope(surfaces) == "\(expression) IN ('web', 'extension', 'lib:posthog-react-native', 'lib:posthog-ios', 'c:desktop')")
        #expect(PostHogQueries.scope(surfaces.map { var all = $0; all.role = .user; return all }) == nil, "every event counts")
        // Without "其他来源", events no surface takes count nowhere.
        #expect(PostHogQueries.surface([ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"]))]).hasSuffix(", '-')"))
    }

    @Test func testAndExtensionHostsAreToldApart() throws {
        let test = try NSRegularExpression(pattern: PostHogQueries.testHost)
        func isTest(_ host: String) -> Bool { test.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil }
        for host in ["localhost:3000", "127.0.0.1:8080", "192.168.1.20:5173", "preview.example.com", "app-staging.example.com", "int.example.com", "example-preview.vercel.app", "dev2.example.co.uk", "web.local", "abc.ngrok-free.app"] {
            #expect(isTest(host), "\(host)")
        }
        for host in ["example.com", "app.example.com", "dev.to", "test-prep.com", "developer.example.com", "devtools.example.com", "staging-example.com", "chromewebstore.google.com"] {
            #expect(!isTest(host), "\(host)")
        }
        let extensionHost = try NSRegularExpression(pattern: PostHogQueries.extensionHost)
        for host in ["abcdefghijklmnopabcdefghijklmnop", "0f8fad5b-d9cb-469f-a165-70867728950e"] {
            #expect(extensionHost.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil)
        }
    }

    @Test func eachSurfaceIsReadInTheSameScanAsTheTotal() throws {
        var settings = apps
        settings.surfaces?[0].splitBySystem = true
        settings.surfaces?.insert(ProjectSurface(id: "app", rule: .app(library: nil, systems: [])), at: 2)
        settings.surfaces?[2].splitBySystem = true
        let scope = PeopleScope(settings)
        #expect(scope.split == ["app"], "only an app on every system splits")
        let days = try #require(PostHogQueries.peopleDaysBySurface(scope, clock: clock))
        #expect(days.hasPrefix("SELECT \(scope.surface!) AS s, if(s IN ('app'), multiIf("))
        #expect(days.contains(", 'u', 'a') AS g, "), "users' surfaces add up apart from those watched alone")
        #expect(days.contains("uniqExactIf(person_id, timestamp >= fromUnixTimestamp(\(Int(clock.dayStarts(days: 14)[7].timeIntervalSince1970)))) AS week"))
        #expect(days.hasSuffix("AND \(scope.shown!) GROUP BY ROLLUP(g, s, o) LIMIT 10000"))
        var counted = settings
        counted.activityEvent = "app_opened"
        let byActivity = try #require(PostHogQueries.peopleDaysBySurface(PeopleScope(counted), clock: clock))
        #expect(byActivity.hasSuffix("AND \(scope.shown!) AND (event = 'app_opened' OR event IN ('$pageview', '$screen')) GROUP BY ROLLUP(g, s, o) LIMIT 10000"), "page views by surface too")
        #expect(scope.users == ["ios", "android", "app"])
        #expect(scope.shown!.hasSuffix("IN ('ios', 'android', 'app', 'visitors')") && scope.filter!.hasSuffix("IN ('ios', 'android', 'app')"), "visitors are read for their row, not counted")
        #expect(PostHogQueries.monthBySurface(PeopleScope(apps), clock: clock)!.hasSuffix("GROUP BY ROLLUP(g, s) LIMIT 10000"))
        #expect(PostHogQueries.peopleDaysBySurface(PeopleScope(isaac), clock: clock) == nil, "before surfaces are found")

        func row(_ id: JSONValue, _ system: JSONValue, _ group: String, _ values: [Double]) -> [JSONValue] { [id, system, .string(group)] + values.map { .number($0) } }
        let fortnight = (0..<14).map(Double.init)
        let split = PostHogParsing.bySurface([
            row(.string("ios"), .string(""), "u", [70, 60] + fortnight),
            row(.string("app"), .string("iOS"), "u", [5, 4] + fortnight),
            row(.string("app"), .string("-"), "u", [1, 1] + fortnight),
            row(.string("app"), .null, "u", [9, 8] + fortnight),
            row(.string("visitors"), .null, "a", [30, 20] + fortnight),
            row(.null, .null, "u", [80, 70] + fortnight),
            row(.null, .null, "a", [30, 20] + fortnight),
            row(.null, .null, "", [100, 85] + fortnight)
        ])
        #expect(split.total.first?.int == 80, "the users' total, without the people watched alone")
        let numbers = PostHogParsing.surfaceDays(split.rows)
        #expect(numbers.map { "\($0.id)/\($0.system)" } == ["ios/", "app/iOS", "app/", "visitors/"])
        #expect(numbers[0].week == 70 && numbers[0].weekBefore == 60 && numbers[0].daily == (0..<14).map { $0 } && numbers[0].value(.activeToday) == 13)

        let today = PostHogQueries.surfaceToday(apps, surfaces: LiveProviderTests.surfaces, clock: clock)
        #expect(today.contains("uniqExact(person_id) AS people") && today.hasSuffix("GROUP BY s LIMIT 10000"))
        #expect(!today.contains(" IN ('ios', 'android') AND"), "every surface is read, whatever its role")
        let read = PostHogParsing.surfaceToday([[.string("ios"), .number(40)], [.string("visitors"), .number(9)]])
        #expect(read == ["ios": 40, "visitors": 9])

        let sightings = PostHogParsing.sightings([[.string("web"), .string("example.com"), .string(""), .string("false"), .number(9)], [.string("app"), .string("posthog-ios"), .string("iOS"), .string(""), .number(3)], [.string("tv"), .string(""), .string(""), .string(""), .number(1)]])
        #expect(sightings == [SurfaceSighting(kind: .web, detail: "example.com", signedIn: false, people: 9), SurfaceSighting(kind: .app, detail: "posthog-ios", system: "iOS", people: 3)])
    }

    @Test func settingsReadTheWayTheyWereSaved() {
        // Settings saved before counting could follow a dashboard read as Snuffle's own counting.
        let old = try! JSONDecoder().decode(MetricSettings.self, from: Data(#"{"newUsers":{"firstSeen":{}},"revenue":{"none":{}},"excludedSurfaces":["visitors"]}"#.utf8))
        #expect(old.excludedSurfaces == [.visitors] && old.surfaces == nil)
        #expect(old.isStandardPeople && old.unit == .person && old.conditions.isEmpty)
        let surfaces = try! JSONDecoder().decode(MetricSettings.self, from: JSONEncoder().encode(apps))
        #expect(surfaces == apps)
        let roundTrip = try! JSONDecoder().decode(MetricSettings.self, from: JSONEncoder().encode(isaac))
        #expect(roundTrip == isaac)
    }

    @Test func ordersNameTheProductFromTierAndInterval() {
        let id = UUID()
        let rows: [[JSONValue]] = [
            [.string("u1"), .string("2026-11-20T14:04:08.307000Z"), .number(300), .string("HK"),
             .null, .null, .null, .string("max"), .string("month"), .null, .null],
            [.string("u2"), .string("2026-11-20 12:55:19.722000"), .number(40), .string("null"),
             .string("Lifetime"), .null, .null, .null, .null, .null, .null],
            [.string("u3"), .string("2026-11-20T12:00:00Z"), .number(12), .string("US"),
             .null, .null, .null, .null, .null, .string("com.app.coins"), .null]
        ]
        let orders = PostHogParsing.orders(rows, projectId: id)
        #expect(orders.map(\.product) == [PostHogQueries.planName("Max", yearly: false), "Lifetime", "com.app.coins"])
        #expect(orders[0].country == "HK")
        #expect(orders[1].country == nil)
        #expect(orders[1].date == ISO8601.parse("2026-11-20T12:55:19.722Z"))
    }

    @Test func authorizeURLCarriesPKCEAndScopes() throws {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s1")
        // RFC 7636 appendix B test vector.
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let url = PostHogOAuth.authorizeURL(region: .eu, pkce: pkce)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host() == "eu.posthog.com")
        #expect(items.first { $0.name == "redirect_uri" }?.value == "https://snuffle.ai/oauth/posthog")
        #expect(items.first { $0.name == "scope" }?.value == PostHogOAuth.scopes.joined(separator: " "))
        #expect(PostHogOAuth.scopes.contains("insight:write") && PostHogOAuth.scopes.contains("dashboard:write"))
        #expect(items.first { $0.name == "code_challenge_method" }?.value == "S256")
    }

    @Test func callbackRejectsWrongState() throws {
        let pkce = PKCE(verifier: "v", state: "expected")
        let good = URL(string: "https://snuffle.ai/oauth/posthog?code=abc&state=expected")!
        #expect(try PostHogOAuth.code(from: good, pkce: pkce) == "abc")
        let forged = URL(string: "https://snuffle.ai/oauth/posthog?code=abc&state=other")!
        #expect(throws: SourceError.self) { try PostHogOAuth.code(from: forged, pkce: pkce) }
        let denied = URL(string: "https://snuffle.ai/oauth/posthog?error=access_denied&state=expected")!
        #expect(throws: SourceError.forbidden(.posthog, String(localized: "你取消了授权", bundle: .module))) { try PostHogOAuth.code(from: denied, pkce: pkce) }
    }
}
