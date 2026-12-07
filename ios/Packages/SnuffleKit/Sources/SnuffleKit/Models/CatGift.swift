import Foundation

/// Good news the cat brings back when it has been petted long enough (holding the refresh button): one at a time,
/// best first, from the numbers already on the phone. Bad news is never a gift.
public struct CatGift: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        /// Total users went past this round number today.
        case milestone(Int)
        /// Today's only order so far, and what it brought in.
        case firstOrder(Double)
        /// Today's orders and revenue.
        case orders(Int, Double)
        /// A line of a five-star review written today.
        case review(String)
        /// New users today are this many ahead of the same time yesterday.
        case ahead(Int)

        /// The kind's name for analytics.
        public var name: String {
            switch self {
            case .milestone: "milestone"
            case .firstOrder, .orders: "orders"
            case .review: "review"
            case .ahead: "ahead"
            }
        }
    }

    public var kind: Kind
    public var projectId: UUID
    /// The same for the same news, so each is brought once; another sale or a new review is new news.
    public var id: String

    /// Today's gifts across `projects`, best first: milestones, then orders, then five-star reviews, then new users
    /// ahead of yesterday. Within a kind, the bigger one first.
    public static func today(projects: [Project], snapshots: [UUID: ProjectSnapshot], reviews: [UUID: [Review]], now: Date = .now) -> [CatGift] {
        var milestones: [(CatGift, Double)] = [], orders: [(CatGift, Double)] = [], fives: [(CatGift, Double)] = [], ahead: [(CatGift, Double)] = []
        for project in projects {
            let pid = project.id
            let snapshot = snapshots[pid].flatMap { now.timeIntervalSince($0.dayStart) < 86_400 ? $0 : nil }
            if let snapshot {
                if let total = snapshot[.totalUsers], let before = snapshot.previous[.totalUsers], let mark = milestone(from: before, to: total) {
                    milestones.append((CatGift(kind: .milestone(mark), projectId: pid, id: "milestone:\(pid):\(mark)"), Double(mark)))
                }
                if let count = snapshot[.orders].map({ Int($0.rounded()) }), count > 0, let revenue = snapshot[.revenue], revenue > 0 {
                    let kind: Kind = count == 1 ? .firstOrder(revenue) : .orders(count, revenue)
                    orders.append((CatGift(kind: kind, projectId: pid, id: "orders:\(pid):\(count)"), revenue))
                }
                if let users = snapshot[.newUsers], let yesterday = snapshot.previous[.newUsers] {
                    let lead = Int((users - yesterday).rounded())
                    if lead > 0 { ahead.append((CatGift(kind: .ahead(lead), projectId: pid, id: "ahead:\(pid)"), Double(lead))) }
                }
            }
            let since = snapshot?.dayStart ?? now.addingTimeInterval(-86_400)
            for review in reviews[pid] ?? [] where review.rating == 5 && review.createdAt >= since {
                guard let line = line(of: review) else { continue }
                fives.append((CatGift(kind: .review(line), projectId: pid, id: "review:\(review.id)"), review.createdAt.timeIntervalSince1970))
            }
        }
        return [milestones, orders, fives, ahead].flatMap { $0.sorted { $0.1 > $1.1 }.map(\.0) }
    }

    /// The largest of 100, 200, 500, 1,000, 2,000, 5,000… that `before` was under and `after` reached.
    static func milestone(from before: Double, to after: Double) -> Int? {
        guard after > before else { return nil }
        var best: Int?
        var scale = 100
        while Double(scale) <= after, scale <= 1_000_000_000 {
            for step in [1, 2, 5] {
                let mark = scale * step
                if before < Double(mark), Double(mark) <= after { best = mark }
            }
            scale *= 10
        }
        return best
    }

    /// The review's title, else its first sentence, cut to fit a small card.
    static func line(of review: Review) -> String? {
        let title = review.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var text = title.isEmpty ? review.body.trimmingCharacters(in: .whitespacesAndNewlines) : title
        if let end = text.firstIndex(where: { ".!?。！？\n".contains($0) }), end > text.startIndex { text = String(text[..<end]) }
        guard !text.isEmpty else { return nil }
        return text.count > 22 ? String(text.prefix(21)) + "…" : text
    }
}
