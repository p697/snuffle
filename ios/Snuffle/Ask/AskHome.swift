import SnuffleKit
import SwiftUI

/// 问问's home under its header: a neutral line over the input (which sits a little above the middle and is shared
/// with every conversation), a compact row of quick-action pills right under it (@ charts/dashboards, project scope,
/// and the morning brief until a task exists), up to three scannable suggested questions below, and over it all a
/// conversation that is still going or has an answer not read yet.
struct AskHome: View {
    var scope: UUID?
    /// The input card's height while on the home, for its slot.
    var slotHeight: CGFloat
    /// The input is in its slot: the line, actions and questions show; on their way back, staggered in.
    var settled: Bool
    /// The keys pushed the input up over the line.
    var lifted: Bool
    /// Hidden when the persistent sidebar on iPhone Duo inner landscape already lists every unread conversation.
    var showsUnreadPill = true
    var separateSuggestions = false
    /// Where the slot's top is in the page (`AskHome.page`), for the input.
    var slotMoved: (CGFloat) -> Void
    var open: (UUID) -> Void
    var openAll: () -> Void
    /// Opens the @ chart/dashboard picker.
    var attach: () -> Void
    /// Fills the input with a question to change before asking.
    var edit: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(\.displayScale) private var scale
    @Environment(\.adaptive) private var adaptive
    @AppStorage("briefOfferHidden") private var briefOfferHidden = false

    /// The home's whole page, header and all, whose top is the input layer's (`ComposerSpot`). Not the screen: UIKit
    /// moves the page as a conversation slides off it without SwiftUI measuring it again, so a place on screen taken
    /// then is stale once it lands.
    static let page = "askHomePage"

    private var projects: [Project] { ask.projects(for: scope) }

    var body: some View {
        let line = AskHomeLine.pick(firstVisit: ask.conversations.isEmpty, stale: stale)
        AskHomeLayout {
            Text(line.text)
                .font(Typeface.title(separateSuggestions ? 22 : 24))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, separateSuggestions ? 16 : 28)
                .opacity(settled && !lifted ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: settled && !lifted)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("askLine")
            Color.clear
                .frame(height: slotHeight)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.page)).minY.onPixels(scale) } action: { slotMoved($0) }
                .accessibilityHidden(true)
            belowComposer
        }
        .overlay(alignment: .top) { if showsUnreadPill { live.padding(.top, 4) } }
        .animation(.snappy(duration: 0.3), value: liveState)
        #if DEBUG
        .task { await askAtLaunch() }
        #endif
    }

    /// The headline can recommend a refresh without making available questions look disabled.
    private var stale: Bool {
        AskHomeLine.stale(last: model.cache.lastRefresh, refreshing: model.isRefreshing, projects: !projects.isEmpty, now: .now)
    }

    // MARK: Actions & Questions

    private var showsAttachAction: Bool {
        !model.projects.isEmpty && ask.attached.count < AskAttachment.limit
    }

    private var showsScopeAction: Bool {
        model.projects.count > 1
    }

    /// The brief, offered until the person creates a scheduled task or hides it.
    private var offersBrief: Bool {
        tasks.tasks.isEmpty && !briefOfferHidden && tasks.canAdd
    }

    private var hasQuickActions: Bool {
        showsAttachAction || showsScopeAction || offersBrief
    }

    @ViewBuilder
    private var belowComposer: some View {
        VStack(spacing: 20) {
            if hasQuickActions {
                quickActions
            }
            if !separateSuggestions {
                AskSuggestionList(scope: scope, settled: settled, edit: edit)
            }
        }
        .readableWidth(AdaptiveMetrics.readableMaxWidth, active: adaptive.isRegularWidth)
    }

    /// Quick-action modifiers directly below the input: @ charts & dashboards, project scope, and the 8:00 brief.
    private var quickActions: some View {
        FlowLayout(spacing: 8, lineSpacing: 8, centered: true) {
            if showsAttachAction {
                Button(action: attach) {
                    HStack(spacing: 5) {
                        Image(.attachChart)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 14, height: 14)
                            .foregroundStyle(Palette.ink)
                        Text("图表与看板").lineLimit(1)
                    }
                    .modifier(ActionPillFace(dashed: false))
                    .fixedSize()
                }
                .buttonStyle(ChipPress())
                .disabled(ask.isOut && ask.consented)
                .modifier(Arrival(index: 0, settled: settled))
                .accessibilityLabel(Text("附上图表或数字"))
                .accessibilityIdentifier("askQuickAttach")
            }
            if showsScopeAction {
                AskScopeMenu(scope: scope)
                .modifier(Arrival(index: 1, settled: settled))
                .accessibilityIdentifier("askQuickScope")
            }
            if offersBrief {
                briefOffer.modifier(Arrival(index: 2, settled: settled))
            }
        }
        .padding(.horizontal, 16)
    }

    /// The brief, offered until the person has a task or waves it off.
    private var briefOffer: some View {
        Button {
            tasks.add(TaskStore.briefTemplate(), via: .template)
            tasks.listShown = true
        } label: {
            HStack(spacing: 5) {
                TaskBadge(kind: .brief, size: 16)
                Text("8 点早报").lineLimit(1)
            }
            .modifier(ActionPillFace(dashed: true))
            .fixedSize()
        }
        .buttonStyle(ChipPress())
        .contextMenu {
            Button("不再显示", systemImage: "eye.slash") { briefOfferHidden = true }
        }
        .accessibilityLabel(Text("每天 8 点给我发早报"))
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
    case firstVisit, stale, ready

    /// The first that holds: nothing asked yet, numbers more than half a day old, else the neutral prompt.
    static func pick(firstVisit: Bool, stale: Bool) -> AskHomeLine {
        if firstVisit { return .firstVisit }
        if stale { return .stale }
        return .ready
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
        case .ready: String(localized: "有问题，问一问")
        }
    }
}

/// Keeps the home slot's height matched to the input card whenever the input is on the home. While pushed into a
/// conversation, it holds its last height so the slot does not shift before the input returns.
enum AskHomeSlot {
    static let initial: CGFloat = 52

    static func height(current: CGFloat, cardHeight: CGFloat, centered: Bool) -> CGFloat {
        guard centered, cardHeight > 0 else { return current }
        return cardHeight
    }
}

/// The line, the input's slot and the actions/questions, in that order. The slot sits a little above the middle,
/// whatever the line and questions hold, so the input is always found in the same place and stays clear of the keys
/// on a small phone; the line goes over it and the quick actions + questions under it.
private struct AskHomeLayout: Layout {
    static let above: CGFloat = 36
    static let below: CGFloat = 12
    /// Where the slot's middle is, down the space.
    static let height: CGFloat = 0.36

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let line = subviews[0].sizeThatFits(width)
        let slot = subviews[1].sizeThatFits(width)
        let below = subviews[2].sizeThatFits(width)
        var top = bounds.minY + bounds.height * Self.height - slot.height / 2
        // The actions and questions stay above the bar if they can; the line always fits.
        top = min(top, bounds.maxY - below.height - Self.below - slot.height)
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

/// A suggested question as a clean full-width strip: leading project badge or kind glyph, highlighted delta, and a
/// quiet forward arrow. A tap asks it whole; holding it puts it in the input to change first.
private struct AskSuggestionRow: View {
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
            HStack(spacing: 10) {
                leadingBadge
                Text(label)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.forward")
                    .font(.metaIcon)
                    .foregroundStyle(Palette.ink2)
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Corner.strip, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Corner.strip, style: .continuous).strokeBorder(Palette.line))
            .contentShape(RoundedRectangle(cornerRadius: Corner.strip, style: .continuous))
        }
        .buttonStyle(ChipPress())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            held = true
            edit()
            // Clear `held` automatically in case the finger drags off the button and its action never fires.
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                held = false
            }
        })
        .sensoryFeedback(trigger: held) { _, new in new && model.settings.haptics ? .impact(weight: .light) : nil }
        .accessibilityLabel(Text(suggestion.text))
        .accessibilityAction(named: Text("改一改再问")) { edit() }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if let project {
            ProjectBadge(project: project, size: 22)
        } else {
            let style = kindStyle
            Image(systemName: style.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(style.tint)
                .frame(width: 22, height: 22)
                .background(style.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private var kindStyle: (symbol: String, tint: Color, fill: Color) {
        switch suggestion.kind {
        case .drop: ("arrow.down.right", Palette.bad, Palette.badSoft)
        case .rise: ("arrow.up.right", Palette.up, Palette.upSoft)
        case .reviews: ("star", Palette.warn, Palette.warnSoft)
        case .compare: ("chart.bar", Palette.ink2, Palette.pill)
        case .general: ("questionmark", Palette.ink2, Palette.pill)
        }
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

/// Compact secondary modifier pill directly under the composer: soft track fill for @/scope, dashed outline for brief.
private struct ActionPillFace: ViewModifier {
    var dashed: Bool

    func body(content: Content) -> some View {
        content
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .padding(.leading, dashed ? 8 : 11)
            .padding(.trailing, 11)
            .frame(minHeight: 34)
            .background {
                if !dashed {
                    Capsule().fill(Palette.track)
                }
            }
            .overlay {
                if dashed {
                    Capsule().strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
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

/// On an unfolded first visit, use the future history pane for questions and keep the input off the hinge.
struct AskSuggestionList: View {
    var scope: UUID?
    var settled: Bool
    var panel = false
    var edit: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    private var projects: [Project] { ask.projects(for: scope) }

    var body: some View {
        let shown = model.settings.demoMode && scope == nil ? SampleAnalysis.suggestions : AskSuggestions.make(projects: projects, cache: model.cache, now: .now, limit: panel ? 5 : 3) { $0.title(in: $1) }
        if !shown.isEmpty {
            suggestionsSection(shown)
        }
    }

    private func suggestionsSection(_ shown: [AskSuggestions.Suggestion]) -> some View {
        let unavailable = ask.isOut && ask.consented
        let notable = shown.contains(where: \.notable)
        return VStack(spacing: 8) {
            Text(model.marksDemo && scope == nil ? String(localized: "免费体验") : notable ? String(localized: "值得先看看") : String(localized: "试试这样问"))
                .font(panel ? Typeface.title(24) : .system(size: 12, weight: .bold))
                .foregroundStyle(panel ? Palette.ink : Palette.mute)
                .frame(maxWidth: .infinity, alignment: panel ? .leading : .center)
                .padding(.bottom, panel ? 10 : 0)
                .modifier(Arrival(index: 1, settled: settled))
                .accessibilityIdentifier("askSuggestionsHeader")
            VStack(spacing: 8) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, suggestion in
                    AskSuggestionRow(suggestion: suggestion, project: badge(for: suggestion)) {
                        ask.ask(suggestion.question(in: projects, scoped: scope != nil), about: suggestion.projectId ?? scope, from: .suggestion)
                    } edit: {
                        edit(suggestion.question(in: projects, scoped: scope != nil))
                    }
                    .disabled(unavailable)
                    .opacity(unavailable ? 0.5 : 1)
                    .modifier(Arrival(index: index + 2, settled: settled))
                    .accessibilityIdentifier("askSuggestion-\(index)")
                }
            }
        }
        .padding(.horizontal, 16)
    }

    /// Which project a question is about, when the home covers more than one.
    private func badge(for suggestion: AskSuggestions.Suggestion) -> Project? {
        guard scope == nil, projects.count > 1 else { return nil }
        return ask.project(suggestion.projectId)
    }
}

/// Build image labels once per badge change. Native menu rows only display flat images.
private struct AskScopeMenu: View {
    var scope: UUID?
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @State private var images: [BadgeKey: UIImage] = [:]

    private struct BadgeKey: Hashable {
        let id: UUID
        let version: Int?
        let monogram: String
        let tint: ProjectTint
        let scheme: ColorScheme
        let scale: CGFloat
    }

    var body: some View {
        let projects = model.projects
        let keys = projects.map { badgeKey($0) }
        // Read state before the native menu captures its actions, including on its first presentation.
        let badges = images
        Menu {
            if scope != nil {
                Button("全部项目", systemImage: "square.grid.2x2") { ask.scope = nil }
                Divider()
            }
            ForEach(projects) { project in
                Toggle(isOn: Binding(get: { scope == project.id }, set: { _ in
                    if model.isLocked(project) {
                        sheets.openPaywall(.projects)
                    } else {
                        ask.scope = project.id
                    }
                })) {
                    Label {
                        Text(verbatim: project.name)
                    } icon: {
                        if let image = badges[badgeKey(project)] {
                            Image(uiImage: image).renderingMode(.original)
                        } else {
                            Image(systemName: "app")
                        }
                    }
                }
                .accessibilityHint(Text("看看 Pro"), isEnabled: model.isLocked(project))
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("指定项目").lineLimit(1)
            }
            .modifier(ActionPillFace(dashed: false))
            .fixedSize()
        }
        .buttonStyle(ChipPress())
        .task(id: keys) {
            var next: [BadgeKey: UIImage] = [:]
            for (key, project) in zip(keys, projects) {
                if let cached = badges[key] {
                    next[key] = cached
                } else {
                    next[key] = await ProjectBadge.menuImage(for: project, scheme: scheme, scale: scale)
                    await Task.yield()
                }
                guard !Task.isCancelled else { return }
            }
            images = next
        }
    }

    private func badgeKey(_ project: Project) -> BadgeKey {
        BadgeKey(id: project.id, version: project.iconVersion, monogram: project.monogram,
                 tint: project.tint, scheme: scheme, scale: scale)
    }
}
