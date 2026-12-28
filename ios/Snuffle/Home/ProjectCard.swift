import SnuffleKit
import SwiftUI

/// One project on the home screen: a big number with what it is set against, an optional interactive UV / PV / New UV
/// curve across Today / 24h / 7d / 30d, a row per surface when two or more were used (the users' surfaces, then those
/// watched alone under "单独看"), and up to two rows of smaller numbers. Every row has a fixed height and every number
/// stays on screen while refreshing: a short stroke runs round the card's outline, then the digits that changed roll up
/// and the rise is marked. A number whose source did not answer stays where it was, greyed, with when it stopped under it.
struct ProjectCard: View {
    static let listKey = "overviewSurfaceList"
    @Environment(AppModel.self) private var model
    var project: Project
    /// Numbers for a project that is not saved yet (the connect flow's "连上了" page); nil on the home screen.
    var preview: ProjectSnapshot?
    var previewLoading = false
    /// Set by the card editor: every number and surface row becomes a button that opens its sheet, and a number can be
    /// dragged onto another.
    var editing: CardEditing?
    /// Highlighted as the active project in dual-pane Master-Detail on iPhone Duo inner landscape.
    var selected = false
    /// A long card's context preview must leave room for its menu.
    var menuPreview = false

    var body: some View {
        let isPreview = preview != nil || previewLoading || editing != nil
        let change = isPreview ? nil : model.overviewMarks[project.id]
        let fade = model.replayingOverview ? model.replayFade : model.markFade
        let collapsed = !isPreview && (menuPreview || model.isCollapsed(project.id))
        CardContent(
            project: project, editing: editing, isPreview: isPreview,
            selected: selected, collapsed: collapsed,
            snapshot: preview ?? model.snapshot(project.id),
            loading: previewLoading || (editing == nil && model.stage(project.id) == .loading),
            change: change,
            fading: fade.isFaded(.project(project.id)),
            unchanged: change == SnapshotChange.none,
            locked: !isPreview && model.isLocked(project),
            trafficMonth: isPreview ? nil : model.trafficMonths[project.id],
            trafficMonthLoading: !isPreview && model.trafficMonthLoading.contains(project.id),
            trafficMonthError: isPreview ? nil : model.trafficMonthErrors[project.id],
            canSeeMonth: model.pro.isPro || model.settings.demoMode,
            rolling: collapsed && project.card.trend && project.posthog != nil && !model.isLocked(project) && model.foldedRolling
        )
        .equatable()
        .marksSeen(.project(project.id), marked: change != nil, clock: fade)
    }
}

/// Observe shared dictionaries above this boundary. Only a change to this card's visible values should rebuild
/// its numbers, charts and suggestions. Waiting for a turn looks exactly like resting.
struct CardContent: View, Equatable {
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    /// Optional: the card also shows in sheets and previews that RootView does not present.
    @Environment(RootSheets.self) private var sheets: RootSheets?
    @Environment(AskStore.self) private var ask: AskStore?
    @Environment(AppModel.self) private var model: AppModel?
    let project: Project
    let editing: CardEditing?
    let isPreview: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive
    let selected: Bool
    let collapsed: Bool
    let snapshot: ProjectSnapshot?
    let loading: Bool
    let change: SnapshotChange?
    let fading: Bool
    let unchanged: Bool
    let locked: Bool
    let trafficMonth: TrafficMonth?
    let trafficMonthLoading: Bool
    let trafficMonthError: String?
    let canSeeMonth: Bool
    var rolling = false

    @State private var trafficMetric: TrafficMetric = .uv
    @State private var trafficRange: TrafficRange = .today
    @State private var selectedSurfaceId: String?
    @AppStorage(ProjectCard.listKey) private var listSurfaces = false

    static func == (lhs: CardContent, rhs: CardContent) -> Bool {
        // When editing is active, always let SwiftUI track mutations on the observable CardEditing object.
        if lhs.editing != nil || rhs.editing != nil { return false }
        return lhs.project == rhs.project
            && lhs.isPreview == rhs.isPreview
            && lhs.selected == rhs.selected
            && lhs.collapsed == rhs.collapsed
            && lhs.rolling == rhs.rolling
            && lhs.snapshot == rhs.snapshot
            && lhs.loading == rhs.loading
            && lhs.change == rhs.change
            && lhs.fading == rhs.fading
            && lhs.unchanged == rhs.unchanged
            && lhs.locked == rhs.locked
            && lhs.trafficMonth == rhs.trafficMonth
            && lhs.trafficMonthLoading == rhs.trafficMonthLoading
            && lhs.trafficMonthError == rhs.trafficMonthError
            && lhs.canSeeMonth == rhs.canSeeMonth
    }

    private var mark: SnapshotChange? { fading ? nil : change }

    /// The surfaces given a row each. The editor also shows the rows changed in it, before their numbers are read.
    private func surfaceRows(for layout: CardLayout) -> [ProjectSurface] {
        guard layout.split else { return [] }
        guard let editing, !editing.touched.isEmpty else { return project.surfaceRows(in: snapshot) }
        let used = Set(project.surfaceRows(in: snapshot).map(\.id))
        let rows = project.surfaceRows.filter { used.contains($0.id) || editing.touched.contains($0.id) }
        return rows.count >= 2 ? rows : []
    }

    private func computeWhys(for layout: CardLayout) -> [Metric: AskSuggestions.Suggestion] {
        guard !isPreview, ask != nil, !locked, !loading else { return [:] }
        let read = (collapsed ? project.foldedMetrics : layout.metrics).filter {
            !(rolling && ($0.usesRollingDay(in: project) || $0 == .totalUsers))
                && snapshot?.staleNote(for: $0, in: project) == nil
        }
        return Dictionary(
            AskSuggestions.why(among: read, in: snapshot) { $0.title(in: project) }.map { ($0.metric, $0.suggestion) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    var body: some View {
        let layout = editing?.shown ?? project.card.visible(in: project)
        let rows = surfaceRows(for: layout)
        let showsTraffic = layout.trend && project.posthog != nil
        let effectiveTraffic = snapshot?.fallbackTraffic
        let displayedRows = layout.displayRows(deduplicatingTraffic: showsTraffic && editing == nil)
        let selectedSurface = selectedSurfaceId.flatMap { id in rows.first { $0.id == id } }
        let whysByMetric = computeWhys(for: layout)
        let whySuggestions = (collapsed ? project.foldedMetrics : layout.metrics).compactMap { whysByMetric[$0] }
        let foldable = showsTraffic && !isPreview && !locked
        VStack(alignment: .leading, spacing: adaptive.isShortHeight && !isPreview ? 9 : 12) {
            header(foldable: foldable)
            if foldable && collapsed {
                let summary = project.foldedMetrics
                stats(rows: [summary], whys: whysByMetric)
            } else {
                heroRow(layout: layout, whys: whysByMetric, hasSurfaces: !rows.isEmpty)
                if showsTraffic {
                    TrafficCurveSection(
                        project: project,
                        traffic: effectiveTraffic,
                        month: trafficMonth,
                        monthLoading: trafficMonthLoading,
                        monthError: trafficMonthError,
                        selectedSurface: selectedSurface,
                        metric: $trafficMetric,
                        range: $trafficRange,
                        canSeeMonth: canSeeMonth,
                        compactHeight: !rows.isEmpty,
                        stale: staleMark(.activeToday, size: 11),
                        mark: mark,
                        fading: fading,
                        isEditing: editing != nil,
                        isPreview: isPreview,
                        onSelectRange: selectTrafficRange,
                        onClearSurface: { selectedSurfaceId = nil },
                        onRetryMonth: { model?.loadTrafficMonth(for: project, force: true) }
                    )
                }
                if !rows.isEmpty {
                    // The curve's axis already closes it off; a rule would only add a line.
                    if !showsTraffic { Rectangle().fill(Palette.line).frame(height: 1) }
                    surfaces(rows, layout: layout, showsTraffic: showsTraffic, traffic: effectiveTraffic)
                }
                if let editing, let hidden = hiddenLine {
                    Button { editing.counting = true } label: {
                        Text(verbatim: hidden)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hiddenSurfaces")
                }
                if !displayedRows.isEmpty || editing != nil {
                    Rectangle().fill(Palette.line).frame(height: 1)
                    stats(rows: displayedRows, whys: whysByMetric)
                }
            }
        }
        .allowsHitTesting(!locked)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .refreshLift(loading ? .loading : .rest, cornerRadius: 24)
        // Subtle elevation + hairline for the active Master-Detail card; hidden during refresh so `refreshLift` owns
        // the card perimeter alone with no double border.
        .overlay {
            if selected, !loading {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Palette.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: selected && !loading ? Palette.shadow.opacity(colorScheme == .dark ? 0.28 : 0.08) : .clear,
            radius: selected && !loading ? 14 : 0,
            y: selected && !loading ? 5 : 0
        )
        .overlay {
            if locked { LockedOverlay() }
        }
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .modifier(CardDropArea(editing: editing))
        .onChange(of: snapshot?.fetchedAt) { oldValue, newValue in
            // A refresh rereads the 60-day scan only once its hourly cache is stale: 30 days barely move within an hour.
            guard !isPreview, !collapsed, oldValue != newValue, trafficRange == .month, canSeeMonth else { return }
            model?.loadTrafficMonth(for: project)
        }
        .onChange(of: canSeeMonth) { _, allowed in
            if !allowed, trafficRange == .month { trafficRange = .today }
        }
        .accessibilityElement(children: editing == nil ? .combine : .contain)
        .accessibilityActivationPoint(editing == nil ? UnitPoint(x: 0.5, y: 0.14) : UnitPoint(x: 0.5, y: 0.5))
        .accessibilityIdentifier("card-\(project.name)")
        .accessibilityActions {
            if !isPreview, !locked, !(snapshot?.failures.isEmpty ?? true) {
                Button("看数据来源") { sheets?.openSources(project.id, opening: failedSource(of: nil)) }
            }
            if !isPreview, !locked, let ask {
                Button("问问") { ask.openHome(scope: project.id) }
            }
            if foldable {
                Button(collapsed ? String(localized: "展开") : String(localized: "收起"), action: toggleCard)
            }
            if foldable && !collapsed {
                ForEach(TrafficMetric.allCases) { item in
                    if item != trafficMetric {
                        Button(String(localized: "看 \(item.accessibilityName) 曲线")) { trafficMetric = item }
                    }
                }
                ForEach(TrafficRange.allCases) { item in
                    if item != trafficRange {
                        Button(String(localized: "切到 \(item.accessibilityTitle(locked: item.requiresPro && !canSeeMonth))")) { selectTrafficRange(item) }
                    }
                }
            }
            ForEach(whySuggestions) { suggestion in
                Button(suggestion.text) { askWhy(suggestion) }
            }
        }
    }

    private func selectTrafficRange(_ next: TrafficRange) {
        if next.requiresPro && !canSeeMonth {
            sheets?.openPaywall(.history)
            return
        }
        trafficRange = next
        if next == .month {
            model?.loadTrafficMonth(for: project)
        } else {
            model?.cancelTrafficMonth(for: project.id)
        }
        Analytics.overviewTrafficChanged(metric: trafficMetric, range: next, surfaceFiltered: selectedSurfaceId != nil)
    }

    // MARK: 为什么？

    private func askWhy(_ suggestion: AskSuggestions.Suggestion) {
        ask?.ask(suggestion.text, about: project.id, from: .why)
    }

    private func whyChip(_ metric: Metric, in whys: [Metric: AskSuggestions.Suggestion]) -> some View {
        whys[metric].map { suggestion in
            WhyChip { askWhy(suggestion) }
                .accessibilityIdentifier("why-\(metric.id)")
        }
    }

    /// "停在 10:42" under a number whose source failed, in the editor and previews too, but tappable only on 总览.
    private func staleMark(_ metric: Metric, size: CGFloat = 12) -> StaleMark? {
        guard let note = snapshot?.staleNote(for: metric, in: project) else { return nil }
        return StaleMark(text: note, size: size, action: isPreview ? nil : { sheets?.openSources(project.id, opening: failedSource(of: metric)) })
    }

    /// The page of the one source that failed for `metric` (for the card when nil); nil when it was several.
    private func failedSource(of metric: Metric?) -> ConnectRoute? {
        let failed = Set((snapshot?.failures ?? []).map(\.connector).filter { metric?.connectors(in: project).contains($0) ?? true })
        return failed.count == 1 ? failed.first.map(ConnectRoute.source) : nil
    }

    // MARK: Header

    private func toggleCard() {
        model?.feedback.select()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
            model?.toggleCard(project.id)
        }
        if collapsed && trafficRange == .month && canSeeMonth {
            model?.loadTrafficMonth(for: project)
        }
    }

    private func header(foldable: Bool) -> some View {
        HStack(spacing: 8) {
            ProjectBadge(project: project, size: 28)
            Text(project.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            if let zone = rolling ? String(localized: "24h") : project.dayZoneLabel {
                Text(zone)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                    .accessibilityLabel(rolling ? Text("近 24 小时") : Text("按 \(zone) 计日"))
            }
            Spacer(minLength: 8)
            stateLabel
            if foldable {
                Button(action: toggleCard) {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(selected ? Palette.onAccent : Palette.ink2)
                        .frame(width: 28, height: 28)
                        .background(selected ? accent : Palette.track, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, -8)
                .accessibilityLabel(collapsed ? String(localized: "展开") : String(localized: "收起"))
                .accessibilityIdentifier("toggleTraffic-\(project.name)")
            } else if !isPreview {
                if selected {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                        .frame(width: 24, height: 24)
                        .background(accent, in: Circle())
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: 28)
    }

    @ViewBuilder
    private var stateLabel: some View {
        if loading {
            Text("正在刷新…")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.ink)
        } else if let online = snapshot?.online {
            HStack(spacing: 6) {
                Circle().fill(online > 0 ? Palette.up : Palette.faint).frame(width: 7, height: 7)
                Text("\(Format.number(online)) 人在线")
            }
            .font(.system(size: 13))
            .foregroundStyle(Palette.ink2)
        }
    }

    // MARK: Big numbers

    @ViewBuilder
    private func heroRow(layout: CardLayout, whys: [Metric: AskSuggestions.Suggestion], hasSurfaces: Bool) -> some View {
        if layout.big.count > 1 {
            HStack(alignment: .bottom, spacing: editing == nil ? 12 : 8) {
                ForEach(Array(layout.big.enumerated()), id: \.offset) { index, metric in
                    slot(.big(index), metric: metric) { hero(metric, base: 44, paired: true, whys: whys) }
                }
            }
        } else if let metric = layout.big.first {
            slot(.big(0), metric: metric) { hero(metric, base: hasSurfaces && layout.trend ? 46 : 52, paired: false, whys: whys) }
        }
    }

    /// The big number's "+48", or "+0" when the refresh read nothing new on the card.
    private func heroRise(_ metric: Metric) -> String? {
        if let rise = mark?[metric] { return metric.delta(rise, currency: project.revenueCurrency) }
        return unchanged && !fading ? metric.delta(0, currency: project.revenueCurrency) : nil
    }

    /// One big number. Beside the 14 days its rise follows it; two side by side have no room for that, so each rise
    /// sits after its name, as on the small numbers.
    @ViewBuilder
    private func hero(_ metric: Metric, base: CGFloat, paired: Bool, whys: [Metric: AskSuggestions.Suggestion]) -> some View {
        let text = metric.text(snapshot?[metric], currency: project.revenueCurrency)
        let rise = mark?[metric]
        // Nothing new on the card: the same marks as a rise where the eye already is, in grey and ink, "+0".
        let zero = unchanged && !fading
        let stale = staleMark(metric)
        let chip = DeltaChip(text: heroRise(metric), visible: rise != nil || zero, size: paired ? 11 : 14, flat: unchanged, collapses: true)
        let digits = HStack(spacing: 8) {
            Odometer(text: text, size: NumberSize.fit(text, base: base), color: numberColor(rise: rise != nil, stale: stale != nil), nudge: zero)
                .padding(.horizontal, 2)
                .background(alignment: .bottomLeading) {
                    Highlighter(on: rise != nil || zero, fading: fading, height: base * 0.36, flat: unchanged)
                }
            if !paired { chip }
        }
        .frame(height: base, alignment: .leading)
        if !paired, metric == .totalUsers {
            TotalUsersHeroLayout {
                digits
                Text(verbatim: metric.title(in: project))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                if let stale {
                    stale
                } else if let reference = referenceText(metric) {
                    Text(reference.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(reference.tone.color)
                        .lineLimit(1)
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
                if let why = whys[metric] {
                    WhyChip { askWhy(why) }
                        .accessibilityIdentifier("why-\(metric.id)")
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    caption(metric, whys: whys)
                    if paired { chip }
                }
                .font(.system(size: 12))
                .frame(height: 16, alignment: .leading)
                digits
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "累计用户 · 今天 +6": the name, then what the number is set against, or when it stopped. Long languages drop
    /// the reference before cutting the name.
    private func caption(_ metric: Metric, whys: [Metric: AskSuggestions.Suggestion]) -> some View {
        let reference = referenceText(metric)
        let stale = staleMark(metric)
        let title = metric.title(in: project)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                Text(verbatim: title).foregroundStyle(Palette.ink2)
                if let stale {
                    Text(verbatim: " · ").foregroundStyle(Palette.ink2)
                    stale
                } else if let reference {
                    Text(verbatim: " · ").foregroundStyle(Palette.ink2)
                    Text(reference.text).fontWeight(.semibold).foregroundStyle(reference.tone.color)
                }
                whyChip(metric, in: whys).padding(.leading, 6)
            }
            .fixedSize()
            HStack(spacing: 0) {
                Text(verbatim: title).foregroundStyle(Palette.ink2).lineLimit(1)
                if stale == nil { whyChip(metric, in: whys).padding(.leading, 6) }
            }
            HStack(spacing: 0) {
                Text(verbatim: title).foregroundStyle(Palette.ink2).lineLimit(1)
                if let stale {
                    Text(verbatim: " · ").foregroundStyle(Palette.ink2)
                    stale.fixedSize()
                }
            }
        }
    }

    /// Ink, the accent for a rise in dark mode, grey while its source fails.
    private func numberColor(rise: Bool, stale: Bool) -> Color {
        stale ? Palette.ink2 : rise && colorScheme == .dark ? accent : Palette.ink
    }

    /// The reference, or for numbers without one the detail that makes them readable.
    private func referenceText(_ metric: Metric, compact: Bool = false) -> Metric.ReferenceText? {
        if let reference = metric.reference(in: snapshot, compact: compact) { return reference }
        // Revenue without a change to show: how many sales made it, or where it is counted.
        if Metric.history.contains(metric), let source = project.revenueConnector {
            return .init(text: source.displayName, tone: .muted)
        }
        guard let window = Metric.revenues.firstIndex(of: metric) else { return nil }
        if let orders = snapshot?[Metric.ordersByWindow[window]] {
            return .init(text: String(localized: "\(Int(orders)) 笔", comment: "Number of sales, after the revenue amount."), tone: .muted)
        }
        guard let source = project.revenueConnector, source != .posthog else { return nil }
        return .init(text: source.displayName, tone: .muted)
    }

    // MARK: Surfaces

    /// The users' surfaces, then those watched alone under their label.
    private func surfaces(_ rows: [ProjectSurface], layout: CardLayout, showsTraffic: Bool, traffic: TrafficSnapshot?) -> some View {
        let canTile = showsTraffic && rows.count >= 2
        let alone = rows.filter { !$0.counted }
        return VStack(spacing: 0) {
            if canTile && !isPreview {
                HStack {
                    Text("按平台拆开看")
                    Text(verbatim: "· " + trafficMetric.shortTitle)
                    Spacer()
                    Button {
                        model?.feedback.select()
                        listSurfaces.toggle()
                        Analytics.overviewSurfaceLayout(list: listSurfaces)
                    } label: {
                        Label(listSurfaces ? "卡片" : "列表", systemImage: listSurfaces ? "square.grid.2x2" : "list.bullet")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Palette.track, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("surfaceLayout")
                    .accessibilityValue(listSurfaces ? Text("列表") : Text("卡片"))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
            }
            if canTile && !listSurfaces && editing == nil {
                let maxColumns = adaptive.usesWideSingleColumn ? 4 : 3
                let columns = rows.count == 4 && maxColumns == 3 ? 2 : min(rows.count, maxColumns)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                    ForEach(rows) { surface in
                        surfaceRow(surface, layout: layout, showsTraffic: true, traffic: traffic, tile: true)
                            .overlay {
                                if !surface.counted {
                                    RoundedRectangle(cornerRadius: 10).stroke(Palette.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                }
                .padding(.vertical, 3)
                if !alone.isEmpty {
                    HStack(spacing: 4) {
                        Text("单独看")
                        Text(verbatim: "· " + alone.map(\.title).formatted(.list(type: .and)))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
                }
            } else {
                ForEach(rows.filter(\.counted)) { surfaceRow($0, layout: layout, showsTraffic: showsTraffic, traffic: traffic) }
                if !alone.isEmpty {
                    HStack(spacing: 8) {
                        Text("单独看")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                        Line().stroke(Palette.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
                    }
                    .frame(height: 22)
                    .accessibilityHidden(true)
                    ForEach(alone) { surfaceRow($0, layout: layout, showsTraffic: showsTraffic, traffic: traffic) }
                }
            }
        }
    }

    @ViewBuilder
    private func surfaceRow(_ surface: ProjectSurface, layout: CardLayout, showsTraffic: Bool, traffic: TrafficSnapshot?, tile: Bool = false) -> some View {
        let own = (snapshot?.surfaces ?? []).filter { $0.id == surface.id }
        let numbers = own.first { $0.system.isEmpty }
        // New users are the users' own: a surface watched alone has none, nor does any surface when sign-ups come from a
        // server. Those show "–" rather than a 0 that reads as nobody.
        let knowsNewUsers = surface.counted && (traffic?.showsSurfaceNewUsers ?? true)
        // So is PV on a surface that sends no `$pageview` or `$screen`.
        let knowsPageviews = traffic?.tracksPageviews(surfaceId: surface.id) ?? true
        let trafficSeries: TrafficSeries? = {
            guard showsTraffic, trafficMetric != .newUsers || knowsNewUsers, trafficMetric != .pv || knowsPageviews else { return nil }
            if trafficRange == .month { return trafficMonth?.bundle(surfaceId: surface.id)[trafficMetric] }
            return traffic?.bundle(for: trafficRange, surfaceId: surface.id)[trafficMetric]
        }()
        // A refresh's rise is today's: it is marked on 今日 only, where the number it adds to is shown.
        let trafficRise: Double? = {
            guard showsTraffic, trafficRange == .today, !fading, trafficSeries != nil else { return nil }
            let raw = mark?.trafficSurfaces[surface.id]?[trafficMetric] ?? 0
            return raw > 0 ? Double(raw) : nil
        }()
        let barSlots = showsTraffic ? trafficRange.surfaceBarSlots : PostHogQueries.recentDays
        let barValues: [Int] = tile ? [] : showsTraffic ? (trafficSeries?.barBuckets(count: barSlots) ?? []) : (numbers?.days ?? [])
        // Each system's people are today's active people: shown beside the name only while the row shows those too.
        let showsSystems = surface.splitBySystem && (!showsTraffic || (trafficRange == .today && trafficMetric == .uv))
        let isFocused = showsTraffic && editing == nil && selectedSurfaceId == surface.id
        let isDimmed = showsTraffic && trafficRange == .month && trafficMonthLoading
        let change = tile ? nil : trafficSeries.flatMap { series in
            series.previousTotal.flatMap { Metric.change(Double(series.total), from: Double($0)) }
        }
        let row = SurfaceRow(
            change: change,
            surface: surface,
            value: showsTraffic ? trafficSeries?.total : numbers?.value(layout.perSurface),
            systems: showsSystems ? own.filter { !$0.system.isEmpty } : [],
            metric: showsTraffic ? .activeToday : layout.perSurface,
            metricTitleOverride: showsTraffic ? "\(trafficRange.accessibilityTitle(locked: false)) \(trafficMetric.accessibilityName)" : nil,
            barValues: barValues,
            barSlots: barSlots,
            barSpacing: showsTraffic && trafficRange == .week ? 2 : 1,
            rise: showsTraffic ? trafficRise : mark?.surfaces[surface.id],
            fading: fading,
            selected: isFocused,
            dimmed: isDimmed,
            compact: showsTraffic, tile: tile
        )
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if let editing {
            Button { editing.surface = surface.id } label: {
                row.padding(.horizontal, tile ? 0 : 6).contentShape(shape)
            }
            .buttonStyle(.plain)
            .background(editing.surface == surface.id ? accent.opacity(0.3) : .clear, in: shape)
            .padding(.horizontal, tile ? 0 : -6)
            .accessibilityIdentifier("row-\(surface.id)")
        } else if showsTraffic && !isPreview {
            Button {
                model?.feedback.select()
                let next = selectedSurfaceId == surface.id ? nil : surface.id
                withAnimation(.snappy(duration: 0.24)) { selectedSurfaceId = next }
                Analytics.overviewTrafficChanged(metric: trafficMetric, range: trafficRange, surfaceFiltered: next != nil)
            } label: {
                row.padding(.horizontal, tile ? 0 : 6).contentShape(shape)
            }
            .buttonStyle(.plain)
            .background(isFocused ? accent.opacity(0.35) : (tile ? Palette.track.opacity(0.52) : .clear), in: shape)
            .padding(.horizontal, tile ? 0 : -6)
            .accessibilityAddTraits(isFocused ? .isSelected : [])
            .accessibilityIdentifier("trafficSurface-\(surface.id)")
        } else {
            row
        }
    }

    /// "不看：其他 App、其他来源", in the editor: the surfaces left off the card, a tap from the counting page.
    private var hiddenLine: String? {
        guard project.posthog != nil, let hidden = project.metrics.surfaces?.filter({ !$0.shown }), !hidden.isEmpty else { return nil }
        return String(localized: "不看：\(hidden.map(\.title).formatted(.list(type: .and)))")
    }

    // MARK: Small numbers

    @ViewBuilder
    private func stats(rows: [[Metric]], whys: [Metric: AskSuggestions.Suggestion]) -> some View {
        if let editing {
            VStack(spacing: 10) {
                Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 10) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { row, metrics in
                        GridRow {
                            statSlots(row, metrics: metrics, whys: whys)
                            if metrics.count < CardLayout.perRow {
                                Opening(slot: .add(row: row), editing: editing, wide: false)
                            }
                            ForEach(0..<max(0, CardLayout.perRow - metrics.count - 1), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity).gridCellUnsizedAxes(.vertical)
                            }
                        }
                    }
                }
                if rows.count < CardLayout.maxRows {
                    Opening(slot: .add(row: rows.count), editing: editing, wide: true)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(rows.enumerated()), id: \.offset) { row, metrics in
                    HStack(alignment: .top, spacing: 8) {
                        statSlots(row, metrics: metrics, whys: whys)
                        // Keep three equal columns even when a row is only partly filled.
                        ForEach(0..<(CardLayout.perRow - metrics.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
        }
    }

    private func statSlots(_ row: Int, metrics: [Metric], whys: [Metric: AskSuggestions.Suggestion]) -> some View {
        ForEach(Array(metrics.enumerated()), id: \.offset) { index, metric in
            slot(.small(row: row, index: index), metric: metric) { stat(metric, whys: whys) }
        }
    }

    private func stat(_ metric: Metric, whys: [Metric: AskSuggestions.Suggestion]) -> some View {
        let reading = rolling ? RollingReading(metric, project: project, snapshot: snapshot) : nil
        let text = reading?.text ?? metric.text(snapshot?[metric], currency: project.revenueCurrency)
        let rise = reading == nil ? mark?[metric] : nil
        let reference = reading == nil ? referenceText(metric, compact: true) : reading?.reference
        let stale = staleMark(metric)
        return VStack(alignment: .leading, spacing: 3) {
            // The rise sits beside the name: the number takes the column's whole width.
            HStack(spacing: 4) {
                Text(reading?.title ?? metric.title(in: project))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                DeltaChip(text: rise.map { metric.delta($0, currency: project.revenueCurrency) }, visible: rise != nil, size: 10)
                    .layoutPriority(1)
            }
            .frame(height: 16, alignment: .leading)
            Odometer(text: text, size: NumberSize.fit(text, base: 28), color: numberColor(rise: rise != nil, stale: stale != nil))
                .padding(.horizontal, 1)
                .background(alignment: .bottomLeading) { Highlighter(on: rise != nil, fading: fading, height: 10) }
                .frame(height: 30, alignment: .leading)
            if let stale {
                stale.frame(height: 16, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    Text(reference?.text ?? " ")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(reference?.tone.color ?? Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    whyChip(metric, in: whys)
                }
                .frame(height: 16, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// In the editor a number is a button with a dashed outline: tap it for the library, or hold and drag it onto
    /// another number or an empty place. The number under a dragged one already shows them traded.
    @ViewBuilder
    private func slot(_ slot: CardSlot, metric: Metric, @ViewBuilder content: () -> some View) -> some View {
        if let editing {
            let look = editing.look(slot)
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack(alignment: .topTrailing) {
                // A tap rather than a Button: a Button's press keeps the hold from lifting the number into a drag.
                content()
                    .id(metric)
                    .transition(.asymmetric(insertion: .scale(scale: 0.88).combined(with: .opacity), removal: .opacity))
                    .padding(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                    .frame(maxHeight: slot.isBig ? nil : .infinity, alignment: .topLeading)
                    .contentShape(shape)
                    .onTapGesture { editing.open(slot) }
                    .background(look.fill(accent), in: shape)
                    .overlay { shape.strokeBorder(look.stroke, style: look.strokeStyle) }
                    .opacity(look == .lifted ? 0.4 : 1)
                    .scaleEffect(look == .landing ? 1.03 : 1)
                    .contentShape(.dragPreview, shape)
                    .onDrag {
                        editing.lift(slot)
                        return NSItemProvider(object: metric.id as NSString)
                    } preview: {
                        DragTile(title: metric.title(in: project), value: metric.text(snapshot?[metric], currency: project.revenueCurrency), big: slot.isBig)
                    }
                    .onDrop(of: cardDragTypes, delegate: SlotDrop(slot: slot, editing: editing))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { editing.open(slot) }
                    .accessibilityIdentifier(slot.identifier)
                    .accessibilityHint("改名、换成别的数；按住拖到别的数上，两个数换位置")
                    .accessibilityAction(named: "和前一个数换位置") { editing.shift(slot, by: -1) }
                    .accessibilityAction(named: "和后一个数换位置") { editing.shift(slot, by: 1) }
                if !slot.isBig {
                    Button { editing.remove(slot) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Palette.paper)
                            .frame(width: 22, height: 22)
                            .background(Palette.ink2, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除")
                    .offset(x: 16, y: -16)
                    // Faded rather than removed while dragging, so the slots under the finger stay as they are.
                    .opacity(editing.dragging ? 0 : 1)
                    .allowsHitTesting(!editing.dragging)
                }
            }
        } else {
            content()
        }
    }
}

extension CardSlot {
    fileprivate var isBig: Bool {
        if case .big = self { true } else { false }
    }

    /// For UI tests: "slot-big-0", "slot-1-2".
    fileprivate var identifier: String {
        switch self {
        case .big(let index): "slot-big-\(index)"
        case .small(let row, let index): "slot-\(row)-\(index)"
        case .add(let row): "slot-add-\(row)"
        }
    }
}

extension CardEditing.Look {
    fileprivate func fill(_ accent: Color) -> Color {
        switch self {
        case .plain, .lifted: .clear
        case .selected: accent.opacity(0.3)
        case .trading: accent.opacity(0.15)
        case .landing: accent.opacity(0.4)
        }
    }

    fileprivate var stroke: Color {
        self == .plain ? Palette.faint : Palette.ink
    }

    fileprivate var strokeStyle: StrokeStyle {
        let solid = self == .selected || self == .landing
        return StrokeStyle(lineWidth: solid ? 2 : 1.5, dash: solid ? [] : [5, 4])
    }
}

/// The card being edited takes a drag anywhere between its numbers, so the drag stays on the card; letting go
/// there changes nothing.
private struct CardDropArea: ViewModifier {
    var editing: CardEditing?

    func body(content: Content) -> some View {
        if let editing {
            content.onDrop(of: cardDragTypes, delegate: CardDrop(editing: editing))
        } else {
            content
        }
    }
}

/// An empty place on the card being edited: the end of a row with room, or a new row. Tap it to add a number from
/// the library, or drop a dragged number there.
private struct Opening: View {
    var slot: CardSlot
    var editing: CardEditing
    /// A whole row: the next one, or the first when there is none.
    var wide: Bool
    @Environment(\.accent) private var accent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let look = editing.look(slot)
        let hot = look == .landing || look == .selected
        let takes = editing.dragging && editing.accepts(slot)
        Button { editing.pick(slot) } label: {
            Label(title(takes: takes), systemImage: takes ? "arrow.down.to.line" : "plus")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: wide ? nil : .infinity)
                .background(hot ? accent.opacity(0.4) : .clear, in: shape)
                .overlay {
                    shape.strokeBorder(Palette.ink.opacity(editing.dragging && !takes ? 0.25 : 1), style: StrokeStyle(lineWidth: hot ? 2 : 1.5, dash: hot ? [] : [5, 4]))
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .scaleEffect(look == .landing ? 1.03 : 1)
        .onDrop(of: cardDragTypes, delegate: SlotDrop(slot: slot, editing: editing))
        .accessibilityLabel(Text(title(takes: takes)))
        .accessibilityIdentifier(wide ? "addRow" : "addNumber")
    }

    private func title(takes: Bool) -> LocalizedStringKey {
        if takes { return "放到这里" }
        return wide && slot != .add(row: 0) ? "再加一行数" : "加一个数"
    }
}

/// What follows the finger while a number is dragged.
private struct DragTile: View {
    var title: String
    var value: String
    var big: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .lineLimit(1)
            Text(verbatim: value)
                .font(Typeface.number(big ? 40 : 28))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 96, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2))
    }
}

/// People active on each of the last 14 days; today, the last, in ink, or in the accent when it just went up.
/// Drawn in a single `Canvas` to avoid 14 rounded-rect views + a GeometryReader per sparkline on Home.
struct DayBars: View {
    var values: [Int]
    var slots: Int = PostHogQueries.recentDays
    var hot = false
    var spacing: CGFloat = 2
    @Environment(\.accent) private var accent

    var body: some View {
        let count = max(1, slots)
        let shown = Array(values.suffix(count))
        let peak = CGFloat(max(1, shown.max() ?? 1))
        var ratios = Array(repeating: CGFloat(0), count: count)
        let pad = count - shown.count
        for index in shown.indices {
            ratios[pad + index] = CGFloat(shown[index]) / peak
        }
        return DayBarsCanvas(ratios: ratios, spacing: spacing, todayColor: hot ? accent : Palette.ink)
            .animation(.timingCurve(0.2, 0.9, 0.25, 1, duration: 0.7), value: ratios)
    }
}

private struct DayBarsCanvas: View, Animatable {
    var ratios: [CGFloat]
    var spacing: CGFloat
    var todayColor: Color

    var animatableData: AnimatableRatios {
        get { AnimatableRatios(ratios) }
        set { ratios = newValue.values }
    }

    var body: some View {
        Canvas { context, size in
            let count = ratios.count
            guard count > 0, size.width > 0, size.height > 0 else { return }
            let barWidth = max(1, (size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            let muted = GraphicsContext.Shading.color(Palette.faint)
            let last = GraphicsContext.Shading.color(todayColor)
            for index in 0..<count {
                let height = max(2, size.height * max(0, min(1, ratios[index])))
                let rect = CGRect(
                    x: CGFloat(index) * (barWidth + spacing),
                    y: size.height - height,
                    width: barWidth,
                    height: height
                )
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: index == count - 1 ? last : muted)
            }
        }
    }
}

private struct AnimatableRatios: VectorArithmetic {
    var values: [CGFloat]

    init(_ values: [CGFloat]) { self.values = values }

    static var zero: Self { Self([]) }

    var magnitudeSquared: Double {
        values.reduce(0) { $0 + Double($1 * $1) }
    }

    mutating func scale(by rhs: Double) {
        let factor = CGFloat(rhs)
        for index in values.indices { values[index] *= factor }
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        let count = max(lhs.values.count, rhs.values.count)
        return Self((0..<count).map { (i: Int) in
            (i < lhs.values.count ? lhs.values[i] : 0) + (i < rhs.values.count ? rhs.values[i] : 0)
        })
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        let count = max(lhs.values.count, rhs.values.count)
        return Self((0..<count).map { (i: Int) in
            (i < lhs.values.count ? lhs.values[i] : 0) - (i < rhs.values.count ? rhs.values[i] : 0)
        })
    }
}

/// A horizontal line through the middle of its frame.
nonisolated private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// One surface on a card: its picture and name, its systems' people when it is split by system, its vertical bar
/// chart (following the card's traffic window when the traffic curve is shown, else the last 14 days), and its number.
private struct SurfaceRow: View {
    var change: Metric.ReferenceText?
    var surface: ProjectSurface
    /// The row's number; nil shows "–".
    var value: Int?
    var systems: [SurfaceNumbers]
    var metric: Metric
    var metricTitleOverride: String?
    var barValues: [Int]
    var barSlots: Int
    var barSpacing: CGFloat
    var rise: Double?
    var fading: Bool
    var selected: Bool
    var dimmed: Bool
    var compact: Bool
    var tile: Bool

    var body: some View {
        let text = metric.text(value.map(Double.init))
        let detail = systems.compactMap { row in row.value(metric).map { "\(PlatformStyle.name(row.system)) \(Format.number($0))" } }.joined(separator: " · ")
        Group {
            if tile {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: surface.shownIcon.symbol)
                        Text(verbatim: surface.title).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    HStack(spacing: 3) {
                        tileValue(text)
                        ViewThatFits(in: .horizontal) {
                            DeltaChip(text: rise.map(metric.delta), visible: rise != nil && !fading, size: 10, collapses: true)
                            Color.clear.frame(width: 0, height: 1)
                        }
                    }
                    .opacity(dimmed ? 0.42 : 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: surface.shownIcon.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(selected ? Palette.ink : Palette.ink2)
                        .frame(width: 22, height: 22)
                    // The rise follows the name, as on the small numbers, so the numbers keep one right edge. Short of room the
                    // systems' counts go first, then the name's end; the rise and the number keep their size.
                    HStack(spacing: 6) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                name
                                if !detail.isEmpty { Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(Palette.ink2).lineLimit(1) }
                            }
                            .fixedSize()
                            name.lineLimit(1)
                        }
                        DeltaChip(text: rise.map(metric.delta), visible: rise != nil, size: 10.5, collapses: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    DayBars(values: barValues, slots: barSlots, hot: rise != nil && !fading, spacing: barSpacing)
                        .frame(width: 52, height: 18)
                        .opacity(dimmed ? 0.42 : 1)
                    if let change, !dimmed {
                        Text(verbatim: change.text)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(change.tone.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Odometer(text: text, size: NumberSize.fit(text, base: compact ? 22 : 24), color: Palette.ink)
                        .padding(.horizontal, 1)
                        .background(alignment: .bottomLeading) { Highlighter(on: rise != nil, fading: fading, height: 8) }
                        .frame(minWidth: 58, alignment: .trailing)
                        .fixedSize()
                        .opacity(dimmed ? 0.42 : 1)
                }
                .frame(height: compact ? 44 : 38)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [surface.title, surface.counted ? "" : String(localized: "单独看"), detail, "\(metricTitleOverride ?? metric.title) \(text)"].filter { !$0.isEmpty }.joined(separator: ", ")))
    }

    private func tileValue(_ text: String) -> some View {
        Odometer(text: text, size: NumberSize.fit(text, base: 22), color: Palette.ink)
            .background(alignment: .bottomLeading) { Highlighter(on: rise != nil, fading: fading, height: 8) }
    }

    private var name: some View {
        Text(verbatim: surface.title)
            .font(.system(size: 14, weight: selected ? .bold : .semibold))
            .foregroundStyle(Palette.ink)
    }
}

extension SurfaceIcon {
    var symbol: String {
        switch self {
        case .web: "globe"
        case .browserExtension: "puzzlepiece.extension"
        case .phone: "iphone"
        case .tablet: "ipad"
        case .desktop: "desktopcomputer"
        case .server: "server.rack"
        case .test: "hammer"
        case .other: "square.dashed"
        }
    }
}

/// Everyone counted, by platform: a bar of shares and, beneath, each platform's count and share.
struct SplitBar: View {
    var platforms: [PlatformCount]
    var style: PlatformStyle
    var height: CGFloat = 8
    var labels = true

    /// Up to four, the rest folded into one.
    private var parts: [PlatformCount] {
        guard platforms.count > 4 else { return platforms }
        let rest = platforms.dropFirst(3).map(\.count).reduce(0, +)
        return Array(platforms.prefix(3)) + [PlatformCount(name: PlatformStyle.rest, count: rest)]
    }

    var body: some View {
        let total = max(1, parts.map(\.count).reduce(0, +))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let gaps = CGFloat(max(0, parts.count - 1)) * 2
                HStack(spacing: 2) {
                    if parts.isEmpty {
                        Capsule().fill(Palette.line)
                    }
                    ForEach(parts, id: \.name) { part in
                        Capsule()
                            .fill(style.color(part.name))
                            .frame(width: max(3, (geometry.size.width - gaps) * CGFloat(part.count) / CGFloat(total)))
                    }
                }
            }
            .frame(height: height)
            .animation(.easeInOut(duration: 0.6), value: parts)
            if labels {
                ViewThatFits(in: .horizontal) {
                    labelRow(total: total, counts: true)
                    labelRow(total: total, counts: false)
                }
                .frame(height: 16)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.map { "\(style.name($0.name)) \(Format.percent(Double($0.count) / Double(total)))" }.joined(separator: ", "))
    }

    private func labelRow(total: Int, counts: Bool) -> some View {
        HStack(spacing: 12) {
            ForEach(parts, id: \.name) { part in
                HStack(spacing: 5) {
                    Circle().fill(style.color(part.name)).frame(width: 8, height: 8)
                    Text(verbatim: style.name(part.name)).fontWeight(.semibold).foregroundStyle(Palette.ink)
                    if counts { Text(Format.number(part.count)).foregroundStyle(Palette.ink2) }
                    Text(Format.percent(Double(part.count) / Double(total))).foregroundStyle(Palette.ink2)
                }
                .fixedSize()
            }
            if parts.isEmpty {
                Text("刷新后显示各平台占比").foregroundStyle(Palette.ink2)
            }
        }
        .font(.system(size: 12))
    }
}

/// The highlighter under a number that went up: sweeps in left to right, retracts right to left.
struct Highlighter: View {
    #if DEBUG
    static var onSweep: (@MainActor (Bool) -> Void)?
    #endif

    var on: Bool
    var fading: Bool
    var height: CGFloat = 20
    /// Grey, for a number that read the same; it keeps the colour it was drawn in while it leaves.
    var flat = false
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @State private var drawnFlat = false

    var body: some View {
        Rectangle()
            .fill((on ? flat : drawnFlat) ? Palette.line : colorScheme == .dark ? .clear : accent)
            .frame(height: height)
            .scaleEffect(x: on ? 1 : 0, anchor: fading ? .trailing : .leading)
            .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: on ? 0.28 : 0.4), value: on)
            .padding(.bottom, height * 0.15)
            .onChange(of: on, initial: true) { _, now in if now { drawnFlat = flat } }
            #if DEBUG
            .onChange(of: on) { _, now in Self.onSweep?(now) }
            #endif
    }
}

/// "+48" on one line at its full size. It keeps its place while hidden, so showing it never moves anything, unless it
/// `collapses`.
struct DeltaChip: View {
    #if DEBUG
    static var onVisibilityChange: (@MainActor (String?, Bool) -> Void)?
    #endif

    var text: String?
    var visible: Bool
    var size: CGFloat
    /// Ink instead of the accent: "+0", nothing new. It keeps the colour it was shown in while it leaves.
    var flat = false
    /// Takes no room while hidden: what it shortens beside it (a name, the 14 days) gets its room back when it leaves.
    var collapses = false
    @Environment(\.accent) private var accent
    @State private var lastText = ""
    @State private var shownFlat = false

    var body: some View {
        let shown = visible && text != nil
        let ink = shown ? flat : shownFlat
        Text(text ?? lastText)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(ink ? Palette.paper : Palette.onAccent)
            .padding(.horizontal, size * 0.55)
            .padding(.vertical, 2)
            .background(ink ? Palette.ink : accent, in: Capsule())
            .fixedSize()
            .scaleEffect(shown ? 1 : 0.6)
            .opacity(shown ? 1 : 0)
            .frame(width: collapses && !shown ? 0 : nil, alignment: .leading)
            .animation(shown ? .spring(response: 0.22, dampingFraction: 0.5) : .easeIn(duration: 0.4), value: shown)
            .onChange(of: text, initial: true) { _, new in if let new { lastText = new } }
            .onChange(of: shown, initial: true) { _, now in if now { shownFlat = flat } }
            #if DEBUG
            .onChange(of: shown) { _, now in Self.onVisibilityChange?(text, now) }
            #endif
            .accessibilityLabel(ink ? Text("没变化") : Text(verbatim: text ?? lastText))
            .accessibilityHidden(!shown)
    }
}

/// Places the total-users hero number (`digits`, subview 0) beside its title, detail and optional "为什么？" chip
/// when they fit horizontally, or beneath them when a delta chip or long label needs the full width. Keeping `digits`
/// as one subview preserves `Odometer`, `Highlighter` and `DeltaChip` identity across reflows.
private struct TotalUsersHeroLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let m = measure(subviews)
        let available = proposal.width ?? m.besideWidth
        if m.besideWidth <= available {
            return CGSize(width: available, height: max(m.digits.height, m.besideMetaHeight))
        }
        let captionHeight = stackedCaptionHeight(m, available: available)
        return CGSize(width: available, height: captionHeight + 4 + m.digits.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let m = measure(subviews)
        if m.besideWidth <= bounds.width {
            let digitsY = bounds.midY - m.digits.height / 2
            subviews[0].place(at: CGPoint(x: bounds.minX, y: digitsY), proposal: ProposedViewSize(m.digits))
            let metaX = bounds.minX + m.digits.width + 14
            let metaTop = bounds.midY - m.besideMetaHeight / 2
            subviews[1].place(
                at: CGPoint(x: metaX, y: metaTop + (m.titleRowHeight - m.title.height) / 2),
                proposal: ProposedViewSize(m.title)
            )
            if m.hasWhy {
                subviews[3].place(
                    at: CGPoint(x: metaX + m.title.width + 6, y: metaTop + (m.titleRowHeight - m.why.height) / 2),
                    proposal: ProposedViewSize(m.why)
                )
            } else {
                subviews[3].place(at: bounds.origin, proposal: .zero)
            }
            if m.hasDetail {
                subviews[2].place(
                    at: CGPoint(x: metaX, y: metaTop + m.titleRowHeight + 3),
                    proposal: ProposedViewSize(m.detail)
                )
            } else {
                subviews[2].place(at: bounds.origin, proposal: .zero)
            }
            return
        }

        let singleLineWidth = m.title.width + (m.hasDetail ? 8 + m.detail.width : 0) + (m.hasWhy ? 6 + m.why.width : 0)
        var y = bounds.minY
        if singleLineWidth <= bounds.width {
            let rowHeight = max(16, m.title.height, m.hasDetail ? m.detail.height : 0, m.hasWhy ? m.why.height : 0)
            var x = bounds.minX
            subviews[1].place(at: CGPoint(x: x, y: y + (rowHeight - m.title.height) / 2), proposal: ProposedViewSize(m.title))
            x += m.title.width
            if m.hasDetail {
                x += 8
                subviews[2].place(at: CGPoint(x: x, y: y + (rowHeight - m.detail.height) / 2), proposal: ProposedViewSize(m.detail))
                x += m.detail.width
            } else {
                subviews[2].place(at: bounds.origin, proposal: .zero)
            }
            if m.hasWhy {
                x += 6
                subviews[3].place(at: CGPoint(x: x, y: y + (rowHeight - m.why.height) / 2), proposal: ProposedViewSize(m.why))
            } else {
                subviews[3].place(at: bounds.origin, proposal: .zero)
            }
            y += rowHeight
        } else {
            let row1Height = max(16, m.title.height, m.hasWhy ? m.why.height : 0)
            let whySpace = m.hasWhy ? m.why.width + 6 : 0
            let titleWidth = min(m.title.width, max(0, bounds.width - whySpace))
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: y + (row1Height - m.title.height) / 2),
                proposal: ProposedViewSize(width: titleWidth, height: m.title.height)
            )
            if m.hasWhy {
                subviews[3].place(
                    at: CGPoint(x: bounds.minX + titleWidth + 6, y: y + (row1Height - m.why.height) / 2),
                    proposal: ProposedViewSize(m.why)
                )
            } else {
                subviews[3].place(at: bounds.origin, proposal: .zero)
            }
            y += row1Height
            if m.hasDetail {
                y += 2
                let detailWidth = min(m.detail.width, bounds.width)
                subviews[2].place(
                    at: CGPoint(x: bounds.minX, y: y),
                    proposal: ProposedViewSize(width: detailWidth, height: m.detail.height)
                )
                y += m.detail.height
            } else {
                subviews[2].place(at: bounds.origin, proposal: .zero)
            }
        }
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: y + 4),
            proposal: ProposedViewSize(width: min(m.digits.width, bounds.width), height: m.digits.height)
        )
    }

    private struct Metrics {
        let digits: CGSize
        let title: CGSize
        let detail: CGSize
        let why: CGSize
        var hasDetail: Bool { detail.width > 0 && detail.height > 0 }
        var hasWhy: Bool { why.width > 0 && why.height > 0 }
        var titleRowHeight: CGFloat { max(title.height, hasWhy ? why.height : 0) }
        var besideMetaHeight: CGFloat { hasDetail ? titleRowHeight + 3 + detail.height : titleRowHeight }
        var besideWidth: CGFloat {
            let top = title.width + (hasWhy ? 6 + why.width : 0)
            return digits.width + 14 + max(top, hasDetail ? detail.width : 0)
        }
    }

    private func measure(_ subviews: Subviews) -> Metrics {
        Metrics(
            digits: subviews[0].sizeThatFits(.unspecified),
            title: subviews[1].sizeThatFits(.unspecified),
            detail: subviews[2].sizeThatFits(.unspecified),
            why: subviews[3].sizeThatFits(.unspecified)
        )
    }

    private func stackedCaptionHeight(_ m: Metrics, available: CGFloat) -> CGFloat {
        let singleLineWidth = m.title.width + (m.hasDetail ? 8 + m.detail.width : 0) + (m.hasWhy ? 6 + m.why.width : 0)
        if singleLineWidth <= available {
            return max(16, m.title.height, m.hasDetail ? m.detail.height : 0, m.hasWhy ? m.why.height : 0)
        }
        let row1 = max(16, m.title.height, m.hasWhy ? m.why.height : 0)
        return m.hasDetail ? row1 + 2 + m.detail.height : row1
    }
}

private struct LockedOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(Palette.paper.opacity(0.82))
            .overlay {
                Label("免费版刷新前两个项目，升级 Pro 刷新全部", systemImage: "lock.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
            }
    }
}
