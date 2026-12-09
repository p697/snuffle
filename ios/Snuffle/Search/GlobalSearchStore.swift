import Observation
import SnuffleKit
import SwiftUI

/// Drives cross-project global search: 0 ms local matches (projects, metrics, Snuffle charts, cached dashboards and
/// store reviews), debounced remote metadata searches (PostHog insights, GitHub PRs/issues, Linear issues), and
/// explicit on-demand GitHub code search.
@MainActor
@Observable
final class GlobalSearchStore {
    enum Filter: String, Hashable, CaseIterable, Identifiable {
        case all, chart, metric, board, work, review, code
        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "全部")
            case .chart: String(localized: "图表")
            case .metric: String(localized: "数值")
            case .board: String(localized: "看板")
            case .work: String(localized: "PR·Issue")
            case .review: String(localized: "评论")
            case .code: String(localized: "代码")
            }
        }
    }

    struct ResultItem: Identifiable {
        enum Payload {
            case project(Project)
            case metric(Metric, Project)
            case pageChart(AskAttachment, Project)
            case insight(InsightTile, Project, DashboardRef?, InsightResult?)
            case board(DashboardSummary, Project)
            case work(WorkItem, Project)
            case review(Review, Project)
        }

        let id: String
        let kind: Filter
        let title: String
        let subtitle: String
        let snippet: String?
        let score: Int
        let isRemote: Bool
        let payload: Payload
    }

    struct ProjectGroup: Identifiable {
        let project: Project
        let items: [ResultItem]
        let isLocked: Bool
        var id: UUID { project.id }
    }

    var query = ""
    var filter: Filter = .all
    private(set) var recent: [String]
    private(set) var isLoadingRemote = false
    private(set) var failedSources: Set<ConnectorID> = []
    private(set) var expandedProjects: Set<UUID> = []

    /// Remote search payloads for the active query, keyed by project id.
    private(set) var remoteInsights: [UUID: [InsightSearchHit]] = [:]
    private(set) var remoteWork: [UUID: [WorkItem]] = [:]

    /// On-demand GitHub code search (never triggered automatically due to the 10 req/min rate limit).
    private(set) var codeTriggered = false
    private(set) var codeLoading = false
    private(set) var codeError: String?
    private(set) var codeHits: [(project: Project, hits: [CodeHit])] = []

    /// Lazy computation state for remote/standalone PostHog charts not backed by a `DashboardRun`.
    private(set) var insightResults: [Int: InsightResult] = [:]
    private(set) var insightShapes: [Int: InsightResult.Shape] = [:]
    private(set) var insightRunning: Set<Int> = []
    private(set) var insightFailures: [Int: String] = [:]

    @ObservationIgnored private var remoteTask: Task<Void, Never>?
    @ObservationIgnored private var codeTask: Task<Void, Never>?
    @ObservationIgnored private var insightCache: [String: [InsightSearchHit]] = [:]
    @ObservationIgnored private var workCache: [String: WorkSearchResult] = [:]
    @ObservationIgnored private var insightRan: Set<Int> = []
    @ObservationIgnored private let gate = Gate(limit: 3)

    private static let recentKey = "globalSearchRecent"
    private static let maxRecent = 8
    private static let debounceDelay: Duration = .milliseconds(280)
    static let collapsedProjectLimit = 5

    init() {
        recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
    }

    var terms: SearchTerms { SearchTerms(query) }

    // MARK: Recent searches

    func recordRecent(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var next = recent.filter { $0.localizedCaseInsensitiveCompare(trimmed) != .orderedSame }
        next.insert(trimmed, at: 0)
        recent = Array(next.prefix(Self.maxRecent))
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    func removeRecent(_ term: String) {
        recent.removeAll { $0 == term }
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }

    func expand(_ projectId: UUID) {
        expandedProjects.insert(projectId)
    }

    /// Clears the current query and in-flight work when leaving search, keeping in-session caches warm.
    func clearSession() {
        remoteTask?.cancel()
        codeTask?.cancel()
        query = ""
        filter = .all
        isLoadingRemote = false
        failedSources = []
        expandedProjects = []
        remoteInsights = [:]
        remoteWork = [:]
        resetCodeState()
    }

    /// Drops cached remote results when demo mode switches.
    func resetForModeChange() {
        clearSession()
        insightCache = [:]
        workCache = [:]
        insightResults = [:]
        insightShapes = [:]
        insightRunning = []
        insightFailures = [:]
        insightRan = []
    }

    private func resetCodeState() {
        codeTask?.cancel()
        codeTriggered = false
        codeLoading = false
        codeError = nil
        codeHits = []
    }

    // MARK: Query execution

    /// Updates the query, immediately invalidating remote tasks and scheduling debounced Tier-1 remote searches.
    func search(_ text: String, model: AppModel, immediate: Bool = false) {
        query = text
        let currentTerms = SearchTerms(text)
        remoteTask?.cancel()
        resetCodeState()
        expandedProjects = []
        failedSources = []

        guard !currentTerms.isEmpty else {
            remoteInsights = [:]
            remoteWork = [:]
            isLoadingRemote = false
            filter = .all
            return
        }

        // Populate immediately from in-session cache if available.
        let modeKey = model.settings.demoMode ? "demo" : "live"
        let normalized = currentTerms.raw.lowercased()
        var cachedInsights: [UUID: [InsightSearchHit]] = [:]
        var cachedWork: [UUID: [WorkItem]] = [:]
        var needsRemote = false

        let unlocked = model.projects.filter { !model.isLocked($0) }
        for project in unlocked {
            let key = "\(modeKey)|\(project.id.uuidString)|\(normalized)"
            if project.posthog != nil {
                if let hit = insightCache[key] {
                    cachedInsights[project.id] = hit
                } else if currentTerms.allowsRemote {
                    needsRemote = true
                }
            }
            if !project.links(.github).isEmpty || !project.links(.linear).isEmpty {
                if let hit = workCache[key] {
                    cachedWork[project.id] = hit.items
                } else if currentTerms.allowsRemote {
                    needsRemote = true
                }
            }
        }
        remoteInsights = cachedInsights
        remoteWork = cachedWork
        seedCachedResults(from: cachedInsights, projects: unlocked)

        guard needsRemote, currentTerms.allowsRemote else {
            isLoadingRemote = false
            return
        }

        isLoadingRemote = true
        remoteTask = Task {
            if !immediate {
                try? await Task.sleep(for: Self.debounceDelay)
            }
            guard !Task.isCancelled else { return }
            await performRemoteSearch(terms: currentTerms, modeKey: modeKey, projects: unlocked, model: model)
        }
    }

    private func performRemoteSearch(terms: SearchTerms, modeKey: String, projects: [Project], model: AppModel) async {
        let normalized = terms.raw.lowercased()
        let provider = model.provider

        // Ensure dashboard lists are loaded once per session so dashboard search and chart board names work.
        await withTaskGroup(of: Void.self) { group in
            for project in projects where project.posthog != nil && model.dashboardLists[project.id] == nil {
                group.addTask { _ = try? await model.listDashboards(project) }
            }
        }
        guard !Task.isCancelled else { return }

        enum Outcome: Sendable {
            case insights(UUID, Result<[InsightSearchHit], Error>)
            case work(UUID, WorkSearchResult)
        }

        await withTaskGroup(of: Outcome.self) { group in
            for project in projects {
                let key = "\(modeKey)|\(project.id.uuidString)|\(normalized)"
                if project.posthog != nil, insightCache[key] == nil {
                    group.addTask {
                        do {
                            let hits = try await provider.searchInsights(terms: terms, for: project, limit: 20)
                            return .insights(project.id, .success(hits))
                        } catch {
                            return .insights(project.id, .failure(error))
                        }
                    }
                }
                if !project.links(.github).isEmpty || !project.links(.linear).isEmpty, workCache[key] == nil {
                    group.addTask {
                        let result = await provider.searchWork(terms: terms, for: project, limit: 12)
                        return .work(project.id, result)
                    }
                }
            }

            for await outcome in group {
                guard !Task.isCancelled else { break }
                switch outcome {
                case .insights(let projectId, .success(let hits)):
                    let key = "\(modeKey)|\(projectId.uuidString)|\(normalized)"
                    insightCache[key] = hits
                    remoteInsights[projectId] = hits
                    if let project = projects.first(where: { $0.id == projectId }) {
                        seedCachedResults(from: [projectId: hits], projects: [project])
                    }
                case .insights(_, .failure(let error)):
                    if !(error is CancellationError) {
                        failedSources.insert(.posthog)
                    }
                case .work(let projectId, let result):
                    let key = "\(modeKey)|\(projectId.uuidString)|\(normalized)"
                    if result.failedSources.isEmpty {
                        workCache[key] = result
                    } else {
                        failedSources.formUnion(result.failedSources)
                    }
                    remoteWork[projectId] = result.items
                }
            }
        }

        if !Task.isCancelled {
            isLoadingRemote = false
        }
    }

    /// Explicit on-demand GitHub code search (invoked only when the person taps the code search button or tab).
    func runCodeSearch(model: AppModel) {
        let currentTerms = terms
        let words = currentTerms.remoteWorkWords
        guard !words.isEmpty else { return }
        let targets = model.projects.filter { !model.isLocked($0) && !$0.links(.github).isEmpty }
        guard !targets.isEmpty else { return }

        codeTask?.cancel()
        codeTriggered = true
        codeLoading = true
        codeError = nil
        codeHits = []
        Analytics.searchCodeTriggered()

        let provider = model.provider
        codeTask = Task {
            var collected: [(Project, [CodeHit])] = []
            var firstError: Error?
            await withTaskGroup(of: (Int, Result<CodeSearchResult, Error>).self) { group in
                for (index, project) in targets.enumerated() {
                    group.addTask {
                        do {
                            return (index, .success(try await provider.searchCode(words: words, for: project)))
                        } catch {
                            return (index, .failure(error))
                        }
                    }
                }
                var byIndex: [Int: [CodeHit]] = [:]
                for await (index, result) in group {
                    switch result {
                    case .success(let found) where !found.hits.isEmpty:
                        byIndex[index] = found.hits
                    case .failure(let error) where !(error is CancellationError):
                        firstError = firstError ?? error
                    default:
                        break
                    }
                }
                for index in targets.indices {
                    if let hits = byIndex[index] {
                        collected.append((targets[index], hits))
                    }
                }
            }
            guard !Task.isCancelled else { return }
            codeHits = collected
            if collected.isEmpty, let firstError {
                codeError = (firstError as? LocalizedError)?.errorDescription ?? firstError.localizedDescription
            }
            codeLoading = false
        }
    }

    // MARK: Lazy chart thumbnails for remote insights

    private func seedCachedResults(from map: [UUID: [InsightSearchHit]], projects: [Project]) {
        for (projectId, hits) in map {
            guard let project = projects.first(where: { $0.id == projectId }) else { continue }
            let currency = project.posthog?.baseCurrency
            for hit in hits {
                guard let cached = hit.cachedResult else { continue }
                if (insightResults[hit.id]?.fetchedAt ?? .distantPast) < cached.fetchedAt {
                    insightResults[hit.id] = cached
                    insightShapes[hit.id] = cached.shape(for: hit.tile, currency: currency)
                }
            }
        }
    }

    /// Computes a standalone/remote PostHog chart once its row scrolls into view, respecting the 3-query concurrency gate.
    func needInsight(_ tile: InsightTile, project: Project, model: AppModel) async {
        guard tile.canDraw else { return }
        // Reuse an already-loaded DashboardRun when the tile belongs to a known dashboard.
        if tile.dashboard.id > 0 {
            let run = model.dashboardRun(for: project, tile.dashboard)
            if run.detail != nil {
                await run.need(tile, project: project, provider: model.provider)
                return
            }
        }
        guard !insightRan.contains(tile.id), !insightRunning.contains(tile.id) else { return }
        if let existing = insightResults[tile.id], Date().timeIntervalSince(existing.fetchedAt) < DashboardRun.freshFor {
            return
        }
        insightRan.insert(tile.id)
        let entered = await gate.enter()
        guard entered, !Task.isCancelled else {
            if entered { gate.leave() }
            insightRan.remove(tile.id)
            return
        }
        insightRunning.insert(tile.id)
        defer {
            insightRunning.remove(tile.id)
            gate.leave()
        }
        do {
            let result = try await model.provider.run(tile, for: project, fresh: false)
            let currency = project.posthog?.baseCurrency
            let shape = await Task.detached(priority: .userInitiated) { result.shape(for: tile, currency: currency) }.value
            insightResults[tile.id] = result
            insightShapes[tile.id] = shape
            insightFailures[tile.id] = nil
        } catch {
            if Task.isCancelled || error is CancellationError {
                insightRan.remove(tile.id)
            } else {
                insightFailures[tile.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    func shape(for tile: InsightTile, project: Project, model: AppModel) -> InsightResult.Shape? {
        if tile.dashboard.id > 0, let shape = model.dashboardRun(for: project, tile.dashboard).shapes[tile.id] {
            return shape
        }
        return insightShapes[tile.id]
    }

    func result(for tile: InsightTile, project: Project, model: AppModel) -> InsightResult? {
        if tile.dashboard.id > 0, let result = model.dashboardRun(for: project, tile.dashboard).results[tile.id] {
            return result
        }
        return insightResults[tile.id]
    }

    func isComputing(_ tile: InsightTile, project: Project, model: AppModel) -> Bool {
        if tile.dashboard.id > 0 {
            let run = model.dashboardRun(for: project, tile.dashboard)
            if run.running.contains(tile.id) { return true }
        }
        return insightRunning.contains(tile.id)
    }

    // MARK: Aggregating and ranking results

    /// Available filter pills for the current query (only showing categories that have results, plus `code` when GitHub
    /// is connected).
    func availableFilters(groups: [ProjectGroup], model: AppModel) -> [(filter: Filter, count: Int?)] {
        let allItems = groups.flatMap(\.items)
        var result: [(Filter, Int?)] = [(.all, allItems.count)]
        for kind in [Filter.chart, .metric, .board, .work, .review] {
            let count = allItems.count { $0.kind == kind }
            if count > 0 { result.append((kind, count)) }
        }
        let hasGitHub = model.projects.contains { !model.isLocked($0) && !$0.links(.github).isEmpty }
        if hasGitHub, terms.allowsRemote {
            let totalCode = codeHits.reduce(0) { $0 + $1.hits.count }
            result.append((.code, codeTriggered ? totalCode : nil))
        }
        return result
    }

    func groups(model: AppModel) -> [ProjectGroup] {
        let currentTerms = terms
        guard !currentTerms.isEmpty else { return [] }

        var unlockedGroups: [(group: ProjectGroup, topScore: Int, order: Int)] = []
        var lockedGroups: [ProjectGroup] = []

        for (index, project) in model.projects.enumerated() {
            if model.isLocked(project) {
                lockedGroups.append(ProjectGroup(project: project, items: [], isLocked: true))
                continue
            }
            let items = projectItems(project, terms: currentTerms, model: model)
            if !items.isEmpty {
                let top = items.map(\.score).max() ?? 0
                unlockedGroups.append((ProjectGroup(project: project, items: items, isLocked: false), top, index))
            }
        }

        let sorted = unlockedGroups
            .sorted { ($0.topScore, -$0.order) > ($1.topScore, -$1.order) }
            .map(\.group)
        return sorted + lockedGroups
    }

    private func projectItems(_ project: Project, terms: SearchTerms, model: AppModel) -> [ResultItem] {
        var items: [ResultItem] = []

        // 1. Project itself (when searching by project name).
        if let match = SearchMatch.evaluate(terms, primary: project.knownNames) {
            let sources = project.connectors.map(\.displayName).joined(separator: " · ")
            items.append(ResultItem(
                id: "project:\(project.id.uuidString)",
                kind: .all,
                title: project.name,
                subtitle: sources.isEmpty ? String(localized: "项目") : sources,
                snippet: nil,
                score: match.score + 5,
                isRemote: false,
                payload: .project(project)
            ))
        }

        // 2. Metrics (card numbers first, then board & available library metrics).
        let cardMetrics = project.card.visible(in: project).metrics
        let cardSet = Set(cardMetrics)
        let snapshot = model.snapshot(project.id)
        var candidateMetrics: [Metric] = cardMetrics
        let extraMetrics = (MetricsInUse.board + Metric.library).filter { metric in
            !cardSet.contains(metric) && metric.isAvailable(in: project) && (snapshot?[metric] != nil || MetricsInUse.board.contains(metric))
        }
        var seenMetrics = Set(candidateMetrics)
        for metric in extraMetrics where seenMetrics.insert(metric).inserted {
            candidateMetrics.append(metric)
        }
        for metric in candidateMetrics {
            let title = metric.title(in: project)
            let standard = metric.standardTitle(in: project)
            let explanation = metric.explanation(in: project)
            var primary = [title]
            if standard != title { primary.append(standard) }
            if let specTitle = metric.spec?.title, !primary.contains(specTitle) { primary.append(specTitle) }
            if case .event(let eventName, _) = metric { primary.append(eventName) }
            if let match = SearchMatch.evaluate(terms, primary: primary, secondary: [(explanation, true)]) {
                let place = cardSet.contains(metric) ? String(localized: "卡片上的数") : String(localized: "项目指标")
                items.append(ResultItem(
                    id: "metric:\(project.id.uuidString):\(metric.id)",
                    kind: .metric,
                    title: title,
                    subtitle: place,
                    snippet: match.matchedPrimary ? nil : match.snippet,
                    score: match.score + (cardSet.contains(metric) ? 12 : 0),
                    isRemote: false,
                    payload: .metric(metric, project)
                ))
            }
        }

        // 3. Snuffle built-in charts (daily active, platforms, revenue, subscriptions, store ratings).
        for chart in AskAttachment.pageCharts(project, model: model) {
            let about = chart.about ?? ""
            if let match = SearchMatch.evaluate(terms, primary: [chart.title], secondary: [(about, false)]) {
                items.append(ResultItem(
                    id: "pageChart:\(chart.id)",
                    kind: .chart,
                    title: chart.title,
                    subtitle: String(localized: "Snuffle 图表"),
                    snippet: nil,
                    score: match.score,
                    isRemote: false,
                    payload: .pageChart(chart, project)
                ))
            }
        }

        // 4. PostHog charts: merge loaded shelf/open dashboards + remote insight search hits, deduped by insight id.
        if project.posthog != nil {
            let dashboardsById = Dictionary((model.dashboardLists[project.id] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let shelf = model.shelf(for: project) ?? []
            let shelfIds = Set(shelf.map(\.id))
            var seenTiles = Set<Int>()

            func appendInsight(_ tile: InsightTile, displayName: String, boardRef: DashboardRef?, cached: InsightResult?, isRemote: Bool) {
                guard tile.kind != .text, seenTiles.insert(tile.id).inserted else { return }
                let resolvedBoard: DashboardRef? = {
                    if let boardRef, boardRef.id > 0 { return boardRef }
                    if tile.dashboard.id > 0 { return tile.dashboard }
                    for id in tile.dashboards {
                        if let summary = dashboardsById[id] { return summary.ref }
                    }
                    return nil
                }()
                let boardTitle = resolvedBoard.map { DashboardShelf.name($0.name, in: project.name) }
                let kindWords = SearchTerms.kindKeywords(for: tile.kind).joined(separator: " ")
                var secondary: [(String, Bool)] = []
                if let detail = tile.detail, !detail.isEmpty { secondary.append((detail, true)) }
                if !tile.tags.isEmpty { secondary.append((tile.tags.joined(separator: " "), true)) }
                if let boardTitle { secondary.append((boardTitle, false)) }
                if !kindWords.isEmpty { secondary.append((kindWords, false)) }

                var primary = [displayName]
                if tile.name != displayName { primary.append(tile.name) }
                let evaluated = SearchMatch.evaluate(terms, primary: primary, secondary: secondary)
                // Remote PostHog hits were matched by PostHog's own full-text search (e.g. derived_name / filters).
                guard let match = evaluated ?? (isRemote ? SearchMatch(score: 36, matchedPrimary: false, snippet: tile.detail.flatMap { SearchMatch.excerpt(from: $0, matching: terms.highlightTerms) }) : nil) else {
                    return
                }
                let onShelf = resolvedBoard.map { shelfIds.contains($0.id) } ?? false
                let place = boardTitle ?? String(localized: "独立图表")
                items.append(ResultItem(
                    id: "insight:\(project.id.uuidString):\(tile.id)",
                    kind: .chart,
                    title: displayName,
                    subtitle: place,
                    snippet: match.matchedPrimary ? nil : match.snippet,
                    score: match.score + (onShelf ? 10 : 0),
                    isRemote: isRemote,
                    payload: .insight(tile, project, resolvedBoard, cached)
                ))
            }

            // Local loaded dashboards first (shelf + open board).
            var localBoards = shelf
            if let open = model.openBoards[project.id], !localBoards.contains(where: { $0.id == open.id }) {
                localBoards.append(open)
            }
            for ref in localBoards {
                let run = model.dashboardRun(for: project, ref)
                guard run.detail != nil else { continue }
                for tile in run.tiles {
                    appendInsight(tile, displayName: run.name(of: tile), boardRef: ref, cached: run.results[tile.id], isRemote: false)
                }
            }

            // Pinned card charts (kept in workspace even before any dashboard opens).
            for tile in project.cardCharts {
                appendInsight(tile, displayName: tile.name, boardRef: tile.dashboard.id > 0 ? tile.dashboard : nil, cached: nil, isRemote: false)
            }

            // Remote PostHog search hits (covers non-shelf dashboards and standalone insights).
            for hit in remoteInsights[project.id] ?? [] {
                appendInsight(hit.tile, displayName: hit.tile.name, boardRef: nil, cached: hit.cachedResult, isRemote: true)
            }

            // 5. PostHog dashboards (by name, description and tags).
            for summary in model.dashboardLists[project.id] ?? [] {
                let short = DashboardShelf.name(summary.name, in: project.name)
                var secondary: [(String, Bool)] = []
                if let desc = summary.description, !desc.isEmpty { secondary.append((desc, true)) }
                if !summary.tags.isEmpty { secondary.append((summary.tags.joined(separator: " "), true)) }
                if let match = SearchMatch.evaluate(terms, primary: [short, summary.name], secondary: secondary) {
                    let bonus = (shelfIds.contains(summary.id) ? 8 : 0) + (summary.primary ? 6 : 0) - (summary.generated ? 18 : 0)
                    let place = summary.tags.isEmpty
                        ? String(localized: "PostHog 看板")
                        : String(localized: "看板") + " · " + summary.tags.prefix(3).joined(separator: ", ")
                    items.append(ResultItem(
                        id: "board:\(project.id.uuidString):\(summary.id)",
                        kind: .board,
                        title: short,
                        subtitle: place,
                        snippet: match.matchedPrimary ? nil : match.snippet,
                        score: match.score + bonus,
                        isRemote: false,
                        payload: .board(summary, project)
                    ))
                }
            }
        }

        // 6. GitHub PRs/issues/releases & Linear issues.
        for work in remoteWork[project.id] ?? [] {
            let exact = isExactWorkMatch(work, terms: terms, project: project)
            var secondary: [(String, Bool)] = []
            if let text = work.text, !text.isEmpty { secondary.append((text, true)) }
            if !work.labels.isEmpty { secondary.append((work.labels.joined(separator: " "), true)) }
            secondary.append((work.place, false))
            if let state = work.state { secondary.append((state, false)) }

            let evaluated = SearchMatch.evaluate(terms, primary: [work.ref, work.title], secondary: secondary, exactRefMatch: exact)
            let match = evaluated ?? SearchMatch(score: 34, matchedPrimary: false, snippet: work.text.flatMap { SearchMatch.excerpt(from: $0, matching: terms.highlightTerms) })
            let openBonus = work.closed == nil ? 8 : 0
            let subtitle = workSubtitle(work)
            items.append(ResultItem(
                id: "work:\(project.id.uuidString):\(work.id)",
                kind: .work,
                title: work.title,
                subtitle: subtitle,
                snippet: match.matchedPrimary ? nil : match.snippet,
                score: match.score + openBonus,
                isRemote: true,
                payload: .work(work, project)
            ))
        }

        // 7. Store reviews cached locally on the phone (0 ms).
        var reviewMatches: [ResultItem] = []
        for review in model.cache.reviews[project.id] ?? [] {
            var primary: [String] = []
            if let title = review.title, !title.isEmpty { primary.append(title) }
            var secondary: [(String, Bool)] = [(review.body, true)]
            if let version = review.appVersion, !version.isEmpty { secondary.append((version, false)) }
            secondary.append((review.platform.displayName, false))

            guard let match = SearchMatch.evaluate(terms, primary: primary, secondary: secondary) else { continue }
            let heading = (review.title?.isEmpty == false ? review.title! : SearchMatch.excerpt(from: review.body, matching: terms.highlightTerms, maxLength: 56)) ?? review.body
            var parts = [review.platform.displayName]
            if let version = review.appVersion, !version.isEmpty { parts.append("v\(version)") }
            if model.waitsForReply(review, at: .now) { parts.append(String(localized: "待回复")) }
            let snippet = review.title?.isEmpty == false ? (match.snippet ?? SearchMatch.excerpt(from: review.body, matching: terms.highlightTerms)) : nil
            reviewMatches.append(ResultItem(
                id: "review:\(review.id)",
                kind: .review,
                title: heading,
                subtitle: parts.joined(separator: " · "),
                snippet: snippet,
                score: match.score - 6,
                isRemote: false,
                payload: .review(review, project)
            ))
        }
        let sortedReviews = reviewMatches.sorted { $0.score > $1.score }
        items.append(contentsOf: filter == .review ? sortedReviews : Array(sortedReviews.prefix(3)))

        return items.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    private func isExactWorkMatch(_ item: WorkItem, terms: SearchTerms, project: Project) -> Bool {
        guard let wanted = terms.exactRef, let parsed = WorkRef(item.ref) else { return false }
        switch (parsed, wanted) {
        case (.linear(let a), .linear(let b)):
            return a == b
        case (.github(let repoA, let numA), .github(let repoB, let numB)):
            guard numA == numB else { return false }
            guard let repoB else { return true }
            return (repoA ?? item.place).caseInsensitiveCompare(repoB) == .orderedSame
        default:
            return false
        }
    }

    private func workSubtitle(_ item: WorkItem) -> String {
        var parts = [item.source.displayName]
        if !item.place.isEmpty { parts.append(item.place) }
        if let state = item.state, !state.isEmpty { parts.append(state) }
        if let updated = item.updated ?? item.created {
            parts.append(Format.ago(updated))
        }
        return parts.joined(separator: " · ")
    }
}
