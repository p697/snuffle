import SnuffleKit
import SwiftUI

/// 待你处理 on 总览: what waits for the person across projects and connections on a plain card, each cell the service's
/// mark, how many and what. The cells share the card's width evenly (`columns(for:)`); a lone one is a single line.
/// The person decides what it holds, in what order and where it sits (`ToDoLayout`, 编辑卡片 in its menu); a cell
/// with nothing left is ticked in its place. Reviews open 商店; a
/// connection's number opens the service's own list (`ToDo.link`). `preview`: drawn in its editor, where cells do
/// nothing. While a refresh reads a cell's source (`reads`) a light sweeps across it; it stops as the cell lands.
struct ToDoCard: View {
    var todos: [ToDo]
    var reads = ToDoReads()
    var preview = false
    var inbox = false
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(RootSheets.self) private var sheets
    @Environment(\.openURL) private var openURL
    @Environment(\.accent) private var accent
    @Environment(\.adaptive) private var adaptive

    /// Cells a row for `count` cells: up to four in one row on wide single-column screens (iPhone Duo inner portrait,
    /// with 5–6 balanced into two rows of three), otherwise up to three (four as two rows of two).
    static func columns(for count: Int, wide: Bool = false) -> Int {
        if wide {
            switch count {
            case ...4: max(count, 1)
            case 5, 6: 3
            default: 4
            }
        } else {
            switch count {
            case ...3: max(count, 1)
            case 4: 2
            default: 3
            }
        }
    }

    var body: some View {
        let columns = Self.columns(for: todos.count, wide: !preview && adaptive.usesWideSingleColumn)
        let rows = stride(from: 0, to: todos.count, by: columns).map { Array(todos[$0..<min($0 + columns, todos.count)]) }
        VStack(alignment: .leading, spacing: 0) {
            if !inbox {
                Text("待你处理")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            if inbox {
                ForEach(Array(todos.enumerated()), id: \.element.id) { index, todo in
                    if index > 0 { RowDivider() }
                    line(todo)
                }
            } else if todos.count == 1, let todo = todos.first {
                line(todo)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { RowDivider() }
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(row.enumerated()), id: \.element.id) { column, todo in cell(todo, column: column) }
                        // A short last row keeps the columns where the full ones have them.
                        ForEach(row.count..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, inbox ? 2 : 14)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        // In the editor it shows what the card will hold; its cells lead nowhere there.
        .allowsHitTesting(!preview)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toDoCard")
    }

    private func cell(_ todo: ToDo, column: Int) -> some View {
        button(todo) {
            VStack(alignment: .leading, spacing: 2) {
                ToDoFigure(todo: todo, size: 30, reading: reads.contains(todo))
                    .frame(height: 34, alignment: .leading)
                caption(todo, size: 12)
            }
            .modifier(ReadingSweep(active: reads.contains(todo), column: column))
            .padding(.top, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The only cell, on one line across the card: a cell alone in the first of three columns leaves the card empty.
    private func line(_ todo: ToDo) -> some View {
        button(todo) {
            HStack(spacing: 10) {
                ToDoFigure(todo: todo, size: 34, reading: reads.contains(todo))
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    caption(todo, size: 14)
                    if let note = todo.staleNote {
                        Text(verbatim: " · ").font(.system(size: 14)).foregroundStyle(Palette.ink2)
                        StaleMark(text: note)
                    }
                }
                Spacer(minLength: 0)
                if opens(todo) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.mute)
                }
            }
            .modifier(ReadingSweep(active: reads.contains(todo), column: 0))
            .frame(minHeight: 40)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
    }

    private func caption(_ todo: ToDo, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: todo.title)
                .foregroundStyle(todo.isDone ? Palette.mute : Palette.ink2)
                .layoutPriority(1)
            if let source = todo.source {
                Text(verbatim: source).foregroundStyle(Palette.mute)
            }
        }
        .font(.system(size: size))
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ todo: ToDo, @ViewBuilder content: () -> some View) -> some View {
        Button {
            model?.feedback.tap()
            open(todo)
        } label: {
            content().contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.97, dim: 0.85))
        // A count that leads nowhere is still read in full, not dimmed as a disabled button would be.
        .allowsHitTesting(opens(todo))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(todo))
        .accessibilityValue(todo.staleNote ?? "")
        .accessibilityAddTraits(!preview && opens(todo) ? .isButton : [])
        .accessibilityIdentifier("todo-\(todo.id)")
    }

    /// Whether the cell leads somewhere: reviews are answered on 商店, a connection's number on its service.
    private func opens(_ todo: ToDo) -> Bool {
        switch todo.kind {
        case .reviews: true
        case .number: todo.link != nil
        }
    }

    private func open(_ todo: ToDo) {
        switch todo.kind {
        case .reviews(let project):
            if inbox { dismiss() }
            sheets.openReviewsToAnswer(of: project)
        case .number:
            guard let link = todo.link else { return }
            openURL(link)
        }
        Analytics.toDoOpened(todo)
    }

    private func label(_ todo: ToDo) -> String {
        let name = [todo.title, todo.source].compactMap { $0 }.joined(separator: " ")
        if todo.isDone { return String(localized: "\(name)，都处理完了", comment: "VoiceOver: a cell of the waiting-for-you card with nothing left, e.g. reviews to answer.") }
        if todo.new > 0 {
            return String(localized: "\(name) \(todo.text)，新来 \(todo.new) 个", comment: "VoiceOver: a cell of the waiting-for-you card: what waits, how many, and how many came in since the person last looked.")
        }
        return "\(name) \(todo.text)"
    }
}

/// The service's mark and how many, or a tick once none are left; what came in since the person last looked rides on
/// the number. A number that failed to read greys, with the clock of a stopped number (`StaleMark`). When its source
/// lands after a refresh read it, a number that did not change nods its last digit and a tick bounces, as a project
/// card's unchanged number does, so a cell that stayed the same still shows it was read.
private struct ToDoFigure: View {
    var todo: ToDo
    var size: CGFloat
    var reading: Bool
    @Environment(\.accent) private var accent
    /// What the cell read when its source started being read.
    @State private var readFrom: String?
    @State private var nudge = false
    @State private var landings = 0

    var body: some View {
        HStack(spacing: 7) {
            Logos(connectors: todo.connectors, size: size * 0.7)
            if todo.isDone {
                // Done: the card's aim is to empty, so no zero to read.
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.67, weight: .heavy))
                    .foregroundStyle(todo.failure == nil ? Palette.up : Palette.mute)
                    .symbolEffect(.bounce, value: landings)
            } else {
                Odometer(text: todo.text, size: NumberSize.fit(todo.text, base: size), color: todo.failure == nil ? Palette.ink : Palette.mute, nudge: nudge)
            }
            if todo.failure != nil {
                Image(systemName: "clock")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 2)
            } else if todo.new > 0, todo.new == todo.count {
                // All of them new: "9 +9" reads as 99, so a dot says it instead.
                Circle().fill(accent).frame(width: 7, height: 7)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 4)
                    .padding(.leading, -3)
            } else {
                DeltaChip(text: "+\(Format.number(todo.new))", visible: todo.new > 0, size: 10, collapses: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if reading { readFrom = todo.text } }
        .onChange(of: reading) { _, now in
            guard !now else { readFrom = todo.text; return }
            // A changed number rolls by itself; one that failed keeps its old number and greys instead.
            if readFrom == todo.text, todo.failure == nil {
                if todo.isDone { landings += 1 } else { nudge = true }
            }
            readFrom = nil
        }
        .task(id: nudge) {
            guard nudge, (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
            nudge = false
        }
    }
}

/// A light sweeping across a cell while its source is read: the cell dims in a soft band that crosses it left to right,
/// each column a beat after the one before, so one sweep seems to cross the row. The mask is always there, clear at
/// rest, so the number inside keeps its identity and rolls as it lands. With Reduce Motion the cell dims, still.
private struct ReadingSweep: ViewModifier {
    var active: Bool
    var column: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let period = 1.6

    func body(content: Content) -> some View {
        content.mask {
            TimelineView(.animation(paused: !active || reduceMotion)) { context in
                if active, !reduceMotion {
                    band(at: context.date)
                } else {
                    Color.black.opacity(active ? 0.4 : 1)
                }
            }
        }
    }

    private func band(at date: Date) -> LinearGradient {
        let turns = date.timeIntervalSinceReferenceDate / Self.period - Double(column) * 0.3
        // The band enters from beyond the left edge and leaves beyond the right, then a pause before the next.
        let center = -0.5 + (turns - turns.rounded(.down)) * 2.2
        return LinearGradient(
            colors: [.black, .black.opacity(0.22), .black],
            startPoint: UnitPoint(x: center - 0.45, y: 0.3), endPoint: UnitPoint(x: center + 0.45, y: 0.7)
        )
    }
}

/// The marks of the services something comes from, overlapping a little when there are two.
struct Logos: View {
    var connectors: [ConnectorID]
    var size: CGFloat

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(connectors, id: \.self) { PlatformLogo(platform: $0, size: size) }
        }
        .accessibilityHidden(true)
    }
}
