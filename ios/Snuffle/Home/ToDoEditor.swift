import SnuffleKit
import SwiftUI

/// 编辑卡片 for 待你处理: the card as it will look, then what it holds (hold and drag to reorder, tap a name to rename,
/// − to take it off), what could go on it (+), and whether it leaves 总览 while nothing waits. Nothing is kept until 完成.
struct ToDoEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ToDoLayout
    @State private var dragging: String?
    @State private var renaming: ToDo?
    @State private var name = ""

    init(layout: ToDoLayout) {
        _draft = State(initialValue: layout)
    }

    var body: some View {
        let all = model.allToDos
        let (card, more) = draft.arrange(all)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !card.isEmpty {
                    ToDoCard(todos: card, preview: true)
                        .shadow(color: Palette.shadow.opacity(0.1), radius: 17, y: 12)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(String(localized: "卡片上"))
                        CardGroup {
                            ForEach(Array(card.enumerated()), id: \.element.id) { index, todo in
                                if index > 0 { RowDivider() }
                                onCard(todo, card: card, standard: all.first { $0.id == todo.id })
                            }
                        }
                    }
                }
                if !more.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(String(localized: "可以加"))
                        CardGroup {
                            ForEach(Array(more.enumerated()), id: \.element.id) { index, todo in
                                if index > 0 { RowDivider() }
                                addable(todo, card: card)
                            }
                        }
                    }
                }
                CardGroup {
                    Toggle("没事时收起", isOn: $draft.foldsWhenClear)
                        .toggleStyle(InkToggleStyle())
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("toDosFold")
                }
                Button {
                    model.feedback.select()
                    withAnimation(.snappy) { draft = ToDoLayout(hidden: draft.hidden, slot: draft.slot) }
                } label: {
                    Text("恢复默认")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.98, dim: 0.7))
            }
            .padding(16)
        }
        .scrollIndicators(.hidden)
        .background(Palette.paper.ignoresSafeArea())
        .alert("改名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(renaming.map(fullName) ?? "", text: $name)
            Button("取消", role: .cancel) { renaming = nil }
            Button("好") { rename(all) }
        }
    }

    private var header: some View {
        HStack {
            RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
            Spacer()
            VStack(spacing: 0) {
                Text("编辑卡片")
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                Text("待你处理")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
            }
            .lineLimit(1)
            Spacer()
            Button(action: save) {
                Text("完成")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Palette.ink, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(TactilePressStyle(scale: 0.95, dim: 0.85))
            .accessibilityIdentifier("saveToDos")
        }
    }

    /// A cell on the card: − takes it off, its name renames it, held it moves.
    private func onCard(_ todo: ToDo, card: [ToDo], standard: ToDo?) -> some View {
        HStack(spacing: 10) {
            Button {
                model.feedback.select()
                withAnimation(.snappy) { draft.show(todo, false, after: card) }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.controlIcon)
                    .foregroundStyle(Palette.bad)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, -7)
            .buttonStyle(TactilePressStyle(scale: 0.88, dim: 0.75))
            .accessibilityLabel(Text("从卡片上拿掉 \(fullName(todo))", comment: "VoiceOver: takes a cell, named with whose it is, off the waiting-for-you card."))
            Logos(connectors: todo.connectors, size: 26)
            Button {
                name = draft.names[todo.id] ?? ""
                renaming = standard ?? todo
            } label: {
                CellName(todo: todo)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("改名 \(fullName(todo))", comment: "VoiceOver: renames a cell of the waiting-for-you card."))
            Group {
                if todo.isDone {
                    Image(systemName: "checkmark").font(.rowIcon).foregroundStyle(Palette.up)
                } else {
                    Text(verbatim: todo.text).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                }
            }
            .foregroundStyle(Palette.ink2)
            .accessibilityHidden(true)
            Image(systemName: "line.3.horizontal")
                .font(.rowIcon)
                .foregroundStyle(Palette.faint)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .dragReorder(todo.id, dragging: $dragging) { dragged, target in move(dragged, to: target, in: card) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text("往前移")) { move(todo.id, by: -1, in: card) }
        .accessibilityAction(named: Text("往后移")) { move(todo.id, by: 1, in: card) }
        .accessibilityIdentifier("toDoRow-\(todo.id)")
    }

    /// One that could go on the card: a tap puts it at the end.
    private func addable(_ todo: ToDo, card: [ToDo]) -> some View {
        Button {
            model.feedback.select()
            withAnimation(.snappy) { draft.show(todo, true, after: card) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill")
                    .font(.controlIcon)
                    .foregroundStyle(Palette.up)
                    .frame(width: 30, height: 44)
                Logos(connectors: todo.connectors, size: 26)
                CellName(todo: todo)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.985, dim: 0.75))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("加到卡片上 \(fullName(todo))", comment: "VoiceOver: puts a cell, named with whose it is, on the waiting-for-you card."))
        .accessibilityIdentifier("toDoAdd-\(todo.id)")
    }

    private func fullName(_ todo: ToDo) -> String {
        [todo.title, todo.source].compactMap { $0 }.joined(separator: " ")
    }

    private func move(_ dragged: String, to target: String, in card: [ToDo]) {
        var cells = card
        guard let from = cells.firstIndex(where: { $0.id == dragged }), let to = cells.firstIndex(where: { $0.id == target }) else { return }
        cells.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        draft.reorder(cells)
    }

    private func move(_ id: String, by offset: Int, in card: [ToDo]) {
        var cells = card
        guard let index = cells.firstIndex(where: { $0.id == id }), cells.indices.contains(index + offset) else { return }
        cells.swapAt(index, index + offset)
        withAnimation(.snappy) { draft.reorder(cells) }
    }

    private func rename(_ all: [ToDo]) {
        defer { renaming = nil }
        guard let todo = renaming, let standard = all.first(where: { $0.id == todo.id }) else { return }
        draft.rename(todo, to: name, standard: standard.title)
    }

    private func save() {
        let draft = draft
        model.updateToDos { layout in
            // Where the card sits is 总览's to change; this page changes what it holds.
            layout.order = draft.order
            layout.shown = draft.shown
            layout.names = draft.names
            layout.foldsWhenClear = draft.foldsWhenClear
        }
        Analytics.toDosEdited(model.toDos.card, layout: model.toDoLayout)
        dismiss()
    }
}

/// A cell's name with whose it is, muted, as the card shows it.
private struct CellName: View {
    var todo: ToDo

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: todo.title)
                .font(.system(size: 16))
                .foregroundStyle(Palette.ink)
                .layoutPriority(1)
            if let source = todo.source {
                Text(verbatim: source)
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.mute)
            }
        }
        .lineLimit(1)
    }
}
