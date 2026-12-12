import SnuffleKit
import SwiftUI

/// The most recent page of open reports, local to this app session. Reading a live answer keeps it
/// open when the full answer lands, even if the transcript has changed panes in the meantime.
struct AskReportReading {
    private var opened: [UUID] = []

    func contains(_ question: UUID) -> Bool { opened.contains(question) }

    mutating func open(_ question: UUID) {
        guard !contains(question) else { return }
        if opened.count == AskTranscript.page { opened.removeFirst() }
        opened.append(question)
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
