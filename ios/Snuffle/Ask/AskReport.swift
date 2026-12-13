import SnuffleKit
import SwiftUI

/// Local to the app session. A fold can recreate the whole transcript. Remember only the
/// most recent page of interactions and up to four figure choices per answer. A retry has
/// its own question id, even when it reuses the same row.
struct AskAnswerReading {
    struct Page {
        let question: UUID
        var expanded = false
        var selections: [String: AskChartSelection] = [:]
    }

    private var recent: [UUID: Page] = [:]
    private var order: [UUID] = []

    func page(_ question: UUID) -> Page {
        recent[question] ?? Page(question: question)
    }

    mutating func remember(_ page: Page) {
        order.removeAll { $0 == page.question }
        if order.count == AskTranscript.page { recent.removeValue(forKey: order.removeFirst()) }
        order.append(page.question)
        recent[page.question] = page
    }

    /// Reading as the reply streams keeps it open when the full answer lands.
    mutating func open(_ question: UUID) {
        var entry = page(question)
        guard !entry.expanded else { return }
        entry.expanded = true
        remember(entry)
    }
}

/// On short screens a wide report button can land under the floating arrow. Hide the arrow only
/// while the two hit areas overlap. Propagate a boolean at the crossing, never a scroll offset.
nonisolated struct AskReportOverlap: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }

    static func overlaps(button: CGSize, viewport: CGRect?, inset: CGFloat) -> Bool {
        guard let viewport else { return false }
        let center = CGPoint(x: viewport.midX, y: viewport.maxY - inset - 10 - 22)
        return CGRect(origin: .zero, size: button).insetBy(dx: -26, dy: -26).contains(center)
    }
}

extension EnvironmentValues {
    @Entry var askComposerInset: CGFloat = 0
}

extension AskTurn {
    /// Summaries are an explicit promise that the conclusion and its qualifications are in the opening.
    /// Keep the whole reply visible if it includes an action or a visibly incomplete result.
    @MainActor var reportSummary: String? {
        guard status == .done, let answer, let count = answer.summaryParagraphs,
              answer.choices.isEmpty, answer.reviews.isEmpty, answer.remember.isEmpty, answer.forget.isEmpty,
              memoryRejected != true, (memory ?? []).isEmpty, (changes ?? []).isEmpty, (offers ?? []).isEmpty, (tasks ?? []).isEmpty, needsPro == nil,
              steps.allSatisfy({ $0.done && $0.failure == nil && $0.visual?.partialLast != true }) else { return nil }
        return AskParagraphs.summary(answer.answer, paragraphs: count)
    }
}

/// A small progress update from a completed PostHog query. The count is the number of contiguous,
/// closed project days in the source chart. Never use guessed steps, model reasoning or a partial trend.
struct AskProgress: Equatable {
    let started: Date
    let received: Date
    let days: Int

    static func read(_ turn: AskTurn, now: Date) -> Self? {
        guard turn.isRunning, turn.fromTask != true, turn.steps.count >= 2, let received = turn.steps.last?.readAt,
              now.timeIntervalSince(turn.askedAt) >= 5.5 else { return nil }
        let external = turn.steps.filter { $0.own != true && !$0.searching }
        guard external.count >= 2, external.allSatisfy({ step in
            guard let read = step.readAt else { return false }
            return step.done && step.failure == nil && step.visual?.partialLast != true
                && read >= turn.askedAt && (0...180).contains(now.timeIntervalSince(read))
        }),
              let step = external.first(where: { $0.source == .posthog && $0.visual?.kind == .trend }),
              step.projectId != nil, step.name?.isEmpty == false, step.query?.isEmpty == false,
              let read = step.readAt, let chart = step.visual, (3...92).contains(chart.points.count),
              !chart.money || chart.currency?.count == 3,
              let label = chart.points.first?.label, let first = InsightResult.day(label) else { return nil }
        for (i, point) in chart.points.enumerated() {
            let day = first.addingTimeInterval(Double(i) * 86_400)
            guard point.value.isFinite, day < read, day.formatted(.iso8601.year().month().day()) == point.label else { return nil }
        }
        return Self(started: turn.askedAt, received: received, days: chart.points.count)
    }

    var message: String {
        String(localized: "查到了 \(Format.number(days)) 天的走势", comment: "A completed trend while the cat prepares a longer answer. The number is at least three.")
    }
}
