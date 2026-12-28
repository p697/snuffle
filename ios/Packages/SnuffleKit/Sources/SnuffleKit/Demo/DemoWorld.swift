import Foundation

/// Fictional products used by demo mode. Every name, number and review here is made up.
public struct DemoWorld: Codable, Sendable, Equatable {
    /// What the next demo refresh brings. Tests and the demo picker set it; normal demo use stays on `.natural`.
    public enum Scenario: String, Codable, Sendable, CaseIterable {
        case natural, sale, quiet, failure
    }

    public struct Pace: Codable, Sendable, Equatable {
        /// New users over a whole day, yesterday.
        public var yesterdayTotal: Double
        /// Today's pace relative to yesterday.
        public var growth: Double
        public var salesPerMinute: Double
        public var activePerDay: Double
        public var onlineAround: Int
        /// Typical order size, so the history's daily revenue matches the project's scale.
        public var averageOrder: Double
    }

    public struct Book: Codable, Sendable, Equatable {
        public var projectId: UUID
        public var pace: Pace
        public var newUsers: Int
        public var newUsersYesterday: Int
        public var revenue: Double
        public var sales: Int
        /// Times each of the project's demo events (`DemoWorld.events`) was sent today.
        public var events: [String: Int]
        public var active: Int
        public var online: Int
        public var orders: [Order]
    }

    public var dayStart: Date
    /// The demo's own clock. Each refresh moves it forward a few minutes, never behind real time.
    public var simulatedNow: Date
    public var books: [Book]
    public var reviews: [Review]
    public var scenario: Scenario

    public static let lumenId = UUID(uuidString: "6B2B6E8A-0B4E-4F7A-9C1D-5E0B6B5D1A01")!
    public static let ferryId = UUID(uuidString: "6B2B6E8A-0B4E-4F7A-9C1D-5E0B6B5D1A02")!
    public static let atlasId = UUID(uuidString: "6B2B6E8A-0B4E-4F7A-9C1D-5E0B6B5D1A03")!
    static let demoAccount = UUID(uuidString: "6B2B6E8A-0B4E-4F7A-9C1D-5E0B6B5D1A99")!

    /// The demo person's own account, whose issues and inbox fill 待你处理 beside the reviews, as on a typical
    /// person's card. No home: its made-up workspace has no pages to open.
    public static let connections = [
        Connection(id: demoAccount, connector: .linear, title: "Lumen", subtitle: "", createdAt: Date(timeIntervalSince1970: 0))
    ]

    /// The demo projects as the app lists them, with their repositories and teams (`DemoWork`).
    public static let projects: [Project] = [
        Project(
            id: lumenId, name: "Lumen Notes", tint: .ink,
            posthog: PostHogLink(connectionId: demoAccount, projectId: 1, projectName: "Lumen Notes", timeZone: TimeZone.current.identifier, baseCurrency: "USD"),
            appStore: AppStoreLink(connectionId: demoAccount, appId: "1", appName: "Lumen Notes", bundleId: "com.example.lumen"),
            googlePlay: GooglePlayLink(connectionId: demoAccount, packageName: "com.example.lumen"),
            metrics: MetricSettings(newUsers: .event(MetricSettings.signupEvent), revenue: .posthogEvent(event: "purchase", valueProperty: "value"), surfaces: surfaces(lumenId)),
            card: CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .revenue]])
        ),
        Project(
            id: ferryId, name: "Pocket Ferry", tint: .coral,
            posthog: PostHogLink(connectionId: demoAccount, projectId: 2, projectName: "Pocket Ferry", timeZone: TimeZone.current.identifier, baseCurrency: "USD"),
            revenueCat: RevenueCatLink(connectionId: demoAccount, projectId: "demo", projectName: "Pocket Ferry"),
            appStore: AppStoreLink(connectionId: demoAccount, appId: "2", appName: "Pocket Ferry", bundleId: "com.example.ferry"),
            metrics: MetricSettings(newUsers: .event(MetricSettings.signupEvent), revenue: .revenueCat, surfaces: surfaces(ferryId)),
            card: CardLayout(big: [.totalUsers], rows: [[.newUsers, .mrr, .reviewsToAnswer]])
        ),
        Project(
            id: atlasId, name: "Quiet Atlas", tint: .cocoa,
            posthog: PostHogLink(connectionId: demoAccount, projectId: 3, projectName: "Quiet Atlas", timeZone: TimeZone.current.identifier, baseCurrency: "USD"),
            googlePlay: GooglePlayLink(connectionId: demoAccount, packageName: "com.example.atlas"),
            metrics: MetricSettings(newUsers: .firstSeen, revenue: .none, surfaces: surfaces(atlasId)),
            card: CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]])
        )
    ].map { project in
        var project = project
        // Demo books are generated on the device calendar. Live workspaces inject their own default.
        project.workspaceZone = .postHog
        if project.id == atlasId {
            project.setLink(.stripe, SourceLink(connector: .stripe, connectionId: demoAccount, resourceId: "demo", name: project.name, details: ["currency": .string("USD")]))
            project.metrics.revenue = .stripe
        }
        project.links += DemoWork.links[project.id] ?? []
        return project
    }

    /// Each demo project's surfaces, as detection finds them, with their shares of its monthly active people (the
    /// counted ones adding up to 1).
    static let surfaceShares: [UUID: [(surface: ProjectSurface, share: Double)]] = [
        lumenId: [
            (ProjectSurface(id: "web", rule: .web(hosts: [], visitors: false)), 0.5),
            (ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), role: .alone), 1.9),
            (ProjectSurface(id: "extension", rule: .browserExtension), 0.1),
            (ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])), 0.24),
            (ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"])), 0.16),
            (ProjectSurface(id: "test", rule: .testHosts, role: .hidden), 0.01),
            (ProjectSurface(id: "server", rule: .server, role: .hidden), 0.4),
            (ProjectSurface(id: "other", rule: .other, role: .hidden), 0)
        ],
        ferryId: [
            (ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), role: .alone), 3.1),
            (ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])), 0.74),
            (ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"])), 0.26),
            (ProjectSurface(id: "other", rule: .other, role: .hidden), 0)
        ],
        atlasId: [
            (ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), role: .alone), 0.6),
            (ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"])), 0.81),
            (ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])), 0.19),
            (ProjectSurface(id: "other", rule: .other, role: .hidden), 0)
        ]
    ]

    static func surfaces(_ projectId: UUID) -> [ProjectSurface] { (surfaceShares[projectId] ?? []).map(\.surface) }

    /// A surface's share of a demo project's people: a demo surface's own, or the shares of the demo surfaces merged
    /// into it. One added by condition takes none.
    static func share(of surface: ProjectSurface, in projectId: UUID) -> Double {
        let demo = surfaceShares[projectId] ?? []
        if surface.rule.parts.count == 1, let own = demo.first(where: { $0.surface.id == surface.id }) { return own.share }
        return demo.filter { surface.rule.parts.contains($0.surface.rule) }.reduce(0) { $0 + $1.share }
    }

    /// The counted surfaces' shares of a demo project's people, adding up to 1.
    static func shares(_ projectId: UUID, counting surfaces: [ProjectSurface]?) -> [String: Double] {
        let chosen = (surfaces ?? Self.surfaces(projectId)).counted.map { ($0.id, share(of: $0, in: projectId)) }.filter { $0.1 > 0 }
        let sum = chosen.reduce(0) { $0 + $1.1 }
        guard sum > 0 else { return [:] }
        return Dictionary(chosen.map { ($0.0, $0.1 / sum) }, uniquingKeysWith: +)
    }

    /// A surface's own count as a share of everyone counted: people on more than one surface make it run a little
    /// over its share of the people.
    static func overlapping(_ share: Double) -> Double { min(1, share * 1.06) }

    /// A surface's people as a share of everyone counted with `surfaces`: a users' one overlapping the others; one
    /// left out is not part of everyone counted, so it can have more people than them.
    static func rowShare(of surface: ProjectSurface, in projectId: UUID, counting surfaces: [ProjectSurface]) -> Double {
        if surface.counted { return overlapping(shares(projectId, counting: surfaces)[surface.id] ?? 0) }
        let countedShare = surfaces.counted.reduce(0) { $0 + share(of: $1, in: projectId) }
        return countedShare > 0 ? share(of: surface, in: projectId) / countedShare : 0
    }

    /// How much bigger people-based numbers get with these surfaces than with the demo's own choice.
    static func scale(_ projectId: UUID, counting surfaces: [ProjectSurface]?) -> Double {
        let chosen = (surfaces ?? Self.surfaces(projectId)).counted.reduce(0) { $0 + share(of: $1, in: projectId) }
        let standard = Self.surfaces(projectId).counted.reduce(0) { $0 + share(of: $1, in: projectId) }
        return standard > 0 ? chosen / standard : 1
    }

    /// Each demo project's events with how often they are sent a day and the share of senders among them.
    static let events: [UUID: [(name: String, perDay: Double, peopleShare: Double)]] = [
        lumenId: [
            ("$pageview", 61_000, 0.31), ("note_created", 18_400, 0.42), ("Application Opened", 9_800, 0.71), (MetricSettings.signupEvent, 4_900, 1),
            ("review_started", 2_600, 0.5), ("review_finished", 1_500, 0.55), ("review_quit", 1_100, 0.6), (MetricSettings.installEvent, 820, 1),
            ("review_shared", 48, 0.95), ("purchase", 20, 1)
        ],
        ferryId: [("$screen", 380, 0.2), ("ticket_viewed", 140, 0.5), (MetricSettings.signupEvent, 22, 1), ("Application Opened", 90, 0.6)],
        atlasId: [("$pageview", 1_900, 0.24), ("map_opened", 520, 0.4), ("paywall_viewed", 38, 0.8), ("route_saved", 31, 0.7)]
    ]

    /// Events only 问问's tools read, past the 60 most-sent: Quiet Atlas's many small map events, and its iOS
    /// purchases (`onlyOn`), which no billing source counts. Kept out of `events` so the refresh's draws stay the same.
    static let longTail: [UUID: [(name: String, perDay: Double, peopleShare: Double)]] = [
        lumenId: [("trial_activated", 120, 1), ("invite_redeemed", 40, 1)],
        atlasId: ["map", "route", "place", "layer", "search", "offline", "share", "settings"].enumerated().flatMap { area in
            ["opened", "closed", "tapped", "viewed", "changed", "saved", "shown", "dismissed"].enumerated().map { action in
                ("\(area.element)_\(action.element)", 160 - Double(area.offset * 16 + action.offset * 2), 0.5)
            }
        } + [("paywall_subscribe_tapped", 1.5, 1), ("subscription_purchased", 1.1, 1)]
    ]

    /// Demo events sent from one platform only, by project.
    static let onlyOn: [UUID: [String: String]] = [
        lumenId: ["trial_activated": "server", "invite_redeemed": "server"],
        atlasId: ["paywall_subscribe_tapped": "ios", "subscription_purchased": "ios"]
    ]

    /// Look up a rate once per name, preferring a project's primary event if the generated tail overlaps it.
    static let askEvents: [UUID: [String: (perDay: Double, peopleShare: Double)]] = Dictionary(
        uniqueKeysWithValues: events.map { id, primary in
            let rows = primary + (longTail[id] ?? [])
            return (id, Dictionary(rows.map { ($0.name, ($0.perDay, $0.peopleShare)) }, uniquingKeysWith: { first, _ in first }))
        }
    )

    static let paces: [UUID: Pace] = [
        lumenId: Pace(yesterdayTotal: 4120, growth: 1.18, salesPerMinute: 0.014, activePerDay: 33_500, onlineAround: 58, averageOrder: 62),
        ferryId: Pace(yesterdayTotal: 9, growth: 2.4, salesPerMinute: 0.0012, activePerDay: 46, onlineAround: 1, averageOrder: 2.99),
        atlasId: Pace(yesterdayTotal: 70, growth: 0.92, salesPerMinute: 0.0015, activePerDay: 210, onlineAround: 3, averageOrder: 12)
    ]

    /// A fresh demo day at `now`, with numbers proportional to how much of the day has passed. `lateInDay` (App Store
    /// screenshots) starts the demo clock at 21:30 at the earliest, so the numbers look like a full day whenever they
    /// are taken; reviews stay relative to the real time, which is what the app shows them against.
    public static func make(now: Date, calendar: Calendar = .current, lateInDay: Bool = false, random: inout some RandomNumberGenerator) -> DemoWorld {
        let dayStart = calendar.startOfDay(for: now)
        let clock = lateInDay ? max(now, dayStart.addingTimeInterval(21.5 * 3600)) : now
        let fraction = max(0.08, clock.timeIntervalSince(dayStart) / 86_400)
        let books = projects.map { project -> Book in
            let pace = paces[project.id]!
            let today = Int(pace.yesterdayTotal * pace.growth * fraction)
            let sales = Int((pace.salesPerMinute * 1440 * fraction).rounded())
            // Pocket Ferry starts every demo day with one renewal.
            let orders = project.id == ferryId ? [ferryOrder(id: "demo:ferry:first", at: dayStart, plan: "P1M", kind: .renewal, amount: 3.28, country: "FI", store: "app_store")]
                : (0..<sales).map { index in
                    demoOrder(project.id, at: clock.addingTimeInterval(-Double(index + 1) * 1500 * .random(in: 0.6...1.4, using: &random)), random: &random)
                }
            return Book(
                projectId: project.id,
                pace: pace,
                newUsers: today,
                newUsersYesterday: Int(pace.yesterdayTotal * fraction),
                revenue: orders.reduce(0) { $0 + $1.amount },
                sales: orders.count,
                events: Dictionary(uniqueKeysWithValues: (events[project.id] ?? []).map { ($0.name, Int($0.perDay * fraction)) }),
                active: Int(pace.activePerDay * min(1, fraction * 1.6)),
                online: pace.onlineAround,
                orders: orders
            )
        }
        return DemoWorld(dayStart: dayStart, simulatedNow: clock, books: books, reviews: demoReviews(now: now), scenario: .natural)
    }

    /// Moves the demo clock forward and lets new users and orders arrive at each project's pace.
    public mutating func advance(to now: Date, calendar: Calendar = .current, random: inout some RandomNumberGenerator) {
        if calendar.startOfDay(for: now) != dayStart {
            let scenario = self.scenario
            self = DemoWorld.make(now: now, calendar: calendar, random: &random)
            self.scenario = scenario
            return
        }
        // At least a few minutes pass per refresh so the demo always has something to show.
        let minutes = max(now.timeIntervalSince(simulatedNow) / 60, Double(Int.random(in: 2...15, using: &random)))
        simulatedNow = max(now, simulatedNow.addingTimeInterval(minutes * 60))
        for index in books.indices {
            var book = books[index]
            let perMinute = book.pace.yesterdayTotal * book.pace.growth / 1440
            let added = scenario == .quiet ? 0 : DemoWorld.poisson(perMinute * minutes, random: &random)
            book.newUsers += added
            book.newUsersYesterday += Int(book.pace.yesterdayTotal / 1440 * minutes)
            if scenario != .quiet {
                for event in DemoWorld.events[book.projectId] ?? [] {
                    book.events[event.name, default: 0] += DemoWorld.poisson(event.perDay / 1440 * minutes, random: &random)
                }
                book.active += DemoWorld.poisson(book.pace.activePerDay / 1440 * minutes * 0.6, random: &random)
            }
            book.online = max(0, book.pace.onlineAround + Int.random(in: -6...6, using: &random) * (book.pace.onlineAround > 10 ? 1 : 0))
            let sales: Int = switch scenario {
            case .sale: book.projectId == DemoWorld.lumenId ? 1 : 0
            case .quiet: 0
            default: DemoWorld.poisson(book.pace.salesPerMinute * minutes, random: &random)
            }
            for _ in 0..<sales {
                let order = DemoWorld.demoOrder(book.projectId, at: simulatedNow, random: &random)
                book.orders.insert(order, at: 0)
                book.revenue += order.amount
                book.sales += 1
            }
            books[index] = book
        }
    }

    /// Today's numbers for a demo project, counted the way `project` says (it may be a copy with other counting).
    public func snapshot(for project: Project) -> ProjectSnapshot? {
        guard let book = books.first(where: { $0.projectId == project.id }) else { return nil }
        let pace = book.pace
        let fraction = max(0.08, simulatedNow.timeIntervalSince(dayStart) / 86_400)
        let firstTimers = (Double(book.newUsers) * 1.3).rounded()
        var values: [Metric: Double] = [
            .newUsers: Double(book.newUsers),
            .activeToday: Double(book.active),
            .online: Double(book.online),
            // Long windows grow slowly through the day; enough to look alive without moving on every refresh.
            .activeWeek: (pace.activePerDay * 3.4 + Double(book.active) * 0.4).rounded(),
            .activeMonth: (pace.activePerDay * 8.1 + Double(book.active) * 0.6).rounded(),
            .newWeek: (pace.yesterdayTotal * 6.1 + Double(book.newUsers)).rounded(),
            .totalUsers: (pace.yesterdayTotal * 260 + firstTimers).rounded()
        ]
        var previous: [Metric: Double] = [
            .newUsers: Double(book.newUsersYesterday),
            .activeToday: (Double(book.active) * 0.94).rounded(),
            .activeWeek: (pace.activePerDay * 3.4 * 0.87).rounded(),
            .newWeek: (pace.yesterdayTotal * 6.1 * 0.91).rounded(),
            .totalUsers: (pace.yesterdayTotal * 260).rounded()
        ]
        // Other surfaces than the demo's own (the surfaces page previews each choice).
        let scale = DemoWorld.scale(project.id, counting: project.metrics.surfaces)
        for metric in [Metric.activeToday, .online, .activeWeek, .activeMonth, .totalUsers] {
            values[metric] = values[metric].map { ($0 * scale).rounded() }
            previous[metric] = previous[metric].map { ($0 * scale).rounded() }
        }
        // Counted another way than the demo project does (the counting page previews each choice). Yesterday is counted
        // the same way, so the comparison stays the demo's own.
        var counted = 1.0
        if project.metrics.newUsers != DemoWorld.projects.first(where: { $0.id == project.id })?.metrics.newUsers {
            switch project.metrics.newUsers {
            case .firstSeen: counted = 2.4
            case .event(let name) where name == MetricSettings.signupEvent: counted = 0.45
            case .event(let name):
                let share = DemoWorld.events[project.id]?.first { $0.name == name }?.peopleShare ?? 1
                counted = Double(book.events[name] ?? 0) * share / Double(max(1, book.newUsers))
            }
        }
        if project.metrics.newUsers == .firstSeen { counted *= scale }
        values[.newUsers] = (Double(book.newUsers) * counted).rounded()
        previous[.newUsers] = (Double(book.newUsersYesterday) * counted).rounded()
        for event in DemoWorld.events[project.id] ?? [] {
            let times = Double(book.events[event.name] ?? Int(event.perDay * fraction))
            values[.event(event.name, people: false)] = times
            values[.event(event.name, people: true)] = (times * event.peopleShare).rounded()
            if event.name == "$pageview" || event.name == "$screen" { values[.pageviews] = (times * scale).rounded() }
        }
        let total = values[.totalUsers] ?? 0
        let shares = DemoWorld.shares(project.id, counting: project.metrics.surfaces)
        let recent = board(for: project.id, days: PostHogQueries.recentDays, total: nil).days
        var snapshot = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: simulatedNow,
            dayStart: dayStart,
            values: values,
            previous: previous,
            dailyActive: recent.map { Int((Double($0.active.values.reduce(0, +)) * scale).rounded()) }.dropLast() + [Int(values[.activeToday] ?? 0)],
            platforms: PlatformCount.sorted(shares.mapValues { Int((total * $0).rounded()) }),
            hourlyReadAt: simulatedNow,
            countedAs: project.metrics.inEffect,
            userTally: UserTally(byPlatform: shares.mapValues { Int(((previous[.totalUsers] ?? 0) * $0).rounded()) }, before: dayStart)
        )
        let surfaces = project.metrics.surfaces ?? DemoWorld.surfaces(project.id)
        snapshot.surfaces = project.surfaceRows.map { surface in
            let share = DemoWorld.rowShare(of: surface, in: project.id, counting: surfaces)
            func part(_ value: Double?) -> Int { Int(((value ?? 0) * share).rounded()) }
            return SurfaceNumbers(id: surface.id, daily: snapshot.dailyActive.map { part(Double($0)) }, week: part(values[.activeWeek]), weekBefore: part(previous[.activeWeek]), month: part(values[.activeMonth]))
        }
        snapshot.traffic = demoTraffic(for: project, snapshot: snapshot, surfaces: surfaces, recent: recent, scale: scale)
        // Each surface's own numbers (`Metric.surface`); the total only for the users' surfaces.
        for surface in surfaces.shown {
            let share = DemoWorld.rowShare(of: surface, in: project.id, counting: surfaces)
            func part(_ value: Double?) -> Double { ((value ?? 0) * share).rounded() }
            snapshot[.surface(surface.id, .today)] = part(values[.activeToday])
            snapshot[.surface(surface.id, .week)] = part(values[.activeWeek])
            snapshot.previous[.surface(surface.id, .week)] = part(previous[.activeWeek])
            snapshot[.surface(surface.id, .month)] = part(values[.activeMonth])
            if surface.counted {
                snapshot[.surface(surface.id, .total)] = (total * (shares[surface.id] ?? 0)).rounded()
                snapshot.previous[.surface(surface.id, .total)] = ((previous[.totalUsers] ?? 0) * (shares[surface.id] ?? 0)).rounded()
            }
        }
        // RevenueCat's 28 days add up the same made-up days as the windows, so the two never disagree.
        var lastFourWeeks = 0.0
        if project.metrics.revenue != .none {
            // Today's own sales, then the made-up days before it that the 收入 tab lists (`history`).
            let days = (0..<SalesWindows.lookbackDays).map { offset -> (revenue: Double, orders: Double?) in
                guard offset > 0 else { return (book.revenue, Double(book.sales)) }
                let orders = DemoWorld.history(project.id, day: Calendar.current.date(byAdding: .day, value: -offset, to: dayStart)!, today: dayStart, pace: pace)
                return (orders.reduce(0) { $0 + $1.amount }, Double(orders.filter { !$0.isRefund }.count))
            }
            let windows = SalesWindows(newestFirst: days)
            lastFourWeeks = days.prefix(28).reduce(0) { $0 + $1.revenue }
            snapshot.values.merge(windows.values) { $1 }
            snapshot.previous.merge(windows.previous) { $1 }
            if let months = revenueMonths(for: project) {
                snapshot.values.merge(months.values) { $1 }
                snapshot.previous.merge(months.previous) { $1 }
            }
            if project.revenueConnector == .posthog {
                let rest = max(0, 1 - fraction)
                let revenue = RollingPair(days[0].revenue + days[1].revenue * rest,
                                          previous: days[1].revenue * (1 - rest) + days[2].revenue * rest)
                let orders = days.map { $0.orders ?? 0 }
                snapshot.traffic?.rollingDay?.revenue = revenue
                snapshot.traffic?.rollingDay?.orders = RollingPair(orders[0] + (orders[1] * rest).rounded(),
                    previous: (orders[1] * (1 - rest) + orders[2] * rest).rounded())
            }
            snapshot.revenueSource = project.revenueConnector
        }
        if project.revenueCat != nil {
            snapshot[.mrr] = 87
            snapshot[.activeSubscriptions] = 47
            snapshot[.activeTrials] = 3
            snapshot[.revenueLast28Days] = (lastFourWeeks * 100).rounded() / 100
        }
        if project.hasStore {
            snapshot[.reviewsToAnswer] = Double(reviews.filter { $0.projectId == project.id && $0.needsReply }.count)
        }
        return snapshot
    }

    /// Deterministic hourly (today + rolling 24h) and 7-day traffic curves for demo mode, matching the snapshot's own
    /// headline numbers and moving smoothly when `advance` adds new users, active people or page views.
    private func demoTraffic(for project: Project, snapshot: ProjectSnapshot, surfaces: [ProjectSurface], recent: [ProjectBoard.Day], scale: Double) -> TrafficSnapshot {
        let clock = ProjectClock(now: simulatedNow, timeZoneIdentifier: project.reportingTimeZone)
        let hoursToday = max(1, min(24, clock.hoursSoFar))
        let hourStart = clock.todayStart.addingTimeInterval(Double(hoursToday - 1) * 3600)
        // Diurnal traffic weights across 24 hours (quiet overnight, peaks late morning & evening).
        let weights: [Double] = [
            0.22, 0.16, 0.12, 0.09, 0.10, 0.13, 0.18, 0.28,
            0.45, 0.62, 0.74, 0.71, 0.78, 0.73, 0.86, 0.82,
            0.88, 0.84, 0.79, 0.85, 0.92, 0.80, 0.56, 0.34
        ]

        func spread(total: Int, count: Int, shift: Double) -> [Int] {
            guard count > 0 else { return [] }
            guard total > 0 else { return Array(repeating: 0, count: count) }
            let raw = (0..<count).map { index in
                max(0.05, weights[index % 24] * (1.0 + sin(Double(index) * 1.3 + shift) * 0.1))
            }
            let sum = raw.reduce(0, +)
            var out = raw.map { Int((Double(total) * $0 / sum).rounded()) }
            let diff = total - out.reduce(0, +)
            out[count - 1] = max(0, out[count - 1] + diff)
            return out
        }

        func makeScope(
            todayUV: Int, prevUV: Int, todayPV: Int, prevPV: Int, todayNew: Int, prevNew: Int,
            weekUV: Int, weekUVPrev: Int, weekNew: Int, weekNewPrev: Int,
            dailyUV14: [Int], dailyNew14: [Int], seed: Double
        ) -> (today: TrafficBundle, rolling: TrafficBundle, week: TrafficBundle) {
            let yestUVFull = max(prevUV, Int((Double(max(1, prevUV)) / max(0.15, Double(hoursToday) / 24.0)).rounded()))
            let yestPVFull = max(prevPV, Int((Double(max(1, prevPV)) / max(0.15, Double(hoursToday) / 24.0)).rounded()))
            let yestNewFull = max(prevNew, Int((Double(max(1, prevNew)) / max(0.15, Double(hoursToday) / 24.0)).rounded()))

            let uvTodayPts = spread(total: max(todayUV, Int(Double(todayUV) * 1.45)), count: hoursToday, shift: seed)
            let uvYestPts = spread(total: max(yestUVFull, Int(Double(yestUVFull) * 1.45)), count: 24, shift: seed + 0.7)
            let pvTodayPts = spread(total: todayPV, count: hoursToday, shift: seed + 1.3)
            let pvYestPts = spread(total: yestPVFull, count: 24, shift: seed + 1.9)
            let newTodayPts = spread(total: todayNew, count: hoursToday, shift: seed + 2.4)
            let newYestPts = spread(total: yestNewFull, count: 24, shift: seed + 2.9)

            let uv24Pts = PostHogTraffic.rolling24(uvYestPts + uvTodayPts, hoursToday: hoursToday)
            let pv24Pts = PostHogTraffic.rolling24(pvYestPts + pvTodayPts, hoursToday: hoursToday)
            let new24Pts = PostHogTraffic.rolling24(newYestPts + newTodayPts, hoursToday: hoursToday)

            let pvRatio = todayUV > 0 ? max(1.5, Double(todayPV) / Double(todayUV)) : 3.2
            let dailyPV14 = dailyUV14.enumerated().map { idx, u in
                idx == dailyUV14.count - 1 ? todayPV : Int((Double(u) * pvRatio * (0.94 + Double(idx % 4) * 0.04)).rounded())
            }
            let last7UV = Array(dailyUV14.suffix(7))
            let prev7UV = dailyUV14.count >= 14 ? Array(dailyUV14.prefix(7)) : []
            let last7PV = Array(dailyPV14.suffix(7))
            let prev7PV = dailyPV14.count >= 14 ? Array(dailyPV14.prefix(7)) : []
            let last7New = Array(dailyNew14.suffix(7))
            let prev7New = dailyNew14.count >= 14 ? Array(dailyNew14.prefix(7)) : []

            let uv24Total = max(todayUV, Int((Double(todayUV) + Double(yestUVFull) * Double(24 - hoursToday) / 24.0 * 0.82).rounded()))
            let today = TrafficBundle(
                uv: TrafficSeries(total: todayUV, previousTotal: prevUV, points: uvTodayPts, previousPoints: uvYestPts),
                pv: TrafficSeries(total: todayPV, previousTotal: prevPV, points: pvTodayPts, previousPoints: pvYestPts),
                newUsers: TrafficSeries(total: todayNew, previousTotal: prevNew, points: newTodayPts, previousPoints: newYestPts)
            )
            let rolling = TrafficBundle(
                uv: TrafficSeries(total: uv24Total, previousTotal: yestUVFull, points: uv24Pts),
                pv: TrafficSeries(total: pv24Pts.reduce(0, +), previousTotal: yestPVFull, points: pv24Pts),
                newUsers: TrafficSeries(total: new24Pts.reduce(0, +), previousTotal: yestNewFull, points: new24Pts)
            )
            let week = TrafficBundle(
                uv: TrafficSeries(total: weekUV, previousTotal: weekUVPrev, points: last7UV, previousPoints: prev7UV),
                pv: TrafficSeries(total: last7PV.reduce(0, +), previousTotal: prev7PV.isEmpty ? nil : prev7PV.reduce(0, +), points: last7PV, previousPoints: prev7PV),
                newUsers: TrafficSeries(total: weekNew, previousTotal: weekNewPrev, points: last7New, previousPoints: prev7New)
            )
            return (today, rolling, week)
        }

        let todayUV = Int((snapshot.values[.activeToday] ?? 0).rounded())
        let prevUV = Int((snapshot.previous[.activeToday] ?? Double(todayUV) * 0.92).rounded())
        let todayPV = Int((snapshot.values[.pageviews] ?? Double(todayUV) * 3.4).rounded())
        let prevPV = Int((Double(todayPV) * 0.91).rounded())
        let todayNew = Int((snapshot.values[.newUsers] ?? 0).rounded())
        let prevNew = Int((snapshot.previous[.newUsers] ?? Double(todayNew) * 0.9).rounded())
        let weekUV = Int((snapshot.values[.activeWeek] ?? 0).rounded())
        let weekUVPrev = Int((snapshot.previous[.activeWeek] ?? 0).rounded())
        let weekNew = Int((snapshot.values[.newWeek] ?? 0).rounded())
        let weekNewPrev = Int((snapshot.previous[.newWeek] ?? 0).rounded())
        let dailyNew14 = Array(recent.map { Int((Double($0.new.values.reduce(0, +)) * scale).rounded()) }.dropLast()) + [todayNew]

        let rootSeed = Double(project.id.uuid.15 % 17) * 0.37
        let totalBundles = makeScope(
            todayUV: todayUV, prevUV: prevUV, todayPV: todayPV, prevPV: prevPV, todayNew: todayNew, prevNew: prevNew,
            weekUV: weekUV, weekUVPrev: weekUVPrev, weekNew: weekNew, weekNewPrev: weekNewPrev,
            dailyUV14: snapshot.dailyActive, dailyNew14: dailyNew14, seed: rootSeed
        )

        var surfacesToday: [String: TrafficBundle] = [:]
        var surfaces24Hours: [String: TrafficBundle] = [:]
        var surfacesWeek: [String: TrafficBundle] = [:]
        for (offset, surface) in project.surfaceRows.enumerated() {
            let share = DemoWorld.rowShare(of: surface, in: project.id, counting: surfaces)
            let sTodayUV = Int((Double(todayUV) * share).rounded())
            let sPrevUV = Int((Double(prevUV) * share).rounded())
            let sTodayPV = Int((Double(todayPV) * share * (surface.counted ? 1.0 : 0.65)).rounded())
            let sPrevPV = Int((Double(prevPV) * share * (surface.counted ? 1.0 : 0.65)).rounded())
            let sTodayNew = Int((Double(todayNew) * share).rounded())
            let sPrevNew = Int((Double(prevNew) * share).rounded())
            let sWeekUV = Int((Double(weekUV) * share).rounded())
            let sWeekUVPrev = Int((Double(weekUVPrev) * share).rounded())
            let sWeekNew = Int((Double(weekNew) * share).rounded())
            let sWeekNewPrev = Int((Double(weekNewPrev) * share).rounded())
            let sDailyUV14 = snapshot.dailyActive.map { Int((Double($0) * share).rounded()) }
            let sDailyNew14 = dailyNew14.map { Int((Double($0) * share).rounded()) }
            let sb = makeScope(
                todayUV: sTodayUV, prevUV: sPrevUV, todayPV: sTodayPV, prevPV: sPrevPV, todayNew: sTodayNew, prevNew: sPrevNew,
                weekUV: sWeekUV, weekUVPrev: sWeekUVPrev, weekNew: sWeekNew, weekNewPrev: sWeekNewPrev,
                dailyUV14: sDailyUV14, dailyNew14: sDailyNew14, seed: rootSeed + Double(offset + 1) * 1.13
            )
            surfacesToday[surface.id] = sb.today
            surfaces24Hours[surface.id] = sb.rolling
            surfacesWeek[surface.id] = sb.week
        }

        let range = totalBundles.rolling
        func pair(_ series: TrafficSeries) -> RollingPair {
            RollingPair(Double(series.total), previous: series.previousTotal.map(Double.init))
        }
        let growth: Int
        if project.metrics.newUsers == .firstSeen {
            growth = range.newUsers.total
        } else {
            let today = (snapshot[.totalUsers] ?? 0) - (snapshot.previous[.totalUsers] ?? 0)
            let yesterday = Double(dailyNew14.dropLast().last ?? 0) * 1.3
            growth = Int((today + yesterday * Double(24 - hoursToday) / 24).rounded())
        }
        return TrafficSnapshot(
            hourStart: hourStart,
            hoursToday: hoursToday,
            today: totalBundles.today,
            last24Hours: range,
            rollingDay: RollingDay(active: pair(range.uv), visits: pair(range.pv), newUsers: pair(range.newUsers), firstUsers: growth),
            week: totalBundles.week,
            surfacesToday: surfacesToday,
            surfaces24Hours: surfaces24Hours,
            surfacesWeek: surfacesWeek
        )
    }

    /// On-demand 30-day traffic curve for demo mode, with the 30 days before drawn from the same board as live reads do.
    public func trafficMonth(for project: Project) -> TrafficMonth? {
        guard project.posthog != nil, let snap = snapshot(for: project) else { return nil }
        let surfaces = project.metrics.surfaces ?? DemoWorld.surfaces(project.id)
        let scale = DemoWorld.scale(project.id, counting: project.metrics.surfaces)
        let days60 = board(for: project.id, days: 60, total: nil).days
        let todayUV = Int((snap.values[.activeToday] ?? 0).rounded())
        let todayPV = Int((snap.values[.pageviews] ?? Double(todayUV) * 3.4).rounded())
        let todayNew = Int((snap.values[.newUsers] ?? 0).rounded())
        let pvRatio = todayUV > 0 ? max(1.5, Double(todayPV) / Double(todayUV)) : 3.2

        let uvAll = Array(days60.map { Int((Double($0.active.values.reduce(0, +)) * scale).rounded()) }.dropLast()) + [todayUV]
        let newAll = Array(days60.map { Int((Double($0.new.values.reduce(0, +)) * scale).rounded()) }.dropLast()) + [todayNew]
        let pvAll = uvAll.enumerated().map { idx, u in
            idx == uvAll.count - 1 ? todayPV : Int((Double(u) * pvRatio * (0.93 + Double(idx % 5) * 0.03)).rounded())
        }
        let uvNow = Double(uvAll.suffix(30).reduce(0, +))
        let uvBefore = Double(uvAll.prefix(uvAll.count - 30).reduce(0, +))
        let monthUVTotal = Int((snap.values[.activeMonth] ?? uvNow * 0.4).rounded())
        /// Like a live read: the last 30 days, the 30 before for the dashed curve, and exact UV kept in step with them.
        func series(_ all: [Int], share: Double = 1, total uv: Int? = nil) -> TrafficSeries {
            let scaled = all.map { Int((Double($0) * share).rounded()) }
            let points = Array(scaled.suffix(30))
            let before = Array(scaled.prefix(scaled.count - 30))
            let previous = uv.map { uvNow > 0 ? Int((Double($0) * uvBefore / uvNow).rounded()) : 0 } ?? before.reduce(0, +)
            return TrafficSeries(total: uv ?? points.reduce(0, +), previousTotal: previous, points: points, previousPoints: before)
        }
        let total = TrafficBundle(uv: series(uvAll, total: monthUVTotal), pv: series(pvAll), newUsers: series(newAll))
        var bySurface: [String: TrafficBundle] = [:]
        for surface in project.surfaceRows {
            let share = DemoWorld.rowShare(of: surface, in: project.id, counting: surfaces)
            bySurface[surface.id] = TrafficBundle(
                uv: series(uvAll, share: share, total: Int((Double(monthUVTotal) * share).rounded())),
                pv: series(pvAll, share: share * (surface.counted ? 1.0 : 0.65)),
                newUsers: series(newAll, share: share)
            )
        }
        return TrafficMonth(readAt: simulatedNow, countedAs: project.metrics.inEffect, total: total, surfaces: bySurface)
    }

    /// A refresh in the failure scenario: Pocket Ferry's RevenueCat answers nothing, so its numbers stay where the last
    /// refresh left them (`RefreshCache.land`).
    public func failing(_ snapshot: ProjectSnapshot, for project: Project) -> ProjectSnapshot {
        guard scenario == .failure, project.id == DemoWorld.ferryId else { return snapshot }
        var failed = snapshot
        failed.failures = [SourceFailure(connector: .revenueCat, message: SourceError.http(.revenueCat, 503, String(localized: "服务暂时不可用", bundle: .module)).localizedDescription, kind: .serverError)]
        failed.values = failed.values.filter { !$0.key.connectors(in: project).contains(.revenueCat) }
        return failed
    }

    /// The project's reviews in each store it connects, as a refresh reads them.
    public func reviews(of project: Project) -> [ConnectorID: [Review]] {
        let own = reviews.filter { $0.projectId == project.id }
        var byStore: [ConnectorID: [Review]] = [:]
        if project.appStore != nil { byStore[.appStore] = own.filter { $0.platform == .appStore } }
        if project.googlePlay != nil { byStore[.googlePlay] = own.filter { $0.platform == .googlePlay } }
        return byStore
    }

    /// The demo apps' App Store ratings by storefront, by app id: what their listings and rating numbers show.
    static let appStoreRegions: [String: [RegionRating]] = [
        "1": [
            RegionRating(country: "us", rating: 4.7, count: 812, stars: [21, 12, 30, 118, 631]),
            RegionRating(country: "jp", rating: 4.5, count: 296, stars: [9, 6, 14, 69, 198]),
            RegionRating(country: "gb", rating: 4.6, count: 176, stars: [5, 4, 9, 33, 125]),
            RegionRating(country: "de", rating: 4.4, count: 64, stars: [3, 2, 4, 15, 40]),
            RegionRating(country: "br", rating: 4.8, count: 21, stars: [0, 0, 1, 3, 17])
        ],
        "2": [
            RegionRating(country: "us", rating: 4.3, count: 241, stars: [14, 7, 15, 52, 153]),
            RegionRating(country: "ca", rating: 4.4, count: 77, stars: [3, 2, 6, 17, 49])
        ]
    ]

    /// The demo apps' Android vitals, by package. Atlas is past Google's crash threshold, so the demo shows how a card
    /// marks it.
    static let vitals: [String: (crash: Double, anr: Double)] = [
        "com.example.lumen": (0.0031, 0.0012),
        "com.example.atlas": (0.0127, 0.0021)
    ]

    /// The average over `regions`, weighted by how many ratings each has, as the App Store's own is.
    static func rating(_ regions: [RegionRating]) -> Double? {
        PublicAppStoreClient.average(regions.map { PublicApp(id: $0.country, name: "", bundleId: "", rating: $0.rating, ratingCount: $0.count ?? 0) })
    }

    /// What the demo projects' stores show: Lumen in both stores, Pocket Ferry with a version in review, and Quiet
    /// Atlas on Google Play only, its crash rate past Google's threshold like its card.
    public func listings(for project: Project, at now: Date) -> StoreListings {
        let day: TimeInterval = 86_400
        func appStore(_ regions: [RegionRating], version: String, released: TimeInterval, release: AppRelease) -> StoreListing {
            var listing = StoreListing(
                rating: Self.rating(regions),
                ratingCount: regions.compactMap(\.count).reduce(0, +), stars: StoreListing.summed(regions.map(\.stars)), regions: regions,
                version: version, updated: now.addingTimeInterval(-released * day), release: release, releaseReadAt: now, readAt: now, pagesReadAt: now, sweptAt: now
            )
            listing.versionReadAt = now
            listing.versionCountry = regions.first?.country
            // The generated bins and the region counts describe the same snapshot.
            for index in listing.regions.indices { listing.regions[index].starsCount = regions[index].count }
            return listing
        }
        /// Google Play gives each country its own average and the whole store's count, never one average.
        func googlePlay(_ package: String, _ count: Int, _ regions: [RegionRating], updated: TimeInterval, installs: String) -> StoreListing {
            StoreListing(
                ratingCount: count, regions: regions, updated: now.addingTimeInterval(-updated * day), installs: installs,
                crashRate: Self.vitals[package]?.crash, anrRate: Self.vitals[package]?.anr, readAt: now, pagesReadAt: now, sweptAt: now
            )
        }
        var listings = StoreListings()
        switch project.id {
        case DemoWorld.lumenId:
            listings.appStore = appStore(Self.appStoreRegions["1"] ?? [], version: "3.2.0", released: 6, release: AppRelease(version: "3.2.0", state: .live))
            listings.googlePlay = googlePlay("com.example.lumen", 612, [
                RegionRating(country: "us", rating: 4.4, count: nil, stars: [31, 14, 37, 106, 424]),
                RegionRating(country: "in", rating: 4.2, count: nil, stars: [43, 18, 37, 98, 416]),
                RegionRating(country: "br", rating: 4.6, count: nil, stars: [18, 6, 24, 92, 472])
            ], updated: 9, installs: "50K+")
        case DemoWorld.ferryId:
            listings.appStore = appStore(Self.appStoreRegions["2"] ?? [], version: "2.4.1", released: 23, release: AppRelease(version: "2.5.0", state: .inReview))
        case DemoWorld.atlasId:
            listings.googlePlay = googlePlay("com.example.atlas", 96, [
                RegionRating(country: "gb", rating: 4.1, count: nil, stars: [8, 4, 7, 21, 56])
            ], updated: 3, installs: "10K+")
        default:
            break
        }
        return listings
    }

    /// The demo project's surfaces with today's people on each, as the surfaces page shows them: the same numbers
    /// as the card's surface rows and its active today.
    public func surfaceReading(for project: Project) -> SurfaceReading {
        let surfaces = project.metrics.surfaces ?? DemoWorld.surfaces(project.id)
        guard let book = books.first(where: { $0.projectId == project.id }) else { return SurfaceReading(surfaces: surfaces) }
        let counted = (Double(book.active) * DemoWorld.scale(project.id, counting: surfaces)).rounded()
        let today = Dictionary(surfaces.map { surface -> (String, Int) in
            (surface.id, Int((counted * DemoWorld.rowShare(of: surface, in: project.id, counting: surfaces)).rounded()))
        }, uniquingKeysWith: +)
        return SurfaceReading(surfaces: surfaces, today: today)
    }

    /// The demo project's events, as the event picker lists them.
    public func eventStats(for projectId: UUID) -> [EventStat] {
        (DemoWorld.events[projectId] ?? []).map { event in
            let times = Int(event.perDay * 7 * 0.93)
            return EventStat(name: event.name, people: Int(Double(times) * event.peopleShare), times: times)
        }.sorted { $0.people > $1.people }
    }

    /// The demo's events that carry a number: a project's `purchase`, at about the price of a month of Pro, and
    /// `review_finished` with the cards reviewed, a number that is not money.
    public func revenueEvents(for project: Project) -> [RevenueEvent] {
        guard project.posthog != nil else { return [] }
        let sent = DemoWorld.events[project.id] ?? []
        let surfaces = project.metrics.surfaces?.shown.map(\.id) ?? []
        let found: [(name: String, property: String, money: Bool, each: Double)] = [("purchase", "value", true, 9.99), ("review_finished", "total", false, 24)]
        return RevenueEvent.ordered(found.compactMap { event in
            guard let perDay = sent.first(where: { $0.name == event.name })?.perDay else { return nil }
            let count = Int(perDay * Double(RevenueEvent.days))
            return RevenueEvent(event: event.name, property: event.property, hasCurrency: event.money, count: count, sum: Double(count) * event.each, surfaces: surfaces)
        })
    }

    /// The demo's payment events: its `purchase`, the one event that carries money.
    public func paymentEvents(for project: Project) -> [PaymentEvent] {
        revenueEvents(for: project).filter(\.isMoney).map {
            PaymentEvent(event: $0.event, amount: $0.property, surfaces: $0.surfaces, count: $0.count * PaymentEvent.days / RevenueEvent.days)
        }
    }

    public mutating func markReplied(_ reviewId: String, text: String, at date: Date) {
        guard let index = reviews.firstIndex(where: { $0.id == reviewId }) else { return }
        reviews[index].reply = ReviewReply(text: text, date: date, pending: reviews[index].platform == .appStore)
    }

    /// Made-up history ending today, deterministic per project so the charts are stable: each day's active and new
    /// people by platform, totals worked back from `total`, revenue, and 11 weeks of new and returning people. A day
    /// reads the same in every window (the cards' two weeks, a chart's month, 问问's longer reads): its noise comes
    /// from the date, and the last two weeks climb to today's pace from a flat level before them.
    public func board(for projectId: UUID, days: Int, total: [String: Int]?, calendar: Calendar = .current) -> ProjectBoard {
        board(for: projectId, days: days, total: total, calendar: calendar, includeRevenue: true)
    }

    /// Event reads need activity and signups, not the simulated order history for each day.
    func board(for projectId: UUID, days: Int, total: [String: Int]?, calendar: Calendar = .current, includeRevenue: Bool) -> ProjectBoard {
        guard let book = books.first(where: { $0.projectId == projectId }) else { return ProjectBoard(days: [], weeks: [], platforms: []) }
        let climb = Double(PostHogQueries.recentDays - 1)
        let project = DemoWorld.projects.first { $0.id == projectId }
        let hasRevenue = includeRevenue && project?.metrics.revenue != MetricSettings.Revenue.none
        let shares = DemoWorld.shares(projectId, counting: project?.metrics.surfaces)
        func split(_ count: Int) -> [String: Int] { shares.mapValues { Int((Double(count) * $0).rounded()) } }
        var boardDays = (0..<days).map { offset -> ProjectBoard.Day in
            let day = calendar.date(byAdding: .day, value: offset - (days - 1), to: dayStart)!
            if offset == days - 1 {
                return ProjectBoard.Day(day: day, active: split(book.active), new: split(book.newUsers), revenue: hasRevenue ? book.revenue : nil)
            }
            let weekday = calendar.component(.weekday, from: day)
            let weekend = weekday == 1 || weekday == 7 ? 0.82 : 1
            let trend = 0.78 + 0.22 * max(0, climb - Double(days - 1 - offset)) / climb
            // Seeded from the id's bytes and the date: `hashValue` changes on every launch.
            let number = Int((day.timeIntervalSince1970 / 86_400).rounded())
            var generator = SplitMix64(seed: UInt64(projectId.uuid.15) << 40 ^ UInt64(projectId.uuid.14) << 32 ^ UInt64(bitPattern: Int64(number)) ^ 0xB0A2D)
            let noise = Double.random(in: 0.9...1.1, using: &generator)
            let users = Int(book.pace.yesterdayTotal * trend * weekend * noise)
            let revenue = hasRevenue ? DemoWorld.history(projectId, day: day, today: dayStart, pace: book.pace, calendar: calendar).reduce(0) { $0 + $1.amount } : nil
            return ProjectBoard.Day(day: day, active: split(Int(book.pace.activePerDay * trend * weekend * noise)), new: split(users), revenue: revenue)
        }
        if let total {
            let totals = ProjectBoard.totals(now: total, firstSeen: boardDays.map(\.new))
            for index in boardDays.indices { boardDays[index].total = totals[index] }
        }
        let weeks = (0..<11).map { index -> ProjectBoard.Week in
            let start = calendar.date(byAdding: .day, value: (index - 10) * 7, to: dayStart)!
            let growth = 0.55 + 0.45 * Double(index) / 10
            let partial = index == 10 ? 0.6 : 1
            return ProjectBoard.Week(
                start: start,
                new: Int(book.pace.yesterdayTotal * 7 * growth * partial),
                returning: Int(book.pace.activePerDay * 2.6 * growth * partial)
            )
        }
        return ProjectBoard(days: boardDays, weeks: weeks, platforms: ProjectBoard.order(shares.mapValues { Int($0 * 1000) }))
    }

    // MARK: Building blocks

    static func poisson(_ lambda: Double, random: inout some RandomNumberGenerator) -> Int {
        guard lambda > 0 else { return 0 }
        if lambda > 30 {
            // Normal approximation keeps big demo projects fast.
            let u1 = Double.random(in: 0.0001...1, using: &random), u2 = Double.random(in: 0...1, using: &random)
            let z = (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
            return max(0, Int((lambda + z * lambda.squareRoot()).rounded()))
        }
        let limit = exp(-lambda)
        var k = 0
        var p = 1.0
        repeat {
            k += 1
            p *= Double.random(in: 0...1, using: &random)
        } while p > limit
        return k - 1
    }

    // MARK: The 收入 tab

    /// The 收入 tab's detail of a demo project: today's orders as they came in, the made-up days before (`history`)
    /// that the snapshot's windows add up too, and Pocket Ferry's subscriptions.
    public func revenueDetail(for project: Project, calendar: Calendar = .current) -> RevenueDetail? {
        guard let book = books.first(where: { $0.projectId == project.id }) else { return nil }
        let takesRevenue = project.metrics.revenue != .none
        guard takesRevenue || project.revenueCat != nil else { return nil }
        let days = takesRevenue ? (0..<RevenueDetail.span).map { offset in
            DemoWorld.day(offset == 0 ? book.orders : DemoWorld.history(project.id, day: calendar.date(byAdding: .day, value: -offset, to: dayStart)!, today: dayStart, pace: book.pace, calendar: calendar))
        } : []
        var detail = RevenueDetail(projectId: project.id, days: days, subscriptions: project.revenueCat == nil ? nil : DemoWorld.subscriptions(at: simulatedNow))
        if project.stripe != nil { detail.stripeSubscriptions = .sample }
        return detail
    }

    /// A demo project's months: this month's days as the 收入 tab lists them, then earlier months made up from the last
    /// 30 days' split, smaller the further back, to the month each project started selling.
    public func revenueMonths(for project: Project, calendar: Calendar = .current) -> RevenueMonths? {
        guard project.metrics.revenue != .none, let detail = revenueDetail(for: project, calendar: calendar), !detail.days.isEmpty else { return nil }
        let zone = calendar.timeZone
        let starts = RevenueMonths.monthStarts(now: simulatedNow, in: zone)
        guard let current = starts.first else { return nil }
        let reach = project.id == Self.lumenId ? 26 : project.id == Self.ferryId ? 15 : 8
        let thisMonth = detail.days.indices.filter { calendar.date(byAdding: .day, value: -$0, to: dayStart).map { $0 >= current } ?? false }
        var recent = detail.total(0..<RevenueDetail.span)
        recent.sales = []
        var random = SplitMix64(seed: UInt64(project.id.uuid.15) << 8 ^ 0x5EA5)
        var byMonth: [String: RevenueDetail.Day] = [:]
        var now = RevenueDetail.Day()
        for index in thisMonth { now.add(detail.days[index]) }
        now.sales = []
        byMonth[RevenueMonths.key(current, in: zone)] = now
        for back in 1..<min(reach, starts.count) {
            // Grew about 6% a month, with a quieter first few months.
            let scale = pow(0.94, Double(back - 1)) * Double.random(in: 0.85...1.12, using: &random) * (back > reach - 3 ? 0.4 : 1)
            var month = RevenueDetail.Day(
                revenue: (recent.revenue * scale * 100).rounded() / 100,
                orders: Int((Double(recent.orders) * scale).rounded()),
                proceeds: recent.proceeds.map { ($0 * scale * 100).rounded() / 100 }
            )
            month.split = recent.split.mapValues { parts in
                parts.mapValues { RevenueDetail.Slice(revenue: ($0.revenue * scale * 100).rounded() / 100, orders: Int((Double($0.orders) * scale).rounded())) }
            }
            byMonth[RevenueMonths.key(starts[back], in: zone)] = month
        }
        return RevenueMonths.from(byMonth, projectId: project.id, now: simulatedNow, in: zone)
    }

    /// A day of the 收入 tab from its orders.
    static func day(_ orders: [Order]) -> RevenueDetail.Day {
        var day = RevenueDetail.Day(proceeds: orders.contains { $0.proceeds == nil } ? nil : 0)
        for order in orders {
            var split: [RevenueDetail.Split: [String: RevenueDetail.Slice]] = [:]
            let slice = RevenueDetail.Slice(revenue: order.amount, orders: order.isRefund ? 0 : 1)
            split[.country] = [order.country ?? "unknown": slice]
            split[.plan] = [order.plan ?? order.product ?? "unknown": slice]
            if let kind = order.kind { split[.kind] = [kind.rawValue: slice] }
            if let store = order.store { split[.store] = [store: slice] }
            day.add(RevenueDetail.Day(revenue: order.amount, orders: slice.orders, proceeds: order.proceeds, split: split, sales: [order]))
        }
        return day
    }

    /// The made-up orders of an earlier day, the same whenever they are asked for: about the project's usual day of
    /// sales at its usual order size, a few less at weekends. Pocket Ferry's month has one refund; Lumen Notes's Pro
    /// yearly cost less before its price rise and in its launch-week sale, which brought extra orders (`DemoWork`).
    static func history(_ projectId: UUID, day: Date, today: Date, pace: Pace, calendar: Calendar = .current) -> [Order] {
        guard pace.salesPerMinute > 0 else { return [] }
        let number = Int((day.timeIntervalSince1970 / 86_400).rounded())
        var random = SplitMix64(seed: UInt64(projectId.uuid.15) << 40 ^ UInt64(projectId.uuid.14) << 32 ^ UInt64(truncatingIfNeeded: number))
        let weekday = calendar.component(.weekday, from: day)
        let perDay = pace.salesPerMinute * 1440 * pace.averageOrder / (projectId == ferryId ? 7.04 : 114.4) * (weekday == 1 || weekday == 7 ? 0.8 : 1)
        var orders = (0..<poisson(perDay, random: &random)).map { index in
            demoOrder(projectId, at: day.addingTimeInterval(Double.random(in: 7 * 3600...23 * 3600, using: &random)), random: &random, id: "demo:\(number):\(index)")
        }
        if projectId == ferryId, number % 30 == 7 {
            orders.append(ferryOrder(id: "demo:\(number):refund", at: day, plan: "P1Y", kind: .new, amount: -24.99, country: "ES", store: "app_store"))
        }
        if projectId == lumenId {
            let offset = -(calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: today).day ?? 0)
            let yearly = PostHogQueries.planName("Pro", yearly: true)
            let sale = DemoWork.saleDays.contains(offset)
            let price = sale ? DemoWork.salePrice : offset < DemoWork.priceRiseDay ? DemoWork.oldPrice : 192
            for index in orders.indices where orders[index].product == yearly { orders[index].amount = price }
            if sale {
                orders += (0..<(DemoWork.saleOrders(offset) + poisson(4, random: &random))).map { index in
                    var order = demoOrder(projectId, at: day.addingTimeInterval(Double.random(in: 7 * 3600...23 * 3600, using: &random)), random: &random, id: "demo:\(number):sale\(index)")
                    order.product = yearly
                    order.amount = DemoWork.salePrice
                    return order
                }
            }
        }
        return orders.sorted { $0.date > $1.date }
    }

    /// Pocket Ferry's subscriptions: monthly revenue drifting up to the 87 its card shows, with a few new and lost
    /// subscriptions a week.
    static func subscriptions(at now: Date) -> RevenueDetail.Subscriptions {
        var random = SplitMix64(seed: 0xFE77)
        let mrr = (0...RevenueDetail.span).map { offset in offset == 0 ? 87 : ((87 - Double(offset) * 0.21 + Double.random(in: -2.5...2.5, using: &random)) * 100).rounded() / 100 }
        let started = (0..<RevenueDetail.span).map { _ in poisson(0.35, random: &random) }
        let churned = (0..<RevenueDetail.span).map { _ in poisson(0.25, random: &random) }
        return RevenueDetail.Subscriptions(active: 47, renewing: 31, cancelling: 15, billingIssue: 1, mrr: mrr, started: started, churned: churned, readAt: now)
    }

    /// A made-up customer for one of Pocket Ferry's orders, the same each time it is opened: when they arrived, what
    /// they paid before and where. A row of orders that could not be told apart finds no one, as with RevenueCat.
    static func payers(of order: Order, now: Date = Date()) -> Payer.Lookup {
        guard order.count == nil else { return .notFound }
        var seed: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in order.id.utf8 { seed = (seed ^ UInt64(byte)) &* 0x100_0000_01B3 }
        var random = SplitMix64(seed: seed)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let store = order.store ?? "app_store", plan = order.plan ?? "P1M"
        let product = "ferry." + (plan == "P1Y" ? "yearly" : plan == "lifetime" ? "lifetime" : "monthly")
        let rates: [String: (Double, String)] = [
            "DE": (0.92, "EUR"), "FR": (0.92, "EUR"), "ES": (0.92, "EUR"), "FI": (0.92, "EUR"), "GB": (0.79, "GBP"),
            "JP": (150, "JPY"), "KR": (1330, "KRW"), "BR": (5.1, "BRL"), "IN": (83, "INR")
        ]
        let (rate, currency) = rates[order.country ?? ""] ?? (1, "USD")
        let paidAt = min(now, order.date.addingTimeInterval(.random(in: 7 * 3600...22 * 3600, using: &random)))
        func expiry(_ date: Date) -> Date? {
            plan == "lifetime" ? nil : calendar.date(byAdding: plan == "P1Y" ? .year : .month, value: 1, to: date)
        }
        func payment(_ index: Int, _ kind: Payer.Payment.Kind, _ date: Date, _ amount: Double) -> Payer.Payment {
            let local = ["JPY", "KRW"].contains(currency) ? (amount * rate).rounded() : (amount * rate * 100).rounded() / 100
            return Payer.Payment(
                id: "\(order.id):\(index)", kind: kind, date: date, amount: amount, local: local, currency: currency, product: product,
                store: store, country: order.country, expires: kind == .refund ? nil : expiry(date)
            )
        }
        let kind: Payer.Payment.Kind = switch order.kind {
        case _ where order.isRefund: .refund
        case .renewal: .renewal
        case .purchase: .purchase
        default: .first
        }
        let paid = payment(0, kind, paidAt, order.amount)
        var payments = [paid]
        switch kind {
        case .renewal:
            let months = Int.random(in: 1...7, using: &random)
            for month in 1...months {
                let date = calendar.date(byAdding: plan == "P1Y" ? .year : .month, value: -month, to: paidAt)!
                payments.append(payment(month, month == months ? .first : .renewal, date, order.amount))
            }
        case .refund:
            payments.append(payment(1, .first, paidAt.addingTimeInterval(-.random(in: 2...9, using: &random) * 86_400), -order.amount))
        default:
            break
        }
        if plan != "lifetime", Bool.random(using: &random), let first = payments.last {
            payments.append(payment(payments.count, .trial, first.date.addingTimeInterval(-3 * 86_400), 0))
        }
        let firstSeen = payments.last!.date.addingTimeInterval(-.random(in: 600...(18 * 86_400), using: &random))
        let payer = Payer(
            id: "$RCAnonymousID:" + String(format: "%016llx", random.next()),
            email: Bool.random(using: &random) ? "rider\(Int.random(in: 100...999, using: &random))@example.com" : nil,
            firstSeen: firstSeen, lastSeen: min(now, paidAt.addingTimeInterval(.random(in: 0...(2 * 86_400), using: &random))),
            country: order.country, platform: store == "play_store" ? "android" : "iOS", appVersion: "2.4.1",
            payments: payments, order: paid,
            renewing: kind == .purchase ? nil : kind == .refund ? false : Double.random(in: 0...1, using: &random) < 0.8
        )
        return .found([payer])
    }

    /// One of Pocket Ferry's sales as RevenueCat shows them: known by its day, with the store's cut taken off.
    static func ferryOrder(id: String, at date: Date, plan: String, kind: Order.Kind, amount: Double, country: String, store: String) -> Order {
        let kept = store == "play_store" ? 0.85 : 0.7
        return Order(
            id: id, projectId: ferryId, date: Calendar.current.startOfDay(for: date), amount: amount, product: nil, country: country, kind: kind,
            plan: plan, store: store, proceeds: ((amount * kept) * 100).rounded() / 100, dayOnly: true
        )
    }

    static func demoOrder(_ projectId: UUID, at date: Date, random: inout some RandomNumberGenerator, id: String? = nil) -> Order {
        if projectId == ferryId {
            let plans: [(plan: String, amount: Double, kind: Order.Kind?)] = [("P1M", 2.99, nil), ("P1M", 2.99, nil), ("P1M", 2.99, nil), ("P1Y", 24.99, .new), ("lifetime", 39.99, .purchase)]
            let item = plans.randomElement(using: &random)!
            let countries = ["US", "US", "DE", "JP", "GB", "FR", "BR", "IN", "ES", "KR"]
            return ferryOrder(
                id: id ?? UUID().uuidString, at: date, plan: item.plan, kind: item.kind ?? (Bool.random(using: &random) ? .renewal : .new),
                amount: item.amount, country: countries.randomElement(using: &random)!, store: Double.random(in: 0...1, using: &random) < 0.7 ? "app_store" : "play_store"
            )
        }
        if projectId == atlasId {
            return Order(id: id ?? UUID().uuidString, projectId: projectId, date: date, amount: 12, product: nil, country: "US", store: "stripe", proceeds: 11.35)
        }
        let catalog: [(String, Double)] = [
            (PostHogQueries.planName("Pro", yearly: false), 20), (PostHogQueries.planName("Pro", yearly: false), 20),
            (PostHogQueries.planName("Plus", yearly: false), 40), (PostHogQueries.planName("Pro", yearly: true), 192),
            (PostHogQueries.planName("Max", yearly: false), 300)
        ]
        let countries = ["US", "JP", "HK", "SG", "DE", "GB", "KR", "TW", "FR", "CA"]
        let item = catalog.randomElement(using: &random)!
        return Order(
            id: id ?? UUID().uuidString,
            projectId: projectId,
            date: date,
            amount: item.1,
            product: item.0,
            country: countries.randomElement(using: &random)
        )
    }

    static func demoReviews(now: Date) -> [Review] {
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        return [
            Review(storeId: "d1", platform: .appStore, projectId: lumenId, rating: 1, title: "Sync lost my notes",
                   body: "After the last update two notebooks disappeared on my iPad. They are still on my phone. Please fix sync, I pay for this.",
                   author: "marta_k", territory: "POL", createdAt: ago(1.2)),
            Review(storeId: "d2", platform: .appStore, projectId: lumenId, rating: 5, title: "Finally a calm notes app",
                   body: "Fast, quiet, and the search is great. Would love a dark icon.",
                   author: "quietreader", territory: "USA", createdAt: ago(3.5)),
            Review(storeId: "d3", platform: .googlePlay, projectId: lumenId, rating: 2,
                   body: "La app se cierra cuando adjunto un PDF grande. Por lo demás me gusta mucho.",
                   author: "Diego R.", language: "es_ES", createdAt: ago(5),
                   appVersion: "3.4.1", device: "Samsung Galaxy S23", system: "Android 14", helpful: 12),
            Review(storeId: "d4", platform: .appStore, projectId: lumenId, rating: 4, title: "良い", // l10n-ignore: a Japanese review
                   body: "シンプルで使いやすいです。ウィジェットがもっと大きいと嬉しいです。", // l10n-ignore
                   author: "haru", territory: "JPN", createdAt: ago(9)),
            Review(storeId: "d5", platform: .appStore, projectId: lumenId, rating: 3, title: "Subscription price",
                   body: "Good app but the yearly price went up without notice. A student discount would help.",
                   author: "lin.w", territory: "GBR", createdAt: ago(20),
                   reply: ReviewReply(text: "Thanks for telling us. We now offer 50% off for students; write to us and we will set it up.", date: ago(18), pending: false)),
            Review(storeId: "d6", platform: .googlePlay, projectId: lumenId, rating: 5,
                   body: "Найкращий застосунок для нотаток, яким я користувався. Дякую!",
                   author: "Олена", language: "uk_UA", createdAt: ago(26),
                   appVersion: "3.4.1", device: "Google Pixel 8", system: "Android 15", helpful: 2),
            Review(storeId: "d7", platform: .appStore, projectId: ferryId, rating: 2, title: "Widget doesn't update",
                   body: "The departure widget shows yesterday's times until I open the app.",
                   author: "commuter88", territory: "CAN", createdAt: ago(4)),
            Review(storeId: "d8", platform: .appStore, projectId: ferryId, rating: 5, title: "Saves my mornings",
                   body: "Exactly what I needed for the island ferries. Offline mode works perfectly.",
                   author: "seabird", territory: "NZL", createdAt: ago(30),
                   reply: ReviewReply(text: "This made our day. Safe crossings!", date: ago(29), pending: false)),
            Review(storeId: "d9", platform: .appStore, projectId: ferryId, rating: 1, title: "Wrong timetable",
                   body: "Sunday schedule is wrong for the 7:40 boat. I missed it.",
                   author: "pt_r", territory: "PRT", createdAt: ago(40)),
            Review(storeId: "d10", platform: .googlePlay, projectId: atlasId, rating: 4,
                   body: "Lovely maps and very calm design. Please add hiking trails for Scotland.",
                   author: "Ewan", language: "en_GB", createdAt: ago(7),
                   appVersion: "2.0.3", device: "OnePlus 12", system: "Android 14"),
            Review(storeId: "d11", platform: .googlePlay, projectId: atlasId, rating: 3,
                   body: "Schöne App, aber die Offline-Karten brauchen zu viel Speicher.",
                   author: "Jonas", language: "de_DE", createdAt: ago(31),
                   appVersion: "2.0.3", device: "Samsung Galaxy A54", system: "Android 14", helpful: 5)
        ]
    }
}

/// Small deterministic generator for stable demo history and reproducible tests.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
