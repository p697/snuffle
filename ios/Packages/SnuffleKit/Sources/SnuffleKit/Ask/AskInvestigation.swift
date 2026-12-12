import Foundation

/// A small statement of what the current investigation has actually checked. It accompanies
/// the model's existing results, never runs a tool or enters the numeric evidence index.
struct AskInvestigation {
    static let metrics: Set<String> = ["metric_daily", "metric_window", "revenue_breakdown", "stripe_revenue", "revenue"]
    static let store: Set<String> = ["reviews", "app_store_release"]
    private var visited: Set<UUID>
    private var issuesVisited: Set<UUID>
    private let issuesAllowed: Bool
    private var needsIssues = [String]()
    private var issues = false
    private var release = false
    private var totals = false
    private var comparison = false
    private let allowed: Bool
    private let paired: Set<String>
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
            hints.append("For a why, read changes for \(unchecked.joined(separator: ", ")) around the shift. For a number or split alone, skip it.")
        } else if timeline {
            hints.append("A merge establishes timing only. Verify the effective date, exposure and baseline before attributing an effect.")
        }
        if !needsIssues.isEmpty {
            hints.append("Investigating a bug, priority or affected version for \(needsIssues.joined(separator: ", "))? Read issues by symptom before concluding. Skip for counts or a draft.")
        } else if issues {
            hints.append("Distinguish reproduction, fix status and release. Verify availability before upgrade advice. No promises about an individual user's data.")
        }
        if release {
            hints.append("For status alone give only the fields asked. For launch impact check measured outcomes with equal complete days around the launch, plus concurrent changes.")
        }
        if reviews {
            hints.append("Draft requested? Only the reply, exactly their length. No introduction or unverified remedy.")
        }
        if totals {
            hints.append("Use total for distinct people. If comparing sums, use groupCheck.current.minusTotal or groupCheck.previous.minusTotal exactly. A zero gap can occur. Never infer rounding, migration or missing events from the gap.")
        }
        if comparison {
            hints.append("Use summary.comparison, including delta from unrounded averages. State the two windows. The anchor is excluded.")
        } else if let presentation {
            hints.append(presentation)
        } else if let daySeries, !timeline {
            hints.append("For a daily average use \(daySeries).summary.averageWholeDay for its full window only. For a trend show [[\(daySeries)]]. No extras for one fact.")
        }
        guard !hints.isEmpty else { return nil }
        let resume = !question.isEmpty && question.utf8.count <= 720 ? "\nOriginal question: \(question)" : ""
        return "Snuffle check: \(hints.joined(separator: " ")) Answer in their language. Return only what they asked for.\(resume)"
    }

    init(steps: [AskThread.Step], calls: [AskToolCall], results: [AskToolResult], allowed: Bool, issuesAllowed: Bool = false) {
        self.allowed = allowed
        self.issuesAllowed = issuesAllowed
        paired = Set(calls.compactMap { call in
            call.name == "metric_daily" && call.arguments["groups"]?.items?.count == 2 ? call.id : nil
        })
        // Count a failed search too: the result itself explains the gap. No loop asking for a retry.
        visited = Set(steps.compactMap { step in
            let measured = Self.metrics.contains(step.name) && !step.output.hasPrefix(#"{"error""#)
            return step.name == "changes" || measured ? step.projectId : nil
        })
        issuesVisited = Set(steps.compactMap { step in
            let storeRead = Self.store.contains(step.name) && !step.output.hasPrefix(#"{"error""#)
            return step.name == "issues" || storeRead ? step.projectId : nil
        })
        for (call, result) in zip(calls, results) {
            guard let project = result.projectId else { continue }
            if call.name == "changes" { visited.insert(project) }
            if call.name == "issues" { issuesVisited.insert(project) }
        }
    }

    mutating func annotating(_ output: String, _ result: AskToolResult, tool: String, name: String, limit: Int) -> String {
        guard let project = result.projectId, output.first == "{", output.last == "}", output != "{}",
              !output.hasPrefix(#"{"error""#) else { return output }
        var extra: [AskJSON.Field] = []
        if result.visual == nil, result.items?.ids.isEmpty != false, result.source != nil {
            extra.append(.init(key: "evidenceRef", value: .string(name)))
        }
        if Self.store.contains(tool) {
            if issuesAllowed, result.canCheckChanges == true, issuesVisited.insert(project).inserted {
                needsIssues.append(name)
            }
        } else if let connected = result.canCheckChanges, visited.insert(project).inserted {
            let status = connected && allowed ? "Not checked this turn" : "Unavailable for this project"
            if connected && allowed { unchecked.append(name) }
            extra.append(.init(key: "changeHistory", value: .string(status)))
        }
        // Check the actual fitted wire fields. A second cut can drop the group check.
        // The phone writes compact JSON and quotes embedded strings. No parsing of row values.
        if tool == "metric_daily", output.contains(#""comparison":{"#) { comparison = true }
        if tool == "metric_window", output.contains(#""groupCheck":{"#) { totals = true }
        if result.visual != nil {
            switch tool {
            case "metric_daily" where paired.contains(result.callId):
                presentation = "For a trend show [[\(name)]]. Give the last complete pair and, if useful, the exact day the lead changed (dayAndTwoGroups). No inferred migration, rollout, ranges or averages unless requested."
            case "metric_daily":
                daySeries = name
            case "funnel":
                presentation = "For a funnel show [[\(name)]] with view stages, columns [], rowNames like [\"Open\", \"Buy\"] in the person's language. One plain verb phrase per step, no event codes. Lead with the biggest loss."
            case "retention":
                presentation = "For cohort analysis show [[\(name)]] with one finding. Use only eligible people. Avoid benchmarks or layout instructions."
            case "metric_window", "sql":
                presentation = "For a breakdown show [[\(name)]]: split for a single period, change only when comparing periods. Translate codes to rowNames in row order. No chart for one fact."
            case "revenue_breakdown":
                presentation = "Answer the requested amount and scope. For a change show the driver in [[\(name)]]. A cause or a claim of normality needs its own evidence."
            default: break
            }
        }
        if tool == "reviews" { reviews = true }
        if tool == "app_store_release" { release = true }
        if tool == "issues" { issues = true }
        if tool == "changes" || tool == "change_detail" {
            timeline = true
        }
        guard !extra.isEmpty else { return output }
        let suffix = AskJSON.object(extra).text.dropFirst()
        guard output.utf16.count + suffix.utf16.count <= limit else { return output }
        return String(output.dropLast()) + "," + suffix
    }
}
