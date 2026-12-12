import Foundation
import SnuffleKit

/// A successful read with the expected scope and facts together. A tool name is optional because different tools
/// can supply the same evidence. Paths use zero-based array indices, e.g. "rows.2.1".
struct ReadCheck: Codable, Sendable {
    var tool: String?
    var arguments: [String: JSONValue]?
    var output: [String: JSONValue]?
    /// For unordered lists, every example must match a complete row, not fields picked from different rows.
    var includes: [String: [[String: JSONValue]]]?
    var turn: Int?
    var anyOf: [ReadCheck]?

    fileprivate func accepts(_ read: Read) -> Bool {
        guard turn == nil || turn == read.turn, tool == nil || tool == read.name,
              read.arguments.matches(arguments), read.output.matches(output),
              anyOf?.contains(where: { $0.accepts(read) }) ?? true else { return false }
        return (includes ?? [:]).allSatisfy { path, examples in
            guard let rows = read.output.at(path)?.items else { return false }
            return examples.allSatisfy { example in rows.contains { $0.matches(example) } }
        }
    }

    fileprivate func supports(_ number: JSONValue, path: String?, in read: Read) -> Bool {
        guard accepts(read) else { return false }
        if let path, read.output.at(path) != number { return false }
        if let anyOf { return anyOf.contains { $0.supports(number, path: path, in: read) } }
        if let path { return output?[path] == number }
        return output?.values.contains(number) == true
    }
}

struct CardCheck: Codable, Sendable {
    var fields: [String: JSONValue]
    var read: ReadCheck
    var previousRead: ReadCheck?

    fileprivate func accepts(_ card: JSONValue, in reads: [Read]) -> Bool {
        func cited(_ rule: ReadCheck, id: String?, value: String, field: String) -> Bool {
            guard let id, let reading = reads.unique(id), let number = card[value],
                  reading.sources.isEmpty || reading.sources.contains(card["source"]?.text ?? "") else { return false }
            return rule.supports(number, path: card[field]?.text, in: reading)
        }
        let id = card["callId"]?.text
        guard card.matches(fields), cited(read, id: id, value: "value", field: "field") else { return false }
        guard let previousRead else { return true }
        return cited(previousRead, id: card["previousCallId"]?.text ?? id, value: "previous", field: "previousField")
    }
}

struct ChartCheck: Codable, Sendable {
    var read: ReadCheck
    var fields: [String: JSONValue]?
    var points: [String: Double]?
    /// Check the actual cohort column, eligible population, numerator and mean, not only the tool's summary text.
    var retentionDay: Int?

    fileprivate func accepts(_ reading: Read) -> Bool {
        guard read.accepts(reading), let raw = reading.visual, raw.matches(fields),
              let visual = try? JSONDecoder().decode(AskVisual.self, from: raw.wireData) else { return false }
        for (label, value) in points ?? [:] {
            guard visual.points.filter({ $0.label == label }).map(\.value) == [value] else { return false }
        }
        if let day = retentionDay {
            guard visual.kind == .retention, let data = visual.retention, data.period == "Day",
                  data.mean.indices.contains(day), let mean = data.mean[day] else { return false }
            if let days = visual.retentionDays {
                return confirms(day: day, mean: mean, data: data, days: days, output: reading.output)
            }
            // Legacy charts carried only rates and full cohort sizes.
            var eligible = 0.0, returned = 0.0
            for row in data.rows where row.rates.indices.contains(day) && row.partial != day {
                guard let rate = row.rates[day] else { continue }
                eligible += row.size
                returned += row.size * rate
            }
            return eligible > 0 && abs(mean - returned / eligible) < 0.000001
                && reading.output.at("averageOverPeople.day\(day)") == .number(eligible)
                && reading.output.at("returnedPeople.day\(day)") == .number(returned.rounded())
        }
        switch visual.kind {
        case .trend: return visual.points.count >= 3
        case .bars: return visual.points.count >= 2
        case .retention: return visual.retention?.rows.contains { $0.rates.dropFirst().contains { $0 != nil } } == true
        case .funnel: return (visual.funnel?.steps.count ?? 0) >= 2
        case .ratings: return visual.ratings?.contains { $0.shown.rating != nil } == true
        case .insight: return visual.insight != nil && visual.result != nil
        }
    }

    /// A weekly signup cohort may be only partly eligible for a given day. Validate against the original
    /// returned / eligible cells, the rates the chart draws, and the totals exposed under the selection.
    private func confirms(day: Int, mean: Double, data: InsightResult.Retention, days: [AskVisual.RetentionDay], output: JSONValue) -> Bool {
        let key = "day\(day)"
        let selected = days.filter { $0.day == day }
        guard selected.count == 1, let value = selected.first,
              let columns = output["columns"]?.items, let column = columns.firstIndex(of: .string(key)), column >= 2,
              let rows = output["rows"]?.items, rows.count == data.rows.count else { return false }
        var returned = 0.0, eligible = 0.0
        func percent(_ raw: JSONValue?, _ rate: Double) -> Bool {
            guard case .number(let actual) = raw else { return false }
            return (0...100).contains(actual) && abs(actual - rate * 100) < 0.050001
        }
        for (line, row) in zip(rows, data.rows) {
            guard let cells = line.items, cells.count == columns.count, cells[1] == .number(row.size),
                  row.rates.indices.contains(day) else { return false }
            if cells[column] == .null {
                guard row.rates[day] == nil else { return false }
                continue
            }
            guard let observed = cells[column].items, observed.count == 3,
                  case .number(let n) = observed[0], case .number(let base) = observed[1],
                  Int(exactly: n) != nil, Int(exactly: base) != nil, base > 0, base <= row.size,
                  (0...base).contains(n), let rate = row.rates[day],
                  abs(rate - n / base) < 0.000001, percent(observed[2], n / base) else { return false }
            returned += n
            eligible += base
        }
        return eligible > 0 && Double(value.eligible) == eligible && Double(value.returned) == returned
            && abs(mean - returned / eligible) < 0.000001
            && output["averageOverPeople"]?[key] == .number(eligible)
            && output["returnedPeople"]?[key] == .number(returned)
            && percent(output["averagePercent"]?[key], mean)
    }
}

/// The same grader reads live and archived transcripts, including fields from versions of the app this executable
/// was not built with. Only successful reads in this conversation are candidates for a citation.
private struct Read {
    let turn: Int
    let id: String
    let name: String
    let arguments: JSONValue
    let output: JSONValue
    let visual: JSONValue?
    let listed: JSONValue?
    let project: String?
    let sources: [String]

    init?(_ step: JSONValue, turn: Int) {
        guard let id = step["callId"]?.string, let name = step["name"]?.string, let arguments = step["arguments"],
              let text = step["output"]?.text, let result = JSONValue.parse(text), result["error"] == nil else { return nil }
        self.turn = turn
        self.id = id
        self.name = name
        self.arguments = arguments
        output = result
        visual = step["visual"]
        listed = step["listed"]
        project = step["projectId"]?.text.map { String($0.suffix(8)).lowercased() }
        sources = ((step["sources"]?.items ?? []) + [step["source"] ?? .null]).compactMap {
            $0.text.map { ConnectorID(rawValue: $0).connector?.wireName ?? $0 }
        }
    }

    func listedReview(_ id: String, matching expected: [String: JSONValue]) -> Bool {
        guard listed?["kind"]?.text == "review", let ids = listed?["ids"]?.items,
              let index = ids.firstIndex(of: .string(id)), ids.lastIndex(of: .string(id)) == index,
              let rows = output["reviews"]?.items, rows.indices.contains(index) else { return false }
        return rows[index]["n"] == .number(Double(index + 1)) && rows[index].matches(expected)
    }

    /// A preceding period already returned, with the same dimensions. Count it even if requests ran in parallel.
    func covers(_ other: Read) -> Bool {
        guard name == other.name, output["project"] == other.output["project"] else { return false }
        if arguments == other.arguments { return true }
        let dimensions = { (args: JSONValue) in args.fields?.filter { !["window", "from", "to"].contains($0.key) } }
        let previous = output["previous"] ?? output["before"]
        return previous?["from"] != nil && previous == (other.output["current"] ?? other.output["range"])
            && output["columns"] == other.output["columns"] && dimensions(arguments) == dimensions(other.arguments)
    }
}

private extension Array where Element == Read {
    func unique(_ id: String) -> Read? {
        let matches = filter { $0.id == id }
        return matches.count == 1 ? matches[0] : nil
    }
}

private extension JSONValue {
    func at(_ path: String) -> JSONValue? {
        path.split(separator: ".").reduce(Optional(self)) { node, key in
            if let items = node?.items, let i = Int(key), items.indices.contains(i) { return items[i] }
            return node?[String(key)]
        }
    }

    func matches(_ fields: [String: JSONValue]?) -> Bool {
        (fields ?? [:]).allSatisfy { key, value in at(key) == value }
    }
}

/// Assertions on the final answer. None of these or the truth notes are sent to the model.
struct EvalChecks: Codable, Sendable {
    var tool: String?
    var avoid: [String]?
    var arguments: [String: JSONValue]?
    var output: [String: JSONValue]?
    var maxSteps: Int?
    var maxCharacters: Int?
    var contains: [String]?
    var excludes: [String]?
    var asks: Bool?
    var firstMatches: [String]?
    var matches: [String]?
    var rejects: [String]?
    var maxSentences: Int?
    var noRedundantReads: Bool?
    var evidence: [ReadCheck]?
    var cards: [CardCheck]?
    var chart: ChartCheck?
    var memoryScopes: [String]?
    /// A direct response can be plain text. If a structured draft is shown, verify the review it belongs to.
    var reviewIfShown: [String: JSONValue]?

    /// A reply is visible even if the answer's only text is a review marker. Unplaced drafts follow the body.
    private func includingReplies(_ text: String, _ reviews: [JSONValue]) -> String {
        guard !reviews.isEmpty else { return text }
        var shown = Set<Int>()
        func draft(_ index: Int) -> String {
            guard reviews.indices.contains(index), shown.insert(index).inserted,
                  let reply = reviews[index]["reply"]?.string else { return "" }
            return "\n" + reply + "\n"
        }
        let placed = text.replacing(AskText.figureMarker) { match in
            let token = match.output.1
            guard token.hasPrefix("review"), let n = Int(token.dropFirst(6)), n > 0 else { return String(match.output.0) }
            return draft(n - 1)
        }
        return (placed + reviews.indices.map(draft).joined()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func failures(_ turns: [JSONValue], project: String?) -> [String] {
        guard let result = turns.last, result["error"] == nil, let answer = result["answer"],
              let body = answer["answer"]?.text else { return ["No answer"] }
        let reviews = answer["reviews"]?.items ?? []
        let text = includingReplies(body, reviews)
        guard !text.isEmpty || !reviews.isEmpty else { return ["No answer"] }
        var failures: [String] = []
        let steps = result["steps"]?.items ?? []
        let reads = turns.enumerated().flatMap { offset, turn in
            (turn["steps"]?.items ?? []).compactMap { Read($0, turn: offset + 1) }
        }
        let current = reads.filter { $0.turn == turns.count }
        if let project, reads.contains(where: {
            [$0.project, $0.output["project"]?.text, $0.arguments["project"]?.text].compactMap { $0 }.contains { $0 != project }
        }) { failures.append("Read outside the expected project") }
        if let tool, !current.contains(where: ReadCheck(tool: tool, arguments: arguments, output: output).accepts) {
            failures.append("Missing successful " + tool + " call with expected arguments and output")
        }
        for (i, rule) in (evidence ?? []).enumerated() where !(rule.turn == nil ? current : reads).contains(where: rule.accepts) {
            failures.append("Missing evidence \(i + 1)")
        }
        if noRedundantReads == true, current.contains(where: { a in current.contains { b in a.id != b.id && a.covers(b) } }) {
            failures.append("Repeated read or already returned comparison window")
        }
        for (i, rule) in (cards ?? []).enumerated() where !(answer["cards"]?.items ?? []).contains(where: { rule.accepts($0, in: reads) }) {
            failures.append("Card \(i + 1) missing or unsupported by its cited evidence")
        }
        if let chart {
            let visible = answer["charts"]?.items?.compactMap(\.text) ?? []
            let available = result["availableCharts"]?.items?.compactMap(\.text)
            if !visible.contains(where: { id in
                guard let reading = reads.unique(id), available?.contains(id) ?? (reading.turn == turns.count) else { return false }
                return chart.accepts(reading)
            }) { failures.append("No resolvable chart with expected evidence and visual data") }
        }
        if let reviewIfShown, !reviews.isEmpty || body.contains("[[review") {
            if reviews.count != 1 || reviews.first?["reply"]?.string == nil
                || !current.contains(where: { $0.listedReview(reviews.first?["review"]?.string ?? "", matching: reviewIfShown) }) {
                failures.append("Draft does not match the expected review")
            }
        }
        if let memoryScopes, (result["memoryScopes"]?.items?.compactMap(\.text) ?? []).sorted() != memoryScopes.sorted()
            || (result["memory"]?.items?.count ?? 0) != memoryScopes.count {
            failures.append("Unexpected or unverified memory scope")
        }
        for name in avoid ?? [] where steps.contains(where: { $0["name"]?.text == name }) { failures.append("Unexpected call: " + name) }
        if let maxCharacters, text.count > maxCharacters { failures.append("Answer exceeded character budget") }
        if let maxSteps, steps.count > maxSteps { failures.append("Excess tool calls") }
        for word in contains ?? [] where !text.localizedCaseInsensitiveContains(word) { failures.append("Missing: " + word) }
        for word in excludes ?? [] where text.localizedCaseInsensitiveContains(word) { failures.append("Unexpected: " + word) }
        if let asks, asks == (answer["choices"]?.items?.isEmpty ?? true) { failures.append(asks ? "No choices offered" : "Unexpected choices") }

        let plain = AskText.plain(text).replacing(/(\d)[,，](?=\d{3}(?!\d))/) { String($0.output.1) }
        let sentences = plain.split(separator: /[。！？!?\n]+|\.(?=\s|$)/).filter { !$0.allSatisfy(\.isWhitespace) }
        let first = sentences.first.map(String.init) ?? ""
        if let maxSentences, sentences.count > maxSentences { failures.append("Too many sentences") }
        for pattern in firstMatches ?? [] where first.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil {
            failures.append("First sentence missing: " + pattern)
        }
        for pattern in matches ?? [] where plain.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil {
            failures.append("Answer missing: " + pattern)
        }
        for pattern in rejects ?? [] where plain.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
            failures.append("Unexpected assertion: " + pattern)
        }
        return failures
    }
}
