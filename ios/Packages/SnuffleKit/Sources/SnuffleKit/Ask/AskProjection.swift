import Foundation

/// Compile at most two selections once, at answer completion. No expressions, network actions,
/// user-provided values or arbitrary view trees. A rejected plan leaves the existing figure intact.
enum AskProjection {
    typealias Panel = AskExploration.Panel
    typealias Row = AskExploration.Row

    /// A model may request a result per platform instead of a single grouped read. Only pair
    /// immediately adjacent figures, from the same project, same turn, same source and equal filters.
    static func pair(_ visible: [String], in thread: AskThread) -> AskExploration? {
        guard visible.count == 2 else { return nil }
        let steps = visible.compactMap { id in thread.steps.first { $0.callId == id } }
        guard steps.count == 2, let project = steps[0].projectId,
              steps.allSatisfy({ $0.name == "metric_daily" && $0.source == .posthog && $0.projectId == project }) else { return nil }
        let inputs = steps.map { step in
            step.arguments.fields?.filter { !["project", "from", "to", "whole_days", "platform"].contains($0.key) }
        }
        guard inputs[0] != nil && inputs[0] == inputs[1] else { return nil }
        let bodies = steps.compactMap { JSONValue.parse($0.output) }
        guard bodies.count == 2, bodies[0]["metric"]?.text != nil, bodies[0]["timeZone"]?.text != nil,
              ["metric", "event", "count", "columns", "timeZone", "currency", "from", "to", "partialDay"].allSatisfy({
                  bodies[0][$0] == bodies[1][$0]
              }), bodies.allSatisfy({ body in
                  body["columns"]?.items?.count == 2 && body["error"] == nil && body["truncated"] != true && body["moreRows"] == nil &&
                      body["project"]?.text == String(project.uuidString.lowercased().suffix(8))
              }) else { return nil }
        let aliases = bodies.compactMap { $0["platform"]?.text }.map { key -> String in
            switch key {
            case "ios", "app:ios": "iOS"
            case "android", "app:android": "Android"
            default: key
            }
        }
        guard aliases.count == 2, let headings = names(aliases) else { return nil }
        let panels = bodies.compactMap { table($0, tool: "metric_daily", view: .days, columns: [1], labels: [], note: nil) }
        guard panels.count == 2, panels[0].rows.map(\.label) == panels[1].rows.map(\.label) else { return nil }
        let rows = zip(panels[0].rows, panels[1].rows).map { Row(label: $0.label, values: $0.values + $1.values) }
        let panel = Panel(style: .days, labels: headings, rows: rows, money: panels[0].money,
                          currency: panels[0].currency, partialLast: panels[0].partialLast)
        return AskExploration(callId: visible[0], panel: panel, companionCallId: visible[1])
    }

    static func resolve(_ plans: [JSONValue], charts: [String: String], visible: [String],
                        in thread: AskThread) -> AskExploration? {
        guard !visible.isEmpty, plans.count <= 2 else { return nil }
        let requested = plans.first?["ref"]?.text.flatMap { charts[$0] }
        let main: String
        if let requested, visible.contains(requested) {
            main = requested
        } else {
            guard visible.count == 1 else { return nil }
            main = visible[0]
        }
        let reads = thread.reads
        let outputs = thread.outputs
        guard let project = reads[main]?.projectId else { return nil }
        func data(_ id: String) -> (String, JSONValue)? {
            guard let read = reads[id], read.projectId == project, read.source != nil, read.chart,
                  let output = outputs[id] ?? thread.earlier?[id], let body = JSONValue.parse(output),
                  body["error"] == nil, body["truncated"] != true, body["moreRows"] == nil,
                  body["project"]?.text.map({ $0 == project.uuidString.lowercased().suffix(8) }) != false else { return nil }
            if read.name == "chart" {
                guard read.source == .posthog,
                      let table = pairedTrend(body, project: project, context: thread.context) else { return nil }
                return (read.name, table)
            }
            return (read.name, body)
        }
        guard let (tool, result) = data(main) else { return nil }
        let first: JSONValue
        // A grouped read already names the two selected cohorts. In particular, a
        // model's [1, 2] would pair the independent total with just the first cohort.
        if tool == "metric_daily", let pair = selectedPair(result, question: thread.question) {
            first = ["view": "days", "columns": .array(pair.map { .number(Double($0)) }), "labels": []]
        } else if requested == main, let plan = plans.first {
            first = plan
        } else if !plans.isEmpty {
            return nil
        } else if tool == "revenue_breakdown", result["chartGroup"] != nil, result["partialDay"] == nil {
            first = ["view": "change", "columns": [], "labels": []]
        } else if tool == "property_stats", result["type"] == "text" {
            first = ["view": "split", "columns": [1], "labels": []]
        } else if tool == "funnel" {
            first = ["view": "stages", "columns": [], "labels": []]
        } else if tool == "chart" {
            first = ["view": "days", "columns": [1, 2], "labels": []]
        } else if tool == "metric_daily", pairedGroups(result) {
            first = ["view": "days", "columns": [2, 3], "labels": []]
        } else {
            return nil
        }
        guard var primary = panel(first, tool: tool, body: result) else { return nil }
        if requested == main, primary.title == nil {
            primary.title = title(plans.first?["title"])
        }

        func more() -> AskExploration.Detail? {
            guard plans.count == 2, requested == main, let second = plans.last, let name = second["ref"]?.text,
                  let id = charts[name], let question = copy(second["question"], limit: 80),
                  let answer = copy(second["text"], limit: 260) else { return nil }
            guard id == main || !visible.contains(id),
                  let (toolName, body) = id == main ? (tool, result) : data(id) else { return nil }
            if second["view"]?.text == "note" {
                guard let text = note(answer, plan: second, tool: toolName, body: body, sameRead: id == main) else { return nil }
                return .init(question: question, answer: text, callId: id)
            }
            guard !answer.contains("{"), !answer.contains("}"),
                  let extra = panel(second, tool: toolName, body: body, caption: false), extra != primary else { return nil }
            return .init(question: question, answer: answer, panel: extra, callId: id)
        }
        return AskExploration(callId: main, panel: primary, detail: more())
    }

    /// The tool's explicit groups take priority. For a broad platform breakdown,
    /// align two platform names in the question with the real headers. Do not infer
    /// filters from substrings, translate names or invent an "other" series.
    private static func selectedPair(_ body: JSONValue, question: String) -> [Int]? {
        if body["groups"]?.items?.count == 2, pairedGroups(body) { return [2, 3] }
        guard body["breakdown"] == "platform", let cells = body["columns"]?.items,
              (4...11).contains(cells.count), cells[0] == "day", cells[1] == "total" else { return nil }
        func word(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_") }
        func mention(_ text: String?) -> String.Index? {
            guard let text, (3...56).contains(text.count),
                  let match = question.range(of: text, options: .caseInsensitive),
                  question[..<match.lowerBound].last.map(word) != true,
                  question[match.upperBound...].first.map(word) != true else { return nil }
            return match.lowerBound
        }
        var matches: [(Int, String.Index)] = []
        for index in cells.indices.dropFirst(2) {
            guard let key = cells[index].text, key != AskQueries.other, key != AskQueries.missing,
                  let position = mention(body["labels"]?[key]?.text) ?? mention(key) else { continue }
            matches.append((index, position))
        }
        guard matches.count == 2, matches[0].1 != matches[1].1 else { return nil }
        return matches.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// A PostHog TrendsQuery can already hold both series. Preserve the original chart
    /// for formulas, different measures, previous periods or ambiguous axes.
    private static func pairedTrend(_ body: JSONValue, project: UUID, context: String) -> JSONValue? {
        guard body["kind"] == "trends", let raw = body["query"]?.text,
              let query = JSONValue.parse(raw), query["kind"] == "TrendsQuery",
              query["interval"] == "day", query["breakdownFilter"] == nil,
              query["trendsFilter"]?["formula"] == nil, query["trendsFilter"]?["formulas"] == nil,
              let nodes = query["series"]?.items, nodes.count == 2,
              let event = nodes[0]["event"]?.text, !event.isEmpty,
              nodes.allSatisfy({ $0["kind"] == "EventsNode" && $0["event"]?.text == event }),
              nodes[0]["math"] == nodes[1]["math"], ["dau", "total"].contains(nodes[0]["math"]?.text ?? "total"),
              let result = body["result"], result["moreSeries"] == nil,
              let series = result["series"]?.items, series.count == 2,
              let dates = result["labels"]?.items, (3...14).contains(dates.count),
              series.allSatisfy({ $0["previousPeriod"] != true && $0["status"] == nil && $0["values"]?.items?.count == dates.count }),
              let left = series[0]["values"]?.items, let right = series[1]["values"]?.items,
              let a = series[0]["label"]?.text, let b = series[1]["label"]?.text, names([a, b]) != nil,
              let stamp = result["computedAt"]?.text, let at = try? Date(stamp, strategy: .iso8601),
              let projects = JSONValue.parse(context)?["projects"]?.items else { return nil }
        let matching = projects.filter { $0["id"]?.text == String(project.uuidString.suffix(8)).lowercased() }
        guard matching.count == 1, let clock = matching.first?["timeZone"]?.text, let zone = TimeZone(identifier: clock),
              let final = dates.last?.text.flatMap(AskDay.init), final <= AskDay(at, in: zone) else { return nil }
        let rows = dates.indices.map { JSONValue.array([dates[$0], left[$0], right[$0]]) }
        var table: JSONValue = ["columns": ["day", .string(a), .string(b)], "rows": .array(rows)]
        if final == AskDay(at, in: zone) { table.set("partialDay", .string(final.description)) }
        return table
    }

    /// Select the two requested groups even if the source also includes unclassified values.
    /// Never choose the first two categories of a longer, ranked breakdown.
    private static func pairedGroups(_ body: JSONValue) -> Bool {
        guard let cells = body["columns"]?.items, cells.count >= 4, cells[1] == "total" else { return false }
        let keys = cells[2...3].compactMap(\.text)
        guard keys.count == 2, !keys.contains(AskQueries.other), !keys.contains(AskQueries.missing) else { return false }
        if let groups = body["groups"]?.items {
            return groups.count == 2 && groups.compactMap { $0["label"]?.text } == keys
        }
        return cells.count == 4
    }

    private static let fields: Set<String> = ["ref", "view", "columns", "labels", "rowNames", "title", "question", "text"]

    /// A disclosure can quote one aggregate cell. The model supplies only its coordinates.
    /// Plain notes stay with the first read. Do not expand identifiers or partial, truncated lists.
    private static func note(_ text: String, plan: JSONValue, tool: String, body: JSONValue, sameRead: Bool) -> String? {
        guard let planFields = plan.fields, Set(planFields.keys).isSubset(of: fields),
              plan["labels"]?.items?.isEmpty == true, let cells = plan["columns"]?.items else { return nil }
        if cells.isEmpty { return sameRead && !text.contains("{") && !text.contains("}") ? text : nil }
        let parts = text.components(separatedBy: "{value}")
        guard parts.count == 2, parts.allSatisfy({ !$0.contains("{") && !$0.contains("}") }),
              cells.count == 2, ["sql", "metric_daily", "metric_window"].contains(tool),
              let row = number(cells[0]).flatMap({ Int(exactly: $0) }),
              let column = number(cells[1]).flatMap({ Int(exactly: $0) }),
              let keys = body["columns"]?.items, keys.indices.contains(column), column < 24,
              let rows = body["rows"]?.items, rows.indices.contains(row), row < 200,
              let values = rows[row].items, values.count == keys.count, let value = number(values[column]),
              body["more"] != true, body["partialDay"] == nil,
              let name = keys[column].text, !["id", "uuid", "distinctid", "personid", "userid"].contains(name.lowercased()),
              !name.lowercased().hasSuffix("_id") else { return nil }
        return parts.joined(separator: Format.decimal(value))
    }

    /// Names and short prose are inert. Numeric claims belong in the source-bound cells or the answer.
    private static func clean(_ text: String, limit: Int = 56) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= limit * 6, name.count <= limit,
              !name.contains(where: { $0.isNewline }),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !["://", "www.", "@", "<", ">", "[[", "]", "`"].contains(where: name.contains) else { return nil }
        return name
    }

    private static func copy(_ value: JSONValue?, limit: Int) -> String? {
        guard let text = value?.text, !text.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains) else { return nil }
        return clean(text, limit: limit)
    }

    private static func title(_ value: JSONValue?) -> String? {
        guard let name = copy(value, limit: 44), !name.contains("_") else { return nil }
        return name
    }

    /// A caption may translate a key but cannot swap existing labels between rows.
    private static func aligned(_ labels: [String], with keys: [String]) -> Bool {
        guard labels.count == keys.count else { return false }
        return labels.enumerated().allSatisfy { index, label in
            keys.firstIndex(where: { $0.caseInsensitiveCompare(label) == .orderedSame }).map { $0 == index } ?? true
        }
    }

    private static func number(_ cell: JSONValue) -> Double? {
        guard case .number(let value) = cell, value.isFinite, (0...1e13).contains(value) else { return nil }
        return value == 0 ? 0 : value
    }

    static func names(_ list: [String]) -> [String]? {
        let valid = list.compactMap { clean($0) }
        return valid.count == list.count && Set(valid.map { $0.lowercased() }).count == valid.count ? valid : nil
    }

    /// Empty columns use the tool's canonical order. After validation every row has the same
    /// shape. Data-dependent work is limited to 14 dates, 8 categories or 6 stages per panel.
    static func panel(_ plan: JSONValue, tool: String, body: JSONValue, caption: Bool = true) -> Panel? {
        guard let view = plan["view"]?.text.flatMap(Panel.Style.init(rawValue:)),
              let fields = plan.fields,
              Set(fields.keys).isSubset(of: Self.fields),
              let raw = plan["columns"]?.items, raw.count <= 2,
              let requested = plan["labels"]?.items, requested.count <= 8 else { return nil }
        let columns = raw.compactMap { number($0).flatMap { Int(exactly: $0) } }
        let labels = requested.compactMap(\.text)
        guard columns.count == raw.count, Set(columns).count == columns.count,
              labels.count == requested.count, names(labels) != nil else { return nil }
        let note = caption ? copy(plan["text"], limit: 100) : nil
        let rawNames = plan["rowNames"]?.items ?? []
        guard rawNames.count <= 8 else { return nil }
        let rowNames = rawNames.compactMap { title($0) }
        let canTranslate = !rowNames.isEmpty && rowNames.count == rawNames.count && names(rowNames) != nil
        let usesActions = view == .stages && canTranslate
        var panel = makePanel(view, columns: columns, labels: usesActions ? rowNames : labels,
                              note: note, tool: tool, body: body)
        if canTranslate, let original = panel, view == .change || view == .split,
           body["breakdown"] == "property" || tool == "sql" || tool == "events" || tool == "property_stats",
           tool != "revenue_breakdown", rowNames.count == original.rows.count {
            guard aligned(rowNames, with: original.rows.map(\.label)) else { return nil }
            let rows = zip(original.rows, rowNames).map { Row(label: $1, values: $0.values) }
            panel = Panel(style: view, labels: original.labels, rows: rows, money: original.money,
                          currency: original.currency, partialLast: original.partialLast, caption: note)
        }
        panel?.title = title(plan["title"])
        return panel
    }

    private static func makePanel(_ view: Panel.Style, columns: [Int], labels: [String], note: String?,
                                  tool: String, body: JSONValue) -> Panel? {
        switch (tool, view) {
        case ("funnel", .stages):
            guard columns.isEmpty, let steps = body["steps"]?.items, (2...6).contains(steps.count),
                  let cells = body["total"]?["people"]?.items, cells.count == steps.count else { return nil }
            let values = cells.compactMap(number)
            let keys = steps.compactMap(\.text)
            // A step's conditions belong in its source sheet. Keep them when two
            // stages use the same event and the filter is what distinguishes them.
            let events = keys.map { $0.components(separatedBy: " (").first ?? $0 }
            let compact = events.map { $0.replacingOccurrences(of: "_", with: " ") }
            let defaults = names(compact) != nil ? compact : keys
            let titles = labels.isEmpty || labels == keys ? defaults : labels
            guard keys.count == steps.count, aligned(titles, with: keys), aligned(titles, with: events),
                  names(titles) != nil, values.count == titles.count,
                  values.first.map({ $0 > 0 }) == true, values.allSatisfy({ $0.rounded() == $0 }),
                  zip(values, values.dropFirst()).allSatisfy({ $0 >= $1 }) else { return nil }
            let rows = zip(titles, values).map { Row(label: $0, values: [$1]) }
            return Panel(style: view, labels: [], rows: rows, partialLast: body["observationComplete"] == false, caption: note)
        case ("revenue_breakdown", .change), ("revenue_breakdown", .split):
            return revenue(body, view: view, columns: columns, labels: labels, note: note)
        case ("chart", .days), ("metric_daily", .days), ("metric_window", .change), ("metric_window", .split),
             ("property_stats", .split),
             ("sql", .days), ("sql", .change), ("sql", .split), ("events", .split), ("traffic_sources", .split):
            return table(body, tool: tool, view: view, columns: columns, labels: labels, note: note)
        default:
            return nil
        }
    }

    private static func table(_ body: JSONValue, tool: String, view: Panel.Style, columns: [Int],
                              labels: [String], note: String?) -> Panel? {
        guard let header = body["columns"]?.items, (2...24).contains(header.count),
              let rows = body["rows"]?.items, (view == .days ? 3...14 : 2...8).contains(rows.count) else { return nil }
        let keys = header.compactMap(\.text)
        guard keys.count == header.count, Set(keys).count == keys.count else { return nil }
        let picks: [Int]
        if tool == "metric_window" {
            // A ranked share or frequency has its own units and denominator. Retain its native chart.
            guard body["more"] != true, !["share", "events", "events_per_person"].contains(body["orderBy"]?.text ?? ""),
                  body["current"]?["until"] == nil, body["previous"]?["until"] == nil,
                  body["current"]?["partialDay"] == nil else { return nil }
        }
        if tool == "property_stats" {
            // A text distribution partitions sends. People can occur in several rows.
            // Boolean rates, numeric buckets and partial lists keep their native chart.
            guard body["type"] == "text", let property = body["property"]?.text,
                  keys == [property, "sends", "people", "percent"], columns.isEmpty || columns == [1],
                  body["more"] != true, body["truncated"] != true, body["moreRows"] == nil,
                  let total = body["total"]?["sends"].flatMap(number), total > 0 else { return nil }
            var sum = 0.0
            for row in rows {
                guard let cells = row.items, cells.count == keys.count,
                      let count = number(cells[1]), count.rounded() == count else { return nil }
                sum += count
            }
            guard sum == total else { return nil }
        }
        switch view {
        case .days:
            if columns.isEmpty && pairedGroups(body) { picks = [2, 3] }
            else if columns.isEmpty && keys.count == 3 && (tool == "sql" || tool == "chart") { picks = [1, 2] }
            else { picks = columns.isEmpty ? [1] : columns }
            // The total is independently deduplicated. Never present it as one side of a breakdown.
            if keys.count > 2, keys[1] == "total", picks.count > 1, picks.contains(1) { return nil }
        case .change:
            guard let before = keys.firstIndex(of: "previous"), let now = keys.firstIndex(of: "current"),
                  columns.isEmpty || columns == [before, now] else { return nil }
            picks = [before, now]
        case .split:
            guard columns.count <= 1 else { return nil }
            picks = columns.isEmpty ? [1] : columns
            if tool == "metric_window" && picks != [1] { return nil }
        case .stages: return nil
        }
        guard picks.allSatisfy({ $0 > 0 && keys.indices.contains($0) }) else { return nil }
        let originals = picks.map { key in body["labels"]?[keys[key]]?.text ?? keys[key] }
        let periods = view == .change ? periodLabels(body) : nil
        let renameRows = view == .split && labels.count == rows.count &&
            (tool == "sql" || tool == "events" || tool == "property_stats" || body["breakdown"] == "property")
        let provided = labels.isEmpty || renameRows ? originals : labels
        guard let headings = names(periods ?? provided), aligned(headings, with: originals) else { return nil }
        var items: [Row] = []
        var last: AskDay?
        var unique = Set<String>()
        for row in rows {
            guard let cells = row.items, cells.count == keys.count, let key = cells.first?.text,
                  let label = clean(body["labels"]?[key]?.text ?? key), unique.insert(label).inserted else { return nil }
            if view == .days {
                guard let date = AskDay(label), last.map({ $0.days(through: date) == 2 }) != false else { return nil }
                last = date
            }
            let values = picks.compactMap { number(cells[$0]) }
            guard values.count == picks.count else { return nil }
            items.append(Row(label: label, values: values))
        }
        if renameRows {
            let keys = items.map(\.label)
            guard aligned(labels, with: keys) else { return nil }
            items = zip(items, labels).map { Row(label: $1, values: $0.values) }
        }
        let partial = body["partialDay"]?.text ?? body["current"]?["partialDay"]?.text
        guard view != .days || partial == nil || items.last?.label == partial else { return nil }
        let currency = body["metric"]?.text == "revenue" ? body["currency"]?.text : nil
        return Panel(style: view, labels: headings, rows: items, money: currency != nil, currency: currency,
                     partialLast: partial != nil, caption: note)
    }

    private static func periodLabels(_ body: JSONValue) -> [String]? {
        guard let prior = AskCard.Period(body["previous"] ?? body["before"]),
              let current = AskCard.Period(body["current"] ?? body["range"]),
              prior.to < current.from else { return nil }
        return [prior.label, current.label]
    }

    private static func revenue(_ body: JSONValue, view: Panel.Style, columns: [Int],
                                labels: [String], note: String?) -> Panel? {
        // Select an actual dimension, never an invented combination or a sum of overlapping splits.
        let splits = ["byProduct", "byPlan", "byCountry", "byKind", "byStore"]
        let total = view == .change ? 2 : 1
        let headings = view == .change ? periodLabels(body) ?? labels : labels
        guard columns.count <= 1, headings.count == total, names(headings) != nil,
              view != .change || body["partialDay"] == nil, let currency = body["currency"]?.text else { return nil }
        let key: String
        if let index = columns.first {
            guard splits.indices.contains(index) else { return nil }
            key = splits[index]
        } else {
            let available = splits.filter { body[$0]?.items?.isEmpty == false }
            guard let selected = body["chartGroup"]?.text ?? (available.count == 1 ? available.first : nil),
                  available.contains(selected) else { return nil }
            key = selected
        }
        guard let parts = body[key]?.items, (2...8).contains(parts.count) else { return nil }
        var rows: [Row] = []
        var unique = Set<String>()
        for part in parts {
            guard let name = part["part"]?.text.flatMap({ clean($0) }), unique.insert(name).inserted,
                  let value = part["revenue"].flatMap(number) else { return nil }
            if view == .change {
                guard let before = part["revenueBefore"].flatMap(number) else { return nil }
                rows.append(Row(label: name, values: [before, value]))
            } else {
                rows.append(Row(label: name, values: [value]))
            }
        }
        return Panel(style: view, labels: headings, rows: rows, money: true, currency: currency,
                     partialLast: body["partialDay"] != nil, caption: note)
    }
}
