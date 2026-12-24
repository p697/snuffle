import Foundation

extension AskThread {
    /// The coordinates of a result. The full project and turn ids stay on the phone.
    public struct Origin: Codable, Hashable, Sendable {
        public var turnId: UUID?
        public var name: String
        public var ref: String
        public var chart: Bool
        public var source: ConnectorID?
        public var sources: [ConnectorID]?
        public var projectId: UUID?
    }

    /// Read only the part of the conversation that actually survived a cut, reset or model change.
    func retainedOrigins(in kept: Kept) -> [String: Origin]? {
        let turns = Set(kept.history.compactMap(\.turnId))
        var result: [String: Origin] = [:]
        for (id, var origin) in reads where kept.earlier[id] != nil {
            if origin.turnId == nil { origin.turnId = kept.history.last?.turnId }
            if let turn = origin.turnId, turns.contains(turn) { result[id] = origin }
        }
        return result.isEmpty ? nil : result
    }

    /// Duplicate provider ids cannot establish which step to show. Nor can a stale origin without the
    /// corresponding tool result and turn in the retained history.
    var reads: [String: Origin] {
        let turns = Set(history.compactMap(\.turnId))
        var result = (origins ?? [:]).filter { id, origin in
            earlier?[id] != nil && origin.turnId.map(turns.contains) == true
        }
        var seen = Set((earlier ?? [:]).keys)
        for (index, step) in steps.enumerated() {
            guard seen.insert(step.callId).inserted else {
                result.removeValue(forKey: step.callId)
                continue
            }
            result[step.callId] = Origin(turnId: nil, name: step.name, ref: resultName(index), chart: step.visual != nil,
                                         source: step.source, sources: step.sources, projectId: step.projectId)
        }
        return result
    }

    /// Where a referenced earlier step lives. Nil for this turn or an expired reference.
    public func origin(of callId: String) -> UUID? { reads[callId]?.turnId }

    /// A follow-up can ask to shorten a draft without reading the review again. A retained
    /// review is context for writing, never authority to publish. Return plain text only,
    /// and only if this exact numbered review survives in the authorized history.
    func draftFromHistory(_ pick: AskReviewPick) -> String? {
        guard let reply = pick.reply, let dot = pick.review.lastIndex(of: "."),
              let position = Int(pick.review[pick.review.index(after: dot)...]), position > 0 else { return nil }
        let alias = String(pick.review[..<dot])
        let candidates = reads.filter { id, origin in id == alias || origin.ref == alias }
        guard candidates.count == 1, let (id, read) = candidates.first, read.turnId != nil,
              read.name == "reviews", let project = read.projectId, let text = earlier?[id],
              let data = JSONValue.parse(text), data["error"] == nil, data["ref"]?.text == read.ref,
              data["project"]?.text == String(project.uuidString.suffix(8)).lowercased(),
              let items = data["reviews"]?.items, items.indices.contains(position - 1) else { return nil }
        let item = items[position - 1]
        let sources = read.sources ?? [read.source].compactMap { $0 }
        guard item["n"] == .number(Double(position)), let store = item["store"]?.text,
              sources.contains(where: { ($0 == .appStore || $0 == .googlePlay) && AskRun.sourceName($0) == store }) else { return nil }
        let words = AskText.plain(AskAnswer.plain(reply))
        return words.isEmpty ? nil : words
    }

    /// Only steps explicitly cited by a verified answer, never every result of the conversation.
    public func citedEarlier(by answer: AskAnswer) -> [String: Origin] {
        guard origins != nil else { return [:] }
        var ids = Set(answer.charts + answer.cards.flatMap { [$0.callId, $0.previousCallId].compactMap { $0 } })
        for display in answer.explorations ?? [] where ids.contains(display.callId) {
            if let id = display.companionCallId { ids.insert(id) }
            if let id = display.detail?.callId { ids.insert(id) }
        }
        return reads.filter { ids.contains($0.key) && $0.value.turnId != nil }
    }

    /// The names an answer can use for the charts the phone can draw.
    public var charts: [String: String] {
        let reads = reads
        var names: [String: String] = [:]
        for (id, origin) in reads where origin.chart {
            names[id] = id
            if reads[origin.ref] == nil { names[origin.ref] = id }
        }
        return names
    }
}

/// Only numeric cells in a result the phone read are evidence. Model-supplied labels, quoted numbers in
/// prose, links, dates and other identifiers cannot establish a metric or grant access to another read.
struct AskEvidence {
    private struct Fact {
        var id: String?
        var source: String
        var project: String?
        var field: String
        var unit: String
        var currency: String?
        var period: AskCard.Period?
        var requiresDayPath: Bool
        /// The same measure in the same group can be compared across two windows.
        var measure: [String]

        func comparable(to other: Fact) -> Bool {
            source == other.source && project == other.project && (id == other.id || project != nil)
                && unit == other.unit && currency == other.currency && measure == other.measure
                && (id != other.id || field != other.field)
        }
    }

    private var names: [String: String] = [:]
    private var projects: [String: Set<UUID>] = [:]
    private var facts: [Double: [Fact]] = [:]

    init() {}

    init(_ thread: AskThread, cards: [AskCard]) {
        let cards = cards.prefix(6)
        let wanted = Set(cards.flatMap { [$0.value, $0.previous].compactMap { $0 } })
        let sources = Set(cards.map(\.source))
        guard !wanted.isEmpty else { return }
        if sources.contains("context") {
            if let context = JSONValue.parse(thread.context) {
                index(context, wanted: wanted, source: "context", root: "context")
            }
            // AskAttachment writes the entire array on one line. Never scan the surrounding instructions.
            if let line = thread.attached?.split(separator: "\n").first(where: { $0.first == "[" }),
               let attached = JSONValue.parse(String(line)) {
                index(attached, wanted: wanted, source: "context", root: "attached")
            }
        }
        let reads = thread.reads
        let outputs = thread.outputs
        for (id, read) in reads {
            names[id] = id
            if reads[read.ref] == nil { names[read.ref] = id }
            let platforms = read.sources.flatMap { $0.isEmpty ? nil : $0 } ?? read.source.map { [$0] } ?? []
            let available = platforms.compactMap { $0.connector?.wireName }.filter(sources.contains)
            guard !available.isEmpty,
                  let text = outputs[id] ?? thread.earlier?[id], let body = JSONValue.parse(text), body["error"] == nil else { continue }
            let local = read.projectId?.uuidString.lowercased()
            if let local, let code = body["project"]?.text, local.suffix(8) != code.lowercased() { continue }
            for source in available {
                if let project = read.projectId { projects[source, default: []].insert(project) }
                index(body, wanted: wanted, source: source, id: id, tool: read.name, project: local,
                      multiple: platforms.count > 1)
            }
        }
    }

    /// Accept the model's reference only within its stated result and field. A missing reference is usable
    /// only when there is exactly one matching fact. Never redirect a bad reference to a similar number.
    func check(_ card: AskCard, linked: Bool) -> AskCard? {
        var checked = card
        if card.source == "web" { return linked ? card : nil }
        func matches(_ value: Double, ref: String?, savedDay: String?) -> [Fact] {
            var candidates = (facts[value] ?? []).filter {
                $0.source == card.source && ($0.unit == card.format
                    || (["number", "count"].contains($0.unit) && ["number", "count"].contains(card.format))
                    || ($0.unit == "minutes" && ["number", "count"].contains(card.format))
                    || ($0.unit == "number" && card.format == "money" && card.currency == nil))
                    && (card.currency == nil || $0.currency == card.currency?.uppercased())
            }
            // An average can equal a cached day by chance. Keep collisions ambiguous even when
            // another field has the same value. Context paths never resolve through tool aliases.
            if card.source == "context" {
                if let path = ref ?? savedDay { return candidates.filter { $0.requiresDayPath && $0.field == path } }
                return candidates.contains(where: \.requiresDayPath) ? [] : candidates
            }
            if let ref {
                if let id = names[ref] { return candidates.filter { $0.id == id } }
                let parts = ref.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, let id = names[String(parts[0])] else { return [] }
                candidates.removeAll { $0.id != id || $0.field != parts[1] }
            }
            return candidates
        }
        guard card.callId != nil || (projects[card.source]?.count ?? 0) <= 1 else { return nil }
        // Only local persistence can supply a resolved field and period. AskAnswer.read ignores both.
        let current = matches(card.value, ref: card.callId, savedDay: card.period == nil ? nil : card.field)
        guard current.count == 1, let fact = current.first else { return nil }
        checked.callId = fact.id
        checked.field = fact.field
        checked.period = fact.period
        checked.currency = fact.currency
        checked.unit = fact.unit == "minutes" ? .minutes : nil
        checked.format = checked.unit == .minutes ? "number" : fact.unit
        if let previous = card.previous {
            var before = matches(previous, ref: card.previousCallId, savedDay: card.previousPeriod == nil ? nil : card.previousField)
                .filter { fact.comparable(to: $0) }
            if card.previousCallId == nil, before.contains(where: { $0.id == fact.id }) {
                before.removeAll { $0.id != fact.id }
            }
            if before.count == 1, let comparison = before.first {
                checked.previousCallId = comparison.id
                checked.previousField = comparison.field
                checked.previousPeriod = comparison.period
            } else {
                checked.previous = nil
                checked.previousCallId = nil
                checked.previousField = nil
                checked.previousPeriod = nil
                checked.previousLabel = nil
            }
        }
        return checked
    }

    /// Index only the requested values (at most six pairs), never a copy of the whole table. Tool output
    /// is already capped by AskRun, and only the results inside the bounded AskThread are considered.
    private mutating func index(_ body: JSONValue, wanted: Set<Double>, source: String, id: String? = nil,
                                tool: String = "", project: String? = nil, multiple: Bool = false, root: String = "") {
        let metric = body["metric"]?.text
        let scope = [tool, metric ?? "", body["event"]?.text ?? "", body["count"]?.text ?? "",
                     body["definition"]?.text ?? "", body["platform"]?.text ?? "", body["status"]?.text ?? "",
                     body["breakdown"]?.text ?? "", body["property"]?.text ?? "", body["groups"]?.json ?? "",
                     body["totalScope"]?.text ?? "", tool == "funnel" ? body["steps"]?.json ?? "" : ""]
        let currency = body["currency"]?.text?.uppercased() ?? (source == "revenuecat" ? "USD" : nil)
        let measured = metric == "revenue" ? "money" : "count"
        // A property distribution reports one range at the top level. Both its total
        // and its row cells refer to that range, except when the last day is partial.
        let distribution = tool == "property_stats" ? AskCard.Period(body) : nil
        let current = body["partialDay"] == nil ? AskCard.Period(body["current"] ?? body["range"]) ?? distribution : nil
        let earlier = AskCard.Period(body["previous"] ?? body["before"])
        func append(_ node: JSONValue?, _ field: String, _ role: String, _ unit: String, group: String = "",
                    money: String? = nil, period: AskCard.Period? = nil, requiresDayPath: Bool = false) {
            guard case .number(let value) = node, value.isFinite, wanted.contains(value) else { return }
            let code = unit == "money" ? money ?? currency : nil
            let format = unit == "money" && code == nil || unit == "count" && Int(exactly: value) == nil ? "number" : unit
            facts[value, default: []].append(Fact(id: id, source: source, project: project, field: field,
                                                  unit: format, currency: code, period: period, requiresDayPath: requiresDayPath,
                                                  measure: scope + [role, group]))
        }

        // Table cells are identified by the tool's own column names, never the displayed text of a group.
        let columns = body["columns"]?.items ?? []
        if !multiple, !columns.isEmpty {
            for (row, line) in (body["rows"]?.items ?? []).enumerated() {
                guard let cells = line.items, columns.count == cells.count, let group = cells.first?.string else { continue }
                // Resolve dates only for requested numbers. An unfinished day must not
                // appear as a completed comparison period.
                var day: AskCard.Period?
                for index in cells.indices.dropFirst() {
                    guard let column = columns[index].text else { continue }
                    let path = "rows.\(row).\(index)"
                    let cell = cells[index]
                    switch tool {
                    case "metric_daily":
                        guard case .number(let value) = cell, wanted.contains(value) else { continue }
                        if day == nil, columns.first == "day", group != body["partialDay"]?.text {
                            day = AskCard.Period(day: group)
                        }
                        append(cell, path, "value", measured, group: index == 1 ? "" : column, period: day)
                    case "metric_window":
                        guard let kind = Self.window(column) else { continue }
                        append(cell, path, kind.role, kind.unit ?? measured, group: group,
                               period: column.hasPrefix("previous") ? earlier : current)
                    case "retention":
                        if let rates = cell.items, rates.count == 3 {
                            for position in rates.indices {
                                append(rates[position], "\(path).\(position)", "\(column).\(position)",
                                       position == 2 ? "percent" : "count", group: group)
                            }
                        } else { append(cell, path, column, "count", group: group) }
                    case "revenue":
                        if let kind = AskOutput.revenueColumns.first(where: { $0.key == column }) {
                            append(cell, path, column, kind.money ? "money" : "count")
                        }
                    default:
                        if let unit = Self.unit(column) { append(cell, path, column, unit, group: group, period: distribution) }
                    }
                }
            }
        }

        switch tool {
        case "metric_daily":
            let all = AskCard.Period(body)
            let whole = AskCard.Period(body["summary"]?["wholeDays"]) ?? all
            let recent: AskCard.Period? = whole.flatMap { period in
                guard let last = AskDay(period.to) else { return nil }
                let first = last.adding(days: -6, in: .gmt).description
                guard first >= period.from else { return nil }
                return AskCard.Period(["from": .string(first), "to": .string(period.to)])
            }
            for name in ["sum", "medianWholeDay", "last7WholeDaysAverage", "averageWholeDay", "monToFriAverage", "satSunAverage"] {
                let unit = name == "sum" || measured == "money" ? measured : "number"
                let period = name == "sum" ? all : name == "last7WholeDaysAverage" ? recent : whole
                append(body["summary"]?[name], "summary.\(name)", name, unit, period: period)
            }
            if let comparison = body["summary"]?["comparison"] {
                let unit = measured == "money" ? measured : "number"
                for side in ["before", "after"] {
                    guard let period = AskCard.Period(comparison[side]) else { continue }
                    append(comparison[side]?["averageWholeDay"], "summary.comparison.\(side).averageWholeDay",
                           "averageWholeDay", unit, period: period)
                }
                append(comparison["delta"], "summary.comparison.delta", "averageDelta", unit)
                append(comparison["changePercent"], "summary.comparison.changePercent", "averageChangePercent", "percent")
            }
            for (index, row) in (body["summary"]?["groups"]?.items ?? []).enumerated() {
                guard let label = row["label"]?.string else { continue }
                append(row["averageWholeDay"], "summary.groups.\(index).averageWholeDay", "averageWholeDay",
                       measured == "money" ? measured : "number", group: label, period: whole)
            }
            // High and low are already present as dated rows, with the same values.
        case "metric_window":
            for (name, node) in body["total"]?.fields ?? [:] {
                guard let kind = Self.window(name) else { continue }
                append(node, "total.\(name)", kind.role, kind.unit ?? measured,
                       period: name.hasPrefix("previous") ? earlier : current)
            }
            // Older results grouped each total under its window.
            for name in ["current", "previous"] { append(body[name]?["total"], "\(name).total", "value", measured) }
        case "retention":
            for name in ["averagePercent", "averageOverPeople", "returnedPeople"] {
                for (period, node) in body[name]?.fields ?? [:] {
                    append(node, "\(name).\(period)", name, name == "averagePercent" ? "percent" : "count", group: period)
                }
            }
            append(body["cohortPeople"], "cohortPeople", "cohortPeople", "count")
        default:
            // Other tools and the cached context expose named aggregates. Ignore filters, arbitrary
            // metadata, arguments, ids and all free text, even when a note happens to contain a number.
            func visit(_ node: JSONValue, path: String, group: String, store: String?, money: String?, display: String?, depth: Int) {
                guard depth < 8 else { return }
                if let list = node.items {
                    for (i, item) in list.enumerated() {
                        let next = "\(path).\(i)"
                        // A requested market can occupy the first slot on either read.
                        let market = tool == "reviews" && path.hasSuffix(".byCountry") ? item["country"]?.text : nil
                        let key = (market ?? item["part"]?.text).map { path + "." + $0 } ?? next
                        visit(item, path: next, group: key, store: store, money: money, display: display, depth: depth + 1)
                    }
                    return
                }
                guard let fields = node.fields else { return }
                // Two saved review counts can have the same field and a different
                // market, star filter or time span. Preserve the exact filter locally.
                let group = tool == "reviews" && path == "held" ? (body["filter"]?.json ?? group) : group
                let store = node["store"]?.text ?? store
                let money = node["currency"]?.text?.uppercased() ?? money
                let measure = node["metric"]?.text
                let display = node["unit"]?.text ?? display
                for (key, value) in fields {
                    let next = path.isEmpty ? key : "\(path).\(key)"
                    if key == "rows" || key == "filter" || key == "trimmedList" || (root == "attached" && key == "selected") { continue }
                    if root == "context", path.hasSuffix(".dailyActive"), key == "complete", let days = value.fields {
                        for (date, number) in days {
                            guard case .number(let n) = number, wanted.contains(n),
                                  let period = AskCard.Period(day: date) else { continue }
                            append(number, "\(next).\(date)", "dailyActive", "count", group: group, period: period, requiresDayPath: true)
                        }
                        continue
                    }
                    if tool == "reviews", path == "held", key == "inDaysByStars" || key == "matchingByStars" {
                        guard !multiple, let counts = value.fields else { continue }
                        for star in 1...5 {
                            let cell = "\(next).\(star)"
                            append(counts[String(star)], cell, key, "count", group: "\(group).\(star)")
                        }
                        continue
                    }
                    if value.fields != nil || value.items != nil {
                        if ["values", "people", "stepPercent", "stepBase", "notYetReached", "byStars", "starsOneToFive"].contains(key),
                           let list = value.items, !multiple || store == source {
                            // Retain the five positional byStars bins only while earlier
                            // reviews results can still be referenced from saved threads.
                            let stars = key == "starsOneToFive" || key == "byStars"
                            for (index, item) in list.prefix(stars ? 5 : list.count).enumerated() {
                                let unit = key == "stepPercent" ? "percent" : "count"
                                let bin = stars ? "\(group).\(index)" : group
                                append(item, "\(next).\(index)", key, unit, group: bin)
                            }
                        } else {
                            visit(value, path: next, group: next, store: store, money: money, display: display, depth: depth + 1)
                        }
                        continue
                    }
                    guard !multiple || store == source else { continue }
                    let role = key.hasSuffix("Before") ? String(key.dropLast(6)) : key == "previous" ? "value" : key
                    guard var unit = Self.unit(role) else { continue }
                    if role == "value" {
                        if let display, ["minutes", "percent", "rating", "number"].contains(display) { unit = display }
                        if display == "amount" { unit = "number" }
                        if money != nil && source == "context" && (path.hasPrefix("attached.") || measure.flatMap(Metric.init(id:))?.isMoney == true) {
                            unit = "money"
                        }
                    }
                    append(value, next, role, unit, group: group, money: money,
                           period: key.hasSuffix("Before") ? earlier : current)
                }
            }
            visit(body, path: root, group: root, store: nil, money: currency, display: nil, depth: 0)
        }
    }

    private static func window(_ key: String) -> (role: String, unit: String?)? {
        switch key {
        case "current", "previous": ("value", nil)
        case "currentEvents", "previousEvents": ("events", "count")
        case "changePercent": ("change", "percent")
        case "delta": ("delta", nil)
        case "currentSharePercent", "previousSharePercent": ("share", "percent")
        case "contributionPercent": ("contribution", "percent")
        case "currentPerPerson", "previousPerPerson": ("eventsPerPerson", "number")
        default: nil
        }
    }

    private static func unit(_ key: String) -> String? {
        switch key {
        case "rating": "rating"
        case "percent": "percent"
        case "amount", "revenue", "revenueDelta", "revenuePerOrder", "revenueLast28Days", "mrr", "refundedRevenue",
             "grossPayments", "refundedAmount", "proceeds": "money"
        case "dailyActiveAvg", "activeDaysPerPerson", "sessionsPerActiveDay": "number"
        case "minutesMean", "minutesMedian", "minutesP90": "minutes"
        case "active", "renewing", "cancelling", "billingIssue", "trialing", "activePeople", "people", "count", "times", "sends", "true", "visitors", "sessions", "returned", "eligible",
             "value", "total", "orders", "ordersDelta", "transactions", "newCustomers", "activeSubscriptions", "activeTrials", "refunds",
             "newCustomersLast28Days", "activeUsersLast28Days", "ratings", "unanswered", "matching", "inDays", "toAnswer",
             "reviewsLast7Days", "lowReviewsLast7Days", "ratingsOneOrTwoStars": "count"
        case let name where name.hasSuffix("Percent"): "percent"
        default: nil
        }
    }
}

extension AskCard {
    private static let currencySymbols = ["$": ["USD", "AUD", "CAD", "HKD", "NZD", "SGD", "MXN", "TWD"],
                                          "€": ["EUR"], "£": ["GBP"], "¥": ["JPY", "CNY"], "₩": ["KRW"], "₹": ["INR"]]

    /// A citation may round in the sentence ("3,762" for 3761.7) but must not make a different number
    /// tappable. This checks presentation only. It cannot create a fact or choose a source.
    func agrees(with text: String, exact: Bool = false) -> Bool {
        if text.contains(where: { "%٪％".contains($0) }) && format != "percent" { return false }
        for (symbol, codes) in Self.currencySymbols where text.contains(symbol) {
            guard format == "money", currency.map(codes.contains) != false else { return false }
        }
        let negative = text.contains("-") || text.contains("−")
        let raw = text.reduce(into: "") { result, mark in
            switch mark {
            case ".", "٫": result.append(".")
            case ",", "٬": result.append(",")
            default: if mark.unicodeScalars.first?.properties.generalCategory == .decimalNumber, let digit = mark.wholeNumberValue { result.append(String(digit)) }
            }
        }
        guard !raw.isEmpty, raw.count <= 32 else { return false }
        let scale: Double
        switch text.last {
        case "千", "k", "K": scale = 1_000 // l10n-ignore
        case "万": scale = 10_000 // l10n-ignore
        case "m", "M": scale = 1_000_000
        case "亿": scale = 100_000_000 // l10n-ignore
        case "b", "B": scale = 1_000_000_000
        default: scale = 1
        }
        let expected = value / (negative ? -scale : scale)
        // Accept both common decimal/grouping conventions in model output, including a grouped integer.
        for decimal in [".", ","] as [Character] {
            let parts = raw.split(separator: decimal, omittingEmptySubsequences: false)
            guard let first = parts.first, parts.count <= 2 else { continue }
            let groups = first.split(whereSeparator: { $0 == "," || $0 == "." })
            guard groups.dropFirst().allSatisfy({ $0.count == 3 }) else { continue }
            let fraction = parts.count == 2 ? String(parts[1]) : ""
            guard let number = Double(groups.joined() + "." + fraction) else { continue }
            let factor = pow(10, Double(fraction.count))
            if (exact ? expected : (expected * factor).rounded() / factor) == number { return true }
        }
        return false
    }
}

extension AskText {
    private static var amount: Regex<Substring> {
        /[+\-−]?(?:[$¥€£₩₹][ \u{00A0}]?)?\d+(?:[.,٫٬\u{00A0}\u{202F}\u{2009}]\d+)*(?:[ \u{00A0}]?[%٪％$¥€£₩₹])?/
    }

    /// An internal [1], chart number, date, or part of a larger number cannot stand in
    /// for a previous value. Scan once for all comparisons. On ambiguity, keep the tile.
    static func comparisonAmounts(in text: String) -> Set<String> {
        guard text.utf8.count <= 8_192, !text.contains("://") else { return [] }
        let tokens = text.matches(of: amount)
        guard tokens.count <= 32 else { return [] }
        return Set(tokens.compactMap { token in
            let before = text[..<token.range.lowerBound].last
            let after = text[token.range.upperBound...].first
            guard token.output.utf8.count <= 64,
                  before != "/", before != "[", before != "#",
                  after != "/", after != "]", after != "-", after != ":",
                  !(before?.isASCII == true && before?.isLetter == true),
                  !(after?.isASCII == true && after?.isLetter == true),
                  citedNumber(in: text[..<token.range.upperBound]).startIndex == token.range.lowerBound else { return nil }
            return String(token.output)
        })
    }

    /// A model sometimes omits all [n] markers. Restore only explicit, unique amounts or
    /// percentages on the same verified read. Never infer the role of a bare number, date or ID.
    /// This runs once at completion, bounded to 6 cards and 32 unit-bearing tokens.
    static func locating(_ cards: [AskCard], in original: String) -> String {
        guard (1...6).contains(cards.count), let read = cards.first?.callId, !read.isEmpty,
              cards.allSatisfy({ $0.field != nil && $0.callId == read }),
              original.utf8.count <= 8_192, !original.contains("://") else { return original }
        let text: String
        if original.contains(marker) {
            guard cited(original).isEmpty else { return original }
            text = original.replacing(marker, with: "")
        } else {
            text = original
        }
        let tokens = text.matches(of: amount)
        guard tokens.count <= 32 else { return text }
        var matches: [Int: [String.Index]] = [:]
        for token in tokens {
            let value = String(token.output)
            let percent = value.contains { "%٪％".contains($0) }
            let money = value.contains { "$¥€£₩₹".contains($0) }
            guard percent != money, value.utf8.count <= 64,
                  citedNumber(in: text[..<token.range.upperBound]).startIndex == token.range.lowerBound else { continue }
            let choices = cards.indices.filter { index in
                let card = cards[index]
                return card.format == (percent ? "percent" : "money") && (percent || card.currency != nil)
                    && card.agrees(with: value, exact: true)
            }
            if choices.count == 1 { matches[choices[0], default: []].append(token.range.upperBound) }
        }
        var rest = text[...]
        var result = ""
        for (index, positions) in matches.filter({ $0.value.count == 1 }).sorted(by: { $0.value[0] < $1.value[0] }) {
            result += rest[..<positions[0]] + "[\(index + 1)]"
            rest = rest[positions[0]...]
        }
        return result + rest
    }
}
