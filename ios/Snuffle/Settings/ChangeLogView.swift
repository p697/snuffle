import SnuffleKit
import SwiftUI

/// 设置 › 改动记录: every change to how the app looks and is arranged, by the person or by 问问, by day, newest first.
/// Each field is drawn as it looks and goes back on its own, while it is still as the change left it; a counting goes
/// back whole.
struct ChangeLogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                BackButton()
                PageTitle(title: String(localized: "改动记录"))
                let entries = model.changes
                if entries.isEmpty {
                    VStack(spacing: 14) {
                        CatMark(size: 56)
                        Text("还没有改动。也可以让问问改，比如「主题换成深色」。")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.ink2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 120)
                } else {
                    // Read once for every row: what each field is now decides whether it can go back.
                    let now = model.arrangement()
                    ForEach(Self.days(entries), id: \.day) { group in
                        Text(verbatim: Self.title(group.day))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Palette.mute)
                            .padding(.leading, 4)
                            .padding(.top, 6)
                        ForEach(group.entries) { entry in ChangeLogEntryView(entry: entry, now: now) }
                    }
                }
            }
            .padding(16)
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .disableVerticalToolbarIfAvailable()
        .swipesBack()
        .accessibilityIdentifier("changeLog")
    }

    /// The entries by the day they were made, in their order.
    private static func days(_ entries: [ChangeLog.Entry]) -> [(day: Date, entries: [ChangeLog.Entry])] {
        let calendar = Calendar.current
        var days: [(day: Date, entries: [ChangeLog.Entry])] = []
        for entry in entries {
            let day = calendar.startOfDay(for: entry.at)
            if days.last?.day == day {
                days[days.count - 1].entries.append(entry)
            } else {
                days.append((day, [entry]))
            }
        }
        return days
    }

    private static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "今天") }
        if calendar.isDateInYesterday(day) { return String(localized: "昨天") }
        return Format.date(day)
    }
}

private struct ChangeLogEntryView: View {
    var entry: ChangeLog.Entry
    var now: AppState
    @Environment(AppModel.self) private var model

    var body: some View {
        let lines = AppEditText.lines(entry.edit, in: now)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Group {
                    if entry.source == .ask {
                        CatMark(size: 26)
                    } else {
                        Text("你")
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundStyle(Palette.ink2)
                            .frame(width: 26, height: 26)
                            .background(Palette.track, in: Circle())
                    }
                }
                .accessibilityLabel(by)
                Text(verbatim: AppEditText.title(entry.edit, in: now))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: Format.clock(entry.at)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.mute)
            }
            .frame(minHeight: 48)
            .padding(.trailing, 6)
            if let summary = entry.summary, !summary.isEmpty {
                // What 问问 meant by it, in its words: the fields below say only what moved.
                Text(verbatim: summary)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 36)
                    .padding(.trailing, 6)
                    .padding(.bottom, 8)
            }
            if entry.edit.part == .counting {
                // A counting reads as several lines but goes back whole.
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            if index > 0 { RowDivider() }
                            ChangeLine(line: line, faded: entry.isUndone).frame(minHeight: 44)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    undoButton(keys: entry.edit.fields.map(\.key))
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .insetSurface()
                .padding(.bottom, 10)
                .padding(.trailing, 6)
            } else {
                ForEach(Array(zip(entry.edit.fields, lines).enumerated()), id: \.offset) { _, pair in
                    RowDivider()
                    AppFieldRow(part: entry.edit.part, field: pair.0, line: pair.1, state: now, faded: entry.undone.contains(pair.0.key)) {
                        undoButton(keys: [pair.0.key])
                    }
                    .frame(minHeight: 52)
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("changeLogEntry")
    }

    private var by: Text { entry.source == .ask ? Text("问问") : Text("你") }

    /// 撤销 while the fields are as the change left them; 已撤销 once taken back; nothing to do when changed again since.
    @ViewBuilder
    private func undoButton(keys: [String]) -> some View {
        if keys.allSatisfy(entry.undone.contains) {
            HStack(spacing: 5) {
                StateGlyph(kind: .undone, size: 16)
                Text("已撤销")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.mute)
            .fixedSize()
        } else if keys.allSatisfy({ AppActions.canUndo(entry.edit, key: $0, in: now) }) {
            Button("撤销") {
                model.feedback.success()
                withAnimation(.snappy) {
                    if !model.undo(entry.edit, keys: Set(keys), entry: entry.id).isEmpty {
                        Analytics.changeUndone(entry.edit.part, by: entry.source)
                    }
                }
            }
            .buttonStyle(TextButtonStyle())
            .accessibilityIdentifier("changeLogUndo")
        } else {
            Text("之后又改过").font(.system(size: 12)).foregroundStyle(Palette.mute).fixedSize()
        }
    }
}

/// A counting's rule from what it was to what it became.
private struct ChangeLine: View {
    var line: AskChange.Line
    var faded = false

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: line.label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .lineLimit(2)
                .frame(width: 72, alignment: .leading)
            FlowLayout(spacing: 6, lineSpacing: 4) {
                if let before = line.before {
                    Text(verbatim: before).foregroundStyle(Palette.mute).strikethrough(line.after != nil, color: Palette.mute)
                }
                if line.before != nil, line.after != nil {
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.mute)
                }
                if let after = line.after { Text(verbatim: after).fontWeight(.semibold).foregroundStyle(Palette.ink) }
            }
            .font(.system(size: 14))
            .lineLimit(3)
            .opacity(faded ? 0.45 : 1)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
