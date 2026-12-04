import SnuffleKit
import SwiftUI

/// 问问记得的事: every note 问问 keeps in mind, newest first, to add to, delete or clear. A sheet from 问问, or a page
/// pushed in 设置.
struct MemoryView: View {
    var pushed = false
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var clearing = false

    private var memory: MemoryStore { ask.memory }
    private var canAdd: Bool { !MemoryNote.clean(draft).isEmpty && !memory.isFull }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if pushed {
                    BackButton()
                    PageTitle(title: String(localized: "问问记得的事"), subtitle: nil)
                } else {
                    HStack {
                        Text("问问记得的事").font(Typeface.title(32)).foregroundStyle(Palette.ink)
                        Spacer()
                        RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                    }
                    .padding(.leading, 4)
                }
                field
                if memory.notes.isEmpty { empty } else { list }
                footer
            }
            .padding(16)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog(String(localized: "全部忘掉？"), isPresented: $clearing, titleVisibility: .visible) {
            Button("全部忘掉", role: .destructive) { withAnimation(.snappy) { memory.clear() } }
        } message: {
            Text("不能恢复")
        }
    }

    /// A note typed in: return keeps it, like the arrow.
    private var field: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(memory.isFull ? String(localized: "已经记满了，先删掉几件") : String(localized: "让问问记住…"), text: $draft, axis: .vertical)
                .font(.system(size: 16))
                .foregroundStyle(Palette.ink)
                .lineLimit(1...4)
                .padding(.vertical, 6)
                .disabled(memory.isFull)
                .onSubmit(add)
                .onChange(of: draft) { _, text in
                    if text.contains(where: \.isNewline) {
                        draft = text.filter { !$0.isNewline }
                        add()
                    } else if text.count > MemoryNote.maxLength {
                        draft = String(text.prefix(MemoryNote.maxLength))
                    }
                }
                .accessibilityIdentifier("memoryField")
            Button(action: add) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.card)
                    .frame(width: 32, height: 32)
                    .background(canAdd ? Palette.ink : Palette.faint, in: Circle())
            }
            .disabled(!canAdd)
            .accessibilityLabel(Text("记住"))
            .accessibilityIdentifier("memoryAdd")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.line))
    }

    private func add() {
        guard canAdd else { return }
        withAnimation(.snappy) {
            if memory.add(draft) { draft = "" }
        }
    }

    private var list: some View {
        CardGroup {
            ForEach(Array(memory.notes.reversed().enumerated()), id: \.element.id) { index, note in
                if index > 0 { RowDivider() }
                NoteRow(note: note, project: ask.project(note.projectId)) {
                    withAnimation(.snappy) { memory.delete(note.id) }
                }
                .accessibilityIdentifier("memoryNote-\(index)")
            }
        }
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
        .padding(.vertical, 28)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("只存在这台 iPhone 上，提问时和问题一起发给模型", systemImage: "iphone")
                .font(.system(size: 12))
                .foregroundStyle(Palette.mute)
                .padding(.horizontal, 6)
            if !memory.notes.isEmpty {
                Button("全部忘掉") { clearing = true }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.bad)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("memoryClear")
            }
        }
        .padding(.top, 4)
    }

    private struct NoteRow: View {
        var note: MemoryNote
        var project: Project?
        var delete: () -> Void

        var body: some View {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(note.text)
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        if let project {
                            Text(project.name)
                            Text(verbatim: "·")
                        }
                        Text(Format.date(note.created))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button(action: delete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.mute)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("忘掉"))
            }
            .padding(.vertical, 10)
        }
    }
}

/// A note 问问 kept or dropped while answering, under the answer: what happened, the note, and an undo while it holds.
/// The note is struck through whenever 问问 no longer keeps it.
struct MemoryChangeRow: View {
    var change: MemoryChange
    @Environment(AskStore.self) private var ask

    var body: some View {
        let kept = ask.memory.note(change.note.id) != nil
        let full = change.full == true
        // What 问问 did still stands: the note it kept is there, or the one it dropped is gone.
        let standing = change.saved == kept && !full
        HStack(spacing: 12) {
            Button { ask.memory.listShown = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "brain")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(standing || full ? Palette.ink : Palette.mute)
                        .frame(width: 28, height: 28)
                        .background(Palette.pill, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status(standing: standing))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Palette.ink2)
                        Text(change.note.text)
                            .font(.system(size: 14))
                            .foregroundStyle(kept ? Palette.ink : Palette.mute)
                            .strikethrough(!kept && !full, color: Palette.mute)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("问问记得的事"))
            if standing, change.saved || !ask.memory.isFull {
                Button("撤销") { withAnimation(.snappy) { ask.undo(change) } }
                    .font(.system(size: 13, weight: .semibold))
                    .buttonStyle(.bordered)
                    .tint(Palette.ink)
                    .accessibilityIdentifier("memoryUndo")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line))
        .accessibilityIdentifier("memoryChange")
    }

    private func status(standing: Bool) -> String {
        if change.full == true { return String(localized: "已经记满了，先删掉几件") }
        return switch (change.saved, standing) {
        case (true, true): String(localized: "记住了")
        case (true, false): String(localized: "已忘掉")
        case (false, true): String(localized: "忘掉了")
        case (false, false): String(localized: "又记得了")
        }
    }
}
