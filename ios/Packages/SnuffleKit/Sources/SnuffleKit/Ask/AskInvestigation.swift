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

    /// Refer to results by phone-generated aliases only. Keep the person's original request last,
    /// in the same user role, so this reminder never promotes their words to an instruction from the app.
    func checkpoint(question: String) -> String? {
        let gap: String
        if !unchecked.isEmpty {
            gap = "For a why, read changes now for \(unchecked.joined(separator: ", ")) over the shift and preceding days. For numbers or a split alone, skip it."
        } else if timeline {
            gap = "Timing is a clue. A merge or a price average does not prove rollout or individual prices."
        } else if reviews {
            gap = "If they asked for a short reply, give only the draft, in exactly the requested length. No introduction or postscript."
        } else {
            return nil
        }
        let resume = !question.isEmpty && question.utf8.count <= 720 ? "\nOriginal question: \(question)" : ""
        return "Snuffle check: \(gap) Answer the original request in its language. Lead with the key fact. Usually 1–3 sentences, more only for depth they asked for.\(resume)"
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
