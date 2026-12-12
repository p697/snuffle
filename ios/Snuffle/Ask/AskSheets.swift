import SnuffleKit
import StoreKit
import SwiftUI

/// A cited number's 口径: where it came from and what was run to get it.
struct AskCardSheet: View {
    var card: AskCard
    var number: Int
    var step: AskStep?
    var comparison: AskStep?
    var links: [AskLink]
    var onFollowUp: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptive) private var adaptive
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(verbatim: "[\(number)]").font(.system(size: 13, weight: .heavy)).foregroundStyle(Palette.mute)
                    Spacer()
                    RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(card.label).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
                    Text(card.text(card.value)).font(Typeface.number(56)).foregroundStyle(Palette.ink)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    if let previous = card.previous {
                        Text(verbatim: [card.comparisonLabel, card.text(previous)].compactMap { $0 }.joined(separator: " "))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                    }
                    if let note = card.note {
                        Text(note).font(.system(size: 14)).foregroundStyle(Palette.ink2)
                    }
                }
                .padding(.horizontal, 4)
                SectionLabel(String(localized: "口径"))
                CardGroup {
                    evidence(step, value: comparison == nil ? nil : card.value, period: card.period)
                    if let comparison, let previous = card.previous {
                        RowDivider()
                        evidence(comparison, value: previous, period: card.previousPeriod)
                    }
                }
                if card.source == "web" {
                    ForEach(links, id: \.url) { link in
                        if let url = URL(string: link.url), url.scheme == "https" {
                            OutLink(title: link.title.ifEmpty(url.host() ?? link.url), url: url)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if let onFollowUp {
                AskSheetButton(title: "追问这个数", identifier: "askCardFollowUp") {
                    dismiss()
                    onFollowUp()
                }
            }
        }
        .presentationDetents(adaptive.isShortHeight || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .disableVerticalToolbarIfAvailable()
    }

    /// A second read can have its own built-in comparison. Show only the value the answer actually used.
    private func evidence(_ step: AskStep?, value: Double?, period: AskCard.Period?) -> some View {
        let title = step.map { read in
            if value != nil { return period?.label ?? read.title }
            return [read.title, read.detail].compactMap { $0 }.joined(separator: " · ")
        }
        return AskSourceDisclosure(
            source: [source, value.map(card.text)].compactMap { $0 }.joined(separator: " · "),
            platform: card.platform, title: title, readAt: step?.readAt, query: step?.query,
            symbol: card.source == "web" ? "globe" : "arrow.clockwise"
        )
    }

    private var source: String {
        if let platform = card.platform { return platform.displayName }
        switch card.source {
        case "web": return String(localized: "网上的公开资料")
        default: return String(localized: "上次刷新的数字")
        }
    }
}

/// The exact read behind a number or chart, with its source timestamp and optional query.
struct AskSourceDisclosure: View {
    let source: String
    let platform: ConnectorID?
    var title: String?
    var readAt: Date?
    var query: String?
    var symbol = "arrow.clockwise"

    var body: some View {
        let row = HStack(spacing: 12) {
            if let platform {
                PlatformLogo(platform: platform, size: 32)
            } else {
                RowIcon(symbol: symbol)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: source).font(.subheadline.bold()).foregroundStyle(Palette.ink)
                if let title {
                    Text(verbatim: title).font(.footnote).foregroundStyle(Palette.ink2)
                }
                if let date = readAt {
                    Text(verbatim: [String(localized: "上次读到"), Format.date(date, now: .now), Format.clock(date)].joined(separator: " "))
                        .font(.caption).foregroundStyle(Palette.ink2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        if let query {
            DisclosureGroup {
                Text(verbatim: query)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: { row }
            .tint(Palette.ink)
        } else {
            row
        }
    }
}

/// Reporting one answer: a note of their own, and what goes with it.
struct AskReportSheet: View {
    var turnId: UUID
    var onSent: () -> Void
    @Environment(\.keyboardShown) private var keyboardShown
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var sending = false
    @State private var failed = false
    @State private var unavailable = false
    @State private var contentHeight: CGFloat = 240

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("反馈这条回答").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                    Spacer()
                    RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
                        .disabled(sending)
                }
                if unavailable {
                    Text("已无法访问这次问答的数据，不能发送反馈。")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.warn)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("askReportUnavailable")
                    if !note.isEmpty {
                        Text(note).font(.body).textSelection(.enabled)
                    }
                } else {
                    Text("我们想了解哪里没答好。反馈会附上这次问答和用到的数据，30 天后删除。")
                        .font(.subheadline)
                        .foregroundStyle(Palette.ink2)
                    if failed {
                        Text("没发出去，稍后再试").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.warn)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        TextField(String(localized: "哪里不对？"), text: $note, axis: .vertical)
                            .lineLimit(keyboardShown ? 1...4 : 4...6)
                            .font(.body)
                            .padding(.vertical, 10)
                            .disabled(sending)
                            .accessibilityIdentifier("askReportNote")
                        Button {
                            guard !sending else { return }
                            failed = false
                            sending = true
                            Task {
                                if await ask.report(turnId, note: note) {
                                    onSent()
                                    dismiss()
                                } else {
                                    unavailable = !ask.canReport(turnId)
                                    failed = true
                                    sending = false
                                }
                            }
                        } label: {
                            Group {
                                if sending {
                                    ProgressView().tint(Palette.paper)
                                } else {
                                    Image(systemName: "arrow.up")
                                        .font(.primaryIcon)
                                        .foregroundStyle(Palette.paper)
                                }
                            }
                            .frame(width: 36, height: 36)
                            .background(Palette.ink, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(sending)
                        .accessibilityLabel(sending ? Text("发送中…") : Text("发送反馈"))
                        .accessibilityIdentifier("askReportSend")
                    }
                    .padding(6)
                    .padding(.leading, 8)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .padding([.horizontal, .top], 16)
            // Keep the last line above the rounded corners of the compact, read-only sheet.
            .padding(.bottom, unavailable ? 32 : 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .defaultScrollAnchor(keyboardShown ? .bottom : .top, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents(keyboardShown || unavailable ? [.height(contentHeight)] : [.medium])
        .disableVerticalToolbarIfAvailable()
        .interactiveDismissDisabled(sending)
        .onAppear { unavailable = !ask.canReport(turnId) }
    }
}
