import Foundation

/// A proactive contextual question the cat offers from behind the refresh button, computed entirely on-device from
/// cached numbers, recent reviews and pending work items (zero network, zero model cost).
public struct CatNudge: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case revenueDrop = "revenue_drop"
        case metricDrop = "metric_drop"
        case lowReviews = "low_reviews"
        case linearUnread = "linear_unread"
        case githubReviews = "github_reviews"
        case metricRise = "metric_rise"
        case dailyRefresh = "daily_refresh"
        case lateNight = "late_night"
    }

    public enum Mood: String, Codable, Sendable {
        case concerned
        case curious
        case glad
        case warm
    }

    public enum Action: Hashable, Sendable {
        case ask(prompt: String, projectId: UUID?)
        case refresh
    }

    /// Stable key used for 24-hour cooldown deduplication so the same topic never nags repeatedly.
    public var dedupeKey: String
    public var kind: Kind
    public var mood: Mood
    /// Short, playful cat-persona message shown in the bubble above the refresh button.
    public var message: String
    /// Short button label inside the bubble (e.g. "去查查", "帮我刷").
    public var cta: String
    public var action: Action
    /// True for urgent or notable anomalies allowed under `.importantOnly`.
    public var important: Bool
    /// Ranking score; higher wins when multiple signals are eligible.
    public var score: Double

    public var id: String { dedupeKey }

    public init(
        dedupeKey: String,
        kind: Kind,
        mood: Mood,
        message: String,
        cta: String,
        action: Action,
        important: Bool,
        score: Double
    ) {
        self.dedupeKey = dedupeKey
        self.kind = kind
        self.mood = mood
        self.message = message
        self.cta = cta
        self.action = action
        self.important = important
        self.score = score
    }
}

/// On-device signal engine that scores candidate proactive nudges from the last refresh, pending ToDos and screen context.
public enum CatNudgeEngine {
    public enum Surface: String, Sendable {
        case today
        case money
        case store
    }

    public struct Context: Sendable {
        public var surface: Surface
        public var openProjectId: UUID?
        public var projects: [Project]
        public var todos: [ToDo]
        public var cache: RefreshCache
        public var now: Date
        public var calendar: Calendar
        public var frequency: AppSettings.CatNudgeFrequency

        public init(
            surface: Surface,
            openProjectId: UUID? = nil,
            projects: [Project],
            todos: [ToDo],
            cache: RefreshCache,
            now: Date = Date(),
            calendar: Calendar = .current,
            frequency: AppSettings.CatNudgeFrequency = .natural
        ) {
            self.surface = surface
            self.openProjectId = openProjectId
            self.projects = projects
            self.todos = todos
            self.cache = cache
            self.now = now
            self.calendar = calendar
            self.frequency = frequency
        }
    }

    private static let compared: Set<Metric.Reference?> = [.previousPeriod, .sameTimeYesterday]
    private static let revenueMetrics: Set<Metric> = [.revenue, .revenueWeek, .revenueMonth, .revenueLast28Days, .mrr]

    /// Returns the highest-scoring eligible nudge, or `nil` if frequency is off, nothing notable happened, or every
    /// candidate is within its 24-hour cooldown window.
    public static func best(
        for context: Context,
        cooldownKeys: Set<String> = [],
        metricTitle: (Metric, Project) -> String = { metric, _ in metric.title }
    ) -> CatNudge? {
        candidates(for: context, metricTitle: metricTitle)
            .first { !cooldownKeys.contains($0.dedupeKey) }
    }

    /// Ranked candidate nudges for `context`, highest score first.
    public static func candidates(
        for context: Context,
        metricTitle: (Metric, Project) -> String = { metric, _ in metric.title }
    ) -> [CatNudge] {
        guard context.frequency != .off else { return [] }

        let dayKey = dayStamp(context.now, calendar: context.calendar)
        let scopedProjects: [Project] = if let open = context.openProjectId,
            let found = context.projects.first(where: { $0.id == open }) {
            [found]
        } else {
            context.projects
        }
        let multiProject = context.projects.count > 1 && context.openProjectId == nil

        var items: [CatNudge] = []

        // 1. Metric anomalies (drops & spikes) from cached snapshots.
        for project in scopedProjects {
            guard let snapshot = context.cache.snapshots[project.id] else { continue }
            var bestDrop: (metric: Metric, share: Double, isRevenue: Bool)?
            var bestRise: (metric: Metric, share: Double, isRevenue: Bool)?

            for (metric, value) in snapshot.values where compared.contains(metric.reference) && metric.isAvailable(in: project) {
                guard let previous = snapshot.previous[metric], AskSuggestions.isAnomaly(value, previous: previous) else { continue }
                let share = abs(value - previous) / previous
                let isRevenue = revenueMetrics.contains(metric)
                if value < previous {
                    // Prefer revenue drops over other drops of similar magnitude.
                    let weighted = share + (isRevenue ? 0.15 : 0)
                    let currentBest = bestDrop.map { $0.share + ($0.isRevenue ? 0.15 : 0) } ?? -1
                    if weighted > currentBest {
                        bestDrop = (metric, share, isRevenue)
                    }
                } else {
                    let weighted = share + (isRevenue ? 0.1 : 0)
                    let currentBest = bestRise.map { $0.share + ($0.isRevenue ? 0.1 : 0) } ?? -1
                    if weighted > currentBest {
                        bestRise = (metric, share, isRevenue)
                    }
                }
            }

            if let drop = bestDrop {
                let title = metricTitle(drop.metric, project)
                let shareText = Format.percent(drop.share)
                let message: String = if drop.isRevenue {
                    if multiProject {
                        String(localized: "\(project.name) 的\(title)少了 \(shareText)，想不想查一下原因？", bundle: .module, comment: "Proactive cat bubble for a multi-project revenue drop.")
                    } else {
                        String(localized: "\(title)少了 \(shareText)，想不想查一下原因？", bundle: .module, comment: "Proactive cat bubble for a revenue drop.")
                    }
                } else {
                    if multiProject {
                        String(localized: "\(project.name) 的\(title)跌了 \(shareText)，想不想看看怎么回事？", bundle: .module, comment: "Proactive cat bubble for a multi-project metric drop.")
                    } else {
                        String(localized: "\(title)跌了 \(shareText)，想不想看看怎么回事？", bundle: .module, comment: "Proactive cat bubble for a metric drop.")
                    }
                }
                let prompt = String(localized: "\(title)为什么跌了 \(shareText)？帮我查查原因", bundle: .module, comment: "Question sent to Ask when tapping a proactive drop bubble.")
                var score = (drop.isRevenue ? 95.0 : 84.0) + min(drop.share * 20, 12)
                if context.surface == .money, drop.isRevenue { score += 14 }
                if context.openProjectId == project.id { score += 10 }
                items.append(CatNudge(
                    dedupeKey: "\(drop.isRevenue ? "revenueDrop" : "metricDrop")|\(project.id.uuidString)|\(drop.metric.id)|\(dayKey)",
                    kind: drop.isRevenue ? .revenueDrop : .metricDrop,
                    mood: .concerned,
                    message: message,
                    cta: String(localized: "去查查", bundle: .module, comment: "Short CTA on a proactive cat bubble to investigate an anomaly."),
                    action: .ask(prompt: prompt, projectId: project.id),
                    important: true,
                    score: score
                ))
            }

            if let rise = bestRise {
                let title = metricTitle(rise.metric, project)
                let shareText = Format.percent(rise.share)
                let message = multiProject
                    ? String(localized: "\(project.name) 的\(title)涨了 \(shareText)，想不想查查从哪来的？", bundle: .module, comment: "Proactive cat bubble for a multi-project metric spike.")
                    : String(localized: "\(title)涨了 \(shareText)，想不想查查从哪来的？", bundle: .module, comment: "Proactive cat bubble for a metric spike.")
                let prompt = String(localized: "\(title)涨了 \(shareText)，帮我查查这波是从哪来的", bundle: .module, comment: "Question sent to Ask when tapping a proactive rise bubble.")
                var score = 68.0 + min(rise.share * 15, 10)
                if context.surface == .money, rise.isRevenue { score += 10 }
                if context.openProjectId == project.id { score += 8 }
                items.append(CatNudge(
                    dedupeKey: "metricRise|\(project.id.uuidString)|\(rise.metric.id)|\(dayKey)",
                    kind: .metricRise,
                    mood: .glad,
                    message: message,
                    cta: String(localized: "去查查", bundle: .module, comment: "Short CTA on a proactive cat bubble to investigate an anomaly."),
                    action: .ask(prompt: prompt, projectId: project.id),
                    important: false,
                    score: score
                ))
            }
        }

        // 2. Recent low-rating reviews (1–2★ in the last 7 days).
        for project in scopedProjects {
            let low = (context.cache.reviews[project.id] ?? [])
                .filter { $0.rating <= 2 && context.now.timeIntervalSince($0.createdAt) < 7 * 86_400 }
                .sorted { $0.createdAt > $1.createdAt }
            guard let newest = low.first else { continue }
            let unseen = low.contains { !context.cache.seenReviews.contains($0.id) }
            let countText = Format.number(low.count)
            let message: String = if low.count == 1 {
                if multiProject {
                    String(localized: "\(project.name) 刚来一条 \(Format.number(newest.rating)) 星差评，要不要我先帮你看看？", bundle: .module, comment: "Proactive cat bubble for a single recent low-star review on one of several projects.")
                } else {
                    String(localized: "刚来一条 \(Format.number(newest.rating)) 星差评，要不要我先帮你看看？", bundle: .module, comment: "Proactive cat bubble for a single recent low-star review.")
                }
            } else {
                if multiProject {
                    String(localized: "\(project.name) 这周有 \(countText) 条差评，要不要我帮你理一理？", bundle: .module, comment: "Proactive cat bubble for several recent low-star reviews on one of several projects.")
                } else {
                    String(localized: "这周有 \(countText) 条差评，要不要我帮你理一理？", bundle: .module, comment: "Proactive cat bubble for several recent low-star reviews.")
                }
            }
            let prompt = String(localized: "这周那 \(countText) 条差评都在说什么？顺便帮我起草回复建议", bundle: .module, comment: "Question sent to Ask when tapping a proactive low-review bubble.")
            var score = unseen ? 90.0 : 78.0
            if context.surface == .store { score += 16 }
            if context.openProjectId == project.id { score += 10 }
            items.append(CatNudge(
                dedupeKey: "lowReviews|\(project.id.uuidString)|\(newest.id)",
                kind: .lowReviews,
                mood: .concerned,
                message: message,
                cta: String(localized: "去看看", bundle: .module, comment: "Short CTA on a proactive cat bubble to inspect reviews or messages."),
                action: .ask(prompt: prompt, projectId: project.id),
                important: true,
                score: score
            ))
        }

        // 3. Personal ToDos: Linear unread inbox & GitHub PR review requests.
        if context.openProjectId == nil {
            for todo in context.todos where !todo.isDone {
                guard case .number(let numberId, let connectionId) = todo.kind else { continue }
                if numberId == LinearConnector.unreadInbox {
                    let message = String(localized: "想不想我帮你看看未读的 Linear 消息是什么？", bundle: .module, comment: "Proactive cat bubble asking whether to check unread Linear messages.")
                    let prompt = String(localized: "帮我看看 Linear 里未读和最近分配给我的任务，按紧急程度理一理", bundle: .module, comment: "Question sent to Ask when tapping the proactive Linear unread bubble.")
                    var score = todo.new > 0 ? 86.0 : 74.0
                    if context.surface == .today { score += 8 }
                    items.append(CatNudge(
                        dedupeKey: "linearUnread|\(connectionId.uuidString)|\(todo.count)|\(dayKey)",
                        kind: .linearUnread,
                        mood: .curious,
                        message: message,
                        cta: String(localized: "帮我看", bundle: .module, comment: "Short CTA on a proactive cat bubble asking the cat to check inbox or PRs."),
                        action: .ask(prompt: prompt, projectId: nil),
                        important: todo.new > 0,
                        score: score
                    ))
                } else if numberId == GitHubConnector.reviewRequests {
                    let message = String(localized: "GitHub 有 \(todo.text) 个 PR 等你 review，要不要我先帮你过一遍？", bundle: .module, comment: "Proactive cat bubble for GitHub pull requests waiting for review.")
                    let prompt = String(localized: "帮我总结一下 GitHub 上等我 review 的 PR，看看哪些最急", bundle: .module, comment: "Question sent to Ask when tapping the proactive GitHub PR bubble.")
                    var score = todo.new > 0 ? 82.0 : 70.0
                    if context.surface == .today { score += 6 }
                    items.append(CatNudge(
                        dedupeKey: "githubReviews|\(connectionId.uuidString)|\(todo.count)|\(dayKey)",
                        kind: .githubReviews,
                        mood: .curious,
                        message: message,
                        cta: String(localized: "帮我看", bundle: .module, comment: "Short CTA on a proactive cat bubble asking the cat to check inbox or PRs."),
                        action: .ask(prompt: prompt, projectId: nil),
                        important: todo.new > 0,
                        score: score
                    ))
                }
            }
        }

        // 4. Daily first-open refresh nudge (when user has projects and hasn't refreshed today yet).
        if !context.projects.isEmpty {
            let refreshedToday = context.cache.lastRefresh.map { context.calendar.isDate($0, inSameDayAs: context.now) } ?? false
            if !refreshedToday {
                let hour = context.calendar.component(.hour, from: context.now)
                let message: String = if (5..<11).contains(hour) {
                    String(localized: "早呀，今天还没嗅过数据，要不要先刷一遍？", bundle: .module, comment: "Morning proactive cat bubble offering the first refresh of the day.")
                } else {
                    String(localized: "今天还没嗅过数据，要不要先刷一遍看看？", bundle: .module, comment: "Daytime proactive cat bubble offering the first refresh of the day.")
                }
                items.append(CatNudge(
                    dedupeKey: "dailyRefresh|\(dayKey)",
                    kind: .dailyRefresh,
                    mood: .curious,
                    message: message,
                    cta: String(localized: "刷一遍", bundle: .module, comment: "Short CTA on a proactive cat bubble to trigger a refresh."),
                    action: .refresh,
                    important: false,
                    score: 64.0
                ))
            }
        }

        // 5. Gentle late-night check-in (23:00–04:59) when user has projects.
        if !context.projects.isEmpty {
            let hour = context.calendar.component(.hour, from: context.now)
            if hour >= 23 || hour < 5 {
                let message = String(localized: "这么晚还在看数呀，要不要我帮你总结一句今天的重点？", bundle: .module, comment: "Warm late-night proactive cat bubble offering a quick summary.")
                let prompt = String(localized: "用三句话帮我总结一下今天所有项目的重点，看完好早点休息", bundle: .module, comment: "Question sent to Ask when tapping the late-night summary bubble.")
                items.append(CatNudge(
                    dedupeKey: "lateNight|\(dayKey)",
                    kind: .lateNight,
                    mood: .warm,
                    message: message,
                    cta: String(localized: "总结一下", bundle: .module, comment: "Short CTA on the late-night proactive cat bubble."),
                    action: .ask(prompt: prompt, projectId: context.openProjectId),
                    important: false,
                    score: 52.0
                ))
            }
        }

        if context.frequency == .importantOnly {
            items = items.filter(\.important)
        }

        return items.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.dedupeKey < rhs.dedupeKey
        }
    }

    private static func dayStamp(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
