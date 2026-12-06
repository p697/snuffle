import SnuffleKit
import SwiftUI

// One way into 问问 from everything Snuffle draws: the ⋯ in a chart's or number's corner, and the same items when it is
// held down. 问问这个 comes first and takes the thing itself (`AskAttachment`), so the question is about exactly what
// the person was looking at.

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
        Analytics.askAttached(item.kind, from: entry)
        ask(question, about: item.projectId, attachments: [item], from: .attached)
    }
}

/// 问问这个: a button for a menu, the context menu of something held down, or a sheet. With a `question` it asks it at
/// once; without, the person writes their own, with `suggestions` to tap.
struct AskThisButton: View {
    var title: LocalizedStringKey
    var systemImage = "at"
    var question: String?
    var entry: Analytics.AttachEntry = .pageMenu
    var item: () -> AskAttachment?
    var suggestions: () -> [String] = { [] }
    @Environment(AskStore.self) private var ask
    @Environment(\.pageTab) private var pageTab

    var body: some View {
        Button(title, systemImage: systemImage) {
            guard let item = item() else { return }
            if let question {
                ask.ask(question, about: item, from: entry)
            } else {
                ask.take(item, suggestions: suggestions(), from: entry, onAsk: pageTab == .ask)
            }
        }
    }
}

/// The ⋯ in the corner of a chart or number: 问问这个 first, then whatever else the place offers.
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
