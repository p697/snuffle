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
    private var defaultCode = false
    private var timeline = false
    private var revenue = false
    private var paymentSignal = false
    private var eventList = false
    private var versionOnly = false
    private var categories = false
    private var originCandidates = Set<String>()
    private var senderOnly = [String]()
    private var reviews = false
    private var presentation: String?
    private var daySeries: String?

    /// Carry only the guardrail that applies to the immediately preceding reads. Never
    /// quote an issue, a field name from a customer or a previous model conclusion here.
    static func followUp(after steps: [AskThread.Step]) -> String? {
        let reads = steps.lazy.filter { !$0.output.hasPrefix(#"{"error""#) }
        let tools = Set(reads.map(\.name))
        if tools.contains("code") {
            return "For versions use only call sites verified at each exact ref. Give just the requested contrast. Skip the method unless asked."
        }
        if tools.contains("revenue_breakdown") {
            return "Keep the revenue source and scope. For recovery verify the change dates and compare full days with the pre-change baseline. One similar day cannot establish recovery or rule out a problem."
        }
        if !tools.isDisjoint(with: ["issues", "change_detail", "reviews"]) {
            return "For customer advice, give only the words to send. Treat a reproduction as a possibility for this user. Never assure them their data is safe, promise a recovery or offer to notify them. No internal notes."
        }
        if !tools.isDisjoint(with: metrics) {
            if reads.contains(where: { step in
                guard step.name == "metric_daily" || step.name == "metric_window",
                      let filter = step.arguments["platform"]?.text else { return false }
                return ["app:ios", "app:android", "app:mobile"].contains(filter)
            }) {
                return "Keep the same dates, metric and mobile scope unless changed. To combine iOS and Android, read once with platform=app:mobile. Omitting it may include other senders. Never add distinct counts."
            }
            return "Keep the metric, population and dates unless changed. A new baseline needs its own window. Use the independent total, never estimate overlap from a group sum. No field paths or extra periods."
        }
        return nil
    }

    /// Refer to results by phone-generated aliases only. Keep the person's original request last,
    /// in the same user role, so this reminder never promotes their words to an instruction from the app.
    func checkpoint(question: String) -> String? {
        var hints: [String] = []
        if !unchecked.isEmpty {
            hints.append("For a why, read changes for \(unchecked.joined(separator: ", ")) around the shift. For a number or split alone, skip it.")
        } else if timeline {
            hints.append("A merge alone cannot establish rollout. For impact, use metric_daily with anchor_day around the observed date, bounding to before any promotion. Label a proxy date and leave cause open.")
        }
        if defaultCode {
            hints.append("Search locates the symbol on HEAD. Find where it runs. For versions read that path at each exact ref now, preserving tag prefixes. Report any unavailable ref as unknown.")
        }
        if !needsIssues.isEmpty {
            hints.append("Investigating a bug, priority or affected version for \(needsIssues.joined(separator: ", "))? Read issues by symptom before concluding. Skip for counts or a draft.")
        } else if issues {
            hints.append("Keep a report, a reproduction and a confirmed cause distinct. Check release status before upgrade advice. No promises about user data.")
        }
        if release {
            hints.append("Keep the storefront scope. Approval alone cannot establish availability. For release notes check changes. For impact compare equal full days and concurrent changes.")
        }
        if reviews {
            hints.append("Count? State the local review scope, even at zero. Draft? Only the reply, exactly their length. No unverified remedy, follow-up promise or request for account details.")
        }
        if !senderOnly.isEmpty {
            hints.append("Sender scope only for \(senderOnly.joined(separator: ", ")). For an outcome by origin, check event_properties now. Use where on the recorded origin without platform. Skip for direct client activity or an explicit SDK count.")
        }
        if eventList {
            hints.append("Event rows alone cannot establish a sequence or billing channel. For a specific release, verify the event with breakdown=app_version on the right platform or say the version is unknown.")
        }
        if versionOnly {
            hints.append("Version without a sender filter. For a named client, verify the sender with platform and the known $lib. Otherwise label the actual scope.")
        }
        if categories {
            hints.append("Report recorded categories neutrally in text and labels. A status can be automatic. Never turn a result into a deliberate choice or name who caused it without evidence.")
        }
        if paymentSignal {
            hints.append("Reported events only. Lead with the requested version or say it is unknown. For comparisons flag differing time zones. Unsplit orders give no plan mix. Never infer a processor, missing revenue or a service to connect from the sender or count gaps.")
        }
        if revenue {
            hints.append("For realized subscription revenue or its mix, read revenue_breakdown. MRR alone cannot explain its drivers, payment mix or bank deposits.")
        }
        if totals {
            hints.append("For people use total. The signed gap (groupCheck.current.minusTotal or previous.minusTotal) is arithmetic only. A small or zero gap cannot rule out overlap. Omit field paths.")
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

    init(steps: [AskThread.Step], calls: [AskToolCall], results: [AskToolResult], allowed: Bool,
         issuesAllowed: Bool = false, propertiesAllowed: Bool = false) {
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
        // A server may report an outcome for a different client. Do not repeat a catalog
        // request for the same event and project, even when it failed or ran in this batch.
        if propertiesAllowed {
            var lookedUp = [UUID: Set<String>]()
            for step in steps where step.name == "event_properties" {
                if let project = step.projectId, let event = step.arguments["event"]?.text {
                    lookedUp[project, default: []].insert(event)
                }
            }
            for (call, result) in zip(calls, results) where call.name == "event_properties" {
                if let project = result.projectId, let event = call.arguments["event"]?.text {
                    lookedUp[project, default: []].insert(event)
                }
            }
            for (call, result) in zip(calls, results) where call.name == "metric_daily" || call.name == "metric_window" {
                if let project = result.projectId, let event = call.arguments["event"]?.text, lookedUp[project]?.contains(event) != true {
                    originCandidates.insert(call.id)
                }
            }
        }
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
        if originCandidates.contains(result.callId), output.contains(#""platformScope":"#) { senderOnly.append(name) }
        if tool == "events", output.contains(#""rows":[["#) { eventList = true }
        if tool == "property_stats", output.contains(#""type":"text""#) {
            categories = true
            if result.visual != nil {
                presentation = "For a distribution show [[\(name)]] with split, columns [1], translated rowNames in order. Cite sends with total.sends or rows.i.1. State the denominator. Skip the chart for one fact."
            }
        }
        if tool == "metric_daily" || tool == "metric_window" {
            if output.contains(#""versionScope":"#) { versionOnly = true }
            if output.contains(#""breakdown":"property""#) { categories = true }
        }
        if tool == "event_properties" || tool == "metric_daily" || tool == "metric_window" {
            if output.contains(#""paymentScope":"#) { paymentSignal = true }
        }
        if tool == "metric_daily", output.contains(#""comparison":{"#) { comparison = true }
        if tool == "metric_window", output.contains(#""groupCheck":{"#) { totals = true }
        if result.visual != nil {
            switch tool {
            case "metric_daily" where paired.contains(result.callId):
                let mixed = output.contains(#""mixedDirection":true"#) ? " The series include both rises and dips. Avoid steady-trend claims." : ""
                presentation = "For a trend show [[\(name)]]. Give the last complete pair and any single lead change (dayAndTwoGroups). No inferred migration or rollout.\(mixed)"
            case "metric_daily":
                daySeries = name
            case "funnel":
                presentation = "For a funnel show [[\(name)]] with view stages, columns [], rowNames like [\"Open\", \"Buy\"] in the person's language. One plain verb phrase per step. Answer the requested conversion. Rank losses only for multiple transitions."
            case "retention":
                presentation = "For cohort analysis show [[\(name)]] with one finding. Use only eligible people. Avoid benchmarks or layout instructions."
            case "metric_window", "sql":
                let both = tool == "metric_window" && output.contains(#""currentEvents","#)
                    ? " When both people and occurrences are requested per group, use text with both values instead." : ""
                presentation = "For a breakdown put [[\(name)]] after the main finding. Use split for the requested period alone. For a comparison use change with columns []. Translate rowNames in order. No chart for one fact.\(both)"
            case "revenue_breakdown" where output.contains(#""partialDay":"#):
                presentation = "State that today is partial. The earlier period has full days. Never present the gap as growth. For a fair comparison end yesterday."
            case "revenue_breakdown":
                presentation = "Answer the requested amount and scope. For a change show the driver in [[\(name)]]. A cause or a claim of normality needs its own evidence."
            default: break
            }
        }
        if tool == "code", output.contains(#""ref":"HEAD""#) { defaultCode = true }
        if tool == "reviews" { reviews = true }
        if tool == "app_store_release" { release = true }
        if tool == "issues" { issues = true }
        if tool == "revenue" { revenue = true }
        if tool == "changes" || tool == "change_detail" {
            timeline = true
        }
        guard !extra.isEmpty else { return output }
        let suffix = AskJSON.object(extra).text.dropFirst()
        guard output.utf16.count + suffix.utf16.count <= limit else { return output }
        return String(output.dropLast()) + "," + suffix
    }
}
