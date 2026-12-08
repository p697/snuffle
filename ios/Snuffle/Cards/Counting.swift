import SnuffleKit
import SwiftUI

/// The two numbers whose counting a project chooses: new users here (`NewUsersPage`), revenue on its own page
/// (`RevenueSourcePage`).
enum CountingKind: Hashable {
    case newUsers, revenue
}

/// "新增用户怎么算", pushed from the counting page (口径).
struct NewUsersPage: View {
    @Binding var project: Project

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                PageTitle(
                    title: String(localized: "新增用户怎么算"),
                    subtitle: String(localized: "这个项目里显示这个数的地方都按这里算。右边是按这种算法今天的数。")
                )
                NewUsersChoices(project: $project)
            }
            .padding(16)
        }
        .sheetPage()
    }
}

/// The ways to count new users, each with what it counts today, so the right one is the one that matches.
struct NewUsersChoices: View {
    @Binding var project: Project
    @Environment(AppModel.self) private var model
    @State private var values: [Option: Double] = [:]
    @State private var loading = false
    @State private var choosingEvent = false

    enum Option: Hashable {
        case signup, firstSeen, event(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardGroup {
                ForEach(Array(options.enumerated()), id: \.element) { index, option in
                    if index > 0 { RowDivider() }
                    optionRow(option)
                }
                if project.posthog != nil {
                    RowDivider()
                    Button { choosingEvent = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle").font(.rowIcon).foregroundStyle(Palette.ink2).frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("其他事件").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                                Text("从项目的事件里挑一个").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                        }
                        .frame(minHeight: 60)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("otherEvent")
                }
            }
            Text("注册事件和自定义事件按今天触发的人数算，不分来源；开始使用是今天第一次出现、之前 30 天没来过的人，按「算哪些人」里选的来源算。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
        .task(id: project.metrics) { await measure() }
        .sheet(isPresented: $choosingEvent) {
            NavigationStack {
                EventPicker(project: project, purpose: .newUsers) { metric in
                    if case .event(let name, _) = metric { project.metrics.newUsers = .event(name) }
                }
            }
        }
    }

    private var options: [Option] {
        guard project.posthog != nil else { return [] }
        var list: [Option] = [.signup, .firstSeen]
        if case .event(let name) = project.metrics.newUsers, name != MetricSettings.signupEvent { list.append(.event(name)) }
        return list
    }

    private var chosen: Option {
        switch project.metrics.newUsers {
        case .firstSeen: .firstSeen
        case .event(let name): name == MetricSettings.signupEvent ? .signup : .event(name)
        }
    }

    private func optionRow(_ option: Option) -> some View {
        let selected = option == chosen
        return Button { project.metrics.newUsers = newUsers(option) } label: {
            HStack(spacing: 12) {
                RadioMark(selected: selected)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(option)).font(.system(size: 16, weight: selected ? .bold : .semibold)).foregroundStyle(Palette.ink)
                    Text(verbatim: detail(option))
                        .font(option == .firstSeen ? .system(size: 12) : .system(size: 12).monospaced())
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if loading && values[option] == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Text(verbatim: Metric.newUsers.text(values[option], currency: "USD"))
                        .font(Typeface.number(26))
                        .foregroundStyle(selected ? Palette.ink : Palette.ink2)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func title(_ option: Option) -> LocalizedStringKey {
        switch option {
        case .signup: "注册事件"
        case .firstSeen: "开始使用"
        case .event: "自定义事件"
        }
    }

    private func detail(_ option: Option) -> String {
        switch option {
        case .signup: MetricSettings.signupEvent
        case .firstSeen: String(localized: "今天第一次出现、之前 30 天没来过的人")
        case .event(let name): name
        }
    }

    private func newUsers(_ option: Option) -> MetricSettings.NewUsers {
        switch option {
        case .signup: .event(MetricSettings.signupEvent)
        case .firstSeen: .firstSeen
        case .event(let name): .event(name)
        }
    }

    /// Counts today's new users every way at once.
    private func measure() async {
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        let provider = model.provider
        let candidates: [(Option, Project)] = options.map { option in
            var copy = project
            copy.metrics.newUsers = newUsers(option)
            return (option, copy)
        }
        loading = true
        defer { loading = false }
        let measured = await withTaskGroup(of: (Option, Double?).self) { group in
            for (option, copy) in candidates {
                group.addTask { (option, try? await provider.measure(copy, metrics: [.newUsers])[.newUsers]) }
            }
            var found: [Option: Double] = [:]
            for await (option, value) in group { found[option] = value }
            return found
        }
        guard !Task.isCancelled else { return }
        values = measured
    }
}

/// "挑一个事件": the events the project sent in the last 7 days, most people first, with a search.
struct EventPicker: View {
    enum Purpose { case newUsers, metric, activity }

    var project: Project
    var purpose: Purpose
    var pick: (Metric) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var events: [EventStat] = []
    @State private var eventsByTimes: [EventStat] = []
    @State private var loading = true
    @State private var error: String?
    @State private var search = ""
    @State private var byPeople = true

    var body: some View {
        let typed = search.trimmingCharacters(in: .whitespaces)
        let query = typed.lowercased()
        let ordered = byPeople ? events : eventsByTimes
        let filtered = query.isEmpty ? ordered : ordered.filter { $0.name.lowercased().contains(query) }
        let signupLike = purpose == .newUsers ? filtered.filter(\.looksLikeSignup) : []
        let matching = purpose == .newUsers ? filtered.filter { !$0.looksLikeSignup } : filtered
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BackButton()
                PageTitle(title: String(localized: "挑一个事件"), subtitle: subtitle)
                if purpose == .metric {
                    ChoiceBar(options: [(true, "数人数"), (false, "数次数")], selection: $byPeople)
                }
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.ink2)
                    TextField("搜索事件", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("eventSearch")
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                }
                ErrorText(text: error)
                if !typed.isEmpty, !events.contains(where: { $0.name == typed }) {
                    CardGroup { eventRow(name: typed, value: nil) }
                }
                if purpose == .newUsers, !signupLike.isEmpty {
                    section(String(localized: "像注册的"), signupLike)
                }
                if !matching.isEmpty {
                    section(byPeople ? String(localized: "最常发生 · 近 7 天人数") : String(localized: "最常发生 · 近 7 天次数"), matching)
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheetPage()
        .task { await load() }
    }

    private var subtitle: String {
        switch purpose {
        case .newUsers: String(localized: "新增用户按发过这个事件的人数算。右边是近 7 天的人数。")
        case .metric: String(localized: "右边是近 7 天的人数或次数。")
        case .activity: String(localized: "发过这个事件，才算用过一次。右边是近 7 天的人数。")
        }
    }

    private func section(_ title: String, _ list: [EventStat]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            CardGroup {
                ForEach(Array(list.prefix(60).enumerated()), id: \.element.id) { index, event in
                    if index > 0 { RowDivider() }
                    eventRow(name: event.name, value: byPeople ? event.people : event.times)
                }
            }
        }
    }

    private func eventRow(name: String, value: Int?) -> some View {
        Button {
            pick(.event(name, people: byPeople || purpose == .newUsers))
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Text(verbatim: value == nil ? String(localized: "用「\(name)」") : name)
                    .font(.system(size: 14, weight: .semibold).monospaced())
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(verbatim: Format.number(value)).font(Typeface.number(22)).foregroundStyle(Palette.ink)
                }
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            events = try await model.provider.events(for: project)
            if purpose == .metric { eventsByTimes = events.sorted { $0.times > $1.times } }
        } catch {
            self.error = describe(error)
        }
    }
}
