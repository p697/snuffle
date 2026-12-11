import SnuffleKit
import SwiftUI

/// 全部对话, pulled out from the left of 问问's home: whether it is out, and how far while a finger holds it.
@MainActor
@Observable
final class AskDrawer {
    /// Out, or on its way out.
    private(set) var shown = false
    /// How far out it is while a finger holds it, 0…1; nil once let go.
    private(set) var held: CGFloat?
    /// How wide it is on this screen, set by the host.
    @ObservationIgnored var width: CGFloat = 320
    /// Which way on screen it comes out: 1 rightward, -1 leftward where the layout runs right to left.
    @ObservationIgnored var forward: CGFloat = 1
    @ObservationIgnored private var heldFrom: CGFloat = 0

    /// 0 in, 1 out.
    var progress: CGFloat { held ?? (shown ? 1 : 0) }
    /// On screen at all.
    var visible: Bool { shown || (held ?? 0) > 0 }
    /// Drawn: from the moment it starts out until it is all the way back in, so it slides in rather than vanishing.
    private(set) var mounted = false

    /// Out to here, leaving the home's edge in view to tap back to.
    static func width(on screen: CGFloat) -> CGFloat { min(screen - 62, 360) }

    func open() { settle(open: true, velocity: 0) }
    func close() { settle(open: false, velocity: 0) }

    /// A finger took it at `progress`.
    func hold() {
        mounted = true
        heldFrom = progress
        held = progress
    }

    /// The finger moved `translation` points across since it took hold.
    func drag(_ translation: CGFloat) {
        let raw = heldFrom + forward * translation / max(1, width)
        if raw > 1 {
            // Gentle rubber-band past fully open so edge-pulls feel physical instead of hitting a wall.
            let extra = raw - 1
            held = 1 + 0.045 * (1 - exp(-extra * 6))
        } else {
            held = max(0, raw)
        }
    }

    /// Let go, moving `velocity` points a second: it goes the way it was flung, else to the nearer end.
    func release(velocity: CGFloat) {
        let speed = forward * velocity / max(1, width)
        settle(open: abs(speed) > 0.6 ? speed > 0 : progress > 0.5, velocity: speed)
    }

    /// The finger's speed carries into the spring, so a flick finishes as fast as it began.
    private func settle(open: Bool, velocity: CGFloat) {
        let distance = (open ? 1 : 0) - progress
        let initial = abs(distance) > 0.01 ? min(8, max(0, velocity / distance)) : 0
        if open { mounted = true }
        withAnimation(.interpolatingSpring(duration: 0.4, bounce: 0, initialVelocity: initial), completionCriteria: .removed) {
            shown = open
            held = nil
        } completion: { [weak self] in
            guard let self, !visible else { return }
            mounted = false
        }
    }
}

/// The tabs, bar and all, slide right as 全部对话 comes out from the left, dimmed under it: a tap on them or a swipe
/// back puts it away. Only this view follows the finger, so the pages under it are not redrawn as it moves.
struct AskDrawerHost<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(AskDrawer.self) private var drawer
    @Environment(\.layoutDirection) private var direction
    @Environment(\.adaptive) private var adaptive

    var body: some View {
        let usesPersistentSidebar = adaptive.usesDualPane
        let progress = usesPersistentSidebar ? 0 : drawer.progress
        let clamped = min(1, max(0, progress))
        let width = drawer.width
        content
            .overlay {
                if !usesPersistentSidebar, drawer.mounted {
                    Color.black.opacity(0.28 * clamped)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { drawer.close() }
                        // On its way back in, a tap already goes to the page it uncovers.
                        .allowsHitTesting(drawer.visible)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHidden(!usesPersistentSidebar && drawer.shown)
            .offset(x: width * progress)
            .overlay(alignment: .leading) {
                if !usesPersistentSidebar, drawer.mounted {
                    EquatableDrawer()
                        .equatable()
                        .frame(width: width)
                        .offset(x: -width * (1 - progress))
                        // VoiceOver reads only the drawer while it is out, and only the page once it is going.
                        .accessibilityHidden(!drawer.shown)
                }
            }
            .gesture(DrawerPan(opens: false, forward: drawer.forward, enabled: !usesPersistentSidebar && drawer.visible,
                               began: drawer.hold, moved: drawer.drag, ended: drawer.release))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { drawer.width = AskDrawer.width(on: $0) }
            .onChange(of: direction, initial: true) { _, direction in drawer.forward = direction == .rightToLeft ? -1 : 1 }
            .onChange(of: usesPersistentSidebar) { _, persistent in
                if persistent, drawer.visible { drawer.close() }
            }
    }
}

/// A horizontal drag that moves the drawer: rightward to pull it out from 问问's home, leftward to put it away. It
/// starts only when the finger moves more across than up or down, so lists under it still scroll.
struct DrawerPan: UIGestureRecognizerRepresentable {
    /// Pulls it out rather than putting it away.
    var opens: Bool
    /// Which way on screen is out (`AskDrawer.forward`).
    var forward: CGFloat
    var enabled: Bool
    var began: () -> Void
    var moved: (CGFloat) -> Void
    var ended: (CGFloat) -> Void

    final class Direction: NSObject, UIGestureRecognizerDelegate {
        var opens = true
        var forward: CGFloat = 1
        var enabled = true

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let out = velocity.x * forward
            return abs(velocity.x) > abs(velocity.y) * 1.2 && (opens ? out > 0 : out < 0)
        }

        // `gestureRecognizerShouldBegin` already rejects vertical drags, so once a horizontal close drag begins,
        // locking out simultaneous recognition keeps the conversation list from scrolling diagonally underneath.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Direction { Direction() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.opens = opens
        context.coordinator.forward = forward
        context.coordinator.enabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            began()
            moved(recognizer.translation(in: recognizer.view).x)
        case .changed:
            moved(recognizer.translation(in: recognizer.view).x)
        case .ended, .cancelled, .failed:
            ended(recognizer.state == .ended ? recognizer.velocity(in: recognizer.view).x : 0)
        default:
            break
        }
    }
}

/// Isolates `AskHistoryDrawer` from 120Hz `drawer.progress` updates while the finger drags the drawer.
private struct EquatableDrawer: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { true }
    var body: some View { AskHistoryDrawer(sidebarMode: false) }
}

/// Every conversation on this phone, today's first, found by what was asked or answered; holding one deletes it.
/// Used both as the slide-out drawer on compact screens and as the persistent collapsible sidebar on iPhone Duo
/// inner landscape.
struct AskHistoryDrawer: View {
    var sidebarMode = false
    var onNewChat: (() -> Void)? = nil
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(AskDrawer.self) private var drawer
    @Environment(\.adaptive) private var adaptive
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        let found = matches
        let (today, yesterday, earlier) = Self.grouped(found)
        VStack(spacing: 0) {
            if sidebarMode {
                HStack(spacing: 8) {
                    Text("全部对话")
                        .font(.system(size: 17, weight: .heavy))
                        .foregroundStyle(Palette.ink)
                    Spacer(minLength: 4)
                    if let onNewChat {
                        RoundIconButton(systemName: "square.and.pencil", label: String(localized: "新对话"), action: onNewChat)
                            .accessibilityIdentifier("askSidebarNew")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, adaptive.paneTopPadding)
                .padding(.bottom, 4)
            }
            searchField
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 4)
            List {
                if !today.isEmpty { section(String(localized: "今天"), today, offset: 0) }
                if !yesterday.isEmpty { section(String(localized: "昨天"), yesterday, offset: today.count) }
                if !earlier.isEmpty { section(String(localized: "更早"), earlier, offset: today.count + yesterday.count) }
                Section {
                    Group {
                        if found.isEmpty {
                            Text("没有找到相关对话")
                                .font(.system(size: 15))
                                .foregroundStyle(Palette.ink2)
                                .frame(maxWidth: .infinity, minHeight: 80)
                        }
                        HStack(spacing: 4) {
                            Image(systemName: "iphone")
                            Text("只在本机")
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mute)
                        .padding(.horizontal, 6)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(14)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .contentMargins(.horizontal, 12, for: .scrollContent)
            .contentMargins(.top, 6, for: .scrollContent)
        }
        .background(Palette.paper.ignoresSafeArea())
        .overlay(alignment: .trailing) { Palette.line.frame(width: 1).ignoresSafeArea() }
        // Put away, the keys go with it; it comes back out new, to the whole list.
        .onChange(of: drawer.shown) { _, shown in if !shown { searching = false } }
        // The last one deleted: nothing left to look through.
        .onChange(of: ask.conversations.isEmpty) { _, empty in if empty { drawer.close() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("全部对话"))
        .accessibilityAction(.escape) { drawer.close() }
        .accessibilityIdentifier("askHistory")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.mute)
            TextField("搜索问题和回答", text: $query)
                .focused($searching)
                .submitLabel(.search)
                .accessibilityIdentifier("askSearch")
            if !query.isEmpty {
                Button {
                    model.feedback.select()
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.faint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.88))
                .padding(.vertical, -10)
                .padding(.trailing, -10)
                .accessibilityLabel(Text("清除"))
            }
        }
        .font(.system(size: 16))
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Palette.track, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// The kept conversations whose questions, answers or task name hold every word typed. At most `AskStore.keep`
    /// conversations, read on the phone.
    private var matches: [AskConversation] {
        let all = Array(ask.conversations.prefix(AskStore.keep))
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return all }
        return all.filter { conversation in
            let name = conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name)
            return words.allSatisfy { word in
                name?.localizedStandardContains(word) == true || conversation.turns.contains {
                    $0.question.localizedStandardContains(word) || $0.answer?.answer.localizedStandardContains(word) == true
                }
            }
        }
    }

    private static func grouped(_ found: [AskConversation]) -> ([AskConversation], [AskConversation], [AskConversation]) {
        let calendar = Calendar.current
        var today: [AskConversation] = []
        var yesterday: [AskConversation] = []
        var earlier: [AskConversation] = []
        for conversation in found {
            if calendar.isDateInToday(conversation.updatedAt) {
                today.append(conversation)
            } else if calendar.isDateInYesterday(conversation.updatedAt) {
                yesterday.append(conversation)
            } else {
                earlier.append(conversation)
            }
        }
        return (today, yesterday, earlier)
    }

    private func section(_ title: String, _ conversations: [AskConversation], offset: Int) -> some View {
        Section {
            ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                let active = sidebarMode && ask.openId == conversation.id
                Button {
                    model.feedback.tap()
                    searching = false
                    Analytics.askConversationOpened(from: .list)
                    ask.open(conversation.id)
                    if !sidebarMode { drawer.close() }
                } label: {
                    AskHistoryRow(conversation: conversation, compact: sidebarMode)
                }
                .buttonStyle(TactilePressStyle(scale: 0.98))
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
                .listRowBackground(active ? Palette.track : Palette.card)
                .listRowSeparatorTint(Palette.line)
                // A swipe to the left puts the drawer away, so deleting is held.
                .contextMenu {
                    Button("删除", systemImage: "trash", role: .destructive) { ask.delete(conversation.id) }
                }
                .accessibilityIdentifier("askRecent-\(offset + index)")
            }
        } header: {
            SectionLabel(title)
                .textCase(nil)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0))
        }
    }
}

/// A conversation in the drawer: what it was about, its task's name or first question, and when it last moved, or
/// that it is still being answered. One not read yet is bold, with a dot.
private struct AskHistoryRow: View {
    var conversation: AskConversation
    var compact = false
    @Environment(TaskStore.self) private var tasks

    var body: some View {
        HStack(spacing: compact ? 10 : 12) {
            AskConversationIcon(conversation: conversation, size: compact ? 28 : 30)
            if compact {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14, weight: conversation.unread ? .bold : .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        if conversation.unread {
                            Circle().fill(Palette.ink).frame(width: 6, height: 6).accessibilityLabel(Text("有新回答"))
                        }
                        if conversation.isRunning {
                            Text("正在回答…")
                        } else {
                            Text(verbatim: when)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.mute)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            } else {
                Text(title)
                    .font(.system(size: 15, weight: conversation.unread ? .bold : .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if conversation.unread {
                        Circle().fill(Palette.ink).frame(width: 8, height: 8).accessibilityLabel(Text("有新回答"))
                    }
                    if conversation.isRunning {
                        Text("正在回答…")
                    } else {
                        Text(verbatim: when)
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(Palette.mute)
                .lineLimit(1)
                .fixedSize()
            }
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    /// A task's conversation goes by the task's name; one whose task was deleted keeps its first run's title.
    private var title: String {
        conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name) ?? conversation.title
    }

    /// The time today and yesterday, under their headings; the day before that.
    private var when: String {
        let calendar = Calendar.current
        let date = conversation.updatedAt
        return calendar.isDateInToday(date) || calendar.isDateInYesterday(date) ? Format.clock(date) : Format.date(date)
    }
}
