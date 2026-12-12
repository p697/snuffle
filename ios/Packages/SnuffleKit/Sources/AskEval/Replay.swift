import Foundation
import SnuffleKit

/// An unchecked answer has nil failures. It cannot count as a passed check.
struct Grade: Encodable {
    let id: String
    let config: String
    let failures: [String]?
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
                    let failures = matches ? checks?.failures(history, project: question.projectID) : ["Missing or mismatched turn"]
                    grades.append(Grade(id: id, config: config, failures: failures))
                }
            }
        }
        return grades
    }

    static func report(_ grades: [Grade], in out: URL, encoder: JSONEncoder) throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let path = out.appending(path: "checks.json")
        try encoder.encode(grades).write(to: path, options: .atomic)
        let evaluated = grades.compactMap(\.failures)
        print("Checks passed: \(evaluated.filter(\.isEmpty).count)/\(evaluated.count), unchecked: \(grades.count - evaluated.count). Wrote \(path.path)")
        let failures = grades.flatMap { result in (result.failures ?? []).map { "\(result.id) \(result.config): \($0)" } }
        if !failures.isEmpty { throw EvalError(failures.joined(separator: "\n")) }
    }
}
