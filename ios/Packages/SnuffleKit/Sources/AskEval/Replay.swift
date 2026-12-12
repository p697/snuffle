import Foundation
import SnuffleKit

/// An unverified check lacks a required observation. Keep that distinct from both a failed answer and a
/// question without any checks, including for older consumers that count only empty failure arrays as passes.
struct Grade: Encodable {
    enum Status: String, Encodable { case passed, failed, unverified, unchecked }

    let id: String
    let config: String
    let status: Status
    let failures: [String]?
    let unavailable: [String]

    init(id: String, config: String, checks: EvalChecks?, history: [JSONValue], project: String?) {
        self.id = id
        self.config = config
        guard let row = history.last, let steps = row["steps"]?.items else {
            status = .failed
            failures = ["Missing or mismatched turn"]
            unavailable = []
            return
        }
        let edits = row["memory"]?.items?.count ?? 0
        let missingScope = edits > 0 && row["memoryScopes"] == nil
        var absent = missingScope ? ["memoryScopes"] : []
        if row["firstRead"]?.double == nil, steps.contains(where: { step in
            guard let text = step["output"]?.text, let output = JSONValue.parse(text) else { return false }
            return output["error"] == nil
        }) { absent.append("firstRead") }
        unavailable = absent

        // If even the number of edits differs, that is still a real failure.
        let cannotVerify = missingScope && checks?.memoryScopes?.count == edits
        var applicable = checks
        if cannotVerify { applicable?.memoryScopes = nil }
        let issues = applicable?.failures(history, project: project)
        if issues == nil { status = .unchecked }
        else if issues?.isEmpty != true { status = .failed }
        else if cannotVerify { status = .unverified }
        else { status = .passed }
        failures = status == .unverified ? nil : issues
    }
}

extension AskEvalCommand {
    /// Reject ambiguous ids and invalid checks before spending anything on a run.
    static func validate(_ questions: [Question], only: Set<String>?) throws {
        guard !questions.isEmpty, only == nil || Set(questions.map(\.id)) == only else {
            throw EvalError("Empty or unknown question selection.")
        }
        var ids = Set<String>()
        for question in questions {
            if let checks = question.followUpChecks, checks.count != (question.then ?? []).count {
                throw EvalError("\(question.id): supply one followUpChecks entry per follow-up, using null for unchecked turns.")
            }
            for (id, _, checks) in question.turns {
                guard !id.isEmpty, ids.insert(id).inserted else { throw EvalError("Empty or duplicate turn id: \(id)") }
                guard let checks else { continue }
                for pattern in (checks.firstMatches ?? []) + (checks.matches ?? []) + (checks.rejects ?? []) {
                    _ = try NSRegularExpression(pattern: pattern)
                }
            }
        }
    }

    /// Never use saved checkFailures as a verdict. Group by model before reconstructing the declared turn order,
    /// so a later turn, another conversation or a second model cannot supply the missing evidence.
    static func grade(_ data: Data, questions: [Question]) throws -> [Grade] {
        guard let rows = JSONValue.parse(data)?.items, !rows.isEmpty else { throw EvalError("Expected a nonempty results array.") }
        var runs: [String: [String: JSONValue]] = [:]
        let selected = Set(questions.flatMap(\.turns).map(\.id))
        for row in rows {
            guard let config = row["config"]?.string, let id = row["id"]?.string else { throw EvalError("Missing id or configuration.") }
            guard selected.contains(id) else { continue }
            guard runs[config, default: [:]].updateValue(row, forKey: id) == nil else {
                throw EvalError("Duplicate \(config) \(id). Replay separate runs independently.")
            }
        }
        guard !runs.isEmpty else { throw EvalError("No selected questions in the recording.") }
        var grades: [Grade] = []
        for config in runs.keys.sorted() {
            for question in questions {
                var history: [JSONValue] = []
                for (id, words, checks) in question.turns {
                    let row = runs[config]?[id]
                    let matches = row?["question"]?.text == words && row?["steps"]?.items != nil
                    history.append(matches ? row ?? .null : .null)
                    grades.append(Grade(id: id, config: config, checks: checks, history: history, project: question.projectID))
                }
            }
        }
        return grades
    }

    static func report(_ grades: [Grade], in out: URL, encoder: JSONEncoder) throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let path = out.appending(path: "checks.json")
        try encoder.encode(grades).write(to: path, options: .atomic)
        let passed = grades.count(where: { $0.status == .passed })
        let failed = grades.count(where: { $0.status == .failed })
        let unverified = grades.count(where: { $0.status == .unverified })
        let unchecked = grades.count - passed - failed - unverified
        print("Checks passed: \(passed)/\(passed + failed), unverified: \(unverified), unchecked: \(unchecked). Wrote \(path.path)")
        for field in Set(grades.flatMap(\.unavailable)).sorted() {
            print("Unavailable \(field): \(grades.count(where: { $0.unavailable.contains(field) }))")
        }
        let failures: [String] = grades.flatMap { result in
            let messages = result.status == .unverified ? ["Unverified memory scope"] : result.failures ?? []
            return messages.map { "\(result.id) \(result.config): \($0)" }
        }
        if !failures.isEmpty { throw EvalError(failures.joined(separator: "\n")) }
    }
}
