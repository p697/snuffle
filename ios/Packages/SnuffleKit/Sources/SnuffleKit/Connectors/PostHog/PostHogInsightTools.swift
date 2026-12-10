import Foundation

// 问问 reads a project's PostHog the way its people do: its dashboards and their charts with the queries behind them,
// any chart drawn from a query without saving it, HogQL, and the rest of its API by path. What these read is what the
// change tools (`PostHogChangeTools`) take: ids, tile ids and queries.

/// A query as PostHog keeps it in an insight, and as its query API runs it.
enum PostHogQuery {
    /// The kinds 问问 may chart and save: what the app draws (`InsightTile.Kind`).
    static let kinds = ["TrendsQuery", "FunnelsQuery", "RetentionQuery", "LifecycleQuery", "StickinessQuery", "PathsQuery", "HogQLQuery"]

    /// The query a call passed as JSON text (or as an object), unwrapped from `InsightVizNode` or
    /// `DataVisualizationNode` to the query node PostHog runs.
    static func source(_ value: JSONValue?, key: String = "query") throws(ToolInvalid) -> JSONValue {
        var json = value
        if let text = value?.text { json = JSONValue.parse(text) }
        guard var node = json, case .object = node else {
            throw ToolInvalid(detail: "\"\(key)\" must be a PostHog query node as JSON text, e.g. {\"kind\":\"TrendsQuery\",\"series\":[…]}.")
        }
        if ["InsightVizNode", "DataVisualizationNode", "DataTableNode"].contains(node["kind"]?.string ?? ""), let source = node["source"] {
            node = source
        }
        guard let kind = node["kind"]?.string, kinds.contains(kind) else {
            throw ToolInvalid(detail: "\"\(key)\" kind must be one of \(kinds.joined(separator: ", ")).")
        }
        if kind == "HogQLQuery", node["query"]?.string == nil { throw ToolInvalid(detail: "A HogQLQuery needs \"query\": the SELECT.") }
        return node
    }

    /// The node an insight keeps: charts wrapped as PostHog's own editor saves them.
    static func saved(_ source: JSONValue) -> JSONValue {
        let kind = source["kind"]?.string == "HogQLQuery" ? "DataVisualizationNode" : "InsightVizNode"
        return ["kind": .string(kind), "source": source]
    }

    /// The tile a query draws as, unsaved (`id` 0) or as the insight `id`.
    static func tile(_ source: JSONValue, id: Int = 0, name: String, description: String? = nil) -> InsightTile {
        DashboardReading.tile(.object(["name": .string(name), "description": description.map(JSONValue.string) ?? .null, "query": saved(source)]),
                              id: id, dashboard: DashboardRef(id: 0, name: ""))
    }

    /// A query as the model reads it back: compact, cut short past `limit` characters.
    static func text(_ query: JSONValue?, limit: Int = 1_500) -> AskJSON? {
        guard let query, query != .null else { return nil }
        let text = query.json
        return .string(text.count > limit ? String(text.prefix(limit)) + "…" : text)
    }
}

extension AskJSON {
    /// PostHog's JSON as the model reads it, keys sorted.
    init(_ value: JSONValue) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .number(let value): self = .number(value, digits: value == value.rounded() ? 0 : 4)
        case .string(let value): self = .string(value)
        case .array(let items): self = .array(items.map(AskJSON.init))
        case .object(let fields): self = .object(fields.sorted { $0.key < $1.key }.map { Field(key: $0.key, value: AskJSON($0.value)) })
        }
    }
}

extension InsightResult {
    /// The result as the model reads it: series with their days and totals, a funnel's steps, cohorts, rows.
    func summary(kind: InsightTile.Kind) -> AskJSON {
        var fields: [AskJSON.Field] = [.init(key: "computedAt", value: .string(AskContext.stamp(fetchedAt)))]
        if !series.isEmpty {
            let shown = series.prefix(12)
            if let labels = shown.first?.labels, !labels.isEmpty {
                fields.append(.init(key: "labels", value: .array(labels.suffix(92).map(AskJSON.string))))
            }
            fields.append(.init(key: "series", value: .array(shown.map { series in
                .obj([
                    "label": .string(series.label), "previousPeriod": series.isPrevious ? .bool(true) : nil, "status": series.status.map(AskJSON.string),
                    "total": series.total.map { .number($0, digits: 2) }, "values": .array(series.values.suffix(92).map { .number($0, digits: 2) })
                ])
            })))
            if series.count > shown.count { fields.append(.init(key: "moreSeries", value: .int(series.count - shown.count))) }
        }
        if !funnels.isEmpty {
            fields.append(.init(key: "funnels", value: .array(funnels.prefix(8).map { steps in
                .obj([
                    "breakdown": steps.first?.breakdown.map(AskJSON.string),
                    "steps": .array(steps.map { .obj(["name": .string($0.name), "people": .number($0.count, digits: 0), "medianSeconds": $0.medianSeconds.map { .number($0, digits: 0) }]) })
                ])
            })))
        }
        if !cohorts.isEmpty {
            fields.append(.init(key: "cohorts", value: .array(cohorts.prefix(16).map { cohort in
                .obj([
                    "start": cohort.date.map { .string(AskContext.stamp($0).prefix(10).description) },
                    "breakdown": cohort.breakdown.map(AskJSON.string),
                    "counts": .array(cohort.counts.map { .number($0, digits: 0) })
                ])
            })))
        }
        if !columns.isEmpty {
            fields.append(.init(key: "columns", value: .array(columns.map(AskJSON.string))))
            fields.append(.init(key: "rows", value: .array(rows.prefix(200).map { .array($0.map(AskJSON.init)) })))
            if rows.count > 200 { fields.append(.init(key: "moreRows", value: .int(rows.count - 200))) }
        }
        if !links.isEmpty {
            fields.append(.init(key: "paths", value: .array(links.sorted { $0.value > $1.value }.prefix(30).map {
                .obj(["from": .string($0.source), "to": .string($0.target), "people": .number($0.value, digits: 0)])
            })))
        }
        if fields.count == 1 { fields.append(.init(key: "empty", value: .bool(true))) }
        return .object(fields)
    }

    /// The result kept with the conversation to draw: at most what the model read of it.
    var trimmed: InsightResult {
        var result = self
        result.series = Array(series.prefix(12)).map { series in
            var series = series
            series.labels = Array(series.labels.suffix(92))
            series.values = Array(series.values.suffix(92))
            return series
        }
        result.rows = Array(rows.prefix(200))
        result.funnels = Array(funnels.prefix(8))
        result.cohorts = Array(cohorts.prefix(16))
        result.links = Array(links.sorted { $0.value > $1.value }.prefix(60))
        return result
    }
}

extension AskVisual {
    /// A PostHog chart drawn in the answer as the dashboards draw it, from the result the phone read.
    static func insight(_ tile: InsightTile, _ result: InsightResult) -> AskVisual {
        AskVisual(kind: .insight, points: [], insight: tile, result: result.trimmed)
    }
}

/// A tool that reads the project's PostHog API itself (not counted the card's way).
protocol PostHogAPITool: SourceTool {}

extension PostHogAPITool {
    var shapes: [ToolResultShape] { [] }
    func offered(to project: Project) -> Bool { project.posthog != nil }
    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { .posthog }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        AskRun.notAvailable(.posthog, "The demo has no PostHog to read this way; answer from the other tools.")
    }
}

extension LiveProvider {
    /// Runs `body` against the project's PostHog: what it returns, or the outcome the model reads when it failed.
    func posthog(_ project: Project, query: String? = nil, _ body: @Sendable (PostHogClient, PostHogLink) async throws -> AskOutcome) async -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        do {
            return try await withPostHog(link.connectionId) { try await body($0, link) }
        } catch let refusal as PostHogRefusal {
            return refusal.outcome(query: query)
        } catch {
            return AskRun.failed(.posthog, error, query: query)
        }
    }
}

extension PostHogClient {
    /// A page of the project in PostHog: `insights/abc123`, `dashboard/45`.
    func page(_ link: PostHogLink, _ path: String) -> URL {
        host.appending(path: "project/\(link.projectId)/\(path)")
    }
}

struct DashboardsTool: PostHogAPITool {
    struct Arguments: Equatable, Sendable {
        var dashboard: Int?
    }

    let name = "dashboards"
    let summary = "The project's PostHog dashboards (id, name, pinned, home), or with dashboard one dashboard's tiles in order: tile id, chart id, name, kind, description, its query and its layout, and text cards. The ids the change tools take."
    let parameters = [ToolParameter("dashboard", ToolParameter.integer("A dashboard id, to list its tiles."))]
    let doc = ToolDoc(
        arguments: "`project`, `dashboard`",
        result: "Without `dashboard`, the project's dashboards (≤ 200): id, name, description, pinned, `home`, tags. With it, its tiles in layout order: `tile` (tile id), `chart` (insight id), name, kind, display, description, the query (≤ 1,500 characters) and layout, or a text card's Markdown."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        Arguments(dashboard: try read.has("dashboard") ? read.int("dashboard", in: 1...Int.max, default: 1) : nil)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        arguments.dashboard == nil ? String(localized: "看有哪些看板", bundle: .module) : String(localized: "看看板上的图", bundle: .module)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        await provider.posthog(project) { client, link in
            guard let id = arguments.dashboard else {
                async let settings = try? client.settings(projectId: link.projectId)
                let list = try await client.get("api/projects/\(link.projectId)/dashboards/?limit=200")
                let home = await settings?.primaryDashboard
                let rows = (list["results"]?.items ?? []).filter { $0["deleted"] != .bool(true) }.map { row -> AskJSON in
                    .obj([
                        "id": row["id"]?.int.map(AskJSON.int), "name": row["name"]?.string.map(AskJSON.string),
                        "description": row["description"]?.string.map(AskJSON.string),
                        "pinned": row["pinned"] == .bool(true) ? .bool(true) : nil,
                        "home": row["id"]?.int == home && home != nil ? .bool(true) : nil,
                        "tags": (row["tags"]?.items).flatMap { $0.isEmpty ? nil : .array($0.compactMap { $0.string.map(AskJSON.string) }) }
                    ])
                }
                return AskOutcome(json: .obj(["dashboards": .array(rows)]), detail: String(localized: "\(rows.count) 个看板", bundle: .module), source: .posthog)
            }
            let json = try await client.get("api/projects/\(link.projectId)/dashboards/\(id)/?refresh=force_cache")
            return AskOutcome(json: Self.detail(json, link: link, client: client), detail: json["name"]?.string, source: .posthog)
        }
    }

    /// A dashboard's tiles in the order it lays them out, as the model reads them.
    static func detail(_ json: JSONValue, link: PostHogLink, client: PostHogClient) -> AskJSON {
        let tiles = (json["tiles"]?.items ?? []).enumerated().filter { $0.element["deleted"] != .bool(true) && $0.element["insight"]?["deleted"] != .bool(true) }
        let ordered = tiles.sorted { a, b in
            let la = a.element["layouts"]?["sm"], lb = b.element["layouts"]?["sm"]
            return (la?["y"]?.int ?? .max, la?["x"]?.int ?? 0, a.offset) < (lb?["y"]?.int ?? .max, lb?["x"]?.int ?? 0, b.offset)
        }
        let rows = ordered.map { _, tile -> AskJSON in
            let layout = tile["layouts"]?["sm"]
            let place: AskJSON? = layout.flatMap { l in
                guard let x = l["x"]?.int, let y = l["y"]?.int, let w = l["w"]?.int, let h = l["h"]?.int else { return nil }
                return .obj(["x": .int(x), "y": .int(y), "w": .int(w), "h": .int(h)])
            }
            if let insight = tile["insight"], case .object = insight {
                let id = insight["id"]?.int ?? 0
                let kind = DashboardReading.tile(insight, id: id, dashboard: DashboardRef(id: 0, name: ""))
                return .obj([
                    "tile": tile["id"]?.int.map(AskJSON.int), "chart": .int(id),
                    "name": .string(insight["name"]?.string ?? insight["derived_name"]?.string ?? "#\(id)"),
                    "kind": .string(kind.kind.rawValue), "display": kind.display.map(AskJSON.string),
                    "description": insight["description"]?.string.map(AskJSON.string),
                    "query": PostHogQuery.text(insight["query"]), "layout": place
                ])
            }
            return .obj(["tile": tile["id"]?.int.map(AskJSON.int), "text": .string(String((tile["text"]?["body"]?.string ?? "").prefix(600))), "layout": place])
        }
        let id = json["id"]?.int ?? 0
        return .obj([
            "id": .int(id), "name": json["name"]?.string.map(AskJSON.string), "description": json["description"]?.string.map(AskJSON.string),
            "pinned": json["pinned"] == .bool(true) ? .bool(true) : nil,
            "filters": json["filters"].flatMap { $0.fields?.isEmpty == false ? AskJSON($0) : nil },
            "url": .string(client.page(link, "dashboard/\(id)").absoluteString), "tiles": .array(rows)
        ])
    }
}

struct InsightTool: PostHogAPITool {
    let shapes: [ToolResultShape] = [.chart]
    struct Arguments: Equatable, Sendable {
        var chart: String
    }

    let name = "insight"
    let summary = "One saved PostHog chart (insight) by id or short id: name, description, its full query, the dashboards it is on, and its result now, which the answer can show. Read it before explaining or changing a chart."
    let parameters = [ToolParameter("chart", ToolParameter.string("The chart's id (from dashboards) or short id (from its URL)."), optional: false)]
    let doc = ToolDoc(
        arguments: "`project`, `chart` (id or short id)",
        result: "The insight: id, short id, name, description, the full query, `dashboards` (ids), tags, last modified, its URL, and its result now (series with labels and totals, funnel steps, cohorts or rows; ≤ 92 points, 200 rows). Drawn as the dashboard draws it."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        guard let chart = try read.text("chart") else { throw ToolInvalid(detail: "\"chart\" is required: the chart's id.") }
        return Arguments(chart: chart)
    }

    func title(_ arguments: Arguments, project: Project?) -> String { String(localized: "看这张图", bundle: .module) }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let now = provider.now()
        return await provider.posthog(project) { client, link in
            let insight = try await Self.read(arguments.chart, client: client, link: link)
            let id = insight["id"]?.int ?? 0
            let tile = DashboardReading.tile(insight, id: id, dashboard: DashboardRef(id: 0, name: ""))
            var fields: [AskJSON.Field] = Self.definition(insight, client: client, link: link)
            var visual: AskVisual?
            if tile.canDraw, let query = tile.query {
                do {
                    let result = try await client.run(projectId: link.projectId, query: query, now: now)
                    fields.append(.init(key: "result", value: result.summary(kind: tile.kind)))
                    visual = .insight(tile, result)
                } catch {
                    fields.append(.init(key: "result", value: .obj(["error": "failed", "detail": .string(LiveProvider.failure(.posthog, error).message)])))
                }
            } else {
                fields.append(.init(key: "result", value: .obj(["note": "This kind of chart is not drawn on the phone; open it in PostHog."])))
            }
            return AskOutcome(json: .object(fields), detail: tile.name, source: .posthog, query: tile.query.map { $0.json }, visual: visual)
        }
    }

    /// An insight by id, or by the short id its URL carries.
    static func read(_ chart: String, client: PostHogClient, link: PostHogLink) async throws -> JSONValue {
        if let id = Int(chart) { return try await client.get("api/projects/\(link.projectId)/insights/\(id)/") }
        let short = chart.split(separator: "/").last.map(String.init) ?? chart
        let found = try await client.get("api/projects/\(link.projectId)/insights/?short_id=\(short.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? short)")
        guard let insight = found["results"]?.items?.first else { throw PostHogRefusal(status: 404, detail: "No chart with short id \(short).") }
        return insight
    }

    static func definition(_ insight: JSONValue, client: PostHogClient, link: PostHogLink) -> [AskJSON.Field] {
        let short = insight["short_id"]?.string
        let fields: AskJSON = .obj([
            "id": insight["id"]?.int.map(AskJSON.int), "shortId": short.map(AskJSON.string),
            "name": (insight["name"]?.string ?? insight["derived_name"]?.string).map(AskJSON.string),
            "description": insight["description"]?.string.map(AskJSON.string),
            "query": insight["query"].map(AskJSON.init),
            "dashboards": .array((insight["dashboards"]?.items ?? []).compactMap { $0.int.map(AskJSON.int) }),
            "tags": (insight["tags"]?.items).flatMap { $0.isEmpty ? nil : .array($0.compactMap { $0.string.map(AskJSON.string) }) },
            "lastModified": insight["last_modified_at"]?.string.map(AskJSON.string),
            "url": short.map { .string(client.page(link, "insights/\($0)").absoluteString) }
        ])
        if case .object(let list) = fields { return list }
        return []
    }
}

struct ChartTool: PostHogAPITool {
    let shapes: [ToolResultShape] = [.chart]
    struct Arguments: Equatable, Sendable {
        var query: JSONValue
        var title: String
    }

    let name = "chart"
    let summary = "Runs a PostHog query node and draws it as a dashboard chart the answer can show, without saving anything: TrendsQuery (series, breakdownFilter, properties, filterTestAccounts, dateRange, interval, trendsFilter.display), FunnelsQuery, RetentionQuery, LifecycleQuery, StickinessQuery, PathsQuery or HogQLQuery. For a chart the person wants to look at; insight_save keeps it."
    let parameters = [
        ToolParameter("query", ToolParameter.string("The query node as JSON text, e.g. {\"kind\":\"TrendsQuery\",\"series\":[{\"kind\":\"EventsNode\",\"event\":\"$pageview\",\"math\":\"dau\"}],\"dateRange\":{\"date_from\":\"-30d\"},\"properties\":[{\"key\":\"$os\",\"value\":[\"Android\"],\"operator\":\"exact\",\"type\":\"event\"}]}."), optional: false),
        ToolParameter("title", ToolParameter.string("The chart's name in the person's language."), optional: false)
    ]
    let doc = ToolDoc(
        arguments: "`project`, `query` (a query node as JSON text), `title`",
        result: "The query's result as `insight` returns it, and the query as run. Drawn as the dashboard draws that kind; nothing is saved."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let query = try PostHogQuery.source(read.values["query"])
        guard let title = try read.text("title") else { throw ToolInvalid(detail: "\"title\" is required: the chart's name.") }
        return Arguments(query: query, title: title)
    }

    func title(_ arguments: Arguments, project: Project?) -> String { arguments.title }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let now = provider.now()
        let query = arguments.query.json
        return await provider.posthog(project, query: query) { client, link in
            let tile = PostHogQuery.tile(arguments.query, name: arguments.title)
            let result = try await client.run(projectId: link.projectId, query: arguments.query, now: now)
            return AskOutcome(
                json: .obj(["title": .string(arguments.title), "kind": .string(tile.kind.rawValue), "query": .string(query), "result": result.summary(kind: tile.kind)]),
                source: .posthog, query: query, visual: .insight(tile, result)
            )
        }
    }
}

struct SQLTool: PostHogAPITool {
    let shapes: [ToolResultShape] = [.chart]
    struct Arguments: Equatable, Sendable {
        var query: String
    }

    let name = "sql"
    let summary = "Runs a HogQL SELECT on the project's PostHog (events, persons, sessions, groups, cohort and data-warehouse tables): columns and up to 200 rows, drawable as a table. For counts outside the metric tools. metric_window counts unique event users AND occurrences with filters, overall and by property. For custom SQL, GROUP BY ROLLUP(key) returns an independent total row; WITH TOTALS and WITH ROLLUP may omit it from the result. Check the rows. For a share comparison, return numerator, denominator and percentage side by side and sort by percentage. After an outer join, count verified matches: an unmatched right-hand ID may have a default value. Bound the query by timestamp and LIMIT. For app activity, identify the sending app by SDK ($lib); mobile websites also send $os. For a business outcome, its sender can be a backend: use event_properties to find where the event attributes it. A cross-platform SDK (React Native, Flutter) spans both systems: add $os for one. A platform's people who did something anywhere (paid on the website, say): pick the people by that platform's events, then count their events from every platform (person_id IN a subquery). A person's profile as it is now (what the product sets on people; first touch, from their first event with each field on any platform: $initial_utm_source, $initial_referring_domain, and $initial_host, which tells the website from an app's own web view): count by p.properties.<name> FROM persons AS p (the alias is required) WHERE p.id IN (SELECT person_id FROM events WHERE …). person.properties on events is a copy from when each event was sent, so first touch there is mostly empty. Retention by day or week and time in the app have their own tools (retention, engagement). HogQL: no aggregate inside another (aggregate per person in a subquery, then over people); toDate takes one argument (toDate(toTimeZone(timestamp, <the project's time zone>))); the sessions table has session_id, distinct_id, $start_timestamp, $end_timestamp and $session_duration (seconds) but no person_id or platform: join events on $session_id."
    let parameters = [ToolParameter("query", ToolParameter.string("A HogQL SELECT, e.g. SELECT properties.$os AS os, count(DISTINCT person_id) FROM events WHERE timestamp > now() - INTERVAL 7 DAY GROUP BY os ORDER BY 2 DESC LIMIT 20."), optional: false)]
    let doc = ToolDoc(arguments: "`project`, `query` (HogQL `SELECT`)", result: "`columns` and `rows` (≤ 200), or PostHog's error to fix the query by. Drawn as a table.")

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        guard let query = read.values["query"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            throw ToolInvalid(detail: "\"query\" is required: a HogQL SELECT.")
        }
        guard query.count <= 8_000 else { throw ToolInvalid(detail: "\"query\" is too long.") }
        return Arguments(query: query)
    }

    func title(_ arguments: Arguments, project: Project?) -> String { String(localized: "用 SQL 查", bundle: .module) }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let now = provider.now()
        return await provider.posthog(project, query: arguments.query) { client, link in
            let node: JSONValue = ["kind": "HogQLQuery", "query": .string(arguments.query)]
            let json = try await client.runQuery(projectId: link.projectId, node, name: "snuffle_ask_sql")
            let result = InsightResult.parse(json, kind: .table, at: now)
            let tile = PostHogQuery.tile(node, name: "SQL")
            return AskOutcome(
                json: result.summary(kind: .table), detail: String(localized: "\(result.rows.count) 行", bundle: .module), source: .posthog,
                query: arguments.query, visual: result.rows.isEmpty ? nil : .insight(tile, result)
            )
        }
    }
}

struct PostHogReadTool: PostHogAPITool {
    struct Arguments: Equatable, Sendable {
        var path: String
    }

    let name = "posthog_read"
    let summary = "GETs any of the project's PostHog API by path for what the other tools do not read: cohorts/, actions/, annotations/, feature_flags/, experiments/, surveys/, event_definitions/, property_definitions/?type=event, persons/?search=…, session_recordings/, insights/?search=…. Read-only."
    let parameters = [ToolParameter("path", ToolParameter.string("Under api/projects/<id>/, with any query string, e.g. \"annotations/?limit=20\"."), optional: false)]
    let doc = ToolDoc(arguments: "`project`, `path` (under `api/projects/<id>/`, starting with one of `PostHogReadTool.paths`: the project's analytics, never its settings or integrations)", result: "PostHog's JSON as it came, keys sorted, without any credential-like key, cut to fit (a long `results` list keeps its first items).")

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        guard var path = try read.text("path") else { throw ToolInvalid(detail: "\"path\" is required.") }
        if path.hasPrefix("/") { path.removeFirst() }
        if let range = path.range(of: #"^api/(projects|environments)/[^/]+/"#, options: .regularExpression) { path.removeSubrange(range) }
        let rawRoute = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        // Decode percent-encoding before checking traversal so `%2e%2e` or `%2f` cannot escape the allowlist.
        guard let decodedRoute = rawRoute.removingPercentEncoding,
              !decodedRoute.contains("%"),
              !decodedRoute.contains("\\"),
              !decodedRoute.contains("://"),
              !decodedRoute.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw ToolInvalid(detail: "\"path\" must start with one of \(Self.paths.joined(separator: ", ")).")
        }
        let segments = decodedRoute.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains("."), !segments.contains(".."),
              Self.paths.contains(where: { decodedRoute.hasPrefix($0) }),
              Self.paths.contains(where: { rawRoute.hasPrefix($0) }) else {
            throw ToolInvalid(detail: "\"path\" must start with one of \(Self.paths.joined(separator: ", ")).")
        }
        return Arguments(path: path)
    }

    /// What it may read: the project's analytics, never its settings, integrations or destinations, which hold keys
    /// and webhooks (`counting` reads the settings that count).
    static let paths = [
        "cohorts/", "actions/", "annotations/", "feature_flags/", "experiments/", "surveys/", "event_definitions/",
        "property_definitions/", "persons/", "session_recordings/", "insights/", "dashboards/", "groups/", "groups_types/"
    ]

    func title(_ arguments: Arguments, project: Project?) -> String {
        String(localized: "读 PostHog：\(arguments.path.split(separator: "?").first.map(String.init) ?? arguments.path)", bundle: .module)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let request = "GET /api/projects/\(project.posthog?.projectId ?? 0)/\(arguments.path)"
        return await provider.posthog(project, query: request) { client, link in
            let json = try await client.get("api/projects/\(link.projectId)/\(arguments.path)")
            var trimmed = json
            // Insights and dashboards come with their computed results: large, and `insight` reads them better.
            if var results = json["results"]?.items {
                results = results.map { item in
                    var item = item
                    for key in ["result", "tiles", "filters_hash", "last_refresh", "next_allowed_client_refresh", "cache_target_age"] { item.set(key, nil) }
                    return item
                }
                trimmed.set("results", .array(results))
            }
            return AskOutcome(json: AskJSON(trimmed.withoutCredentials), source: .posthog, query: request)
        }
    }
}

extension JSONValue {
    /// Without any key that holds a credential (the project's `secret_api_token`, an integration's `access_token`,
    /// a destination's `api_key`), at any depth: what a read hands the model never carries one.
    var withoutCredentials: JSONValue {
        switch self {
        case .object(let object):
            .object(object.reduce(into: [:]) { kept, entry in
                let key = entry.key.lowercased()
                guard !["token", "secret", "password", "api_key", "apikey", "private_key", "credential", "webhook", "authorization", "cookie"]
                    .contains(where: key.contains) else { return }
                kept[entry.key] = entry.value.withoutCredentials
            })
        case .array(let items): .array(items.map(\.withoutCredentials))
        default: self
        }
    }
}
