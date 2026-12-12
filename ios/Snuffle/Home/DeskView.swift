import SnuffleKit
import SwiftUI

/// A short pause keeps a trip through the hinge range on the way to closing from opening a desk.
struct DeskPresentation: ViewModifier {
    var preferred: UUID?
    @Environment(\.adaptive) private var adaptive
    @Environment(\.pageShown) private var shown
    @Environment(\.keyboardShown) private var keyboard
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @State private var settled = false
    @State private var dismissed = false

    private var tabletop: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-previewDesk") { return true }
        #endif
        return adaptive.usesDesk
    }

    func body(content: Content) -> some View {
        let eligible = tabletop && shown && !keyboard && !sheets.homeSearching && !dismissed
        let projects = eligible && settled ? model.refreshable.filter { !model.isLocked($0) } : []
        let visible = !projects.isEmpty
        content
            .allowsHitTesting(!visible)
            .accessibilityHidden(visible)
            .overlay {
                if visible {
                    DeskView(projects: projects, preferred: preferred) {
                        dismissed = true
                    }
                    .id(model.settings.demoMode)
                }
            }
            .task(id: eligible) {
                guard eligible else { settled = false; return }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                settled = true
            }
            .onChange(of: tabletop) { if !tabletop { dismissed = false } }
    }
}

/// A desk never owns a project snapshot. Keep just the headline and its small traffic graph in memory.
struct DeskHistory {
    struct Reading {
        let date: Date
        let value: Double
        let previous: Double?
        let traffic: TrafficSeries?
    }

    private(set) var readings: [Reading] = []
    private var day: Date?
    private var counting: MetricSettings?
    private var metric: Metric?
    private var currency: String?
    static let limit = 48

    mutating func record(_ snapshot: ProjectSnapshot, metric: Metric, currency: String, traffic: TrafficSeries?) {
        guard let value = snapshot[metric], value.isFinite else { return }
        if day != snapshot.dayStart || counting != snapshot.countedAs || self.metric != metric || self.currency != currency {
            readings.removeAll(keepingCapacity: true)
            day = snapshot.dayStart
            counting = snapshot.countedAs
            self.metric = metric
            self.currency = currency
        }
        guard readings.last.map({ $0.date < snapshot.fetchedAt }) ?? true else { return }
        // Pin the original baseline even when the oldest intermediate reading is evicted.
        if readings.count == Self.limit { readings.remove(at: 1) }
        readings.append(Reading(date: snapshot.fetchedAt, value: value, previous: snapshot.previous[metric], traffic: traffic))
    }
}

private struct DeskView: View {
    let projects: [Project]
    let preferred: UUID?
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @Environment(\.tabBarClearance) private var bar
    @Environment(\.scenePhase) private var phase
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: UUID?
    @State private var history: [UUID: DeskHistory] = [:]
    @State private var index: Int?
    @State private var awake = false

    var body: some View {
        let current = projects.first { $0.id == (selected ?? preferred) } ?? projects.first
        GeometryReader { proxy in
            if let current {
                let fold = foldInView(proxy)
                let points = history[current.id]?.readings ?? []
                let read = index.flatMap { points.indices.contains($0) ? points[$0] : nil } ?? points.last
                VStack(spacing: 0) {
                    display(current, reading: read, baseline: points.first)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 12)
                        .padding(.bottom, 48)
                        .frame(height: fold.lowerBound)
                    Palette.line.frame(height: 1)
                        .catPerch(.desk, width: 62, x: -84, cat: CatState(out: true, watching: true), touchable: false)
                    Spacer().frame(height: max(0, fold.upperBound - fold.lowerBound - 1))
                    controls(current, points: points)
                        .padding(.horizontal, 22)
                        .padding(.bottom, bar + 18)
                        .frame(maxHeight: .infinity)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(Palette.paper.ignoresSafeArea())
                .onChange(of: model.snapshot(current.id)?.fetchedAt) { record(current) }
            }
        }
        .onAppear {
            for project in projects { record(project) }
            Analytics.deskOpened()
        }
        .onChange(of: current?.id, initial: true) { _, projectID in
            sheets.deskProject = projectID
            index = nil
        }
        .onChange(of: model.isRefreshing) { _, running in
            index = nil
            if !running { for project in projects { record(project) } }
        }
        .onChange(of: phase) { if phase != .active { awake = false } }
        .task(id: awake) {
            guard awake, !UIApplication.shared.isIdleTimerDisabled else { return }
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            do { try await Task.sleep(for: .seconds(900)) } catch { return }
            awake = false
        }
        .onDisappear { sheets.deskProject = nil }
    }

    private func foldInView(_ proxy: GeometryProxy) -> ClosedRange<CGFloat> {
        if #available(iOS 27.1, *),
           let fold = proxy.reservedRegions(kind: .division).first(where: { $0.isActive && $0.frame.width > $0.frame.height }) {
            return (fold.frame.minY - 12)...(fold.frame.maxY + 12)
        }
        let center = (proxy.size.height + proxy.safeAreaInsets.bottom - proxy.safeAreaInsets.top) / 2
        return (center - 16)...(center + 16)
    }

    private func record(_ project: Project) {
        let metric = model.layout(project).big[0]
        guard let snapshot = model.snapshot(project.id), snapshot.failure(of: metric, in: project) == nil else { return }
        let uv = snapshot.failure(of: .activeToday, in: project) == nil ? snapshot.traffic?.today.uv : nil
        history[project.id, default: DeskHistory()].record(snapshot, metric: metric, currency: project.revenueCurrency, traffic: uv)
    }

    private func display(_ project: Project, reading: DeskHistory.Reading?, baseline: DeskHistory.Reading?) -> some View {
        let metric = model.layout(project).big[0]
        let snapshot = model.snapshot(project.id)
        let stale = index == nil ? snapshot?.staleNote(for: metric, in: project) : nil
        let value = reading?.value ?? snapshot?[metric]
        let text = metric.text(value, currency: project.revenueCurrency)
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                ProjectBadge(project: project, size: 34)
                Text(verbatim: project.name).font(Typeface.title(23))
                if model.marksDemo { Text("示例").foregroundStyle(Palette.ink2) }
                Spacer(minLength: 0)
                if let stale {
                    Text(verbatim: stale).foregroundStyle(Palette.warn)
                } else if index != nil, let date = reading?.date {
                    Label(Format.moment(date), systemImage: "clock.arrow.circlepath")
                        .fontWeight(.semibold).foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 12).padding(.vertical, 6).background(accent, in: Capsule())
                } else if let date = reading?.date {
                    Text("更新于 \(Format.moment(date))").foregroundStyle(Palette.ink2)
                }
            }
            .font(.subheadline).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            HStack(spacing: 9) {
                Text(verbatim: metric.title(in: project))
                if let reading, let reference = metric.reference(now: reading.value, before: reading.previous) {
                    Text(verbatim: reference.text).foregroundStyle(Palette.ink2)
                }
            }
            .font(.system(size: 20, weight: .medium)).lineLimit(1).minimumScaleFactor(0.65)
            Odometer(text: text, size: NumberSize.fit(text, base: 116),
                     color: stale == nil ? Palette.ink : Palette.mute, animated: index == nil)
                .id(project.id)
                .frame(maxWidth: .infinity)
                .minimumScaleFactor(0.55)
                .accessibilityIdentifier("deskNumber")
            if let reading, let baseline, metric.rise != .ignore, stale == nil {
                HStack {
                    Text("相比 \(Format.moment(baseline.date))")
                    Text(verbatim: metric.delta(reading.value - baseline.value, currency: project.revenueCurrency))
                        .fontWeight(.bold).foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 12).padding(.vertical, 4).background(accent, in: Capsule())
                }
                .font(.system(size: 18, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                .opacity(reading.date == baseline.date ? 0 : 1)
            }
            Spacer(minLength: 0)
            if let uv = reading?.traffic, !uv.points.isEmpty {
                HStack {
                    Text("今日活跃")
                    Text(verbatim: Format.number(uv.total)).fontWeight(.bold)
                    Spacer()
                    if !uv.previousPoints.isEmpty {
                        Text("今日走势 · 虚线昨日").foregroundStyle(Palette.ink2)
                    }
                }
                .font(.subheadline).lineLimit(1).minimumScaleFactor(0.65)
                TrafficCurvePlot(points: uv.points, previousPoints: uv.previousPoints, totalSlots: 24,
                                 scrubIndex: nil, hotRise: nil, rippleToken: 0, isStale: stale != nil,
                                 isGhost: false, reduceMotion: reduceMotion)
                    .frame(minHeight: 30, maxHeight: 68)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(Palette.ink)
    }

    private func controls(_ project: Project, points: [DeskHistory.Reading]) -> some View {
        VStack(spacing: 18) {
            HStack {
                Label("桌面模式", systemImage: "laptopcomputer")
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.65)
                Spacer()
                Button { awake.toggle() } label: {
                    Label("常亮 15 分钟", systemImage: awake ? "sun.max.fill" : "sun.max")
                        .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.65)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .foregroundStyle(awake ? Palette.onAccent : Palette.ink)
                        .background(awake ? accent : Palette.card, in: Capsule())
                }
                .accessibilityAddTraits(awake ? .isSelected : [])
                RoundIconButton(label: String(localized: "关闭"), action: close) { Image(systemName: "xmark") }
                    .accessibilityIdentifier("deskClose")
            }
            projectKeys(project)
            if points.count > 1 {
                let end = points.count - 1
                VStack(spacing: 0) {
                    HStack {
                        Text("刷新记录")
                        Text(verbatim: Format.number(min(index ?? end, end) + 1) + " / " + Format.number(points.count))
                            .foregroundStyle(Palette.ink2)
                        Spacer()
                        if index != nil {
                            Button("回到最新") { index = nil }.fontWeight(.bold)
                                .accessibilityIdentifier("deskLatest")
                        }
                        Text(verbatim: Format.moment(points[min(index ?? end, end)].date))
                    }
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(height: 44)
                    Slider(value: Binding(get: { Double(index ?? end) }, set: { index = $0 >= Double(end) ? nil : Int($0) }),
                           in: 0...Double(end), step: 1) { Text("刷新记录") }
                        .tint(Palette.ink)
                        .disabled(model.isRefreshing)
                        .accessibilityIdentifier("deskTimeline")
                }
                .monospacedDigit()
            } else {
                Label("刷新后可回看变化", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(Palette.ink2).frame(height: 70)
            }
        }
        .foregroundStyle(Palette.ink)
        .sensoryFeedback(trigger: project.id) { _, _ in model.settings.haptics ? .selection : nil }
    }

    private func projectKeys(_ current: Project) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(projects) { project in
                        let active = current.id == project.id
                        let metric = model.layout(project).big[0]
                        Button {
                            selected = project.id
                            index = nil
                            withAnimation(reduceMotion ? nil : .snappy) { reader.scrollTo(project.id, anchor: .center) }
                        } label: {
                            VStack(spacing: 5) {
                                HStack {
                                    ProjectBadge(project: project, size: 24)
                                    Text(verbatim: project.name).font(.subheadline.weight(.semibold))
                                }
                                let snapshot = model.snapshot(project.id)
                                Text(verbatim: metric.text(snapshot?[metric], currency: project.revenueCurrency))
                                    .font(Typeface.number(26))
                                Text(verbatim: snapshot?.staleNote(for: metric, in: project) ?? metric.title(in: project))
                                    .font(.caption).opacity(0.8)
                            }
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .padding(.horizontal, 10)
                            .containerRelativeFrame(.horizontal, count: min(projects.count, 3), spacing: 12)
                            .frame(height: 94)
                            .foregroundStyle(active ? Palette.stripText : Palette.ink)
                            .background(active ? Palette.strip : Palette.card, in: RoundedRectangle(cornerRadius: 20))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("deskProject-\(project.name)")
                    }
                }
            }
            .frame(height: 98)
            .onAppear { reader.scrollTo(current.id, anchor: .center) }
        }
    }
}
