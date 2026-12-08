import SnuffleKit
import SwiftUI

/// "收入从哪来": each way revenue can be counted for one project with today's amount that way, the billing services
/// still to connect, and the other events that carry money. Opened from project settings (on its draft), the 口径
/// page and the 收入 tab (`RevenueSourceSheet`, saved as chosen).
struct RevenueSourcePage: View {
    @Binding var project: Project
    @Environment(AppModel.self) private var model
    @State private var events: [RevenueEvent]?
    @State private var values: [Option: Double] = [:]
    @State private var loading = false
    @State private var connecting: ConnectorID?
    @Environment(\.accent) private var accent

    enum Option: Hashable {
        case event, revenueCat, stripe, none
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                PageTitle(title: String(localized: "收入从哪来"), subtitle: project.name)
                CardGroup {
                    ForEach(Array(options.enumerated()), id: \.element) { index, option in
                        if index > 0 { RowDivider() }
                        row(option)
                    }
                }
                if !missing.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(String(localized: "接上后自动改用"))
                        CardGroup {
                            ForEach(Array(missing.enumerated()), id: \.element) { index, platform in
                                if index > 0 { RowDivider() }
                                connectRow(platform)
                            }
                        }
                    }
                }
                if project.posthog != nil, let events, events.count > (shownEvent == nil ? 0 : 1) {
                    NavigationLink {
                        RevenueEventPicker(project: $project, events: events)
                    } label: {
                        Text("换一个事件")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("otherRevenueEvent")
                }
            }
            .padding(16)
        }
        .sheetPage()
        .task(id: project.posthog?.projectId) { events = try? await model.revenueEvents(for: project) }
        .task(id: Measured(project: project, event: shownEvent?.revenue)) { await measure() }
        .sheet(item: $connecting, onDismiss: takeSources) { platform in
            AddProjectFlow(model: model, target: .project(project.id), locked: true, opening: .connect(platform))
        }
    }

    // MARK: Choices

    /// The event shown as the PostHog choice: the one counted, or the one that would be.
    private var shownEvent: RevenueEvent? {
        if case .posthogEvent(let event, let property) = project.metrics.revenue {
            return events?.first { $0.event == event } ?? RevenueEvent(event: event, property: property, hasCurrency: true, count: 0, sum: 0)
        }
        return events.flatMap(RevenueEvent.best)
    }

    private var options: [Option] {
        var list: [Option] = []
        if project.posthog != nil, shownEvent != nil { list.append(.event) }
        if project.revenueCat != nil { list.append(.revenueCat) }
        if project.stripe != nil { list.append(.stripe) }
        return list + [.none]
    }

    private var chosen: Option {
        switch project.metrics.revenue {
        case .posthogEvent: .event
        case .revenueCat: .revenueCat
        case .stripe: .stripe
        case .none: .none
        }
    }

    /// The billing services not connected yet; none in the demo, whose projects cannot change.
    private var missing: [ConnectorID] {
        guard !model.settings.demoMode else { return [] }
        return [ConnectorID.revenueCat, .stripe].filter { project.links($0).isEmpty }
    }

    private func revenue(_ option: Option) -> MetricSettings.Revenue {
        switch option {
        case .event: shownEvent?.revenue ?? .none
        case .revenueCat: .revenueCat
        case .stripe: .stripe
        case .none: .none
        }
    }

    private func row(_ option: Option) -> some View {
        let selected = option == chosen
        return Button { project.metrics.revenue = revenue(option) } label: {
            HStack(spacing: 12) {
                RadioMark(selected: selected)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title(option))
                        .font(.system(size: 16, weight: selected ? .bold : .semibold))
                        .foregroundStyle(Palette.ink)
                    if option == .event, let event = shownEvent {
                        HStack(spacing: 6) {
                            Text(verbatim: event.event)
                                .font(.system(size: 12).monospaced())
                                .foregroundStyle(Palette.ink2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let reach = project.partialReach(of: event) { ReachTag(surfaces: reach) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if option != .none {
                    if loading && values[option] == nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(verbatim: Metric.revenue.text(values[option], currency: currency(option)))
                            .font(Typeface.number(24))
                            .foregroundStyle(selected ? Palette.ink : Palette.ink2)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
            }
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("revenueSource-\(option)")
    }

    private func title(_ option: Option) -> String {
        switch option {
        case .event: String(localized: "PostHog 付费事件")
        case .revenueCat: "RevenueCat"
        case .stripe: "Stripe"
        case .none: String(localized: "不统计")
        }
    }

    private func currency(_ option: Option) -> String {
        var copy = project
        copy.metrics.revenue = revenue(option)
        return copy.revenueCurrency
    }

    private func connectRow(_ platform: ConnectorID) -> some View {
        HStack(spacing: 12) {
            PlatformLogo(platform: platform, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: platform.displayName).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                Text(platform == .revenueCat ? "App 内订阅" : "网页收款").font(.system(size: 12)).foregroundStyle(Palette.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("连接") {
                connecting = platform
                Analytics.addProjectOpened(.project)
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(accent, in: Capsule())
            .accessibilityIdentifier("connectRevenue-\(platform.rawValue)")
        }
        .frame(minHeight: 64)
    }

    /// A connection made from here is saved at once: the project takes it, and the revenue it brought.
    private func takeSources() {
        guard let saved = model.projects.first(where: { $0.id == project.id }) else { return }
        project.takeSources(from: saved)
    }

    // MARK: Today's amounts

    private struct Measured: Equatable {
        var project: Project
        var event: MetricSettings.Revenue?
    }

    /// Today's revenue every way at once.
    private func measure() async {
        let candidates: [(Option, Project)] = options.compactMap { option in
            guard option != .none, revenue(option) != .none else { return nil }
            var copy = project
            copy.metrics.revenue = revenue(option)
            return (option, copy)
        }
        let provider = model.provider
        loading = true
        defer { loading = false }
        let measured = await withTaskGroup(of: (Option, Double?).self) { group in
            for (option, copy) in candidates {
                group.addTask { (option, try? await provider.measure(copy, metrics: [.revenue])[.revenue]) }
            }
            var found: [Option: Double] = [:]
            for await (option, value) in group { found[option] = value }
            return found
        }
        guard !Task.isCancelled else { return }
        values = measured
    }
}

/// "换一个事件": the project's events that carried an amount in the last 7 days, money first.
struct RevenueEventPicker: View {
    @Binding var project: Project
    var events: [RevenueEvent]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let money = events.filter(\.isMoney)
        let other = events.filter { !$0.isMoney }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                HStack(alignment: .firstTextBaseline) {
                    PageTitle(title: String(localized: "换一个事件"))
                    Spacer(minLength: 8)
                    Text("近 7 天").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                }
                if !money.isEmpty { section(String(localized: "带币种"), money) }
                if !other.isEmpty { section(String(localized: "其他带数字的"), other) }
            }
            .padding(16)
        }
        .sheetPage()
    }

    private func section(_ title: String, _ list: [RevenueEvent]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            CardGroup {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, event in
                    if index > 0 { RowDivider() }
                    row(event)
                }
            }
        }
    }

    private func row(_ event: RevenueEvent) -> some View {
        let chosen = project.metrics.revenue == event.revenue
        return Button {
            project.metrics.revenue = event.revenue
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: event.event)
                        .font(.system(size: 14, weight: .semibold).monospaced())
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: meta(event)).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: event.isMoney ? Format.money(event.sum, currency: project.posthog?.baseCurrency ?? "USD") : Format.number(Int(event.sum.rounded())))
                    .font(Typeface.number(20))
                    .foregroundStyle(event.isMoney ? Palette.ink : Palette.ink2)
                    .environment(\.layoutDirection, .leftToRight)
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.ink)
                        .accessibilityLabel(Text("正在用"))
                }
            }
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// "209 次 · 网页": how often it was sent, and where from when that is only some of the project's surfaces.
    private func meta(_ event: RevenueEvent) -> String {
        let surfaces = project.partialReach(of: event)?.map(\.title) ?? []
        return ([String(localized: "\(event.count) 次")] + (surfaces.isEmpty ? [] : [ListFormatter.localizedString(byJoining: surfaces)])).joined(separator: " · ")
    }
}

/// "只含网页": the shown surfaces a revenue event reaches, when it misses some.
struct ReachTag: View {
    var surfaces: [ProjectSurface]

    var body: some View {
        Text("只含\(ListFormatter.localizedString(byJoining: surfaces.map(\.title)))")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Palette.warn)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.warnSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// The ring of a single choice, filled when picked.
struct RadioMark: View {
    var selected: Bool

    var body: some View {
        Circle()
            .strokeBorder(selected ? Palette.ink : Palette.faint, lineWidth: 2)
            .frame(width: 22, height: 22)
            .overlay { if selected { Circle().fill(Palette.ink).frame(width: 12, height: 12) } }
    }
}

// MARK: The 收入 tab

/// Opens 收入从哪来: for `project` when the 收入 tab shows one, else the list of projects that can count revenue.
struct RevenueSourceButton<Label: View>: View {
    var project: Project?
    @ViewBuilder var label: Label
    @State private var open = false

    var body: some View {
        Button { open = true } label: { label }
            .buttonStyle(.plain)
            .sheet(isPresented: $open) {
                NavigationStack {
                    if let project {
                        RevenueSourceSheet(project: project)
                    } else {
                        RevenueSourcesList()
                    }
                }
            }
    }
}

/// The 收入 tab's top-right pill: where the revenue shown comes from.
struct RevenueSourcePill: View {
    /// The project the tab shows alone; nil for every project.
    var project: Project?

    var body: some View {
        RevenueSourceButton(project: project) {
            HStack(spacing: 5) {
                if let project, let platform = project.revenuePlatform {
                    PlatformLogo(platform: platform, size: 16)
                } else {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 12, weight: .bold))
                }
                Text(verbatim: project?.revenueSourceName ?? String(localized: "收入来源")).lineLimit(1)
                Image(systemName: "chevron.down").font(.metaIcon)
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Palette.card, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel(Text("收入从哪来"))
        .accessibilityValue(Text(verbatim: project?.revenueSourceName ?? ""))
        .accessibilityIdentifier("revenueSourceButton")
    }
}

/// Every project that can count revenue, each with where its revenue comes from, opening its 收入从哪来.
struct RevenueSourcesList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                PageTitle(title: String(localized: "收入从哪来"))
                CardGroup {
                    ForEach(Array(model.revenueCapable.enumerated()), id: \.element.id) { index, project in
                        if index > 0 { RowDivider() }
                        NavigationLink {
                            RevenueSourceSheet(project: project)
                        } label: {
                            HStack(spacing: 12) {
                                ProjectBadge(project: project, size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: project.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                                    Text(verbatim: project.revenueSourceName).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                            }
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("revenueSourceProject-\(project.name)")
                    }
                }
            }
            .padding(16)
        }
        .sheetPage()
    }
}

/// One project's 收入从哪来, saved as soon as a choice is made, so the 收入 tab beneath shows the numbers that way.
struct RevenueSourceSheet: View {
    @Environment(AppModel.self) private var model
    @State private var draft: Project

    init(project: Project) { _draft = State(initialValue: project) }

    var body: some View {
        RevenueSourcePage(project: $draft)
            .onChange(of: draft.metrics.revenue) { _, revenue in
                guard let saved = model.projects.first(where: { $0.id == draft.id }), revenue != saved.metrics.revenue else { return }
                var edited = saved
                edited.metrics.revenue = revenue
                model.saveEdits(edited, from: saved, source: .manual)
            }
    }
}

extension AppModel {
    /// Projects whose revenue can be counted: those reading PostHog, RevenueCat or Stripe.
    var revenueCapable: [Project] { refreshable.filter { $0.posthog != nil || $0.revenueCat != nil || $0.stripe != nil } }
}

extension Project {
    /// Where revenue comes from, in a word or two.
    var revenueSourceName: String {
        switch metrics.revenue {
        case .posthogEvent: String(localized: "PostHog 付费事件")
        case .revenueCat: "RevenueCat"
        case .stripe: "Stripe"
        case .none: String(localized: "不统计")
        }
    }

    /// The service revenue is read from; nil when it is not counted.
    var revenuePlatform: ConnectorID? {
        switch metrics.revenue {
        case .posthogEvent: .posthog
        case .revenueCat: .revenueCat
        case .stripe: .stripe
        case .none: nil
        }
    }

    /// Takes the sources connected or let go on `saved` (the project as stored, changed by 添加) while keeping what
    /// was edited here: the counting stays unless PostHog itself changed, revenue unless a billing service did.
    mutating func takeSources(from saved: Project) {
        if saved.posthog != posthog { metrics = saved.metrics }
        if saved.stripe != stripe || saved.revenueCat != revenueCat { metrics.revenue = saved.metrics.revenue }
        links = saved.links
        card = saved.card
        cardCharts = saved.cardCharts
        boards = saved.boards
        dashboardChecked = saved.dashboardChecked
        revenueChecked = saved.revenueChecked
        storesLeftOut = saved.storesLeftOut
    }
}
