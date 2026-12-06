import SnuffleKit
import SwiftUI

/// A field of a change to the app (`AppEdit`) from what it was to what it became, drawn as it looks where it can be:
/// a theme's paper, an accent's or a project's colour, a switch, the overview's order. Words otherwise, the old ones
/// struck through. On 问问's receipts and in 改动记录.
struct AppFieldDiff: View {
    var part: AppPart
    var field: AppEdit.Field
    /// The field as `AppEditText.lines` words it.
    var line: AskChange.Line
    var state: AppState
    /// Taken back: the change shows, greyed.
    var faded = false

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 4) {
            side(field.before, words: line.before, old: true)
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.mute)
            side(field.after, words: line.after, old: false)
        }
        .opacity(faded ? 0.45 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [line.before, line.after].compactMap { $0 }.joined(separator: " → ")))
    }

    @ViewBuilder
    private func side(_ value: JSONValue, words: String?, old: Bool) -> some View {
        if case .bool(let on) = value {
            Switch(on: on).opacity(old ? 0.5 : 1)
        } else {
            switch (part, field.key) {
            case (.appearance, "theme"):
                swatch(words: words, old: old) { ThemeSwatch(theme: AppSettings.Theme(rawValue: value.text ?? "") ?? .system) }
            case (.appearance, "accent"):
                swatch(words: words, old: old) { Dot(color: AppSettings.Accent(rawValue: value.text ?? "")?.color) }
            case (.project, "tint"):
                swatch(words: words, old: old) { Dot(color: ProjectTint(rawValue: value.text ?? "")?.color) }
            case (.home, "order"):
                order(value).opacity(old ? 0.5 : 1)
            default:
                text(words, old: old)
            }
        }
    }

    private func swatch(words: String?, old: Bool, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 5) {
            mark()
            text(words, old: old)
        }
    }

    private func text(_ words: String?, old: Bool) -> some View {
        Text(verbatim: words ?? "")
            .font(.system(size: 14, weight: old ? .regular : .semibold))
            .foregroundStyle(old ? Palette.mute : Palette.ink)
            .strikethrough(old, color: Palette.mute)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The overview's projects in their order, each by its badge; 待你处理 as a tile of its own.
    private func order(_ value: JSONValue) -> some View {
        HStack(spacing: 3) {
            ForEach(Array((value.items ?? []).compactMap(\.text).prefix(8).enumerated()), id: \.offset) { _, id in
                if id == "todo" {
                    Image(systemName: "checklist")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Palette.ink2)
                        .frame(width: 18, height: 18)
                        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else if let project = state.projects.first(where: { AskContext.id($0) == id }) {
                    ProjectBadge(project: project, size: 18)
                }
            }
        }
    }

    private struct Switch: View {
        var on: Bool

        var body: some View {
            Capsule()
                .fill(on ? Palette.ink : Palette.faint)
                .frame(width: 30, height: 18)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(Palette.card).padding(2)
                }
        }
    }

    private struct Dot: View {
        var color: Color?

        var body: some View {
            Circle().fill(color ?? Palette.faint).frame(width: 16, height: 16)
        }
    }

    /// The paper a theme puts the app on: light, dark, or half of each for following the system.
    private struct ThemeSwatch: View {
        var theme: AppSettings.Theme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            ZStack {
                switch theme {
                case .light: Color(hex: 0xF4F4F1)
                case .dark: Color(hex: 0x1A1A17)
                case .system:
                    HStack(spacing: 0) {
                        Color(hex: 0xF4F4F1)
                        Color(hex: 0x1A1A17)
                    }
                }
            }
            .frame(width: 16, height: 16)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.line))
        }
    }
}

/// A field's name beside its change, in a column so the changes line up.
struct AppFieldRow<Trailing: View>: View {
    var part: AppPart
    var field: AppEdit.Field
    var line: AskChange.Line
    var state: AppState
    var faded = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(verbatim: line.label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .lineLimit(2)
                .frame(width: 84, alignment: .leading)
            AppFieldDiff(part: part, field: field, line: line, state: state, faded: faded)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: 30)
    }
}
