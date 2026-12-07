import Foundation

/// Questions worth asking, picked by rules from the last refresh (no model call, nothing read again): the numbers
/// that moved most against what they are set against, a week of low reviews, and across projects which to look at.
public enum AskSuggestions {
    public struct Suggestion: Hashable, Sendable, Identifiable {
        /// The project it is about; nil for a question across projects.
        public var projectId: UUID?
        /// As shown next to the project's badge: "7 日新增为什么跌了 38%？".
        public var text: String
        /// The part of `text` to mark: "38%". `label` marks the same part.
        public var highlight: String?
        public var kind: Kind
        /// As a short tag under 问问's input: "7 日新增跌了 38%".
        public var label: String
        /// Moved far enough to ask why (`isAnomaly`), rather than only the most of what moved.
        public var notable = false

        public init(projectId: UUID?, text: String, highlight: String? = nil, kind: Kind, label: String, notable: Bool = false) {
            self.projectId = projectId
            self.text = text
            self.highlight = highlight
            self.kind = kind
            self.label = label
            self.notable = notable
        }

        public var id: String { (projectId?.uuidString ?? "all") + text }

        /// The question as sent: with the project's name when the question is asked about every project.
        public func question(in projects: [Project], scoped: Bool) -> String {
            guard !scoped, let project = projects.first(where: { $0.id == projectId }) else { return text }
            return String(localized: "\(project.name) \(text)", bundle: .module, comment: "A suggested question prefixed with the project it is about.")
        }
    }

    public enum Kind: String, Sendable { case drop, rise, reviews, compare, general }

    /// How far a number must move against what it is set against to ask why: by at least 10 (people or money), and by
    /// 20% down or 30% up. A fall is caught sooner: it may mean something broke, and it is what people want explained.
    public static let dropShare = 0.2
    public static let riseShare = 0.3
    public static let anomalyAmount = 10.0

    /// Whether `value` moved far enough from `previous` to offer "为什么？".
    public static func isAnomaly(_ value: Double, previous: Double) -> Bool {
        guard previous > 0, abs(value - previous) >= anomalyAmount else { return false }
        return abs(value - previous) / previous >= (value < previous ? dropShare : riseShare)
    }

    /// The question "为什么？" asks about a number on a project's card, which calls it `title`.
    public static func why(_ title: String, value: Double, previous: Double) -> Suggestion {
        let share = Format.percent(abs(value - previous) / previous)
        let falls = value < previous
        let text = falls
            ? String(localized: "\(title)为什么跌了 \(share)？", bundle: .module)
            : String(localized: "\(title)涨了 \(share)，从哪来的？", bundle: .module)
        let label = falls
            ? String(localized: "\(title)跌了 \(share)", bundle: .module, comment: "A short tag for a suggested question: a number that fell by this share.")
            : String(localized: "\(title)涨了 \(share)", bundle: .module, comment: "A short tag for a suggested question: a number that rose by this share.")
        return Suggestion(projectId: nil, text: text, highlight: share, kind: falls ? .drop : .rise, label: label,
                          notable: isAnomaly(value, previous: previous))
    }

    /// The "为什么？" a card shows among `metrics`, which it calls by `title`: beside the number that fell furthest
    /// against a comparable window and the one that rose furthest, the fall first. Numbers moving the same way mostly
    /// share a reason, so one question asks it; a fall and a rise are different questions.
    public static func why(among metrics: [Metric], in snapshot: ProjectSnapshot?, title: (Metric) -> String) -> [(metric: Metric, suggestion: Suggestion)] {
        guard let snapshot else { return [] }
        // The furthest move each way, keyed by whether it is a fall; the first on the card wins a tie.
        var furthest: [Bool: (metric: Metric, value: Double, previous: Double, share: Double)] = [:]
        for metric in metrics where compared.contains(metric.reference) {
            guard let value = snapshot.values[metric], let previous = snapshot.previous[metric], isAnomaly(value, previous: previous) else { continue }
            let share = abs(value - previous) / previous
            let falls = value < previous
            if share > furthest[falls]?.share ?? 0 { furthest[falls] = (metric, value, previous, share) }
        }
        return [true, false].compactMap { furthest[$0] }.map { move in
            var suggestion = why(title(move.metric), value: move.value, previous: move.previous)
            suggestion.projectId = snapshot.projectId
            return (move.metric, suggestion)
        }
    }

    /// Up to `limit` suggestions for `projects` (one project when the scope is one), most telling first. `name` is what
    /// a project's card calls a number.
    public static func make(projects: [Project], cache: RefreshCache, now: Date, limit: Int = 4,
                            name: (Metric, Project) -> String = { metric, _ in metric.title }) -> [Suggestion] {
        var moves: [(score: Double, suggestion: Suggestion)] = []
        var reviews: [(count: Int, suggestion: Suggestion)] = []
        for project in projects {
            if let snapshot = cache.snapshots[project.id] {
                for (metric, value) in snapshot.values where compared.contains(metric.reference) && metric.isAvailable(in: project) {
                    guard let previous = snapshot.previous[metric], previous > 0, abs(value - previous) >= anomalyAmount else { continue }
                    let share = abs(value - previous) / previous
                    guard share >= 0.1 else { continue }
                    var suggestion = why(name(metric, project), value: value, previous: previous)
                    suggestion.projectId = project.id
                    moves.append((share, suggestion))
                }
            }
            let low = (cache.reviews[project.id] ?? []).filter { $0.rating <= 2 && now.timeIntervalSince($0.createdAt) < 7 * 86_400 }
            if !low.isEmpty {
                let count = Format.number(low.count)
                let text = String(localized: "这周 \(count) 条差评在说什么？", bundle: .module)
                let label = String(localized: "\(count) 条差评", bundle: .module, comment: "A short tag for a suggested question about this week's low reviews.")
                reviews.append((low.count, Suggestion(projectId: project.id, text: text, highlight: count, kind: .reviews, label: label)))
            }
        }
        // The biggest drop and the biggest rise first, then low reviews, then the rest of the moves.
        let ranked = moves.sorted { $0.score > $1.score }.map(\.suggestion)
        var picked: [Suggestion] = []
        if let drop = ranked.first(where: { $0.kind == .drop }) { picked.append(drop) }
        if let rise = ranked.first(where: { $0.kind == .rise }) { picked.append(rise) }
        picked += reviews.sorted { $0.count > $1.count }.map(\.suggestion)
        picked += ranked.filter { !picked.contains($0) }
        // Never two about the same number of one project.
        var seen = Set<String>()
        picked = picked.filter { seen.insert(($0.projectId?.uuidString ?? "") + $0.kind.rawValue + ($0.highlight ?? "")).inserted }
        if projects.count > 1 {
            let compare = Suggestion(projectId: nil, text: String(localized: "这周哪个项目最值得看？", bundle: .module), kind: .compare,
                                     label: String(localized: "哪个项目最值得看", bundle: .module, comment: "A short tag for the suggested question which project to look at this week."))
            picked.insert(compare, at: min(picked.count, limit - 1))
        }
        if picked.count < limit, let project = projects.first {
            for (text, label) in general(project) where picked.count < limit {
                picked.append(Suggestion(projectId: projects.count == 1 ? project.id : nil, text: text, kind: .general, label: label))
            }
        }
        return Array(picked.prefix(limit))
    }

    private static let compared: Set<Metric.Reference?> = [.previousPeriod, .sameTimeYesterday]

    /// Questions any project with these sources can ask, each with its short tag.
    static func general(_ project: Project) -> [(text: String, label: String)] {
        var questions: [(text: String, label: String)] = []
        if project.posthog != nil {
            questions.append((String(localized: "最近 7 天和上周比怎么样？", bundle: .module),
                              String(localized: "和上周比怎么样", bundle: .module, comment: "A short tag for a suggested question.")))
            questions.append((String(localized: "新用户的留存怎么样？", bundle: .module),
                              String(localized: "新用户留存", bundle: .module, comment: "A short tag for a suggested question.")))
        }
        if project.revenueCat != nil || project.metrics.revenue != .none {
            questions.append((String(localized: "收入最近怎么样？", bundle: .module),
                              String(localized: "收入最近怎么样", bundle: .module, comment: "A short tag for a suggested question.")))
        }
        if project.hasStore {
            questions.append((String(localized: "最近的评论在说什么？", bundle: .module),
                              String(localized: "最近的评论", bundle: .module, comment: "A short tag for a suggested question.")))
        }
        return questions
    }
}
