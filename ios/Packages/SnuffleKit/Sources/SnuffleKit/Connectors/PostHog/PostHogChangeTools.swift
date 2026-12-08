import Foundation

// 问问 changes a project's PostHog: charts, dashboards, annotations and the project's settings. Each reads what it
// would change first, so the person sees the change before it is made: making something new goes ahead at once,
// changing or removing what exists waits for their go-ahead (`AskChange.confirm`). Each keeps the requests that put
// things back (PostHog deletes softly, so even a delete is taken back). Feature flags, experiments, surveys, persons
// and anything that reaches the product's own users are left to PostHog itself.

extension PostHogConnector {
    var changeTools: [ToolSpec] {
        [
            ToolSpec(change: InsightSaveTool()), ToolSpec(change: DashboardSaveTool()), ToolSpec(change: AnnotationSaveTool()),
            ToolSpec(change: PostHogDeleteTool()), ToolSpec(change: ProjectSettingsTool())
        ]
    }
}

protocol PostHogChangeTool: ChangeTool {}

extension PostHogChangeTool {
    func offered(to project: Project) -> Bool { project.posthog != nil }
}

extension LiveProvider {
    /// Reads what a PostHog change would change: the change, or the outcome the model reads when it could not be read.
    func posthogChange(_ project: Project, _ body: @Sendable (PostHogClient, PostHogLink) async throws -> ChangePrep) async -> ChangePrep {
        guard let link = project.posthog else { return .outcome(AskRun.noPostHog()) }
        do {
            return try await withPostHog(link.connectionId) { try await body($0, link) }
        } catch let refusal as PostHogRefusal {
            return .outcome(refusal.outcome())
        } catch {
            return .outcome(AskRun.failed(.posthog, error))
        }
    }
}

extension PostHogQuery {
    /// A query in a line the person can read: what it counts, how, filtered and split by what, over when.
    static func describe(_ node: JSONValue?) -> String {
        guard var node, node != .null else { return "—" }
        if let source = node["source"], node["kind"]?.string?.hasSuffix("Node") == true, node["kind"]?.string != "EventsNode" { node = source }
        let kind = node["kind"]?.string ?? "?"
        if kind == "HogQLQuery" { return String((node["query"]?.string ?? "").prefix(240)) }
        var parts: [String] = []
        let steps = (node["series"]?.items ?? []).map { item -> String in
            let name = item["custom_name"]?.string ?? item["event"]?.string ?? item["name"]?.string ?? (item["id"]?.string.map { "action \($0)" } ?? "?")
            let math = item["math"]?.string.map { " (\($0)\(item["math_property"]?.string.map { " \($0)" } ?? ""))" } ?? ""
            let filters = (item["properties"]?.items ?? []).map(filter).joined(separator: ", ")
            return name + math + (filters.isEmpty ? "" : " [\(filters)]")
        }
        let label = kind.replacingOccurrences(of: "Query", with: "")
        parts.append(steps.isEmpty ? label : "\(label): " + steps.joined(separator: kind == "FunnelsQuery" ? " → " : " · "))
        let filters = (node["properties"]?.items ?? node["properties"]?["values"]?.items ?? []).flatMap { group in
            group["values"]?.items.map { $0.map(filter) } ?? [filter(group)]
        }
        if !filters.isEmpty { parts.append(filters.joined(separator: ", ")) }
        if node["filterTestAccounts"] == .bool(true) { parts.append("filterTestAccounts") }
        if let breakdown = node["breakdownFilter"]?["breakdown"]?.string ?? node["breakdownFilter"]?["breakdowns"]?.items?.first?["property"]?.string {
            parts.append("by \(breakdown)")
        }
        if let from = node["dateRange"]?["date_from"]?.string { parts.append(from + (node["dateRange"]?["date_to"]?.string.map { "…\($0)" } ?? "")) }
        if let interval = node["interval"]?.string { parts.append(interval) }
        if let display = node["trendsFilter"]?["display"]?.string { parts.append(display) }
        return parts.joined(separator: " · ")
    }

    /// A property filter in a few words: `$os = Android`.
    static func filter(_ item: JSONValue) -> String {
        let key = item["key"]?.string ?? item["type"]?.string ?? "?"
        let op = item["operator"]?.string ?? "exact"
        let value = item["value"].map { value -> String in
            if let items = value.items { return items.compactMap(\.string).joined(separator: "|") }
            return value.string ?? ""
        } ?? ""
        let sign = ["exact": "=", "is_not": "≠", "icontains": "~", "not_icontains": "!~", "gt": ">", "lt": "<", "is_set": "set", "is_not_set": "not set",
                    "in": "in", "not_in": "not in"][op] ?? op
        return value.isEmpty ? "\(key) \(sign)" : "\(key) \(sign) \(value)"
    }
}

// MARK: Charts

struct InsightSaveTool: PostHogChangeTool {
    struct Arguments: Sendable {
        var chart: String?
        var name: String?
        var description: String?
        var query: JSONValue?
        var addTo: [Int]
        var removeFrom: [Int]
    }

    let name = "insight_save"
    let summary = "Saves a PostHog chart (insight). Without chart, makes a new one from name and query (the same query node chart runs) and puts it on the dashboards in add_to; with chart, changes only what is given: name, description, query (the whole new node: read insight first and change what was asked), add_to, remove_from. A new chart is made at once; changing one asks the person first. An attached answer_chart without a chart id was never saved: keep it without chart."
    let parameters = [
        ToolParameter("chart", ToolParameter.string("The chart to change (id or short id); leave out to make a new one.")),
        ToolParameter("name", ToolParameter.string("The chart's name.")),
        ToolParameter("description", ToolParameter.string("What it shows, a line.")),
        ToolParameter("query", ToolParameter.string("The full query node as JSON text.")),
        ToolParameter("add_to", ["type": "array", "items": ["type": "integer"], "description": "Dashboard ids to put it on."]),
        ToolParameter("remove_from", ["type": "array", "items": ["type": "integer"], "description": "Dashboard ids to take it off (the chart stays saved)."])
    ]
    let doc = ToolDoc(
        arguments: "`project`, `chart`, `name`, `description`, `query`, `add_to`, `remove_from`, `change`",
        result: "The chart as saved: id, short id, name, dashboards and its URL. Made at once with an undo; a change to a saved chart waits for the person (`\"declined\"` when they say no)."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let chart = try read.text("chart")
        let query = read.has("query") ? try PostHogQuery.source(read.values["query"]) : nil
        let name = try read.text("name")
        if chart == nil, name == nil || query == nil { throw ToolInvalid(detail: "A new chart needs \"name\" and \"query\".") }
        let description = read.has("description") ? read.values["description"]?.text ?? "" : nil
        return Arguments(chart: chart, name: name, description: description, query: query, addTo: try read.ints("add_to"), removeFrom: try read.ints("remove_from"))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        arguments.chart == nil ? String(localized: "新建图表", bundle: .module) : String(localized: "改图表", bundle: .module)
    }

    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep {
        await provider.posthogChange(project) { client, link in
            let base = "api/projects/\(link.projectId)/"
            let boards = arguments.addTo + arguments.removeFrom
            var boardNames: [Int: String] = [:]
            if !boards.isEmpty {
                let list = try await client.get(base + "dashboards/?limit=200")
                for row in list["results"]?.items ?? [] { if let id = row["id"]?.int { boardNames[id] = row["name"]?.string ?? "#\(id)" } }
                if let unknown = boards.first(where: { boardNames[$0] == nil }) {
                    return .outcome(AskOutcome(json: AskRun.invalid("No dashboard \(unknown) in this project; read dashboards for the ids."), source: .posthog))
                }
            }
            func names(_ ids: [Int]) -> String { ids.map { boardNames[$0] ?? "#\($0)" }.joined(separator: "、") }

            guard let chart = arguments.chart else {
                let name = arguments.name ?? ""
                var lines = [AskChange.Line(String(localized: "图表", bundle: .module), after: name), .init(String(localized: "画的是", bundle: .module), after: PostHogQuery.describe(arguments.query))]
                if !arguments.addTo.isEmpty { lines.append(.init(String(localized: "放进看板", bundle: .module), after: names(arguments.addTo))) }
                let change = AskChange(id: call.id, projectId: project.id, verb: .create, object: .chart, name: name, summary: call.changeSummary, lines: lines, confirm: false)
                var body: JSONValue = ["name": .string(name), "query": PostHogQuery.saved(arguments.query ?? .null), "saved": true, "dashboards": .array(arguments.addTo.map { .number(Double($0)) })]
                if let description = arguments.description { body.set("description", .string(description)) }
                let request = PostHogRequest("POST", base + "insights/", body: body)
                return .change(change, .posthog(connectionId: link.connectionId) { client in
                    let made = try await client.send(request)
                    return Self.done(made, client: client, link: link, undo: made["id"]?.int.map { [PostHogRequest("PATCH", base + "insights/\($0)/", body: ["deleted": true])] } ?? [])
                })
            }

            let insight = try await InsightTool.read(chart, client: client, link: link)
            guard let id = insight["id"]?.int else { throw PostHogRefusal(status: 404, detail: "No chart \(chart).") }
            let path = base + "insights/\(id)/"
            let current = insight["name"]?.string ?? insight["derived_name"]?.string ?? "#\(id)"
            var patch: [String: JSONValue] = [:]
            var undo: [String: JSONValue] = [:]
            var lines: [AskChange.Line] = []
            if let name = arguments.name, name != insight["name"]?.string {
                patch["name"] = .string(name); undo["name"] = insight["name"] ?? .null
                lines.append(.init(String(localized: "名称", bundle: .module), before: current, after: name))
            }
            if let description = arguments.description, description != (insight["description"]?.text ?? "") {
                patch["description"] = .string(description); undo["description"] = insight["description"] ?? .null
                lines.append(.init(String(localized: "说明", bundle: .module), before: insight["description"]?.string, after: description.isEmpty ? nil : description))
            }
            if let query = arguments.query {
                // The chart's own wrapper is kept, with how it is drawn (a SQL chart's display and settings).
                var saved = PostHogQuery.saved(query)
                if var wrapper = insight["query"], wrapper["kind"] == saved["kind"], wrapper["source"] != nil {
                    wrapper.set("source", query)
                    saved = wrapper
                }
                let before = insight["query"]?["source"] ?? insight["query"]
                if before != query {
                    patch["query"] = saved; undo["query"] = insight["query"] ?? .null
                    lines.append(.init(String(localized: "画的是", bundle: .module), before: PostHogQuery.describe(insight["query"]), after: PostHogQuery.describe(saved)))
                }
            }
            let on = (insight["dashboards"]?.items ?? []).compactMap(\.int)
            let next = on.filter { !arguments.removeFrom.contains($0) } + arguments.addTo.filter { !on.contains($0) }
            if next != on {
                patch["dashboards"] = .array(next.map { .number(Double($0)) }); undo["dashboards"] = .array(on.map { .number(Double($0)) })
                let added = next.filter { !on.contains($0) }, removed = on.filter { !next.contains($0) }
                if !added.isEmpty { lines.append(.init(String(localized: "放进看板", bundle: .module), after: names(added))) }
                if !removed.isEmpty { lines.append(.init(String(localized: "从看板拿掉", bundle: .module), before: names(removed))) }
            }
            guard !patch.isEmpty else {
                return .outcome(AskOutcome(json: .obj(["note": "Nothing to change: the chart already is this way."]), source: .posthog))
            }
            // Only putting it on more dashboards changes nothing that is there.
            let additive = Set(patch.keys) == ["dashboards"] && on.allSatisfy(next.contains)
            let change = AskChange(id: call.id, projectId: project.id, verb: .update, object: .chart, name: current, summary: call.changeSummary, lines: lines, confirm: !additive)
            let request = PostHogRequest("PATCH", path, body: .object(patch))
            let back = PostHogRequest("PATCH", path, body: .object(undo))
            return .change(change, .posthog(connectionId: link.connectionId) { client in
                Self.done(try await client.send(request), client: client, link: link, undo: [back])
            })
        }
    }

    static func done(_ insight: JSONValue, client: PostHogClient, link: PostHogLink, undo: [PostHogRequest]) -> PreparedChange.Done {
        let short = insight["short_id"]?.string
        let url = short.map { client.page(link, "insights/\($0)") }
        return PreparedChange.Done(
            json: .obj([
                "id": insight["id"]?.int.map(AskJSON.int), "shortId": short.map(AskJSON.string), "name": insight["name"]?.string.map(AskJSON.string),
                "dashboards": .array((insight["dashboards"]?.items ?? []).compactMap { $0.int.map(AskJSON.int) }),
                "url": url.map { .string($0.absoluteString) }
            ]),
            undo: undo, url: url, name: insight["name"]?.string, id: insight["id"]?.int
        )
    }
}

// MARK: Dashboards

struct DashboardSaveTool: PostHogChangeTool {
    struct Arguments: Sendable {
        var dashboard: Int?
        var name: String?
        var description: String?
        var pinned: Bool?
        var filters: JSONValue?
        var text: String?
        var remove: [Int]
        var order: [Int]
    }

    let name = "dashboard_save"
    let summary = "Saves a PostHog dashboard. Without dashboard, makes a new one (name, description, pinned, text). With dashboard, changes only what is given: name, description, pinned, filters (the dashboard's own, applied to every chart: date_from, properties), text (a Markdown card to add), remove (tile ids, from dashboards), order (tile ids top to bottom). Charts go on with insight_save. A new dashboard, or only a text card added, is made at once; any other change asks the person first."
    let parameters = [
        ToolParameter("dashboard", ToolParameter.integer("The dashboard to change; leave out to make a new one.")),
        ToolParameter("name", ToolParameter.string("Its name.")),
        ToolParameter("description", ToolParameter.string("A line about it.")),
        ToolParameter("pinned", ["type": "boolean", "description": "Pinned in PostHog's sidebar."]),
        ToolParameter("filters", ToolParameter.string("The dashboard's filters as JSON text, replacing them, e.g. {\"date_from\":\"-30d\",\"properties\":[{\"key\":\"$os\",\"value\":[\"Android\"],\"operator\":\"exact\",\"type\":\"event\"}]}; {} clears them.")),
        ToolParameter("text", ToolParameter.string("Markdown for a new text card, added at the end.")),
        ToolParameter("remove", ["type": "array", "items": ["type": "integer"], "description": "Tile ids to take off (a chart stays saved)."]),
        ToolParameter("order", ["type": "array", "items": ["type": "integer"], "description": "Tile ids in the order they should go, top first; tiles left out follow."])
    ]
    let doc = ToolDoc(
        arguments: "`project`, `dashboard`, `name`, `description`, `pinned`, `filters`, `text`, `remove`, `order`, `change`",
        result: "The dashboard as saved: id, name, its tiles (as `dashboards` lists them) and URL."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let dashboard = read.has("dashboard") ? try read.int("dashboard", in: 1...Int.max, default: 1) : nil
        var filters: JSONValue?
        if read.has("filters") {
            filters = read.values["filters"]?.text.flatMap(JSONValue.parse) ?? read.values["filters"]
            guard case .object? = filters else { throw ToolInvalid(detail: "\"filters\" must be a JSON object as text.") }
        }
        let text = read.values["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pinned: Bool? = read.has("pinned") ? read.values["pinned"] == .bool(true) : nil
        let arguments = Arguments(
            dashboard: dashboard, name: try read.text("name"), description: read.has("description") ? read.values["description"]?.text ?? "" : nil,
            pinned: pinned, filters: filters, text: text?.isEmpty == false ? String(text!.prefix(4_000)) : nil,
            remove: try read.ints("remove"), order: try read.ints("order")
        )
        if dashboard == nil, arguments.name == nil { throw ToolInvalid(detail: "A new dashboard needs \"name\".") }
        return arguments
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        arguments.dashboard == nil ? String(localized: "新建看板", bundle: .module) : String(localized: "改看板", bundle: .module)
    }

    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep {
        await provider.posthogChange(project) { client, link in
            let base = "api/projects/\(link.projectId)/dashboards/"
            guard let id = arguments.dashboard else {
                let name = arguments.name ?? ""
                var lines = [AskChange.Line(String(localized: "看板", bundle: .module), after: name)]
                if let text = arguments.text { lines.append(.init(String(localized: "文字卡", bundle: .module), after: String(text.prefix(120)))) }
                var body: JSONValue = ["name": .string(name)]
                if let description = arguments.description { body.set("description", .string(description)) }
                if let pinned = arguments.pinned { body.set("pinned", .bool(pinned)) }
                if let filters = arguments.filters { body.set("filters", filters) }
                let change = AskChange(id: call.id, projectId: project.id, verb: .create, object: .dashboard, name: name, summary: call.changeSummary, lines: lines, confirm: false)
                let text = arguments.text
                let request = PostHogRequest("POST", base, body: body)
                return .change(change, .posthog(connectionId: link.connectionId) { client in
                    var made = try await client.send(request)
                    guard let id = made["id"]?.int else { throw PostHogRefusal(status: 500, detail: "PostHog made no dashboard.") }
                    let undo = [PostHogRequest("PATCH", base + "\(id)/", body: ["deleted": true])]
                    guard let text else { return Self.done(made, client: client, link: link, undo: undo) }
                    // The dashboard is made either way: a text card PostHog refuses leaves it, and its undo, as made.
                    do {
                        made = try await client.send(PostHogRequest("PATCH", base + "\(id)/", body: ["tiles": [["text": ["body": .string(text)], "layouts": [:]]]]))
                        return Self.done(made, client: client, link: link, undo: undo)
                    } catch {
                        var done = Self.done(made, client: client, link: link, undo: undo)
                        done.json = .obj(["dashboard": done.json, "text": .string("Not added: \((error as? PostHogRefusal)?.detail ?? error.localizedDescription)")])
                        return done
                    }
                })
            }

            let path = base + "\(id)/"
            let current = try await client.get(path + "?refresh=force_cache")
            let tiles = (current["tiles"]?.items ?? []).filter { $0["deleted"] != .bool(true) && $0["insight"]?["deleted"] != .bool(true) }
            let tileIds = tiles.compactMap { $0["id"]?.int }
            func tileName(_ id: Int) -> String {
                guard let tile = tiles.first(where: { $0["id"]?.int == id }) else { return "#\(id)" }
                if let insight = tile["insight"], case .object = insight { return insight["name"]?.string ?? insight["derived_name"]?.string ?? "#\(id)" }
                return String((tile["text"]?["body"]?.string ?? "").prefix(40))
            }
            if let unknown = (arguments.remove + arguments.order).first(where: { !tileIds.contains($0) }) {
                return .outcome(AskOutcome(json: AskRun.invalid("No tile \(unknown) on this dashboard; read dashboards with dashboard \(id) for tile ids."), source: .posthog))
            }
            let dashboardName = current["name"]?.string ?? "#\(id)"
            var patch: [String: JSONValue] = [:], undo: [String: JSONValue] = [:]
            var lines: [AskChange.Line] = []
            var confirm = false
            if let name = arguments.name, name != current["name"]?.string {
                patch["name"] = .string(name); undo["name"] = current["name"] ?? .null; confirm = true
                lines.append(.init(String(localized: "名称", bundle: .module), before: dashboardName, after: name))
            }
            if let description = arguments.description, description != (current["description"]?.text ?? "") {
                patch["description"] = .string(description); undo["description"] = current["description"] ?? .null; confirm = true
                lines.append(.init(String(localized: "说明", bundle: .module), before: current["description"]?.string, after: description.isEmpty ? nil : description))
            }
            if let pinned = arguments.pinned, pinned != (current["pinned"] == .bool(true)) {
                patch["pinned"] = .bool(pinned); undo["pinned"] = .bool(!pinned); confirm = true
                lines.append(.init(String(localized: "置顶", bundle: .module), before: pinned ? nil : "✓", after: pinned ? "✓" : nil))
            }
            if let filters = arguments.filters, filters != (current["filters"] ?? [:]) {
                patch["filters"] = filters; undo["filters"] = current["filters"] ?? [:]; confirm = true
                lines.append(.init(String(localized: "看板过滤", bundle: .module), before: Self.describeFilters(current["filters"]), after: Self.describeFilters(filters)))
            }
            var tilePatch: [JSONValue] = [], tileUndo: [JSONValue] = []
            for tile in arguments.remove {
                tilePatch.append(["id": .number(Double(tile)), "deleted": true]); tileUndo.append(["id": .number(Double(tile)), "deleted": false])
                lines.append(.init(String(localized: "拿掉", bundle: .module), before: tileName(tile)))
                confirm = true
            }
            if !arguments.order.isEmpty {
                let kept = tiles.filter { !arguments.remove.contains($0["id"]?.int ?? 0) }
                let layouts = Self.layouts(kept, order: arguments.order)
                for (tile, layout) in layouts {
                    tilePatch.append(["id": .number(Double(tile)), "layouts": layout])
                    tileUndo.append(["id": .number(Double(tile)), "layouts": tiles.first { $0["id"]?.int == tile }?["layouts"] ?? [:]])
                }
                lines.append(.init(String(localized: "顺序", bundle: .module), after: arguments.order.map(tileName).joined(separator: " → ")))
                confirm = true
            }
            if let text = arguments.text {
                tilePatch.append(["text": ["body": .string(text)], "layouts": [:]])
                lines.append(.init(String(localized: "文字卡", bundle: .module), after: String(text.prefix(120))))
            }
            if !tilePatch.isEmpty { patch["tiles"] = .array(tilePatch) }
            guard !patch.isEmpty else {
                return .outcome(AskOutcome(json: .obj(["note": "Nothing to change: the dashboard already is this way."]), source: .posthog))
            }
            if !tileUndo.isEmpty { undo["tiles"] = .array(tileUndo) }
            let change = AskChange(id: call.id, projectId: project.id, verb: .update, object: .dashboard, name: dashboardName, summary: call.changeSummary, lines: lines, confirm: confirm)
            let request = PostHogRequest("PATCH", path, body: .object(patch))
            let adds = arguments.text != nil
            let restore = undo
            return .change(change, .posthog(connectionId: link.connectionId) { client in
                let saved = try await client.send(request)
                var back = restore
                if adds {
                    // The text card made now goes again on undo.
                    let made = (saved["tiles"]?.items ?? []).compactMap { $0["id"]?.int }.filter { !tileIds.contains($0) }
                    back["tiles"] = .array((back["tiles"]?.items ?? []) + made.map { ["id": .number(Double($0)), "deleted": true] })
                }
                return Self.done(saved, client: client, link: link, undo: back.isEmpty ? [] : [PostHogRequest("PATCH", path, body: .object(back))])
            })
        }
    }

    /// New layouts for `tiles` with `order` first: each keeps its size and flows left to right, top to bottom, on
    /// PostHog's 12-column grid; on a phone (`xs`) one under another.
    static func layouts(_ tiles: [JSONValue], order: [Int]) -> [(Int, JSONValue)] {
        let ids = tiles.compactMap { $0["id"]?.int }
        let sequence = order.filter(ids.contains) + ids.filter { !order.contains($0) }
        var x = 0, y = 0, rowHeight = 0, phoneY = 0
        return sequence.map { id in
            let tile = tiles.first { $0["id"]?.int == id }
            let small = tile?["layouts"]?["sm"]
            let isText = tile?["text"].map { if case .object = $0 { true } else { false } } ?? false
            let w = min(max(small?["w"]?.int ?? (isText ? 12 : 6), 1), 12)
            let h = max(small?["h"]?.int ?? (isText ? 2 : 5), 1)
            if x + w > 12 { x = 0; y += rowHeight; rowHeight = 0 }
            let layout: JSONValue = [
                "sm": ["x": .number(Double(x)), "y": .number(Double(y)), "w": .number(Double(w)), "h": .number(Double(h))],
                "xs": ["x": 0, "y": .number(Double(phoneY)), "w": 1, "h": .number(Double(h))]
            ]
            x += w; rowHeight = max(rowHeight, h); phoneY += h
            return (id, layout)
        }
    }

    static func describeFilters(_ filters: JSONValue?) -> String? {
        guard let filters, let fields = filters.fields, !fields.isEmpty else { return nil }
        var parts: [String] = []
        if let from = filters["date_from"]?.string { parts.append(from + (filters["date_to"]?.string.map { "…\($0)" } ?? "")) }
        parts += (filters["properties"]?.items ?? []).map(PostHogQuery.filter)
        return parts.isEmpty ? filters.json : parts.joined(separator: ", ")
    }

    static func done(_ dashboard: JSONValue, client: PostHogClient, link: PostHogLink, undo: [PostHogRequest]) -> PreparedChange.Done {
        let id = dashboard["id"]?.int ?? 0
        let url = client.page(link, "dashboard/\(id)")
        return PreparedChange.Done(json: DashboardsTool.detail(dashboard, link: link, client: client), undo: undo, url: url, name: dashboard["name"]?.string, id: id)
    }
}

// MARK: Annotations

struct AnnotationSaveTool: PostHogChangeTool {
    struct Arguments: Sendable {
        var annotation: Int?
        var content: String?
        var date: String?
    }

    let name = "annotation_save"
    let summary = "Saves a PostHog annotation, the note every chart of the project shows on a day (a release, a campaign, an outage). Without annotation, makes one from content and date at once; with annotation, changes its content or date after asking. List them with posthog_read \"annotations/\"."
    let parameters = [
        ToolParameter("annotation", ToolParameter.integer("The annotation to change; leave out to make one.")),
        ToolParameter("content", ToolParameter.string("What happened, a short line.")),
        ToolParameter("date", ToolParameter.string("YYYY-MM-DD in the project's time zone, or an ISO 8601 time."))
    ]
    let doc = ToolDoc(arguments: "`project`, `annotation`, `content`, `date`, `change`", result: "The annotation as saved: id, content, date.")

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let content = read.values["content"]?.string.map { String($0.prefix(400)) }
        let date = try read.text("date")
        let annotation = read.has("annotation") ? try read.int("annotation", in: 1...Int.max, default: 1) : nil
        if annotation == nil, content == nil || date == nil { throw ToolInvalid(detail: "A new annotation needs \"content\" and \"date\".") }
        return Arguments(annotation: annotation, content: content, date: date)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        arguments.annotation == nil ? String(localized: "加注释", bundle: .module) : String(localized: "改注释", bundle: .module)
    }

    /// The instant PostHog marks: a day starts at midnight in the project's zone.
    static func marker(_ text: String, zone: TimeZone) throws(ToolInvalid) -> String {
        if let day = AskDay(text), let start = DashboardReading.Counting.dayStart(day.description, in: zone) { return AskContext.stamp(start) }
        if let instant = ISO8601.parse(text) { return AskContext.stamp(instant) }
        throw ToolInvalid(detail: "\"date\" must be YYYY-MM-DD or an ISO 8601 time.")
    }

    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep {
        let zone = project.posthog.flatMap { TimeZone(identifier: $0.timeZone) } ?? .gmt
        let marker = try arguments.date.map { text throws(ToolInvalid) in try Self.marker(text, zone: zone) }
        return await provider.posthogChange(project) { client, link in
            let base = "api/projects/\(link.projectId)/annotations/"
            guard let id = arguments.annotation else {
                let content = arguments.content ?? ""
                let change = AskChange(
                    id: call.id, projectId: project.id, verb: .create, object: .annotation, name: content, summary: call.changeSummary,
                    lines: [.init(String(localized: "注释", bundle: .module), after: content), .init(String(localized: "日期", bundle: .module), after: arguments.date)], confirm: false
                )
                let request = PostHogRequest("POST", base, body: ["content": .string(content), "date_marker": .string(marker ?? ""), "scope": "project"])
                return .change(change, .posthog(connectionId: link.connectionId) { client in
                    let made = try await client.send(request)
                    return Self.done(made, undo: made["id"]?.int.map { [PostHogRequest("PATCH", base + "\($0)/", body: ["deleted": true])] } ?? [])
                })
            }
            let path = base + "\(id)/"
            let current = try await client.get(path)
            var patch: [String: JSONValue] = [:], undo: [String: JSONValue] = [:], lines: [AskChange.Line] = []
            if let content = arguments.content, content != current["content"]?.string {
                patch["content"] = .string(content); undo["content"] = current["content"] ?? .null
                lines.append(.init(String(localized: "注释", bundle: .module), before: current["content"]?.string, after: content))
            }
            if let marker, marker != current["date_marker"]?.string {
                patch["date_marker"] = .string(marker); undo["date_marker"] = current["date_marker"] ?? .null
                lines.append(.init(String(localized: "日期", bundle: .module), before: current["date_marker"]?.string.map { String($0.prefix(10)) }, after: arguments.date))
            }
            guard !patch.isEmpty else { return .outcome(AskOutcome(json: .obj(["note": "Nothing to change."]), source: .posthog)) }
            let change = AskChange(id: call.id, projectId: project.id, verb: .update, object: .annotation, name: current["content"]?.string ?? "#\(id)", summary: call.changeSummary, lines: lines, confirm: true)
            let request = PostHogRequest("PATCH", path, body: .object(patch)), back = PostHogRequest("PATCH", path, body: .object(undo))
            return .change(change, .posthog(connectionId: link.connectionId) { client in Self.done(try await client.send(request), undo: [back]) })
        }
    }

    static func done(_ annotation: JSONValue, undo: [PostHogRequest]) -> PreparedChange.Done {
        PreparedChange.Done(
            json: .obj(["id": annotation["id"]?.int.map(AskJSON.int), "content": annotation["content"]?.string.map(AskJSON.string), "date": annotation["date_marker"]?.string.map(AskJSON.string)]),
            undo: undo, url: nil, name: annotation["content"]?.string
        )
    }
}

// MARK: Deleting

struct PostHogDeleteTool: PostHogChangeTool {
    enum Kind: String, CaseIterable, Sendable {
        case chart, dashboard, annotation
    }

    struct Arguments: Sendable {
        var kind: Kind
        var id: String
    }

    let name = "posthog_delete"
    let summary = "Deletes a PostHog chart, dashboard (its charts stay saved) or annotation, after the person says yes. PostHog keeps deleted things, so it can be taken back. To take a chart off one dashboard only, use insight_save remove_from or dashboard_save remove."
    let parameters = [
        ToolParameter("kind", ToolParameter.string(nil, values: Kind.allCases.map(\.rawValue)), optional: false),
        ToolParameter("id", ToolParameter.string("Its id (a chart's short id also works)."), optional: false)
    ]
    let doc = ToolDoc(arguments: "`project`, `kind` (`chart`, `dashboard`, `annotation`), `id`, `change`", result: "`{\"deleted\": true}` once the person said yes (`\"declined\"` when not).")

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let kind = try read.choice("kind", Kind.self, default: nil)
        guard let id = try read.text("id") else { throw ToolInvalid(detail: "\"id\" is required.") }
        if kind != .chart, Int(id) == nil { throw ToolInvalid(detail: "\"id\" must be a number.") }
        return Arguments(kind: kind, id: id)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        switch arguments.kind {
        case .chart: String(localized: "删除图表", bundle: .module)
        case .dashboard: String(localized: "删除看板", bundle: .module)
        case .annotation: String(localized: "删除注释", bundle: .module)
        }
    }

    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep {
        await provider.posthogChange(project) { client, link in
            let base = "api/projects/\(link.projectId)/"
            let current: JSONValue, path: String, object: AskChange.Object, name: String
            var restore: JSONValue = ["deleted": false]
            switch arguments.kind {
            case .chart:
                current = try await InsightTool.read(arguments.id, client: client, link: link)
                path = base + "insights/\(current["id"]?.int ?? 0)/"
                object = .chart
                name = current["name"]?.string ?? current["derived_name"]?.string ?? arguments.id
                // A deleted chart leaves its dashboards; taking it back puts it on them again.
                restore.set("dashboards", current["dashboards"] ?? [])
            case .dashboard:
                path = base + "dashboards/\(arguments.id)/"
                current = try await client.get(path + "?refresh=force_cache")
                object = .dashboard
                name = current["name"]?.string ?? arguments.id
            case .annotation:
                path = base + "annotations/\(arguments.id)/"
                current = try await client.get(path)
                object = .annotation
                name = current["content"]?.string ?? arguments.id
            }
            var lines = [AskChange.Line(String(localized: "删除", bundle: .module), before: name)]
            if arguments.kind == .dashboard {
                let charts = (current["tiles"]?.items ?? []).count { $0["insight"]?["id"]?.int != nil && $0["deleted"] != .bool(true) }
                lines.append(.init(String(localized: "上面的图表", bundle: .module), before: String(localized: "\(charts) 张，留着", bundle: .module)))
            }
            let change = AskChange(id: call.id, projectId: project.id, verb: .delete, object: object, name: name, summary: call.changeSummary, lines: lines, confirm: true)
            let request = PostHogRequest("PATCH", path, body: ["deleted": true]), back = PostHogRequest("PATCH", path, body: restore)
            return .change(change, .posthog(connectionId: link.connectionId) { client in
                _ = try await client.send(request)
                return PreparedChange.Done(json: .obj(["deleted": .bool(true), "kind": .string(arguments.kind.rawValue), "id": .string(arguments.id)]), undo: [back], url: nil)
            })
        }
    }
}

// MARK: Project settings

struct ProjectSettingsTool: PostHogChangeTool {
    struct Arguments: Sendable {
        var timeZone: String?
        var weekStart: String?
        var testFilters: JSONValue?
        var filterByDefault: Bool?
    }

    let name = "project_settings_update"
    let summary = "Changes the PostHog project's settings, after the person says yes: timezone (every chart's days, and Snuffle's \"today\"), week_start, test_account_filters (the filters \"filter out internal and test users\" applies, e.g. simulators or the team) and filter_test_accounts (whether new charts apply them). Read the current ones with counting first."
    let parameters = [
        ToolParameter("timezone", ToolParameter.string("An IANA zone, e.g. Asia/Tokyo.")),
        ToolParameter("week_start", ToolParameter.string(nil, values: ["monday", "sunday"])),
        ToolParameter("test_account_filters", ToolParameter.string("The whole new list as JSON text, e.g. [{\"key\":\"$device_type\",\"value\":[\"Simulator\"],\"operator\":\"is_not\",\"type\":\"event\"}].")),
        ToolParameter("filter_test_accounts", ["type": "boolean", "description": "New charts filter test accounts by default."])
    ]
    let doc = ToolDoc(
        arguments: "`project`, `timezone`, `week_start` (`monday`, `sunday`), `test_account_filters` (JSON text), `filter_test_accounts`, `change`",
        result: "The settings as saved. Waits for the person; Snuffle reads the project again after."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let zone = try read.text("timezone")
        if let zone, TimeZone(identifier: zone) == nil { throw ToolInvalid(detail: "\"timezone\" must be an IANA zone such as Asia/Tokyo.") }
        let week = try read.text("week_start")?.lowercased()
        if let week, !["monday", "sunday"].contains(week) { throw ToolInvalid(detail: "\"week_start\" is monday or sunday.") }
        var filters: JSONValue?
        if read.has("test_account_filters") {
            filters = read.values["test_account_filters"]?.text.flatMap(JSONValue.parse) ?? read.values["test_account_filters"]
            guard case .array? = filters else { throw ToolInvalid(detail: "\"test_account_filters\" must be a JSON list as text.") }
        }
        let byDefault: Bool? = read.has("filter_test_accounts") ? read.values["filter_test_accounts"] == .bool(true) : nil
        let arguments = Arguments(timeZone: zone, weekStart: week, testFilters: filters, filterByDefault: byDefault)
        if zone == nil, week == nil, filters == nil, byDefault == nil { throw ToolInvalid(detail: "Give at least one setting to change.") }
        return arguments
    }

    func title(_ arguments: Arguments, project: Project?) -> String { String(localized: "改 PostHog 项目设置", bundle: .module) }

    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep {
        await provider.posthogChange(project) { client, link in
            let path = "api/projects/\(link.projectId)/"
            let current = try await client.get(path)
            var patch: [String: JSONValue] = [:], undo: [String: JSONValue] = [:], lines: [AskChange.Line] = []
            if let zone = arguments.timeZone, zone != current["timezone"]?.string {
                patch["timezone"] = .string(zone); undo["timezone"] = current["timezone"] ?? "UTC"
                lines.append(.init(String(localized: "时区", bundle: .module), before: current["timezone"]?.string, after: zone))
            }
            if let week = arguments.weekStart {
                let day = week == "monday" ? 1 : 0
                if current["week_start_day"]?.int != day {
                    patch["week_start_day"] = .number(Double(day)); undo["week_start_day"] = current["week_start_day"] ?? .null
                    let name = { (d: Int?) -> String? in d.map { $0 == 1 ? String(localized: "周一", bundle: .module) : String(localized: "周日", bundle: .module) } }
                    lines.append(.init(String(localized: "每周从", bundle: .module), before: name(current["week_start_day"]?.int ?? 0), after: name(day)))
                }
            }
            if let filters = arguments.testFilters, filters != (current["test_account_filters"] ?? []) {
                patch["test_account_filters"] = filters; undo["test_account_filters"] = current["test_account_filters"] ?? []
                let describe = { (list: JSONValue?) -> String? in
                    let items = (list?.items ?? []).map(PostHogQuery.filter)
                    return items.isEmpty ? nil : items.joined(separator: ", ")
                }
                lines.append(.init(String(localized: "测试用户过滤", bundle: .module), before: describe(current["test_account_filters"]), after: describe(filters)))
            }
            if let byDefault = arguments.filterByDefault, byDefault != (current["test_account_filters_default_checked"] == .bool(true)) {
                patch["test_account_filters_default_checked"] = .bool(byDefault); undo["test_account_filters_default_checked"] = .bool(!byDefault)
                lines.append(.init(String(localized: "新图默认过滤", bundle: .module), before: byDefault ? nil : "✓", after: byDefault ? "✓" : nil))
            }
            guard !patch.isEmpty else { return .outcome(AskOutcome(json: .obj(["note": "Nothing to change: the project already is this way."]), source: .posthog)) }
            let change = AskChange(
                id: call.id, projectId: project.id, verb: .update, object: .projectSettings, name: current["name"]?.string ?? link.projectName,
                summary: call.changeSummary, lines: lines, confirm: true
            )
            let request = PostHogRequest("PATCH", path, body: .object(patch)), back = PostHogRequest("PATCH", path, body: .object(undo))
            let keys = Array(patch.keys)
            return .change(change, .posthog(connectionId: link.connectionId) { client in
                let saved = try await client.send(request)
                return PreparedChange.Done(json: AskJSON(.object(Dictionary(uniqueKeysWithValues: keys.map { ($0, saved[$0] ?? .null) }))), undo: [back], url: client.page(link, "settings/project"))
            })
        }
    }
}
