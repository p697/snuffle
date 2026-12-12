import Foundation

/// A small statement of what the current investigation has actually checked. It accompanies
/// the model's existing results, never runs a tool or enters the numeric evidence index.
struct AskInvestigation {
    static let metrics: Set<String> = ["metric_daily", "metric_window", "revenue_breakdown", "stripe_revenue", "revenue"]
    private var visited: Set<UUID>
    private let allowed: Bool
    private var unchecked = [String]()
    private var timeline = false
    private var reviews = false
    private var presentation: String?
    private var daySeries: String?

    /// Refer to results by phone-generated aliases only. Keep the person's original request last,
    /// in the same user role, so this reminder never promotes their words to an instruction from the app.
    func checkpoint(question: String) -> String? {
        var hints: [String] = []
        if !unchecked.isEmpty {
            hints.append("For a why, read changes now for \(unchecked.joined(separator: ", ")) around the shift. For a number or split alone, skip it.")
        } else if timeline {
            hints.append("A merge is not a rollout. Say 'merged' with its date. Qualify any link immediately. Avoid asserting release, actual price or cause without direct evidence.")
        } else if reviews {
            hints.append("If they asked for a draft, give only the draft in the requested length.")
        }
        if let presentation {
            hints.append(presentation)
        } else if let daySeries, !timeline {
            hints.append("One number or daily average? Cite \(daySeries).summary.averageWholeDay for its full window only. No chart, highs or lows unless requested. Use a separate baseline ending before the change. For a trend, show [[\(daySeries)]] with a plain title.")
        }
        guard !hints.isEmpty else { return nil }
        let resume = !question.isEmpty && question.utf8.count <= 720 ? "\nOriginal question: \(question)" : ""
        return "Snuffle check: \(hints.joined(separator: " ")) Answer in their language. Lead with the answer. Usually 1–3 sentences, more only for requested depth.\(resume)"
    }

    init(steps: [AskThread.Step], calls: [AskToolCall], results: [AskToolResult], allowed: Bool) {
        self.allowed = allowed
        // Count a failed search too: the result itself explains the gap. No loop asking for a retry.
        visited = Set(steps.compactMap { step in
            let measured = Self.metrics.contains(step.name) && !step.output.hasPrefix(#"{"error""#)
            return step.name == "changes" || measured ? step.projectId : nil
        })
        for (call, result) in zip(calls, results) where call.name == "changes" {
            if let project = result.projectId { visited.insert(project) }
        }
    }

    mutating func annotating(_ output: String, _ result: AskToolResult, tool: String, name: String, limit: Int) -> String {
        guard let project = result.projectId, output.first == "{", output.last == "}", output != "{}",
              !output.hasPrefix(#"{"error""#) else { return output }
        var extra: [AskJSON.Field] = []
        if result.visual == nil, result.items?.ids.isEmpty != false, result.source != nil {
            extra.append(.init(key: "evidenceRef", value: .string(name)))
        }
        if let connected = result.canCheckChanges, visited.insert(project).inserted {
            let status = connected && allowed ? "Not checked this turn" : "Unavailable for this project"
            if connected && allowed { unchecked.append(name) }
            extra.append(.init(key: "changeHistory", value: .string(status)))
        }
        if result.visual != nil {
            switch tool {
            case "metric_daily":
                daySeries = name
            case "funnel":
                presentation = "For a funnel show [[\(name)]] with view stages, columns [], rowNames like [\"Open\", \"Buy\"] in the person's language. One plain verb phrase per step, no event codes. Lead with the biggest loss."
            case "retention":
                presentation = "For cohort analysis show [[\(name)]] with one finding. Use only eligible people. Avoid benchmarks or layout instructions."
            case "metric_window", "sql":
                presentation = "For a breakdown show [[\(name)]]: split for a single period, change only when comparing periods. Translate codes to rowNames in row order. No chart for one fact."
            case "revenue_breakdown":
                presentation = "If explaining revenue, give the measured driver, then one qualified reason. Show the key split in [[\(name)]] only if relevant. No timeline recap."
            default: break
            }
        }
        if tool == "reviews" { reviews = true }
        if tool == "changes" || tool == "change_detail" {
            timeline = true
        }
        guard !extra.isEmpty else { return output }
        let suffix = AskJSON.object(extra).text.dropFirst()
        guard output.utf16.count + suffix.utf16.count <= limit else { return output }
        return String(output.dropLast()) + "," + suffix
    }
}
