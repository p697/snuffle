import SnuffleKit
import SwiftUI

/// 问问's home under its header: one line from the cat, the input's slot a little above the middle (the input itself
/// is AskView's, shared with the conversations, and sits on the slot), up to three short questions under it, and over
/// it all a conversation that is still going or has an answer not read yet.
struct AskHome: View {
    var scope: UUID?
    /// The input's height at rest, for its slot.
    var slotHeight: CGFloat
    /// The input is in its slot: the line and the questions show; on their way back, the questions one after another.
    var settled: Bool
    /// The person is typing or dictating: the questions make way.
    var typing: Bool
    /// The keys pushed the input up over the line.
    var lifted: Bool
    /// Where the slot's top is in the page (`AskHome.page`), for the input.
    var slotMoved: (CGFloat) -> Void
    var open: (UUID) -> Void
    var openAll: () -> Void
    /// Fills the input with a question to change before asking.
    var edit: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(\.displayScale) private var scale
    @AppStorage("briefOfferHidden") private var briefOfferHidden = false

    /// The home's whole page, header and all, whose top is the input layer's (`ComposerSpot`). Not the screen: UIKit
    /// moves the page as a conversation slides off it without SwiftUI measuring it again, so a place on screen taken
    /// then is stale once it lands.
    static let page = "askHomePage"

    private var projects: [Project] { ask.projects(for: scope) }

    var body: some View {
        let suggestions = AskSuggestions.make(projects: projects, cache: model.cache, now: .now, limit: 3) { $0.title(in: $1) }
        let line = AskHomeLine.pick(firstVisit: ask.conversations.isEmpty, stale: stale, moving: suggestions.contains(where: \.notable))
        AskHomeLayout {
            Text(line.text)
                .font(Typeface.title(24))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .opacity(settled && !lifted ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: settled && !lifted)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("askLine")
            Color.clear
                .frame(height: slotHeight)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.page)).minY.onPixels(scale) } action: { slotMoved($0) }
                .accessibilityHidden(true)
            questions(suggestions, stale: line == .stale)
        }
        .overlay(alignment: .top) { live.padding(.top, 4) }
        .animation(.snappy(duration: 0.3), value: liveState)
        #if DEBUG
        .task { await askAtLaunch() }
        #endif
    }

    /// Data older than half a day: the line asks for a refresh first, and the questions about it fade.
    private var stale: Bool {
        AskHomeLine.stale(last: model.cache.lastRefresh, refreshing: model.isRefreshing, projects: !projects.isEmpty, now: .now)
    }

    // MARK: Questions

    @ViewBuilder
    private func questions(_ suggestions: [AskSuggestions.Suggestion], stale: Bool) -> some View {
        let offersBrief = ask.conversations.isEmpty && tasks.tasks.isEmpty && !briefOfferHidden && tasks.canAdd
        let shown = typing ? [] : suggestions
        FlowLayout(spacing: 8, lineSpacing: 8, centered: true) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, suggestion in
                AskChip(suggestion: suggestion, project: badge(for: suggestion)) {
                    ask.ask(suggestion.question(in: projects, scoped: scope != nil), about: suggestion.projectId ?? scope, from: .suggestion)
                } edit: {
                    edit(suggestion.question(in: projects, scoped: scope != nil))
                }
                .opacity(stale ? 0.55 : 1)
                .disabled(ask.isOut && ask.consented)
                .modifier(Arrival(index: index, settled: settled))
                .accessibilityIdentifier("askSuggestion-\(index)")
            }
            if offersBrief && !typing {
                briefOffer.modifier(Arrival(index: shown.count, settled: settled))
            }
        }
        .padding(.horizontal, 20)
        .animation(.snappy(duration: 0.25), value: typing)
    }

    /// Which project a question is about, when the home covers more than one.
    private func badge(for suggestion: AskSuggestions.Suggestion) -> Project? {
        guard scope == nil, projects.count > 1 else { return nil }
        return ask.project(suggestion.projectId)
    }

    /// The brief, offered on a first visit until the person has a task or waves it off.
    private var briefOffer: some View {
        Button {
            tasks.add(TaskStore.briefTemplate(), via: .template)
            tasks.listShown = true
        } label: {
            HStack(spacing: 6) {
                TaskBadge(kind: .brief, size: 18)
                Text("每天 8 点给我发早报").lineLimit(1)
            }
            .modifier(ChipFace(dashed: true))
        }
        .buttonStyle(ChipPress())
        .contextMenu {
            Button("不再显示", systemImage: "eye.slash") { briefOfferHidden = true }
        }
        .accessibilityIdentifier("askBriefOffer")
    }

    // MARK: Going on

    private enum Live: Equatable {
        case one(UUID)
        case many(Int)
    }

    /// One still being answered first, then one answered but not read; past one unread, how many.
    private var liveState: Live? {
        let all = ask.conversations
        let unread = all.filter { $0.unread && !$0.isRunning }
        if unread.count > 1 { return .many(unread.count) }
        if let running = all.first(where: \.isRunning) { return .one(running.id) }
        return unread.first.map { .one($0.id) }
    }

    @ViewBuilder
    private var live: some View {
        switch liveState {
        case .one(let id):
            if let conversation = ask.conversation(id) {
                Button { open(id) } label: {
                    HStack(spacing: 8) {
                        AskConversationIcon(conversation: conversation, size: 22)
                        Text(conversation.isRunning ? String(localized: "还在查") : String(localized: "查完了"))
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Palette.ink)
                            .fixedSize()
                        Text(verbatim: conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name) ?? conversation.title)
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                        Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.mute)
                    }
                    .modifier(LiveFace())
                }
                .buttonStyle(ChipPress())
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("askLive")
            }
        case .many(let count):
            Button(action: openAll) {
                HStack(spacing: 8) {
                    Circle().fill(Palette.ink).frame(width: 8, height: 8)
                    Text("\(count) 个回答没看")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.ink)
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.mute)
                }
                .modifier(LiveFace())
            }
            .buttonStyle(ChipPress())
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityIdentifier("askLive")
        case nil:
            EmptyView()
        }
    }

    #if DEBUG
    private static var askedAtLaunch = false

    /// `-askQuestion "…"` asks that question once, as if typed, when the page first shows:
    /// `marketing/app-store/capture.sh` takes the answer for the App Store screenshots.
    private func askAtLaunch() async {
        guard !Self.askedAtLaunch,
              let question = UserDefaults.standard.string(forKey: "askQuestion"), !question.isEmpty else { return }
        Self.askedAtLaunch = true
        try? await Task.sleep(for: .seconds(1))
        ask.ask(question, about: scope, from: .typed)
    }
    #endif
}

/// The one thing the cat says on 问问's home: fixed lines in each language, picked by rules, never by a model.
enum AskHomeLine: Equatable {
    case firstVisit, stale, moving, calm

    /// The first that holds: nothing asked yet, numbers more than half a day old, something moved far enough to ask
    /// why, else all quiet.
    static func pick(firstVisit: Bool, stale: Bool, moving: Bool) -> AskHomeLine {
        if firstVisit { return .firstVisit }
        if stale { return .stale }
        return moving ? .moving : .calm
    }

    /// Numbers last read more than half a day ago, or never, with nothing reading them now.
    static func stale(last: Date?, refreshing: Bool, projects: Bool, now: Date) -> Bool {
        guard projects, !refreshing else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) > 12 * 3600
    }

    var text: String {
        switch self {
        case .firstVisit: String(localized: "我是 Snuffle，数据的事都可以问我")
        case .stale: String(localized: "数据有点旧了，先刷新一下？")
        case .moving: String(localized: "这几处有动静")
        case .calm: String(localized: "都挺平稳，想聊点什么？")
        }
    }
}

/// The line, the input's slot and the questions, in that order. The slot sits a little above the middle, whatever
/// the line and questions hold, so the input is always found in the same place and stays clear of the keys on a
/// small phone; the line goes over it and the questions under it.
private struct AskHomeLayout: Layout {
    static let above: CGFloat = 40
    static let below: CGFloat = 16
    /// Where the slot's middle is, down the space.
    static let height: CGFloat = 0.42

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let line = subviews[0].sizeThatFits(width)
        let slot = subviews[1].sizeThatFits(width)
        let questions = subviews[2].sizeThatFits(width)
        var top = bounds.minY + bounds.height * Self.height - slot.height / 2
        // The questions stay above the bar if they can; the line always fits.
        top = min(top, bounds.maxY - questions.height - Self.below - slot.height)
        top = max(top, bounds.minY + line.height + Self.above)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: top - Self.above), anchor: .bottom, proposal: width)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: top), proposal: ProposedViewSize(width: bounds.width, height: slot.height))
        subviews[2].place(at: CGPoint(x: bounds.midX, y: top + slot.height + Self.below), anchor: .top, proposal: width)
    }
}

extension CGFloat {
    /// On the screen's pixel grid. The home's slot and the input place each other from what they measure; measured
    /// raw, they can differ by a rounding error each pass and never settle.
    func onPixels(_ scale: CGFloat) -> CGFloat { (self * scale).rounded() / scale }
}

extension CGRect {
    func onPixels(_ scale: CGFloat) -> CGRect {
        CGRect(x: minX.onPixels(scale), y: minY.onPixels(scale), width: width.onPixels(scale), height: height.onPixels(scale))
    }
}

/// Places 问问's one input: at the foot of a conversation, and on the home in the slot between the line and the
/// questions, kept clear of the keys. A layout, so the keys' own animation carries it.
struct ComposerSpot: Layout {
    /// The top of the input's card on the home, down from this layout's top (`AskHome.page`); nil at the foot.
    var slot: CGFloat?
    /// Room inside the view above its card (the waveform while dictating).
    var lead: CGFloat
    /// Room under it.
    var foot: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let lowest = bounds.maxY - foot - size.height
            let y = slot.map { min(bounds.minY + $0 - lead, lowest) } ?? lowest
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
        }
    }
}

/// A question as a short tag: what it is about when the home covers several projects, its telling part in bold.
/// A tap asks it whole; holding it puts it in the input to change first.
private struct AskChip: View {
    var suggestion: AskSuggestions.Suggestion
    var project: Project?
    var ask: () -> Void
    var edit: () -> Void
    @Environment(AppModel.self) private var model
    @State private var held = false

    var body: some View {
        Button {
            // Let go after a hold: it was put in the input, not asked.
            if held { held = false } else { ask() }
        } label: {
            HStack(spacing: 6) {
                if let project {
                    ProjectBadge(project: project, size: 18)
                } else if suggestion.kind == .compare {
                    Image(systemName: "chart.bar").font(.system(size: 12, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Text(label).lineLimit(1)
            }
            .modifier(ChipFace(dashed: false))
        }
        .buttonStyle(ChipPress())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            held = true
            edit()
        })
        .sensoryFeedback(trigger: held) { _, new in new && model.settings.haptics ? .impact(weight: .light) : nil }
        .accessibilityLabel(Text(suggestion.text))
        .accessibilityAction(named: Text("改一改再问")) { edit() }
    }

    private var label: AttributedString {
        var text = AttributedString(suggestion.label)
        if let highlight = suggestion.highlight, let range = text.range(of: highlight) {
            text[range].font = .system(size: 14, weight: .heavy)
            text[range].foregroundColor = suggestion.kind == .drop ? Palette.bad : suggestion.kind == .rise ? Palette.up : Palette.ink
        }
        return text
    }
}

/// White, hairline-edged and round, as 问问's follow-ups are.
private struct ChipFace: ViewModifier {
    var dashed: Bool

    func body(content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(.leading, 9)
            .padding(.trailing, 13)
            .frame(minHeight: 36)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: dashed ? [4, 3] : [])))
            .contentShape(Capsule())
    }
}

/// 接着聊 over the home: a capsule that floats.
private struct LiveFace: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .frame(minHeight: 40)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line))
            .shadow(color: Palette.shadow.opacity(0.08), radius: 10, y: 4)
            .padding(.horizontal, 24)
            .contentShape(Capsule())
    }
}

/// Gives a little under the finger.
private struct ChipPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Back on the home, the questions come in one after another; gone at once as it is left.
private struct Arrival: ViewModifier {
    var index: Int
    var settled: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .opacity(settled ? 1 : 0)
            .offset(y: settled || still ? 0 : 6)
            .animation(settled ? .easeOut(duration: 0.28).delay(0.12 + 0.06 * Double(index)) : nil, value: settled)
    }
}
