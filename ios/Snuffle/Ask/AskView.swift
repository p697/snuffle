import SnuffleKit
import SwiftUI

/// 问问: its home, and a conversation pushed over it. While a conversation is open RootView hides the tab bar.
struct AskView: View {
    @Environment(AskStore.self) private var ask

    var body: some View {
        NavigationStack(path: Binding(get: { ask.openId.map { [$0] } ?? [] }, set: { ask.open($0.last) })) {
            AskHomeView()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: UUID.self) { id in
                    AskChatView(conversationId: id)
                        .toolbar(.hidden, for: .navigationBar)
                }
        }
    }
}

/// The home of 问问: what is left to ask with, which projects to ask about, questions worth asking from the last
/// refresh, recent conversations and the input.
struct AskHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(TaskStore.self) private var tasks
    @Environment(\.tabBarClearance) private var clearance
    @Environment(\.pageShown) private var shown
    @State private var text = ""
    @State private var quota = false
    @AppStorage("briefOfferHidden") private var briefOfferHidden = false
    @FocusState private var focused: Bool

    private var scope: UUID? { ask.scope.flatMap { id in model.projects.contains { $0.id == id } ? id : nil } }
    private var projects: [Project] { ask.projects(for: scope) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !ask.consented || ask.waiting != nil {
                    AskConsentCard()
                }
                if model.projects.count > 1 { scopes }
                suggestions
                briefOffer
                recent
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.bottom, clearance + 88, for: .scrollContent)
        .background(Palette.paper)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if ask.consented { AskQuotaNotice() }
                AskInput(text: $text, placeholder: ask.isOut && ask.consented ? String(localized: "额度恢复后再问") : String(localized: "问问你的数据…"), running: false, disabled: ask.isOut && ask.consented, focused: $focused) {
                    ask.ask(text, about: scope, from: .typed)
                    text = ""
                    focused = false
                }
            }
            .padding(.horizontal, 12)
            // Clear of the cat's ears over the refresh button.
            .padding(.bottom, focused ? 8 : clearance + 16)
        }
        // Nothing goes to snuffle.ai before the person agreed to ask.
        .task(id: shown && ask.consented) {
            if shown, ask.consented { await ask.refreshAccount() }
        }
        .sheet(isPresented: $quota) { AskQuotaSheet() }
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

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("问问").font(Typeface.title(40)).foregroundStyle(Palette.ink)
            if model.marksDemo {
                Text("示例").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2)
            }
            Spacer()
            AskQuotaButton(quota: $quota)
            RoundIconButton(systemName: tasks.tasks.contains { !$0.paused } ? "alarm.fill" : "alarm", label: String(localized: "定时")) {
                tasks.listShown = true
            }
            .accessibilityIdentifier("askTasks")
        }
        .padding(.horizontal, 4)
    }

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

    /// 全部项目, then each project the free plan opens.
    private var scopes: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(String(localized: "全部项目"), selected: scope == nil) { ask.scope = nil }
                ForEach(model.projects.filter { !model.isLocked($0) }) { project in
                    chip(project.name, project: project, selected: scope == project.id) { ask.scope = project.id }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
    }

    private func chip(_ title: String, project: Project? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let project { ProjectBadge(project: project, size: 20) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 14, weight: selected ? .bold : .semibold))
            .foregroundStyle(selected ? Palette.paper : Palette.ink)
            .padding(.leading, project == nil ? 14 : 6)
            .padding(.trailing, 14)
            .frame(minHeight: 36)
            .background(selected ? Palette.ink : Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? .clear : Palette.line))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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

    @ViewBuilder
    private var recent: some View {
        let conversations = ask.conversations
        if !conversations.isEmpty {
            HStack {
                SectionLabel(String(localized: "最近"))
                Text("只在本机").font(.system(size: 12)).foregroundStyle(Palette.mute)
            }
            .padding(.top, 8)
            CardGroup {
                ForEach(Array(conversations.prefix(20).enumerated()), id: \.element.id) { index, conversation in
                    if index > 0 { RowDivider() }
                    Button { ask.open(conversation.id) } label: {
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
}

/// A question worth asking, its telling part in bold, with the project's badge when every project is in scope.
private struct SuggestionRow: View {
    var suggestion: AskSuggestions.Suggestion
    var project: Project?

    var body: some View {
        HStack(spacing: 12) {
            if let project {
                ProjectBadge(project: project, size: 28)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 28, height: 28)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text(attributed)
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.up.forward").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.faint)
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
            Image(systemName: "chevron.forward").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.faint)
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    /// A task's conversation goes by the task's name; one whose task was deleted keeps its first run's title.
    private var title: String {
        conversation.taskId.flatMap { tasks.task($0) }.map(TaskText.name) ?? conversation.title
    }
}

/// The input at the bottom of 问问 and of a conversation: a field and a send button that stops a running answer.
struct AskInput: View {
    @Binding var text: String
    var placeholder: String
    var running: Bool
    var disabled: Bool
    var focused: FocusState<Bool>.Binding
    var stop: (() -> Void)?
    var send: () -> Void

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $text, axis: .vertical)
                .font(.system(size: 16))
                .lineLimit(1...5)
                .focused(focused)
                .submitLabel(.send)
                .onSubmit { if !empty, !running { send() } }
                .onChange(of: text) { _, value in
                    if value.count > AskStore.maxQuestion { text = String(value.prefix(AskStore.maxQuestion)) }
                }
                .padding(.leading, 18)
                .padding(.vertical, 13)
                .disabled(disabled)
                .accessibilityIdentifier("askInput")
            Button {
                if running { stop?() } else { send() }
            } label: {
                Image(systemName: running ? "stop.fill" : "arrow.up")
                    .font(.system(size: running ? 13 : 16, weight: .heavy))
                    .foregroundStyle(Palette.paper)
                    .frame(width: 38, height: 38)
                    .background(Palette.ink.opacity(running || !empty ? 1 : 0.25), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!running && (empty || disabled))
            .padding(5)
            .accessibilityLabel(running ? Text("停止") : Text("发送"))
            .accessibilityIdentifier(running ? "askStop" : "askSend")
        }
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.line))
        .shadow(color: Palette.shadow.opacity(0.08), radius: 12, y: 4)
    }
}

/// Before the first question: what leaves the phone and where it goes (App Review 5.1.2(i)), once.
struct AskConsentCard: View {
    @Environment(AskStore.self) private var ask
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SniffingCat(size: 44, sniffing: false)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 6) {
                    Text("问问你的数据").font(.system(size: 19, weight: .heavy))
                    // Where questions go: the official models through snuffle.ai, or the person's own one directly.
                    Group {
                        if ask.ownModel == nil {
                            Text("回答时，问题和要用到的汇总数字会经 snuffle.ai 发给 OpenAI 或 Anthropic，不含任何用户的个人信息。账号和密钥一直留在这台 iPhone 上。")
                        } else {
                            Text("回答时，问题和要用到的汇总数字会从这台 iPhone 直接发给你设置的模型，不含任何用户的个人信息。")
                        }
                    }
                    .font(.system(size: 14))
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let waiting = ask.waiting {
                Text(verbatim: "“\(waiting.question)”")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            // Side by side when both fit; longer languages put the policy under the button.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { agree; policy }
                VStack(alignment: .leading, spacing: 0) { agree; policy }
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.line))
    }

    private var agree: some View {
        Button(ask.waiting == nil ? String(localized: "好，开始问") : String(localized: "好，问吧")) { ask.consent() }
            .font(.system(size: 15, weight: .heavy))
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(accent, in: Capsule())
            .buttonStyle(.plain)
            .accessibilityIdentifier("askConsent")
    }

    private var policy: some View {
        Link("隐私政策", destination: URL(string: "https://snuffle.ai/privacy")!)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Palette.ink)
            .frame(minHeight: 44)
            .padding(.horizontal, 6)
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
                Image(systemName: kind == nil ? "bubble.left.and.text.bubble.right" : "sparkle")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 28, height: 28)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(attributed)
                    .font(.system(size: 15))
                    .foregroundStyle(kind == nil ? Palette.ink2 : Palette.ink)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.forward").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.faint)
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
