import Foundation

/// What one tool produced before it becomes an `AskToolResult`.
struct AskOutcome: Sendable {
    var json: AskJSON
    var detail: String?
    var source: ConnectorID?
    var sources: [ConnectorID]?
    var query: String?
    var failure: SourceFailure?
    /// What the app may draw of it in the answer.
    var visual: AskVisual?
    /// The items it lists, in the order it numbers them (`n`).
    var items: AskItems?
}

/// The steps every tool call goes through, live or demo: check the arguments, find the project, run, and turn the
/// outcome or the reason it could not run into the JSON the model reads.
enum AskRun {
    /// How a project is named to the model (`AskContext.id`).
    static func id(of project: Project) -> String { AskContext.id(project) }

    /// The project an argument names; with none given, the only project in scope. An id two projects share names
    /// neither: answering for the wrong one would be worse than not answering.
    static func project(_ id: String?, in projects: [Project]) -> Project? {
        let matching = id.map { id in projects.filter { Self.id(of: $0) == normalized(id) } } ?? projects
        return matching.count == 1 ? matching[0] : nil
    }

    static func normalized(_ id: String) -> String { id.trimmingCharacters(in: .whitespaces).lowercased() }

    static func result(
        _ call: AskToolCall, projects: [Project],
        run: (CheckedCall, Project) async -> AskOutcome
    ) async -> AskToolResult {
        let title = call.title(in: projects)
        let checked: CheckedCall
        do {
            checked = try AskTools.check(call)
        } catch {
            return AskToolResult(callId: call.id, output: invalid(error.detail).text, title: title)
        }
        guard let project = project(checked.project, in: projects) else {
            let ids: AskJSON = .array(projects.map { .string(id(of: $0)) })
            let detail = checked.project.map { id in
                projects.contains { Self.id(of: $0) == normalized(id) } ? "\"\(id)\" names more than one project." : "Unknown project \"\(id)\"."
            } ?? "Say which project."
            return AskToolResult(callId: call.id, output: invalid(detail, projects: ids).text, title: title)
        }
        let outcome = await run(checked, project)
        let resolvedSources = outcome.sources ?? outcome.source.map { [$0] } ?? checked.sources(project)
        let cap = AskTools[call.name]?.outputCap ?? AskToolResult.maxOutput
        let room = AskVisual.contentLimit(cap, visual: outcome.visual, items: outcome.items)
        var items = outcome.items
        let output = outcome.json.fitted(to: room) { field, shown in
            // Only the reviews in the delivered prefix may appear in the answer.
            if field == "reviews", let list = items, list.kind == .review {
                items = AskItems(.review, ids: Array(list.ids.prefix(shown)))
            }
        }
        let failed = output == AskJSON.tooLarge
        var visual = failed ? nil : outcome.visual
        visual?.platform = AskOutput.side(call.arguments, in: project)
        var result = AskToolResult(
            callId: call.id, output: output, title: title,
            detail: outcome.detail, source: outcome.source ?? checked.source(project), sources: resolvedSources.isEmpty ? nil : resolvedSources,
            projectId: project.id, query: outcome.query,
            failure: outcome.failure, visual: visual, items: failed ? nil : items
        )
        if AskInvestigation.metrics.contains(call.name) || AskInvestigation.store.contains(call.name), outcome.json["error"] == nil {
            result.canCheckChanges = project.links.contains { $0.connector == .github || $0.connector == .linear }
        }
        return result
    }

    static func invalid(_ detail: String, projects: AskJSON? = nil) -> AskJSON {
        .obj(["error": "invalid", "detail": .string(detail), "projects": projects])
    }

    /// Arguments that only turn out wrong against the project (a range past what is read at once).
    static func invalid(_ error: ToolInvalid) -> AskOutcome {
        AskOutcome(json: invalid(error.detail))
    }

    /// The source a tool needs is not connected to the project.
    static func notAvailable(_ platform: ConnectorID, _ detail: String) -> AskOutcome {
        AskOutcome(
            json: .obj(["error": "not_available", "source": .string(sourceName(platform)), "detail": .string(detail)]),
            detail: String(localized: "没有连接 \(platform.displayName)", bundle: .module),
            source: platform
        )
    }

    static func noPostHog() -> AskOutcome {
        notAvailable(.posthog, "This project has no PostHog connected; connect PostHog to read its events.")
    }

    /// Nothing counts the project's revenue; its app may still send payments as events.
    static func noRevenue(_ project: Project) -> AskOutcome {
        let detail = project.posthog == nil
            ? "No source counts this project's revenue."
            : "No source counts this project's revenue, but its app may send payments as PostHog events: find them with events search and count them with metric \"event\"."
        return AskOutcome(json: .obj(["error": "not_available", "detail": .string(detail)]), detail: String(localized: "没设收入口径", bundle: .module))
    }

    static func noRevenueCat() -> AskOutcome {
        notAvailable(.revenueCat, "This project has no RevenueCat connected; connect RevenueCat to read subscriptions and store revenue.")
    }

    /// The RevenueCat requests the revenue tool makes, without the key: the overview and each daily chart.
    static func revenueQuery(projectId: String, span: AskSpan) -> String {
        let query = RevenueCatClient.chartQuery(from: span.first.description, to: span.last.description)
        return ([RevenueCatClient.described(RevenueCatClient.overviewPath(projectId))] + RevenueCatClient.ChartName.allCases.map {
            RevenueCatClient.described(RevenueCatClient.chartPath($0, projectId: projectId), query: query)
        }).joined(separator: "\n")
    }

    /// The source answered with an error: signing in again helps, or it may work later.
    static func failed(_ platform: ConnectorID, _ error: Error, query: String? = nil) -> AskOutcome {
        let failure = LiveProvider.failure(platform, error)
        let signIn = failure.kind?.needsSignIn == true
        let code = failure.kind == .rateLimited ? "rate_limited" : signIn ? "sign_in" : "failed"
        return AskOutcome(
            json: .obj(["error": .string(code), "source": .string(sourceName(platform)), "detail": .string(failure.message)]),
            detail: signIn
                ? String(localized: "\(platform.displayName) 要重新登录", bundle: .module)
                : String(localized: "\(platform.displayName) 没读到", bundle: .module),
            source: platform,
            query: query,
            failure: failure
        )
    }

    /// A source as the protocol names it.
    static func sourceName(_ connector: ConnectorID) -> String {
        connector.connector?.wireName ?? connector.rawValue
    }

    /// Why a metric has nothing to read in this project, or nil when it has.
    static func unavailable(_ measure: AskMeasure, in project: Project) -> AskOutcome? {
        guard project.posthog != nil else {
            return notAvailable(.posthog, "This project has no PostHog connected; connect PostHog to count people and events.")
        }
        guard measure.metric.isRevenue else { return nil }
        switch project.metrics.revenue {
        case .posthogEvent: return nil
        case .stripe:
            return invalid(ToolInvalid(detail: "This project counts revenue with Stripe, not a PostHog event: use stripe_revenue."))
        case .revenueCat:
            return invalid(ToolInvalid(detail: "This project counts revenue with RevenueCat, not a PostHog event: use revenue."))
        case .none:
            return noRevenue(project)
        }
    }
}
