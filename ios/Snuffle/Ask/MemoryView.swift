import SnuffleKit
import SwiftUI

/// Opened from the memory receipt under an answer. The same editor also lives in Ask settings.
struct MemoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptive) private var adaptive
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("问问记得的事").font(Typeface.title(32)).foregroundStyle(Palette.ink)
                        Spacer()
                        RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                    }
                    .padding(.leading, 4)
                    MemoryEditor(reader: reader)
                }
                .padding(16)
                // Keep one view identity across size classes so folding preserves text, scope and focus.
                .readableWidth(active: true)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Palette.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .presentationDetents(adaptive.isShortHeight || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .disableVerticalToolbarIfAvailable()
    }
}

/// One book. An edit stays in its row so the draft for a new note survives.
struct MemoryEditor: View {
    let reader: ScrollViewProxy
    @Environment(AskStore.self) private var ask
    @State private var editing: MemoryNote?
    @State private var clearing = false

    private var memory: MemoryStore { ask.memory }

    var body: some View {
        let scopes = memory.scopes
        VStack(alignment: .leading, spacing: 14) {
            MemoryField(reader: reader, scopes: scopes)
            if memory.notes.isEmpty {
                empty
            } else {
                CardGroup {
                    ForEach(Array(memory.notes.reversed().enumerated()), id: \.element.id) { index, note in
                        if index > 0 { RowDivider() }
                        if let editing, editing.id == note.id {
                            MemoryField(reader: reader, scopes: scopes, note: editing) { self.editing = nil }
                                .padding(.vertical, 8)
                        } else {
                            row(note, index: index, scopes: scopes)
                        }
                    }
                }
            }
            footer
        }
        .confirmationDialog(String(localized: "全部忘掉？"), isPresented: $clearing, titleVisibility: .visible) {
            Button("全部忘掉", role: .destructive) { withAnimation(.snappy) { memory.clear() } }
                .accessibilityIdentifier("memoryConfirmClear")
        } message: {
            Text("不能恢复")
        }
    }

    private func row(_ note: MemoryNote, index: Int, scopes: MemoryScopes) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Button { editing = note } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(note.text)
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 5) {
                            Text(scopes.label(for: note.projectId))
                            Text(verbatim: "·")
                            Text(Format.date(note.created))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        if let warning = scopes.warning(for: note) {
                            Text(warning).font(.system(size: 12)).foregroundStyle(Palette.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "pencil").font(.metaIcon).foregroundStyle(Palette.mute)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("编辑记忆"))
            .accessibilityIdentifier("memoryNote-\(index)")
            Button {
                withAnimation(.snappy) { memory.delete(note.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.metaIcon)
                    .foregroundStyle(Palette.mute)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("忘掉"))
            .accessibilityIdentifier("memoryDelete-\(index)")
        }
        .padding(.vertical, 8)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "brain").font(.system(size: 26, weight: .semibold)).foregroundStyle(Palette.faint)
            Text("在对话里说「记住…」，问问就会记下")
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Text("记忆保存在这台手机上。提问时，适用的记忆会随问题发给模型。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.mute)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            if !memory.notes.isEmpty {
                Button("全部忘掉") { clearing = true }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.bad)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("memoryClear")
            }
        }
        .padding(.horizontal, 8)
    }
}

private struct MemoryField: View {
    let reader: ScrollViewProxy
    let scopes: MemoryScopes
    let note: MemoryNote?
    let finish: () -> Void
    @Environment(AskStore.self) private var ask
    @FocusState private var focused: Bool
    @State private var text: String
    @State private var projectId: UUID?

    init(reader: ScrollViewProxy, scopes: MemoryScopes, note: MemoryNote? = nil, finish: @escaping () -> Void = {}) {
        self.reader = reader
        self.scopes = scopes
        self.note = note
        self.finish = finish
        _text = State(initialValue: note?.text ?? "")
        _projectId = State(initialValue: note?.projectId)
    }

    private var memory: MemoryStore { ask.memory }
    private var full: Bool { note == nil && memory.isFull }
    private var source: Data? {
        guard let kind = note?.basis?.kind, let projectId else { return nil }
        return scopes.counting.basis(for: kind, in: projectId)
    }
    private var id: String { note == nil ? "memoryField" : "memoryEditField" }
    private var issue: String? {
        if let note, memory.note(note.id) != note { return String(localized: "这条记忆已变更，请重新编辑。") }
        if let projectId, !scopes.allows(projectId) { return String(localized: "所选项目不可用") }
        if note?.basis != nil, source == nil {
            return String(localized: "请先连接这个项目的数据来源")
        }
        if memory.duplicates(text, projectId: projectId, excluding: note?.id) { return String(localized: "已经记住这件事了") }
        return nil
    }

    var body: some View {
        let warning = issue
        let clean = MemoryNote.clean(text)
        let confirm = projectId == note?.projectId ? note.flatMap { scopes.warning(for: $0) } : nil
        let changed = clean != note?.text || projectId != note?.projectId || confirm != nil
        let canSave = !clean.isEmpty && !full && changed && warning == nil
        VStack(alignment: .leading, spacing: 0) {
            TextField(full ? String(localized: "已经记满了，先删掉几件") : String(localized: "让问问记住…"), text: $text, axis: .vertical)
                .font(.system(size: 16))
                .foregroundStyle(Palette.ink)
                .lineLimit(1...4)
                .focused($focused)
                .frame(minHeight: 44)
                .padding(.trailing, 8)
                .disabled(full)
                .onSubmit(save)
                .onChange(of: text) { old, value in
                    let visible = value.prefix(MemoryNote.maxLength + 1)
                    if visible.contains(where: \.isNewline) {
                        text = MemoryNote.clean(String(visible))
                        if value == old + "\n" { save() }
                    } else if visible.count > MemoryNote.maxLength {
                        text = String(visible.prefix(MemoryNote.maxLength))
                    }
                }
                .accessibilityIdentifier(id)
            if let warning = warning ?? confirm {
                Text(warning)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("memoryWarning")
            }
            HStack(spacing: 10) {
                scopeMenu
                Spacer(minLength: 0)
                if note != nil {
                    Button("取消") { finish() }
                        .buttonStyle(TextButtonStyle())
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("memoryEditCancel")
                }
                Button(action: save) {
                    Image(systemName: note == nil ? "arrow.up" : "checkmark")
                        .font(.primaryIcon)
                        .foregroundStyle(Palette.card)
                        .frame(width: 36, height: 36)
                        .background(canSave ? Palette.ink : Palette.faint, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!canSave)
                .accessibilityLabel(note == nil ? Text("记住") : Text("保存"))
                .accessibilityIdentifier(note == nil ? "memoryAdd" : "memoryEditSave")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.line))
        .id(id)
        .onAppear { if note != nil { focused = true } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            // Reveal the whole editor, including its scope and buttons, without a second jump to the center.
            if focused { reader.scrollTo(id) }
        }
    }

    private var scopeMenu: some View {
        Menu {
            if note?.basis == nil {
                Toggle("全部项目", isOn: Binding(get: { projectId == nil }, set: { _ in projectId = nil }))
                    .accessibilityIdentifier("memoryScopeAll")
            }
            ForEach(scopes.choices, id: \.self) { id in
                Toggle(isOn: Binding(get: { projectId == id }, set: { _ in projectId = id })) {
                    Text(scopes.label(for: id))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                Text(scopes.label(for: projectId)).lineLimit(1)
                if !scopes.choices.isEmpty || projectId != nil {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(full || (scopes.choices.isEmpty && projectId == nil))
        .accessibilityIdentifier(note == nil ? "memoryScope" : "memoryEditScope")
    }

    private func save() {
        guard memory.save(text, projectId: projectId, replacing: note, confirmedSource: source) else { return }
        text = ""
        focused = false
        finish()
    }
}

/// One compact receipt per operation, including a correction, with its scope and a single conditional undo.
struct MemoryChangeRow: View {
    let change: MemoryChange
    @Environment(AskStore.self) private var ask

    var body: some View {
        let current = ask.memory.note(change.note.id)
        let kept = current == change.note
        let full = change.full == true
        let standing = change.saved == kept && !full
        let scopes = ask.memory.scopes
        let warning = kept ? scopes.warning(for: change.note) : nil
        HStack(spacing: 10) {
            Button { ask.memory.listShown = true } label: {
                HStack(spacing: 10) {
                    StateGlyph(kind: full || warning != nil ? .attention : standing ? .done : .undone)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.note.text)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(kept ? Palette.ink : Palette.mute)
                            .strikethrough(!kept && !full, color: Palette.mute)
                            .lineLimit(2)
                        HStack(spacing: 5) {
                            if warning == nil {
                                Text(status(standing: standing, current: current))
                                    .foregroundStyle(full ? Palette.warn : Palette.ink2)
                                    .layoutPriority(1)
                                if !full { Text(verbatim: "·") }
                            }
                            if !full { Text(scopes.label(for: change.note.projectId)).lineLimit(1) }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        if let warning {
                            Text(warning).font(.system(size: 12)).foregroundStyle(Palette.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("问问记得的事"))
            .accessibilityIdentifier("memoryChange")
            if standing, ask.memory.canUndo(change) {
                Button("撤销") { withAnimation(.snappy) { ask.memory.undo(change) } }
                    .buttonStyle(TextButtonStyle())
                    .accessibilityIdentifier("memoryUndo")
            }
        }
        .stripSurface()
    }

    private func status(standing: Bool, current: MemoryNote?) -> String {
        if change.full == true { return String(localized: "已经记满了，先删掉几件") }
        if let previous = change.previous, current == previous { return String(localized: "已撤销") }
        if change.saved, current != nil, !standing { return String(localized: "后来改过了") }
        if change.previous != nil, standing { return String(localized: "改好了") }
        return switch (change.saved, standing) {
        case (true, true): String(localized: "记住了")
        case (true, false): String(localized: "已忘掉")
        case (false, true): String(localized: "忘掉了")
        case (false, false): String(localized: "又记得了")
        }
    }
}
