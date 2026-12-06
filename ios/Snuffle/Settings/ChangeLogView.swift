import SnuffleKit
import SwiftUI

/// 设置 › 改动记录: every change to how the app looks and is arranged, by the person or by 问问, newest first. Each
/// field goes back on its own, while it is still as the change left it.
struct ChangeLogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                PageTitle(title: String(localized: "改动记录"), subtitle: String(localized: "你和问问改过的设置，每一项都能撤销。"))
                let entries = model.changes
                if entries.isEmpty {
                    Text("还没有改动。也可以让问问改，比如「主题换成深色」。")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 4)
                } else {
                    // Read once for every row: what each field is now decides whether it can go back.
                    let now = model.arrangement()
                    ForEach(entries) { entry in ChangeLogEntryView(entry: entry, now: now) }
                }
            }
            .padding(16)
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("changeLog")
    }
}

private struct ChangeLogEntryView: View {
    var entry: ChangeLog.Entry
    var now: AppState
    @Environment(AppModel.self) private var model

    var body: some View {
        let lines = AppEditText.lines(entry.edit, in: now)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RowIcon(symbol: AppEditText.symbol(entry.edit.part))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: AppEditText.title(entry.edit, in: now)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(verbatim: by + " · " + Format.moment(entry.at)).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                }
                Spacer(minLength: 8)
            }
            if let summary = entry.summary, !summary.isEmpty {
                Text(verbatim: summary).font(.system(size: 13)).foregroundStyle(Palette.ink2).padding(.leading, 42)
            }
            if entry.edit.part == .counting {
                // A counting reads as several lines but goes back whole.
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in ChangeLine(line: line) }
                    undoButton(keys: entry.edit.fields.map(\.key))
                }
                .padding(.leading, 42)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(zip(entry.edit.fields, lines).enumerated()), id: \.offset) { _, pair in
                        HStack(alignment: .center, spacing: 8) {
                            ChangeLine(line: pair.1, faded: entry.undone.contains(pair.0.key))
                            Spacer(minLength: 4)
                            undoButton(keys: [pair.0.key])
                        }
                    }
                }
                .padding(.leading, 42)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("changeLogEntry")
    }

    private var by: String { entry.source == .ask ? String(localized: "问问") : String(localized: "你") }

    /// 撤销 while the fields are as the change left them; 已撤销 once taken back; nothing when changed again since.
    @ViewBuilder
    private func undoButton(keys: [String]) -> some View {
        if keys.allSatisfy(entry.undone.contains) {
            Text("已撤销").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.mute)
        } else if keys.allSatisfy({ AppActions.canUndo(entry.edit, key: $0, in: now) }) {
            Button("撤销") {
                withAnimation(.snappy) {
                    if !model.undo(entry.edit, keys: Set(keys), entry: entry.id).isEmpty {
                        Analytics.changeUndone(entry.edit.part, by: entry.source)
                    }
                }
            }
            .font(.system(size: 13, weight: .heavy))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Palette.pill, in: Capsule())
            .buttonStyle(.plain)
            .accessibilityIdentifier("changeLogUndo")
        } else {
            Text("之后又改过").font(.system(size: 12)).foregroundStyle(Palette.mute)
        }
    }
}

/// A field from what it was to what it became.
private struct ChangeLine: View {
    var line: AskChange.Line
    var faded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: line.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let before = line.before {
                    Text(verbatim: before).foregroundStyle(Palette.mute).strikethrough(line.after != nil, color: Palette.mute)
                    if line.after != nil { Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.mute) }
                }
                if let after = line.after { Text(verbatim: after).foregroundStyle(faded ? Palette.mute : Palette.ink) }
            }
            .font(.system(size: 13))
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
