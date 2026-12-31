import SnuffleKit
import SwiftUI

/// A conversation inside the 问问 tab: each question pinned to the top as it is asked and its answer written under
/// it, down past the screen's edge, where the person reads it at their own pace. Only the person moves it: the words,
/// charts, cards and next questions an answer brings grow in below and never scroll what is being read, and the
/// newest is a tap on the button away.
struct AskTranscript: View {
    var conversation: AskConversation
    /// Where the input's top edge is on screen. The input and the keyboard float over the conversation's foot, and the
    /// room they take is padding at its end.
    var composer: AskComposerEdge
    /// The newest answer's questions to go on with, at its foot.
    var followUps: [String]
    /// What the newest answer asks them to pick between, at its foot in place of its questions.
    var choices: [AskChoice]
    /// Sends a question tapped at the newest answer's foot.
    var askNext: (String, Analytics.AskEntry) -> Void
    /// Brings up the keyboard, to answer the newest answer's question in their own words.
    var typeOwn: () -> Void
    @Environment(CatDirector.self) private var director
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(AskFlight.self) private var flight
    @Environment(\.adaptive) private var adaptive
    @State private var position = ScrollPosition(idType: UUID.self)
    @State private var reportOverlapsJump = false
    @State private var shownCard: ShownCard?
    @State private var geometry = Geometry()
    /// The conversation's bottom edge on screen.
    @State private var foot: CGFloat = 0
    @State private var phase = ScrollPhase.idle
    /// The end was in view when last measured in a room that held still: a change of room changes the content's height
    /// with it, so the measures that come with it do not say where the end was.
    @State private var endInView = true
    /// The newest question was asked, or still answered, on this page: what lands at its foot comes in as it lands,
    /// rather than being there as in a conversation opened afterwards.
    @State private var arriving: UUID?
    /// Until when a question just asked glides to the top. Nothing else moves the conversation meanwhile, so the
    /// glide runs as one motion, alongside the question's copy flying there from the input (`AskFlight`).
    @State private var landing = Date.distantPast
    /// How many of the latest turns are laid out; earlier ones come on asking.
    @State private var shown = Self.page

    static let page = 30

    init(conversation: AskConversation, composer: AskComposerEdge, followUps: [String] = [], choices: [AskChoice] = [],
         askNext: @escaping (String, Analytics.AskEntry) -> Void = { _, _ in }, typeOwn: @escaping () -> Void = {}) {
        self.conversation = conversation
        self.composer = composer
        self.followUps = followUps
        self.choices = choices
        self.askNext = askNext
        self.typeOwn = typeOwn
        _arriving = State(initialValue: conversation.turns.last.flatMap { $0.isRunning ? $0.id : nil })
    }
    nonisolated static let topInset: CGFloat = 8
    /// As long as the question's copy takes to fly up.
    static let landingTime = 0.5

    /// Only what changes the layout, so scrolling does not redraw the conversation every frame.
    struct Geometry: Equatable {
        /// The scroll view's height. The keyboard does not change it: the conversation stays put behind it.
        var container: CGFloat = 0
        /// The room at the end it was measured with (`bottomInset`).
        var inset: CGFloat = 0
        /// Some of the conversation is below the bottom edge.
        var below = false
        /// The end of the conversation is out of sight below.
        var far = false

        /// Near the end of a report, a few lines and its actions can be all that is left. Give the
        /// conclusion room before offering a jump. The keyboard and composer reduce the reading area.
        nonisolated static func wantsJump(remaining: CGFloat, visible: CGFloat, report: Bool) -> Bool {
            remaining > (report ? max(80, visible / 2) : 80)
        }
    }

    private var last: AskTurn? { conversation.turns.last }

    /// Room at the end for the input, and the keyboard while it is up, floating over it.
    private var bottomInset: CGFloat { max(0, foot - composer.top) + 16 }

    /// The height the turns are seen in, between the top and the input. The newest turn's room and the padding under
    /// it change together, so the content's height, and where its end is scrolled to, stay the same as the input and
    /// the keyboard come and go.
    private var visible: CGFloat { max(0, geometry.container - bottomInset) }

    private var isLanding: Bool { Date.now < landing }

    var body: some View {
        let firstQuestion = conversation.turns.count == 1
        // Local analyses can finish before the first measurement. Keep their explanation above the chart in view.
        let sampleStart = firstQuestion && conversation.demo && last?.byRules == true && last?.fromTask != true
        let report = last?.status == .done && last?.answer?.summaryParagraphs != nil
        ScrollView {
            // Not lazy: a conversation is a few screens, and every turn measured keeps scrolling to one exact.
            VStack(alignment: .leading, spacing: 26) {
                if conversation.turns.count > shown {
                    Button {
                        shown += Self.page
                    } label: {
                        Label("更早的对话", systemImage: "arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(conversation.turns.suffix(shown)) { turn in
                    VStack(alignment: .leading, spacing: 18) {
                        AskTurnView(turn: turn, projectId: conversation.projectId, flying: flight.flying == turn.id,
                                    shownCard: $shownCard)
                            .equatable()
                        if turn.id == last?.id {
                            if !choices.isEmpty {
                                AskChoices(choices: choices, live: arriving == turn.id, choose: { askNext($0, .choice) }, other: typeOwn)
                            } else if !followUps.isEmpty {
                                AskFollowUps(questions: followUps, live: arriving == turn.id) { askNext($0, .followUp) }
                            }
                        }
                    }
                    // As tall as it is, whatever room is kept below it: offered the screen's height, a chart's figures
                    // would shrink to fit, and grow back once the answer outgrows it.
                    .fixedSize(horizontal: false, vertical: true)
                    // The newest turn takes the screen, so its question can sit at the top while it is answered.
                    .frame(minHeight: turn.id == last?.id ? max(0, visible - Self.topInset) : nil, alignment: .top)
                    .background {
                        if turn.id == last?.id {
                            // The first question opens in place. A follow-up glides to the transcript's top inset.
                            Color.clear.onGeometryChange(for: Bool.self) { proxy in
                                if firstQuestion { return true }
                                guard let clip = proxy.bounds(of: .scrollView) else { return false }
                                return abs(clip.minY + Self.topInset) <= 3
                            } action: { pinned in
                                if ask.openId == conversation.id { director.answerPinned(turn.id, pinned) }
                            }
                        }
                    }
                    .id(turn.id)
                }
            }
            .scrollTargetLayout()
            .readableWidth(AdaptiveMetrics.readableMaxWidth, active: adaptive.isRegularWidth)
            .padding(.horizontal, 20)
            .padding(.top, Self.topInset)
            .padding(.bottom, bottomInset)
        }
        .scrollPosition($position)
        // Opens at the newest: its question at the top when its answer is short, the answer's end when it is long.
        // SwiftUI goes back to this anchor at every change of the content's size until the position is first set,
        // pulling the conversation down as an answer comes in: the first measure of the room it is seen in sets it.
        .defaultScrollAnchor(sampleStart ? .top : .bottom, for: .initialOffset)
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        // The input floats over the end of the content (its room is padding inside it), and scrolling to the bottom
        // edge ends at the content's end, so neither the safe area nor any inset counts here.
        .onScrollGeometryChange(for: Geometry.self) { scroll in
            let under = scroll.contentSize.height - scroll.contentOffset.y - scroll.containerSize.height
            let far = Geometry.wantsJump(remaining: under, visible: scroll.containerSize.height - bottomInset, report: report)
            return Geometry(container: scroll.containerSize.height, inset: bottomInset, below: under > 1, far: far)
        } action: { old, value in
            if value.container == old.container, value.inset == old.inset { endInView = !value.below }
            geometry = value
        }
        .onScrollPhaseChange { _, value in
            phase = value
            if value == .interacting, let last, last.isRunning, !ask.draft(for: last).isEmpty {
                ask.answerReading.open(last.questionId)
            }
        }
        .environment(\.askComposerInset, bottomInset)
        .onPreferenceChange(AskReportOverlap.self) { reportOverlapsJump = $0 }
        .overlay(alignment: .bottom) { AskScrim(height: bottomInset) }
        .overlay(alignment: .bottom) {
            jump
                .animation(.snappy(duration: 0.24), value: geometry.far)
        }
        .background { AskSelectionDismissWatch() }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { foot = $0 }
        // Not shrunk by the keyboard. A scroll view that shrinks clamps its offset a frame before the newest turn's
        // room catches up, and the conversation jumps.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onChange(of: shownCard?.id) { _, id in
            if id != nil { AskTextSelection.shared.clear() }
        }
        .onDisappear { AskTextSelection.shared.clear() }
        .onChange(of: last?.id) { land() }
        // Measured first, settling as the page opens, the input growing with what is typed, the keyboard coming and
        // going: an end that was in view stays in view, and one being scrolled to is still gone to. As the conversation
        // first opens, at its end, this sets the position.
        .onChange(of: visible) {
            guard !sampleStart, !isLanding, phase != .interacting, endInView || phase == .animating else { return }
            withAnimation(.smooth(duration: 0.3)) { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: last?.status) { _, status in
            if sampleStart, phase == .idle { position.scrollTo(edge: .top) }
            if status == .running { arriving = last?.id }
        }
        .sensoryFeedback(trigger: last?.status) { old, new in
            model.settings.haptics && old == .running && new == .done ? .impact(flexibility: .soft, intensity: 0.5) : nil
        }
        .sheet(item: $shownCard) { shown in
            if let turn = conversation.turns.first(where: { $0.id == shown.turnId }), let cards = turn.answer?.cards, cards.indices.contains(shown.index - 1) {
                let card = cards[shown.index - 1]
                let step = turn.step(for: card)
                let comparison = card.previousCallId == card.callId ? nil : turn.step(card.previousCallId)
                AskCardSheet(card: card, step: step, comparison: comparison,
                             links: (turn.answer?.links ?? []).filter(\.isWeb)) {
                    var values: [String: JSONValue] = [
                        "value": .number(card.value),
                        "text": .string(card.text(card.value))
                    ]
                    if let previous = card.previous { values["previous"] = .number(previous) }
                    if let previousLabel = card.comparisonLabel { values["previousLabel"] = .string(previousLabel) }
                    if let note = card.note { values["note"] = .string(note) }
                    if let query = step?.query { values["query"] = .string(String(query.prefix(1_000))) }
                    values["unit"] = .string(card.unit?.rawValue ?? card.format)
                    if let currency = card.currency { values["currency"] = .string(currency) }
                    var item = AskAttachment.screenChart(
                        id: "cited-\(turn.id.uuidString)-\(shown.index)",
                        title: card.label,
                        about: "A cited number [\(shown.index)] from an earlier answer in this conversation: \(card.label) = \(card.text(card.value)).",
                        values: .object(values),
                        visual: nil,
                        project: step?.projectId ?? conversation.projectId,
                        readAt: step?.readAt ?? turn.askedAt
                    )
                    // The answer's grant covers both independently cited windows, even when the
                    // first read predates a change in access and only the second read used it.
                    item.originTurn = turn.id
                    ask.attachHere(item, from: .cardSheet)
                }
            }
        }
    }

    /// A question asked: one glide puts it at the top. The new turn is a screen tall, so the end is there; and the
    /// content's height holds as the input empties and the keyboard goes down, so the end stays where the glide set
    /// off for. Its answer then grows down from under it.
    private func land() {
        landing = .now.addingTimeInterval(Self.landingTime)
        // Once the new turn is laid out.
        Task { @MainActor in
            withAnimation(.spring(duration: Self.landingTime, bounce: 0)) { position.scrollTo(edge: .bottom) }
        }
    }

    /// Down to the newest, when it is out of sight below: words written under the screen, or an answer's cards and next
    /// questions landed there. Once: what comes after grows in below again. App Store screenshots (`-storeShots`)
    /// leave it out, as it would sit over the answer they show.
    @ViewBuilder
    private var jump: some View {
        if geometry.far, !reportOverlapsJump, !SharedContainer.hidesDemoMarks {
            Button {
                model.feedback.tap()
                withAnimation(.easeOut(duration: 0.22)) { position.scrollTo(edge: .bottom) }
            } label: {
                Image(systemName: "arrow.down")
                    .font(.navIcon)
                    .foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 44)
                    .glassBackground(in: Circle())
                    .shadow(color: Palette.shadow.opacity(0.12), radius: 8, y: 3)
            }
            .buttonStyle(TactilePressStyle(scale: 0.92))
            .padding(.bottom, bottomInset + 10)
            .transition(.scale(scale: 0.8).combined(with: .opacity))
            .accessibilityLabel(Text("回到最新"))
            .accessibilityIdentifier("askJump")
        }
    }

    struct ShownCard: Identifiable {
        var turnId: UUID
        var index: Int
        var id: String { "\(turnId)-\(index)" }
    }
}

/// Questions to go on with, under the newest answer: each whole, wrapping onto a second line rather than cut. Landing
/// with the answer, they come in one by one after its own foot (`AskAnswerView.foot`).
private struct AskFollowUps: View {
    var questions: [String]
    var live: Bool
    var ask: (String) -> Void
    @Environment(AppModel.self) private var model

    /// After the answer's cards and buttons.
    static let after = 3

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(Array(questions.enumerated()), id: \.element) { index, question in
                Button {
                    model.feedback.tap()
                    ask(question)
                } label: {
                    Text(question)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 40)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line))
                }
                .buttonStyle(TactilePressStyle(scale: 0.97))
                .arrives(Self.after + index, live: live, rise: 6)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askFollowUps")
    }
}

/// What the newest answer asks them to pick between, raised as it waits on them: an option tapped is sent as their
/// reply, and 其他 brings up the keyboard for their own words.
private struct AskChoices: View {
    var choices: [AskChoice]
    var live: Bool
    var choose: (String) -> Void
    var other: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element) { index, choice in
                row("askChoice-\(index + 1)", glyph: "arrow.up") {
                    choose(choice.label)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: choice.label)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        if let detail = choice.detail {
                            Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(Palette.ink2)
                        }
                    }
                }
                Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 16)
            }
            row("askChoiceOther", glyph: "pencil", action: other) {
                Text("其他").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
            }
        }
        .cardSurface(raised: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askChoices")
        .arrives(AskFollowUps.after, live: live, rise: 6)
    }

    private func row(_ identifier: String, glyph: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button {
            model.feedback.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                label().multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: glyph)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: Corner.stripHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.98))
        .accessibilityIdentifier(identifier)
    }
}

/// Under the input: what scrolls behind it fades out above its top edge instead of showing through around it.
struct AskScrim: View {
    /// From the bottom of the page to just under the input's top edge.
    var height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Palette.paper.opacity(0), Palette.paper], startPoint: .top, endPoint: .bottom)
                .frame(height: 20)
            // The scroll view can draw past the safe area. Extend only the opaque backing to the screen edge.
            Palette.paper.ignoresSafeArea(.container, edges: .bottom)
        }
        .frame(height: height + 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One question and what came of it. Equal while its turn is, so a token arriving in the newest answer redraws only it.
private struct AskTurnView: View, Equatable {
    var turn: AskTurn
    var projectId: UUID?
    /// Its question's copy is flying up from the input (`AskFlight`). Passed in rather than read here: an equatable
    /// view skipped as unchanged could miss the flight ending, and leave its question hidden.
    var flying: Bool
    @Binding var shownCard: AskTranscript.ShownCard?
    @Environment(AskFlight.self) private var flight
    @State private var stepsOpen = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn == rhs.turn && lhs.projectId == rhs.projectId && lhs.flying == rhs.flying
    }

    private func showCard(_ index: Int) {
        guard let cards = turn.answer?.cards, cards.indices.contains(index - 1) else { return }
        Analytics.askEvidence(.openSource)
        shownCard = AskTranscript.ShownCard(turnId: turn.id, index: index)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            question
            switch turn.status {
            case .running, .done:
                // One view from the first words to done, so what it drew stays where it is.
                if turn.status == .running || turn.answer != nil {
                    AskAnswerView(turn: turn, stepsOpen: $stepsOpen, showCard: showCard)
                }
            case .failed, .stopped:
                if !turn.steps.isEmpty { AskStatusLine(turn: turn, open: $stepsOpen) }
                let draft = AskParagraphs.streamed(turn.draft)
                if !draft.isEmpty { AskProse(text: draft, selectable: true).opacity(0.55) }
                AskTurnActions(turn: turn)
                AskFailureView(turn: turn, projectId: projectId)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    @ViewBuilder
    private var question: some View {
        if turn.fromTask == true {
            // Asked by a task at its time, not typed: when, above what it found.
            Label(turn.question, systemImage: "alarm")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(maxWidth: .infinity)
        } else {
            if let count = turn.photoCount, count > 0 {
                AskImagesView(sources: (0..<min(count, AskPhoto.limit)).map { .sent(turn.id, $0) })
            }
            // Photos sent alone have no words to show under them.
            if !turn.question.isEmpty || turn.attachments?.isEmpty == false {
                HStack(spacing: 0) {
                    Spacer(minLength: 56)
                    // What it carried sits in the bubble above its words: each chart opens to what went with it.
                    AskQuestionBubble(question: turn.question, attachments: turn.attachments ?? [], selectable: true)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("askQuestion")
                        // Hidden while its copy flies up from the input; the copy lands where this will be once the turn
                        // has glided to 8 under the conversation's top. Measured only then, so scrolling does not
                        // report every bubble every frame.
                        .opacity(flying ? 0 : 1)
                        .onGeometryChange(for: CGRect?.self) { proxy in
                            guard flying, let top = proxy.bounds(of: .scrollView)?.minY else { return nil }
                            let frame = proxy.frame(in: .global)
                            // The conversation's top on screen, this bubble's top being `-top` below it.
                            let landing = frame.minY + top + AskTranscript.topInset + proxy.frame(in: .named(Self.space)).minY
                            return CGRect(x: frame.minX, y: landing, width: frame.width, height: frame.height)
                        } action: { to in
                            if let to { flight.measured(turn.id, to) }
                        }
                }
            }
        }
    }

    nonisolated static let space = "askTurn"
}

/// A question as it sits in the conversation: a bubble on the trailing side, what it carried as cards inside it above
/// its words. A long question shows its first lines and opens to the rest in place.
struct AskQuestionBubble: View {
    var question: String
    var attachments: [AskAttachment] = []
    /// Off while it flies in, so its bubble and cards can fill in on the way.
    var fill = true
    /// Uses `UITextView` in the transcript so selection stays inside the bubble and clears on tap outside.
    var selectable = false
    /// Where its words start inside it, for the copy flying in to set off from the input's words.
    var wordsTop: ((CGFloat) -> Void)?
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var open = false
    /// How tall it is whole, and as it shows.
    @State private var whole: CGFloat = 0
    @State private var shown: CGFloat = 0

    /// Where the words sit inside the bubble.
    static let inset = CGSize(width: 14, height: 10)
    static let folded = 6
    /// Round the cards inside: the bubble's edge, less theirs.
    static let edge: CGFloat = 6
    nonisolated private static let space = "askQuestionBubble"

    var body: some View {
        if attachments.isEmpty {
            words
                .padding(.horizontal, Self.inset.width)
                .padding(.vertical, Self.inset.height)
                .background(Palette.track.opacity(fill ? 1 : 0), in: RoundedRectangle(cornerRadius: Corner.card, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 9) {
                VStack(spacing: Self.edge) {
                    ForEach(attachments) { AskAttachedCard(attachment: $0) }
                }
                .opacity(fill ? 1 : 0)
                words
                    .padding(.horizontal, Self.inset.width - Self.edge)
                    .padding(.bottom, Self.inset.height - Self.edge + 1)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).minY } action: { wordsTop?($0) }
            }
            .padding(Self.edge)
            .frame(maxWidth: 300, alignment: .leading)
            .background(Palette.track.opacity(fill ? 1 : 0), in: RoundedRectangle(cornerRadius: Corner.card, style: .continuous))
            .coordinateSpace(.named(Self.space))
        }
    }

    private var words: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if selectable {
                AskSelectableText(
                    contentKey: question,
                    makeAttributedText: { AskAttributedText.question(question, layoutDirection: layoutDirection) },
                    maxLines: open ? 0 : Self.folded,
                    fillsWidth: !attachments.isEmpty
                )
                .frame(maxWidth: attachments.isEmpty ? nil : .infinity, alignment: .leading)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    shown = size.height
                    if !open, mightBeLong, size.width > 0 {
                        whole = AskAttributedText.questionHeight(question, width: size.width, layoutDirection: layoutDirection)
                    }
                }
            } else {
                text
                    .lineLimit(open ? nil : Self.folded)
                    .frame(maxWidth: attachments.isEmpty ? nil : .infinity, alignment: .leading)
                    // How tall it is whole, against how tall it shows: only a question that might not fit is measured
                    // twice.
                    .background(alignment: .top) {
                        if !open, mightBeLong {
                            text.fixedSize(horizontal: false, vertical: true).hidden()
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
            }
            if long {
                Button {
                    AskTextSelection.shared.clear()
                    withAnimation(.snappy(duration: 0.3)) { open.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        open ? Text("收起") : Text("展开")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    // A thumb's room, without spreading the bubble.
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
                    .padding(.vertical, -8)
                    .padding(.horizontal, -12)
                }
                .buttonStyle(TactilePressStyle(scale: 0.94))
                .accessibilityLabel(open ? Text("收起") : Text("展开"))
                .accessibilityIdentifier("askQuestionFold")
            }
        }
    }

    private var text: some View {
        Text(question)
            .font(.system(size: 16))
            .lineSpacing(3)
            .foregroundStyle(Palette.ink)
    }

    /// Runs past the folded lines: open, or folded with more than shows.
    private var long: Bool { open || (mightBeLong && whole > shown + 1) }

    /// Fewer characters than the folded lines hold at the narrowest bubble, and fewer line breaks, cannot run past
    /// them.
    private var mightBeLong: Bool {
        question.count > Self.folded * 12 || question.count(where: \.isNewline) >= Self.folded
    }
}

/// The line atop an answer, one view from the first moment to done, so nothing jumps between them: the cat; a stamp
/// for each place it looked, ticked as each comes back; and what it is doing until the words start, then how many
/// places it looked, opening what it looked at.
struct AskStatusLine: View {
    var turn: AskTurn
    /// No words yet: it says what it is doing.
    var live = false
    @Binding var open: Bool
    /// 问问 is not on screen: what moves stops.
    var paused = false
    @Environment(CatDirector.self) private var director
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How long it has been thinking since it last had something to do: 0 just now, 1 a moment on, 2 long.
    @State private var mulled = 0
    @State private var published: AskProgress?
    /// The turn's one act, from its first lookup until the words start.
    @State private var show: AskCatShow?
    /// Bumped when the next tile lands among the stamps.
    @State private var landings = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(AskStore.self) private var ask

    private struct ContentPhase: Equatable {
        var live: Bool
        var hasSteps: Bool
        var summary: String?
        var done: Bool
    }

    var body: some View {
        let seat = CatSeat.answer(turn.id)
        let peeking = staged
        let slotOpen = !peeking && director.holdsRoom(at: seat)
        let launchingAway = !peeking && director.launching(from: seat)
        let summaryText = summary
        let hasStamps = peeking || turn.steps.contains { $0.own != true }
        let hasContent = live || summaryText != nil || hasStamps
        let phase = ContentPhase(live: live, hasSteps: hasStamps, summary: summaryText, done: turn.status == .done)
        let thinking = live && !paused && running == nil && waiting == nil
        let received = thinking && !voiceOver && turn.steps.count >= 2 && ask.dictation.phase == .idle ? turn.steps.last?.readAt : nil
        let headline = live && published?.started == turn.askedAt && published?.received == received ? published?.message : nil

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                CatSlot(turn: turn.id, active: !peeking, sniffing: false, thinking: live && !peeking && waiting == nil,
                        waiting: live && waiting != nil, status: live ? headline ?? status : nil, searching: running?.searching == true,
                        reading: !live && !peeking && turn.status == .running,
                        found: turn.steps.count(where: { $0.done && $0.failure == nil }),
                        failed: turn.steps.count(where: { $0.done && $0.failure != nil }),
                        width: live ? CatSlot.workingWidth : CatSlot.readingWidth)
                if hasContent {
                    statusButton(summary: summaryText, phase: phase, headline: headline)
                        .transition(.opacity)
                }
            }
            .frame(minHeight: live ? 48 : 36, alignment: .leading)
            .animation(slotAnimation(open: slotOpen, launchingAway: launchingAway, peeking: peeking), value: slotOpen)
            .animation(peekingAnimation, value: peeking)
            .animation(contentAnimation, value: hasContent)
            if open, !turn.steps.isEmpty {
                AskTimeline(steps: turn.steps)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
        }
        .padding(.top, -4)
        .onChange(of: turn.steps, initial: true) { record() }
        .task(id: [turn.steps.count, turn.steps.count(where: \.done), landings]) {
            // Wake when the next caught tile is due among the stamps.
            guard staged, let show, let next = show.nextLanding(after: show.time(.now)) else { return }
            do { try await Task.sleep(for: .seconds(max(0.02, next - show.time(.now) + 0.02))) } catch { return }
            landings &+= 1
        }
        .task(id: received) {
            guard received != nil, published?.started != turn.askedAt else { return }
            let remaining = 5.5 + turn.askedAt.timeIntervalSinceNow
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            published = AskProgress.read(turn, now: .now)
        }
        .task(id: thinking ? turn.steps.count : -1) {
            guard thinking else { return }
            mulled = 0
            do {
                try await Task.sleep(for: .seconds(1.2))
                mulled = 1
                try await Task.sleep(for: .seconds(6.8))
                mulled = 2
            } catch {}
        }
    }

    private func slotAnimation(open: Bool, launchingAway: Bool, peeking: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.16) }
        if !open && launchingAway {
            // Wait out the cat's takeoff crouch so the row glides left cleanly as it lifts off.
            return .spring(response: 0.42, dampingFraction: 0.88).delay(CatJump.crouch)
        }
        if peeking {
            return .spring(response: 0.36, dampingFraction: 0.82)
        }
        return .spring(response: 0.38, dampingFraction: 0.84)
    }

    private var peekingAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.82)
    }

    private var contentAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.86)
    }

    /// The newest step still under way.
    private var running: AskStep? { turn.steps.last(where: { !$0.done }) }

    /// From the first lookup until the words start, the cat performs on the stage, between lookups too, so the act
    /// and the line's height hold. A prompt or the first words end it, even with a tool still in flight; a lamp it
    /// was sent to keeps it until the light has changed.
    private var staged: Bool {
        if lamp != nil { return true }
        return live && waiting == nil && turn.status == .running && !turn.steps.isEmpty
    }

    /// A lamp this turn sent the cat to.
    private var lamp: AskLampCue? { ask.lamp?.turnId == turn.id ? ask.lamp : nil }

    /// Notes what started and came back, for the show's beats.
    private func record() {
        guard turn.status == .running else { return }
        let tiles = AskStampPlan.tiles(of: turn.steps)
        guard !tiles.isEmpty else { return }
        show = Self.recorded(show, turn: turn.id, tiles: tiles)
    }

    private static func recorded(_ show: AskCatShow?, turn: UUID, tiles: [AskStampPlan.Tile]) -> AskCatShow {
        let now = Date.now
        var next = show ?? AskCatShow(seed: turn.uuid.0, start: now)
        next.record(tiles.map { ($0.id, $0.done) }, at: next.time(now))
        return next
    }

    private var waiting: String? {
        if turn.changes?.contains(where: { $0.status == .pending }) == true { return String(localized: "等你点头…") }
        if turn.offers?.contains(where: { $0.status == .waiting }) == true { return String(localized: "等你操作…") }
        return nil
    }

    private var status: String {
        if let waiting { return waiting }
        if let lamp {
            return lamp.off
                ? String(localized: "去关灯", comment: "The cat, off to pull a lamp's cord to make the app dark.")
                : String(localized: "去开灯", comment: "The cat, off to pull a lamp's cord to make the app light.")
        }
        if let step = running {
            guard step.searching else { return step.title }
            guard let query = step.detail, !query.isEmpty else { return String(localized: "正在上网搜…") }
            return String(localized: "搜「\(query)」", comment: "A web search under way, with the words searched for.")
        }
        return thought
    }

    /// What the cat says while it thinks with nothing to look up. Before it has looked anywhere, one of a few openers,
    /// the same all through the turn; just after something came back, that it found a scent; then that it is putting
    /// what it found together; and once it has taken long, that it is nearly there.
    private var thought: String {
        if mulled == 2 { return String(localized: "有点绕，再等我一下", comment: "The cat, thinking for a long while.") }
        let pick = Int(turn.id.uuid.0)
        guard let last = turn.steps.last else {
            return [
                String(localized: "让我嗅嗅", comment: "The cat, starting to think about a question."),
                String(localized: "琢磨一下", comment: "The cat, starting to think about a question."),
                String(localized: "我来看看", comment: "The cat, starting to think about a question.")
            ][pick % 3]
        }
        if mulled == 0, last.failure == nil { return String(localized: "嗅到了！", comment: "The cat, just as something it looked up came back.") }
        return pick % 2 == 0
            ? String(localized: "线索齐了，理一理", comment: "The cat, putting together what it looked up.")
            : String(localized: "对一对数字", comment: "The cat, putting together what it looked up.")
    }

    private var runningSubtitle: String? {
        guard waiting == nil, let step = running, !step.searching, let detail = step.detail, !detail.isEmpty else { return nil }
        return detail
    }

    private func statusButton(summary: String?, phase: ContentPhase, headline: String?) -> some View {
        let peeking = staged
        let stacked = !live
        let looking = live && waiting == nil
        let hasStamps = peeking || turn.steps.contains { $0.own != true }
        let canOpen = !live && !turn.steps.isEmpty && (summary != nil || hasStamps)
        var plan = AskStampPlan.make(steps: turn.steps, stacked: stacked, looking: looking)
        let all = AskStampPlan.tiles(of: turn.steps)
        let show = self.show ?? Self.recorded(nil, turn: turn.id, tiles: all)
        if peeking, looking, !reduceMotion {
            // A tile still in the act joins the stamps once it is landed.
            let landed = show.scene(at: show.time(.now)).landed
            plan.settled = plan.settled.filter { landed.contains($0.id) }
        }
        return Button {
            guard canOpen else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.84)) {
                open.toggle()
            }
        } label: {
            HStack(spacing: live ? 10 : 6) {
                if peeking {
                    AskToolStage(turn: turn.id, show: show, marks: Dictionary(all.map { ($0.id, $0.mark) }) { a, _ in a },
                                 peek: plan.active.isEmpty ? Array(all.suffix(1)) : plan.active,
                                 searching: plan.active.contains(where: \.searching), lamp: lamp, paused: paused)
                        .transition(.opacity)
                } else if hasStamps {
                    AskStamps(plan: plan, stacked: stacked, looking: looking, showDoneBadges: live)
                        .padding(.trailing, 2)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.82, anchor: .leading).combined(with: .opacity))
                }
                if live {
                    VStack(alignment: .leading, spacing: 7) {
                        AskShimmer(text: headline ?? status, subtitle: runningSubtitle, paused: paused, besideStage: peeking)
                        if peeking, !plan.settled.isEmpty || plan.hidden > 0 {
                            AskStamps(plan: plan, stacked: false, looking: true, showDoneBadges: true)
                        }
                    }
                    // Beside the stage the words take the rest of the line, so they never wrap into a sliver.
                    .frame(maxWidth: peeking ? .infinity : nil, alignment: .leading)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 4)),
                        removal: .opacity.combined(with: .offset(y: -3))
                    ))
                } else {
                    if let summary {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(turn.status == .done ? Palette.ink : Palette.faint)
                            .symbolEffect(.bounce, value: turn.status == .done)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.65).combined(with: .opacity))
                        Text(summary)
                            .contentTransition(.numericText())
                            .transition(.opacity)
                    }
                    if canOpen {
                        Image(systemName: "chevron.forward")
                            .font(.metaIcon)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .transition(.opacity)
                    }
                }
            }
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: live ? 48 : 36)
            .contentShape(Rectangle())
            .animation(contentAnimation, value: phase)
        }
        .buttonStyle(TactilePressStyle(scale: canOpen ? 0.97 : 1, dim: canOpen ? 0.88 : 1))
        .accessibilityRemoveTraits(canOpen ? [] : .isButton)
        .accessibilityIdentifier("askTrace")
    }

    private var summary: String? {
        let looked = turn.steps.count(where: { $0.own != true })
        guard turn.status != .running, let seconds = turn.seconds.map({ Int($0.rounded()) }) else {
            if looked == 0 { return String(localized: "正在回答…") }
            return String(localized: "查了 \(looked) 处", comment: "How many sources an answer looked at, while it is still being written.")
        }
        if looked == 0 {
            // A chat looked at nothing and shows no number: there is nothing to account for.
            guard turn.answer?.cards.isEmpty == false else { return nil }
            return String(localized: "用了 \(seconds) 秒，没有另外查数据")
        }
        return String(localized: "查了 \(looked) 处 · \(seconds) 秒", comment: "How many sources and searches an answer looked at, and how long it took.")
    }
}

/// What is happening, with a light sweeping across it; held still with Reduce Motion.
private struct AskShimmer: View {
    var text: String
    var subtitle: String? = nil
    var paused = false
    var besideStage = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .leading) {
                label
                    .font(.system(size: 16, weight: .bold))
                    .lineLimit(besideStage ? 2 : 1)
                    .minimumScaleFactor(besideStage ? 0.88 : 1)
                    .id(text)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 5)),
                        removal: .opacity.combined(with: .offset(y: -4))
                    ))
            }
            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.86), value: text)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.mute)
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        if reduceMotion {
            Text(text).foregroundStyle(Palette.ink2)
        } else {
            TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.8) / 2.8
                let center = -0.3 + 1.6 * t
                Text(text).foregroundStyle(LinearGradient(
                    stops: [
                        .init(color: Palette.mute, location: center - 0.18),
                        .init(color: Palette.ink, location: center),
                        .init(color: Palette.mute, location: center + 0.18)
                    ],
                    startPoint: .leading, endPoint: .trailing
                ))
            }
        }
    }
}

/// One visual tile inside `AskStamps`, `AskPeekBox`, or `AskTimeline`: a connected platform logo or one of 问问's
/// minimalist built-in marks on a crisp white tile.
enum AskStepMark: Hashable {
    case platform(ConnectorID)
    case web
    case counting
    case benchmarks
    case task
    case app
    case fallback

    var key: String {
        switch self {
        case .platform(let id): "p:\(id.rawValue)"
        case .web: "web"
        case .counting: "counting"
        case .benchmarks: "benchmarks"
        case .task: "task"
        case .app: "app"
        case .fallback: "fallback"
        }
    }
}

extension AskStep {
    /// Visual tiles for this step. Multi-source reads (e.g. GitHub + Linear, App Store + Google Play) split into two
    /// separate platform tiles so every source stays legible.
    var marks: [AskStepMark] {
        let platforms = resolvedSources
        if !platforms.isEmpty { return platforms.map(AskStepMark.platform) }
        if searching { return [.web] }
        switch kind {
        case .web: return [.web]
        case .counting: return [.counting]
        case .benchmarks: return [.benchmarks]
        case .task: return [.task]
        case .app: return [.app]
        case .source, nil: return own == true ? [.task] : [.fallback]
        }
    }
}

/// Expands multi-source tools into tiles, separates active tools from completed stamps
/// and excludes phone-only actions from the settled "查了 N 处" stamps.
struct AskStampPlan: Equatable {
    struct Tile: Equatable, Identifiable {
        var id: String
        var stepId: String
        var mark: AskStepMark
        var searching: Bool
        var done: Bool
        var failed: Bool
    }

    var settled: [Tile]
    var active: [Tile]
    var hidden: Int

    /// Maximum tiles shown side by side while live; the rest are counted before them.
    static let maxShown = 5
    static let maxActive = 3
    /// Maximum unique marks kept in the compact stacked summary.
    static let maxStacked = 4

    static func make(steps: [AskStep], stacked: Bool, looking: Bool) -> AskStampPlan {
        let activeSteps = looking && !stacked ? steps.filter { !$0.done } : []
        let running = Self.expand(activeSteps)
        let activeTiles = Array(running.suffix(maxActive))

        // Phone-only steps (scheduled tasks, app edits) have their own cards below the answer and are excluded from
        // "查了 N 处", so they stay out of the settled stamps while still hosting the peeking cat while running.
        let lookupSteps = steps.filter { $0.own != true }

        if stacked {
            let stackedTiles = Array(Self.deduplicate(lookupSteps).prefix(Self.maxStacked))
            return AskStampPlan(settled: stackedTiles, active: [], hidden: 0)
        }

        let poolSteps = activeSteps.isEmpty ? lookupSteps : lookupSteps.filter(\.done)
        let expandedPool = Self.expand(poolSteps)
        let limit = activeTiles.isEmpty ? maxShown : min(3, maxShown - activeTiles.count)
        let settled = Array(expandedPool.suffix(limit))
        let hidden = expandedPool.count - settled.count + running.count - activeTiles.count
        return AskStampPlan(settled: settled, active: activeTiles, hidden: hidden)
    }

    /// Every tile of `steps`, in order, by the ids the plan uses.
    static func tiles(of steps: [AskStep]) -> [Tile] { expand(steps) }

    private static func expand(_ steps: [AskStep]) -> [Tile] {
        steps.flatMap { step in
            let failed = step.failure != nil
            return step.marks.enumerated().map { index, mark in
                Tile(id: "\(step.id)-\(index)-\(mark.key)", stepId: step.id, mark: mark,
                     searching: step.searching, done: step.done, failed: failed)
            }
        }
    }

    /// One tile per unique mark in the order first looked; carries `failed = true` if any step for that mark failed.
    private static func deduplicate(_ steps: [AskStep]) -> [Tile] {
        var order: [AskStepMark] = []
        var byMark: [AskStepMark: Tile] = [:]
        for step in steps {
            let failed = step.failure != nil
            for mark in step.marks {
                if var existing = byMark[mark] {
                    if failed { existing.failed = true }
                    byMark[mark] = existing
                } else {
                    order.append(mark)
                    byMark[mark] = Tile(id: "stack-\(mark.key)", stepId: step.id, mark: mark,
                                        searching: step.searching, done: step.done, failed: failed)
                }
            }
        }
        return order.compactMap { byMark[$0] }
    }
}

/// Completed stamps sit below the status during an act, leaving the title room even on a narrow phone.
/// Once the answer starts writing they gather into a compact stack, one per unique mark.
private struct AskStamps: View {
    var plan: AskStampPlan
    var stacked: Bool
    var looking: Bool
    var showDoneBadges: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size: CGFloat = 20
    static let activeSize: CGFloat = 24

    var body: some View {
        let stampSize = stacked || !looking || !plan.active.isEmpty ? Self.size : Self.activeSize

        HStack(spacing: stacked ? -7 : (looking ? 7 : 5)) {
            if plan.hidden > 0 {
                Text(verbatim: Format.delta(users: plan.hidden))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.mute)
                    .contentTransition(.numericText())
                    .padding(.trailing, 1)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            ForEach(Array(plan.settled.enumerated()), id: \.element.id) { index, tile in
                stamp(tile, size: stampSize)
                    .zIndex(Double(plan.settled.count - index))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .fixedSize()
        .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.78), value: plan)
    }

    private func stamp(_ tile: AskStampPlan.Tile, size: CGFloat) -> some View {
        AskMarkTile(mark: tile.mark, size: size)
            .overlay(alignment: .bottomTrailing) {
                if let badge = badge(tile) {
                    StateGlyph(kind: badge, size: looking && !stacked ? 12 : 11)
                        .padding(1.5)
                        .background(Palette.paper, in: Circle())
                        .offset(x: stacked ? 4 : 5, y: stacked ? 4 : 5)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                }
            }
            // Paper around each, so a stack reads as separate stamps.
            .padding(1.5)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: (size + 3) * 0.27, style: .continuous))
    }

    private func badge(_ tile: AskStampPlan.Tile) -> StateGlyph.Kind? {
        if tile.failed { return .attention }
        return !stacked && showDoneBadges && tile.done ? .done : nil
    }
}

/// A quiet row of active tiles styled as a little box that the cat peeks over, paws gripping the top edge while it
/// rummages inside. Owns `CatSeat.answer(turn)` while tools run so there is still only one cat in the app.
struct AskPeekBox: View {
    var turn: UUID
    var tiles: [AskStampPlan.Tile]
    var paused = false
    @Environment(CatDirector.self) private var director
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Pop-up rise when the cat moves into a brand-new tool box.
    @State private var popOffset: CGFloat = 0

    private var tileSize: CGFloat { tiles.count == 3 ? 30 : 36 }
    static let gap: CGFloat = 5

    private var dual: Bool { tiles.count > 1 }
    private var catWidth: CGFloat { dual ? 54 : 48 }
    private var boxWidth: CGFloat {
        let one = tileSize + 3
        return (one + Self.gap) * CGFloat(tiles.count) - Self.gap
    }
    private var stepIds: [String] { tiles.map(\.stepId) }

    var body: some View {
        let seat = CatSeat.answer(turn)
        let sitting = director.sitting(at: seat)
        let room = director.expected(at: seat)
        let searching = tiles.contains(where: \.searching)
        let pawSpread: CGFloat? = dual ? (tileSize + 3 + Self.gap) / 2 : nil

        HStack(spacing: Self.gap) {
            ForEach(tiles) { tile in
                AskMarkTile(mark: tile.mark, size: tileSize)
                    .padding(1.5)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: (tileSize + 3) * 0.27, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .background(alignment: .top) {
            CatCatch(token: director.landingToken(at: seat), direction: director.lastDirection) { motion in
                if sitting {
                    let cat = CatState(out: true, listening: searching, rummaging: paused ? 0 : tiles.count)
                    PeekingCat(state: director.face(cat, at: seat), width: catWidth, motion: motion, touchable: true)
                        .offset(y: popOffset)
                        .opacity(director.faded ? 0 : 1)
                }
            }
            .frame(width: catWidth)
            // Clip cleanly just behind the box's top edge so the head never peeks out the bottom corners while diving.
            .mask(alignment: .top) {
                Rectangle()
                    .frame(width: catWidth + 56, height: 96)
                    .offset(y: -94)
            }
        }
        .overlay(alignment: .top) {
            CatPaws(out: sitting && !director.faded && popOffset < 6, width: catWidth,
                    kneading: !paused && !reduceMotion, spread: pawSpread)
                .offset(y: -catWidth * CatPaws.flatDrop)
        }
        .catSpot(seat, .edge(width: catWidth, x: boxWidth / 2), active: room)
        .onAppear {
            guard !reduceMotion, director.flight == nil else { return }
            springUp()
        }
        .onChange(of: stepIds) { old, new in
            // Disjoint step IDs mean the cat moved to a new tool box; pop up from behind it.
            guard !reduceMotion, Set(old).isDisjoint(with: Set(new)) else { return }
            springUp()
        }
    }

    private func springUp() {
        popOffset = 24
        withAnimation(.spring(response: 0.38, dampingFraction: 0.62)) {
            popOffset = 0
        }
    }
}

/// A step's mark(s) for `AskTimeline`: one crisp tile, or two overlapping platform tiles for multi-source reads.
struct AskStepIcon: View {
    var step: AskStep
    var size: CGFloat = 18

    var body: some View {
        let marks = step.marks
        if marks.count > 1 {
            HStack(spacing: -size * 0.34) {
                ForEach(Array(marks.prefix(2).enumerated()), id: \.offset) { index, mark in
                    AskMarkTile(mark: mark, size: size)
                        .padding(1)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: (size + 2) * 0.27, style: .continuous))
                        .zIndex(Double(marks.count - index))
                }
            }
            .fixedSize()
            .accessibilityHidden(true)
        } else {
            AskMarkTile(mark: marks.first ?? .fallback, size: size)
        }
    }
}

/// One visual tile: either a connector's official logo or a minimalist mark on the same white, line-bordered tile so
/// every source and built-in step shares one visual weight in both light and dark modes.
struct AskMarkTile: View {
    var mark: AskStepMark
    var size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        if case .platform(let source) = mark {
            PlatformLogo(platform: source, size: size)
        } else {
            glyph
                .frame(width: size, height: size)
                .background(Color.white, in: shape)
                .overlay { shape.strokeBorder(Palette.line) }
                .clipShape(shape)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch mark {
        case .platform:
            EmptyView()
        case .web:
            WebSearchMark()
        case .counting:
            CountingMark()
        case .benchmarks:
            BenchmarksMark()
        case .task:
            TaskClockMark()
        case .app:
            AppLayoutMark()
        case .fallback:
            Image(systemName: "arrow.clockwise")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(Palette.onAccent)
        }
    }
}

/// Minimal flat ocean-blue globe (outer circle, one meridian, one equator) matching Snuffle's paper-and-ink aesthetic.
private struct WebSearchMark: View {
    var body: some View {
        Canvas { canvas, size in
            let s = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = s * 0.28
            let color = GraphicsContext.Shading.color(ProjectTint.ocean.color)
            let outer = StrokeStyle(lineWidth: max(1.15, s * 0.068), lineCap: .round, lineJoin: .round)
            let inner = StrokeStyle(lineWidth: max(1.0, s * 0.056), lineCap: .round, lineJoin: .round)

            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            canvas.stroke(Path(ellipseIn: circleRect), with: color, style: outer)

            let meridian = CGRect(x: center.x - radius * 0.45, y: center.y - radius, width: radius * 0.9, height: radius * 2)
            canvas.stroke(Path(ellipseIn: meridian), with: color, style: inner)

            var equator = Path()
            equator.move(to: CGPoint(x: center.x - radius, y: center.y))
            equator.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            canvas.stroke(equator, with: color, style: inner)
        }
    }
}

/// Minimal two-track sliders mark for project counting rules (`counting`, `counting_update`).
private struct CountingMark: View {
    var body: some View {
        Canvas { canvas, size in
            let s = min(size.width, size.height)
            let ink = GraphicsContext.Shading.color(Palette.onAccent)
            let fill = GraphicsContext.Shading.color(Color.white)
            let stroke = StrokeStyle(lineWidth: max(1.15, s * 0.068), lineCap: .round, lineJoin: .round)
            let left = s * 0.24
            let right = s * 0.76
            let topY = s * 0.37
            let bottomY = s * 0.63
            let knobR = s * 0.085

            var tracks = Path()
            tracks.move(to: CGPoint(x: left, y: topY))
            tracks.addLine(to: CGPoint(x: right, y: topY))
            tracks.move(to: CGPoint(x: left, y: bottomY))
            tracks.addLine(to: CGPoint(x: right, y: bottomY))
            canvas.stroke(tracks, with: ink, style: stroke)

            for knobCenter in [CGPoint(x: s * 0.41, y: topY), CGPoint(x: s * 0.59, y: bottomY)] {
                let rect = CGRect(x: knobCenter.x - knobR, y: knobCenter.y - knobR, width: knobR * 2, height: knobR * 2)
                let path = Path(ellipseIn: rect)
                canvas.fill(path, with: fill)
                canvas.stroke(path, with: ink, style: stroke)
            }
        }
    }
}

/// Minimal moss-green bar chart with a dashed horizontal benchmark reference line (`benchmarks`).
private struct BenchmarksMark: View {
    var body: some View {
        Canvas { canvas, size in
            let s = min(size.width, size.height)
            let moss = ProjectTint.moss.color
            let barW = s * 0.125
            let baseY = s * 0.76
            let bars: [(x: CGFloat, h: CGFloat, alpha: Double)] = [
                (0.24, 0.23, 0.45),
                (0.4375, 0.33, 1.0),
                (0.635, 0.46, 0.72)
            ]
            let corner = max(1, s * 0.035)
            for bar in bars {
                let rect = CGRect(x: s * bar.x, y: baseY - s * bar.h, width: barW, height: s * bar.h)
                canvas.fill(Path(roundedRect: rect, cornerRadius: corner), with: .color(moss.opacity(bar.alpha)))
            }
            var guide = Path()
            guide.move(to: CGPoint(x: s * 0.2, y: s * 0.38))
            guide.addLine(to: CGPoint(x: s * 0.8, y: s * 0.38))
            let dash = StrokeStyle(lineWidth: max(1.0, s * 0.056), lineCap: .round, dash: [max(1.8, s * 0.09), max(1.5, s * 0.075)])
            canvas.stroke(guide, with: .color(moss), style: dash)
        }
    }
}

/// Minimal coral forward alarm clock mark for scheduled task tools (`task_*`).
private struct TaskClockMark: View {
    var body: some View {
        Canvas { canvas, size in
            let s = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height * 0.53)
            let radius = s * 0.25
            let color = GraphicsContext.Shading.color(ProjectTint.coral.color)
            let stroke = StrokeStyle(lineWidth: max(1.15, s * 0.068), lineCap: .round, lineJoin: .round)

            let dial = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            canvas.stroke(Path(ellipseIn: dial), with: color, style: stroke)

            var hands = Path()
            hands.move(to: CGPoint(x: center.x, y: center.y - radius * 0.5))
            hands.addLine(to: center)
            hands.addLine(to: CGPoint(x: center.x + radius * 0.42, y: center.y + radius * 0.24))
            // Little alarm ears on top corners
            hands.move(to: CGPoint(x: s * 0.26, y: s * 0.28))
            hands.addLine(to: CGPoint(x: s * 0.35, y: s * 0.22))
            hands.move(to: CGPoint(x: s * 0.74, y: s * 0.28))
            hands.addLine(to: CGPoint(x: s * 0.65, y: s * 0.22))
            canvas.stroke(hands, with: color, style: stroke)
        }
    }
}

/// Minimal three-card layout grid with a lemon highlight tile for app arrangement tools (`app_*`).
private struct AppLayoutMark: View {
    var body: some View {
        Canvas { canvas, size in
            let s = min(size.width, size.height)
            let ink = GraphicsContext.Shading.color(Palette.onAccent)
            let lemon = GraphicsContext.Shading.color(AppSettings.Accent.lemon.color)
            let stroke = StrokeStyle(lineWidth: max(1.1, s * 0.064), lineCap: .round, lineJoin: .round)
            let inset = s * 0.23
            let gap = s * 0.08
            let cell = (s - inset * 2 - gap) / 2
            let corner = max(1.4, s * 0.06)

            let topLeft = CGRect(x: inset, y: inset, width: cell, height: cell)
            let topRight = CGRect(x: inset + cell + gap, y: inset, width: cell, height: cell)
            let bottom = CGRect(x: inset, y: inset + cell + gap, width: cell * 2 + gap, height: cell)

            let topRightPath = Path(roundedRect: topRight, cornerRadius: corner)
            canvas.fill(topRightPath, with: lemon)
            canvas.stroke(topRightPath, with: ink, style: stroke)
            canvas.stroke(Path(roundedRect: topLeft, cornerRadius: corner), with: ink, style: stroke)
            canvas.stroke(Path(roundedRect: bottom, cornerRadius: corner), with: ink, style: stroke)
        }
    }
}

/// What an answer looked at, along a thin line: each source by its mark, ticked off as it returns, amber where it
/// needs the person.
struct AskTimeline: View {
    var steps: [AskStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(steps) { step in
                HStack(alignment: .top, spacing: 9) {
                    AskStepIcon(step: step)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.title).font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink)
                        if let failure = step.failure {
                            Text(failure.kind?.needsSignIn == true ? String(localized: "\(failure.connector.displayName) 要重新登录") : String(localized: "\(failure.connector.displayName) 没连上"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.warn)
                        } else if let detail = step.detail {
                            Text(detail).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                    Group {
                        if !step.done {
                            ProgressView().controlSize(.mini)
                        } else if step.failure != nil {
                            StateGlyph(kind: .attention, size: 16)
                        } else {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(Palette.ink)
                        }
                    }
                    .frame(width: 18, height: 18)
                }
            }
        }
        .padding(.leading, 16)
        .overlay(alignment: .leading) { Rectangle().fill(Palette.line).frame(width: 1.5) }
        .padding(.leading, 13)
    }
}

/// A question's answer, one view from its first words to done so nothing jumps when it finishes: what it is doing
/// until the text starts, the cat beside it; the steps it took; the text as it is written, each figure after the
/// paragraph that speaks of it; its changes and buttons; and once done, the notes it kept and tasks it made, the
/// figures its text did not place, its cards, the pages a web search relied on, and what can be done with it.
private struct AskAnswerView: View {
    var turn: AskTurn
    @Binding var stepsOpen: Bool
    var showCard: (Int) -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    /// What streamed so far and when each stretch of it came, updated together so new words never show at full
    /// strength before they fade in. Nil until it first shows: what streamed before is there from the start.
    @State private var shown: String?
    @State private var arrivals = AskArrivals()
    @State private var replying: ShownReview?
    /// This answer's displayed figures, attachments and share image use the same choice
    /// even when a chart is recreated after scrolling. Never invalidate other turns.
    @State private var localPage: AskAnswerReading.Page?
    private var page: AskAnswerReading.Page {
        if let localPage, localPage.question == turn.questionId { return localPage }
        return ask.answerReading.page(turn.questionId)
    }

    private func select(_ choice: AskChartSelection, for id: String) {
        var next = page
        // Interacting with a streamed chart counts as reading the full report.
        if turn.isRunning { next.expanded = true }
        next.selections[id] = choice
        ask.answerReading.remember(next)
        localPage = next
    }

    @State private var copied = false
    @State private var overlapsJump = false
    @Environment(\.askComposerInset) private var composerInset

    /// The answer once it is done; nil while it is written.
    private var answer: AskAnswer? { turn.status == .done ? turn.answer : nil }

    /// It was written while on screen (only then is `shown` set): its figures, cards and buttons come in as they land,
    /// rather than being there as in a conversation opened afterwards.
    private var arrivedHere: Bool { shown != nil }

    var body: some View {
        let draft = ask.draft(for: turn)
        let folded = answer?.summaryParagraphs != nil && !page.expanded
        let preview = folded ? turn.reportSummary : nil
        let text = preview ?? answer?.answer ?? shown ?? AskParagraphs.streamed(draft)
        VStack(alignment: .leading, spacing: 12) {
            if model.marksDemo, turn.byRules == true, turn.fromTask != true {
                Text("示例分析").font(.caption.bold()).foregroundStyle(Palette.ink2)
                    .accessibilityIdentifier("sampleAnalysis")
            }
            if turn.byRules != true || turn.seconds != nil {
                AskStatusLine(turn: turn, live: text.isEmpty && answer == nil, open: $stepsOpen, paused: !ask.isVisible)
            }
            VStack(alignment: .leading, spacing: 14) {
                if !text.isEmpty { prose(text) }
                // A change waits here for the person's go-ahead, and a button for them to act, and stay as they are
                // made.
                AskTurnActions(turn: turn, arriving: answer == nil)
                if let answer {
                    if preview != nil {
                        expand
                        actions(answer)
                    } else {
                        foot(answer)
                    }
                }
            }
        }
        .onAppear { if answer == nil { update(AskParagraphs.streamed(draft)) } }
        .onChange(of: draft) { _, next in if answer == nil { update(AskParagraphs.streamed(next)) } }
        // Words stop fading in shortly after the last came, even while the model goes to read more.
        .task(id: arrivals.stretches.last?.at) {
            guard arrivals.stretches.last != nil else { return }
            try? await Task.sleep(for: .milliseconds(500))
            arrivals.settle()
        }
        .sheet(item: $replying) { ReplyView(review: $0.review, draft: $0.draft) }
    }

    private var expand: some View {
        let inset = composerInset
        return Button {
            guard !page.expanded else { return }
            var next = page
            next.expanded = true
            ask.answerReading.remember(next)
            localPage = next
            Analytics.askEvidence(.expandReport)
        } label: {
            HStack(spacing: 7) {
                Text("展开完整报告").fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Palette.track, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressStyle())
        .accessibilityIdentifier("askExpandReport")
        .onGeometryChange(for: Bool.self) { proxy in
            AskReportOverlap.overlaps(button: proxy.size, viewport: proxy.bounds(of: .scrollView), inset: inset)
        } action: { overlapsJump = $0 }
        .preference(key: AskReportOverlap.self, value: overlapsJump)
    }

    private func update(_ text: String) {
        arrivals.update(text)
        shown = text
    }

    private func prose(_ text: String) -> some View {
        let figures = if let answer {
            AskText.figures(in: text) { answer.figure($0) }
        } else {
            AskText.figures(in: text, resolve: turn.figure(named:))
        }
        let feedback: AskSelectionFeedback? = (!model.settings.demoMode && ask.consented && turn.access != nil && answer != nil && turn.ownKey == true && turn.byRules != true)
            ? AskSelectionFeedback(reported: turn.reported == true) {
                AskTextSelection.shared.clear()
                ask.feedbackTurn = turn
            }
            : nil
        // Preserve an independently focusable button for assistive technologies.
        let citations = AskCitations(answer, assistive: voiceOver || switchControl)
        return AskProse(text: text, cards: answer?.cards.count ?? 0, tiles: citations.needsTiles, arrivals: answer == nil ? arrivals.stretches : [],
                        streaming: answer == nil, paused: !ask.isVisible, selectable: true, figures: figures,
                        onCite: showCard, feedback: feedback, inline: citations.inline) { inserted in
            switch inserted {
            case .figures(let shown): self.figures(shown, at: 0)
            case .cards(let numbers): tiles(numbers, comparisons: citations.comparisons)
            }
        }
        .tint(Palette.ink)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "snuffle-card", let number = Int(url.host() ?? "") else { return .systemAction }
            showCard(number)
            return .handled
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askAnswer")
    }

    /// Once done: what it kept, made and offers, the figures its text did not place (an answer from before figures
    /// went into the text keeps them all here), the cards it does not cite, its pages, and copying or rating it;
    /// landing, in that order.
    @ViewBuilder
    private func foot(_ answer: AskAnswer) -> some View {
        ForEach(turn.memory ?? [], id: \.self) { change in MemoryChangeRow(change: change).arrives(0, live: arrivedHere) }
        if turn.memoryRejected == true {
            HStack(spacing: 10) {
                StateGlyph(kind: .attention)
                Text("这条记忆没有保存，请确认内容和项目。")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("memoryRejected")
                Spacer(minLength: 0)
            }
            .stripSurface()
            .arrives(0, live: arrivedHere)
        }
        ForEach(turn.tasks ?? [], id: \.self) { id in TaskCard(id: id).arrives(0, live: arrivedHere) }
        if let refusal = turn.needsPro, !model.pro.isPro { ProOfferRow(refusal: refusal).arrives(0, live: arrivedHere) }
        let unplaced = answer.unplaced
        let cited = Set(AskText.cited(answer.answer))
        let loose = answer.cards.indices.map { $0 + 1 }.filter { !cited.contains($0) }
        let cardsAt = unplaced.isEmpty ? 1 : 2
        let linksAt = cardsAt + (loose.isEmpty ? 0 : 1)
        if !unplaced.isEmpty { figures(unplaced, at: 1) }
        if !loose.isEmpty {
            tiles(loose, compact: !answer.charts.isEmpty && !voiceOver && !switchControl)
                .arrives(cardsAt, live: arrivedHere)
        }
        if !answer.links.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(answer.links, id: \.url) { link in
                    if let url = URL(string: link.url), url.scheme == "https" {
                        OutLink(title: link.title.ifEmpty(url.host() ?? link.url), url: url)
                    }
                }
            }
            .arrives(linksAt, live: arrivedHere)
        }
        actions(answer).arrives(answer.links.isEmpty ? linksAt : linksAt + 1, live: arrivedHere)
    }

    // MARK: Figures

    /// Cited numbers' tiles; while the answer streams, their places.
    private func tiles(_ numbers: [Int], comparisons: Set<Int> = [], compact: Bool = false) -> some View {
        AskCardRow(numbers: numbers, comparisons: comparisons, compact: compact, card: { number in
            answer.flatMap { $0.cards.indices.contains(number - 1) ? $0.cards[number - 1] : nil }
        }, days: { card in
            turn.step(for: card)?.visual?.days(behind: card)
        }, open: showCard)
    }

    /// Figures in a row: each chart and review alone, pictures side by side, coming in `at` their place among what
    /// lands.
    private func figures(_ figures: [AskFigure], at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.runs(figures), id: \.id) { run in
                Group {
                    switch run {
                    case .chart(let id): chart(id)
                    case .review(let id): review(id)
                    case .images(let ids): AskImagesView(sources: ids.map { .answer(turn.id, $0) })
                    }
                }
                .arrives(index, live: arrivedHere)
            }
        }
    }

    private enum Run {
        case chart(String)
        case review(String)
        case images([String])

        /// By its first figure, so a picture joining a run keeps the run where it is.
        var id: String {
            switch self {
            case .chart(let id): "chart-" + id
            case .review(let id): "review-" + id
            case .images(let ids): "image-" + (ids.first ?? "")
            }
        }
    }

    private static func runs(_ figures: [AskFigure]) -> [Run] {
        figures.reduce(into: []) { runs, figure in
            switch figure {
            case .chart(let id): runs.append(.chart(id))
            case .review(let id): runs.append(.review(id))
            case .image(let id):
                if case .images(let ids) = runs.last { runs[runs.count - 1] = .images(ids + [id]) } else { runs.append(.images([id])) }
            }
        }
    }

    @ViewBuilder
    private func chart(_ id: String) -> some View {
        if let step = turn.step(id), let visual = step.visual {
            let attachment = turn.chartAttachment(id)
            if let exploration = turn.exploration(for: id) {
                AskExplorationView(exploration: exploration, step: step, companion: turn.step(exploration.companionCallId),
                                   detailSource: turn.step(exploration.detail?.callId), attachments: turn.chartAttachments(exploration),
                                   snapshot: page.selections[id], onSelection: { select($0, for: id) })
            } else if visual.kind == .insight {
                AskInsightView(visual: visual, title: step.title, projectId: step.projectId, attachment: attachment)
            } else {
                AskChartView(visual: visual, title: step.title, source: step.source, attachment: attachment, evidence: step,
                             snapshot: page.selections[id], onSelection: { select($0, for: id) })
            }
        }
    }

    @ViewBuilder
    private func review(_ id: String) -> some View {
        if let shown = shownReview(id) {
            // While the text is written its reply is not yet: its place is kept, so nothing below moves when it comes.
            ReviewCard(review: shown.review, project: shown.project, showsProject: model.projects.count > 1, draft: shown.draft,
                       drafting: answer == nil) {
                if shown.review.canReply {
                    replying = shown
                } else if let project = shown.project, !model.settings.demoMode {
                    sheets.openSignIn(to: .appStore, of: project)
                }
            }
        }
    }

    private struct ShownReview: Identifiable {
        var review: Review
        var project: Project?
        /// The reply the answer proposes (`AskActions.reviewReply`).
        var proposal: AskProposal?
        var draft: String? { proposal?.fields["reply"] }
        var id: String { review.id }
    }

    /// A review the answer shows, as the phone holds it now (answered since, or gone with a refresh, it follows).
    private func shownReview(_ id: String) -> ShownReview? {
        for (projectId, held) in model.cache.reviews {
            if let review = held.first(where: { $0.id == id }) {
                let proposal = answer?.proposals.first { $0.item == id && $0.action == AskActions.reviewReply.name }
                return ShownReview(review: review, project: model.projects.first { $0.id == projectId }, proposal: proposal)
            }
        }
        return nil
    }

    // MARK: Once done

    /// Official answers offer a rating. A new downvote also invites the person to send feedback.
    private func actions(_ answer: AskAnswer) -> some View {
        HStack(spacing: 0) {
            button(copied ? "checkmark" : "doc.on.doc", label: String(localized: "复制")) {
                UIPasteboard.general.string = AskText.plain(answer.answer)
                model.feedback.success()
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .accessibilityIdentifier("askCopy")
            button("square.and.arrow.up", label: String(localized: "分享")) {
                model.feedback.tap()
                sheets.openShare(.answer(turn, selections: page.selections), from: .answer)
            }
            .accessibilityIdentifier("askShare")
            if model.marksDemo, ask.openId.flatMap({ ask.conversation($0) })?.turns.last?.id == turn.id {
                Spacer(minLength: 8)
                Button(model.workspace.projects.isEmpty ? "连接我的产品" : "退出示例模式") {
                    model.update { $0.demoMode = false }
                    if model.needsOnboarding {
                        Analytics.addProjectOpened(.ask)
                        sheets.connectSample = true
                    }
                }
                .font(.subheadline.bold())
                .foregroundStyle(Palette.ink)
                .frame(minHeight: 44)
                .accessibilityIdentifier("sampleConnect")
            }
            if !model.settings.demoMode, turn.ownKey != true, turn.byRules != true {
                rate(1, systemImage: "hand.thumbsup", label: String(localized: "有用"))
                rate(-1, systemImage: "hand.thumbsdown", label: String(localized: "没用"))
            }
        }
        .padding(.leading, -13)
        .padding(.top, -10)
    }

    private func button(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.rowIcon)
                .foregroundStyle(Palette.mute)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.88))
        .accessibilityLabel(label)
    }

    private func rate(_ rating: Int, systemImage: String, label: String) -> some View {
        let chosen = turn.rating == rating
        return Button {
            model.feedback.select()
            ask.rate(turn.id, rating)
            if rating == -1, !chosen, turn.reported != true, ask.consented, turn.access != nil { ask.feedbackTurn = turn }
        } label: {
            Image(systemName: chosen ? systemImage + ".fill" : systemImage)
                .font(.rowIcon)
                .foregroundStyle(chosen ? Palette.ink : Palette.mute)
                .symbolEffect(.bounce, value: chosen)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.88))
        .accessibilityLabel(label)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(rating > 0 ? "askRateUp" : "askRateDown")
    }
}

/// A question that stopped or failed, what to do about it, and whether it was charged.
private struct AskFailureView: View {
    var turn: AskTurn
    var projectId: UUID?
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                StateGlyph(kind: turn.status == .stopped ? .declined : .attention).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                    if let note {
                        Text(verbatim: note).font(.system(size: 13)).foregroundStyle(Palette.ink2).lineLimit(3)
                    }
                }
            }
            if signIn != nil || offersPro || canRetry {
                HStack(spacing: 8) {
                    if let signIn {
                        Button(String(localized: "重新登录 \(signIn.platform.displayName)")) {
                            if let project = model.projects.first(where: { $0.id == signIn.projectId }) {
                                sheets.openSignIn(to: signIn.platform, of: project)
                            }
                        }
                        .buttonStyle(WideButtonStyle(role: canRetry ? .secondary : .primary))
                    }
                    if offersPro {
                        Button(String(localized: "看看 Pro")) { sheets.openPaywall(.ask) }
                            .buttonStyle(WideButtonStyle())
                    }
                    if canRetry {
                        Button(turn.status == .stopped ? String(localized: "重新问") : String(localized: "再试一次")) { ask.retry(turn.id) }
                            .buttonStyle(WideButtonStyle())
                            .accessibilityIdentifier("askRetry")
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var code: String { turn.failure?.code ?? "" }

    private var offersPro: Bool { code == "plan" || code == "project_locked" }

    private var canRetry: Bool {
        turn.failure != .attachment && !["upgrade", "quota", "plan", "blocked", "attest", "project_removed"].contains(code)
    }

    /// Under the title: an own provider's own words; when the week comes back; or that nothing was charged. A run that
    /// failed on our side gets its points back, one refused never took any (`PROTOCOL.md`, "Quota"); one cut off
    /// keeps what it used.
    private var note: String? {
        if turn.ownKey == true { return turn.failure?.message }
        if code == "quota" { return turn.failure?.resetsAt.map(AskQuota.reset) }
        guard turn.status == .failed, !["offline", "interrupted", "state", "project_removed", "project_locked"].contains(code) else { return nil }
        return String(localized: "没扣额度")
    }

    /// A source the answer needed asked to be signed in to again.
    private var signIn: (platform: ConnectorID, projectId: UUID)? {
        guard turn.failure != .attachment,
              let step = turn.steps.first(where: { $0.failure?.kind?.needsSignIn == true }), let failure = step.failure,
              let projectId = step.projectId ?? projectId else { return nil }
        return (failure.connector, projectId)
    }

    private var title: String {
        if turn.status == .stopped { return String(localized: "已停止") }
        if turn.failure == .attachment { return String(localized: "原来的数据已无法访问，请重新选择。") }
        switch code {
        case "offline": return String(localized: "连不上 snuffle.ai，检查网络后再试")
        case "interrupted": return String(localized: "App 去了后台，回来后会接着问")
        case "busy": return String(localized: "今天问得太多了，明天再来")
        case "unavailable", "paused": return String(localized: "问问暂时不可用，稍后再试")
        case "region": return String(localized: "问问暂不支持你所在的地区")
        case "upgrade": return String(localized: "更新 Snuffle 后才能接着问")
        case "quota": return String(localized: "额度用完了")
        case "plan", "project_locked": return String(localized: "开通 Pro 后才能用")
        case "project_removed": return String(localized: "项目已移除")
        case "blocked": return String(localized: "这个账户暂时不能用问问")
        case "attest": return String(localized: "这台设备没通过校验")
        case "invalid": return String(localized: "这个问题发不出去，换个说法试试")
        case "key": return String(localized: "模型服务商不认这个 Key")
        case "limit": return String(localized: "你的 Key 额度用完了，或请求太频繁")
        case "provider": return String(localized: "模型服务出错了")
        default: return String(localized: "回答时出了点问题")
        }
    }
}

/// What 问问 did or asks of the person while answering: its changes, each with its go-ahead or undo, then its buttons
/// for what only the person can do.
struct AskTurnActions: View {
    var turn: AskTurn
    /// Each slides in as it comes, while the question runs.
    var arriving = false

    var body: some View {
        // The app's own changes show as made, with no card: the person sees them, says to put them back, or takes them
        // back in 改动记录.
        ForEach((turn.changes ?? []).filter { !$0.madeOnPhone }) { change in
            AskChangeCard(change: change, turnId: turn.id).transition(arriving ? .opacity.combined(with: .move(edge: .bottom)) : .identity)
        }
        ForEach(turn.offers ?? []) { offer in
            AskOfferCard(offer: offer, turnId: turn.id).transition(arriving ? .opacity.combined(with: .move(edge: .bottom)) : .identity)
        }
    }
}
