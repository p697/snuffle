import Foundation

/// A proactive contextual question the cat offers from behind the refresh button, computed entirely on-device from
/// cached numbers, unseen low reviews and new work items (zero network, zero model cost).
public struct CatNudge: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case revenueDrop = "revenue_drop"
        case metricDrop = "metric_drop"
        case lowReviews = "low_reviews"
        case linearUnread = "linear_unread"
        case githubReviews = "github_reviews"
        case metricRise = "metric_rise"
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
        /// Warm companion check-in: tapping acknowledges gently without pulling the person into Ask.
        case acknowledge
    }

    /// Stable key used for per-topic cooldown deduplication so the same topic never nags repeatedly.
    public var dedupeKey: String
    public var kind: Kind
    public var mood: Mood
    /// Short, playful cat-persona message shown in the bubble above the refresh button.
    public var message: String
    /// Short button label inside the bubble (e.g. "去查查", "去看看").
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

/// On-device signal engine that scores only high-value proactive nudges from the last refresh, unseen bad reviews and
/// new pending work items. Stays quiet when nothing genuinely noteworthy changed.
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
        /// Rotating index so warm late-night care lines vary naturally across nights.
        public var lateNightIndex: Int

        public init(
            surface: Surface,
            openProjectId: UUID? = nil,
            projects: [Project],
            todos: [ToDo],
            cache: RefreshCache,
            now: Date = Date(),
            calendar: Calendar = .current,
            frequency: AppSettings.CatNudgeFrequency = .natural,
            lateNightIndex: Int = 0
        ) {
            self.surface = surface
            self.openProjectId = openProjectId
            self.projects = projects
            self.todos = todos
            self.cache = cache
            self.now = now
            self.calendar = calendar
            self.frequency = frequency
            self.lateNightIndex = lateNightIndex
        }
    }

    /// Proactive nudges use stricter thresholds than passive Ask suggestions so only standout shifts interrupt.
    public static let dropShare = 0.25
    public static let dropAmount = 15.0
    public static let riseShare = 0.40
    public static let riseAmount = 20.0
    /// Only fresh low-star reviews within the last 3 days trigger a proactive peek.
    public static let freshReviewWindow: TimeInterval = 3 * 86_400
    /// Unread/pending backlog count needed to nudge when no newly arrived delta is known.
    public static let backlogThreshold = 3

    private static let compared: Set<Metric.Reference?> = [.previousPeriod, .sameTimeYesterday]
    private static let revenueMetrics: Set<Metric> = [.revenue, .revenueWeek, .revenueMonth, .revenueLast28Days, .mrr]
    /// Only headline business & growth metrics can trigger a proactive bubble.
    private static let coreMetrics: Set<Metric> = revenueMetrics.union([
        .newUsers, .newWeek, .activeToday, .activeWeek, .orders, .ordersWeek
    ])

    /// Returns the highest-scoring eligible nudge, or `nil` if frequency is off, nothing notable happened, or every
    /// candidate is within its cooldown window.
    public static func best(
        for context: Context,
        cooldownKeys: Set<String> = [],
        metricTitle: (Metric, Project) -> String = { metric, _ in metric.title }
    ) -> CatNudge? {
        candidates(for: context, metricTitle: metricTitle)
            .first { !cooldownKeys.contains($0.dedupeKey) }
    }

    /// Ranked high-signal candidate nudges for `context`, highest score first.
    public static func candidates(
        for context: Context,
        metricTitle: (Metric, Project) -> String = { metric, _ in metric.title }
    ) -> [CatNudge] {
        guard context.frequency != .off else { return [] }

        let scopedProjects: [Project] = if let open = context.openProjectId,
            let found = context.projects.first(where: { $0.id == open }) {
            [found]
        } else {
            context.projects
        }
        let multiProject = context.projects.count > 1 && context.openProjectId == nil

        var items: [CatNudge] = []

        // 1. Headline metric anomalies (significant drops & standout spikes only).
        for project in scopedProjects {
            guard let snapshot = context.cache.snapshots[project.id] else { continue }
            var bestDrop: (metric: Metric, share: Double, isRevenue: Bool)?
            var bestRise: (metric: Metric, share: Double, isRevenue: Bool)?

            for (metric, value) in snapshot.values
            where coreMetrics.contains(metric) && compared.contains(metric.reference) && metric.isAvailable(in: project) {
                guard let previous = snapshot.previous[metric], previous > 0 else { continue }
                let delta = abs(value - previous)
                let share = delta / previous
                let isRevenue = revenueMetrics.contains(metric)
                if value < previous {
                    guard share >= dropShare, delta >= dropAmount else { continue }
                    let weighted = share + (isRevenue ? 0.15 : 0)
                    let currentBest = bestDrop.map { $0.share + ($0.isRevenue ? 0.15 : 0) } ?? -1
                    if weighted > currentBest {
                        bestDrop = (metric, share, isRevenue)
                    }
                } else {
                    guard share >= riseShare, delta >= riseAmount else { continue }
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
                var score = (drop.isRevenue ? 98.0 : 86.0) + min(drop.share * 20, 12)
                if context.surface == .money, drop.isRevenue { score += 14 }
                if context.openProjectId == project.id { score += 10 }
                items.append(CatNudge(
                    // Keyed by project + metric (without day stamp) so an ongoing 7d drop respects full 48h cooldown.
                    dedupeKey: "\(drop.isRevenue ? "revenueDrop" : "metricDrop")|\(project.id.uuidString)|\(drop.metric.id)",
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
                var score = 70.0 + min(rise.share * 15, 10)
                if context.surface == .money, rise.isRevenue { score += 10 }
                if context.openProjectId == project.id { score += 8 }
                items.append(CatNudge(
                    dedupeKey: "metricRise|\(project.id.uuidString)|\(rise.metric.id)",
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

        // 2. Fresh, unseen, unanswered low-rating reviews (1–2★ within last 3 days).
        for project in scopedProjects {
            let low = (context.cache.reviews[project.id] ?? [])
                .filter { review in
                    review.rating <= 2
                        && review.reply == nil
                        && !context.cache.seenReviews.contains(review.id)
                        && !context.cache.setAside.contains(review.id)
                        && context.now.timeIntervalSince(review.createdAt) < freshReviewWindow
                }
                .sorted { $0.createdAt > $1.createdAt }
            guard let newest = low.first else { continue }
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
            var score = 92.0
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

        // 3. Personal ToDos: only newly arrived items or a meaningful backlog (never nagging a single stale unread).
        if context.openProjectId == nil {
            for todo in context.todos where !todo.isDone {
                guard case .number(let numberId, let connectionId) = todo.kind else { continue }
                let qualifies = todo.new > 0 || todo.count >= backlogThreshold
                guard qualifies else { continue }

                if numberId == LinearConnector.unreadInbox {
                    let message = String(localized: "想不想我帮你看看未读的 Linear 消息是什么？", bundle: .module, comment: "Proactive cat bubble asking whether to check unread Linear messages.")
                    let prompt = String(localized: "帮我看看 Linear 里未读和最近分配给我的任务，按紧急程度理一理", bundle: .module, comment: "Question sent to Ask when tapping the proactive Linear unread bubble.")
                    var score = todo.new > 0 ? 86.0 : 72.0
                    if context.surface == .today { score += 6 }
                    items.append(CatNudge(
                        dedupeKey: "linearUnread|\(connectionId.uuidString)|\(todo.count)",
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
                    var score = todo.new > 0 ? 82.0 : 68.0
                    if context.surface == .today { score += 5 }
                    items.append(CatNudge(
                        dedupeKey: "githubReviews|\(connectionId.uuidString)|\(todo.count)",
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

        // 4. Warm after-midnight care check-in (00:00–03:59 local time). Rotates soft, non-preachy cat lines;
        // coordinator applies an organic 3–5 day variable cooldown so it feels spontaneous rather than clockwork.
        if !context.projects.isEmpty {
            let hour = context.calendar.component(.hour, from: context.now)
            if (0..<4).contains(hour) {
                let copy = lateNightCopy(at: context.lateNightIndex)
                items.append(CatNudge(
                    dedupeKey: "lateNight",
                    kind: .lateNight,
                    mood: .warm,
                    message: copy.message,
                    cta: copy.cta,
                    action: .acknowledge,
                    important: false,
                    score: 50.0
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

    /// Warm, zero-preachiness late-night lines written from the cat's perspective.
    public static let lateNightVariantCount = 4

    private static func lateNightCopy(at index: Int) -> (message: String, cta: String) {
        let slot = ((index % lateNightVariantCount) + lateNightVariantCount) % lateNightVariantCount
        switch slot {
        case 0:
            return (
                String(localized: "夜深啦，我先打个盹，你也别太累着呀", bundle: .module, comment: "Warm, gentle after-midnight cat bubble wishing the person not to overwork."),
                String(localized: "晚安", bundle: .module, comment: "Warm short reply button on a late-night cat care bubble.")
            )
        case 1:
            return (
                String(localized: "过零点啦，今天辛苦了，早点歇着吧", bundle: .module, comment: "Warm after-midnight cat bubble appreciating the person's day and gently nudging rest."),
                String(localized: "知道啦", bundle: .module, comment: "Friendly short acknowledgement button on a late-night cat care bubble.")
            )
        case 2:
            return (
                String(localized: "灯还亮着呢，我陪你一会儿，看完就早点睡吧", bundle: .module, comment: "Warm after-midnight cat bubble offering quiet company without rushing."),
                String(localized: "好呀", bundle: .module, comment: "Gentle short reply button on a late-night cat care bubble.")
            )
        default:
            return (
                String(localized: "忙到现在辛苦啦，数据明早再嗅也来得及", bundle: .module, comment: "Warm after-midnight cat bubble reassuring that numbers can wait until morning."),
                String(localized: "晚安", bundle: .module, comment: "Warm short reply button on a late-night cat care bubble.")
            )
        }
    }
}
