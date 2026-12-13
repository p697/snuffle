import SnuffleKit
import SwiftUI

// One way into 问问 from everything Snuffle draws: a shallow pill button in a card's corner, a bottom button in detail
// sheets, and the same items when something is held down. Each takes the thing itself (`AskAttachment`), so the
// question is about exactly what the person was looking at.

/// 问问's bubble glyph (`AskBubble`), matching the tab bar's `TabBarGlyph.trendBubble`.
struct AskIcon: View {
    var size: CGFloat = 16

    var body: some View {
        Image(.askBubble)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension AskStore {
    /// Takes `item` to 问问 from where the person is: on 问问 itself, into the question being typed; anywhere else, to
    /// a new question about it, with `suggestions` to start from.
    func take(_ item: AskAttachment, suggestions: [String], from entry: Analytics.AttachEntry, onAsk: Bool) {
        if onAsk {
            attachHere(item, from: entry)
        } else {
            attach(item, suggestions: suggestions, from: entry)
        }
    }

    /// Asks `question` about `item` right away, in a new conversation about its project.
    func ask(_ question: String, about item: AskAttachment, from entry: Analytics.AttachEntry) {
        guard let item = selectedAttachment(item, in: nil) else { return }
        Analytics.askAttached(item.kind, from: entry)
        ask(question, about: item.projectId, attachments: [item], from: .attached)
    }
}

/// 问问这个: a button for a menu or context menu. Uses 问问's bubble glyph by default; with a `question` it asks it at
/// once; without, the person writes their own, with `suggestions` to tap.
struct AskThisButton: View {
    var title: LocalizedStringKey
    var systemImage: String?
    var question: String?
    var entry: Analytics.AttachEntry = .pageMenu
    var item: () -> AskAttachment?
    var suggestions: () -> [String] = { [] }
    var onAsk: (() -> Void)?
    @Environment(AskStore.self) private var ask
    @Environment(\.pageTab) private var pageTab

    var body: some View {
        if let systemImage {
            Button(title, systemImage: systemImage, action: trigger)
        } else {
            Button(title, image: .askBubble, action: trigger)
        }
    }

    private func trigger() {
        guard let item = item() else { return }
        onAsk?()
        if let question {
            ask.ask(question, about: item, from: entry)
        } else {
            ask.take(item, suggestions: suggestions(), from: entry, onAsk: pageTab == .ask)
        }
    }
}

/// A shallow-pill direct button into 问问: a subtle circular pill in tight card corners, or a short `"问问"` capsule
/// beside a heading. Always holds a full 44 pt hit target.
struct AskPillButton: View {
    enum Surface { case card, paper, tinted(Color, Color) }

    var label: LocalizedStringKey?
    var accessibilityLabel: LocalizedStringKey = "问问"
    var surface: Surface = .card
    var pullCorner = false
    var action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    private var fill: Color {
        switch surface {
        case .card: Palette.pill
        case .paper: Palette.card
        case .tinted(_, let background): background
        }
    }

    private var ink: Color {
        switch surface {
        case .card, .paper: Palette.ink
        case .tinted(let foreground, _): foreground
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let label {
                    HStack(spacing: 4) {
                        AskIcon(size: 14)
                        Text(label)
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(fill, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                } else {
                    AskIcon(size: 16)
                        .frame(width: 30, height: 30)
                        .background(fill, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .foregroundStyle(ink)
            .opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .padding(.top, pullCorner ? -7 : 0)
        .padding(.trailing, pullCorner ? -7 : 0)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

/// One-tap corner pill that attaches an item directly to 问问 without an extra single-item menu.
struct AskItemButton: View {
    var title: LocalizedStringKey = "问问这张图"
    var label: LocalizedStringKey?
    var identifier: String
    var surface: AskPillButton.Surface = .card
    var pullCorner = true
    var entry: Analytics.AttachEntry = .pageMenu
    var item: () -> AskAttachment?
    var suggestions: () -> [String] = { [] }
    var onAsk: (() -> Void)?
    @Environment(AskStore.self) private var ask
    @Environment(\.pageTab) private var pageTab

    var body: some View {
        AskPillButton(label: label, accessibilityLabel: title, surface: surface, pullCorner: pullCorner) {
            guard let item = item() else { return }
            onAsk?()
            ask.take(item, suggestions: suggestions(), from: entry, onAsk: pageTab == .ask)
        }
        .accessibilityIdentifier(identifier)
    }
}

/// Bottom-pinned full-width button in detail sheets (`OrderSheet`, `TileSheet`, `AskCardSheet`): closes the sheet and
/// takes what the sheet shows straight to 问问.
struct AskSheetButton: View {
    var title: LocalizedStringKey
    var identifier: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                AskIcon(size: 19)
                Text(title)
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityIdentifier(identifier)
        .padding(.bottom, 8)
        .pinnedToBottom()
    }
}

/// The ⋯ in the corner of a card with several actions: 问问这个 first, then whatever else the place offers.
struct AskMenu<More: View>: View {
    var title: LocalizedStringKey = "问问这张图"
    var identifier: String
    var entry: Analytics.AttachEntry = .pageMenu
    var item: () -> AskAttachment?
    var suggestions: () -> [String] = { [] }
    @ViewBuilder var more: () -> More

    var body: some View {
        Menu {
            AskThisButton(title: title, entry: entry, item: item, suggestions: suggestions)
            more()
        } label: {
            MenuGlyph()
        }
        .accessibilityLabel(Text("更多"))
        .accessibilityIdentifier(identifier)
    }
}

extension AskMenu where More == EmptyView {
    init(title: LocalizedStringKey = "问问这张图", identifier: String, entry: Analytics.AttachEntry = .pageMenu, item: @escaping () -> AskAttachment?, suggestions: @escaping () -> [String] = { [] }) {
        self.init(title: title, identifier: identifier, entry: entry, item: item, suggestions: suggestions) { EmptyView() }
    }
}

/// The ⋯ a card's menu opens from: a full touch target around a small glyph, pulled into the card's corner.
struct MenuGlyph: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.rowIcon)
            .foregroundStyle(Palette.ink2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .padding(.top, -10)
            .padding(.trailing, -10)
    }
}

/// Ways in to a chart of days: why it moved lately, how it is counted, its parts.
enum AskWays {
    /// For a line or bars of days: 「最近为什么在涨/跌？」 when the last week moved a fifth, then how it is counted and a
    /// split.
    static func days(_ values: [Double], split: Bool = true) -> [String] {
        var ways = [String(localized: "这张图是怎么算的？")]
        if split { ways.append(String(localized: "按平台拆开看")) }
        let recent = Array(values.dropLast().suffix(8))
        if let first = recent.first, let last = recent.last, first > 0 {
            if last >= first * 1.2 { ways.insert(String(localized: "最近为什么在涨？"), at: 0) }
            if last <= first * 0.8 { ways.insert(String(localized: "最近为什么在跌？"), at: 0) }
        }
        return Array(ways.prefix(3))
    }

    /// For a number: how it is counted, its days, its parts.
    static let number = [String(localized: "这个数怎么算的？"), String(localized: "按天看看走势"), String(localized: "拆开看看")]

    /// For a number of `project`'s: the card's own 「为什么？」 first when it moved a lot, then the usual ways in.
    static func number(_ item: AskAttachment, in project: Project, snapshot: ProjectSnapshot?) -> [String] {
        guard let snapshot, let metric = item.number?.metric else { return number }
        // Only against a comparable window, and not for a number whose source stopped.
        let read = (project.card.visible(in: project).metrics + MetricsInUse.board).filter { snapshot.staleNote(for: $0, in: project) == nil }
        let why = AskSuggestions.why(among: read, in: snapshot) { $0.title(in: project) }.first { $0.metric.id == metric }
        return Array(((why.map { [$0.suggestion.text] } ?? []) + number).prefix(3))
    }

    /// For one order.
    static let order = [String(localized: "这单是谁买的？"), String(localized: "这是第几次续订？"), String(localized: "同一天还有哪些单？")]

    /// For changing how a project counts its people, from the number or its 口径.
    static let counting = [String(localized: "和 PostHog 看板对上"), String(localized: "去掉模拟器和测试账号"), String(localized: "只算 iOS 和 Android")]
}
