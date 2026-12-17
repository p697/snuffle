import Foundation
import Testing
@testable import SnuffleKit

/// Real-account checks with the same clients the app uses. Each one runs only when its environment variables are
/// set, and prints counts, never keys or review text. Example:
///
///     SNUFFLE_LIVE_ASC_ISSUER=… SNUFFLE_LIVE_ASC_KEY_ID=… SNUFFLE_LIVE_ASC_P8=/path/AuthKey.p8 swift test --filter LiveSmoke
@Suite("Live smoke", .serialized)
struct LiveSmokeTests {
    let env = ProcessInfo.processInfo.environment

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_ASC_P8"] != nil))
    func appStoreConnectAppsAndReviews() async throws {
        let pem = try String(contentsOfFile: env["SNUFFLE_LIVE_ASC_P8"]!, encoding: .utf8)
        let client = AppStoreConnectClient(token: try AppStoreConnectToken(issuerId: env["SNUFFLE_LIVE_ASC_ISSUER"]!, keyId: env["SNUFFLE_LIVE_ASC_KEY_ID"]!, privateKeyPEM: pem))
        let apps = try await client.apps()
        print("[live] App Store Connect apps: \(apps.count) — \(apps.map(\.name).joined(separator: ", "))")
        #expect(!apps.isEmpty)
        for app in apps {
            let reviews = try await client.reviews(appId: app.id, projectId: UUID())
            let unanswered = reviews.filter(\.needsReply).count
            let territories = Set(reviews.compactMap(\.territory)).count
            print("[live]   \(app.name): \(reviews.count) reviews, \(unanswered) to answer, \(territories) territories")
            #expect(reviews.allSatisfy { (1...5).contains($0.rating) })
            let release = try await client.release(appId: app.id)
            print("[live]   \(app.name): newest version \(release?.version ?? "none") \(release.map { "\($0.state)" } ?? "")")
        }
    }

    /// Both stores' public listings as a refresh reads them, no account needed:
    /// `SNUFFLE_LIVE_STORE_PAGES=<App Store id>,<package>`, for example `6759597015,com.p697.clawket`. Looks the app up
    /// in every storefront and Google Play's candidate countries, so it takes about half a minute.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_STORE_PAGES"] != nil))
    func storeListings() async throws {
        let parts = env["SNUFFLE_LIVE_STORE_PAGES"]!.split(separator: ",").map(String.init)
        let countries = await PublicAppStoreClient().storefronts(appId: parts[0], home: "us")
        let project = Project(
            name: "Live", tint: .ink,
            appStore: AppStoreLink(connectionId: nil, appId: parts[0], appName: "Live", bundleId: "", countries: countries),
            googlePlay: GooglePlayLink(connectionId: UUID(), packageName: parts[1])
        )
        let listings = await LiveProvider(tokens: TokenBroker(store: MemoryCredentialStore([:]))).listings(for: project, previous: nil)
        let appStore = try #require(listings.appStore)
        print("[live] App Store: \(appStore.rating.map { "\($0)" } ?? "none") from \(appStore.ratingCount ?? 0), stars \(appStore.stars.map { "\($0)" } ?? "none")")
        for region in appStore.regions { print("[live]   \(region.country) \(region.rating ?? 0) × \(region.count ?? 0) \(region.stars.map { "\($0)" } ?? "")") }
        let play = try #require(listings.googlePlay)
        print("[live] Google Play: \(play.ratingCount ?? 0) ratings, installs \(play.installs ?? "none"), updated \(play.updated.map { "\($0)" } ?? "none")")
        for region in play.regions { print("[live]   \(region.country) \(region.rating ?? 0) \(region.stars.map { "\($0)" } ?? "")") }
        #expect(!appStore.regions.isEmpty && appStore.stars != nil)
        #expect(play.installs != nil && play.updated != nil)
    }

    /// 问问's PostHog tools end to end on a real project, with a key that may write (`SNUFFLE_LIVE_POSTHOG_WRITE_KEY`,
    /// `SNUFFLE_LIVE_POSTHOG_PROJECT`): reads its dashboards, draws a chart, then makes a chart and a dashboard, changes
    /// them, deletes the chart, takes each change back, and deletes what it made. The project's time zone goes to Tokyo
    /// and back. Prints ids and counts only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_POSTHOG_WRITE_KEY"] != nil))
    func posthogChanges() async throws {
        let account = UUID()
        let host = env["SNUFFLE_LIVE_POSTHOG_HOST"] ?? "https://us.posthog.com"
        let tokens = TokenBroker(store: MemoryCredentialStore([account: .token(APIToken(host: host, value: env["SNUFFLE_LIVE_POSTHOG_WRITE_KEY"]!))]))
        let projectId = try #require(Int(env["SNUFFLE_LIVE_POSTHOG_PROJECT"] ?? ""))
        let project = Project(
            name: "live", tint: .ink,
            posthog: PostHogLink(connectionId: account, projectId: projectId, projectName: "live", timeZone: "UTC"),
            metrics: MetricSettings(newUsers: .firstSeen, revenue: .none)
        )
        let provider = LiveProvider(tokens: tokens)
        var n = 0
        func call(_ name: String, _ arguments: JSONValue) -> AskToolCall {
            n += 1
            return AskToolCall(id: "live\(n)", name: name, arguments: arguments)
        }
        func read(_ name: String, _ arguments: JSONValue) async -> JSONValue {
            let result = await provider.ask(call(name, arguments), projects: [project], cache: RefreshCache())
            print("[live] \(name): \(result.output.prefix(160))")
            return JSONValue.parse(result.output) ?? .null
        }
        func change(_ name: String, _ arguments: JSONValue) async throws -> AskChange {
            var arguments = arguments
            arguments.set("change", "live test")
            guard case .ready(let prepared) = await provider.prepare(call(name, arguments), projects: [project]) else {
                Issue.record("\(name) was refused"); throw CancellationError()
            }
            print("[live] \(name) \(prepared.change.verb.rawValue) \(prepared.change.object.rawValue) confirm=\(prepared.change.confirm) lines=\(prepared.change.lines.map(\.label))")
            let (result, made) = await provider.perform(prepared)
            print("[live]   → \(made.status.rawValue) \(result.output.prefix(160))")
            #expect(made.status == .applied, "\(name): \(made.error ?? "")")
            return made
        }

        let boards = await read("dashboards", [:])
        #expect(boards["dashboards"]?.items?.isEmpty == false)
        let counting = await read("counting", [:])
        #expect(counting["posthogProject"]?["timezone"] != nil)
        let trend: JSONValue = ["kind": "TrendsQuery", "series": [["kind": "EventsNode", "event": "$pageview", "math": "dau"]], "dateRange": ["date_from": "-14d"]]
        let drawn = await provider.ask(call("chart", ["query": .string(trend.json), "title": "Snuffle live"]), projects: [project], cache: RefreshCache())
        #expect(drawn.visual?.kind == .insight && drawn.visual?.result?.series.isEmpty == false)
        let rows = await read("sql", ["query": "SELECT event, count() FROM events WHERE timestamp > now() - INTERVAL 1 DAY GROUP BY event ORDER BY 2 DESC LIMIT 5"])
        #expect(rows["rows"]?.items?.isEmpty == false)

        let board = try await change("dashboard_save", ["name": "Snuffle live test", "text": "## Live"])
        let boardId = try #require(board.objectId)
        let chart = try await change("insight_save", ["name": "Snuffle live chart", "query": .string(trend.json), "add_to": [.number(Double(boardId))]])
        let chartId = try #require(chart.objectId)
        #expect(chart.confirm == false)
        let filtered: JSONValue = ["kind": "TrendsQuery", "series": [["kind": "EventsNode", "event": "$pageview", "math": "dau"]], "dateRange": ["date_from": "-30d"], "filterTestAccounts": true]
        let edited = try await change("insight_save", ["chart": .string(String(chartId)), "name": "Snuffle live chart 2", "query": .string(filtered.json)])
        #expect(edited.confirm)
        let detail = await read("dashboards", ["dashboard": .number(Double(boardId))])
        let tiles = detail["tiles"]?.items?.compactMap { $0["tile"]?.int } ?? []
        #expect(tiles.count == 2)
        let reordered = try await change("dashboard_save", ["dashboard": .number(Double(boardId)), "order": .array(tiles.reversed().map { .number(Double($0)) }), "filters": #"{"date_from":"-7d"}"#])
        let deleted = try await change("posthog_delete", ["kind": "chart", "id": .string(String(chartId))])
        for done in [deleted, reordered, edited] {
            try await provider.undo(try #require(done.undo))
        }
        let back = await read("insight", ["chart": .string(String(chartId))])
        #expect(back["name"]?.string == "Snuffle live chart" && back["dashboards"]?.items?.first?.int == boardId, "undo puts the chart back as it was, on its dashboard")
        let tokyo = try await change("project_settings_update", ["timezone": "Asia/Tokyo"])
        try await provider.undo(try #require(tokyo.undo))
        let settings = await read("counting", [:])
        #expect(settings["posthogProject"]?["timezone"] == counting["posthogProject"]?["timezone"])
        for made in [chart, board] { try await provider.undo(try #require(made.undo)) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_POSTHOG_KEY"] != nil))
    func posthogRefresh() async throws {
        let account = UUID()
        let host = env["SNUFFLE_LIVE_POSTHOG_HOST"] ?? "https://us.posthog.com"
        let store = MemoryCredentialStore([account: .token(APIToken(host: host, value: env["SNUFFLE_LIVE_POSTHOG_KEY"]!))])
        let tokens = TokenBroker(store: store)
        let (resolvedHost, token) = try await tokens.posthogToken(account)
        let listed = try await PostHogClient(host: resolvedHost) { token }.account()
        print("[live] PostHog projects: \(listed.projects.count)")
        let projectId = Int(env["SNUFFLE_LIVE_POSTHOG_PROJECT"] ?? "") ?? listed.projects.first!.id
        let timeZone = listed.projects.first { $0.id == projectId }?.timezone ?? "UTC"
        let project = Project(
            name: "live",
            tint: .ink,
            posthog: PostHogLink(connectionId: account, projectId: projectId, projectName: "live", timeZone: timeZone),
            metrics: MetricSettings(newUsers: .event(env["SNUFFLE_LIVE_POSTHOG_SIGNUP"] ?? "user_signed_up"), revenue: .posthogEvent(event: "purchase", valueProperty: "value"))
        )
        let provider = LiveProvider(tokens: tokens)
        let everything = Set(Metric.fixed + [.installs])
        let result = await provider.refresh(project, metrics: everything, previous: nil)
        let snapshot = result.snapshot
        for metric in Metric.fixed + [.installs] where metric.isAvailable(in: project) {
            print("[live]   \(metric.id): \(snapshot[metric].map(metric.format) ?? "–")")
        }
        print("[live]   references \(snapshot.previous.map { "\($0.key.id) \(Int($0.value))" }.sorted()), days \(snapshot.dailyActive), failures \(snapshot.failures.map(\.message))")
        #expect(snapshot.failures.isEmpty)
        #expect(snapshot.hourlyReadAt != nil)
        #expect(snapshot[.activeMonth] ?? 0 >= snapshot[.activeWeek] ?? 0)
        let events = try await provider.events(for: project)
        print("[live]   events (7 days): \(events.prefix(5).map { "\($0.name) \($0.people)" })")
        #expect(snapshot.dailyActive.last == snapshot[.activeToday].map(Int.init))
        let months = try #require(try await provider.revenueMonths(for: project, splits: true))
        print("[live]   months \(months.months.count): 12 months \(snapshot[.revenueYear] ?? -1), all \(snapshot[.revenueTotal] ?? -1), split all \(months.allTime)")
        #expect(abs(months.allTime - (snapshot[.revenueTotal] ?? -1)) < 0.05)
        #expect(abs((months.months.first?.split[.country] ?? [:]).values.reduce(0) { $0 + $1.revenue } - (months.months.first?.revenue ?? 0)) < 0.05)
        let detail = try #require(try await provider.revenueDetail(for: project, previous: nil))
        let orders = detail.days.flatMap(\.sales)
        print("[live]   orders (30 days): \(detail.total(0..<30).orders), listed: \(orders.count), named: \(orders.filter { $0.product != nil }.count)")
        let board = try await provider.board(for: project, days: 7, total: Dictionary(uniqueKeysWithValues: snapshot.platforms.map { ($0.name, $0.count) }))
        print("[live]   7-day active: \(board.days.map { $0.active.values.reduce(0, +) }), weeks \(board.weeks.count)")
        #expect(board.days.count == 7)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_RC_KEY"] != nil))
    func revenueCatRevenue() async throws {
        let client = RevenueCatClient(secretKey: env["SNUFFLE_LIVE_RC_KEY"]!)
        let projects = try await client.projects()
        print("[live] RevenueCat projects: \(projects.map(\.name))")
        let projectId = env["SNUFFLE_LIVE_RC_PROJECT"] ?? projects.first!.id
        let now = Date()
        let from = RevenueCatClient.utcDate(now.addingTimeInterval(-Double(SalesWindows.lookbackDays - 1) * 86_400))
        let windows = RevenueCatClient.windows(try await client.dailySales(projectId: projectId, from: from, to: RevenueCatClient.utcDate(now)), today: now)
        let overview = try await client.overview(projectId: projectId)
        let days = try await client.salesDays(projectId: projectId, for: UUID(), today: now)
        let subscriptions = try await client.subscriptions(projectId: projectId, today: now)
        let listed = days.flatMap(\.sales)
        print("[live]   30 days: \(listed.count) rows, \(listed.filter { $0.country != nil || $0.count == nil }.count) worked out; active \(subscriptions.active), set to cancel \(subscriptions.cancelling)")
        #expect(abs(days.reduce(0) { $0 + $1.revenue } - (windows.values[.revenueMonth] ?? 0)) < 0.01)
        // The MRR reaches back 30 days and today's matches the overview's.
        #expect(subscriptions.mrr.count == RevenueDetail.span + 1 && subscriptions.mrr.last ?? 0 > 0)
        #expect(abs((subscriptions.mrr.first ?? 0) - (overview.mrr ?? 0)) < 1)
        print("[live]   sales \(Metric.sales.map { "\($0.id) \(windows.values[$0] ?? -1)" }), before \(windows.previous.map { "\($0.key.id) \($0.value)" }.sorted())")
        print("[live]   mrr \(overview.mrr ?? -1), active \(overview.activeSubscriptions ?? -1), 28 days \(overview.revenueLast28Days ?? -1)")

        // 问问's revenue tool: the overview and every chart it reads, through the provider the app uses.
        let account = UUID()
        let http = HTTPClient()
        let provider = LiveProvider(tokens: TokenBroker(store: MemoryCredentialStore([account: .token(APIToken(value: env["SNUFFLE_LIVE_RC_KEY"]!))]), http: http), http: http)
        let project = Project(name: "Smoke", tint: .coral, revenueCat: RevenueCatLink(connectionId: account, projectId: projectId, projectName: "Smoke"))
        let ask = await provider.ask(AskToolCall(id: "smoke", name: "revenue", arguments: .object([:])), projects: [project], cache: RefreshCache())
        let output = try #require(try JSONSerialization.jsonObject(with: Data(ask.output.utf8)) as? [String: Any])
        print("[live]   ask revenue: \(ask.detail ?? "-"); overview \(output["overview"] ?? "none"); 28-day sums \(output["sums"] ?? "none"); unavailable \(output["unavailable"] ?? "none")")
        #expect(output["error"] == nil && output["unavailable"] == nil, "every chart answers")
        #expect((output["rows"] as? [[Any]])?.count == 28)
    }

    /// Every month back to the first sale, one chart and split four ways: both add up to the same, the split
    /// month's parts add up to it, and this month's money matches the days.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_RC_KEY"] != nil))
    func revenueCatMonths() async throws {
        let client = RevenueCatClient(secretKey: env["SNUFFLE_LIVE_RC_KEY"]!)
        let listed = try await client.projects()
        let projectId = env["SNUFFLE_LIVE_RC_PROJECT"] ?? listed.first!.id
        let now = Date()
        let plain = try await client.months(projectId: projectId, for: UUID(), today: now, splits: false)
        let split = try await client.months(projectId: projectId, for: UUID(), today: now, splits: true)
        print("[live] RevenueCat months: \(plain.months.count), 12 months \(plain.year), all \(plain.allTime), before \(plain.yearBefore ?? -1)")
        #expect(plain.months.count == split.months.count)
        #expect(abs(plain.allTime - split.allTime) < 0.05)
        for month in split.months {
            #expect(abs((month.split[.store] ?? [:]).values.reduce(0) { $0 + $1.revenue } - month.revenue) < 0.05)
        }
        let days = try await client.dailySales(projectId: projectId, from: RevenueCatClient.utcDate(plain.starts[0]), to: RevenueCatClient.utcDate(now))
        #expect(abs(days.values.reduce(0) { $0 + $1.revenue } - plain.months[0].revenue) < 0.05)
    }

    /// Possible payers for up to five recent orders, with a key that may read audiences and customers
    /// (`SNUFFLE_LIVE_RC_CUSTOMERS_KEY`). Prints only what each lookup came to and how long it took.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_RC_CUSTOMERS_KEY"] != nil))
    func revenueCatPayers() async throws {
        let client = RevenueCatClient(secretKey: env["SNUFFLE_LIVE_RC_CUSTOMERS_KEY"]!)
        let projectId = try await client.projects().first!.id
        let orders = try await client.salesDays(projectId: projectId, for: UUID(), today: Date()).flatMap(\.sales).filter { $0.country != nil }
        var found = 0
        for order in orders.prefix(5) {
            let started = Date()
            let lookup = try await client.payers(of: order, projectId: projectId)
            let seconds = Date().timeIntervalSince(started)
            switch lookup {
            case .found(let payers):
                found += 1
                #expect(payers.count == order.orders)
                #expect(payers.allSatisfy { RevenueCatClient.fits($0.order, order) && $0.payments.contains($0.order) })
                print("[live]   \(order.kind?.rawValue ?? "?") \(order.plan ?? "?"): found \(payers.count), \(payers[0].payments.count) payments, \(String(format: "%.1f", seconds))s")
            default:
                print("[live]   \(order.kind?.rawValue ?? "?") \(order.plan ?? "?"): \(lookup), \(String(format: "%.1f", seconds))s")
            }
        }
        print("[live] RevenueCat payers: \(found) of \(min(5, orders.count)) orders")
    }

    /// A Google access token with the androidpublisher and playdeveloperreporting scopes, e.g. from
    /// `gcloud auth application-default print-access-token`; such a token also needs `SNUFFLE_LIVE_GOOGLE_QUOTA_PROJECT`,
    /// a Cloud project with both APIs on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_GOOGLE_TOKEN"] != nil))
    func googlePlayReviewsAndVitals() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        if let project = env["SNUFFLE_LIVE_GOOGLE_QUOTA_PROJECT"] { configuration.httpAdditionalHeaders = ["x-goog-user-project": project] }
        let http = HTTPClient(session: URLSession(configuration: configuration))
        let token = env["SNUFFLE_LIVE_GOOGLE_TOKEN"]!
        let client = GooglePlayClient(http: http) { token }
        let apps = try await client.apps()
        print("[live] Google Play apps: \(apps.count)")
        for app in apps {
            let reviews = try await client.reviews(packageName: app.packageName, projectId: UUID())
            let detailed = reviews.filter { $0.appVersion != nil || $0.device != nil || $0.system != nil }.count
            print("[live]   \(app.displayName): \(reviews.count) reviews this week, \(detailed) with version or device, \(reviews.filter(\.needsReply).count) to answer")
            #expect(reviews.allSatisfy { (1...5).contains($0.rating) })
            let vitals = try await client.vitals(packageName: app.packageName, metrics: [.crashRate, .anrRate])
            print("[live]   crash \(vitals[.crashRate].map { "\($0) = \(Format.rate($0))" } ?? "no data"), ANR \(vitals[.anrRate].map { "\($0) = \(Format.rate($0))" } ?? "no data")")
            #expect(vitals.values.allSatisfy { (0...1).contains($0) }, "a share of people, not a percent")
        }
        // "package/reviewId,…": whether Google still answers for a review older than a week, by its id.
        for pair in (env["SNUFFLE_LIVE_GOOGLE_OLD_REVIEWS"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "/", maxSplits: 1).map(String.init)
            var request = URLRequest(url: GooglePlayClient.base.appending(path: "\(parts[0])/reviews/\(parts[1])"))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                let body = try await http.send(request, connector: .googlePlay)
                let page = try GooglePlayParsing.reviews(Data(#"{"reviews":["#.utf8) + body + Data("]}".utf8), projectId: UUID())
                print("[live]   old review by id: found, last written \(page.reviews.first.map { "\($0.createdAt)" } ?? "?"), replied \(page.reviews.first?.reply != nil)")
            } catch {
                print("[live]   old review by id: \(error.localizedDescription)")
            }
        }
    }

    /// 问问's GitHub reads over real repositories, `SNUFFLE_LIVE_GITHUB_REPOS=owner/name,…`, with any token that reads
    /// them (`gh auth token`): how much three days hold and whether they fit one tool result.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_LIVE_GITHUB_TOKEN"] != nil))
    func gitHubWork() async throws {
        let client = GitHubClient(token: env["SNUFFLE_LIVE_GITHUB_TOKEN"]!)
        let names = (env["SNUFFLE_LIVE_GITHUB_REPOS"] ?? "").split(separator: ",").map(String.init)
        var ids: [String] = []
        for name in names {
            let parts = name.split(separator: "/").map(String.init)
            let data = try await client.graphql("query($o: String!, $n: String!) { repository(owner: $o, name: $n) { id } }", variables: ["o": parts[0], "n": parts[1]])
            ids += [try #require(data["repository"]?["id"]?.string)]
        }
        var project = Project(name: "Live", tint: .ink)
        project.links = ids.enumerated().map { SourceLink(connector: .github, connectionId: UUID(), resourceId: $1, name: names[$0]) }
        let zone = AskOutput.zone(project)
        let today = AskDay(Date.now, in: zone)
        let span = AskSpan(first: today.adding(days: -3, in: zone), last: today, zone: zone, today: today)
        let window = DateInterval(start: span.start, end: span.end)
        let read = try await client.changes(repositories: ids, qualified: ids.count > 1, span: window, words: [])
        let output = AskWork.changes(project: project, span: span, words: [], reads: [read], failures: [])
        let fitted = output.json.fitted()
        let json = try #require(JSONValue.parse(fitted))
        print("[live] GitHub changes, 4 days: \(read.items.count) read of \(read.counted["merged"] ?? 0) merged, more \(read.more); \(json["changes"]?.items?.count ?? 0) listed in \(fitted.utf16.count) characters, truncated \(json["truncated"] != nil)")
        let words = AskWork.words(env["SNUFFLE_LIVE_GITHUB_WORDS"] ?? "price pricing promo discount sale")
        let found = try await client.changes(repositories: ids, qualified: ids.count > 1, span: window, words: words)
        print("[live]   with \(words.joined(separator: " ")): \(found.items.count)")
        let open = try await client.issues(repositories: ids, qualified: ids.count > 1, words: [], state: .open, limit: 15)
        print("[live]   open issues and pull requests: \(open.items.count), more \(open.more)")
        if let pull = read.items.first(where: { $0.kind == .pullRequest }), let number = Int(pull.ref.split(separator: "#").last ?? "") {
            let repository = ids[names.firstIndex(of: pull.place) ?? 0]
            let detail = try #require(try await client.detail(repository: repository, number: number, qualified: false))
            let shown = AskWork.detail(project: project, detail).json.fitted()
            print("[live]   one pull request: \(detail.files?.list.count ?? 0) files, \(detail.commits.count) commits, \(detail.comments.count) comments, \(shown.utf16.count) characters")
        }
        #expect(fitted.utf16.count <= AskToolResult.maxOutput)
    }
}
