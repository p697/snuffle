import SnuffleKit
import SwiftUI

/// 待你处理, at the top of 总览: what waits for the person across projects and connections, one cell per kind
/// (`ToDos`). 总览 shows it only while something waits, so someone who reads only analytics never sees it and it goes
/// once everything is done; meanwhile a cell that is done shows ✓. One kind is a single row; more share a grid.
/// Reviews open 商店; a connection's number opens the service's own list (`NumberSpec.link`).
struct ToDoCard: View {
    var todos: [ToDo]
    @Environment(RootSheets.self) private var sheets
    @Environment(\.openURL) private var openURL

    var body: some View {
        if todos.count == 1 {
            row(todos[0])
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("待你处理")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: min(todos.count, 3)), spacing: 8) {
                    ForEach(todos) { cell($0) }
                }
            }
            .padding(14)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain)
        }
    }

    /// The only kind there is: its name, how many, and the way to them.
    private func row(_ todo: ToDo) -> some View {
        Button { open(todo) } label: {
            HStack(spacing: 12) {
                Logos(connectors: todo.connectors, size: 28)
                Text(verbatim: todo.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                DeltaChip(text: "+\(Format.number(todo.new))", visible: todo.new > 0, size: 11, collapses: true)
                Odometer(text: todo.text, size: 24)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 60)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!opens(todo))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(todo))
        .accessibilityAddTraits(opens(todo) ? .isButton : [])
        .accessibilityIdentifier("todo-\(todo.id)")
    }

    private func cell(_ todo: ToDo) -> some View {
        Button { open(todo) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Logos(connectors: todo.connectors, size: 18)
                    Spacer(minLength: 0)
                    DeltaChip(text: "+\(Format.number(todo.new))", visible: todo.new > 0, size: 10)
                }
                Group {
                    if todo.isDone {
                        // Done: the card's aim is to empty, so no zero to read.
                        Image(systemName: "checkmark")
                            .font(.system(size: 22, weight: .heavy))
                            .foregroundStyle(Palette.up)
                    } else {
                        Odometer(text: todo.text, size: NumberSize.fit(todo.text, base: 26))
                    }
                }
                .frame(height: 30, alignment: .leading)
                Text(verbatim: todo.title)
                    .font(.system(size: 12))
                    .foregroundStyle(todo.isDone ? Palette.faint : Palette.ink2)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.pill.opacity(todo.isDone ? 0.5 : 1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!opens(todo))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(todo))
        .accessibilityAddTraits(opens(todo) ? .isButton : [])
        .accessibilityIdentifier("todo-\(todo.id)")
    }

    /// Whether the cell leads somewhere: reviews are answered on 商店, a connection's number on its service.
    private func opens(_ todo: ToDo) -> Bool {
        switch todo.kind {
        case .reviews: true
        case .number(let id, _): Connectors.number(id)?.link != nil
        }
    }

    private func open(_ todo: ToDo) {
        switch todo.kind {
        case .reviews:
            sheets.openReviewsToAnswer()
        case .number(let id, _):
            guard let link = Connectors.number(id)?.link else { return }
            openURL(link)
        }
        Analytics.toDoOpened(todo)
    }

    private func label(_ todo: ToDo) -> String {
        if todo.isDone { return String(localized: "\(todo.title)，都处理完了", comment: "VoiceOver: a cell of the waiting-for-you card with nothing left, e.g. reviews to answer.") }
        if todo.new > 0 {
            return String(localized: "\(todo.title) \(todo.text)，新来 \(todo.new) 个", comment: "VoiceOver: a cell of the waiting-for-you card: what waits, how many, and how many came in since the person last looked.")
        }
        return "\(todo.title) \(todo.text)"
    }
}

/// The marks of the services something comes from, overlapping a little when there are two.
private struct Logos: View {
    var connectors: [ConnectorID]
    var size: CGFloat

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(connectors, id: \.self) { PlatformLogo(platform: $0, size: size) }
        }
        .accessibilityHidden(true)
    }
}
