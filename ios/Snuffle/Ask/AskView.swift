import SnuffleKit
import SwiftUI

/// A conversation pushed over 问问's home.
enum AskRoute: Hashable {
    case conversation(UUID)
}

/// 问问: a home that is one input in the middle of the screen with the cat on it, each conversation pushed over it
/// with a way back, and every conversation in a drawer pulled out from the left. Asking from the home opens the new
/// conversation in place as the input drops to its foot; going back, it rises to the middle again. The tab bar stays,
/// so the numbers on the other tabs are one tap away while an answer comes.
struct AskView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(AskDrawer.self) private var drawer
    @Environment(\.tabBarClearance) private var clearance
    @Environment(\.keyboardShown) private var keyboardShown
    @Environment(\.displayScale) private var scale
    @Environment(\.pageShown) private var shown
    @Environment(\.adaptive) private var adaptive
    @State private var flight = AskFlight()
    @State private var path: [AskRoute] = []
    @State private var text = ""
    /// Persistent history sidebar visibility on iPhone Duo inner landscape.
    @State private var sidebarShown = true
    private var dictation: AskDictation { ask.dictation }
    @Environment(\.scenePhase) private var scenePhase
    @State private var photos: [AskPhoto] = []
    @State private var accepted: AskStore.Waiting?
    @State private var loadingPhoto = false
    @State private var feedbackSent = false
    @State private var receipt: UUID?
    @State private var settingsShown = false
    /// The input card's height without the dictation waveform's room above it.
    @State private var cardHeight: CGFloat = 0
    /// The input's card and what rides on it, without the room under it.
    @State private var composerHeight: CGFloat = 0
    /// The input's top edge on screen: it rides up with the keyboard, which a conversation stays behind.
    @State private var composerEdge = AskComposerEdge()
    /// The input sits in the home's slot rather than at the foot: springs over as the pages change.
    @State private var centered = true
    /// The top of the home's slot for the input, down its page (`AskHome.page`), and the input card's height that
    /// it keeps while on the home.
    @State private var slotTop: CGFloat?
    @State private var slotHeight: CGFloat = AskHomeSlot.initial
    /// Where the input's layer starts on screen, for the input's own place on screen.
    @State private var spotTop: CGFloat = 0
    /// The @ list is open.
    @State private var picking = false
    @State private var resumeTypingAfterPicker = false
    /// Bumped on each question sent, for its tap.
    @State private var sent = 0
    @State private var focusOnHomeArrival = false
    @FocusState private var focused: Bool

    private var conversation: AskConversation? { ask.openId.flatMap { ask.conversation($0) } }
    private var running: AskTurn? { conversation?.turns.last { $0.isRunning } }
    /// The conversation on top of the pages, if one is.
    private var pathConversation: UUID? {
        if case .conversation(let id)? = path.last { id } else { nil }
    }
    /// Room inside the input above its card: the waveform's while dictating (`ComposerPerch`).
    private var lead: CGFloat { dictation.phase != .idle ? 30 : 0 }
    private var foot: CGFloat {
        if keyboardShown { return centered ? 12 : 8 }
        // With the refresh button in the side rail, the conversation can use the whole safe area.
        if !centered && adaptive.usesSideRail { return 0 }
        return clearance + 16
    }
    /// On a small phone the keys push the input up over the line above it.
    private var lifted: Bool {
        guard centered, keyboardShown, let slotTop else { return false }
        return composerEdge.top - spotTop + lead < slotTop - 1
    }
    private var canOpenDrawer: Bool { shown && !adaptive.usesDualPane && path.isEmpty && !ask.conversations.isEmpty }
    private var canDismissKeyboard: Bool { shown && focused && !drawer.visible }
    private var showsPersistentSidebar: Bool { adaptive.usesDualPane && sidebarShown && !ask.conversations.isEmpty }

    private var showsSuggestionPane: Bool {
        adaptive.usesDualPane && ask.conversations.isEmpty && !model.projects.isEmpty
    }

    private func editSuggestion(_ question: String) {
        text = question
        focused = true
    }

    private func syncSlotHeight(centered: Bool? = nil) {
        slotHeight = AskHomeSlot.height(
            current: slotHeight,
            cardHeight: cardHeight,
            centered: centered ?? self.centered
        )
    }

    /// The pages, and over them the one input, the refresh's note while dictating and a question in flight.
    private var layers: some View {
        NavigationStack(path: $path) {
            home
                .navigationDestination(for: AskRoute.self) { route in
                    switch route {
                    case .conversation(let id):
                        conversationPage(id)
                    }
                }
        }
        // Anchor the shared composer to the tab's available height, including keyboard avoidance,
        // even while the outgoing transcript extends behind the keyboard.
        .frame(minHeight: 0, maxHeight: .infinity)
        .background(Palette.paper)
        // One input for the home and every conversation, placed by a layout so the keys' own animation carries it.
        .overlay {
            ComposerSpot(slot: centered ? slotTop : nil, lead: lead, foot: foot) {
                composer
                    // Not at the foot for a frame before the home's slot is known.
                    .opacity(centered && slotTop == nil ? 0 : 1)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY.onPixels(scale) } action: { spotTop = $0 }
        }
        // Dictating at a conversation's foot, the refresh's note goes over the input; on the home it stays over the bar.
        .overlay(alignment: .bottom) {
            if shown && !keyboardShown && dictation.phase != .idle && !centered {
                RefreshNoticeBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, foot + composerHeight + 12)
            }
        }
        .overlay { AskFlyingQuestion() }
        .gesture(KeyboardDismissPan(enabled: canDismissKeyboard) { focused = false })
        .environment(flight)
        .sensoryFeedback(trigger: sent) { _, _ in
            model.settings.haptics ? .impact(weight: .light, intensity: 0.7) : nil
        }
    }

    /// The pages and the input follow the store, and the store the pages.
    private func followingPages(_ content: some View) -> some View {
        content
            // The pages follow the conversation open in the store: a question asked, an answer landing, one picked in the
            // drawer, a shortcut. One opens in place, the question flying up from the input rather than the page sliding
            // in; going home slides back.
            .onChange(of: ask.openId, initial: true) { _, id in
                guard id != pathConversation else { return }
                guard let id else { return path.removeAll() }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { path = [.conversation(id)] }
            }
            // And the store follows the pages: back, the edge swipe, a conversation opened from 接着聊.
            .onChange(of: path) { _, _ in
                AskTextSelection.shared.clear()
                if ask.openId != pathConversation { ask.open(pathConversation) }
                if !focusOnHomeArrival { focused = false }
            }
            // The input drops to the foot as a conversation opens and rises back to the middle on the way home, in one
            // stroke with the page; where it starts, it is put at once.
            .onChange(of: path.isEmpty, initial: true) { old, home in
                if home { syncSlotHeight(centered: true) }
                guard old != home else { return centered = home }
                withAnimation(.spring(duration: 0.45, bounce: 0)) { centered = home }
            }
            // Keep the slot matched to the input card while on the home, and re-sync on return from a conversation
            // so a taller card cleared in a conversation does not leave a stale gap.
            .onChange(of: cardHeight) { _, _ in syncSlotHeight() }
            .onChange(of: ask.homeToken) {
                path.removeAll()
                drawer.close()
            }
            .onChange(of: drawer.visible) { _, visible in
                if visible {
                    AskTextSelection.shared.clear()
                    focused = false
                    dictation.cancel()
                }
            }
    }

    var body: some View {
        @Bindable var ask = ask
        HStack(spacing: 0) {
            if showsPersistentSidebar {
                AskHistoryDrawer(sidebarMode: true) {
                    focusOnHomeArrival = true
                    ask.goHome()
                }
                .frame(width: adaptive.historyWidth)
                .transition(.move(edge: .leading).combined(with: .opacity))
                PaneDivider()
            } else if showsSuggestionPane {
                ScrollView {
                    AskSuggestionList(scope: ask.scope, settled: true, panel: true, edit: editSuggestion)
                        .padding(.vertical, 24)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .frame(width: adaptive.suggestionsWidth)
                .background(Palette.paper)
                PaneDivider()
            }
            followingPages(layers)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.snappy(duration: 0.28), value: showsPersistentSidebar)
            // Something attached, here or on another tab: type the question about it.
            // On first showing, old and new are the same count.
            .onChange(of: ask.attached.count, initial: true) { old, count in
                if count > 0, count >= old { focused = true }
            }
            // Opened by a shortcut to type: the keyboard comes up once the tab has settled.
            .task(id: ask.wantsTyping) {
                guard ask.wantsTyping else { return }
                try? await Task.sleep(for: .milliseconds(350))
                focused = true
                ask.wantsTyping = false
            }
            // Nothing goes to snuffle.ai before the person agreed to ask.
            .task(id: shown && !model.settings.demoMode && ask.consented && scenePhase == .active) {
                if shown, !model.settings.demoMode, ask.consented, scenePhase == .active { await ask.refreshAccount() }
            }
            .onChange(of: model.settings.demoMode) {
                dictation.cancel()
                text = ""
                photos.removeAll()
                loadingPhoto = false
                accepted = nil
                focused = false
            }
            .onChange(of: shown) {
                if !shown {
                    AskTextSelection.shared.clear()
                    focusOnHomeArrival = false
                    dictation.cancel()
                    drawer.close()
                }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background {
                    AskTextSelection.shared.clear()
                    dictation.cancel()
                }
            }
            .onChange(of: settingsShown || tasks.listShown || ask.memory.listShown || ask.feedbackTurn != nil || ask.waiting != nil || picking) { _, presented in
                if presented {
                    AskTextSelection.shared.clear()
                    dictation.cancel()
                }
            }
            .onDisappear {
                AskTextSelection.shared.clear()
                dictation.cancel()
            }
            .onChange(of: ask.openId) { _, _ in
                AskTextSelection.shared.clear()
                dictation.cancel()
                photos.removeAll()
                loadingPhoto = false
            }
            .alert("无法保存照片", isPresented: Binding(get: { ask.photoWriteFailed }, set: { ask.photoWriteFailed = $0 })) {
                Button("好") {}
            }
            .alert("所选项目不可用", isPresented: Binding(get: { shown && ask.projectIssue != nil }, set: { if !$0 { ask.projectIssue = nil } })) {
                Button("好") {}
            } message: {
                switch ask.projectIssue?.code {
                case "invalid": Text("原来的数据已无法访问，请重新选择。")
                case "project_removed": Text("项目已移除")
                default: Text("开通 Pro 后才能用")
                }
            }
            .sheet(item: Binding(get: { shown ? ask.waiting : nil }, set: { if $0 == nil { ask.cancelWaiting() } }),
                   onDismiss: resumeAcceptedQuestion) { pending in
                AskConsentSheet(sample: pending.sample) {
                    accepted = ask.acceptConsent()
                } decline: {
                    ask.cancelWaiting()
                }
            }
            .sheet(item: $ask.feedbackTurn, onDismiss: {
                if feedbackSent {
                    receipt = UUID()
                    feedbackSent = false
                }
            }) { turn in
                AskReportSheet(turnId: turn.id) { feedbackSent = true }
            }
            .sheet(isPresented: $picking, onDismiss: {
                if resumeTypingAfterPicker { focused = true }
            }) {
                AskAttachPicker(projects: ask.projects(for: conversation?.projectId ?? ask.scope), conversation: conversation)
            }
            .askPanel(isPresented: $settingsShown)
    }

    /// Opens a conversation from 接着聊 on the home, sliding it in.
    private func open(_ id: UUID, from list: Analytics.AskListEntry) {
        Analytics.askConversationOpened(from: list)
        path.append(.conversation(id))
    }

    private func openDrawer() {
        focused = false
        if adaptive.usesDualPane {
            withAnimation(.snappy(duration: 0.28)) { sidebarShown.toggle() }
        } else {
            drawer.open()
        }
    }

    // MARK: Home

    private var home: some View {
        VStack(spacing: 0) {
            homeHeader
            AskHome(scope: ask.scope, slotHeight: slotHeight, settled: centered, lifted: lifted,
                    showsUnreadPill: !showsPersistentSidebar, separateSuggestions: showsSuggestionPane,
                    slotMoved: { slotTop = $0 }) {
                open($0, from: .home)
            } openAll: {
                openDrawer()
            } attach: {
                resumeTypingAfterPicker = focused
                focused = false
                picking = true
            } edit: { question in
                editSuggestion(question)
            }
            .frame(maxHeight: .infinity)
            .padding(.bottom, clearance)
        }
        .coordinateSpace(.named(AskHome.page))
        .background(Palette.paper)
        // The keys come up over the home without moving it: the input stays in its slot while it fits.
        .ignoresSafeArea(.keyboard)
        // A tap off the input puts the keys away.
        .contentShape(Rectangle())
        .onTapGesture { focused = false }
        // Pulled to the right, the drawer of every conversation comes out with the finger.
        .gesture(DrawerPan(opens: true, forward: drawer.forward, enabled: canOpenDrawer,
                           began: drawer.hold, moved: drawer.drag, ended: drawer.release))
        .background {
            AskHomeAppearance {
                guard focusOnHomeArrival else { return }
                focusOnHomeArrival = false
                if path.isEmpty && shown { focused = true }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    /// Every conversation at the top left, with a dot while one has an answer not read yet; the allowance and the
    /// scheduled tasks at the right. Nothing asked yet, there is nothing to look back on.
    private var homeHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            if !ask.conversations.isEmpty {
                RoundIconButton(label: String(localized: "全部对话"), action: openDrawer) {
                    if adaptive.usesDualPane {
                        Image(systemName: "sidebar.left")
                    } else {
                        HistoryLines()
                            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .frame(width: 22, height: 22)
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                }
                .overlay(alignment: .topTrailing) { if !showsPersistentSidebar, ask.hasUnread { UnreadDot() } }
                .accessibilityValue(ask.hasUnread ? Text("有新回答") : Text(verbatim: ""))
                .accessibilityIdentifier("askAll")
                .transition(.opacity)
            }
            if model.marksDemo {
                Text("示例").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).fixedSize()
            }
            Spacer(minLength: 8)
            AskQuotaButton {
                focused = false
                Analytics.askSettingsOpened(.home)
                settingsShown = true
            }
            RoundIconButton(systemName: tasks.tasks.contains { !$0.paused } ? "alarm.fill" : "alarm", label: String(localized: "定时")) {
                tasks.listShown = true
            }
            .accessibilityIdentifier("askTasks")
        }
        .padding(.horizontal, 16)
        .padding(.top, adaptive.paneTopPadding)
        .padding(.bottom, 4)
        .animation(.snappy(duration: 0.25), value: ask.conversations.isEmpty)
    }

    // MARK: Conversation

    @ViewBuilder
    private func conversationPage(_ id: UUID) -> some View {
        VStack(spacing: 0) {
            if let conversation = ask.conversation(id) {
                conversationHeader(conversation)
                let next = id == ask.openId ? offering : nil
                AskTranscript(conversation: conversation, composer: composerEdge, followUps: next?.followUps ?? [],
                              choices: next?.choices ?? []) {
                    send($0, from: $1)
                } typeOwn: {
                    focused = true
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { if focused { focused = false } }
                .overlay(alignment: .top) { feedbackReceipt }
            } else {
                // Deleted while open: nothing to show on the way back.
                Spacer()
            }
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .swipesBack()
    }

    /// Back to the home, with a dot while another conversation has an answer not yet read; the task's name or the
    /// first question; and a new question, asked from the home.
    private func conversationHeader(_ conversation: AskConversation) -> some View {
        HStack(spacing: 10) {
            if adaptive.usesDualPane, !ask.conversations.isEmpty {
                RoundIconButton(systemName: "sidebar.left", label: String(localized: "全部对话"), action: openDrawer)
                    .overlay(alignment: .topTrailing) {
                        if !sidebarShown, ask.conversations.contains(where: { $0.unread && $0.id != conversation.id }) {
                            UnreadDot()
                        }
                    }
                    .accessibilityIdentifier("askAll")
            } else {
                AskBackButton(unread: ask.conversations.contains { $0.unread && $0.id != conversation.id })
            }
            title(of: conversation)
                .frame(maxWidth: .infinity)
            if conversation.demo {
                RoundIconButton(systemName: "bolt.fill", label: String(localized: "问问设置")) {
                    focused = false
                    Analytics.askSettingsOpened(.demoChat)
                    settingsShown = true
                }
                .accessibilityIdentifier("askQuota")
            }
            RoundIconButton(systemName: "square.and.pencil", label: String(localized: "新对话")) {
                focusOnHomeArrival = true
                ask.goHome()
            }
            .accessibilityIdentifier("askNew")
        }
        .padding(.horizontal, 16)
        .padding(.top, adaptive.paneTopPadding)
        .padding(.bottom, 6)
    }

    /// The task's name or the first question, with what it is about.
    private func title(of conversation: AskConversation) -> some View {
        HStack(spacing: 7) {
            AskConversationIcon(conversation: conversation, size: 22, showsChat: false)
            Text(conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name) ?? conversation.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var feedbackReceipt: some View {
        if let receipt {
            Label("感谢反馈", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .foregroundStyle(Palette.paper)
                .background(Palette.ink, in: Capsule())
                .padding(.top, 8)
                .allowsHitTesting(false)
                .accessibilityIdentifier("askFeedbackThanks")
                .task(id: receipt) {
                    AccessibilityNotification.Announcement(String(localized: "感谢反馈")).post()
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    self.receipt = nil
                }
        }
    }

    // MARK: Input

    /// Only the input, with what belongs to the next question inside it: nothing floats over its top edge, where
    /// the cat sits.
    private var composer: some View {
        AskInput(
            text: $text,
            dictation: dictation,
            photos: $photos,
            loadingPhoto: $loadingPhoto,
            placeholder: placeholder,
            running: running != nil,
            disabled: ask.isOut && ask.consented,
            focused: $focused,
            chip: chip,
            attachments: ask.attached,
            notice: ask.consented && running == nil && ask.account != nil && (ask.isOut || ask.showsLow)
        ) {
            if let running { ask.stop(running.id) }
        } send: {
            send(text, from: entry, attachments: photos)
        } pick: {
            send($0, from: entry)
        } attach: {
            resumeTypingAfterPicker = focused
            focused = false
            picking = true
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height.onPixels(scale) } action: { cardHeight = $0 }
        .modifier(ComposerPerch(voice: dictation, text: $text, resting: centered && !focused && text.isEmpty ? restingGaze : nil))
        .readableWidth(AdaptiveMetrics.readableMaxWidth, active: adaptive.isRegularWidth)
        .padding(.horizontal, 12)
        // On screen: a conversation is pushed in a page of its own, outside any coordinate space named here. On whole
        // pixels, as the home's slot is: the two place each other, and rounding noise between them would never settle.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).onPixels(scale) } action: { frame in
            composerHeight = frame.height
            composerEdge.top = frame.minY
        }
    }

    /// Where the cat on the home's input looks while nothing is typed: up at a conversation still going or answered,
    /// down at the refresh button when the numbers are old, else ahead.
    private var restingGaze: ComposerPerch.Resting {
        if ask.isAnswering || ask.hasUnread { return .look(CGPoint(x: -0.3, y: -0.8)) }
        if AskHomeLine.stale(last: model.cache.lastRefresh, refreshing: model.isRefreshing,
                             projects: !ask.projects(for: ask.scope).isEmpty, now: .now) {
            return .look(CGPoint(x: -0.5, y: 0.9))
        }
        return .ahead
    }

    private var placeholder: String {
        if ask.isOut, ask.consented { return String(localized: "额度恢复后再问") }
        return conversation == nil ? String(localized: "问问你的数据…") : String(localized: "接着问…")
    }

    private var entry: Analytics.AskEntry {
        conversation != nil ? .followUp : ask.attached.isEmpty ? .typed : .attached
    }

    /// The project 问问 was opened for, on its home while nothing attached says which project the question is about.
    private var chip: AskInput.Chip? {
        guard conversation == nil, ask.attached.isEmpty, let scope = ask.scope else { return nil }
        let project = ask.project(scope)
        return AskInput.Chip(label: project?.name ?? String(localized: "项目已移除"), project: project) { ask.scope = nil }
    }

    /// The newest answer, whose questions to go on with or options to pick are at its foot in the conversation. Not
    /// while something attached waits to be asked about, nor when no question can be asked.
    private var offering: AskAnswer? {
        guard ask.attached.isEmpty, ask.canSend, !ask.isOut, let last = conversation?.turns.last, last.status == .done else { return nil }
        return last.answer
    }

    private func resumeAcceptedQuestion() {
        guard let pending = accepted else { return }
        accepted = nil
        guard ask.acceptsDestination(of: pending) else { return }
        switch pending.request {
        case .retry(let turn):
            ask.retry(turn, sampleApproved: pending.sample)
            return
        case let .question(question, project, conversation, attachments, images, entry):
            guard ask.ask(question, about: project, in: conversation, attachments: attachments, photos: images, from: entry, topic: pending.topic, sampleApproved: pending.sample) != nil else { return }
        }
        text = ""
        photos.removeAll()
        ask.clearAttached()
        focused = false
    }

    /// Asks in the open conversation, or starts one; the question flies up from the input to where it will sit.
    private func send(_ question: String, from entry: Analytics.AskEntry, attachments: [AskPhoto] = []) {
        dictation.cancel()
        let attached = ask.attached
        let turnId: UUID?
        if let conversation {
            turnId = ask.ask(question, about: conversation.projectId, in: conversation.id, attachments: attached, photos: attachments, from: entry)
        } else {
            // About the one project everything attached is from (every project for a chart of them all), else the
            // project 问问 was opened for.
            let projects = Set(attached.map(\.projectId))
            turnId = ask.ask(question, about: projects.count == 1 ? projects.first.flatMap { $0 } : ask.scope, attachments: attached, photos: attachments, from: entry)
        }
        guard let turnId else { return }
        photos.removeAll()
        ask.clearAttached()
        if attachments.isEmpty {
            flight.start(turnId, question: question.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attached)
        }
        sent += 1
        text = ""
        // Off the keyboard now, with the rest of what sending changes, rather than in the middle of the glide.
        focused = false
    }
}

/// 全部对话's mark: a long line over a short one, as chat apps have it, unlike the round 定时 beside it.
private nonisolated struct HistoryLines: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        path.move(to: point(4.5, 8.5))
        path.addLine(to: point(19.5, 8.5))
        path.move(to: point(4.5, 15.5))
        path.addLine(to: point(13.5, 15.5))
        return path
    }
}

/// A dot on a round header button's corner, ringed in the paper: an answer not read yet.
private struct UnreadDot: View {
    var body: some View {
        Circle().fill(Palette.ink).frame(width: 9, height: 9)
            .padding(2)
            .background(Palette.paper, in: Circle())
            .offset(x: 1, y: -1)
            .accessibilityHidden(true)
    }
}

/// Rules for swiping down to put the keyboard away in 问问.
enum AskKeyboardDismiss {
    /// Minimum downward distance (pt) for a steady drag to dismiss the keyboard.
    static let distance: CGFloat = 18
    /// Minimum downward distance (pt) and speed (pt/s) for a quick flick to dismiss the keyboard.
    static let flickDistance: CGFloat = 8
    static let flickVelocity: CGFloat = 320
    /// Downward motion must beat sideways motion by this ratio, so horizontal swipes (drawer, back, cursor) win.
    static let verticalRatio: CGFloat = 1.2

    /// True once a pan moves clearly downward rather than upward or sideways.
    static func shouldBegin(velocity: CGPoint) -> Bool {
        velocity.y > 0 && velocity.y > abs(velocity.x) * verticalRatio
    }

    /// True when the downward drag has gone far enough, or fast enough, to put the keyboard away.
    static func shouldDismiss(translation: CGPoint, velocity: CGPoint) -> Bool {
        guard translation.y > 0 else { return false }
        if translation.y >= distance, translation.y > abs(translation.x) { return true }
        return translation.y >= flickDistance && velocity.y >= flickVelocity && velocity.y > abs(velocity.x) * verticalRatio
    }
}

/// A downward drag anywhere over 问问 (the input bar, its edges, the conversation or the home) puts the keyboard away,
/// without getting in the way of horizontal swipes, text selection handles, or scrolling a tall draft back to its top.
private struct KeyboardDismissPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var dismiss: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = false
        var dismissed = false

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard enabled else { return false }
            guard let view = touch.view else { return true }
            if Self.isTextSelectionControl(view) { return false }
            if let textView = Self.editableTextView(containing: view), Self.canScrollUp(textView) { return false }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            return AskKeyboardDismiss.shouldBegin(velocity: pan.velocity(in: pan.view))
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Recognize alongside scroll views (the transcript and the input's own text view) so scrolling and
            // downward dismissal work seamlessly together.
            other.view is UIScrollView
        }

        private static func editableTextView(containing view: UIView) -> UITextView? {
            var current: UIView? = view
            while let candidate = current {
                if let textView = candidate as? UITextView, textView.isEditable { return textView }
                current = candidate.superview
            }
            return nil
        }

        private static func canScrollUp(_ scrollView: UIScrollView) -> Bool {
            guard scrollView.isScrollEnabled else { return false }
            let top = -scrollView.adjustedContentInset.top
            return scrollView.contentSize.height > scrollView.bounds.height + 1 && scrollView.contentOffset.y > top + 1
        }

        private static func isTextSelectionControl(_ view: UIView) -> Bool {
            var current: UIView? = view
            while let candidate = current {
                let name = String(describing: type(of: candidate))
                if name.contains("EditMenu") || name.contains("CalloutBar") || name.contains("TextSelection")
                    || name.contains("SelectionGrabber") || name.contains("SelectionHandle")
                    || name.contains("TextRangeView") || name.contains("Loupe") || name.contains("Magnifier") {
                    return true
                }
                current = candidate.superview
            }
            return false
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.enabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            context.coordinator.dismissed = false
            attemptDismiss(recognizer, coordinator: context.coordinator)
        case .changed:
            attemptDismiss(recognizer, coordinator: context.coordinator)
        case .ended:
            attemptDismiss(recognizer, coordinator: context.coordinator)
            context.coordinator.dismissed = false
        case .cancelled, .failed:
            context.coordinator.dismissed = false
        default:
            break
        }
    }

    private func attemptDismiss(_ recognizer: UIPanGestureRecognizer, coordinator: Coordinator) {
        guard !coordinator.dismissed else { return }
        let translation = recognizer.translation(in: recognizer.view)
        let velocity = recognizer.velocity(in: recognizer.view)
        guard AskKeyboardDismiss.shouldDismiss(translation: translation, velocity: velocity) else { return }
        coordinator.dismissed = true
        dismiss()
    }
}

/// SwiftUI's onAppear runs during the pop. Wait for the home to finish appearing before
/// asking its shared composer to participate in the keyboard's layout transition.
private struct AskHomeAppearance: UIViewControllerRepresentable {
    var didAppear: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.didAppear = didAppear }

    final class Controller: UIViewController {
        var didAppear: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            didAppear?()
        }
    }
}

/// Back to the page under this one, with a dot while another conversation has an answer not yet read.
private struct AskBackButton: View {
    var unread = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RoundIconButton(systemName: "chevron.backward", label: String(localized: "返回")) { dismiss() }
            .overlay(alignment: .topTrailing) { if unread { UnreadDot() } }
            .accessibilityValue(unread ? Text("有新回答") : Text(verbatim: ""))
            .accessibilityIdentifier("askBack")
    }
}

/// The one input's top edge on screen, for the conversation it floats over. Observed rather than handed down as a
/// value: a page pushed onto the stack keeps the values it was pushed with, and would keep room for the input where it
/// stood on the home, well up the screen.
@MainActor
@Observable
final class AskComposerEdge {
    var top: CGFloat = 0
}

/// A question on its way from the input to its place at the top of the conversation: two springs, across in
/// 0.42 s and up in 0.5 s, so it travels on a curve; its bubble fills in as it goes. Places are on screen
/// (`.global`): the conversation is pushed in a page of its own, outside any coordinate space named here.
@MainActor
@Observable
final class AskFlight {
    struct Trip: Equatable {
        var turnId: UUID
        var question: String
        var attachments: [AskAttachment]
        var from: CGRect
        var to: CGRect?
    }

    private(set) var trip: Trip?
    /// The turn whose question is on its way: set and cleared with `trip`, but not changed as its place is measured,
    /// so the conversation only redraws as a flight starts and ends.
    private(set) var flying: UUID?
    /// The input's text, where a question sets off.
    @ObservationIgnored var input: CGRect = .zero

    func start(_ turnId: UUID, question: String, attachments: [AskAttachment]) {
        guard input != .zero else { return }
        trip = Trip(turnId: turnId, question: question, attachments: attachments, from: input)
        flying = turnId
        // Never left hidden, should its bubble not be laid out.
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            land(turnId)
        }
    }

    /// Its bubble in the conversation was laid out: the flight ends where that bubble sits once the conversation has
    /// glided its turn to the top (`AskTranscript.land`). Again as it settles: a long question's fold shows a frame
    /// later.
    func measured(_ turnId: UUID, _ to: CGRect) {
        // A new conversation's page is laid out once before it is on screen, somewhere above it.
        guard var trip, trip.turnId == turnId, to.width > 0, to.minY > 0 else { return }
        // Measured again each frame the conversation glides, the same but for rounding.
        if let old = trip.to, abs(old.minX - to.minX) < 0.5, abs(old.minY - to.minY) < 0.5,
           abs(old.width - to.width) < 0.5, abs(old.height - to.height) < 0.5 { return }
        trip.to = to
        self.trip = trip
    }

    func land(_ turnId: UUID) {
        guard trip?.turnId == turnId else { return }
        trip = nil
        flying = nil
    }
}

private struct AskFlyingQuestion: View {
    @Environment(AskFlight.self) private var flight

    var body: some View {
        if let trip = flight.trip {
            GeometryReader { proxy in
                Flying(trip: trip, origin: proxy.frame(in: .global).origin) { flight.land(trip.turnId) }
            }
            .id(trip.turnId)
        }
    }

    /// Shown at once where the question was typed, so it never blinks out; it sets off once its place is known
    /// (a new conversation's page takes a moment to be laid out), and turns smoothly should that place move.
    private struct Flying: View {
        var trip: AskFlight.Trip
        /// This view's top leading corner on screen.
        var origin: CGPoint
        var landed: () -> Void
        @State private var arrived = false
        /// Where its words start inside the bubble: under the cards of what it carried.
        @State private var wordsTop = AskQuestionBubble.inset.height

        var body: some View {
            let inset = AskQuestionBubble.inset
            let from = trip.from.offsetBy(dx: -origin.x, dy: -origin.y)
            let to = trip.to?.offsetBy(dx: -origin.x, dy: -origin.y)
            // The bubble's corner: at the input, its words over the input's; landed, where the bubble will sit.
            let start = CGPoint(x: from.minX - inset.width, y: from.minY - wordsTop)
            let end = arrived ? to?.origin ?? start : start
            // The bubble and its cards fill in on the way.
            AskQuestionBubble(question: trip.question, attachments: trip.attachments, fill: arrived) { wordsTop = $0 }
                .animation(.easeOut(duration: 0.25), value: arrived)
                .frame(width: to?.width ?? from.width + 2 * inset.width, height: to?.height, alignment: .topLeading)
                .animation(.spring(duration: 0.42, bounce: 0)) { $0.offset(x: end.x) }
                .animation(.spring(duration: AskTranscript.landingTime, bounce: 0)) { $0.offset(y: end.y) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task(id: to != nil) {
                    guard to != nil else { return }
                    arrived = true
                    try? await Task.sleep(for: .seconds(AskTranscript.landingTime))
                    landed()
                }
        }
    }
}

/// A suggested question as it shows wherever it is offered: led by which way it points, its telling part in bold in
/// the same colour.
extension AskSuggestions.Kind {
    var icon: RowIcon {
        switch self {
        case .drop: RowIcon(symbol: "arrow.down.right", tint: Palette.bad, fill: Palette.badSoft)
        case .rise: RowIcon(symbol: "arrow.up.right", tint: Palette.up, fill: Palette.upSoft)
        case .reviews: RowIcon(symbol: "star", tint: Palette.warn, fill: Palette.warnSoft)
        case .compare: RowIcon(symbol: "chart.bar")
        case .general: RowIcon(symbol: "questionmark")
        }
    }

    func text(_ text: String, highlight: String?) -> AttributedString {
        var result = AttributedString(text)
        if let highlight, let range = result.range(of: highlight) {
            result[range].font = .system(size: 15, weight: .heavy)
            result[range].foregroundColor = self == .drop ? Palette.bad : self == .rise ? Palette.up : Palette.ink
        }
        return result
    }
}

/// The input at the bottom of 问问: what the question is about, if anything, a field, and a send button that stops a
/// running answer.
struct AskInput: View {
    /// What the next question is about, shown above the field with a way to take it away.
    struct Chip {
        var label: String
        var project: Project?
        var remove: () -> Void
    }

    @Binding var text: String
    @Bindable var dictation: AskDictation
    @State private var selection: TextSelection?
    @State private var followsVoice = false
    private var showsTail: Bool {
        !text.isEmpty && (dictation.phase != .idle || (followsVoice && !focused.wrappedValue))
    }
    @Environment(\.accent) private var accent
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Binding var photos: [AskPhoto]
    @Binding var loadingPhoto: Bool
    @Environment(AskStore.self) private var ask
    var placeholder: String
    var running: Bool
    var disabled: Bool
    var focused: FocusState<Bool>.Binding
    var chip: Chip?
    /// What the next question carries (`AskAttachment`), as chips above the field.
    var attachments: [AskAttachment] = []
    /// The allowance running low or out (`AskQuotaNotice`), along the top.
    var notice = false
    var stop: () -> Void
    var send: () -> Void
    var pick: (String) -> Void = { _ in }
    /// Opens the @ list.
    var attach: () -> Void = {}
    @Environment(AskFlight.self) private var flight

    /// Ways into what was brought here, inside the input until something is typed.
    private var suggestions: [String] {
        guard photos.isEmpty, !loadingPhoto, text.isEmpty, !(ask.isOut && ask.consented) else { return [] }
        return ask.attachedSuggestions
    }

    private var empty: Bool { photos.isEmpty && attachments.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let suggestions = suggestions
        VStack(alignment: .leading, spacing: 0) {
            if notice {
                AskQuotaNotice()
                Divider().overlay(Palette.line)
            }
            if let chip {
                HStack(spacing: 6) {
                    if let project = chip.project { ProjectBadge(project: project, size: 16) }
                    Text(chip.label).lineLimit(1)
                    Button(action: chip.remove) {
                        Image(systemName: "xmark").font(.metaIcon).foregroundStyle(Palette.mute)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("移除"))
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink2)
                .padding(.leading, 10)
                .padding(.trailing, 2)
                .frame(height: 30)
                .background(Palette.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.leading, 12)
                .padding(.top, 8)
                .transition(.opacity)
                .accessibilityIdentifier("askInputChip")
            }
            if !attachments.isEmpty {
                AskAttachmentChips(attachments: attachments) { ask.detach($0) }
            }
            if !suggestions.isEmpty && dictation.phase == .idle {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { index, question in
                        Button { pick(question) } label: {
                            Label {
                                Text(question).lineLimit(2).multilineTextAlignment(.leading)
                            } icon: {
                                Image(systemName: "arrow.turn.down.right").font(.metaIcon).foregroundStyle(Palette.mute)
                            }
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 18)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("askAttachedSuggestion-\(index)")
                    }
                }
                .padding(.top, 4)
                .transition(.opacity)
                Divider().overlay(Palette.line).padding(.horizontal, 16).padding(.top, 4)
            }
            if !photos.isEmpty {
                AskImagesView(sources: photos.map { .draft($0.id, $0.jpeg) }) { id in
                    photos.removeAll { $0.id == id }
                }
            }
            // Every button is a 36 pt mark in a 44 pt square, 7 pt in from the card's edge, on the last line of text.
            HStack(alignment: .bottom, spacing: 0) {
                if dictation.phase != .idle {
                    Button {
                        ask.model.feedback.tap()
                        dictation.discard()
                    } label: {
                        Image(systemName: "xmark").font(.navIcon)
                            .foregroundStyle(Palette.ink2).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.88))
                    .accessibilityLabel(Text("取消"))
                    .accessibilityIdentifier("askDiscardVoice")
                } else {
                    AskAttachmentMenu(photos: $photos, loading: $loadingPhoto,
                                      canAttachData: attachments.count < AskAttachment.limit, attachData: attach)
                        .id(ask.openId)
                        .id(ask.model.settings.demoMode)
                        .disabled(running || disabled)
                }
                TextField(voicePlaceholder, text: Binding(get: { text }, set: { value in
                    if dictation.phase == .idle { text = value }
                }), selection: $selection, axis: .vertical)
                    .font(.system(size: 16))
                    .lineLimit(1...5)
                    .focused(focused)
                    .foregroundStyle(showsTail ? Color.clear : Palette.ink)
                    .overlay(alignment: .bottomLeading) {
                        if showsTail {
                            // A non-focused field can keep its old scroll offset. Pin the complete
                            // hypothesis to its lower edge on every layout, even after shorter revisions.
                            Text(liveDraft)
                                .font(.system(size: 16))
                                .foregroundStyle(Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .clipped()
                    .onChange(of: focused.wrappedValue) { _, editing in
                        if editing { followsVoice = false }
                    }
                    .onChange(of: dictation.phase) { _, phase in
                        if phase == .idle { selection = TextSelection(insertionPoint: text.endIndex) }
                    }
                    .submitLabel(.send)
                    .onSubmit { if dictation.phase == .idle, !empty, !running, !disabled, !loadingPhoto { send() } }
                    .onChange(of: text) { old, value in
                        if value.isEmpty { followsVoice = false }
                        // "@" typed at the end, on its own or after a space, opens the list in its place; an email's
                        // "@" stays.
                        if value.count > old.count, value.hasPrefix(old), value.hasSuffix("@"),
                           value.dropLast().last.map(\.isWhitespace) ?? true,
                           dictation.phase == .idle, attachments.count < AskAttachment.limit {
                            text = String(value.dropLast())
                            attach()
                        }
                        if value.count > AskStore.maxQuestion { text = String(value.prefix(AskStore.maxQuestion)) }
                    }
                    // Where a question sent from here sets off.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flight.input = $0 }
                    .padding(.vertical, 13)
                    .disabled(disabled)
                    .allowsHitTesting(dictation.phase == .idle)
                    .accessibilityIdentifier("askInput")
                // Empty, the ink button speaks; once there is something to send it sends, and the microphone steps
                // aside to keep adding by voice.
                // Keep one hit target as the send button arrives beside it.
                voiceButton(primary: voiceLeads)
                if !voiceLeads {
                    sendButton
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(3)
            .animation(.snappy(duration: 0.2), value: voiceLeads)
        }
        .alert(item: $dictation.issue) { issue in
            if issue == .permission {
                Alert(title: Text(issue.message), primaryButton: .default(Text("设置")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }, secondaryButton: .cancel())
            } else {
                Alert(title: Text(issue.message))
            }
        }
        .onChange(of: disabled || running) { _, blocked in if blocked { dictation.cancel() } }
        // The shadow is the card's alone, not cast by the chip and buttons on it.
        .background {
            RoundedRectangle(cornerRadius: 25, style: .continuous).fill(Palette.card)
                .shadow(color: Palette.shadow.opacity(0.1), radius: 14, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 25, style: .continuous).strokeBorder(focused.wrappedValue ? Palette.faint : Palette.line))
        .animation(.snappy(duration: 0.2), value: chip == nil)
        .animation(.snappy(duration: 0.25), value: attachments)
        .animation(.snappy(duration: 0.25), value: suggestions)
        .animation(.snappy(duration: 0.25), value: notice)
    }
    private var liveDraft: AttributedString {
        var draft = AttributedString(text)
        let start = draft.characters.index(draft.endIndex, offsetBy: -min(dictation.tentativeCount, text.count))
        draft[start...].underlineStyle = Text.LineStyle(pattern: .solid, color: accent)
        return draft
    }

    private var voicePlaceholder: String {
        switch dictation.phase {
        case .preparing: String(localized: "正在准备听写…")
        case .listening: String(localized: "正在听…")
        default: placeholder
        }
    }

    /// Nothing typed, attached or being answered: the microphone takes the send button's place.
    private var voiceLeads: Bool { dictation.phase == .idle && empty && !running }

    private var sendButton: some View {
        Button {
            if running {
                ask.model.feedback.tap()
                stop()
            } else if dictation.phase == .listening {
                dictation.finish(then: send)
            } else {
                send()
            }
        } label: {
            Image(systemName: running ? "stop.fill" : "arrow.up")
                .font(running ? .system(size: 14, weight: .semibold) : .primaryIcon)
                .foregroundStyle(Palette.paper)
                .frame(width: 36, height: 36)
                .background(Palette.ink.opacity(running || !empty ? 1 : 0.22), in: Circle())
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.9))
        .disabled(!running && (empty || disabled || loadingPhoto || dictation.phase == .preparing || dictation.phase == .finishing))
        .accessibilityLabel(running ? Text("停止") : Text("发送"))
        .accessibilityIdentifier(running ? "askStop" : "askSend")
    }

    private var voiceOff: Bool {
        disabled || running || loadingPhoto || dictation.phase == .finishing || (dictation.phase == .idle && text.count >= AskStore.maxQuestion)
    }

    private func voiceButton(primary: Bool) -> some View {
        Button {
            switch dictation.phase {
            case .idle:
                ask.model.feedback.tap()
                focused.wrappedValue = false
                dictation.start(draft: text, locale: locale) {
                    text = $0
                    followsVoice = true
                }
            case .preparing:
                ask.model.feedback.tap()
                dictation.cancel()
            case .listening:
                ask.model.feedback.select()
                dictation.finish { focused.wrappedValue = true }
            case .finishing: break
            }
        } label: {
            Group {
                switch dictation.phase {
                case .preparing, .finishing: ProgressView().controlSize(.small)
                case .listening: VoiceStop(voice: dictation)
                case .idle: Image(systemName: "mic").font(primary ? .primaryIcon : .navIcon)
                }
            }
            .frame(width: 36, height: 36)
            .background(primary ? Palette.ink.opacity(voiceOff ? 0.22 : 1) : .clear, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.9))
        .foregroundStyle(primary ? Palette.paper : Palette.ink)
        .disabled(voiceOff)
        .accessibilityLabel(dictation.phase == .idle ? Text("语音输入") : dictation.phase == .preparing ? Text("取消") : Text("停止听写"))
        .accessibilityIdentifier("askMic")
    }

}

/// First live send or one custom sample question. Declining leaves the draft in the composer.
private struct AskConsentSheet: View {
    var sample: Bool
    var accept: () -> Void
    var decline: () -> Void
    @Environment(AskStore.self) private var ask
    @State private var details = false
    @State private var height: CGFloat = 320

    private var ownRecipient: String? {
        guard let model = ask.ownModel?.model else { return nil }
        if model.provider == .custom, let host = model.baseURL?.host() { return host }
        return model.provider.name
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(sample ? "使用本期额度？" : "允许向 AI 分享数据？").font(.title2.bold())
                if sample {
                    Text("仅将本次问题和示例数据经 snuffle.ai 发给 OpenAI 或 Anthropic，使用本期额度，不扣加油包。")
                } else if let recipient = ownRecipient {
                    Text("Snuffle 会把你的问题、相关数据和所选图片发给 \(recipient)。")
                } else {
                    Text("问问使用 OpenAI 或 Anthropic 的模型。提问时，我们会将回答所需的内容（你的问题、相关数据和所选图片）发送给相应服务商。")
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { links }
                    VStack(alignment: .leading) { links }
                }
                if details && !sample {
                    Text("AI 可能出错。").foregroundStyle(Palette.ink2)
                    Text(ask.ownModel == nil ? String(localized: "问题、附上的照片和回答所需的数据会经 snuffle.ai 发给 OpenAI 或 Anthropic。你连接的账号和密钥留在本机。") : String(localized: "问题、附上的照片和回答所需的数据会从这台 iPhone 直接发给你设置的模型。"))
                        .font(.subheadline)
                }
                Button(action: accept) {
                    Text(sample ? "仅允许这一次" : "允许").frame(maxWidth: .infinity, minHeight: 48)
                        .background(Palette.ink, in: Capsule()).foregroundStyle(Palette.paper)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("askConsent")
                Button(action: decline) {
                    Text("暂不").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("askConsentDecline")
            }
            .foregroundStyle(Palette.ink)
            .padding(22)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .disableVerticalToolbarIfAvailable()
        .presentationDetents([.height(height)])
        .presentationBackground(Palette.paper)
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var links: some View {
        if !sample { Button(details ? String(localized: "收起详情") : String(localized: "数据与服务商")) { details.toggle() } }
        Link("隐私政策", destination: URL(string: "https://snuffle.ai/privacy")!)
    }
}

/// 「为什么？」 beside a number that moved a lot.
struct WhyChip: View {
    var action: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        Button(action: action) {
            Text("为什么？")
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 7)
                .frame(height: 18)
                .background(accent, in: Capsule())
                // A bigger target than it looks.
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .padding(.vertical, -8)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// 问一问 on a project's page: up to three questions worth asking about it, and the way to ask something else.
struct AskProjectSection: View {
    var project: Project
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        let list = AskSuggestions.make(projects: [project], cache: model.cache, now: .now, limit: 3) { $0.title(in: $1) }
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "问一问"))
            CardGroup {
                ForEach(list) { suggestion in
                    AskEntryRow(text: suggestion.text, highlight: suggestion.highlight, kind: suggestion.kind) {
                        ask.ask(suggestion.text, about: project.id, from: .project)
                    }
                    RowDivider()
                }
                AskEntryRow(text: String(localized: "问点别的…"), kind: nil) { ask.openHome(scope: project.id) }
            }
        }
        .accessibilityIdentifier("askProjectSection")
    }
}

/// A question to ask in one tap, from a page outside 问问.
struct AskEntryRow: View {
    var text: String
    var highlight: String?
    var kind: AskSuggestions.Kind?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                // A suggestion leads with which way it points; the open question with 问问's own bubble.
                (kind?.icon ?? RowIcon(glyph: .trendBubble))
                    .accessibilityHidden(true)
                Text(attributed)
                    .font(.system(size: 15))
                    .foregroundStyle(kind == nil ? Palette.ink2 : Palette.ink)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.forward").font(.metaIcon).foregroundStyle(Palette.faint)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var attributed: AttributedString { (kind ?? .general).text(text, highlight: highlight) }
}

/// The only views that follow the audio envelope. Text layout and the conversation
/// update on recognition results, never on audio buffers.
private struct ComposerPerch: ViewModifier {
    /// How the cat waits on the home's input while nothing is typed: looking ahead, or at something.
    enum Resting { case ahead, look(CGPoint) }

    let voice: AskDictation
    @Binding var text: String
    /// Waiting on the home; nil while the person types, when it watches the caret.
    var resting: Resting?
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let active = voice.phase != .idle
        let listening = voice.phase == .listening
        let gaze: CGPoint? = switch resting {
        case nil: CatLife.caret(after: text)
        case .ahead: nil
        case .look(let point): point
        }
        let cat = active
            ? CatState(out: true, listening: true, voiceLevel: still || !listening ? 0 : voice.levels.last, gaze: CGPoint(x: 0.35, y: 0.2))
            : CatState(out: true, gaze: gaze, nudge: text.count)
        content
            .catPerch(.composer, width: 44, x: active ? 110 : -78, cat: cat)
            .overlay(alignment: .topLeading) {
                if active {
                    HStack(spacing: 3) {
                        ForEach(0..<5) { i in
                            let amplitude = listening ? voice.levels[i] : 0
                            Capsule().fill(Palette.ink)
                                .frame(width: 3, height: still ? 4 : 3 + amplitude * Double(18 - 4 * abs(i - 2)))
                                .opacity(still ? 0.35 + amplitude * 0.65 : 1)
                        }
                    }
                    .frame(height: 22)
                    .padding(.leading, 138)
                    .offset(y: -26)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .padding(.top, active ? 30 : 0)
            .task(id: listening) {
                while listening && !Task.isCancelled {
                    voice.sampleLevel()
                    try? await Task.sleep(for: .milliseconds(67))
                }
            }
    }
}

private struct VoiceStop: View {
    let voice: AskDictation
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        RoundedRectangle(cornerRadius: 3).fill(Palette.onAccent)
            .frame(width: 12, height: 12)
            .frame(width: 36, height: 36)
            .background(accent, in: Circle())
            .background {
                Circle().fill(accent.opacity(0.36))
                    .scaleEffect(still ? 1 : 1 + 0.27 * (voice.levels.last ?? 0))
            }
    }
}
