import Foundation
import Testing
@testable import SnuffleKit

@Suite("Ask tools")
struct AskToolsTests {
    static let now = ISO8601.parse("2026-11-20T01:30:00Z")!
    static let clock = ProjectClock(now: now, timeZoneIdentifier: "UTC")
    static let account = UUID()

    @Test func contextAnchorsTheLastFullWeekInTheProjectTimeZone() throws {
        // Monday in UTC, still Sunday on the US west coast.
        let instant = try #require(ISO8601.parse("2027-01-04T01:00:00Z"))
        let json = AskContext.make(projects: [Self.project()], cache: RefreshCache(), now: instant)
        let week = try #require(JSONValue.parse(json)?["projects"]?.items?.first?["lastFullWeek"])
        #expect(week["from"]?.string == "2026-12-28" && week["to"]?.string == "2027-01-03")
    }

    @Test func trailingWholeDaysEndAtLocalMidnightAcrossDST() throws {
        let args = try Self.read(MetricDailyTool(), #"{"metric":"active_users","whole_days":2}"#)
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(ISO8601.parse("2026-03-10T03:00:00Z")) // March 9 locally
        let span = try AskSpan.resolve(args.range, defaultDays: 14, now: now, zone: zone)
        #expect(span.first.description == "2026-03-07" && span.last.description == "2026-03-08")
        #expect(span.partialDay == nil && span.end.timeIntervalSince(span.start) == 47 * 3600)
        #expect(Self.refusal("metric_daily", #"{"metric":"active_users","whole_days":93}"#) != nil)
        #expect(Self.refusal("metric_daily", #"{"metric":"active_users","whole_days":7,"to":"2026-03-08"}"#) != nil)
    }

    @Test func weekdayPatternUsesCompleteWeeksAndIncludesMissingDaysAsZeros() throws {
        // Start Friday, leave Saturday missing and give the partial Friday an extreme value.
        let span = try Self.span("2026-11-06", "2026-11-20")
        var rows = AskOutput.Daily()
        for (i, day) in span.dayList(in: .gmt).enumerated() where i != 1 {
            rows.total[day] = i == 14 ? 10_000 : [2, 8, 9].contains(i) ? 8 : 30
        }
        func summary(_ span: AskSpan, _ measure: AskMeasure) -> AskJSON? {
            AskOutput.daily(rows, measure: measure, project: Self.project(), span: span,
                            breakdown: .none, platform: nil, query: nil).json["summary"]
        }
        let activity = try #require(summary(span, .init(.activeUsers)))
        #expect(activity["monToFriAverage"]?.text == "30")
        #expect(activity["satSunAverage"]?.text == "6")
        let short = try Self.span("2026-11-07", "2026-11-20")
        #expect(summary(short, .init(.activeUsers))?["monToFriAverage"] == nil)
        #expect(summary(span, .init(.event, event: "open"))?["satSunAverage"] == nil)
    }

    @Test func typicalDailyCountUsesCompleteDaysAndFillsMissingDays() throws {
        let span = try AskSpan.resolve(.init(from: AskDay("2026-11-12"), to: AskDay("2026-11-20")),
                                       defaultDays: 14, now: Self.now, zone: .gmt)
        let days = span.dayList(in: .gmt)
        var rows = AskOutput.Daily()
        for (offset, day) in days.enumerated() where offset != 1 {
            rows.total[day] = offset == 8 ? 1000 : Double(offset)
        }
        let result = AskOutput.daily(rows, measure: AskMeasure(.event, event: "activated"), project: Self.project(),
                                     span: span, breakdown: .none, platform: nil, query: nil)
        let summary = try #require(try Self.object(result.json.text)["summary"] as? [String: Any])
        #expect(summary["averageWholeDay"] as? Double == 3.4)
        #expect(summary["medianWholeDay"] as? Double == 3.5)
        #expect(summary["last7WholeDaysAverage"] as? Double == 3.9)
    }

    static func arguments(_ json: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    static func call(_ name: String, _ json: String = "{}") -> AskToolCall {
        AskToolCall(id: "call_1", name: name, arguments: arguments(json))
    }

    /// A call's own arguments as `tool` reads them.
    static func read<Tool: SourceTool>(_ tool: Tool, _ json: String = "{}") throws(ToolInvalid) -> Tool.Arguments {
        try tool.arguments(ToolArguments(arguments(json)))
    }

    /// Why the call is refused, or nil when it is not.
    static func refusal(_ name: String, _ json: String = "{}") -> String? {
        do throws(ToolInvalid) {
            _ = try AskTools.check(call(name, json))
            return nil
        } catch {
            return error.detail
        }
    }

    static func project(
        name: String = "Pocket Ferry",
        id: UUID = UUID(uuidString: "5F2C9A1E-0000-4000-8000-000000000001")!,
        posthog: Bool = true,
        revenueCat: Bool = false,
        appStore: Bool = false,
        googlePlay: Bool = false,
        metrics: MetricSettings = MetricSettings(newUsers: .event("user_signed_up"), revenue: .none, surfaces: LiveProviderTests.surfaces)
    ) -> Project {
        Project(
            id: id, name: name, tint: .coral,
            posthog: posthog ? PostHogLink(connectionId: account, projectId: 42, projectName: name, timeZone: "UTC") : nil,
            revenueCat: revenueCat ? RevenueCatLink(connectionId: account, projectId: "proj1", projectName: name) : nil,
            appStore: appStore ? AppStoreLink(connectionId: account, appId: "1", appName: name, bundleId: "com.example.ferry") : nil,
            googlePlay: googlePlay ? GooglePlayLink(connectionId: account, packageName: "com.example.ferry") : nil,
            metrics: metrics
        )
    }

    static func object(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    // MARK: Arguments

    @Test func refusesWhatTheProtocolDoesNotAllow() {
        #expect(Self.refusal("no_such_tool")?.contains("metric_daily") == true, "lists the tools")
        #expect(Self.refusal("metric_daily")?.contains("\"metric\" is required") == true)
        #expect(Self.refusal("metric_daily", #"{"metric":"sessions"}"#)?.contains("must be one of") == true)
        #expect(Self.refusal("metric_window", #"{"metric":"event"}"#)?.contains("needs \"event\"") == true)
        #expect(Self.refusal("metric_daily", #"{"metric":"new_users","from":"2026-02-30"}"#)?.contains("YYYY-MM-DD") == true)
        #expect(Self.refusal("metric_daily", #"{"metric":"new_users","from":"2026-1-05"}"#) != nil)
        #expect(Self.refusal("metric_daily", #"{"metric":"new_users","from":"2026-11-10","to":"2026-11-01"}"#)?.contains("after") == true)
        #expect(Self.refusal("metric_daily", #"{"metric":"revenue","breakdown":"product"}"#) != nil, "product is for metric_window")
        #expect(Self.refusal("metric_window", #"{"metric":"active_users","breakdown":"product"}"#) != nil, "and only for money")
        #expect(Self.refusal("metric_window", #"{"metric":"orders","breakdown":"product"}"#) == nil)
        #expect(Self.refusal("metric_window", #"{"metric":"new_users","window":"custom","from":"2026-11-01"}"#)?.contains("needs \"from\" and \"to\"") == true)
        #expect(Self.refusal("funnel", #"{"steps":["signup"]}"#) != nil)
        #expect(Self.refusal("funnel", #"{"steps":["a","b","c","d","e"]}"#) != nil)
        #expect(Self.refusal("reviews", #"{"stars":[0,5]}"#) != nil)
        #expect(Self.refusal("events", #"{"days":"many"}"#) != nil)
        #expect(Self.refusal("events", #"{"project":""}"#) != nil)
    }

    @Test func readsArgumentsLenientlyWherePlain() throws {
        #expect(try Self.read(EventsTool(), #"{"days":90}"#) == .init(days: 30), "clamped")
        #expect(try Self.read(EventsTool(), #"{"days":"3"}"#) == .init(days: 3), "a number sent as text")
        #expect(try Self.read(RetentionTool(), #"{"weeks":2}"#) == .init(weeks: 4))
        #expect(try Self.read(ReviewsTool(), #"{"stars":1,"limit":100,"store":"Google_Play"}"#) == .init(store: .googlePlay, stars: [1], days: 30, limit: 40))
        #expect(try Self.read(TrafficSourcesTool()) == .init(range: AskRange(), breakdown: .referringDomain))
        #expect(try Self.read(FunnelTool(), #"{"steps":["a","b"],"by":"none","windowDays":60}"#) == .init(steps: ["a", "b"], range: AskRange(), windowDays: 30, byWeek: false))
        let json = #"{"metric":"event","event":"note_created","count":"times","platform":"ios","project":"5F2C9A1E"}"#
        #expect(try Self.read(MetricDailyTool(), json) == .init(measure: AskMeasure(.event, event: "note_created", people: false), range: AskRange(), breakdown: .none, platform: "ios"))
        #expect(try AskTools.check(Self.call("metric_daily", json)).project == "5F2C9A1E")
        // A window defaults to the last 7 days, or to the range given.
        #expect(try Self.read(MetricWindowTool(), #"{"metric":"new_users"}"#) == .init(measure: AskMeasure(.newUsers), window: .last7, range: AskRange(), breakdown: .none, platform: nil))
        let custom = try Self.read(MetricWindowTool(), #"{"metric":"new_users","from":"2026-11-01","to":"2026-11-07"}"#)
        #expect(custom == .init(measure: AskMeasure(.newUsers), window: .custom, range: AskRange(from: AskDay("2026-11-01"), to: AskDay("2026-11-07")), breakdown: .none, platform: nil))
    }

    @Test func settlesRangesOnTheProjectsClock() throws {
        let zone = TimeZone(identifier: "UTC")!
        let recent = try AskSpan.resolve(AskRange(), defaultDays: 14, now: Self.now, zone: zone)
        #expect(recent.first.description == "2026-11-07" && recent.last.description == "2026-11-20" && recent.days == 14)
        #expect(recent.partialDay?.description == "2026-11-20", "today is not over")
        #expect(recent.start == ISO8601.parse("2026-11-07T00:00:00Z") && recent.end == ISO8601.parse("2026-11-21T00:00:00Z"))

        let past = try AskSpan.resolve(AskRange(from: AskDay("2026-11-01"), to: AskDay("2026-11-05")), defaultDays: 14, now: Self.now, zone: zone)
        #expect(past.days == 5 && past.partialDay == nil)
        let held = try AskSpan.resolve(AskRange(from: AskDay("2026-11-18"), to: AskDay("2027-01-01")), defaultDays: 14, now: Self.now, zone: zone)
        #expect(held.last.description == "2026-11-20", "held at today")

        #expect(throws: ToolInvalid.self) { try AskSpan.resolve(AskRange(from: AskDay("2026-11-21")), defaultDays: 7, now: Self.now, zone: zone) }
        #expect(throws: ToolInvalid.self) { try AskSpan.resolve(AskRange(from: AskDay("2026-08-01")), defaultDays: 7, now: Self.now, zone: zone) }
        #expect(try AskSpan.resolve(AskRange(from: AskDay("2026-08-21")), defaultDays: 7, now: Self.now, zone: zone).days == 92)

        // In Shanghai it is already 09:30 on the 20th; in Los Angeles still the 19th.
        let shanghai = try AskSpan.resolve(AskRange(), defaultDays: 1, now: Self.now, zone: TimeZone(identifier: "Asia/Shanghai")!)
        #expect(shanghai.first.description == "2026-11-20" && shanghai.start == ISO8601.parse("2026-11-19T16:00:00Z"))
        let losAngeles = try AskSpan.resolve(AskRange(), defaultDays: 1, now: Self.now, zone: TimeZone(identifier: "America/Los_Angeles")!)
        #expect(losAngeles.first.description == "2026-11-19")
    }

    @Test func setsEachWindowAgainstTheOneBefore() throws {
        func pair(_ window: AskWindow, _ range: AskRange = AskRange(), now: Date = Self.now) throws -> (String, String, Bool) {
            let pair = try AskWindowPair.resolve(window, range: range, clock: ProjectClock(now: now, timeZoneIdentifier: "UTC"))
            return ("\(pair.current.first)…\(pair.current.last)", "\(pair.previous.first)…\(pair.previous.last)", pair.sameTime)
        }
        #expect(try pair(.today) == ("2026-11-20…2026-11-20", "2026-11-19…2026-11-19", true))
        let today = try AskWindowPair.resolve(.today, range: AskRange(), clock: Self.clock)
        #expect(today.current.end == Self.now && today.previous.end == Self.clock.sameTimeYesterday, "up to the same time")
        #expect(try pair(.yesterday) == ("2026-11-19…2026-11-19", "2026-11-18…2026-11-18", false))
        #expect(try pair(.last7) == ("2026-11-14…2026-11-20", "2026-11-07…2026-11-13", false))
        #expect(try pair(.last28) == ("2026-10-24…2026-11-20", "2026-09-26…2026-10-23", false))
        #expect(try pair(.thisMonth) == ("2026-11-01…2026-11-20", "2026-10-01…2026-10-20", false))
        #expect(try pair(.lastMonth) == ("2026-10-01…2026-10-31", "2026-09-01…2026-09-30", false))
        #expect(try pair(.custom, AskRange(from: AskDay("2026-11-01"), to: AskDay("2026-11-10"))) == ("2026-11-01…2026-11-10", "2026-10-22…2026-10-31", false))
        // The 31st against a month of 28 days: all of February.
        #expect(try pair(.thisMonth, now: ISO8601.parse("2026-03-31T12:00:00Z")!) == ("2026-03-01…2026-03-31", "2026-02-01…2026-02-28", false))
    }

    // MARK: Queries

    static let settings = MetricSettings(newUsers: .event("user_signed_up"), revenue: .posthogEvent(event: "purchase", valueProperty: "value"), surfaces: LiveProviderTests.surfaces)

    static func span(_ from: String, _ to: String) throws -> AskSpan {
        try AskSpan.resolve(AskRange(from: AskDay(from), to: AskDay(to)), defaultDays: 7, now: now, zone: TimeZone(identifier: "UTC")!)
    }

    @Test func countsDailyLikeTheCard() throws {
        let span = try Self.span("2026-11-14", "2026-11-20")
        let scope = PeopleScope(Self.settings)
        let active = try #require(AskQueries.scan(AskMeasure(.activeUsers), settings: Self.settings))
        let sql = AskQueries.daily(active, settings: Self.settings, span: span, breakdown: .none, platform: nil, clock: Self.clock)
        #expect(sql.contains("uniqExact(\(scope.unit)) AS value"))
        #expect(sql.contains(try #require(scope.activeFilter)), "the card's surfaces")
        #expect(sql.contains("timestamp >= \(PostHogQueries.at(span.start)) AND timestamp < \(PostHogQueries.at(span.end))"))
        #expect(sql.contains("toTimeZone(timestamp, \(PostHogQueries.literal(Self.clock.timeZone.identifier)))"), "days in the project's zone")
        #expect(sql.hasSuffix("GROUP BY day ORDER BY day LIMIT 93"))

        let split = AskQueries.daily(active, settings: Self.settings, span: span, breakdown: .appVersion, platform: "android", clock: Self.clock)
        #expect(split.contains("properties.$app_version") && split.contains("GROUP BY ROLLUP(day, b)"))
        #expect(split.contains("position <= 9") && !split.contains("'(other)'"), "one extra signals more, never sum people")
        let sends = try #require(AskQueries.scan(AskMeasure(.event, event: "sent", people: false), settings: Self.settings))
        let events = AskQueries.daily(sends, settings: Self.settings, span: span, breakdown: .appVersion, platform: nil, clock: Self.clock)
        #expect(events.contains("position <= 8, b, '(other)'"), "the top 8, the rest added up")
        #expect(split.contains("= 'android'"), "one platform")
        #expect(split.contains(AskQueries.named(scope.platform)))
        #expect(split.hasSuffix("LIMIT 930"))

        let signups = try #require(AskQueries.scan(AskMeasure(.newUsers), settings: Self.settings))
        let new = AskQueries.daily(signups, settings: Self.settings, span: span, breakdown: .platform, platform: nil, clock: Self.clock)
        #expect(new.contains("uniqExact(person_id)") && new.contains("event = 'user_signed_up'"))
        #expect(!new.contains(try #require(scope.filter)), "a signup counts from any surface")

        let revenue = try #require(AskQueries.scan(AskMeasure(.revenue), settings: Self.settings))
        #expect(revenue.value.plain == "if(countIf(isNull(toFloat(properties['value']))) > 0, NULL, sum(toFloat(properties['value'])))")
        #expect(revenue.filter == "event = 'purchase'")
        #expect(AskQueries.scan(AskMeasure(.revenue), settings: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat)) == nil, "RevenueCat's revenue is not in PostHog")
        let times = try #require(AskQueries.scan(AskMeasure(.event, event: "it's", people: false), settings: Self.settings))
        #expect(times.value.plain == "count()" && times.filter == #"event = 'it\'s'"#, "quoted")
    }

    @Test func countsFirstSeenPeopleFromTheirFirstUse() throws {
        let settings = MetricSettings(newUsers: .firstSeen, revenue: .none, surfaces: LiveProviderTests.surfaces)
        let scope = PeopleScope(settings)
        let span = try Self.span("2026-11-14", "2026-11-20")
        let scan = try #require(AskQueries.scan(AskMeasure(.newUsers), settings: settings))
        let sql = AskQueries.daily(scan, settings: settings, span: span, breakdown: .country, platform: "ios", clock: Self.clock)
        #expect(sql.contains("min(timestamp) AS first"))
        #expect(sql.contains("timestamp >= \(PostHogQueries.at(scope.lookback(from: span.start)))"), "unseen for the card's lookback")
        #expect(sql.contains("GROUP BY \(scope.unit))"))
        #expect(sql.contains("argMin(\(AskQueries.named("properties.$geoip_country_code")), timestamp) AS dim"))
        #expect(sql.contains("p = 'ios'"), "the platform of their first event")
        #expect(sql.contains("first >= \(PostHogQueries.at(span.start)) AND first < \(PostHogQueries.at(span.end))"))
    }

    @Test func readsAWindowAndTheOneBeforeInOneScan() throws {
        let pair = try AskWindowPair.resolve(.last7, range: AskRange(), clock: Self.clock)
        let active = try #require(AskQueries.scan(AskMeasure(.activeUsers), settings: Self.settings))
        let unit = PeopleScope(Self.settings).unit
        let sql = AskQueries.window(active, settings: Self.settings, pair: pair, breakdown: .none, platform: nil)
        #expect(sql.contains("uniqExactIf(\(unit), timestamp >= \(PostHogQueries.at(pair.current.start)) AND timestamp < \(PostHogQueries.at(pair.current.end))) AS current"))
        #expect(sql.contains("uniqExactIf(\(unit), timestamp >= \(PostHogQueries.at(pair.previous.start)) AND timestamp < \(PostHogQueries.at(pair.previous.end))) AS previous"))
        #expect(sql.contains("timestamp >= \(PostHogQueries.at(pair.previous.start)) AND timestamp < \(PostHogQueries.at(pair.current.end))"), "only the two windows")
        #expect(!sql.contains("LIMIT"), "one row")

        // This month so far against the same days of the last: the days in between are not read.
        let month = try AskWindowPair.resolve(.thisMonth, range: AskRange(), clock: Self.clock)
        let pageviews = AskQueries.window(try #require(AskQueries.scan(AskMeasure(.pageviews), settings: Self.settings)), settings: Self.settings, pair: month, breakdown: .none, platform: nil)
        #expect(pageviews.contains("WHERE (timestamp >= \(PostHogQueries.at(month.previous.start)) AND timestamp < \(PostHogQueries.at(month.previous.end)) OR timestamp >= \(PostHogQueries.at(month.current.start))"))
        // Asked visits count what the card counts: sessions, and views sent without one.
        #expect(pageviews.contains("uniqExactIf(\(PostHogTraffic.visitKey), "))
        #expect(!pageviews.contains("countIf("))

        let product = AskQueries.window(try #require(AskQueries.scan(AskMeasure(.revenue), settings: Self.settings)), settings: Self.settings, pair: pair, breakdown: .product, platform: nil)
        #expect(product.contains("sumIf(toFloat(properties['value'])"))
        #expect(product.contains("properties['product_name']") && product.contains("properties['plan_tier']"))
        #expect(product.hasSuffix("GROUP BY ROLLUP(b) ORDER BY b = '' DESC, current DESC, previous DESC, b LIMIT 17"))
    }

    /// A project with surfaces names its platforms by surface; "ios" and "android" keep what any app sent from that
    /// system, and a name it has none for is refused rather than read as nobody.
    @Test func keepsASystemAcrossAppSDKs() throws {
        var settings = MetricSettings(newUsers: .event("user_signed_up"), revenue: .none)
        settings.surfaces = [
            ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil)),
            ProjectSurface(id: "lib:posthog-react-native", rule: .app(library: "posthog-react-native", systems: [])),
            ProjectSurface(id: "lib:posthog-ios", rule: .app(library: "posthog-ios", systems: []))
        ]
        let active = try #require(AskQueries.scan(AskMeasure(.activeUsers), settings: settings))
        let span = try Self.span("2026-10-01", "2026-10-07")
        let ios = AskQueries.daily(active, settings: settings, span: span, breakdown: .none, platform: "ios", clock: Self.clock)
        #expect(ios.contains(PostHogQueries.condition(.app(library: nil, systems: ["iOS", "iPadOS"]))) && ios.contains("= 'ios'"))
        let native = AskQueries.daily(active, settings: settings, span: span, breakdown: .none, platform: "lib:posthog-ios", clock: Self.clock)
        #expect(!native.contains("'iPadOS'"), "a surface is its own platform")
        #expect(AskQueries.events(days: 7, clock: Self.clock, platform: "Android", settings: settings).contains("'Android'"))

        #expect(throws: Never.self) { try AskQueries.check(platform: "lib:posthog-ios", settings: settings) }
        #expect(throws: Never.self) { try AskQueries.check(platform: "iOS", settings: settings) }
        #expect(throws: Never.self) { try AskQueries.check(platform: "anything", settings: MetricSettings(newUsers: .firstSeen, revenue: .none)) }
        let refused = #expect(throws: ToolInvalid.self) { try AskQueries.check(platform: "extension", settings: settings) }
        #expect(refused?.detail.contains("lib:posthog-react-native") == true)
    }

    @Test func keepsCohortAdmissionAndReturnPredicatesIndependent() throws {
        #expect(Self.refusal("retention", #"{"return_platform":"app:mobile"}"#)?.contains("return action") == true)
        #expect(Self.refusal("retention", #"{"use_activity":true,"return_platform":"app:mobile"}"#) == nil)
        #expect(Self.refusal("retention", #"{"use_activity":true,"returning":"lesson_done"}"#) != nil)
        #expect(AskQueries.systems("app:mobile", settings: Self.settings) == ["iOS", "iPadOS", "Android"])
        let admission = AskFilter(property: "channel", op: .equals, value: .text("partner"))
        let lesson = AskFilter(property: "mode", op: .equals, value: .text("guided"))
        let args = RetentionTool.Arguments(weeks: 4, byDay: true, start: "course_joined", returning: "lesson_done",
                                          returnPlatform: "app:android", startFilters: [admission], returnFilters: [lesson])
        let span = try Self.span("2026-10-08", "2026-10-13")
        let sql = AskQueries.retention(settings: Self.settings, span: span, mode: 1, clock: Self.clock, arguments: args)
        let entry = try #require(sql.components(separatedBy: "minIf(").last?.components(separatedBy: ") AS d0,").first)
        let back = try #require(sql.components(separatedBy: "groupUniqArrayIf(").last?.components(separatedBy: ") AS days").first)
        #expect(entry.contains("course_joined") && entry.contains("partner") && !entry.contains("Android") && !entry.contains("guided"))
        #expect(back.contains("lesson_done") && back.contains("guided") && back.contains("Android") && !back.contains("partner"))
        #expect(sql.contains("d0 >= toDate('2026-10-08') AND d0 <= toDate('2026-10-13')"))
        #expect(span.cohortWeeks(mondays: true, zone: Self.clock.timeZone).map(\.description) == ["2026-10-05", "2026-10-12"])
        #expect(sql.contains("timestamp < \(PostHogQueries.at(span.last.adding(days: 31, in: Self.clock.timeZone).start(in: Self.clock.timeZone)))"))
        let unconfigured = MetricSettings(newUsers: .firstSeen, revenue: .none)
        #expect(throws: ToolInvalid.self) { try RetentionTool.Arguments(weeks: 4, startFilters: [admission]).check(unconfigured) }
        #expect(throws: ToolInvalid.self) { try RetentionTool.Arguments(weeks: 4, returnFilters: [lesson]).check(unconfigured) }
    }

    @Test func boundsTheOtherQueries() throws {
        let events = AskQueries.events(days: 7, clock: Self.clock)
        #expect(events.contains("timestamp >= \(PostHogQueries.at(Self.clock.historyStart(days: 7)))"))
        #expect(events.contains("event NOT IN (") && events.hasSuffix("LIMIT 60"))
        let searched = AskQueries.events(days: 7, clock: Self.clock, search: ["purchase", "it's"], platform: "ios", settings: Self.settings)
        #expect(searched.contains("(positionCaseInsensitiveUTF8(event, 'purchase') > 0 OR positionCaseInsensitiveUTF8(event, \(PostHogQueries.literal("it's"))) > 0)"))
        #expect(searched.contains(" = 'ios'") && searched.hasSuffix("LIMIT 60"))

        let firstWeek = LiveProvider.weekStarts(8, mondays: true, clock: Self.clock)[0]
        #expect(firstWeek == ISO8601.parse("2026-09-28T00:00:00Z"), "8 Mondays back, this week's last")
        let cohort = try RetentionTool.Arguments(weeks: 8).dates(clock: Self.clock, mondays: true)
        let retention = AskQueries.retention(settings: Self.settings, span: cohort, mode: 1, clock: Self.clock, arguments: .init(weeks: 8))
        let zone = PostHogQueries.literal(Self.clock.timeZone.identifier)
        #expect(retention.contains("minIf(toDate(toTimeZone(timestamp, \(zone))), event = 'user_signed_up') AS d0"), "cohorts by the new-user event")
        #expect(retention.contains("toStartOfWeek(d0, 1) AS w0") && retention.contains("ARRAY JOIN laters AS later"))
        #expect(retention.contains("timestamp >= \(PostHogQueries.at(firstWeek))") && retention.contains("HAVING d0 >= toDate('2026-09-28')"))
        #expect(retention.hasSuffix("LIMIT 200"))
        let firstSeen = AskQueries.retention(settings: MetricSettings(newUsers: .firstSeen, revenue: .none), span: cohort, mode: 0, clock: Self.clock, arguments: .init(weeks: 8))
        #expect(firstSeen.contains("toStartOfWeek(d0, 0)") && firstSeen.contains("SELECT person_id AS u"))
        let lookback = PeopleScope(MetricSettings(newUsers: .firstSeen, revenue: .none)).lookback(from: firstWeek)
        #expect(firstSeen.contains("WHERE timestamp >= \(PostHogQueries.at(lookback))"), "unseen in the lookback before")
        let onPlatform = AskQueries.retention(settings: Self.settings, span: cohort, mode: 1, clock: Self.clock, arguments: .init(weeks: 8, platform: "ios"))
        #expect(!onPlatform.contains("user_signed_up") && onPlatform.contains(" = 'ios'"), "new to the platform, not a signup sent from a server")
        // By day, one platform, an install event and a returning event.
        let byDay = AskQueries.retention(settings: Self.settings, span: cohort, mode: 1, clock: Self.clock, arguments: .init(weeks: 8, byDay: true,
                                         platform: "ios", start: "Application Installed", returning: "Application Opened"))
        #expect(byDay.contains("minIf(toDate(toTimeZone(timestamp, \(zone))), (event = 'Application Installed') AND"))
        #expect(byDay.contains("groupUniqArrayIf(toDate(toTimeZone(timestamp, \(zone))), (event = 'Application Opened') AND"))
        #expect(byDay.contains(" = 'ios'") && byDay.contains("ARRAY JOIN [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 30] AS k"))
        #expect(byDay.contains("addDays(d0, k) < toDate('\(Self.clock.dayKey(Self.clock.todayStart))')") && byDay.hasSuffix("LIMIT 240"))

        // Engagement: whole days to yesterday, per platform with the total read again, kept to one platform alone.
        let week = try EngagementTool.span(AskRange(), now: Self.now, zone: Self.clock.timeZone)
        #expect(week.days == 7 && week.partialDay == nil && week.end == Self.clock.todayStart)
        #expect(throws: ToolInvalid.self) { try EngagementTool.span(AskRange(from: AskDay("2026-09-01")), now: Self.now, zone: Self.clock.timeZone) }
        let engagement = AskQueries.engagement(settings: Self.settings, span: week, platform: nil, clock: Self.clock)
        #expect(engagement.contains("dateDiff('second', min(timestamp), max(timestamp)) AS seconds") && engagement.contains(" ARRAY JOIN [0, 1] AS total GROUP BY q, total, u, d"))
        #expect(engagement.contains("quantile(0.5)(minutes) AS median") && engagement.hasSuffix("LIMIT 30"))
        let oneEngagement = AskQueries.engagement(settings: Self.settings, span: week, platform: "ios", clock: Self.clock)
        #expect(!oneEngagement.contains("ARRAY JOIN") && oneEngagement.contains(" = 'ios'") && oneEngagement.contains("p AS q, 0 AS total"))
        // An activity event marks the days that count; the minutes still run over every event of the session.
        var active = Self.settings
        active.activityEvent = "message_sent"
        let activeEngagement = AskQueries.engagement(settings: active, span: week, platform: nil, clock: Self.clock)
        #expect(activeEngagement.contains("max(event = 'message_sent') AS counted") && activeEngagement.contains("HAVING max(counted) = 1"))
        #expect(!activeEngagement.contains("AND event = 'message_sent'"))
        let rows = [["", 1, 70, 20, 150, 9.5, 2.1, 30.0, 14], ["ios", 0, 40, 12, 90, 12.0, 3.0, 35.0, 6], ["", 0, 3, 2, 3, 1.0, 0.5, 2.0, 2]]
            .map { $0.map { value -> JSONValue in
                if let text = value as? String { return .string(text) }
                if let whole = value as? Int { return .number(Double(whole)) }
                return .number(value as! Double)
            } }
        let parsed = rows.compactMap(AskOutput.Engagement.init)
        #expect(parsed.map(\.total) == [true, false, false] && parsed[1].platform == "ios" && parsed[1].short == 6)

        let span = try Self.span("2026-11-01", "2026-11-07")
        let funnel = AskQueries.funnel(steps: ["paywall_viewed", "purchase"], span: span, windowDays: 7, mode: 1, clock: Self.clock, settings: Self.project().metrics)
        #expect(funnel.contains("windowFunnel(604800)(toDateTime(timestamp), event = 'paywall_viewed' AND timestamp < \(PostHogQueries.at(span.end)), event = 'purchase')"))
        #expect(funnel.contains("event IN ('paywall_viewed', 'purchase')"))
        let until = span.end.addingTimeInterval(7 * 86_400)
        #expect(funnel.contains("timestamp >= \(PostHogQueries.at(span.start)) AND timestamp < \(PostHogQueries.at(until))"), "later steps up to a week on")
        #expect(funnel.contains("countIf(level >= 2) AS step2") && funnel.hasSuffix("LIMIT 20"))
        let recent = AskQueries.funnel(steps: ["a", "b"], span: try Self.span("2026-11-14", "2026-11-20"), windowDays: 7, mode: 1,
                                       clock: Self.clock, settings: Self.project().metrics)
        #expect(recent.contains("timestamp < \(PostHogQueries.at(Self.clock.now)) AND event IN"), "exclude future events on a partial day")

        for (breakdown, property) in [(AskTrafficBreakdown.referringDomain, "properties.$referring_domain"), (.utmSource, "properties.utm_source"), (.country, "properties.$geoip_country_code")] {
            let traffic = AskQueries.traffic(breakdown, span: span)
            #expect(traffic.contains(property))
            #expect(traffic.contains("event = '$pageview'") && traffic.contains("= 'web'"), "web pages only")
            #expect(traffic.hasSuffix("LIMIT 17"))
        }
    }

    // MARK: Output

    @Test func writesCompactDeterministicJSON() throws {
        let json = AskJSON.obj([
            "b": .number(2, digits: 0), "a": .amount(1.005), "c": .percent(0.38254), "d": .number(12.50, digits: 2),
            "e": .string("He said \"hi\"\n\u{1}"), "f": nil, "g": [true, .null], "h": .number(-0.0001, digits: 0), "i": .number(.nan, digits: 1)
        ])
        #expect(json.text == #"{"b":2,"a":1,"c":38.3,"d":12.5,"e":"He said \"hi\"\n\u0001","g":[true,null],"h":0,"i":null}"#)
        #expect(try Self.object(json.text)["e"] as? String == "He said \"hi\"\n\u{1}", "valid JSON")
        #expect(AskJSON.change(58, from: 94) == .percent(58.0 / 94 - 1))
        #expect(AskJSON.change(5, from: 0) == nil)
    }

    @Test func cutsLongResultsToTheLimit() throws {
        let rows = (0..<5_000).map { AskJSON.array([.string("2026-11-\($0)"), .int($0)]) }
        let json = AskJSON.obj(["project": "5f2c9a1e", "columns": ["day", "value"], "rows": .array(rows)])
        let text = json.fitted()
        #expect(text.utf16.count <= AskToolResult.maxOutput)
        let object = try Self.object(text)
        #expect(object["truncated"] as? Bool == true)
        let kept = try #require(object["rows"] as? [[Any]])
        #expect(kept.count > 1_000 && kept.count < 5_000, "as many rows as fit, the first ones")
        #expect(kept.first?.first as? String == "2026-11-0")
        #expect(AskJSON.obj(["rows": .array(Array(rows.prefix(3)))]).fitted() == #"{"rows":[["2026-11-0",0],["2026-11-1",1],["2026-11-2",2]]}"#, "short results untouched")
        #expect(json.fitted(to: 40) == AskJSON.tooLarge)
        #expect(AskJSON.obj(["text": .string(String(repeating: "x", count: 30_000))]).fitted() == AskJSON.tooLarge)
    }

    /// Text as the tests' language shows it (the source is Chinese; any other language reads its translation).
    static func local(_ text: String.LocalizationValue) -> String { String(localized: text, bundle: .module) }

    // MARK: Running

    static func run(_ call: AskToolCall, _ projects: [Project], outcome: AskOutcome = AskOutcome(json: .obj(["ok": true]))) async -> AskToolResult {
        await AskRun.result(call, projects: projects) { _, _ in outcome }
    }

    @Test func findsTheProjectByItsShortId() async throws {
        let ferry = Self.project()
        let atlas = Self.project(name: "Quiet Atlas", id: UUID(uuidString: "0A7B3C11-0000-4000-8000-000000000002")!)
        #expect(AskRun.id(of: ferry) == "00000001")

        let found = await Self.run(Self.call("events", #"{"project":" 00000001 "}"#), [ferry, atlas])
        #expect(found.output == #"{"ok":true}"# && found.projectId == ferry.id)
        #expect(found.title == "Pocket Ferry · " + Self.local("近 \(7) 天的事件"), "named when several projects are in scope")
        #expect(found.source == .posthog)

        let only = await Self.run(Self.call("events"), [ferry])
        #expect(only.projectId == ferry.id && only.title == Self.local("近 \(7) 天的事件"), "the only project in scope")

        let unknown = await Self.run(Self.call("events", #"{"project":"deadbeef"}"#), [ferry, atlas])
        #expect(unknown.output == #"{"error":"invalid","detail":"Unknown project \"deadbeef\".","projects":["00000001","00000002"]}"#)
        #expect(unknown.projectId == nil)
        let unnamed = await Self.run(Self.call("events"), [ferry, atlas])
        #expect(try Self.object(unnamed.output)["detail"] as? String == "Say which project.")

        let refused = await Self.run(Self.call("metric_window", #"{"metric":"visits"}"#), [ferry])
        #expect(try Self.object(refused.output)["error"] as? String == "invalid")
        #expect(refused.title == "metric_window", "a call that cannot be read keeps its name")
    }

    @Test func saysWhatIsNotConnected() async throws {
        let bare = Self.project(posthog: false)
        let demo = AskDemo(world: Self.world)
        let platforms: [String: ConnectorID] = ["posthog": .posthog, "revenuecat": .revenueCat, "app_store": .appStore, "google_play": .googlePlay]
        for (call, source) in [
            (Self.call("metric_daily", #"{"metric":"active_users"}"#), "posthog"), (Self.call("events"), "posthog"),
            (Self.call("retention"), "posthog"), (Self.call("funnel", #"{"steps":["a","b"]}"#), "posthog"),
            (Self.call("traffic_sources"), "posthog"), (Self.call("revenue"), "revenuecat"), (Self.call("reviews"), "app_store"),
            (Self.call("reviews", #"{"store":"google_play"}"#), "google_play")
        ] {
            let result = await AskRun.result(call, projects: [bare]) { checked, project in checked.demo(project, demo, RefreshCache()) }
            let object = try Self.object(result.output)
            #expect(object["error"] as? String == "not_available", "\(call.name)")
            #expect(object["source"] as? String == source, "\(call.name)")
            #expect(result.detail == platforms[source].map { Self.local("没有连接 \($0.displayName)") })
        }
        // Revenue counted by RevenueCat is not a PostHog metric: the model is sent to the revenue tool.
        let counted = Self.project(revenueCat: true, metrics: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat))
        let revenue = await AskRun.result(Self.call("metric_window", #"{"metric":"revenue"}"#), projects: [counted]) { checked, project in
            checked.demo(project, demo, RefreshCache())
        }
        #expect(try Self.object(revenue.output)["detail"] as? String == "This project counts revenue with RevenueCat, not a PostHog event: use revenue.")
        #expect(revenue.detail == nil, "PostHog is connected: the step does not say otherwise")

        // Revenue nobody counts points at the project's own payment events, never at one service to connect.
        let uncounted = await AskRun.result(Self.call("metric_window", #"{"metric":"revenue"}"#), projects: [Self.project()]) { checked, project in
            checked.demo(project, demo, RefreshCache())
        }
        let detail = try #require(try Self.object(uncounted.output)["detail"] as? String)
        #expect(detail.contains("events search") && !detail.contains("RevenueCat"))
        #expect(uncounted.detail == Self.local("没设收入口径") && uncounted.source == .posthog)
    }

    @Test func turnsSourceErrorsIntoSignInOrFailed() throws {
        let signIn = AskRun.failed(.posthog, SourceError.unauthorized(.posthog), query: "SELECT 1")
        #expect(signIn.json["error"] == "sign_in" && signIn.json["source"] == "posthog")
        #expect(signIn.failure?.kind?.needsSignIn == true && signIn.query == "SELECT 1")
        #expect(signIn.detail == Self.local("\(ConnectorID.posthog.displayName) 要重新登录"))
        let failed = AskRun.failed(.revenueCat, SourceError.http(.revenueCat, 503, "down"))
        #expect(failed.json["error"] == "failed" && failed.failure?.kind?.needsSignIn != true)
        #expect(failed.detail == Self.local("\(ConnectorID.revenueCat.displayName) 没读到"))
    }

    // MARK: Titles

    @Test func titlesEachStepInTheMetricsOwnWords() {
        let ferry = Self.project(appStore: true)
        func title(_ name: String, _ json: String = "{}") -> String { Self.call(name, json).title(in: [ferry]) }
        let local = Self.local
        let new = local("新增"), active = local("活跃")
        let week = local("\(7) 日\(new)")
        #expect(title("metric_window", #"{"metric":"new_users","window":"last_7_days"}"#) == local("\(week)，对比上 \(7) 天"))
        #expect(title("metric_window", #"{"metric":"active_users","window":"today"}"#) == local("\(local("今日\(active)"))，对比昨天此时"))
        #expect(title("metric_window", #"{"metric":"active_users","window":"this_month"}"#) == local("\(local("本月\(active)"))，对比上月同期"))
        #expect(title("metric_window", #"{"metric":"new_users","from":"2026-11-01","to":"2026-11-10"}"#) == local("\(local("\(MetricTitle.day(AskDay("2026-11-01")!))–\(MetricTitle.day(AskDay("2026-11-10")!)) \(new)"))，对比上 \(10) 天"))
        #expect(title("metric_window", #"{"metric":"new_users","breakdown":"platform"}"#) == local("\(week)，按平台拆"))
        #expect(title("metric_daily", #"{"metric":"new_users","breakdown":"app_version","platform":"android"}"#) == local("\(local("\("Android") \(local("每天\(new)"))"))，按版本拆"))
        #expect(title("metric_daily", #"{"metric":"event","event":"purchase","count":"times"}"#) == local("每天\(local("\("purchase") 次数"))"))
        #expect(title("retention") == local("近 \(8) 周的留存"))
        #expect(title("funnel", #"{"steps":["paywall_viewed","purchase"]}"#) == local("\("paywall_viewed") 到 \("purchase") 的转化"))
        #expect(title("traffic_sources", #"{"breakdown":"utm_source"}"#) == local("访客的 UTM 来源"))
        #expect(title("revenue") == local("RevenueCat 收入和订阅"))
        #expect(title("revenue", #"{"chart":"mrr"}"#) == local("RevenueCat 每天的 MRR"))
        #expect(title("reviews", #"{"stars":[1,2],"days":7}"#) == local("近 \(7) 天的差评"))
        #expect(title("reviews", #"{"stars":[5]}"#) == local("近 \(30) 天的好评"))
        #expect(Self.call("reviews").source(in: [ferry]) == .appStore, "the only store connected")
        #expect(Self.call("revenue").source(in: [ferry]) == .revenueCat)
    }

    // MARK: Reviews

    @Test func partialSearchResultsKeepTheirFiltersVisible() throws {
        let project = Self.project(appStore: true)
        let filters = try ReviewFilters(ToolArguments(["search": "slow"]))
        let review = AskReviews.run(project: project, store: .appStore, stars: [], days: 7, limit: 1,
                                    filters: filters, cache: RefreshCache(), now: Self.now)
        #expect(review.json["searchScope"] != nil)
        let span = try Self.span("2026-11-11", "2026-11-17")
        let scoped = try Self.read(EventsTool(), #"{"platform":"app:ios","search":["ordered"]}"#)
        let all = try Self.read(EventsTool(), #"{"search":["ordered"]}"#)
        #expect(AskOutput.events([], scoped, project: project, span: span, query: nil).json["senderScope"] != nil)
        #expect(AskOutput.events([], all, project: project, span: span, query: nil).json["senderScope"] == nil)
        #expect(Self.refusal("metric_daily", #"{"metric":"app_version"}"#)?.contains("breakdown=app_version") == true)
    }

    @Test func reviewsFilterBeforeLimitingAndKeepUnknownsSeparate() throws {
        let project = Self.project(appStore: true)
        func row(_ id: String, country: String, offset: Int) -> Review {
            Review(storeId: id, platform: .appStore, projectId: project.id, rating: 1, body: "This application crashes on every launch.",
                   territory: country, createdAt: Self.now.addingTimeInterval(TimeInterval(offset)), appVersion: "2.0")
        }
        let target = row("target", country: "POL", offset: -100)
        var unknown = target
        unknown.storeId = "unknown"
        unknown.keyless = true
        let newer = (0..<45).map { row("other-\($0)", country: "USA", offset: -$0) }
        let cache = RefreshCache(reviews: [project.id: newer + [unknown, target]], setAside: [target.id])
        func read(_ reply: String) throws -> JSONValue {
            let args = try ReviewFilters(ToolArguments(["territory": "PL", "version": "2.0", "language": "en", "reply": .string(reply)]))
            let result = AskReviews.run(project: project, store: .appStore, stars: [1], days: 30, limit: 1, filters: args, cache: cache, now: Self.now)
            return try #require(JSONValue.parse(result.json.text))
        }
        let unread = try read("unanswered")
        #expect(unread["held"]?["matching"] == 1 && unread["held"]?["unknownMatch"] == 1)
        #expect(unread["reviews"]?.items?.first?["territory"] == "POL")
        #expect(try read("waiting")["held"]?["matching"] == 0)
        #expect(try read("unknown")["held"]?["matching"] == 1)
    }

    @Test func unsupportedArgumentsFailBeforeReading() {
        for (tool, json) in [("reviews", #"{"assignee":"me"}"#), ("stripe_subscriptions", #"{"state":"past_due"}"#),
                             ("issues", #"{"scope":"mine","author":"me"}"#)] {
            #expect(Self.refusal(tool, json)?.contains("Unsupported argument") == true)
        }
        #expect(Self.refusal("reviews", #"{"territory":"not-a-country"}"#) != nil)
        #expect(Self.refusal("stripe_subscriptions", #"{"status":"past-due"}"#) != nil)
        #expect(Self.refusal("issues", #"{"scope":"review_requested","source":"linear"}"#) != nil)
    }

    @Test func readsOnlyTheReviewsThePhoneKeeps() throws {
        let ferry = Self.project(appStore: true, googlePlay: true)
        let long = String(repeating: "很好用。", count: 200)
        let reviews = [
            Review(storeId: "1", platform: .appStore, projectId: ferry.id, rating: 1, title: "Crashes", body: "Crashes on launch", author: "Jane Doe", territory: "USA", createdAt: Self.now.addingTimeInterval(-86_400)),
            Review(storeId: "2", platform: .googlePlay, projectId: ferry.id, rating: 5, body: long, author: "Someone", language: "zh_CN", createdAt: Self.now.addingTimeInterval(-3_600), reply: ReviewReply(text: "谢谢", date: Self.now, pending: false), appVersion: "2.4.1"),
            Review(storeId: "3", platform: .appStore, projectId: ferry.id, rating: 2, body: "Old", createdAt: Self.now.addingTimeInterval(-40 * 86_400), keyless: true)
        ]
        let cache = RefreshCache(reviews: [ferry.id: reviews], listings: [ferry.id: StoreListings(appStore: StoreListing(rating: 4.31, ratingCount: 241, stars: [14, 7, 15, 52, 153]))])
        let outcome = AskReviews.run(project: ferry, store: .all, stars: [1, 2], days: 30, limit: 20, cache: cache, now: Self.now)
        let text = outcome.json.text
        #expect(!text.contains("Jane") && !text.contains("Someone"), "never the author")
        let object = try Self.object(text)
        let shown = try #require(object["reviews"] as? [[String: Any]])
        #expect(shown.count == 1 && shown[0]["text"] as? String == "Crashes on launch" && shown[0]["answered"] as? Bool == false)
        #expect(shown[0]["n"] as? Int == 1 && outcome.items == AskItems(.review, ids: [reviews[0].id]), "numbered, so an answer can show it")
        let held = try #require(object["held"] as? [String: Any])
        #expect(held["inDays"] as? Int == 2 && held["matching"] as? Int == 1)
        #expect(held["inDaysByStars"] as? [String: Int] == ["1": 1, "2": 0, "3": 0, "4": 0, "5": 1])
        #expect(held["matchingByStars"] as? [String: Int] == ["1": 1, "2": 0, "3": 0, "4": 0, "5": 0])
        let ratings = try #require(object["ratings"] as? [[String: Any]])
        #expect(ratings.count == 2 && ratings[0]["rating"] as? Double == 4.31 && ratings[1]["read"] as? Bool == false)
        #expect(outcome.detail == Self.local("\(1) 条评论"))
        #expect(outcome.visual == AskVisual(kind: .ratings, points: [], ratings: [
            .init(platform: .appStore, shown: ShownRating(rating: 4.31, count: 241, stars: [14, 7, 15, 52, 153]))
        ]), "the stores' ratings to draw: only the ones read")

        let all = AskReviews.run(project: ferry, store: .googlePlay, stars: [], days: 365, limit: 20, cache: cache, now: Self.now)
        let kept = try #require(try Self.object(all.json.text)["reviews"] as? [[String: Any]])
        #expect((kept[0]["text"] as? String)?.count == AskReviews.textLimit + 1, "cut to 600 characters and an ellipsis")
        #expect(kept[0]["answered"] as? Bool == true && all.source == .googlePlay)
        #expect(all.visual == nil, "Google Play not read yet: nothing to draw")

        // Google Play's rating is the first country's, with the store's count.
        let played = RefreshCache(listings: [ferry.id: StoreListings(googlePlay: StoreListing(ratingCount: 900, regions: [
            RegionRating(country: "us", rating: 4.4, count: nil, stars: [1, 1, 2, 10, 30]), RegionRating(country: "jp", rating: 4.1, count: nil)
        ]))])
        let play = AskReviews.run(project: ferry, store: .googlePlay, stars: [], days: 30, limit: 20, cache: played, now: Self.now)
        #expect(play.visual?.ratings == [.init(platform: .googlePlay, shown: ShownRating(rating: 4.4, count: 900, stars: [1, 1, 2, 10, 30], country: "us"))])
    }

    // MARK: Demo

    static let world: DemoWorld = {
        var random = SplitMix64(seed: 7)
        return DemoWorld.make(now: now, lateInDay: true, random: &random)
    }()

    static func demo(_ name: String, _ json: String, project: Project? = nil) async -> AskToolResult {
        let provider = DemoProvider(world: world, latency: .zero) { _ in }
        return await provider.ask(call(name, json), projects: project.map { [$0] } ?? DemoWorld.projects, cache: RefreshCache())
    }

    @Test(arguments: [
        ("events", #"{"project":"6b5d1a01"}"#),
        ("metric_daily", #"{"metric":"new_users","breakdown":"platform"}"#),
        ("metric_daily", #"{"metric":"active_users","breakdown":"country","from":"2026-08-21","to":"2026-11-20"}"#),
        ("metric_daily", #"{"metric":"event","event":"note_created","count":"times","platform":"ios"}"#),
        ("metric_window", #"{"metric":"active_users","window":"last_7_days"}"#),
        ("metric_window", #"{"metric":"new_users","window":"this_month","breakdown":"app_version"}"#),
        ("metric_window", #"{"metric":"revenue","window":"last_30_days","breakdown":"product"}"#),
        ("metric_window", #"{"metric":"orders","window":"today"}"#),
        ("retention", #"{"weeks":6}"#),
        ("funnel", #"{"steps":["Application Opened","note_created","purchase"]}"#),
        ("traffic_sources", #"{"breakdown":"referring_domain"}"#),
        ("reviews", #"{"stars":[1,2]}"#),
        ("event_properties", #"{"event":"review_quit"}"#),
        ("property_stats", #"{"event":"review_quit","property":"answered","where":[{"property":"deck","value":"Kanji N4"}]}"#),
        ("metric_daily", #"{"metric":"event","event":"review_finished","property":"passed"}"#)
    ])
    func demoAnswersEveryToolTheSameEveryTime(_ name: String, _ json: String) async throws {
        let lumen = DemoWorld.projects[0]
        let first = await Self.demo(name, json, project: lumen)
        let again = await Self.demo(name, json, project: lumen)
        #expect(first == again, "deterministic")
        let object = try Self.object(first.output)
        #expect(object["error"] == nil, "\(first.output.prefix(300))")
        #expect(object["project"] as? String == AskRun.id(of: lumen))
        #expect(first.output.utf16.count <= AskToolResult.maxOutput)
        #expect(first.detail != nil && first.projectId == lumen.id)
        #expect(name == "reviews" || first.query != nil, "the query live would run")
    }

    /// What the app may draw of a result: a trend of the days it read, a split largest first, or the stores' ratings,
    /// never a single number.
    @Test func drawsTrendsAndSplitsFromWhatWasRead() async throws {
        let lumen = DemoWorld.projects[0]
        let daily = await Self.demo("metric_daily", #"{"metric":"active_users"}"#, project: lumen)
        let trend = try #require(daily.visual)
        let rows = try #require(try Self.object(daily.output)["rows"] as? [[Any]])
        #expect(trend.kind == .trend && !trend.money)
        #expect(trend.points.map(\.label) == rows.map { $0[0] as? String ?? "" })
        #expect(trend.points.map(\.value) == rows.map { ($0[1] as? NSNumber)?.doubleValue ?? -1 })
        #expect(trend.partialLast, "today is not over")

        let split = await Self.demo("metric_window", #"{"metric":"active_users","breakdown":"platform"}"#, project: lumen)
        let bars = try #require(split.visual)
        #expect(bars.kind == .bars && bars.points.count >= 2 && bars.points.allSatisfy { $0.previous != nil })
        #expect(bars.points.map(\.value) == bars.points.map(\.value).sorted(by: >))

        #expect(await Self.demo("metric_window", #"{"metric":"active_users"}"#, project: lumen).visual == nil, "one number is a card")
        let ratings = try #require(await Self.demo("reviews", "{}", project: lumen).visual)
        #expect(ratings.kind == .ratings && ratings.ratings?.map(\.platform) == [.appStore, .googlePlay])
    }

    @Test func demoAgreesOnTheSizeOfAOneTimeEntryEvent() async throws {
        let project = DemoWorld.projects[0]
        let cohort = try Self.object(await Self.demo("retention", #"{"start":"trial_activated","start_where":[{"property":"started_on","value":"browser"}],"returning":"review_finished","return_where":[{"property":"passed","value":true}],"return_platform":"app:android","from":"2026-11-10","to":"2026-11-16"}"#, project: project).output)
        let usage = try Self.object(await Self.demo("metric_window", #"{"metric":"event","event":"trial_activated","where":[{"property":"started_on","value":"browser"}],"from":"2026-11-10","to":"2026-11-16"}"#, project: project).output)
        let audience = try #require((usage["total"] as? [String: Any])?["current"] as? Int)
        #expect(audience > 0 && cohort["cohortPeople"] as? Int == audience)
    }

    @Test func demoMatchesTheCardAndItsOwnNumbers() async throws {
        let lumen = DemoWorld.projects[0]
        let snapshot = try #require(Self.world.snapshot(for: lumen))
        let week = try Self.object(await Self.demo("metric_window", #"{"metric":"active_users"}"#, project: lumen).output)
        let total = try #require(week["total"] as? [String: Any])
        #expect(total["current"] as? Double == snapshot.values[.activeWeek] && total["previous"] as? Double == snapshot.previous[.activeWeek])
        // Split by platform or country, the window still adds up to the card; one platform is its share of it.
        for (json, metric) in [(#"{"metric":"active_users","breakdown":"platform"}"#, Metric.activeWeek), (#"{"metric":"new_users","window":"today","breakdown":"country"}"#, .newUsers)] {
            let split = try Self.object(await Self.demo("metric_window", json, project: lumen).output)
            let splitTotal = try #require(split["total"] as? [String: Any])
            #expect(splitTotal["current"] as? Double == snapshot.values[metric] && splitTotal["previous"] as? Double == snapshot.previous[metric], "\(json)")
        }
        let ios = try Self.object(await Self.demo("metric_window", #"{"metric":"active_users","platform":"ios"}"#, project: lumen).output)
        let iosNow = try #require((ios["total"] as? [String: Any])?["current"] as? Double)
        #expect(iosNow > 0 && iosNow < snapshot.values[.activeWeek]!)

        // A day's platforms add up to its total, and the daily rows end today, partial.
        let daily = try Self.object(await Self.demo("metric_daily", #"{"metric":"new_users","breakdown":"platform"}"#, project: lumen).output)
        let rows = try #require(daily["rows"] as? [[Any]])
        #expect(rows.count == 14 && daily["partialDay"] as? String == rows.last?.first as? String)
        for row in rows {
            let values = row.dropFirst().compactMap { $0 as? Double }
            #expect(values[0] == values.dropFirst().reduce(0, +))
        }
        #expect((daily["labels"] as? [String: String])?["ios"] == "iOS")

        // Pocket Ferry's revenue is RevenueCat's; in the failure scenario RevenueCat answers nothing.
        let ferry = DemoWorld.projects[1]
        let revenue = try Self.object(await Self.demo("revenue", "{}", project: ferry).output)
        #expect((revenue["overview"] as? [String: Any])?["mrr"] as? Double == 87)
        #expect((revenue["rows"] as? [[Any]])?.count == 28)
        // Revenue a day is drawn unless another line is asked for; each is its own column, money or a count.
        let drawn = await Self.demo("revenue", "{}", project: ferry).visual
        #expect(drawn?.kind == .trend && drawn?.money == true && drawn?.points.count == 28 && drawn?.partialLast == true)
        let mrr = await Self.demo("revenue", #"{"chart":"mrr"}"#, project: ferry)
        let columns = try #require(try Self.object(mrr.output)["columns"] as? [String])
        let last = try #require((try Self.object(mrr.output)["rows"] as? [[Any]])?.last?[columns.firstIndex(of: "mrr") ?? 0] as? Double)
        #expect(mrr.visual?.money == true && abs((mrr.visual?.points.last?.value ?? 0) - last) < 0.01, "the MRR column, not revenue")
        #expect(mrr.visual?.partialLast == false, "MRR today is as it stands, not a day's sum so far")
        let actives = await Self.demo("revenue", #"{"chart":"active_subscriptions"}"#, project: ferry).visual
        #expect(actives?.kind == .trend && actives?.money == false)
        #expect(Self.refusal("revenue", #"{"chart":"refunds"}"#) != nil)
        var failing = Self.world
        failing.scenario = .failure
        let failed = await DemoProvider(world: failing, latency: .zero) { _ in }.ask(Self.call("revenue"), projects: [ferry], cache: RefreshCache())
        #expect(try Self.object(failed.output)["error"] as? String == "failed" && failed.failure != nil)
        #expect(failed.query?.contains("api.revenuecat.com/v2/projects/demo/charts/revenue") == true)

        // Quiet Atlas's iOS purchases sit past its 60 most-sent events: a search finds them, on iOS only.
        let ranked = await Self.demo("events", "{}", project: DemoWorld.projects[2])
        let all = try Self.object(ranked.output)
        let listed = try #require(all["rows"] as? [[Any]]).compactMap { $0.first as? String }
        #expect(listed.count == AskQueries.eventsLimit && !listed.contains("subscription_purchased") && all["note"] != nil)
        // The ranking is drawn rather than recited: people per event, most first, the first few.
        let bars = try #require(ranked.visual)
        #expect(bars.kind == .bars && bars.points.count == 8)
        #expect(bars.points.map(\.value) == bars.points.map(\.value).sorted(by: >))
        let found = await Self.demo("events", #"{"search":["Purchase","checkout"],"platform":"ios"}"#, project: DemoWorld.projects[2])
        #expect(found.visual == nil, "one event is no ranking")
        let purchases = try #require(try Self.object(found.output)["rows"] as? [[Any]])
        #expect(purchases.first?.first as? String == "subscription_purchased" && purchases.count == 1)
        #expect((purchases.first?[1] as? Int ?? 0) > 0)
        #expect(found.title.contains("Purchase / checkout"))
        let android = try Self.object(await Self.demo("events", #"{"search":["purchase"],"platform":"android"}"#, project: DemoWorld.projects[2]).output)
        #expect((android["rows"] as? [Any])?.isEmpty == true, "sent from iOS only")
        let written = await Self.demo("events", #"{"search":"Purchase, checkout","platform":"ios"}"#, project: DemoWorld.projects[2])
        #expect(written.output == found.output, "a comma-separated string is the same list")
        #expect(Self.refusal("events", #"{"search":3}"#) != nil)

        let lumenRevenue = try Self.object(await Self.demo("revenue", "{}", project: lumen).output)
        #expect(lumenRevenue["error"] as? String == "not_available", "Lumen counts revenue from a PostHog event")
        let atlas = DemoWorld.projects[2]
        let stripe = try Self.object(await Self.demo("metric_daily", #"{"metric":"orders"}"#, project: atlas).output)
        #expect(stripe["error"] as? String == "invalid" && (stripe["detail"] as? String)?.contains("stripe_revenue") == true, "Quiet Atlas counts revenue with Stripe")
    }

    @Test func toolKindsAndMultiSourceReadsAreReported() async throws {
        #expect(AskTools.kind(of: "web_search") == .web)
        #expect(AskTools.kind(of: "counting") == .counting)
        #expect(AskTools.kind(of: "counting_update") == .counting)
        #expect(AskTools.kind(of: "benchmarks") == .benchmarks)
        #expect(AskTools.kind(of: "task_create") == .task)
        #expect(AskTools.kind(of: "app_change") == .app)
        #expect(AskTools.kind(of: "metric_daily") == .source)

        let lumen = DemoWorld.projects[0]
        // Lumen has both App Store and Google Play, and both GitHub and Linear.
        let reviewsCall = Self.call("reviews", "{}")
        #expect(reviewsCall.source(in: [lumen]) == nil)
        #expect(reviewsCall.sources(in: [lumen]) == [.appStore, .googlePlay])
        let reviewsResult = await Self.demo("reviews", "{}", project: lumen)
        #expect(reviewsResult.resolvedSources == [.appStore, .googlePlay])

        let changesCall = Self.call("changes", "{}")
        #expect(changesCall.source(in: [lumen]) == nil)
        #expect(changesCall.sources(in: [lumen]) == [.github, .linear])
        let changesResult = await Self.demo("changes", "{}", project: lumen)
        #expect(changesResult.resolvedSources == [.github, .linear])

        let issuesAll = Self.call("issues", #"{"scope":"project"}"#)
        #expect(issuesAll.sources(in: [lumen]) == [.github, .linear])
        let issuesGitHub = Self.call("issues", #"{"scope":"project","source":"github"}"#)
        #expect(issuesGitHub.sources(in: [lumen]) == [.github])

        let badCall = Self.call("metric_daily", #"{"metric":"not_a_metric"}"#)
        #expect(!badCall.isValid(in: [lumen]))
        let badResult = await Self.demo("metric_daily", #"{"metric":"not_a_metric"}"#, project: lumen)
        #expect(badResult.isInvalid)
    }
}
