import SnuffleKit
import SwiftUI

/// A conversation in 问问, with the whole screen: questions, the steps each answer took, answers whose numbers link to
/// their cards, and an input for the next question.
struct AskChatView: View {
    var conversationId: UUID
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @State private var text = ""
    @State private var shownCard: ShownCard?
    @State private var quota = false
    @FocusState private var focused: Bool

    private var conversation: AskConversation? { ask.conversation(conversationId) }
    private var running: AskTurn? { conversation?.turns.last { $0.isRunning } }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(conversation?.turns ?? []) { turn in
                            AskTurnView(turn: turn, conversation: conversation!, isLast: turn.id == conversation?.turns.last?.id) { card in
                                shownCard = ShownCard(turnId: turn.id, index: card)
                            }
                            .id(turn.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    if let last = conversation?.turns.last?.id { proxy.scrollTo(last, anchor: .top) }
                }
                .onChange(of: conversation?.turns.last?.id) { _, last in
                    guard let last else { return }
                    withAnimation(.snappy) { proxy.scrollTo(last, anchor: .top) }
                }
                .onChange(of: conversation?.turns.last?.status) { _, status in
                    // Ended without an answer: what to do next is at the turn's foot, keep it in view.
                    guard status == .stopped || status == .failed, let last = conversation?.turns.last?.id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            bottom
        }
        .background(Palette.paper)
        .sheet(item: $shownCard) { shown in
            if let turn = conversation?.turns.first(where: { $0.id == shown.turnId }), let cards = turn.answer?.cards, cards.indices.contains(shown.index - 1) {
                AskCardSheet(card: cards[shown.index - 1], number: shown.index, step: turn.step(for: cards[shown.index - 1]), links: turn.answer?.links ?? [])
            }
        }
        .sheet(isPresented: $quota) { AskQuotaSheet() }
        .onAppear { ask.open(conversationId) }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            RoundIconButton(systemName: "chevron.backward", label: String(localized: "返回")) { ask.open(nil) }
                .accessibilityIdentifier("askBack")
            HStack(spacing: 6) {
                if let project = ask.project(conversation?.projectId) {
                    ProjectBadge(project: project, size: 22)
                    Text(project.name)
                } else {
                    Image(systemName: "square.grid.2x2").font(.system(size: 13, weight: .bold))
                    Text("全部项目")
                }
            }
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
            Spacer(minLength: 8)
            AskQuotaButton(quota: $quota)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var bottom: some View {
        VStack(spacing: 8) {
            if running == nil { AskQuotaNotice() }
            AskInput(text: $text, placeholder: ask.isOut ? String(localized: "额度恢复后再问") : String(localized: "接着问…"), running: running != nil, disabled: ask.isOut, focused: $focused) {
                ask.stop(running?.id ?? UUID())
            } send: {
                ask.ask(text, about: conversation?.projectId, in: conversationId, from: .followUp)
                text = ""
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    struct ShownCard: Identifiable {
        var turnId: UUID
        var index: Int
        var id: String { "\(turnId)-\(index)" }
    }
}

/// One question and what came of it.
private struct AskTurnView: View {
    var turn: AskTurn
    var conversation: AskConversation
    var isLast: Bool
    var showCard: (Int) -> Void
    @Environment(AskStore.self) private var ask
    @State private var stepsOpen = false
    @State private var reporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if turn.fromTask == true {
                // Asked by a task at its time, not typed: when, above what it found.
                Label(turn.question, systemImage: "alarm")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity)
            } else {
                Text(turn.question)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Palette.ink, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 40)
                    .textSelection(.enabled)
            }
            switch turn.status {
            case .running:
                AskRunningView(turn: turn)
            case .done:
                if let answer = turn.answer {
                    AskAnswerView(answer: answer, showCard: showCard)
                    ForEach(turn.tasks ?? [], id: \.self) { id in TaskCard(id: id) }
                    footer
                    if stepsOpen { AskSteps(steps: turn.steps) }
                    if isLast, !answer.followUps.isEmpty { followUps(answer.followUps) }
                }
            case .failed, .stopped:
                if !turn.draft.isEmpty {
                    Text(AskText.plain(turn.draft)).font(.system(size: 16)).foregroundStyle(Palette.ink2)
                }
                AskFailureView(turn: turn, projectId: conversation.projectId)
            }
        }
    }

    /// "查了 3 处 · 18 秒", opening the steps; 👍👎 on an official answer; and reporting it.
    private var footer: some View {
        HStack {
            Button {
                withAnimation(.snappy) { stepsOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.up)
                    Text(summary)
                    Image(systemName: stepsOpen ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .bold))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(minHeight: 32)
            }
            .buttonStyle(.plain)
            .disabled(turn.steps.isEmpty)
            Spacer(minLength: 8)
            if turn.ownKey != true, turn.byRules != true {
                rate(1, systemImage: "hand.thumbsup", label: String(localized: "有用"))
                rate(-1, systemImage: "hand.thumbsdown", label: String(localized: "没用"))
            }
            if turn.byRules != true {
                Button { reporting = true } label: {
                    Image(systemName: turn.reported == true ? "flag.fill" : "flag")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .frame(width: 44, height: 32)
                }
                .buttonStyle(.plain)
                .disabled(turn.reported == true)
                .accessibilityLabel(turn.reported == true ? String(localized: "已反馈") : String(localized: "反馈这条回答"))
                .accessibilityIdentifier("askReport")
            }
        }
        .sheet(isPresented: $reporting) { AskReportSheet(turnId: turn.id) }
    }

    private func rate(_ rating: Int, systemImage: String, label: String) -> some View {
        let chosen = turn.rating == rating
        return Button { ask.rate(turn.id, rating) } label: {
            Image(systemName: chosen ? systemImage + ".fill" : systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(chosen ? Palette.ink : Palette.ink2)
                .symbolEffect(.bounce, value: chosen)
                .frame(width: 40, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(rating > 0 ? "askRateUp" : "askRateDown")
    }

    private var summary: String {
        let seconds = Int((turn.seconds ?? 0).rounded())
        let looked = turn.steps.count
        if looked == 0 { return String(localized: "用了 \(seconds) 秒，没有另外查数据") }
        return String(localized: "查了 \(looked) 处 · \(seconds) 秒", comment: "How many sources and searches an answer looked at, and how long it took.")
    }

    private func followUps(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(list, id: \.self) { question in
                Button {
                    ask.ask(question, about: conversation.projectId, in: conversation.id, from: .followUp)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2)
                        Text(question).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Palette.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.line))
                }
                .buttonStyle(.plain)
                .disabled(ask.isOut)
            }
        }
        .accessibilityIdentifier("askFollowUps")
    }
}

/// While an answer is found: the cat sniffing with the seconds so far, the steps, and the text as it is written.
private struct AskRunningView: View {
    var turn: AskTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SniffingCat(size: 40)
                Text(status).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                Spacer()
                TimelineView(.periodic(from: turn.askedAt, by: 1)) { context in
                    Text(verbatim: "\(max(0, Int(context.date.timeIntervalSince(turn.askedAt))))s")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.ink2)
                }
            }
            .accessibilityElement(children: .combine)
            if !turn.steps.isEmpty { AskSteps(steps: turn.steps) }
            if !turn.draft.isEmpty {
                Text(AskText.plain(turn.draft))
                    .font(.system(size: 16))
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("askRunning")
    }

    private var status: String {
        if !turn.draft.isEmpty { return String(localized: "正在写…") }
        if let step = turn.steps.last(where: { !$0.done }) {
            return step.searching ? String(localized: "正在上网搜…") : String(localized: "正在查数据…")
        }
        return String(localized: "正在想…")
    }
}

/// What an answer looked at, ticked off as each returns.
struct AskSteps: View {
    var steps: [AskStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps) { step in
                HStack(alignment: .top, spacing: 10) {
                    icon(step).frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                        if let failure = step.failure {
                            Text(failure.kind?.needsSignIn == true ? String(localized: "\(failure.platform.displayName) 要重新登录") : String(localized: "\(failure.platform.displayName) 没连上"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.warn)
                        } else if let detail = step.detail {
                            Text(detail).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                    Group {
                        if step.done {
                            Image(systemName: step.failure == nil ? "checkmark" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .heavy))
                                .foregroundStyle(step.failure == nil ? Palette.up : Palette.warn)
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .frame(width: 18, height: 18)
                }
                .padding(.vertical, 7)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func icon(_ step: AskStep) -> some View {
        if let source = step.source {
            PlatformLogo(platform: source, size: 22)
        } else {
            Image(systemName: step.searching ? "globe" : "clock.arrow.circlepath")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.ink)
                .frame(width: 22, height: 22)
                .background(Palette.pill, in: Circle())
        }
    }
}

/// An answer: its first paragraph as the conclusion, cited numbers marked and linked to their cards, the cards, and
/// the pages a web search relied on.
private struct AskAnswerView: View {
    var answer: AskAnswer
    var showCard: (Int) -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, paragraph in
                    Text(attributed(paragraph, lead: index == 0))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .tint(Palette.ink)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "snuffle-card", let number = Int(url.host() ?? "") else { return .systemAction }
                showCard(number)
                return .handled
            })
            .textSelection(.enabled)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(AskText.plain(answer.answer))
            if !answer.cards.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(Array(answer.cards.enumerated()), id: \.offset) { index, card in
                        Button { showCard(index + 1) } label: { AskCardTile(card: card, number: index + 1) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("askCard-\(index + 1)")
                    }
                }
            }
            if !answer.links.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(answer.links, id: \.url) { link in
                        if let url = URL(string: link.url), url.scheme == "https" {
                            OutLink(title: link.title.ifEmpty(url.host() ?? link.url), url: url)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("askAnswer")
    }

    /// Paragraphs and "- " items, each one block.
    private var paragraphs: [String] {
        answer.answer
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("- ") ? "•  " + $0.dropFirst(2) : $0 }
    }

    private func attributed(_ paragraph: String, lead: Bool) -> AttributedString {
        var result = AttributedString()
        let font = Font.system(size: lead ? 17 : 16, weight: lead ? .bold : .regular)
        for run in AskText.runs(paragraph) {
            var piece = AttributedString(run.text)
            piece.font = font
            if let card = run.card, card <= answer.cards.count {
                piece.font = .system(size: lead ? 17 : 16, weight: .heavy)
                piece.backgroundColor = accent.opacity(0.45)
                piece.link = URL(string: "snuffle-card://\(card)")
                result += piece
                var mark = AttributedString(Self.superscript(card))
                mark.font = .system(size: 11, weight: .heavy)
                mark.foregroundColor = Palette.ink2
                mark.link = URL(string: "snuffle-card://\(card)")
                result += mark
            } else {
                result += piece
            }
        }
        return result
    }

    static func superscript(_ number: Int) -> String {
        let digits: [Character] = ["⁰", "¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹"]
        return String(String(number).compactMap { $0.wholeNumberValue.map { digits[$0] } })
    }
}

/// A cited number: what it is, its value, and what it is set against.
private struct AskCardTile: View {
    var card: AskCard
    var number: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(card.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(2)
                Spacer(minLength: 4)
                Text(verbatim: AskAnswerView.superscript(number)).font(.system(size: 12, weight: .heavy)).foregroundStyle(Palette.mute)
            }
            Text(card.text(card.value))
                .font(Typeface.number(30))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            HStack(spacing: 6) {
                if let change = card.change {
                    Text(verbatim: (change > 0 ? "▲ " : "▼ ") + Format.percent(abs(change)))
                        .font(.system(size: 12, weight: .heavy))
                        .foregroundStyle(change < 0 ? Palette.bad : Palette.up)
                        // Whole on one line; what it is set against gives way.
                        .fixedSize()
                }
                if let previous = card.previous {
                    Text(verbatim: [card.previousLabel, card.text(previous)].compactMap { $0 }.joined(separator: " "))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let platform = card.platform { PlatformLogo(platform: platform, size: 16) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: turn.status == .stopped ? "stop.circle" : "exclamationmark.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(turn.status == .stopped ? Palette.ink2 : Palette.warn)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                    if let note {
                        Text(verbatim: note).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(3)
                    }
                }
            }
            HStack(spacing: 8) {
                if let signIn {
                    Button(String(localized: "重新登录 \(signIn.platform.displayName)")) {
                        if let project = model.projects.first(where: { $0.id == signIn.projectId }) {
                            sheets.openSignIn(to: signIn.platform, of: project)
                        }
                    }
                    .buttonStyle(FailureButtonStyle(filled: true))
                }
                if code == "plan" {
                    Button(String(localized: "看看 Pro")) { sheets.openPaywall(.ask) }
                        .buttonStyle(FailureButtonStyle(filled: true))
                }
                if canRetry {
                    Button(turn.status == .stopped ? String(localized: "重新问") : String(localized: "再试一次")) { ask.retry(turn.id) }
                        .buttonStyle(FailureButtonStyle(filled: signIn == nil))
                        .accessibilityIdentifier("askRetry")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var code: String { turn.failure?.code ?? "" }

    private var canRetry: Bool { !["upgrade", "quota", "plan", "blocked", "attest"].contains(code) }

    /// Under the title: an own provider's own words; when the week comes back; or that nothing was charged. A run that
    /// failed on our side gets its points back, one refused never took any (`PROTOCOL.md`, "Quota"); one cut off
    /// keeps what it used.
    private var note: String? {
        if turn.ownKey == true { return turn.failure?.message }
        if code == "quota" { return turn.failure?.resetsAt.map(AskQuota.reset) }
        guard turn.status == .failed, !["offline", "interrupted", "state"].contains(code) else { return nil }
        return String(localized: "没扣额度")
    }

    /// A source the answer needed asked to be signed in to again.
    private var signIn: (platform: Platform, projectId: UUID)? {
        guard let step = turn.steps.first(where: { $0.failure?.kind?.needsSignIn == true }), let failure = step.failure,
              let projectId = step.projectId ?? projectId else { return nil }
        return (failure.platform, projectId)
    }

    private var title: String {
        if turn.status == .stopped { return String(localized: "已停止") }
        switch code {
        case "offline": return String(localized: "连不上 snuffle.ai，检查网络后再试")
        case "interrupted": return String(localized: "App 去了后台，回来后会接着问")
        case "busy": return String(localized: "今天问得太多了，明天再来")
        case "unavailable", "paused": return String(localized: "问问暂时不可用，稍后再试")
        case "region": return String(localized: "问问暂不支持你所在的地区")
        case "upgrade": return String(localized: "更新 Snuffle 后才能接着问")
        case "quota": return String(localized: "本周额度用完了")
        case "plan": return String(localized: "开通 Pro 后才能用")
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

private struct FailureButtonStyle: ButtonStyle {
    var filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .heavy))
            .foregroundStyle(filled ? Palette.paper : Palette.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .background(filled ? Palette.ink : Palette.pill, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
