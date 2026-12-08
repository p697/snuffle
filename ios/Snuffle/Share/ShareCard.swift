import SnuffleKit
import SwiftUI

/// What a share card (战报卡) is about. The day's or the week's numbers mirror the project's own card; the rest are
/// one piece of good news.
enum ShareMoment: Hashable {
    /// Nil is every project.
    case today(project: UUID?)
    case week(project: UUID?)
    /// Total users went past `mark`.
    case milestone(project: UUID, mark: Int)
    /// An award the cat brought (奖状).
    case award(Award)
    /// Today's orders so far.
    case sales(project: UUID)
    case order(Order)
    case review(Review)
    /// A question to 问问 and its whole answer, figures included.
    case answer(AskTurn)

    /// The moment's name for analytics.
    var name: String {
        switch self {
        case .today: "today"
        case .week: "week"
        case .milestone, .award: "milestone"
        case .sales: "sales"
        case .order: "order"
        case .review: "review"
        case .answer: "answer"
        }
    }

    /// The day's or week's numbers: the panel offers the period, the project and the style.
    var isNumbers: Bool {
        switch self {
        case .today, .week: true
        default: false
        }
    }

    /// Money is on it: the panel offers to show only how much it grew.
    var hasMoney: Bool {
        switch self {
        case .today, .week, .sales, .order: true
        case .award(let award): award.kind.isMoney
        default: false
        }
    }

    /// The moment for one of the cat's gifts.
    init(_ gift: CatGift) {
        switch gift.kind {
        case .milestone(let mark): self = .milestone(project: gift.projectId, mark: mark)
        case .firstOrder, .orders: self = .sales(project: gift.projectId)
        case .review: self = .today(project: gift.projectId)
        case .ahead: self = .today(project: gift.projectId)
        }
    }
}

/// Where the share panel was opened from, for analytics.
enum ShareEntry: String {
    /// The share button beside the refresh button after a refresh.
    case refresh
    /// 晒一晒 on a gift the cat brought.
    case gift
    /// A project card's menu.
    case card
    case order
    case review
    case answer
    /// The strip after a screenshot.
    case screenshot
    /// The milestone celebration.
    case milestone
}

struct ShareRequest: Identifiable, Equatable {
    let id = UUID()
    var moment: ShareMoment
    var entry: ShareEntry
}

enum SharePeriod: String, CaseIterable {
    case today, week
}

/// How a card lays out the day's numbers.
enum ShareStyle: String, CaseIterable {
    /// One project's headline number, big, with three beside it.
    case big
    /// A till receipt of every number.
    case receipt
    /// Several projects, a row each.
    case products
    /// How many times the person refreshed today: the last page of the day's cards.
    case refreshes
}

/// The card's paper: the app's accent, ink (drawn in dark mode) or white.
enum ShareBackground: String, CaseIterable {
    case accent, ink, paper
}

/// One number on a card: its name, its value and how it compares.
struct ShareNumber: Equatable {
    var title: String
    var value: String
    var change: Metric.ReferenceText?
}

enum ShareMood: Equatable {
    case up, flat, down
}

/// One project's numbers on a card.
struct ShareBoard: Equatable {
    var project: Project
    var hero: ShareNumber?
    var cells: [ShareNumber]
    var mood: ShareMood

    var isEmpty: Bool { hero == nil && cells.isEmpty }
}

/// Picks and words a card's numbers from what the phone already read.
enum ShareFigures {
    /// The week's numbers, in the order a card shows them.
    static let weekly: [Metric] = [.newWeek, .activeWeek, .revenueWeek, .ordersWeek, .mrr, .activeSubscriptions]
    static let cellCount = 3

    /// Worth showing off: numbers that are good news when they rise, never a rate held against a threshold, a count of
    /// reviews waiting, or people online.
    static func shareable(_ metric: Metric) -> Bool {
        metric.rise == .celebrate && metric.reference != .threshold
    }

    /// `project`'s numbers for `period` as its own card picks them (the week's: `weekly`), only those read. `masked`
    /// shows how much each grew instead of the number, and leaves out those with nothing to compare with.
    static func board(_ project: Project, layout: CardLayout, snapshot: ProjectSnapshot?, period: SharePeriod, masked: Bool) -> ShareBoard {
        guard let snapshot else { return ShareBoard(project: project, hero: nil, cells: [], mood: .flat) }
        let metrics: [Metric] = switch period {
        case .today: (layout.big + layout.rows.flatMap(\.self)).filter(shareable)
        case .week: weekly
        }
        let currency = project.revenueCurrency
        var numbers: [(Metric, ShareNumber)] = []
        for metric in metrics {
            guard let value = snapshot[metric] else { continue }
            let title = metric.title(in: project)
            if masked {
                guard let before = snapshot.previous[metric], let growth = growth(value, from: before) else { continue }
                numbers.append((metric, ShareNumber(title: title, value: growth, change: nil)))
            } else {
                numbers.append((metric, ShareNumber(title: title, value: metric.text(value, currency: currency), change: metric.reference(in: snapshot, compact: true))))
            }
        }
        let hero = numbers.first
        return ShareBoard(project: project, hero: hero?.1, cells: numbers.dropFirst().prefix(cellCount).map(\.1),
                          mood: hero.map { mood(of: $0.0, in: snapshot) } ?? .flat)
    }

    /// "+20.7%", "−9.4%" or 持平: a number's growth standing in for the number, so it reads as one in the big face.
    static func growth(_ now: Double, from before: Double) -> String? {
        guard let change = Metric.change(now, from: before) else { return nil }
        let fraction = abs(now - before) / before
        switch change.tone {
        case .up: return "+" + Format.percent(fraction)
        case .down: return "−" + Format.percent(fraction)
        case .plain, .muted: return change.text
        }
    }

    /// Up when the headline number grew on what it is set against (or, with nothing to set it against, is above
    /// zero), down when it fell.
    static func mood(of metric: Metric, in snapshot: ProjectSnapshot) -> ShareMood {
        guard let now = snapshot[metric] else { return .flat }
        guard let before = snapshot.previous[metric] else { return now > 0 ? .up : .flat }
        return now > before ? .up : now < before ? .down : .flat
    }

    /// Whether any of `projects` has a week's number to show.
    static func hasWeek(_ projects: [Project], snapshots: [UUID: ProjectSnapshot]) -> Bool {
        projects.contains { project in weekly.contains { snapshots[project.id]?[$0] != nil } }
    }

    /// The styles for one project or for several, and for the day the refresh count once there is one.
    static func styles(several: Bool, period: SharePeriod, refreshes: Int) -> [ShareStyle] {
        (several ? [.products, .receipt] : [.big, .receipt]) + (period == .today && refreshes > 0 ? [.refreshes] : [])
    }
}

/// Everything a card draws, gathered on the main actor before it is drawn or rendered.
struct ShareContent: Equatable {
    enum Body: Equatable {
        /// One project's numbers, or several projects' (`style`).
        case numbers([ShareBoard], style: ShareStyle, period: SharePeriod)
        case refreshes(Int)
        case milestone(Project, mark: Int)
        /// An award: what it counts over its figure, or, masked, only what it counts.
        case award(Project, label: String?, value: String, words: Bool)
        /// Today's orders: the count and, unless masked, the money.
        case sales(Project, count: Int, revenue: String?)
        case order(Project, title: String, tag: String?, amount: String?)
        case review(Project, rating: Int, title: String?, body: String, place: String?)
        /// The whole answer, as long as it is: the card grows to fit it (`grows`).
        case answer(AskTurn)
    }

    var body: Body
    /// Today's refreshes and the time, at the foot.
    var refreshes: Int
    var date: Date
    /// What the app's cat wears today, so the card's cat matches it.
    var wear = CatWear()

    /// As tall as its content rather than 4:5: an answer is shared whole, however long.
    var grows: Bool {
        if case .answer = body { return true }
        return false
    }

    var mood: ShareMood {
        switch body {
        case .numbers(let boards, _, _):
            if boards.contains(where: { $0.mood == .up }) { return .up }
            return boards.allSatisfy { $0.mood == .down } && !boards.isEmpty ? .down : .flat
        case .refreshes(let count): return count > 0 ? .up : .flat
        case .sales, .order, .milestone, .award, .review, .answer: return .up
        }
    }

    /// The projects drawn, for loading their icons first.
    var projects: [Project] {
        switch body {
        case .numbers(let boards, _, _): boards.map(\.project)
        case .milestone(let project, _), .award(let project, _, _, _), .sales(let project, _, _), .order(let project, _, _, _), .review(let project, _, _, _, _): [project]
        case .refreshes, .answer: []
        }
    }
}
