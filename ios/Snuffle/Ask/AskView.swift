import SnuffleKit
import SwiftUI

/// 问问: the tab is the conversation. With none open it offers questions worth asking near the thumb; asking one,
/// or typing, turns it into the conversation, under the same header and over the same input. Past conversations are
/// in the history sheet; the tab bar stays, so the numbers on the other tabs are one tap away while an answer comes.
struct AskView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(\.tabBarClearance) private var clearance
    @Environment(\.keyboardShown) private var keyboardShown
    @Environment(\.pageShown) private var shown
    @State private var flight = AskFlight()
    @State private var text = ""
    private var dictation: AskDictation { ask.dictation }
    @Environment(\.scenePhase) private var scenePhase
    @State private var photos: [AskPhoto] = []
    @State private var accepted: AskStore.Waiting?
    @State private var loadingPhoto = false
    @State private var feedbackSent = false
    @State private var receipt: UUID?
    @State private var settingsShown = false
    @State private var history = false
    @State private var composerHeight: CGFloat = 0
    /// Bumped on each question sent, for its tap.
    @State private var sent = 0
    @FocusState private var focused: Bool

    private var conversation: AskConversation? { ask.openId.flatMap { ask.conversation($0) } }
    private var running: AskTurn? { conversation?.turns.last { $0.isRunning } }
    private var scope: UUID? { ask.scope.flatMap { id in model.projects.contains { $0.id == id } ? id : nil } }

    var body: some View {
        @Bindable var ask = ask
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(AskFlight.space)).maxY } action: { flight.top = $0 }
            Group {
                if let conversation {
                    AskTranscript(conversation: conversation, bottomInset: composerHeight + 16, followUps: followUps) {
                        send($0, from: .followUp)
                    }
                    .id(conversation.id)
                } else {
                    AskStart(scope: scope, bottomInset: composerHeight + 16)
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .top) {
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
            .transition(.opacity)
        }
        .animation(.easeOut(duration: 0.2), value: conversation?.id)
        .background(Palette.paper)
        .overlay(alignment: .bottom) { composer }
        .overlay(alignment: .bottom) {
            if shown && !keyboardShown && dictation.phase != .idle {
                RefreshNoticeBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, composerHeight + 12)
            }
        }
        .overlay { AskFlyingQuestion() }
        .coordinateSpace(.named(AskFlight.space))
        .environment(flight)
        .sensoryFeedback(trigger: sent) { _, _ in
            model.settings.haptics ? .impact(weight: .light, intensity: 0.7) : nil
        }
        // A number held down on another tab: type the question about it.
        .onChange(of: ask.quote, initial: true) { _, quote in
            if quote != nil { focused = true }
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
        .onChange(of: shown) { if !shown { dictation.cancel() } }
        .onChange(of: scenePhase) { if scenePhase == .background { dictation.cancel() } }
        .onChange(of: history || settingsShown || tasks.listShown || ask.memory.listShown || ask.feedbackTurn != nil || ask.waiting != nil) { _, presented in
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
        .sheet(isPresented: $settingsShown) {
            NavigationStack { AskSettingsView() }
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $history) { AskHistorySheet() }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if let conversation {
            HStack(spacing: 10) {
                RoundIconButton(systemName: "clock.arrow.circlepath", label: String(localized: "对话记录")) { history = true }
                    .overlay(alignment: .topTrailing) { if hasOtherUnread { unreadDot } }
                    .accessibilityIdentifier("askHistory")
                title(of: conversation)
                    .frame(maxWidth: .infinity)
                settingsButton(compact: true)
                RoundIconButton(systemName: "square.and.pencil", label: String(localized: "新对话")) {
                    focused = false
                    ask.open(nil)
                }
                .accessibilityIdentifier("askNew")
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 6)
        } else {
            HStack(alignment: .center, spacing: 10) {
                Text("问问").font(Typeface.title(34)).foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .fixedSize()
                if model.marksDemo {
                    Text("示例").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).fixedSize()
                }
                Spacer(minLength: 8)
                settingsButton(compact: false)
                RoundIconButton(systemName: tasks.tasks.contains { !$0.paused } ? "alarm.fill" : "alarm", label: String(localized: "定时")) {
                    tasks.listShown = true
                }
                .accessibilityIdentifier("askTasks")
                if !ask.conversations.isEmpty {
                    RoundIconButton(systemName: "clock.arrow.circlepath", label: String(localized: "对话记录")) { history = true }
                        .overlay(alignment: .topTrailing) { if ask.hasUnread { unreadDot } }
                        .accessibilityIdentifier("askHistory")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }

    private func settingsButton(compact: Bool) -> some View {
        AskQuotaButton(compact: compact) {
            focused = false
            Analytics.askSettingsOpened(compact ? .conversation : .home)
            settingsShown = true
        }
    }

    private var hasOtherUnread: Bool { ask.conversations.contains { $0.unread && $0.id != ask.openId } }

    private var unreadDot: some View {
        Circle().fill(Palette.ink).frame(width: 9, height: 9)
            .padding(2)
            .background(Palette.paper, in: Circle())
            .offset(x: 1, y: -1)
            .accessibilityLabel(Text("有新回答"))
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
            notice: ask.consented && running == nil && ask.account != nil && (ask.isOut || ask.showsLow),
            suggestions: quoteSuggestions
        ) {
            if let running { ask.stop(running.id) }
        } send: {
            send(text, from: ask.quote != nil ? .quote : conversation == nil ? .typed : .followUp, attachments: photos)
        } pick: {
            send($0, from: .quote)
        }
        .modifier(ComposerPerch(voice: dictation, text: text))
        .padding(.horizontal, 12)
        // Clear of the cat's ears over the refresh button; on the keys while they are up.
        .padding(.bottom, keyboardShown ? 8 : clearance + 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
    }

    private var placeholder: String {
        if ask.isOut, ask.consented { return String(localized: "额度恢复后再问") }
        return conversation == nil || ask.quote != nil ? String(localized: "问问你的数据…") : String(localized: "接着问…")
    }

    /// What the next question is about: a number brought from another tab, or the project 问问 was opened for.
    private var chip: AskInput.Chip? {
        if let quote = ask.quote {
            return AskInput.Chip(label: quote.label, project: ask.project(quote.projectId)) { ask.quote = nil }
        }
        if conversation == nil, let project = ask.project(scope) {
            return AskInput.Chip(label: project.name, project: project) { ask.scope = nil }
        }
        return nil
    }

    /// Ways into the number brought here, inside the input until something is typed.
    private var quoteSuggestions: [String] {
        guard photos.isEmpty, !loadingPhoto, let quote = ask.quote, text.isEmpty, ask.consented, !ask.isOut else { return [] }
        return quote.suggestions
    }

    /// The newest answer's questions to go on with, at its foot in the conversation. Not while a number brought
    /// here waits to be asked about (its own ways in are in the input), nor when no question can be asked.
    private var followUps: [String] {
        guard ask.quote == nil, ask.consented, !ask.isOut, let last = conversation?.turns.last, last.status == .done else { return [] }
        return last.answer?.followUps ?? []
    }

    private func resumeAcceptedQuestion() {
        guard let pending = accepted else { return }
        accepted = nil
        guard ask.ask(pending.question, about: pending.projectId, in: pending.conversationId,
                      quote: pending.quote, reference: pending.reference, photos: pending.photos, from: pending.entry) != nil else { return }
        text = ""
        photos.removeAll()
        ask.quote = nil
        focused = false
    }

    /// Asks in the open conversation, or starts one; the question flies up from the input to where it will sit.
    private func send(_ question: String, from entry: Analytics.AskEntry, attachments: [AskPhoto] = []) {
        dictation.cancel()
        let quote = ask.quote
        let turnId: UUID?
        if let conversation, quote == nil {
            turnId = ask.ask(question, about: conversation.projectId, in: conversation.id, photos: attachments, from: entry)
        } else {
            turnId = ask.ask(question, about: quote?.projectId ?? scope, quote: quote?.label, reference: quote?.reference, photos: attachments, from: entry)
        }
        guard let turnId else { return }
        photos.removeAll()
        ask.quote = nil
        if attachments.isEmpty {
            flight.start(turnId, question: question.trimmingCharacters(in: .whitespacesAndNewlines), quote: quote?.label)
            sent += 1
        }
        text = ""
        // Off the keyboard once the question is on its way.
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            focused = false
        }
    }
}

/// 问问 with no conversation open: the brief on offer, what
/// 问问 keeps in mind and the questions worth asking from the last refresh, low on the screen where the thumb is.
private struct AskStart: View {
    var scope: UUID?
    var bottomInset: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @AppStorage("briefOfferHidden") private var briefOfferHidden = false

    private var projects: [Project] { ask.projects(for: scope) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                briefOffer
                memoryRow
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
                    Image(systemName: "plus").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.mute)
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

    /// What 问问 keeps in mind, once it keeps something: the way to see and change it.
    @ViewBuilder
    private var memoryRow: some View {
        let count = ask.memory.notes.count
        if count > 0 {
            Button { ask.memory.listShown = true } label: {
                HStack(spacing: 12) {
                    RowIcon(symbol: "brain")
                    Text("问问记得的事")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Format.number(count)).font(.system(size: 15)).foregroundStyle(Palette.ink2)
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.faint)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("askMemory")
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
                        SuggestionRow(suggestion: suggestion, project: scope == nil ? ask.project(suggestion.projectId) : nil)
                    }
                    .buttonStyle(.plain)
                    .disabled(ask.isOut && ask.consented)
                    .accessibilityIdentifier("askSuggestion-\(index)")
                }
            }
        }
    }
}

/// Every conversation on this phone, today's first; tapping one opens it in the tab.
private struct AskHistorySheet: View {
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let all = Array(ask.conversations.prefix(AskStore.keep))
        let today = all.filter { Calendar.current.isDateInToday($0.updatedAt) }
        let earlier = all.filter { !Calendar.current.isDateInToday($0.updatedAt) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("对话").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                    Spacer()
                    RoundIconButton(systemName: "square.and.pencil", label: String(localized: "新对话")) {
                        ask.open(nil)
                        dismiss()
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
                if !today.isEmpty { group(String(localized: "今天"), today, offset: 0) }
                if !earlier.isEmpty { group(String(localized: "更早"), earlier, offset: today.count) }
                Label("只在本机", systemImage: "iphone")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.mute)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Palette.paper)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func group(_ title: String, _ conversations: [AskConversation], offset: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            CardGroup {
                ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                    if index > 0 { RowDivider() }
                    Button {
                        ask.open(conversation.id)
                        dismiss()
                    } label: {
                        RecentRow(conversation: conversation, project: ask.project(conversation.projectId), current: conversation.id == ask.openId)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("删除", systemImage: "trash", role: .destructive) { ask.delete(conversation.id) }
                    }
                    .accessibilityIdentifier("askRecent-\(offset + index)")
                }
            }
        }
    }
}

/// A question on its way from the input to its place at the top of the conversation: two springs, across in
/// 0.42 s and up in 0.5 s, so it travels on a curve; its bubble fills in as it goes.
@MainActor
@Observable
final class AskFlight {
    nonisolated static let space = "ask"

    struct Trip: Equatable {
        var turnId: UUID
        var question: String
        var quote: String?
        var from: CGRect
        var to: CGRect?
    }

    private(set) var trip: Trip?
    /// The bottom of the header, where a new question comes to rest; and the input's text, where it sets off.
    @ObservationIgnored var top: CGFloat = 0
    @ObservationIgnored var input: CGRect = .zero

    func start(_ turnId: UUID, question: String, quote: String?) {
        guard input != .zero else { return }
        trip = Trip(turnId: turnId, question: question, quote: quote, from: input)
        // Never left hidden, should its bubble not be laid out.
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            land(turnId)
        }
    }

    /// Its bubble in the conversation was laid out: the flight ends where that bubble will sit once the conversation
    /// has scrolled it to the top.
    func measured(_ turnId: UUID, _ frame: CGRect) {
        guard var trip, trip.turnId == turnId, trip.to == nil, frame.width > 0 else { return }
        trip.to = CGRect(x: frame.minX, y: top + 8, width: frame.width, height: frame.height)
        self.trip = trip
    }

    func land(_ turnId: UUID) {
        if trip?.turnId == turnId { trip = nil }
    }
}

private struct AskFlyingQuestion: View {
    @Environment(AskFlight.self) private var flight

    var body: some View {
        if let trip = flight.trip, let to = trip.to {
            Flying(trip: trip, to: to) { flight.land(trip.turnId) }
                .id(trip.turnId)
        }
    }

    private struct Flying: View {
        var trip: AskFlight.Trip
        var to: CGRect
        var landed: () -> Void
        @State private var arrived = false

        var body: some View {
            // The input's text sits 14 and 10 in from where its bubble's text will be.
            let dx = trip.from.minX - (to.minX + 14)
            let dy = trip.from.minY - (to.minY + 10)
            AskQuestionBubble(question: trip.question, quote: trip.quote, fill: false)
                .animation(.easeOut(duration: 0.25)) { content in
                    content.background(Palette.track.opacity(arrived ? 1 : 0), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .frame(width: to.width, height: to.height, alignment: .topLeading)
                .position(x: to.midX, y: to.midY)
                .animation(.spring(duration: 0.42, bounce: 0)) { $0.offset(x: arrived ? 0 : dx) }
                .animation(.spring(duration: 0.5, bounce: 0)) { $0.offset(y: arrived ? 0 : dy) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task {
                    arrived = true
                    try? await Task.sleep(for: .seconds(0.5))
                    landed()
                }
        }
    }
}

/// A question worth asking, its telling part in bold, with the project's badge when every project is in scope.
private struct SuggestionRow: View {
    var suggestion: AskSuggestions.Suggestion
    var project: Project?

    var body: some View {
        HStack(spacing: 12) {
            if let project {
                ProjectBadge(project: project, size: 32)
            } else {
                RowIcon(symbol: icon)
            }
            Text(attributed)
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.up.forward").font(.metaIcon).foregroundStyle(Palette.faint)
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var icon: String {
        switch suggestion.kind {
        case .drop: "arrow.down.right"
        case .rise: "arrow.up.right"
        case .reviews: "star.leadinghalf.filled"
        case .compare: "square.grid.2x2"
        case .general: "sparkle"
        }
    }

    private var attributed: AttributedString {
        var text = AttributedString(suggestion.text)
        if let highlight = suggestion.highlight, let range = text.range(of: highlight) {
            text[range].font = .system(size: 15, weight: .heavy)
            text[range].foregroundColor = suggestion.kind == .drop ? Palette.bad : suggestion.kind == .rise ? Palette.up : Palette.ink
        }
        return text
    }
}

private struct RecentRow: View {
    @Environment(TaskStore.self) private var tasks
    var conversation: AskConversation
    var project: Project?
    /// The one open in the tab.
    var current = false

    var body: some View {
        HStack(spacing: 12) {
            if let id = conversation.taskId {
                TaskBadge(kind: tasks.task(id)?.kind ?? .brief)
            }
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
            Spacer(minLength: 8)
            if conversation.unread {
                Circle().fill(Palette.ink).frame(width: 8, height: 8).accessibilityLabel(Text("有新回答"))
            }
            Image(systemName: current ? "checkmark" : "chevron.forward")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(current ? Palette.ink : Palette.faint)
        }
        .accessibilityAddTraits(current ? .isSelected : [])
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    /// A task's conversation goes by the task's name; one whose task was deleted keeps its first run's title.
    private var title: String {
        conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name) ?? conversation.title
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
    /// The allowance running low or out (`AskQuotaNotice`), along the top.
    var notice = false
    /// Ways to ask about what the chip holds, under it.
    var suggestions: [String] = []
    var stop: () -> Void
    var send: () -> Void
    var pick: (String) -> Void = { _ in }
    @Environment(AskFlight.self) private var flight

    private var empty: Bool { photos.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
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
            if !suggestions.isEmpty && dictation.phase == .idle {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { index, question in
                        Button { pick(question) } label: {
                            Label {
                                Text(question).lineLimit(2).multilineTextAlignment(.leading)
                            } icon: {
                                Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.mute)
                            }
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 18)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("askQuoteSuggestion-\(index)")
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
                    AskPhotoButton(photos: $photos, loading: $loadingPhoto)
                        .id(ask.openId)
                        .overlay { if loadingPhoto { ProgressView().frame(width: 36, height: 36).background(Palette.card, in: Circle()) } }
                        .disabled(running || disabled || loadingPhoto || photos.count >= AskPhoto.limit)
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
                    .onChange(of: text) { _, value in
                        if value.isEmpty { followsVoice = false }
                        if value.count > AskStore.maxQuestion { text = String(value.prefix(AskStore.maxQuestion)) }
                    }
                    // Where a question sent from here sets off.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AskFlight.space)) } action: { flight.input = $0 }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 2)
                    .disabled(disabled)
                    .allowsHitTesting(dictation.phase == .idle)
                    .accessibilityIdentifier("askInput")
                // Empty, the ink button speaks; once there is something to send it sends, and the microphone steps
                // aside to keep adding by voice.
                if voiceLeads {
                    voiceButton(primary: true)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    voiceButton(primary: false)
                        .transition(.opacity)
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
                .font(.system(size: running ? 14 : 18, weight: .semibold))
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
                case .idle: Image(systemName: "mic").font(primary ? .system(size: 18, weight: .semibold) : .navIcon)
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
                RowIcon(symbol: kind == nil ? "bubble.left.and.text.bubble.right" : "sparkle")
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

    private var attributed: AttributedString {
        var result = AttributedString(text)
        if let highlight, let range = result.range(of: highlight) {
            result[range].font = .system(size: 15, weight: .heavy)
            result[range].foregroundColor = kind == .drop ? Palette.bad : kind == .rise ? Palette.up : Palette.ink
        }
        return result
    }
}

/// The only views that follow the audio envelope. Text layout and the conversation
/// update on recognition results, never on audio buffers.
private struct ComposerPerch: ViewModifier {
    let voice: AskDictation
    let text: String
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
