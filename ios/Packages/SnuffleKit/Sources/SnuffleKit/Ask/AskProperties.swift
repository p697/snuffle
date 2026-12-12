import Foundation

// Event properties for 问问: what an event carries (`event_properties`), conditions on them (`where`), splits by one
// (breakdown `property`) and the spread of one (`property_stats`). Names come from the catalog or the two sender
// fields below. Values go into HogQL as literals and only aggregates come back.

/// A condition on one of an event's properties: `deck = "Kanji N4"`, `score >= 60`, `passed = true`.
struct AskFilter: Equatable, Sendable {
    enum Op: String, CaseIterable, Sendable {
        case equals = "="
        case notEquals = "!="
        case greater = ">"
        case greaterOrEqual = ">="
        case less = "<"
        case lessOrEqual = "<="
        case startsWith = "starts_with"
    }

    enum Value: Equatable, Sendable {
        case text(String)
        case number(Double)
        case bool(Bool)
    }

    var property: String
    var op: Op
    var value: Value

    /// The most conditions a call (or a funnel step) takes.
    static let limit = 3

    var sender: Bool { property == "$lib" || property == "$app_version" }

    /// The parameter's schema: a list of conditions, all of which a send must meet.
    static func parameter(_ what: String) -> JSONValue {
        [
            "type": "array",
            "description": .string("\(what) Up to \(limit), all met. Sender: $lib = exact SDK, $app_version = exact version or starts_with '3.' for all 3.x. Other names from event_properties: =, != (includes missing), comparisons for numbers, starts_with for split text."),
            "items": [
                "type": "object",
                "properties": [
                    "property": ["type": "string"],
                    "op": ["type": "string", "enum": .array(Op.allCases.map { .string($0.rawValue) })],
                    "value": ["type": ["string", "number", "boolean"]]
                ],
                "required": ["property", "op", "value"],
                "additionalProperties": false
            ]
        ]
    }

    /// "deck = 'Kanji N4'", for the person's line and the model's definition.
    var text: String {
        let shown = switch value {
        case .text(let text): "'\(text)'"
        case .number(let number): AskJSON.plain(number)
        case .bool(let flag): flag ? "true" : "false"
        }
        return "\(property) \(op.rawValue) \(shown)"
    }
}

extension Array where Element == AskFilter {
    var needsCatalog: Bool { contains { !$0.sender } }
}

extension ToolArguments {
    /// Conditions on the event's properties, as given; checked against the event when the call runs
    /// (`EventCatalog.check`).
    func filters(_ key: String = "where") throws(ToolInvalid) -> [AskFilter] {
        guard let value = values[key], value != .null else { return [] }
        guard case .array(let items) = value else { throw ToolInvalid(detail: "\"\(key)\" must be a list of conditions.") }
        guard items.count <= AskFilter.limit else { throw ToolInvalid(detail: "\"\(key)\" takes at most \(AskFilter.limit) conditions.") }
        return try items.map { item throws(ToolInvalid) in try Self.filter(item, key: key) }
    }

    static func filter(_ item: JSONValue, key: String) throws(ToolInvalid) -> AskFilter {
        let read = ToolArguments(item)
        guard read.values.keys.allSatisfy({ ["property", "op", "value"].contains($0) }),
              item["property"]?.text != nil, let property = try read.text("property") else {
            throw ToolInvalid(detail: "Each condition in \"\(key)\" takes property, op and value.")
        }
        let op = try read.choice("op", AskFilter.Op.self, default: .equals)
        let value: AskFilter.Value
        switch read.values["value"] {
        case .string(let text)?: value = .text(text)
        case .number(let number)? where number.isFinite: value = .number(number)
        case .bool(let flag)?: value = .bool(flag)
        default: throw ToolInvalid(detail: "Each of \"\(key)\" needs \"value\": text, a number or true/false.")
        }
        if case .text(let text) = value, text.count > 200 { throw ToolInvalid(detail: "A value in \"\(key)\" is too long.") }
        let filter = AskFilter(property: property, op: op, value: value)
        if property.hasPrefix("$") {
            guard filter.sender, case .text(let text) = value, AskGroup.senderValue(text),
                  op == .equals || property == "$app_version" && op == .startsWith,
                  property != "$app_version" || !text.lowercased().hasSuffix(".x") else {
                throw ToolInvalid(detail: "Only $lib = exact SDK and $app_version = exact version or starts_with a literal prefix (e.g. '3.' for 3.x) are allowed; use text up to 64 bytes.")
            }
        } else if op == .startsWith {
            guard case .text(let text) = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 200 else {
                throw ToolInvalid(detail: "starts_with needs a non-empty text prefix (200 bytes max).")
            }
        }
        return filter
    }
}

/// A funnel step: an event, and which of its sends count.
struct AskStep: Equatable, Sendable, ExpressibleByStringLiteral {
    var event: String
    var filters: [AskFilter] = []
    var platform: String?

    init(event: String, filters: [AskFilter] = [], platform: String? = nil) {
        self.event = event
        self.filters = filters
        self.platform = platform
    }

    init(stringLiteral event: String) {
        self.init(event: event)
    }

    /// "review_shared (card = 'score')", as the funnel names the step.
    var label: String {
        let conditions = [platform.map { "platform = '\($0)'" }].compactMap { $0 } + filters.map(\.text)
        return conditions.isEmpty ? event : "\(event) (\(conditions.joined(separator: ", ")))"
    }

    static let schema: JSONValue = [
        "anyOf": [
            ["type": "string"],
            [
                "type": "object",
                "properties": [
                    "event": ["type": "string"], "where": AskFilter.parameter("For this step."),
                    "platform": ["type": ["string", "null"], "description": "Sender for this step: app:ios (includes iPadOS), app:android, app:mobile, a project platform, or null for all."]
                ],
                "required": ["event", "where", "platform"],
                "additionalProperties": false
            ]
        ]
    ]
}

extension ToolArguments {
    /// Funnel steps: event names, or objects with an event and its conditions.
    func steps(_ key: String) throws(ToolInvalid) -> [AskStep] {
        guard let value = values[key], value != .null else { return [] }
        guard case .array(let items) = value else { throw ToolInvalid(detail: "\"\(key)\" must be a list of steps.") }
        return try items.map { item throws(ToolInvalid) in
            let read = ToolArguments(item)
            let name = item.text ?? item["event"]?.text
            guard read.values.keys.allSatisfy({ ["event", "where", "platform"].contains($0) }),
                  let event = name?.trimmingCharacters(in: .whitespacesAndNewlines), !event.isEmpty, event.count <= 200 else {
                throw ToolInvalid(detail: "Each of \"\(key)\" must be an event name, or an object with \"event\".")
            }
            guard !read.has("platform") || item["platform"]?.text != nil else {
                throw ToolInvalid(detail: "Each step's platform must be a sender name or null.")
            }
            return AskStep(event: event, filters: try read.filters(), platform: try read.text("platform"))
        }
    }
}

/// A property an event carries, as found in its newest sends (`EventCatalog`).
struct EventProperty: Equatable, Sendable {
    enum Kind: String, Sendable {
        case number, boolean, text
    }

    struct Value: Equatable, Sendable {
        var value: String
        var sends: Int
    }

    var name: String
    var kind: Kind
    /// Sends of those read that carry it.
    var sends: Int
    var distinctValues: Int
    /// Values only one person sent.
    var rare: Int
    /// The most sent values that at least two people sent, most first.
    var top: [Value]

    /// The most values a property may have to split by.
    static let maxGroups = 30

    /// Few enough values, most of them sent by more than one person, to split counts by: never an id or free text.
    var splittable: Bool {
        kind == .boolean || distinctValues <= Self.maxGroups && (distinctValues <= 5 || rare * 2 <= distinctValues)
    }

    /// The kind of a property from its distinct values: how many read as numbers, as true or false, and as lists or
    /// objects. Nil for lists and objects, which no condition reads.
    static func kind(values: Int, numbers: Int, booleans: Int, nested: Int) -> Kind? {
        if values == 0 || nested > 0 { return nil }
        if numbers == values { return .number }
        if booleans == values { return .boolean }
        return .text
    }
}

/// What an event carries: its properties in its newest sends of the last `days` days, PostHog's own (`$…`) left out.
struct EventCatalog: Equatable, Sendable {
    var event: String
    /// Sends read: the newest, at most `sample`.
    var sampled: Int
    var properties: [EventProperty]
    /// Reporting SDKs seen for at least two people in the same bounded sample.
    var reportingSDKs: [EventProperty.Value] = []
    /// The demo only has independent distributions, not the sender of each event.
    var hasSenders = true

    static let days = 30
    static let sample = 10_000
    /// The most property names read: PostHog lists those of the newest 100 sends.
    static let names = 100
    /// The most properties listed.
    static let limit = 40

    subscript(name: String) -> EventProperty? { properties.first { $0.name == name } }

    /// The property `name`, or what to call instead.
    func property(_ name: String) throws(ToolInvalid) -> EventProperty {
        if let property = self[name] { return property }
        if name.hasPrefix("$") {
            throw ToolInvalid(detail: "Use $lib and $app_version in conditions only. Platform, app_version and country are breakdowns of metric_daily and metric_window.")
        }
        guard sampled > 0 else {
            throw ToolInvalid(detail: "\"\(event)\" was not sent in the last \(Self.days) days; check its name with events.")
        }
        let names = properties.map(\.name).joined(separator: ", ")
        throw ToolInvalid(detail: "\"\(event)\" carries no property \"\(name)\". Its properties: \(names.isEmpty ? "none besides PostHog's own" : names).")
    }

    /// The property `name` for splitting by: one with few, shared values.
    func split(_ name: String) throws(ToolInvalid) -> EventProperty {
        let property = try property(name)
        guard property.splittable else {
            throw ToolInvalid(detail: "\"\(name)\" has too many values to split by\(property.kind == .number ? "; property_stats gives its spread" : "").")
        }
        return property
    }

    /// Event properties must match the catalog. Sender filters are validated up front and never need sampling.
    func check(_ filters: [AskFilter]) throws(ToolInvalid) -> [AskFilter] {
        try filters.map { filter throws(ToolInvalid) in
            if filter.sender {
                guard hasSenders else { throw ToolInvalid(detail: "Demo events have no per-send SDK or app version.") }
                return filter
            }
            let property = try property(filter.property)
            if filter.op == .startsWith {
                guard property.kind == .text, property.splittable else {
                    throw ToolInvalid(detail: "starts_with requires a text property with split true.")
                }
                return filter
            }
            var checked = filter
            let equality = filter.op == .equals || filter.op == .notEquals
            switch property.kind {
            case .number:
                switch filter.value {
                case .number: break
                case .text(let text):
                    guard let number = Double(text), number.isFinite else {
                        throw ToolInvalid(detail: "\"\(filter.property)\" is a number; compare it with a number.")
                    }
                    checked.value = .number(number)
                case .bool: throw ToolInvalid(detail: "\"\(filter.property)\" is a number; compare it with a number.")
                }
            case .boolean:
                guard equality else { throw ToolInvalid(detail: "\"\(filter.property)\" is true or false; use = or !=.") }
                switch filter.value {
                case .bool: break
                case .text(let text) where ["true", "false"].contains(text.lowercased()): checked.value = .bool(text.lowercased() == "true")
                default: throw ToolInvalid(detail: "\"\(filter.property)\" is true or false; compare it with true or false.")
                }
            case .text:
                guard equality else { throw ToolInvalid(detail: "\"\(filter.property)\" is text; use = or !=.") }
                switch filter.value {
                case .text: break
                case .number(let number): checked.value = .text(AskJSON.plain(number))
                case .bool(let flag): checked.value = .text(flag ? "true" : "false")
                }
            }
            return checked
        }
    }

    /// The rows of `AskQueries.catalog`: property, sends, distinct values, rare values, top values ([value, sends,
    /// people]), the sends read, and how many of its distinct values are numbers, true or false, lists or objects;
    /// or, for no names, the one row of the sends read.
    static func read(_ rows: [[JSONValue]], event: String) -> EventCatalog {
        var catalog = EventCatalog(event: event, sampled: 0, properties: [])
        for row in rows {
            if row.count == 1 { catalog.sampled = row[0].int ?? 0 }
            guard row.count >= 9 else { continue }
            catalog.sampled = row[5].int ?? catalog.sampled
            let values = row[2].int ?? 0
            guard let name = row[0].string,
                  let kind = EventProperty.kind(values: values, numbers: row[6].int ?? 0, booleans: row[7].int ?? 0, nested: row[8].int ?? 0)
            else { continue }
            let top = (row[4].items ?? []).compactMap { item -> EventProperty.Value? in
                guard case .array(let parts) = item, parts.count >= 3, let value = parts[0].string ?? parts[0].double.map({ AskJSON.plain($0) }),
                      (parts[2].int ?? 0) >= 2 else { return nil }
                return EventProperty.Value(value: value, sends: parts[1].int ?? 0)
            }
            if name == "$lib" {
                catalog.reportingSDKs = Array(top.prefix(EventCatalog.topValues))
                continue
            }
            guard catalog.properties.count < EventCatalog.limit else { continue }
            catalog.properties.append(EventProperty(
                name: name, kind: kind, sends: row[1].int ?? 0, distinctValues: values, rare: row[3].int ?? 0,
                top: Array(top.prefix(EventCatalog.topValues))
            ))
        }
        return catalog
    }

    /// Values listed per property.
    static let topValues = 6
}

/// The events' properties read lately, so a question checks its names against them without asking PostHog again:
/// at most one catalog query per event an hour.
actor EventCatalogs {
    static let shared = EventCatalogs()

    private var held: [String: (catalog: EventCatalog, read: Date)] = [:]
    static let lifetime: TimeInterval = 3600
    static let capacity = 50

    static func key(_ link: PostHogLink, event: String) -> String {
        "\(link.connectionId)/\(link.projectId)/\(event)"
    }

    func catalog(_ key: String, now: Date) -> EventCatalog? {
        guard let entry = held[key], now.timeIntervalSince(entry.read) < Self.lifetime else { return nil }
        return entry.catalog
    }

    func keep(_ catalog: EventCatalog, key: String, now: Date) {
        held[key] = (catalog, now)
        if held.count > Self.capacity, let oldest = held.min(by: { $0.value.read < $1.value.read })?.key { held[oldest] = nil }
    }
}

/// What `property_stats` read: each group's (bucket's, value's) sends, people and the property's spread, and the total.
struct PropertyStats: Sendable, Equatable {
    enum Order: String, CaseIterable, Sendable {
        case sends, rate = "true_percent"

        func precedes(_ a: Row, _ b: Row) -> Bool {
            if self == .rate {
                if a.value == AskQueries.missing || b.value == AskQueries.missing {
                    return a.value != AskQueries.missing
                }
                let first = a.rate ?? -1, second = b.rate ?? -1
                if first != second { return first > second }
            }
            return (a.sends, b.value) > (b.sends, a.value)
        }
    }

    struct Row: Sendable, Equatable {
        var value: String
        var sends: Int
        var people: Int
        var mean: Double = 0
        var median: Double = 0
        var p90: Double = 0
        var min: Double = 0
        var max: Double = 0
        /// Sends whose value is true.
        var yes: Int = 0
        var rate: Double? { sends > 0 ? Double(yes) / Double(sends) : nil }
    }

    var total = Row(value: "", sends: 0, people: 0)
    var rows: [Row] = []
    /// The width of a number's buckets, which start at multiples of it.
    var width: Double?
    var more = false
    var order: Order = .sends

    /// The round width `AskQueries.propertyStats` buckets a number by: about ten buckets of 1, 2 or 5 times a power of
    /// ten; whole numbers up to 20 apart get one bucket each.
    static func width(low: Double, high: Double, whole: Bool) -> Double {
        let range = high - low
        if range <= 0 || whole && range <= 20 { return 1 }
        let step = pow(10, (log10(range / 10)).rounded(.down))
        let ratio = range / 10 / step
        return (ratio <= 1 ? 1 : ratio <= 2 ? 2 : ratio <= 5 ? 5 : 10) * step
    }

    /// The rows of `AskQueries.propertyStats`: group (empty or null for the total), sends, people, mean, median, p90,
    /// min, max, true and bucket width. Buckets come in order; groups and values most sends first.
    static func read(_ rows: [[JSONValue]], buckets: Bool, order: Order = .sends) -> PropertyStats {
        var read = PropertyStats(order: order)
        var groups: [Row] = []
        for row in rows where row.count >= 10 {
            let value = row[0].string ?? ""
            let parsed = Row(
                value: value, sends: row[1].int ?? 0, people: row[2].int ?? 0, mean: row[3].double ?? 0, median: row[4].double ?? 0,
                p90: row[5].double ?? 0, min: row[6].double ?? 0, max: row[7].double ?? 0, yes: row[8].int ?? 0
            )
            if value.isEmpty {
                read.total = parsed
                if buckets { read.width = row[9].double }
            } else {
                groups.append(parsed)
            }
        }
        if buckets {
            read.rows = groups.sorted { (Double($0.value) ?? 0) < (Double($1.value) ?? 0) }
        } else {
            groups.sort(by: order.precedes)
            read.rows = Array(groups.prefix(AskQueries.windowTop))
            read.more = groups.count > AskQueries.windowTop
        }
        return read
    }
}

extension AskJSON {
    /// A number as text, as the model and PostHog read it: "12.5", "90".
    static func plain(_ value: Double) -> String { number(value, digits: 6) }
}

// MARK: Queries

extension AskQueries {
    /// `event_properties`: `names` (PostHog lists them, `PostHogClient.propertyNames`) over `event`'s newest
    /// `EventCatalog.sample` sends of the last 30 days, most carried first, each with its distinct values, values only
    /// one person sent, its most sent values with their people, and what its values read as. One query over at most
    /// that many rows, each property read by name. The extra row is the reporting SDK, kept apart from business fields.
    static func catalog(event: String, names: [String], clock: ProjectClock) -> String {
        let sends = "event = \(PostHogQueries.literal(event)) AND timestamp >= \(PostHogQueries.at(clock.historyStart(days: EventCatalog.days)))"
        let sampled = "SELECT count() FROM (SELECT 1 FROM events WHERE \(sends) ORDER BY timestamp DESC LIMIT \(EventCatalog.sample))"
        let fields = names.map { "tuple(\(PostHogQueries.literal($0)), toString(\(PostHogQueries.property($0))))" }
        let sdk = "tuple('$lib', ifNull(toString(properties.$lib), '(unreported)'))"
        let pairs = ([sdk] + fields).joined(separator: ", ")
        let sample = "SELECT person_id, [\(pairs)] AS pairs FROM events WHERE \(sends) ORDER BY timestamp DESC LIMIT \(EventCatalog.sample)"
        let values = "SELECT tupleElement(kv, 1) AS k, substring(tupleElement(kv, 2), 1, 60) AS v, count() AS n, uniqExact(person_id) AS p "
            + "FROM (\(sample)) ARRAY JOIN pairs AS kv WHERE tupleElement(kv, 2) IS NOT NULL GROUP BY k, v"
        let top = "arraySlice(arraySort(x -> -x.2, arrayFilter(x -> x.3 >= 2, groupArray((v, n, p)))), 1, \(EventCatalog.topValues))"
        let kinds = "countIf(isNotNull(toFloat(v))) AS numbers, countIf(v IN ('true', 'false')) AS booleans, "
            + "countIf(startsWith(v, '[') OR startsWith(v, '{')) AS nested"
        return "SELECT k, sum(n) AS sends, count() AS distinct_values, countIf(p < 2) AS rare, \(top) AS top, (\(sampled)) AS sampled, \(kinds) "
            + "FROM (\(values)) GROUP BY k ORDER BY (k = '$lib') DESC, sends DESC, k LIMIT \(EventCatalog.limit + 1)"
    }

    /// A checked condition on an event's property.
    static func condition(_ filter: AskFilter) -> String {
        let field = filter.sender ? "properties.\(filter.property)" : PostHogQueries.property(filter.property)
        if case .text(let text) = filter.value, filter.op == .startsWith {
            return "startsWith(toString(\(field)), \(PostHogQueries.literal(text)))"
        }
        return switch filter.value {
        case .number(let number): "toFloat(\(field)) \(filter.op.rawValue) \(AskJSON.plain(number))"
        case .bool(let flag): "toString(\(field)) \(filter.op.rawValue) \(flag ? "'true'" : "'false'")"
        case .text(let text): "toString(\(field)) \(filter.op.rawValue) \(PostHogQueries.literal(text))"
        }
    }

    /// `event`, and the sends that meet `filters`.
    static func sends(of event: String, _ filters: [AskFilter]) -> String {
        (["event = \(PostHogQueries.literal(event))"] + filters.map(condition)).joined(separator: " AND ")
    }

    /// `property_stats`: `property` over the sends of `event` in `span` that meet `filters`, in one query. A number:
    /// its mean, median, p90, min and max in total and, split by `by`, per value (the `windowTop` with most sends),
    /// or else per bucket of a round width (whole numbers up to 20 apart one bucket each). True/false: how many are
    /// true. Text: its values with most sends.
    static func propertyStats(event: String, property: EventProperty, filters: [AskFilter], by: String?, span: AskSpan, order: PropertyStats.Order = .sends) -> String {
        let field = PostHogQueries.property(property.name)
        let value = switch property.kind {
        case .number: "toFloat(\(field))"
        case .boolean: "toString(\(field))"
        case .text: present(field)
        }
        let group = by.map { ", \(named(PostHogQueries.property($0))) AS g" } ?? ""
        let rows = "SELECT person_id AS u, \(value) AS v\(group) FROM events "
            + "WHERE \(between("timestamp", span.start, span.end)) AND \(sends(of: event, filters))"
        let kept = property.kind == .boolean ? "v IN ('true', 'false')" : "isNotNull(v)"
        let spread = "avg(v), quantile(0.5)(v), quantile(0.9)(v), min(v), max(v)"
        let rank = order == .rate ? "g = '' DESC, g = \(PostHogQueries.literal(missing)) ASC, countIf(v = 'true') / nullIf(count(), 0) DESC, " : ""
        let groups = "ORDER BY \(rank)sends DESC, g LIMIT \(windowTop + 2)"
        switch (property.kind, by) {
        case (.number, nil):
            let sized = "SELECT u, v, min(v) OVER () AS lo, max(v) OVER () AS hi, max(v - floor(v)) OVER () = 0 AS whole FROM (\(rows)) WHERE \(kept)"
            let step = "pow(10, floor(log10((hi - lo) / 10)))"
            let ratio = "(hi - lo) / 10 / \(step)"
            let width = "if(hi = lo OR (whole AND hi - lo <= 20), 1, multiIf(\(ratio) <= 1, 1, \(ratio) <= 2, 2, \(ratio) <= 5, 5, 10) * \(step))"
            // Buckets are named as text, so the rolled-up total (empty or null) is never taken for bucket 0.
            return "SELECT g, count() AS sends, uniqExact(u), \(spread), 0, any(w) FROM "
                + "(SELECT u, v, \(width) AS w, toString(floor(v / w) * w) AS g FROM (\(sized))) GROUP BY ROLLUP(g) ORDER BY sends DESC LIMIT 40"
        case (.number, _?):
            return "SELECT g, count() AS sends, uniqExact(u), \(spread), 0, 0 FROM (\(rows)) WHERE \(kept) GROUP BY ROLLUP(g) \(groups)"
        case (.boolean, nil):
            return "SELECT '' AS g, count() AS sends, uniqExact(u), 0, 0, 0, 0, 0, countIf(v = 'true'), 0 FROM (\(rows)) WHERE \(kept)"
        case (.boolean, _?):
            return "SELECT g, count() AS sends, uniqExact(u), 0, 0, 0, 0, 0, countIf(v = 'true'), 0 FROM (\(rows)) WHERE \(kept) GROUP BY ROLLUP(g) \(groups)"
        case (.text, _):
            return "SELECT v AS g, count() AS sends, uniqExact(u), 0, 0, 0, 0, 0, 0, 0 FROM (\(rows)) WHERE \(kept) GROUP BY ROLLUP(g) \(groups)"
        }
    }
}

// MARK: Output

extension AskOutput {
    static func catalog(_ catalog: EventCatalog, project: Project, query: String?) -> AskOutcome {
        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "event", value: .string(catalog.event)),
            AskJSON.Field(key: "definition", value: .string("the properties of the newest \(catalog.sampled) sends of '\(catalog.event)' in the last \(EventCatalog.days) days (at most \(EventCatalog.sample)), reportingSDKs are [sender library, sampled sends]; rows are the event’s own fields; top values only those at least two people sent; split: whether breakdown \"property\" and property_stats' \"by\" take it")),
            AskJSON.Field(key: "sampled", value: .int(catalog.sampled)),
            AskJSON.Field(key: "columns", value: ["property", "type", "sendsPercent", "distinctValues", "split", "topValues"]),
            AskJSON.Field(key: "rows", value: .array(catalog.properties.map { property in
                let share: AskJSON = catalog.sampled > 0 ? .percent(Double(property.sends) / Double(catalog.sampled)) : .null
                let top: [AskJSON] = property.top.map { value in
                    let shown: AskJSON = property.kind == .number ? Double(value.value).map { .number($0, digits: 6) } ?? .string(value.value)
                        : property.kind == .boolean ? .bool(value.value == "true") : .string(value.value)
                    return [shown, .int(value.sends)]
                }
                return [.string(property.name), .string(property.kind.rawValue), share, .int(property.distinctValues), .bool(property.splittable), .array(top)]
            }))
        ]
        if !catalog.reportingSDKs.isEmpty {
            fields.append(AskJSON.Field(key: "reportingSDKs", value: .array(catalog.reportingSDKs.map {
                [.string($0.value), .int($0.sends)]
            })))
        }
        // Reuse payment discovery's vocabulary only to scope the caveat. No event name proves payment.
        let configured: Bool
        if case .posthogEvent(let event, _) = project.metrics.revenue { configured = event == catalog.event } else { configured = false }
        let priced = catalog.properties.contains { $0.name == "currency" } &&
            catalog.properties.contains { RevenueEvent.amountProperties.contains($0.name) && $0.kind == .number }
        if configured || priced || catalog.event.range(of: PaymentEvent.payment, options: [.regularExpression, .caseInsensitive]) != nil {
            fields.append(.init(key: "paymentScope", value: .string("This sample shows reported fields only. \(AskSales.eventBasis) The sender SDK does not establish the payment processor.")))
        }
        if catalog.properties.count >= EventCatalog.limit { fields.append(AskJSON.Field(key: "more", value: .bool(true))) }
        let detail = String(localized: "\(catalog.properties.count) 个属性", bundle: .module)
        return AskOutcome(json: .object(fields), detail: detail, source: .posthog, query: query)
    }

    /// "only sends where deck = 'Kanji N4' and passed = true".
    static func filterText(_ filters: [AskFilter]) -> String? {
        filters.isEmpty ? nil : "only sends where " + filters.map(\.text).joined(separator: " and ")
    }

    static func propertyStats(
        _ read: PropertyStats, event: String, property: EventProperty, filters: [AskFilter], by: String?, project: Project, span: AskSpan, query: String?
    ) -> AskOutcome {
        let kind = property.kind
        var definition = "sends of '\(event)' in the range that carry '\(property.name)' (\(kind.rawValue)), each send counted once; people are distinct person_id"
        if let filters = filterText(filters) { definition += "; \(filters)" }
        if let by { definition += "; split by '\(by)', \(AskQueries.missing) for sends without it" }
        if read.order == .rate { definition += "; ranked by true / sends with a boolean value. Check sample sizes before comparing" }
        definition += "; days in \(zone(project).identifier)"
        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "event", value: .string(event)),
            AskJSON.Field(key: "property", value: .string(property.name)),
            AskJSON.Field(key: "type", value: .string(kind.rawValue)),
            AskJSON.Field(key: "definition", value: .string(definition))
        ]
        fields += spanFields(span)
        func spread(_ row: PropertyStats.Row) -> [AskJSON] {
            [.number(row.mean, digits: 2), .number(row.median, digits: 2), .number(row.p90, digits: 2)]
        }
        func truth(_ row: PropertyStats.Row) -> [AskJSON] {
            [.int(row.yes), row.rate.map(AskJSON.percent) ?? .null]
        }
        let total = read.total
        switch kind {
        case .number:
            fields.append(AskJSON.Field(key: "total", value: .obj([
                "sends": .int(total.sends), "people": .int(total.people), "mean": .number(total.mean, digits: 2),
                "median": .number(total.median, digits: 2), "p90": .number(total.p90, digits: 2),
                "min": .number(total.min, digits: 2), "max": .number(total.max, digits: 2)
            ])))
        case .boolean:
            fields.append(AskJSON.Field(key: "total", value: .obj([
                "sends": .int(total.sends), "people": .int(total.people), "true": .int(total.yes),
                "truePercent": total.sends > 0 ? .percent(Double(total.yes) / Double(total.sends)) : .null
            ])))
        case .text:
            fields.append(AskJSON.Field(key: "total", value: .obj(["sends": .int(total.sends), "people": .int(total.people)])))
        }
        func share(_ row: PropertyStats.Row) -> AskJSON { total.sends > 0 ? .percent(Double(row.sends) / Double(total.sends)) : .null }
        let points: [AskVisual.Point]
        let detail: String?
        if let by {
            fields.append(AskJSON.Field(key: "by", value: .string(by)))
            let columns = kind == .number ? ["sends", "people", "mean", "median", "p90"] : ["sends", "people", "true", "truePercent"]
            fields.append(AskJSON.Field(key: "columns", value: .array(([by] + columns).map { .string($0) })))
            fields.append(AskJSON.Field(key: "rows", value: .array(read.rows.map { row in
                .array([.string(row.value), .int(row.sends), .int(row.people)] + (kind == .number ? spread(row) : truth(row)))
            })))
            points = read.rows.compactMap { row in
                guard row.value != AskQueries.missing else { return nil }
                if kind == .number { return AskVisual.Point(label: row.value, value: row.mean) }
                return row.rate.map { AskVisual.Point(label: row.value, value: $0 * 100) }
            }
            detail = kind == .number
                ? String(localized: "平均 \(Format.decimal(total.mean))", bundle: .module)
                : total.sends > 0 ? String(localized: "\(Format.percent(Double(total.yes) / Double(total.sends))) 为真", bundle: .module) : nil
        } else if kind == .number, let width = read.width {
            fields.append(AskJSON.Field(key: "distribution", value: .obj([
                "bucketWidth": .number(width, digits: 6),
                "columns": ["from", "sends", "percent"],
                "rows": .array(read.rows.map { [Double($0.value).map { .number($0, digits: 6) } ?? .string($0.value), .int($0.sends), share($0)] })
            ])))
            points = Self.buckets(read.rows, width: width)
            detail = String(localized: "平均 \(Format.decimal(total.mean))，中位数 \(Format.decimal(total.median))", bundle: .module)
        } else if kind == .text {
            fields.append(AskJSON.Field(key: "columns", value: [.string(property.name), "sends", "people", "percent"]))
            fields.append(AskJSON.Field(key: "rows", value: .array(read.rows.map { [.string($0.value), .int($0.sends), .int($0.people), share($0)] })))
            points = read.rows.map { AskVisual.Point(label: $0.value, value: Double($0.sends)) }
            detail = read.rows.prefix(3).map { "\($0.value) \(Format.number($0.sends))" }.joined(separator: " · ")
        } else {
            points = []
            detail = total.sends > 0 ? String(localized: "\(Format.percent(Double(total.yes) / Double(total.sends))) 为真", bundle: .module) : nil
        }
        if read.more { fields.append(AskJSON.Field(key: "more", value: .bool(true))) }
        // Buckets keep their order, so they are drawn as they are rather than largest first.
        let visual = by == nil && kind == .number
            ? (points.count >= 2 ? AskVisual(kind: .bars, points: points) : nil)
            : AskVisual.bars(points, money: false, unit: kind == .boolean ? .percent : kind == .number ? .amount : nil)
        return AskOutcome(json: .object(fields), detail: detail?.isEmpty == true ? nil : detail, source: .posthog, query: query, visual: visual)
    }

    /// A number's buckets as bars, in order: neighbours drawn together when there are more than a chart shows.
    static func buckets(_ rows: [PropertyStats.Row], width: Double) -> [AskVisual.Point] {
        let starts = rows.map { Double($0.value) ?? 0 }
        guard let first = starts.first, let last = starts.last else { return [] }
        let span = Int(((last - first) / width).rounded()) + 1
        let per = Int((Double(span) / Double(AskVisual.maxBars)).rounded(.up))
        var bars: [(start: Double, sends: Int)] = []
        for (start, row) in zip(starts, rows) {
            let index = Int(((start - first) / width).rounded()) / per
            let barStart = first + Double(index * per) * width
            if bars.last?.start == barStart { bars[bars.count - 1].sends += row.sends } else { bars.append((barStart, row.sends)) }
        }
        return bars.map { bar in
            AskVisual.Point(label: bucket(bar.start, until: min(bar.start + width * Double(per), last + width), width: width), value: Double(bar.sends))
        }
    }

    /// A bucket's label, from `start` up to `end`: "10–14" for whole numbers, "0.5–1" otherwise, the number alone
    /// when it is one wide.
    static func bucket(_ start: Double, until end: Double, width: Double) -> String {
        let whole = start == start.rounded() && width == width.rounded()
        if whole, end - start == 1 { return AskJSON.plain(start) }
        return "\(AskJSON.plain(start))–\(AskJSON.plain(whole ? end - 1 : end))"
    }
}
