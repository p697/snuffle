import Foundation

public struct PostHogProject: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var timezone: String?
    public var organizationName: String?

    public init(id: Int, name: String, timezone: String?, organizationName: String?) {
        self.id = id
        self.name = name
        self.timezone = timezone
        self.organizationName = organizationName
    }

    /// The name to show and to suggest for a Snuffle project: PostHog calls a new organization's first project
    /// "Default project", which says nothing, so the organization's name stands in for it.
    public var displayName: String {
        guard name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Default project") == .orderedSame,
              let organizationName, !organizationName.isEmpty else { return name }
        return organizationName
    }
}

/// Reads a PostHog project with HogQL. Every number is one query; all timestamps are passed as Unix seconds so
/// "today" is decided by `ProjectClock`, not by whichever time zone the server assumes.
public struct PostHogClient: Sendable {
    public var host: URL
    public var token: @Sendable () async throws -> String
    var renewAccess: (@Sendable (String) async throws -> String)?
    public var http: HTTPClient

    public init(host: URL, http: HTTPClient = HTTPClient(), token: @escaping @Sendable () async throws -> String) {
        self.host = host
        self.http = http
        self.token = token
    }

    // MARK: Projects

    /// The signed-in person's email and every project they can open, across all their organizations.
    /// `/api/users/@me/` lists projects only for the current organization; the others are read one by one, and an
    /// organization the credential may not open is skipped rather than failing the whole list.
    public func account() async throws -> (email: String?, projects: [PostHogProject]) {
        let me: Me = try await decode(Me.self, try await request("api/users/@me/"))
        var organizations = [me.organization].compactMap { $0 }
        let others = (me.organizations ?? []).filter { other in !organizations.contains { $0.id == other.id } }
        organizations += await withTaskGroup(of: (Int, Me.Organization?).self) { group in
            for (index, other) in others.enumerated() {
                group.addTask {
                    let detail = try? await decode(Me.Organization.self, try await request("api/organizations/\(other.id)/"))
                    return (index, detail)
                }
            }
            var found: [(Int, Me.Organization)] = []
            for await (index, detail) in group {
                if let detail { found.append((index, detail)) }
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }

        var result: [PostHogProject] = []
        var seen = Set<Int>()
        for organization in organizations {
            for team in (organization.teams ?? []) + (organization.projects ?? []) where !seen.contains(team.id) {
                seen.insert(team.id)
                result.append(PostHogProject(id: team.id, name: team.name, timezone: team.timezone, organizationName: organization.name))
            }
        }
        if result.isEmpty {
            // Older accounts: fall back to the project list of the current organization.
            struct Page: Decodable { let results: [Row] }
            struct Row: Decodable { let id: Int; let name: String; let timezone: String? }
            let page: Page = try await decode(Page.self, try await request("api/projects/"))
            result = page.results.map { PostHogProject(id: $0.id, name: $0.name, timezone: $0.timezone, organizationName: nil) }
        }
        return (me.email, result)
    }

    private struct Me: Decodable {
        let email: String?
        struct Organization: Decodable, Sendable {
            struct Team: Decodable, Sendable { let id: Int; let name: String; let timezone: String? }
            let id: String
            let name: String
            let teams: [Team]?
            let projects: [Team]?
        }
        let organization: Organization?
        let organizations: [Organization]?
    }

    /// The project's time zone, first day of the week, home dashboard, app URLs (the product's own sites, which tell
    /// them from other sites sending to the project) and base currency (what its revenue charts count in), read fresh
    /// in case they were changed in PostHog.
    public func settings(projectId: Int) async throws -> (timeZone: String?, weekStartsMonday: Bool, primaryDashboard: Int?, appURLs: [String], baseCurrency: String?) {
        struct Row: Decodable { let timezone: String?; let week_start_day: Int?; let primary_dashboard: Int?; let app_urls: [String?]?; let base_currency: String? }
        let row: Row = try await decode(Row.self, try await request("api/projects/\(projectId)/"))
        return (row.timezone, row.week_start_day == 1, row.primary_dashboard, (row.app_urls ?? []).compactMap { $0 }, row.base_currency)
    }

    /// The events that carry money, the counted one first (`RevenueEvent.best`): the event PostHog's own revenue
    /// settings name, and those the last 7 days sent with an amount (`PostHogQueries.revenueEvents`). `surfaces` tells
    /// which of them each came from.
    public func revenueEvents(projectId: Int, surfaces: [ProjectSurface]?, now: Date = Date()) async throws -> [RevenueEvent] {
        struct Row: Decodable {
            struct Config: Decodable {
                struct Event: Decodable { let eventName: String?; let revenueProperty: String? }
                let events: [Event]?
            }
            let revenue_analytics_config: Config?
        }
        async let config = try? decode(Row.self, try await request("api/projects/\(projectId)/"))
        let since = now.addingTimeInterval(-Double(RevenueEvent.days) * 86_400)
        var events = PostHogParsing.revenueEvents(try await query(projectId: projectId, PostHogQueries.revenueEvents(since: since, surfaces: surfaces), name: "snuffle_revenue_events"))
        if let named = await config?.revenue_analytics_config?.events?.first, let event = named.eventName, let property = named.revenueProperty {
            if let index = events.firstIndex(where: { $0.event == event }) {
                events[index].configured = true
                events[index].property = property
            } else {
                events.append(RevenueEvent(event: event, property: property, configured: true, hasCurrency: true, count: 0, sum: 0))
            }
        }
        return RevenueEvent.ordered(events)
    }

    /// The events that record a completed payment in the last `PaymentEvent.days` days, and the surfaces each came from.
    public func paymentEvents(projectId: Int, surfaces: [ProjectSurface]?, now: Date = Date()) async throws -> [PaymentEvent] {
        let since = now.addingTimeInterval(-Double(PaymentEvent.days) * 86_400)
        return PostHogParsing.paymentEvents(try await query(projectId: projectId, PostHogQueries.paymentEvents(since: since, surfaces: surfaces), name: "snuffle_payment_events"))
    }

    // MARK: Dashboards

    /// The project's dashboards, pinned ones first, its home dashboard marked. Needs `dashboard:read`.
    public func dashboards(projectId: Int) async throws -> [DashboardSummary] {
        async let primary = try? settings(projectId: projectId).primaryDashboard
        let list = try await decode(JSONValue.self, try await request("api/projects/\(projectId)/dashboards/?limit=200"))
        return DashboardReading.summaries(list, primary: await primary ?? nil)
    }

    /// One dashboard: its charts' queries and text cards, with the results PostHog already has for the charts. Asks
    /// for cached results only (`refresh=force_cache`), so reading a dashboard never makes PostHog compute anything.
    /// Needs `dashboard:read` and `insight:read`.
    public func dashboard(projectId: Int, ref: DashboardRef) async throws -> DashboardDetail {
        let path = "api/projects/\(projectId)/dashboards/\(ref.id)/?refresh=force_cache"
        return DashboardReading.detail(try await decode(JSONValue.self, try await request(path)), ref: ref)
    }

    /// Searches saved insights across the project by name, description and tags without computing queries.
    /// Needs `insight:read`.
    public func searchInsights(projectId: Int, query: String, limit: Int = 20) async throws -> [InsightSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var components = URLComponents()
        components.path = "api/projects/\(projectId)/insights/"
        components.queryItems = [
            URLQueryItem(name: "search", value: trimmed),
            URLQueryItem(name: "saved", value: "true"),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let path = components.string else { return [] }
        return DashboardReading.searchHits(try await decode(JSONValue.self, try await request(path)))
    }

    /// The counting the project's own dashboards use, to count that way from the start. The project's home dashboard
    /// says it best; without one, a project with a few dashboards takes the one with the most people charts. One with
    /// many (often one per feature or page) is left for the person to choose. Only a counting chosen on purpose is
    /// taken (`Counting.isDeliberate`), and only one that counts the whole product (`reachesEverySurface`): a
    /// dashboard of the mobile app alone would leave the website out of the total. Nil when there is none; throws
    /// when the dashboards cannot be listed (an account connected before Snuffle read dashboards has no
    /// `dashboard:read`).
    public func dashboardCounting(projectId: Int, now: Date = Date()) async throws -> DashboardReading.Counting? {
        let list = try await dashboards(projectId: projectId)
        func counting(_ summary: DashboardSummary) async -> DashboardReading.Counting? {
            guard let detail = try? await dashboard(projectId: projectId, ref: summary.ref),
                  let counting = DashboardReading.counting(detail), counting.isDeliberate else { return nil }
            return counting
        }
        var found: DashboardReading.Counting?
        if let summary = list.first(where: \.primary) { found = await counting(summary) }
        if found == nil, list.count <= 3 {
            for summary in list {
                if let next = await counting(summary), next.sources.count > (found?.sources.count ?? 0) { found = next }
            }
        }
        guard let found, try await reachesEverySurface(found, projectId: projectId, now: now) else { return nil }
        return found
    }

    /// Whether `counting` keeps people on every surface the project's last 30 days show (`SurfaceDetection.reaches`).
    public func reachesEverySurface(_ counting: DashboardReading.Counting, projectId: Int, now: Date = Date()) async throws -> Bool {
        let scope = PeopleScope(counting.applied(to: .standard, timeZone: .gmt))
        guard let keep = scope.activeFilter else { return true }
        async let appURLs = try? settings(projectId: projectId).appURLs
        let clock = ProjectClock(now: now, timeZoneIdentifier: nil)
        let rows = try await query(projectId: projectId, PostHogQueries.sightings(clock: clock, reaching: keep), name: "snuffle_counting_reach")
        return SurfaceDetection.reaches(PostHogParsing.sightings(rows), counted: PostHogParsing.sightings(rows, kept: true), appHosts: await appURLs ?? [])
    }

    /// Runs a saved insight's query as it is. PostHog answers with a result it still considers fresh when it has one
    /// (`refresh=blocking`, its default); `fresh` computes it now (`force_blocking`).
    public func run(projectId: Int, query: JSONValue, fresh: Bool = false, now: Date = Date()) async throws -> InsightResult {
        struct Body: Encodable { let query: JSONValue; let name: String; let refresh: String? }
        var request = try await request("api/projects/\(projectId)/query/")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try encoder.encode(Body(query: query, name: "snuffle_insight", refresh: fresh ? "force_blocking" : nil))
        let kind = InsightTile.Kind(query: query["kind"]?.string)
        return InsightResult.parse(try await decode(JSONValue.self, request), kind: kind, at: now)
    }

    // MARK: Query

    public func query(projectId: Int, _ hogql: String, name: String) async throws -> [[JSONValue]] {
        struct Body: Encodable {
            struct Query: Encodable { let kind = "HogQLQuery"; let query: String }
            let query: Query
            let name: String
        }
        struct Response: Decodable { let results: [[JSONValue]]?; let hasMore: Bool? }
        var request = try await request("api/projects/\(projectId)/query/")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try encoder.encode(Body(query: .init(query: hogql), name: name))
        let response: Response = try await decode(Response.self, request)
        // A query without its own LIMIT gets 100 rows and `hasMore`: a part read as the whole would be a wrong number.
        if response.hasMore == true { throw SourceError.invalidResponse(.posthog, "\(name) returned only part of its rows") }
        return response.results ?? []
    }

    /// The properties `event`'s newest 100 sends of the last 30 days carry, PostHog's own (`$…`) included; none when it
    /// was not sent. PostHog reads them (`EventTaxonomyQuery`): HogQL may not compute on the whole properties column.
    public func propertyNames(projectId: Int, event: String) async throws -> [String] {
        struct Body: Encodable {
            struct Query: Encodable { let kind = "EventTaxonomyQuery"; let event: String; let maxPropertyValues = 1 }
            let query: Query
            let name = "snuffle_ask_property_names"
        }
        struct Response: Decodable {
            struct Row: Decodable { let property: String }
            let results: [Row]?
        }
        var request = try await request("api/projects/\(projectId)/query/")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(query: .init(event: event)))
        return (try await decode(Response.self, request).results ?? []).map(\.property)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        try await withRenewal(request) { try await http.decode(type, $0, connector: .posthog) }
    }

    /// Retry only the rejected request. Replaying a multi-step change could repeat a successful write.
    func withRenewal<T>(_ request: URLRequest, _ send: (URLRequest) async throws -> T) async throws -> T {
        do {
            return try await send(request)
        } catch SourceError.unauthorized(.posthog) {
            guard let renewAccess, let bearer = request.value(forHTTPHeaderField: "Authorization"),
                  request.url?.scheme == host.scheme, request.url?.host == host.host, request.url?.port == host.port else {
                throw SourceError.unauthorized(.posthog)
            }
            var retry = request
            retry.setValue("Bearer \(try await renewAccess(bearer))", forHTTPHeaderField: "Authorization")
            return try await send(retry)
        }
    }

    private func request(_ path: String) async throws -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: host)!.absoluteURL)
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        return request
    }
}
