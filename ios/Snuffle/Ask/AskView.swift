import SnuffleKit
import SwiftUI

/// Where 问问 is, over its home: the list of every conversation, or one conversation.
enum AskRoute: Hashable {
    case all
    case conversation(UUID)
}

/// 问问: a home with the latest conversations and the questions worth asking near the thumb, and each conversation
/// pushed over it, with a way back. Asking from the home opens the new conversation in place, under the same input;
/// the tab bar stays, so the numbers on the other tabs are one tap away while an answer comes.
struct AskView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(\.tabBarClearance) private var clearance
    @Environment(\.keyboardShown) private var keyboardShown
    @Environment(\.pageShown) private var shown
    @State private var flight = AskFlight()
    @State private var path: [AskRoute] = []
    @State private var text = ""
    private var dictation: AskDictation { ask.dictation }
    @Environment(\.scenePhase) private var scenePhase
    @State private var photos: [AskPhoto] = []
    @State private var accepted: AskStore.Waiting?
    @State private var loadingPhoto = false
    @State private var feedbackSent = false
    @State private var receipt: UUID?
    @State private var settingsShown = false
    @State private var composerHeight: CGFloat = 0
    /// The input's top edge on screen: it rides up with the keyboard, which a conversation stays behind.
    @State private var composerTop: CGFloat = 0
    /// The @ list is open.
    @State private var picking = false
    @State private var resumeTypingAfterPicker = false
    /// Bumped on each question sent, for its tap.
    @State private var sent = 0
    @State private var focusOnHomeArrival = false
    @FocusState private var focused: Bool

    private var conversation: AskConversation? { ask.openId.flatMap { ask.conversation($0) } }
    private var running: AskTurn? { conversation?.turns.last { $0.isRunning } }
    private var scope: UUID? { ask.scope.flatMap { id in model.projects.contains { $0.id == id } ? id : nil } }
    /// The conversation on top of the pages, if one is.
    private var pathConversation: UUID? {
        if case .conversation(let id)? = path.last { id } else { nil }
    }
    /// The input belongs to the home and to a conversation, not to the list, which has its own search field.
    private var showsComposer: Bool { path.last != .all }

    var body: some View {
        @Bindable var ask = ask
        NavigationStack(path: $path) {
            home
                .navigationDestination(for: AskRoute.self) { route in
                    switch route {
                    case .all:
                        AskConversationList { open($0, from: .list) }
                    case .conversation(let id):
                        conversationPage(id)
                    }
                }
        }
        // Anchor the shared composer to the tab's available height, including keyboard avoidance,
        // even while the outgoing transcript extends behind the keyboard.
        .frame(minHeight: 0, maxHeight: .infinity)
        .background(Palette.paper)
        .overlay(alignment: .bottom) {
            if showsComposer {
                composer.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsComposer)
        .overlay(alignment: .bottom) {
            if shown && !keyboardShown && dictation.phase != .idle {
                RefreshNoticeBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, composerHeight + 12)
            }
        }
        .overlay { AskFlyingQuestion() }
        .environment(flight)
        .sensoryFeedback(trigger: sent) { _, _ in
            model.settings.haptics ? .impact(weight: .light, intensity: 0.7) : nil
        }
        // The pages follow the conversation open in the store: a question asked, an answer landing, a shortcut.
        // One opens in place, the question flying up from the input rather than the page sliding in; going home
        // slides back.
        .onChange(of: ask.openId, initial: true) { _, id in
            guard id != pathConversation else { return }
            guard let id else { return path.removeAll() }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                path = (path.first == .all ? [.all] : []) + [.conversation(id)]
            }
        }
        // And the store follows the pages: back, the edge swipe, a conversation opened from a list.
        .onChange(of: path) { _, _ in
            if ask.openId != pathConversation { ask.open(pathConversation) }
            if !focusOnHomeArrival { focused = false }
        }
        .onChange(of: ask.homeToken) { path.removeAll() }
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
        .task(id: shown && ask.consented && scenePhase == .active) {
            if shown, ask.consented, scenePhase == .active { await ask.refreshAccount() }
        }
        .onChange(of: shown) {
            if !shown {
                focusOnHomeArrival = false
                dictation.cancel()
            }
        }
        .onChange(of: scenePhase) { if scenePhase == .background { dictation.cancel() } }
        .onChange(of: settingsShown || tasks.listShown || ask.memory.listShown || ask.feedbackTurn != nil || ask.waiting != nil) { _, presented in
            if presented { dictation.cancel() }
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: ask.openId) { _, _ in
            dictation.cancel()
            photos.removeAll()
            loadingPhoto = false
        }
        .alert("无法保存照片", isPresented: Binding(get: { ask.photoWriteFailed }, set: { ask.photoWriteFailed = $0 })) {
            Button("好") {}
        }
        .sheet(item: Binding(get: { shown ? ask.waiting : nil }, set: { if $0 == nil { ask.cancelWaiting() } }),
               onDismiss: resumeAcceptedQuestion) { _ in
            AskConsentSheet {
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
            AskAttachPicker(projects: ask.projects(for: conversation?.projectId ?? scope), conversation: conversation)
        }
        .askPanel(isPresented: $settingsShown)
    }

    /// Opens a conversation from a list on 问问, sliding it in over the list.
    private func open(_ id: UUID, from list: Analytics.AskListEntry) {
        Analytics.askConversationOpened(from: list)
        path.append(.conversation(id))
    }

    // MARK: Home

    private var home: some View {
        VStack(spacing: 0) {
            homeHeader
            AskStart(scope: scope, bottomInset: composerHeight + 16) {
                open($0, from: .home)
            } showAll: {
                path.append(.all)
            }
            .frame(maxHeight: .infinity)
        }
        .background(Palette.paper)
        .background {
            AskHomeAppearance {
                guard focusOnHomeArrival else { return }
                focusOnHomeArrival = false
                if path.isEmpty && shown { focused = true }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var homeHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("问问").font(Typeface.title(34)).foregroundStyle(Palette.ink)
                .lineLimit(1)
                .fixedSize()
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
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    // MARK: Conversation

    @ViewBuilder
    private func conversationPage(_ id: UUID) -> some View {
        VStack(spacing: 0) {
            if let conversation = ask.conversation(id) {
                conversationHeader(conversation)
                AskTranscript(conversation: conversation, composerTop: composerTop,
                              followUps: id == ask.openId ? followUps : []) {
                    send($0, from: .followUp)
                }
                .frame(maxHeight: .infinity)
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

    /// Back to where it was opened from, with a dot while another conversation has an answer not yet read; the task's
    /// name or the first question; and a new question, asked from the home.
    private func conversationHeader(_ conversation: AskConversation) -> some View {
        HStack(spacing: 10) {
            AskBackButton(unread: ask.conversations.contains { $0.unread && $0.id != conversation.id })
            title(of: conversation)
                .frame(maxWidth: .infinity)
            RoundIconButton(systemName: "square.and.pencil", label: String(localized: "新对话")) {
                focusOnHomeArrival = true
                ask.goHome()
            }
            .accessibilityIdentifier("askNew")
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    /// The task's name or the first question, with what it is about.
    private func title(of conversation: AskConversation) -> some View {
        HStack(spacing: 7) {
            if let id = conversation.taskId {
                TaskBadge(kind: tasks.task(id)?.kind ?? .brief, size: 22)
            } else if let project = ask.project(conversation.projectId) {
                ProjectBadge(project: project, size: 22)
            }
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
    /// the cat sits while the person types.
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
        .modifier(ComposerPerch(voice: dictation, text: $text))
        .padding(.horizontal, 12)
        // Clear of the cat's ears over the refresh button; on the keys while they are up.
        .padding(.bottom, keyboardShown ? 8 : clearance + 16)
        // On screen: a conversation is pushed in a page of its own, outside any coordinate space named here.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            composerHeight = frame.height
            composerTop = frame.minY
        }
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
        guard conversation == nil, ask.attached.isEmpty, let project = ask.project(scope) else { return nil }
        return AskInput.Chip(label: project.name, project: project) { ask.scope = nil }
    }

    /// The newest answer's questions to go on with, at its foot in the conversation. Not while something attached
    /// waits to be asked about, nor when no question can be asked.
    private var followUps: [String] {
        guard ask.attached.isEmpty, ask.consented, !ask.isOut, let last = conversation?.turns.last, last.status == .done else { return [] }
        return last.answer?.followUps ?? []
    }

    private func resumeAcceptedQuestion() {
        guard let pending = accepted else { return }
        accepted = nil
        guard ask.ask(pending.question, about: pending.projectId, in: pending.conversationId,
                      attachments: pending.attachments, photos: pending.photos, from: pending.entry) != nil else { return }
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
            turnId = ask.ask(question, about: projects.count == 1 ? projects.first.flatMap { $0 } : scope, attachments: attached, photos: attachments, from: entry)
        }
        guard let turnId else { return }
        photos.removeAll()
        ask.clearAttached()
        if attachments.isEmpty {
            flight.start(turnId, question: question.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attached)
            sent += 1
        }
        text = ""
        // Off the keyboard now, with the rest of what sending changes, rather than in the middle of the glide.
        focused = false
    }
}

/// 问问's home below its header: the brief on offer, the latest conversations and the questions worth asking from the
/// last refresh, low on the screen where the thumb is.
private struct AskStart: View {
    var scope: UUID?
    var bottomInset: CGFloat
    var open: (UUID) -> Void
    var showAll: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @AppStorage("briefOfferHidden") private var briefOfferHidden = false

    /// Conversations on the home; the rest are a tap away, in the list.
    static let recent = 3

    private var projects: [Project] { ask.projects(for: scope) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                briefOffer
                recent
                suggestions
            }
            .padding(.horizontal, 16)
            // Inside the content rather than as a margin: the bottom anchor below lines up the content's own end.
            .padding(.bottom, bottomInset)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        // Short, it sits at the bottom; long, it opens at the bottom.
        .defaultScrollAnchor(.bottom)
        .overlay(alignment: .bottom) { AskScrim(height: bottomInset) }
        #if DEBUG
        .task { await askAtLaunch() }
        #endif
    }

    #if DEBUG
    private static var askedAtLaunch = false

    /// `-askSuggestion rise` asks the first question worth asking of that kind once, when the page first shows:
    /// `marketing/app-store/capture.sh` takes the answer for the App Store screenshots.
    private func askAtLaunch() async {
        guard !Self.askedAtLaunch, let kind = UserDefaults.standard.string(forKey: "askSuggestion").flatMap(AskSuggestions.Kind.init) else { return }
        Self.askedAtLaunch = true
        try? await Task.sleep(for: .seconds(1))
        let list = AskSuggestions.make(projects: projects, cache: model.cache, now: .now) { $0.title(in: $1) }
        guard let suggestion = list.first(where: { $0.kind == kind }) else { return }
        ask.ask(suggestion.question(in: projects, scoped: scope != nil), about: suggestion.projectId ?? scope, from: .suggestion)
    }
    #endif

    /// The brief, offered until the person has a task or waves it off.
    @ViewBuilder
    private var briefOffer: some View {
        if tasks.tasks.isEmpty, !briefOfferHidden, tasks.canAdd {
            Button {
                tasks.add(TaskStore.briefTemplate(), via: .template)
                tasks.listShown = true
            } label: {
                HStack(spacing: 12) {
                    TaskBadge(kind: .brief)
                    Text("每天 8 点给我发早报")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "plus").font(.metaIcon).foregroundStyle(Palette.mute)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("不再显示", systemImage: "eye.slash") { briefOfferHidden = true }
            }
            .accessibilityIdentifier("askBriefOffer")
        }
    }

    /// The latest conversations, scheduled tasks' among them, and the way to all of them past the first few.
    @ViewBuilder
    private var recent: some View {
        let all = ask.conversations
        if !all.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel(String(localized: "最近"))
                if all.count > Self.recent {
                    Button(action: showAll) {
                        HStack(spacing: 3) {
                            Text("全部 \(min(all.count, AskStore.keep))")
                            Image(systemName: "chevron.forward").font(.metaIcon)
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .frame(minHeight: 32)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("askAll")
                }
            }
            .padding(.top, 4)
            CardGroup {
                ForEach(Array(all.prefix(Self.recent).enumerated()), id: \.element.id) { index, conversation in
                    if index > 0 { RowDivider() }
                    Button { open(conversation.id) } label: {
                        RecentRow(conversation: conversation, project: ask.project(conversation.projectId))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("删除", systemImage: "trash", role: .destructive) { ask.delete(conversation.id) }
                    }
                    .accessibilityIdentifier("askRecent-\(index)")
                }
            }
        }
    }

    @ViewBuilder
    private var suggestions: some View {
        let list = AskSuggestions.make(projects: projects, cache: model.cache, now: .now) { $0.title(in: $1) }
        if !list.isEmpty {
            SectionLabel(String(localized: "值得问")).padding(.top, 4)
            CardGroup {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, suggestion in
                    if index > 0 { RowDivider() }
                    Button {
                        ask.ask(suggestion.question(in: projects, scoped: scope != nil), about: suggestion.projectId ?? scope, from: .suggestion)
                    } label: {
                        SuggestionRow(suggestion: suggestion, about: about(suggestion))
                    }
                    .buttonStyle(.plain)
                    .disabled(ask.isOut && ask.consented)
                    .accessibilityIdentifier("askSuggestion-\(index)")
                }
            }
        }
    }

    /// What a suggestion is about, over its question, when the home covers more than one project.
    private func about(_ suggestion: AskSuggestions.Suggestion) -> String? {
        guard scope == nil, projects.count > 1 else { return nil }
        if let project = ask.project(suggestion.projectId) { return project.name }
        return suggestion.kind == .compare ? String(localized: "\(projects.count) 个项目") : String(localized: "全部项目")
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
            .overlay(alignment: .topTrailing) {
                if unread {
                    Circle().fill(Palette.ink).frame(width: 9, height: 9)
                        .padding(2)
                        .background(Palette.paper, in: Circle())
                        .offset(x: 1, y: -1)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(unread ? Text("有新回答") : Text(verbatim: ""))
            .accessibilityIdentifier("askBack")
    }
}

/// Every conversation on this phone, today's first, found by what was asked or answered; swiping one away deletes it.
private struct AskConversationList: View {
    var open: (UUID) -> Void
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        let found = matches
        let today = found.filter { Calendar.current.isDateInToday($0.updatedAt) }
        let earlier = found.filter { !Calendar.current.isDateInToday($0.updatedAt) }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                AskBackButton()
                PageTitle(title: String(localized: "对话"))
                searchField
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 6)
            List {
                if !today.isEmpty { section(String(localized: "今天"), today, offset: 0) }
                if !earlier.isEmpty { section(String(localized: "更早"), earlier, offset: today.count) }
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
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .contentMargins(.top, 8, for: .scrollContent)
            .clearsTabBar()
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .swipesBack()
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
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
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

    private func section(_ title: String, _ conversations: [AskConversation], offset: Int) -> some View {
        Section {
            ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                Button {
                    searching = false
                    open(conversation.id)
                } label: {
                    RecentRow(conversation: conversation, project: ask.project(conversation.projectId))
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Palette.card)
                .listRowSeparatorTint(Palette.line)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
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

/// A question worth asking, its telling part in bold: led by which way it points, and, when the home covers more
/// than one project, what it is about over it.
private struct SuggestionRow: View {
    var suggestion: AskSuggestions.Suggestion
    var about: String?

    var body: some View {
        HStack(spacing: 12) {
            suggestion.kind.icon
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let about {
                    Text(verbatim: about)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.mute)
                        .lineLimit(1)
                }
                Text(attributed)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.up.forward").font(.metaIcon).foregroundStyle(Palette.faint)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var attributed: AttributedString { suggestion.kind.text(suggestion.text, highlight: suggestion.highlight) }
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

/// A conversation in a list: the task or project it is about, its name or first question, and when it last moved.
private struct RecentRow: View {
    @Environment(TaskStore.self) private var tasks
    var conversation: AskConversation
    var project: Project?

    var body: some View {
        HStack(spacing: 12) {
            badge
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: conversation.unread ? .bold : .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(project?.name ?? String(localized: "全部项目"))
                    Text(verbatim: "·")
                    if conversation.isRunning {
                        Text("正在回答…")
                    } else {
                        Text(conversation.updatedAt, format: .relative(presentation: .named))
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if conversation.unread {
                Circle().fill(Palette.ink).frame(width: 8, height: 8).accessibilityLabel(Text("有新回答"))
            }
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var badge: some View {
        if let id = conversation.taskId {
            TaskBadge(kind: tasks.task(id)?.kind ?? .brief, size: 30)
        } else if let project {
            ProjectBadge(project: project, size: 30)
        } else {
            AllProjectsBadge(size: 30)
        }
    }

    /// A task's conversation goes by the task's name; one whose task was deleted keeps its first run's title.
    private var title: String {
        conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name) ?? conversation.title
    }
}

/// Every project at once: the first two projects' badges, one over the other.
private struct AllProjectsBadge: View {
    var size: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        let projects = model.projects.prefix(2)
        let small = size * 0.7
        ZStack {
            ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                ProjectBadge(project: project, size: small)
                    .padding(1.5)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: (small + 3) * 0.29, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: index == 0 ? .topLeading : .bottomTrailing)
                    .zIndex(Double(-index))
            }
        }
        .frame(width: size + 2, height: size + 2)
        .accessibilityHidden(true)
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
        guard photos.isEmpty, !loadingPhoto, text.isEmpty, ask.consented, !ask.isOut else { return [] }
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
                    Button { dictation.discard() } label: {
                        Image(systemName: "xmark").font(.navIcon)
                            .foregroundStyle(Palette.ink2).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("取消"))
                    .accessibilityIdentifier("askDiscardVoice")
                } else {
                    AskAttachmentMenu(photos: $photos, loading: $loadingPhoto,
                                      canAttachData: attachments.count < AskAttachment.limit, attachData: attach)
                        .id(ask.openId)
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
            if running { stop() } else if dictation.phase == .listening { dictation.finish(then: send) } else { send() }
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
        .buttonStyle(.plain)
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
                focused.wrappedValue = false
                dictation.start(draft: text, locale: locale) {
                    text = $0
                    followsVoice = true
                }
            case .preparing: dictation.cancel()
            case .listening: dictation.finish { focused.wrappedValue = true }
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
        .buttonStyle(.plain)
        .foregroundStyle(primary ? Palette.paper : Palette.ink)
        .disabled(voiceOff)
        .accessibilityLabel(dictation.phase == .idle ? Text("语音输入") : dictation.phase == .preparing ? Text("取消") : Text("停止听写"))
        .accessibilityIdentifier("askMic")
    }

}

/// First send only. Declining leaves the draft in the composer.
private struct AskConsentSheet: View {
    var accept: () -> Void
    var decline: () -> Void
    @Environment(AskStore.self) private var ask
    @State private var details = false
    @State private var height: CGFloat = 320

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("允许向 AI 分享数据？").font(.title2.bold())
                Text("为了回答你的问题，Snuffle 会向 AI 服务商发送你的提问、相关上下文和你选择的图片。")
                Text("AI 可能出错。").foregroundStyle(Palette.ink2)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { links }
                    VStack(alignment: .leading) { links }
                }
                if details {
                    Text(ask.ownModel == nil ? String(localized: "问题、附上的照片和回答所需的数据会经 snuffle.ai 发给 OpenAI 或 Anthropic。你连接的账号和密钥留在本机。") : String(localized: "问题、附上的照片和回答所需的数据会从这台 iPhone 直接发给你设置的模型。"))
                        .font(.subheadline)
                }
                Button(action: accept) {
                    Text("允许").frame(maxWidth: .infinity, minHeight: 48)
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
        .presentationDetents([.height(height)])
        .presentationBackground(Palette.paper)
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var links: some View {
        Button(details ? String(localized: "收起详情") : String(localized: "数据与服务商")) { details.toggle() }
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
    let voice: AskDictation
    @Binding var text: String
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let active = voice.phase != .idle
        let listening = voice.phase == .listening
        let cat = active
            ? CatState(out: true, listening: true, voiceLevel: still || !listening ? 0 : voice.levels.last, gaze: CGPoint(x: 0.35, y: 0.2))
            : CatState(out: true, gaze: CatLife.caret(after: text), nudge: text.count)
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
