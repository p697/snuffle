import Foundation

/// How each chart of a question shows: the model's selection for one of them, two reads of the same measure as one
/// chart, or what the read itself calls for. Worked out once, before the answer's first word shows, from what the
/// phone read, so a chart keeps the form it appears in. No expressions, network actions, user-provided values or
/// arbitrary view trees. A rejected selection leaves the original chart.
enum AskProjection {
    typealias Panel = AskExploration.Panel
    typealias Row = AskExploration.Row

    static let platformArguments = ["platform", "start_platform", "return_platform"]

    /// The selections an answer carries, if they are usable at all.
    static func plans(_ raw: JSONValue?) -> [JSONValue] {
        guard let items = raw?.items, (1...2).contains(items.count) else { return [] }
        return items
    }

    /// By call id, how each chart an answer could place shows; both reads of a pair name the same one. A chart
    /// that is not here is drawn as its tool draws it.
    static func figures(_ plans: [JSONValue], in thread: AskThread) -> [String: AskExploration] {
        let charts = thread.charts
        let planned = plans.first?["ref"]?.text.flatMap { charts[$0] }
        var figures: [String: AskExploration] = [:]
        for pair in pairs(in: thread) {
            var shown = pair
            if let planned, planned == pair.callId || planned == pair.companionCallId, let plan = plans.first {
                shown = named(pair, by: plan, in: thread, read: planned)
            }
            figures[pair.callId] = shown
            if let other = pair.companionCallId { figures[other] = shown }
        }
        for id in Set(charts.values) where figures[id] == nil {
            figures[id] = resolve(id, plans: id == planned ? plans : [], charts: charts, in: thread)
        }
        return figures
    }

    // MARK: Pairs

    /// The same measure read once for each of two platforms, or for two values of one condition. Three sides, other
    /// filters, dates or projects, and reads of an earlier question stay charts of their own.
    static func pairs(in thread: AskThread) -> [AskExploration] {
        let steps = thread.steps.filter { ["metric_daily", "retention", "events"].contains($0.name) && $0.source == .posthog }
        let platforms = twos(steps) { inputs($0) }
        let paired = Set(platforms.flatMap { $0.map(\.callId) })
        // "Signed up on iOS" beside "signed up on Android" differs in a condition's value as well.
        let conditions = twos(steps.filter { !paired.contains($0.callId) }) { inputs($0, anyValue: true) }
        return (platforms + conditions).compactMap(pair)
    }

    private static func twos(_ steps: [AskThread.Step], by inputs: (AskThread.Step) -> JSONValue?) -> [[AskThread.Step]] {
        var groups: [JSONValue: [AskThread.Step]] = [:]
        for step in steps { if let key = inputs(step) { groups[key, default: []].append(step) } }
        return groups.values.filter { $0.count == 2 }
    }

    /// What two reads share to be compared: all they were asked but the platform, and with `anyValue` the values
    /// their conditions look for.
    private static func inputs(_ step: AskThread.Step, anyValue: Bool = false) -> JSONValue? {
        guard step.visual != nil, let project = step.projectId, var key = step.arguments.fields else { return nil }
        let sides = platformArguments.filter { key.removeValue(forKey: $0).map { $0 != .null } == true }
        // The dates a daily read resolved to are compared in its result.
        if step.name == "metric_daily" { for name in ["from", "to", "whole_days"] { key[name] = nil } }
        if anyValue {
            guard !conditions(step).isEmpty else { return nil }
            for name in conditionArguments {
                guard let items = key[name]?.items else { continue }
                key[name] = .array(items.map { item in
                    guard ["=", "starts_with"].contains(item["op"]?.text) else { return item }
                    var item = item
                    item.set("value", .null)
                    item.set("op", .null)
                    return item
                })
            }
        } else if sides.isEmpty, step.visual?.platform == nil, step.name != "metric_daily" {
            return nil // Read across every platform, it is no side of a comparison.
        }
        key["project"] = .string(project.uuidString)
        key["tool"] = .string(step.name)
        key["sides"] = .array(sides.map(JSONValue.string))
        return .object(key)
    }

    private static let conditionArguments = ["where", "start_where", "return_where"]

    private static func conditions(_ step: AskThread.Step) -> [JSONValue] {
        conditionArguments.flatMap { step.arguments[$0]?.items ?? [] }
    }

    private static func pair(_ steps: [AskThread.Step]) -> AskExploration? {
        guard let project = steps[0].projectId else { return nil }
        let bodies = steps.compactMap { JSONValue.parse($0.output) }
        guard bodies.count == 2, bodies.allSatisfy({
            $0["error"] == nil && $0["truncated"] != true && $0["moreRows"] == nil
                && $0["project"]?.text == String(project.uuidString.lowercased().suffix(8))
        }), let labels = sides(steps, bodies) else { return nil }
        let panel: Panel? = switch steps[0].name {
        case "metric_daily": days(bodies, labels: labels)
        case "retention": rates(steps.compactMap(\.visual), labels: labels)
        default: versus(bodies, labels: labels)
        }
        return panel.map { AskExploration(callId: steps[0].callId, panel: $0, companionCallId: steps[1].callId) }
    }

    /// What the legend calls each read: its platform, or the one value only it looks for. Reads that differ in more
    /// than the legend would say are no pair.
    private static func sides(_ steps: [AskThread.Step], _ bodies: [JSONValue]) -> [String]? {
        let platforms = zip(steps, bodies).compactMap { step, body in step.visual?.platform ?? alias(body["platform"]?.text) }
        let differing = zip(conditions(steps[0]), conditions(steps[1])).filter { $0 != $1 }
        guard differing.count <= 1 else { return nil }
        guard let (first, second) = differing.first else { return platforms.count == 2 ? names(platforms) : nil }
        let values = [first, second].compactMap { $0["value"]?.text?.trimmingCharacters(in: .punctuationCharacters) }
        guard values.count == 2 else { return nil }
        if let platforms = platforms.count == 2 ? names(platforms) : nil {
            // The value has to say the same side as the platform: "mobile_ios" on iOS.
            return zip(platforms, values).allSatisfy { $1.localizedCaseInsensitiveContains($0) } ? platforms : nil
        }
        guard platformArguments.allSatisfy({ steps[0].arguments[$0] == steps[1].arguments[$0] }) else { return nil }
        // "mobile_ios" beside "mobile_android" reads as the two systems.
        let systems = values.compactMap { value in
            value.lowercased().split { !$0.isLetter }.compactMap { ["ios": "iOS", "android": "Android"][$0] }.first
        }
        return (systems.count == 2 ? names(systems) : nil) ?? names(values)
    }

    private static func alias(_ platform: String?) -> String? {
        switch platform {
        case "ios", "app:ios": "iOS"
        case "android", "app:android": "Android"
        default: platform
        }
    }

    private static func days(_ bodies: [JSONValue], labels: [String]) -> Panel? {
        guard bodies[0]["metric"]?.text != nil, bodies[0]["timeZone"]?.text != nil,
              ["metric", "event", "count", "columns", "timeZone", "currency", "from", "to", "partialDay"].allSatisfy({
                  bodies[0][$0] == bodies[1][$0]
              }), bodies.allSatisfy({ $0["columns"]?.items?.count == 2 }) else { return nil }
        let panels = bodies.compactMap { table($0, tool: "metric_daily", view: .days, columns: [1], labels: [], note: nil) }
        guard panels.count == 2, panels[0].rows.map(\.label) == panels[1].rows.map(\.label) else { return nil }
        let rows = zip(panels[0].rows, panels[1].rows).map { Row(label: $0.label, values: $0.values + $1.values) }
        return Panel(style: .days, labels: labels, rows: rows, money: panels[0].money,
                     currency: panels[0].currency, partialLast: panels[0].partialLast)
    }

    /// The pooled share that came back, on the days or weeks both sides have completed.
    private static func rates(_ visuals: [AskVisual], labels: [String]) -> Panel? {
        guard visuals.count == 2, let left = visuals[0].retention, let right = visuals[1].retention,
              left.period == right.period else { return nil }
        let rows: [Row]
        if let days = visuals[0].retentionDays, let others = visuals[1].retentionDays {
            rows = days.compactMap { day in
                guard let other = others.first(where: { $0.day == day.day }) else { return nil }
                return Row(label: String(day.day), values: [day.rate, other.rate], people: [day, other])
            }
        } else {
            rows = zip(left.mean, right.mean).enumerated().dropFirst().compactMap { index, means in
                guard let first = means.0, let second = means.1 else { return nil }
                return Row(label: String(index), values: [first, second])
            }
        }
        guard (2...14).contains(rows.count), rows.contains(where: { $0.values.contains { $0 > 0 } }) else { return nil }
        return Panel(style: .rates, labels: labels, rows: rows, period: left.period)
    }

    /// The names most people did on either side. A list cut at its limit cannot say how many did a name it lacks,
    /// so a comparison with such a gap near its top is not drawn.
    private static func versus(_ bodies: [JSONValue], labels: [String]) -> Panel? {
        let lists = bodies.map { body in
            (body["rows"]?.items ?? []).reduce(into: [String: Double]()) { people, row in
                if let cells = row.items, cells.count == 3, let name = cells[0].text { people[name] = number(cells[1]) }
            }
        }
        guard lists.allSatisfy({ !$0.isEmpty }), bodies[0]["from"] == bodies[1]["from"], bodies[0]["to"] == bodies[1]["to"],
              bodies.allSatisfy({ $0["columns"] == ["event", "people", "times"] }) else { return nil }
        let most = Set(lists.flatMap(\.keys)).map { name in (name, max(lists[0][name] ?? 0, lists[1][name] ?? 0)) }
            .sorted { ($1.1, $0.0) < ($0.1, $1.0) }.prefix(AskVisual.maxBars)
        guard most.count >= 2 else { return nil }
        var rows: [Row] = []
        for (name, _) in most {
            let values = zip(lists, bodies).compactMap { list, body in list[name] ?? (body["more"] == true ? nil : 0) }
            guard values.count == 2, let label = clean(name) else { return nil }
            rows.append(Row(label: label, values: values))
        }
        return Panel(style: .versus, labels: labels, rows: rows, partialLast: bodies[0]["partialDay"] != nil)
    }

    /// The model selects one read of a pair: what it calls the measure and its rows goes for both.
    private static func named(_ pair: AskExploration, by plan: JSONValue, in thread: AskThread, read id: String) -> AskExploration {
        var panel = pair.panel
        if panel.style == .versus, let step = thread.steps.first(where: { $0.callId == id }),
           let keys = JSONValue.parse(step.output)?["rows"]?.items?.compactMap({ $0.items?.first?.text }) {
            let given = (plan["rowNames"]?.items ?? []).prefix(keys.count).map(title)
            let words = Dictionary(zip(keys, given).compactMap { key, name in name.map { (key, $0) } }, uniquingKeysWith: { first, _ in first })
            let labels = panel.rows.map { words[$0.label] ?? $0.label }
            if aligned(labels, with: panel.rows.map(\.label)), names(labels) != nil {
                panel = Panel(style: .versus, labels: panel.labels, rows: zip(panel.rows, labels).map { Row(label: $1, values: $0.values) },
                              partialLast: panel.partialLast)
            }
        }
        panel.title = title(plan["title"])
        return AskExploration(callId: pair.callId, panel: panel, companionCallId: pair.companionCallId)
    }

    // MARK: One read

    private static func resolve(_ main: String, plans: [JSONValue], charts: [String: String], in thread: AskThread) -> AskExploration? {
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
        } else if let plan = plans.first {
            first = plan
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
        if primary.title == nil { primary.title = title(plans.first?["title"]) }

        func more() -> AskExploration.Detail? {
            guard plans.count == 2, let second = plans.last, let name = second["ref"]?.text,
                  let id = charts[name], let question = copy(second["question"], limit: 80),
                  let answer = copy(second["text"], limit: 260) else { return nil }
            guard let (toolName, body) = id == main ? (tool, result) : data(id) else { return nil }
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
        var picks: [Int]
        var labels = labels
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
        case .stages, .rates, .versus: return nil
        }
        guard picks.allSatisfy({ $0 > 0 && keys.indices.contains($0) }) else { return nil }
        if view == .days, labels.count == picks.count, body["breakdown"].map({ $0 != .null }) == true {
            guard let checked = matched(labels, picks: picks, keys: keys, body: body) else { return nil }
            (picks, labels) = checked
        }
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

    /// The model counts a breakdown's columns and can be one off, which would draw Android's numbers as iOS. A label
    /// that names one column takes that column's values; one that names none gives way to the column's own name.
    private static func matched(_ labels: [String], picks: [Int], keys: [String], body: JSONValue) -> ([Int], [String])? {
        func column(_ label: String) -> Int? {
            let names = keys.indices.dropFirst(2).map { ($0, [keys[$0], body["labels"]?[keys[$0]]?.text ?? keys[$0]]) }
            let same = names.filter { $0.1.contains { $0.caseInsensitiveCompare(label) == .orderedSame } }
            let near = same.isEmpty ? names.filter { $0.1.contains { $0.localizedCaseInsensitiveContains(label) } } : same
            return near.count == 1 ? near[0].0 : nil
        }
        let sides = zip(labels, picks).map { label, pick in
            let named = column(label)
            let index = named ?? pick
            let own = body["labels"]?[keys[index]]?.text ?? keys[index]
            return (index, named == nil && index > 1 ? own : label)
        }
        guard Set(sides.map(\.0)).count == sides.count else { return nil }
        return (sides.map(\.0), sides.map(\.1))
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
