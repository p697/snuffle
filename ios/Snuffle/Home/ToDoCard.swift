import SnuffleKit
import SwiftUI

/// 待你处理 on 总览: what waits for the person across projects and connections on a plain card, each cell the service's
/// mark, how many and what. The cells share the card's width evenly (`columns(for:)`); a lone one is a single line.
/// The person decides what it holds, in what order and where it sits (`ToDoLayout`, 编辑卡片 in its menu); a cell
/// with nothing left is ticked in its place. Reviews open 商店; a
/// connection's number opens the service's own list (`ToDo.link`). `preview`: drawn in its editor, where cells do
/// nothing.
struct ToDoCard: View {
    var todos: [ToDo]
    var preview = false
    @Environment(RootSheets.self) private var sheets
    @Environment(\.openURL) private var openURL
    @Environment(\.accent) private var accent

    /// Cells a row for `count` cells: as many as there are up to three, four as two rows of two, more three a row.
    static func columns(for count: Int) -> Int {
        switch count {
        case ...3: max(count, 1)
        case 4: 2
        default: 3
        }
    }

    var body: some View {
        let columns = Self.columns(for: todos.count)
        let rows = stride(from: 0, to: todos.count, by: columns).map { Array(todos[$0..<min($0 + columns, todos.count)]) }
        VStack(alignment: .leading, spacing: 0) {
            Text("待你处理")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            if todos.count == 1, let todo = todos.first {
                line(todo)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { RowDivider() }
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(row) { cell($0) }
                        // A short last row keeps the columns where the full ones have them.
                        ForEach(row.count..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        // In the editor it shows what the card will hold; its cells lead nowhere there.
        .allowsHitTesting(!preview)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toDoCard")
    }

    private func cell(_ todo: ToDo) -> some View {
        button(todo) {
            VStack(alignment: .leading, spacing: 2) {
                figure(todo, size: 30)
                    .frame(height: 34, alignment: .leading)
                caption(todo, size: 12)
            }
            .padding(.top, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The only cell, on one line across the card: a cell alone in the first of three columns leaves the card empty.
    private func line(_ todo: ToDo) -> some View {
        button(todo) {
            HStack(spacing: 10) {
                figure(todo, size: 34)
                caption(todo, size: 14)
                Spacer(minLength: 0)
                if opens(todo) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.mute)
                }
            }
            .frame(height: 40)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
    }

    /// The service's mark and how many, or a tick once none are left; what came in since the person last looked
    /// rides on the number.
    private func figure(_ todo: ToDo, size: CGFloat) -> some View {
        HStack(spacing: 7) {
            Logos(connectors: todo.connectors, size: size * 0.7)
            if todo.isDone {
                // Done: the card's aim is to empty, so no zero to read.
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.67, weight: .heavy))
                    .foregroundStyle(Palette.up)
            } else {
                Odometer(text: todo.text, size: NumberSize.fit(todo.text, base: size))
            }
            if todo.new > 0, todo.new == todo.count {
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
    }

    private func caption(_ todo: ToDo, size: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: todo.title)
                .foregroundStyle(todo.isDone ? Palette.mute : Palette.ink2)
                .layoutPriority(1)
            if let source = todo.source {
                Text(verbatim: source).foregroundStyle(Palette.mute)
            }
        }
        .font(.system(size: size))
        .lineLimit(1)
    }

    private func button(_ todo: ToDo, @ViewBuilder content: () -> some View) -> some View {
        Button { open(todo) } label: {
            content().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A count that leads nowhere is still read in full, not dimmed as a disabled button would be.
        .allowsHitTesting(opens(todo))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(todo))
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
