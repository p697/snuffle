import SnuffleKit
import SwiftUI

/// 总览: one card per project, every number the way the project counts it. The refresh button lives in the tab bar.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    /// Where 设置 opens: its first page, or the projects for 调整顺序.
    @State private var settingsPath: [SettingsRoute] = []
    @State private var adding = false
    @State private var editingCard: Project?
    @State private var editingCounting: Project?
    @State private var editingToDos = false

    var body: some View {
        // 待你处理 where the person put it, while it has something to show (`ToDoLayout.shows`).
        let todos = model.toDos.card
        let showsToDos = model.toDoLayout.shows(todos)
        let cards = model.homeCards(toDos: showsToDos)
        let projects = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id, $0) })
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    HomeHeader(adding: $adding, showSettings: $showSettings)
                    ForEach(cards, id: \.self) { card in
                        switch card {
                        case .toDos:
                            ToDoCard(todos: todos)
                                .contextMenu { if !model.settings.demoMode { toDoMenu(cards) } }
                                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                        case .project(let id):
                            if let project = projects[id] { projectCard(project, cards: cards, showsToDos: showsToDos) }
                        }
                    }
                    if model.projects.isEmpty {
                        EmptyProjects()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                // Leave a gap above the floating refresh button at the end of the overview.
                .padding(.bottom, 24)
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: showsToDos)
            }
            .scrollIndicators(.hidden)
            .clearsTabBar()
            .background(Palette.paper)
            .refreshable { await model.refreshAll() }
            .navigationDestination(for: UUID.self) { id in
                if let project = model.projects.first(where: { $0.id == id }) {
                    ProjectDetailView(project: project)
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: { settingsPath = [] }) { SettingsView(path: settingsPath) }
            .sheet(isPresented: $adding) { AddProjectFlow() }
            .sheet(item: $editingCard) { project in CardEditor(project: project) }
            .sheet(item: $editingCounting) { project in CountingEditor(project: project) }
            .sheet(isPresented: $editingToDos) { ToDoEditor(layout: model.toDoLayout) }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func projectCard(_ project: Project, cards: [HomeCard], showsToDos: Bool) -> some View {
        NavigationLink(value: project.id) {
            ProjectCard(project: project)
        }
        .buttonStyle(.plain)
        .contextMenu {
            AskNumberMenu(project: project)
            // Demo projects are fixed; the person's own can be changed and put in another order.
            if !model.settings.demoMode {
                Button("编辑卡片", systemImage: "rectangle.on.rectangle") { editingCard = project }
                if project.posthog != nil {
                    Button("口径", systemImage: "function") { editingCounting = project }
                }
                moveButtons(.project(project.id), cards: cards, showsToDos: showsToDos)
            }
        }
    }

    /// 待你处理's menu: what it holds, where it sits, or off 总览 (back from 设置 › 项目).
    @ViewBuilder
    private func toDoMenu(_ cards: [HomeCard]) -> some View {
        Button("编辑卡片", systemImage: "rectangle.on.rectangle") { editingToDos = true }
        moveButtons(.toDos, cards: cards, showsToDos: true)
        if cards.last != .toDos {
            Button("移到最下面", systemImage: "arrow.down.to.line") { animate { model.moveToDosToBottom() } }
        }
        Button("隐藏", systemImage: "eye.slash") {
            animate { model.updateToDos { $0.hidden = true } }
            Analytics.toDosShown(false, from: .home)
        }
    }

    @ViewBuilder
    private func moveButtons(_ card: HomeCard, cards: [HomeCard], showsToDos: Bool) -> some View {
        if card != cards.first {
            Button("向上移动", systemImage: "arrow.up") { animate { model.moveOnHome(card, by: -1, toDos: showsToDos) } }
        }
        if card != cards.last {
            Button("向下移动", systemImage: "arrow.down") { animate { model.moveOnHome(card, by: 1, toDos: showsToDos) } }
        }
        if cards.count > 2 {
            Button("调整顺序", systemImage: "arrow.up.arrow.down") {
                settingsPath = [.projects]
                showSettings = true
            }
        }
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, change)
    }
}

/// Keep refresh status changes local so the list and its to-dos do not rebuild when the title rolls over.
private struct HomeHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var adding: Bool
    @Binding var showSettings: Bool

    /// 总览, the way out of demo mode, then a short muted line with when the last refresh was. While a refresh runs
    /// the title rolls over to its count ("第 12 次") and the line says when the one before it was. Where the title and
    /// the status do not fit on one line (long languages), the status sits under the title instead of shrinking away.
    /// Each layout is sized for the widest the header gets, resting or refreshing, so it never switches mid-refresh.
    var body: some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                steady { phase in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        title(phase)
                        demo
                        status(phase)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    steady { phase in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            title(phase)
                            demo
                        }
                    }
                    steady { status($0) }.padding(.leading, 2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    steady { title($0) }
                    HStack(spacing: 8) {
                        demo
                        status(.live)
                    }
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.86), value: model.isRefreshing)
            Spacer(minLength: 0)
            // Demo projects are fixed; the way out is the 示例 button.
            if !model.settings.demoMode {
                Button {
                    adding = true
                    Analytics.addProjectOpened(.home)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Palette.paper)
                        .frame(width: 44, height: 44)
                        .background(Palette.ink, in: Circle())
                }
                .accessibilityLabel("添加")
                .accessibilityIdentifier("homeAddProject")
            }
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 44)
                    .background(Palette.card, in: Circle())
                    .overlay(Circle().strokeBorder(Palette.line))
            }
            .accessibilityLabel("设置")
            .accessibilityIdentifier("settings")
        }
        .padding(.horizontal, 4)
    }

    /// The header as it rests and as it is during a refresh, at their widest, both hidden to size it; and as it is now.
    private enum Phase { case resting, refreshing, live }

    private func steady<Content: View>(@ViewBuilder _ content: (Phase) -> Content) -> some View {
        ZStack(alignment: .leading) {
            content(.resting).hidden().accessibilityHidden(true)
            content(.refreshing).hidden().accessibilityHidden(true)
        }
        // The two hidden phases reserve the space. Keep the live title and status out of sizing so
        // switching to the counter doesn't lay out every card in the scroll view again.
        .overlay(alignment: .leading) { content(.live) }
    }

    @ViewBuilder
    private func title(_ phase: Phase) -> some View {
        switch phase {
        case .resting: HomeTitle.rest
        case .refreshing: RefreshCount(count: model.refreshCountToday + 1)
        case .live: HomeTitle()
        }
    }

    @ViewBuilder
    private func status(_ phase: Phase) -> some View {
        switch phase {
        case .resting: statusText(longStatus)
        case .refreshing: statusText(String(localized: "上次 \(Format.ago(.now.addingTimeInterval(-50 * 60)))"))
        case .live:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                statusText(status(now: context.date)).accessibilityIdentifier("refreshStatus")
            }
        }
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Palette.ink2)
            .lineLimit(1)
    }

    @ViewBuilder
    private var demo: some View {
        if model.marksDemo {
            LeaveDemoButton()
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
        }
    }

    /// The longest the status gets, with the failed sources it names.
    private var longStatus: String {
        let base = String(localized: "\(Format.ago(.now.addingTimeInterval(-50 * 60))) · 第 \(88) 次")
        return model.sourceProblem.map { base + " · " + $0.summary } ?? base
    }

    /// Empty before the first refresh: the button says what to do. Names the sources that failed, which stays after
    /// their note is closed. During a refresh, when the one before it was, to the second.
    private func status(now: Date) -> String {
        if model.isRefreshing {
            return model.refreshBefore.map { String(localized: "上次 \(Format.ago($0, now: now, seconds: true))") } ?? ""
        }
        guard let last = model.lastRefresh else { return "" }
        let when = Format.ago(last, now: now)
        let count = model.refreshCountToday
        let base = count > 0 ? String(localized: "\(when) · 第 \(count) 次") : when
        return model.sourceProblem.map { base + " · " + $0.summary } ?? base
    }
}

/// 总览, which fades to this refresh's count while it runs and back when the refresh is done. Only the number rolls,
/// on from the one before; the swap itself is a plain fade so it never reads as a roll of its own.
private struct HomeTitle: View {
    @Environment(AppModel.self) private var model

    static var rest: some View {
        Text("总览")
            .font(Typeface.title(40))
            .foregroundStyle(Palette.ink)
            .fixedSize()
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if model.isRefreshing {
                // Read when the count comes in, before this refresh is counted.
                RisingCount(to: model.refreshCountToday + 1).transition(.opacity)
            } else {
                Self.rest.transition(.opacity)
            }
        }
    }
}

/// Comes in showing the count before this refresh, then rolls on to this one. Made anew for each refresh, so it
/// starts from the right number instead of whatever the last refresh left.
private struct RisingCount: View {
    @State private var shown: Int
    @State private var target: Int

    init(to target: Int) {
        _shown = State(initialValue: max(1, target - 1))
        _target = State(initialValue: target)
    }

    var body: some View {
        RefreshCount(count: shown).task {
            guard shown != target else { return }
            try? await Task.sleep(for: .milliseconds(450))
            shown = target
        }
    }
}

/// "第 12 次" in the title's type, the number on odometer columns like the cards' numbers.
private struct RefreshCount: View {
    var count: Int

    /// Marks where the number goes in the translated sentence; the number is drawn on its own.
    private static let slot = "\u{2063}"
    private static var gap: some View { Color.clear.frame(width: 10, height: 1) }

    var body: some View {
        let number = Format.number(count)
        let parts = String(localized: "第 \(Self.slot) 次", comment: "The home title while a refresh runs: which refresh of the day this is.")
            // Right-to-left languages get the number wrapped in direction isolates; the number has its own view.
            .filter { !"\u{2066}\u{2067}\u{2068}\u{2069}".contains($0) }
            .components(separatedBy: Self.slot)
        let before = parts[0]
        let after = parts.count > 1 ? parts[1] : ""
        // Spaces beside the number become fixed gaps: right-to-left text drops a space at its end.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: before.trimmingCharacters(in: .whitespaces))
            if before.last?.isWhitespace == true { Self.gap }
            Odometer(text: number, size: 46)
            if after.first?.isWhitespace == true { Self.gap }
            Text(verbatim: after.trimmingCharacters(in: .whitespaces))
        }
        .font(Typeface.title(40))
        .foregroundStyle(Palette.ink)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: parts.joined(separator: number)))
    }
}

/// "● 示例 退出": says the numbers are made up, and is the way back, where the eye already is.
private struct LeaveDemoButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent

    var body: some View {
        Button {
            model.update { $0.demoMode = false }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text("示例").foregroundStyle(Palette.ink2)
                Text("退出").fontWeight(.bold).foregroundStyle(Palette.ink)
                Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.ink)
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(model.workspace.projects.isEmpty ? "正在看示例数据，退出并连接真实项目" : "正在看示例数据，退出并回到我的项目")
        .accessibilityIdentifier("leaveDemo")
    }
}

private struct EmptyProjects: View {
    @State private var adding = false

    var body: some View {
        VStack(spacing: 12) {
            Text("还没有项目")
                .font(.system(size: 17, weight: .bold))
            Text("连上 PostHog 或商店后台，每次刷新都能看到新增用户、收入和评论。")
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.center)
            Button("添加第一个项目") {
                adding = true
                Analytics.addProjectOpened(.home)
            }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .sheet(isPresented: $adding) { AddProjectFlow() }
    }
}

/// 问问这个数 in a card's menu: each number on the card, ready to take to 问问 with ways into it. A view of its own, so
/// only the menu reads the last refresh.
private struct AskNumberMenu: View {
    var project: Project
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        let quotes = quotes
        if !quotes.isEmpty {
            Menu("问问这个数", systemImage: "bubble.left.and.text.bubble.right") {
                ForEach(quotes, id: \.label) { quote in
                    Button(quote.label) { ask.ask(about: quote) }
                }
            }
        }
    }

    private var quotes: [AskQuote] {
        guard !model.isLocked(project), let snapshot = model.snapshot(project.id) else { return [] }
        let metrics = project.card.visible(in: project).metrics
        // The card's own 「为什么？」: only against a comparable window, and not for a number whose source stopped.
        let read = metrics.filter { snapshot.staleNote(for: $0, in: project) == nil }
        let whys = AskSuggestions.why(among: read, in: snapshot) { $0.title(in: project) }
        let ways = [String(localized: "这个数怎么算的？"), String(localized: "按天看看走势"), String(localized: "拆开看看")]
        return metrics.compactMap { metric in
            guard let value = snapshot[metric] else { return nil }
            let why = whys.first { $0.metric == metric }.map { [$0.suggestion.text] } ?? []
            return AskQuote(label: "\(metric.title(in: project)) \(metric.text(value))", projectId: project.id, suggestions: why + ways)
        }
    }
}
