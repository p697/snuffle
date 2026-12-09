import Foundation

/// The PostHog dashboards of the demo projects, so importing a dashboard can be tried, tested and shown without a
/// PostHog account. Their charts draw from the same made-up world as the cards, and one dashboard has a tile of every
/// kind Snuffle draws.
enum DemoDashboards {
    static func list(for projectId: UUID, now: Date = Date()) -> [DashboardSummary] {
        func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        return switch projectId {
        case DemoWorld.lumenId: [
            DashboardSummary(id: 101, name: "Product health", description: "Core activity, retention and revenue health", pinned: true, primary: true, tags: ["product"], lastSeen: daysAgo(0)),
            DashboardSummary(id: 102, name: "Growth", description: "Acquisition and signup growth trends", tags: ["growth"], lastSeen: daysAgo(1)),
            DashboardSummary(id: 103, name: "Lumen Notes Web", description: "Marketing site traffic and web conversion", pinned: true, tags: ["growth", "web"], lastSeen: daysAgo(3)),
            DashboardSummary(id: 104, name: "Onboarding", description: "First-run setup funnel and activation", tags: ["growth"], lastSeen: daysAgo(9)),
            DashboardSummary(id: 105, name: "Paywall", description: "Subscription paywall views and conversion", pinned: true, tags: ["revenue"], lastSeen: daysAgo(20)),
            DashboardSummary(id: 106, name: "Generated Dashboard: new-editor Usage", generated: true, lastSeen: daysAgo(40)),
            DashboardSummary(id: 107, name: "Generated Dashboard: ai-summary Usage", generated: true, lastSeen: daysAgo(45))
        ]
        case DemoWorld.ferryId: [DashboardSummary(id: 201, name: "Launch & Business", description: "Daily active users, retention and subscription revenue", pinned: true, primary: true, lastSeen: daysAgo(0))]
        default: []
        }
    }

    static func detail(_ ref: DashboardRef) -> DashboardDetail {
        let tiles: [InsightTile] = switch ref.id {
        case 101, 201:
            [
                text(ref.id * 100 + 1, "## Today\nPeople and money **today**; internal builds are left out.", in: ref),
                trends(ref.id * 10 + 1, "Daily active by platform", display: "ActionsBar", event: "app_opened", math: "dau", breakdown: "$os", in: ref),
                trends(ref.id * 10 + 2, "New users today", display: "BoldNumber", event: MetricSettings.signupEvent, math: "total", compare: true, in: ref),
                trends(ref.id * 10 + 3, "Weekly active", display: "ActionsLineGraph", event: "app_opened", math: "weekly_active", compare: true, in: ref),
                trends(ref.id * 10 + 4, "Installs by platform", display: "ActionsPie", event: "app_installed", math: "total", breakdown: "$os", in: ref),
                tile(ref.id * 10 + 5, "Signup funnel", detail: "Install to onboarding, signup and subscription conversion", .funnel, display: "steps", query: """
                    {"kind": "FunnelsQuery", "series": [{"kind": "EventsNode", "event": "app_installed"}, {"kind": "EventsNode", "event": "onboarding_finished"},
                     {"kind": "EventsNode", "event": "\(MetricSettings.signupEvent)"}, {"kind": "EventsNode", "event": "subscribed"}],
                     "funnelsFilter": {"funnelVizType": "steps", "funnelWindowInterval": 14, "funnelWindowIntervalUnit": "day"}}
                    """, in: ref),
                text(ref.id * 100 + 2, "## Habits\nWho comes back, and how often.", in: ref),
                tile(ref.id * 100 + 3, "Weekly retention", detail: "8-week cohort retention after first app_opened", .retention, query: """
                    {"kind": "RetentionQuery", "retentionFilter": {"period": "Week", "totalIntervals": 8, "retentionType": "retention_first_time",
                     "targetEntity": {"id": "app_opened", "type": "events"}, "returningEntity": {"id": "app_opened", "type": "events"}}}
                    """, in: ref),
                hogQL(ref.id * 100 + 12, "7-day retention: new users", display: "ActionsTable", sql: """
                    SELECT cohort, count() AS cohort_users, round(100 * countIf(d1) / count(), 1) AS D1, \
                    round(100 * countIf(d2) / count(), 1) AS D2, round(100 * countIf(d3) / count(), 1) AS D3 FROM new_user_days \
                    GROUP BY cohort ORDER BY cohort DESC
                    """, settings: nil, in: ref),
                tile(ref.id * 100 + 4, "Lifecycle", .lifecycle, query: """
                    {"kind": "LifecycleQuery", "interval": "week", "series": [{"kind": "EventsNode", "event": "app_opened"}]}
                    """, in: ref),
                tile(ref.id * 100 + 5, "Days active a week", .stickiness, query: """
                    {"kind": "StickinessQuery", "interval": "day", "series": [{"kind": "EventsNode", "event": "app_opened"}]}
                    """, in: ref),
                tile(ref.id * 100 + 6, "Paths after launch", .paths, query: """
                    {"kind": "PathsQuery", "pathsFilter": {"includeEventTypes": ["$screen"], "stepLimit": 4}}
                    """, in: ref),
                text(ref.id * 100 + 7, "## Business", in: ref),
                hogQL(ref.id * 100 + 8, "Revenue by plan", display: "ActionsStackedBar", sql: """
                    SELECT toDate(timestamp) AS day, properties.plan AS plan, sum(toFloat(properties.revenue)) AS revenue FROM events \
                    WHERE event = 'purchase' AND timestamp >= now() - INTERVAL 7 DAY GROUP BY day, plan ORDER BY day
                    """, settings: """
                    {"xAxis": {"column": "day"}, "yAxis": [{"column": "revenue", "settings": {"formatting": {"style": "currency"}}}], "seriesBreakdownColumn": "plan"}
                    """, in: ref),
                trends(ref.id * 100 + 9, "Active by country", display: "WorldMap", event: "app_opened", math: "dau", breakdown: "$geoip_country_code", in: ref),
                trends(ref.id * 100 + 10, "Active by version", display: "ActionsBarValue", event: "app_opened", math: "dau", breakdown: "$app_version", in: ref),
                hogQL(ref.id * 100 + 11, "Top screens", display: "ActionsTable", sql: """
                    SELECT properties.$screen_name AS screen, count() AS views FROM events WHERE event = '$screen' \
                    AND timestamp >= now() - INTERVAL 7 DAY GROUP BY screen ORDER BY views DESC LIMIT 10
                    """, settings: nil, in: ref)
            ]
        case 102:
            [trends(1021, "Signups", display: "ActionsLineGraph", event: MetricSettings.signupEvent, math: "total", compare: true, in: ref)]
        case 103:
            // A large dashboard, one chart per page, whose names all start the same way: what 速览 is for.
            [
                trends(10301, "Web · Signups today", display: "BoldNumber", event: MetricSettings.signupEvent, math: "total", compare: true, in: ref),
                trends(10302, "Web · Visitors today", display: "BoldNumber", event: "$pageview", math: "dau", compare: true, in: ref),
                trends(10303, "Web · Trials today", display: "BoldNumber", event: "trial_started", math: "total", compare: true, in: ref),
                text(10304, "## Pages", in: ref)
            ] + ["Home", "Pricing", "Blog", "Templates", "Changelog", "Docs", "Download", "Compare", "Careers", "Help center", "Status", "Login", "Integrations", "Security"]
                .enumerated().map { index, page in
                    trends(10310 + index, "Web · \(page) visitors", display: index % 3 == 2 ? "ActionsBar" : "ActionsLineGraph", event: "$pageview", math: "dau", breakdown: index % 3 == 2 ? "$os" : nil, in: ref)
                } + [
                    text(10330, "## Where they come from", in: ref),
                    trends(10331, "Web · Visitors by country", display: "WorldMap", event: "$pageview", math: "dau", breakdown: "$geoip_country_code", in: ref),
                    trends(10332, "Web · Visitors by device", display: "ActionsPie", event: "$pageview", math: "dau", breakdown: "$os", in: ref),
                    tile(10333, "Web · Visit to signup", .funnel, display: "steps", query: """
                        {"kind": "FunnelsQuery", "series": [{"kind": "EventsNode", "event": "$pageview"}, {"kind": "EventsNode", "event": "\(MetricSettings.signupEvent)"}],
                         "funnelsFilter": {"funnelVizType": "steps", "funnelWindowInterval": 7, "funnelWindowIntervalUnit": "day"}}
                        """, in: ref),
                    tile(10334, "Web · Daily retention", detail: "Daily returning visitors after first web pageview", .retention, query: """
                        {"kind": "RetentionQuery", "retentionFilter": {"period": "Day", "totalIntervals": 8, "retentionType": "retention_first_time",
                         "targetEntity": {"id": "$pageview", "type": "events"}, "returningEntity": {"id": "$pageview", "type": "events"}}}
                        """, in: ref),
                    trends(10335, "Web · Active by version", display: "ActionsBarValue", event: "$pageview", math: "dau", breakdown: "$app_version", in: ref)
                ]
        default:
            []
        }
        return DashboardDetail(ref: ref, tiles: tiles)
    }

    /// A trends chart counting `event`; people charts keep to production builds, the way a real dashboard leaves
    /// out development ones.
    private static func trends(
        _ id: Int, _ name: String, display: String, event: String, math: String, breakdown: String? = nil, compare: Bool = false, in ref: DashboardRef
    ) -> InsightTile {
        var source: [String: JSONValue] = [
            "kind": .string("TrendsQuery"),
            "series": .array([.object(["kind": .string("EventsNode"), "event": .string(event), "math": .string(math)])]),
            "trendsFilter": .object(["display": .string(display)])
        ]
        if math != "total" {
            source["properties"] = .array([.object(["key": .string("environment"), "value": .array([.string("production")]), "operator": .string("exact"), "type": .string("event")])])
        }
        if let breakdown {
            source["breakdownFilter"] = .object(["breakdown_type": .string("event"), "breakdown": .string(breakdown)])
        }
        if compare {
            source["compareFilter"] = .object(["compare": .bool(true)])
        }
        return InsightTile(id: id, name: name, kind: .trends, display: display, query: .object(source), dashboard: ref)
    }

    private static func tile(_ id: Int, _ name: String, detail: String? = nil, _ kind: InsightTile.Kind, display: String? = nil, query: String, in ref: DashboardRef) -> InsightTile {
        InsightTile(id: id, name: name, detail: detail, kind: kind, display: display, query: json(query), dashboard: ref, dashboards: ref.id > 0 ? [ref.id] : [])
    }

    private static func hogQL(_ id: Int, _ name: String, display: String, sql: String, settings: String?, in ref: DashboardRef) -> InsightTile {
        InsightTile(
            id: id, name: name, kind: .table, display: display, chartSettings: settings.map(json),
            query: .object(["kind": .string("HogQLQuery"), "query": .string(sql)]), dashboard: ref
        )
    }

    /// A text card; like PostHog's, it goes by its dashboard tile's id, negated.
    private static func text(_ tileId: Int, _ body: String, in ref: DashboardRef) -> InsightTile {
        InsightTile(id: -tileId, name: "", kind: .text, text: body, query: nil, dashboard: ref)
    }

    private static func json(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    // MARK: Results

    /// What a demo chart shows: the last week of the project's board, by platform where the chart splits, and
    /// plausible shapes around it for the kinds the board has no numbers for.
    static func result(_ tile: InsightTile, board: ProjectBoard, snapshot: ProjectSnapshot?, now: Date) -> InsightResult {
        let days = Array(board.days.suffix(7))
        let labels = days.map { Self.label($0.day) }
        let active = days.map { Double($0.active.values.reduce(0, +)) }
        let new = days.map { Double($0.new.values.reduce(0, +)) }
        // People in a week: what every made-up shape is sized by.
        let weekly = max(60, (new.reduce(0, +) + (active.max() ?? 0)).rounded())
        switch tile.kind {
        case .funnel:
            let signups = max(12, new.reduce(0, +))
            let installs = (signups / 0.55).rounded()
            return InsightResult(funnels: [[
                InsightResult.FunnelStep(name: "app_installed", count: installs),
                InsightResult.FunnelStep(name: "onboarding_finished", count: (installs * 0.74).rounded(), medianSeconds: 96),
                InsightResult.FunnelStep(name: MetricSettings.signupEvent, count: signups, medianSeconds: 262),
                InsightResult.FunnelStep(name: "subscribed", count: (signups * 0.12).rounded(), medianSeconds: 2.1 * 86_400)
            ]], fetchedAt: now)
        case .retention:
            return InsightResult(cohorts: retention(size: weekly * 0.6, now: now), fetchedAt: now)
        case .lifecycle:
            let weeks = Self.weeks(8, before: now).map { Self.label($0, in: .gmt) }
            func wave(_ base: Double, _ phase: Double) -> [Double] {
                weeks.indices.map { (base * (1 + 0.12 * sin(Double($0) * 1.3 + phase))).rounded() }
            }
            return InsightResult(series: [
                InsightResult.Series(label: "new", labels: weeks, values: wave(weekly * 0.35, 0), status: "new"),
                InsightResult.Series(label: "returning", labels: weeks, values: wave(weekly * 0.8, 1), status: "returning"),
                InsightResult.Series(label: "resurrecting", labels: weeks, values: wave(weekly * 0.12, 2), status: "resurrecting"),
                InsightResult.Series(label: "dormant", labels: weeks, values: wave(weekly * 0.3, 3).map { -$0 }, status: "dormant")
            ], fetchedAt: now)
        case .stickiness:
            let shares = [0.36, 0.18, 0.12, 0.09, 0.07, 0.06, 0.12]
            return InsightResult(series: [InsightResult.Series(
                label: "app_opened", labels: shares.indices.map { String($0 + 1) }, values: shares.map { ($0 * weekly).rounded() }
            )], fetchedAt: now)
        case .paths:
            let links: [(String, String, Double)] = [
                ("1_Launch", "2_Home", 0.62), ("1_Launch", "2_Search", 0.21), ("1_Launch", "2_Settings", 0.07),
                ("2_Home", "3_Search", 0.24), ("2_Home", "3_Paywall", 0.15), ("2_Home", "3_Item", 0.13),
                ("2_Search", "3_Item", 0.16), ("3_Paywall", "4_Subscribed", 0.04), ("3_Item", "4_Share", 0.07), ("3_Search", "4_Item", 0.11)
            ]
            return InsightResult(links: links.map { InsightResult.PathLink(source: $0.0, target: $0.1, value: ($0.2 * weekly).rounded()) }, fetchedAt: now)
        case .table:
            return table(tile, days: days, labels: labels, weekly: weekly, now: now)
        case .text, .unsupported:
            return InsightResult(fetchedAt: now)
        case .trends:
            return trends(tile, board: board, snapshot: snapshot, days: days, labels: labels, weekly: weekly, now: now)
        }
    }

    private static func trends(
        _ tile: InsightTile, board: ProjectBoard, snapshot: ProjectSnapshot?, days: [ProjectBoard.Day], labels: [String], weekly: Double, now: Date
    ) -> InsightResult {
        let new = days.map { Double($0.new.values.reduce(0, +)) }
        let scale = scale(tile)
        switch tile.display {
        case "ActionsBar":
            let series = board.platforms.map { platform in
                InsightResult.Series(label: platform, labels: labels, values: days.map { (Double($0.active[platform] ?? 0) * scale).rounded() })
            }
            return InsightResult(series: series, fetchedAt: now)
        case "BoldNumber":
            let today = new.last ?? 0
            return InsightResult(series: [
                InsightResult.Series(label: tile.name, total: (today * scale).rounded()),
                InsightResult.Series(label: tile.name, total: ((new.dropLast().last ?? today) * scale).rounded(), isPrevious: true)
            ], fetchedAt: now)
        case "ActionsPie":
            let parts = snapshot?.platforms ?? []
            return InsightResult(series: parts.map { InsightResult.Series(label: $0.name, total: Double($0.count)) }, fetchedAt: now)
        case "WorldMap", "ActionsBarValue":
            let shares: [(String, Double)] = tile.display == "WorldMap"
                ? [("US", 0.31), ("JP", 0.14), ("DE", 0.11), ("GB", 0.09), ("BR", 0.07), ("FR", 0.06), ("IN", 0.05), ("KR", 0.04), ("CA", 0.03)]
                : [("3.2.0", 0.58), ("3.1.4", 0.24), ("3.1.0", 0.09), ("2.9.1", 0.05), ("2.8.0", 0.02)]
            return InsightResult(series: shares.map { InsightResult.Series(label: $0.0, total: ($0.1 * weekly).rounded()) }, fetchedAt: now)
        default:
            let values = tile.name == "Signups" ? new : days.map { (Double($0.active.values.reduce(0, +)) * 3.1 * scale).rounded() }
            let before = values.enumerated().map { index, value in (value * (0.86 + 0.05 * sin(Double(index)))).rounded() }
            return InsightResult(series: [
                InsightResult.Series(label: tile.name, labels: labels, values: values),
                InsightResult.Series(label: tile.name, labels: labels, values: before, isPrevious: true)
            ], fetchedAt: now)
        }
    }

    /// The web dashboard's charts each count their own page or event, so each gets its own size; every other chart
    /// keeps the board's numbers.
    private static func scale(_ tile: InsightTile) -> Double {
        let pages = [1, 0.42, 0.31, 0.22, 0.08, 0.27, 0.19, 0.12, 0.04, 0.15, 0.03, 0.36, 0.09, 0.05]
        switch tile.id {
        case 10302: return 6.2
        case 10303: return 0.18
        case 10310..<10310 + pages.count: return pages[tile.id - 10310]
        default: return 1
        }
    }

    private static func table(_ tile: InsightTile, days: [ProjectBoard.Day], labels: [String], weekly: Double, now: Date) -> InsightResult {
        if tile.chartSettings?["seriesBreakdownColumn"] != nil {
            let plans: [(String, Double)] = [("monthly", 0.55), ("yearly", 0.35), ("lifetime", 0.1)]
            var rows: [[JSONValue]] = []
            for (index, (day, label)) in zip(days, labels).enumerated() {
                let total = day.revenue ?? Double(day.new.values.reduce(0, +)) * 1.9
                // Lifetime purchases are rare: most days have none.
                for plan in plans where plan.0 != "lifetime" || index % 3 == 1 {
                    rows.append([.string(label), .string(plan.0), .number((total * plan.1 * 100).rounded() / 100)])
                }
            }
            return InsightResult(columns: ["day", "plan", "revenue"], rows: rows, fetchedAt: now)
        }
        if tile.query?["query"]?.string?.contains("cohort_users") == true {
            return InsightResult(columns: ["cohort", "cohort_users"] + (1...7).map { "D\($0)" }, rows: dailyRetention(size: weekly * 0.12, now: now), fetchedAt: now)
        }
        let screens: [(String, Double)] = [("Home", 3.1), ("Search", 1.4), ("Item", 1.2), ("Settings", 0.4), ("Paywall", 0.35), ("Share", 0.2), ("Onboarding", 0.18)]
        return InsightResult(columns: ["screen", "views"], rows: screens.map { [.string($0.0), .number(($0.1 * weekly).rounded())] }, fetchedAt: now)
    }

    /// A HogQL cohort table, newest first and in percent as such queries write it: ten daily cohorts, today's with
    /// nobody back yet, about one in eight back the next day.
    private static func dailyRetention(size: Double, now: Date) -> [[JSONValue]] {
        let today = InsightResult.day(label(now)) ?? now
        return (0..<10).map { age -> [JSONValue] in
            let day = today.addingTimeInterval(-Double(age) * 86_400)
            let people = (size * (1 + 0.12 * sin(Double(age) * 1.9))).rounded()
            let shares = (1...7).map { period -> JSONValue in
                guard period <= age else { return .null }
                return .number((10 * 12.5 * pow(Double(period), -0.55) * (1 + 0.08 * sin(Double(age + period)))).rounded() / 10)
            }
            return [.string(label(day, in: .gmt)), .number(max(1, people))] + shares
        }
    }

    /// Weekly cohorts, oldest first: about four in ten back the week after, fewer each week. Weeks still to come for
    /// newer cohorts count zero, as PostHog sends them.
    private static func retention(size: Double, now: Date) -> [InsightResult.Cohort] {
        let starts = weeks(8, before: now)
        return starts.enumerated().map { row, start in
            let people = (size * (1 + 0.15 * sin(Double(row) * 1.7))).rounded()
            let reached = starts.count - 1 - row
            let counts = (0..<starts.count).map { period -> Double in
                guard period <= reached else { return 0 }
                guard period > 0 else { return people }
                return (people * 0.42 * pow(Double(period), -0.45) * (1 + 0.06 * sin(Double(row + period)))).rounded()
            }
            return InsightResult.Cohort(date: start, counts: counts)
        }
    }

    /// The Mondays starting the last `count` weeks, the week under way last, as PostHog writes period starts: the
    /// project's midnight with a "Z".
    private static func weeks(_ count: Int, before now: Date) -> [Date] {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let today = label(now, in: .current)
        let current = calendar.dateInterval(of: .weekOfYear, for: InsightResult.day(today) ?? now)?.start ?? now
        return (0..<count).reversed().compactMap { calendar.date(byAdding: .weekOfYear, value: -$0, to: current) }
    }

    /// "2026-11-26": a board day in the person's zone, or a period start in UTC.
    private static func label(_ day: Date, in zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
