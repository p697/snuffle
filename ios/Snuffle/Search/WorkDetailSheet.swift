import SnuffleKit
import SwiftUI

/// Native detail sheet for a GitHub PR/issue/release or Linear issue opened from global search. Loads comments,
/// linked items and changed files on demand, and offers one-tap entry into 问问 or the service's own page.
struct WorkDetailSheet: View {
    var project: Project
    var item: WorkItem
    var onAsk: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var detail: WorkDetail?
    @State private var loading = false

    private var shown: WorkItem { detail?.item ?? item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                metaLine
                if !shown.labels.isEmpty { labelsRow }
                if let bodyText = cleanedBody, !bodyText.isEmpty {
                    card(String(localized: "说明")) {
                        Text(verbatim: bodyText)
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.ink)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if loading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取更多内容…").font(.system(size: 13)).foregroundStyle(Palette.ink2)
                    }
                    .padding(.horizontal, 4)
                }
                if let related = detail?.related, !related.isEmpty {
                    card(String(localized: "关联")) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(related, id: \.self) { line in
                                Text(verbatim: line)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Palette.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if let files = detail?.files, files.changed > 0 {
                    card(String(localized: "改动文件")) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("\(files.changed) 个文件")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                Text(verbatim: "+\(Format.number(files.added))")
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Palette.up)
                                Text(verbatim: "-\(Format.number(files.removed))")
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Palette.bad)
                            }
                            ForEach(files.list.prefix(8), id: \.path) { file in
                                Text(verbatim: file.path)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Palette.ink2)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
                if let comments = detail?.comments, !comments.isEmpty {
                    card(String(localized: "最近评论")) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(comments.prefix(5).enumerated()), id: \.offset) { index, comment in
                                if index > 0 { RowDivider() }
                                VStack(alignment: .leading, spacing: 3) {
                                    if let date = comment.date {
                                        Text(verbatim: Format.ago(date))
                                            .font(.system(size: 11))
                                            .foregroundStyle(Palette.mute)
                                    }
                                    Text(verbatim: comment.text)
                                        .font(.system(size: 13))
                                        .foregroundStyle(Palette.ink)
                                        .lineLimit(4)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { actions }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: item.id) { await loadDetail() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: shown.ref)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(Palette.ink2)
                    if let state = shown.state, !state.isEmpty {
                        WorkStateBadge(item: shown, label: state)
                    }
                }
                Text(verbatim: shown.title)
                    .font(Typeface.title(22))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                .accessibilityIdentifier("workDetailClose")
        }
    }

    private var metaLine: some View {
        var parts = [project.name, shown.source.displayName]
        if !shown.place.isEmpty { parts.append(shown.place) }
        if let priority = shown.priority, let label = priorityLabel(priority) { parts.append(label) }
        if let updated = shown.updated ?? shown.created { parts.append(Format.ago(updated)) }
        return Text(verbatim: parts.joined(separator: " · "))
            .font(.system(size: 13))
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, 2)
    }

    private var labelsRow: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(shown.labels, id: \.self) { label in
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Palette.card, in: Capsule())
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                let prompt = String(localized: "帮我看看 \(shown.ref)「\(shown.title)」的具体情况和影响")
                dismiss()
                onAsk()
                _ = ask.ask(prompt, about: project.id, from: .search)
            } label: {
                HStack(spacing: 7) {
                    AskIcon(size: 17)
                    Text("问问这条")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("workDetailAsk")

            if let url = shown.url {
                Button {
                    openURL(url)
                } label: {
                    Label(shown.source == .github ? "在 GitHub 打开" : "在 Linear 打开", systemImage: "safari")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(PrimaryButtonStyle(filled: false))
                .accessibilityIdentifier("workDetailOpenExternal")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Palette.paper.ignoresSafeArea())
    }

    private var cleanedBody: String? {
        guard let text = shown.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private func loadDetail() async {
        guard item.kind == .pullRequest || item.kind == .issue else { return }
        loading = true
        defer { loading = false }
        detail = try? await model.provider.workDetail(for: item, in: project)
    }

    private func priorityLabel(_ priority: Int) -> String? {
        switch priority {
        case 1: String(localized: "紧急")
        case 2: String(localized: "高优先级")
        case 3: String(localized: "中优先级")
        case 4: String(localized: "低优先级")
        default: nil
        }
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.ink2)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Colored status pill matching GitHub and Linear states.
struct WorkStateBadge: View {
    var item: WorkItem
    var label: String

    private var style: (fg: Color, bg: Color) {
        let lower = label.lowercased()
        if lower == "merged" {
            return (Color(light: 0x7B4BA8, dark: 0xB58CE0), Color(light: 0xF1E9FA, dark: 0x2A1F38))
        }
        if lower == "open" || lower.contains("done") || lower.contains("completed") {
            return (Palette.up, Palette.upSoft)
        }
        if item.kind == .release {
            return (Color(light: 0x2F6FDB, dark: 0x6EA0F5), Color(light: 0xE6EFFD, dark: 0x1B2740))
        }
        if item.priority == 1 || lower.contains("progress") || lower.contains("urgent") {
            return (Palette.warn, Palette.warnSoft)
        }
        return (Palette.ink2, Palette.pill)
    }

    var body: some View {
        let colors = style
        Text(verbatim: label)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(colors.fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(colors.bg, in: Capsule())
    }
}
