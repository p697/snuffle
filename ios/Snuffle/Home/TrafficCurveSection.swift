import SnuffleKit
import SwiftUI

/// Overview card's embedded traffic curve module: a 3-column UV / PV / New UV selector that directly drives a
/// smooth area curve, synced with a Today / 24h / 7d / 30d range bar and the card's surface rows.
struct TrafficCurveSection: View {
    var project: Project
    var traffic: TrafficSnapshot?
    var month: TrafficMonth?
    var monthLoading: Bool
    var monthError: String?
    var selectedSurface: ProjectSurface?
    @Binding var metric: TrafficMetric
    @Binding var range: TrafficRange
    var canSeeMonth: Bool
    var compactHeight: Bool
    var stale: StaleMark?
    var mark: SnapshotChange?
    var fading: Bool
    var isEditing: Bool
    var isPreview: Bool
    var onSelectRange: (TrafficRange) -> Void
    var onClearSurface: () -> Void
    var onRetryMonth: () -> Void

    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?
    @Namespace private var rangePill
    @State private var scrubIndex: Int?
    @State private var rippleToken = 0

    private var isMonthLoading: Bool { range == .month && monthLoading }
    private var isMonthFailed: Bool { range == .month && !monthLoading && month == nil && monthError != nil }

    private var activeBundle: TrafficBundle {
        if range == .month {
            return month?.bundle(surfaceId: selectedSurface?.id) ?? .empty
        }
        return traffic?.bundle(for: range, surfaceId: selectedSurface?.id) ?? .empty
    }

    private var activeSeries: TrafficSeries { activeBundle[metric] }

    /// PV with no `$pageview` or `$screen` to count shows "–" and says why, rather than a 0 that reads as nobody looked.
    private func isUntracked(_ item: TrafficMetric) -> Bool {
        item == .pv && !(traffic?.tracksPageviews(surfaceId: selectedSurface?.id) ?? true)
    }

    private var totalSlots: Int {
        switch range {
        case .today, .last24Hours: 24
        case .week: 7
        case .month: 30
        }
    }

    /// Positive refresh delta for `target` in the current scope (project total or focused surface), only while the
    /// latest refresh's marks are showing. A refresh's rise is today's, so only 今日 marks it: the 24 hours, 7 and 30
    /// days do not grow by it (people already counted, hours rolling out).
    private func rise(for target: TrafficMetric) -> Int? {
        guard range == .today, !isEditing, !isPreview, !fading, stale == nil, let mark else { return nil }
        if let surface = selectedSurface {
            let value = mark.trafficSurfaces[surface.id]?[target] ?? 0
            return value > 0 ? value : nil
        }
        guard let raw = mark[target.todayMetric] else { return nil }
        let value = Int(raw.rounded())
        return value > 0 ? value : nil
    }

    private var activeRise: Int? {
        guard !isMonthLoading, !isMonthFailed else { return nil }
        return rise(for: metric)
    }

    var body: some View {
        let series = activeSeries
        let isStale = stale != nil
        VStack(alignment: .leading, spacing: 8) {
            rangeBar
                .overlay {
                    // Borrow the range strip while scrubbing. Inserting a row would shift the plot under the finger.
                    if let index = scrubIndex, series.points.indices.contains(index) {
                        scrubReadout(index: index, series: series)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Palette.track, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .allowsHitTesting(false)
                    }
                }
            status
            metricSlots(isStale: isStale)
            if !isEditing, !isMonthLoading, !isMonthFailed, range == .today, series.points.count <= 1, !series.previousPoints.isEmpty {
                midnightPrompt
            }
            plotArea(series: series, isStale: isStale)
        }
        .opacity(isEditing ? 0.8 : 1)
        .onChange(of: activeRise, initial: true) { oldValue, newValue in
            if let newValue, newValue > 0, newValue != oldValue {
                rippleToken += 1
            }
        }
        .onChange(of: range) { _, _ in scrubIndex = nil }
        .onChange(of: metric) { _, _ in scrubIndex = nil }
        .onChange(of: selectedSurface?.id) { _, _ in scrubIndex = nil }
    }

    // MARK: Top bar

    @ViewBuilder
    private var status: some View {
        if isEditing {
            Text("流量曲线")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.ink2)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Palette.track, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else if let stale {
            stale
        } else if isMonthLoading {
            HStack(spacing: 5) {
                LoadingPulseDot()
                Text("正在读取近 30 天…")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            }
        } else if let surface = selectedSurface {
            Button {
                model?.feedback.select()
                onClearSurface()
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: surface.title).lineLimit(1)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .opacity(0.75)
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.paper)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Palette.ink, in: Capsule())
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("取消筛选 \(surface.title)"))
            .accessibilityIdentifier("clearSurfaceFilter")
        }
    }

    private func scrubReadout(index: Int, series: TrafficSeries) -> some View {
        let label = bucketLabel(at: index, count: series.points.count)
        let value = Format.number(series.points[index])
        let prevValue: Int? = index < series.previousPoints.count ? series.previousPoints[index] : nil
        return HStack(spacing: 5) {
            if let surface = selectedSurface {
                Text(verbatim: surface.title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Palette.ink, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .lineLimit(1)
            }
            Text(verbatim: label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.ink)
            Text(verbatim: value)
                .font(.system(size: 12, weight: .heavy).monospacedDigit())
                .foregroundStyle(Palette.ink)
            if let prevValue {
                let prevText = Format.number(prevValue)
                Text(range == .today ? "昨日 \(prevText)" : "前期 \(prevText)")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// Keep the four ranges in fixed positions even when the chart is scrubbed or filtered.
    private var rangeBar: some View {
        HStack(spacing: 0) {
            ForEach(TrafficRange.allCases) { item in
                let chosen = item == range
                let locked = item.requiresPro && !canSeeMonth
                Button {
                    guard !isEditing else { return }
                    if item != range || locked {
                        model?.feedback.select()
                        onSelectRange(item)
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(item.shortTitle)
                        if locked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8, weight: .bold))
                        }
                    }
                    .font(.system(size: 14, weight: chosen ? .bold : .medium))
                    .foregroundStyle(chosen ? Palette.ink : Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 2)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background {
                        if chosen {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Palette.card)
                                .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "trafficRange", in: rangePill)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isEditing)
                .accessibilityLabel(Text(item.accessibilityTitle(locked: locked)))
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("trafficRange-\(item.id)")
            }
        }
        .padding(.horizontal, 4)
        .background(Palette.track, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.26, dampingFraction: 0.82), value: range)
    }

    // MARK: 3-Column Metric Selector

    private func metricSlots(isStale: Bool) -> some View {
        let bundle = activeBundle
        return HStack(spacing: 6) {
            ForEach(TrafficMetric.allCases) { item in
                metricSlot(item, series: bundle[item], perPerson: item == .pv ? bundle.visitsPerPerson : nil, isStale: isStale)
            }
        }
    }

    /// "人均 1.8 次" under the visits: how often each person came. Every slot keeps the line so the three stay level.
    private func perPersonText(_ value: Double?, untracked: Bool) -> String {
        guard let value, !untracked, !isMonthLoading, !isMonthFailed else { return " " }
        return String(localized: "人均 \(Format.rating(value)) 次")
    }

    private func metricSlot(_ item: TrafficMetric, series: TrafficSeries, perPerson: Double?, isStale: Bool) -> some View {
        let active = item == metric
        let untracked = isUntracked(item)
        let delta = untracked ? nil : rise(for: item)
        let showDelta = delta != nil && !isMonthLoading && !isMonthFailed
        let valueText = isMonthFailed || untracked ? "–" : Format.number(series.total)
        let color: Color = isStale ? Palette.ink2 : (showDelta && colorScheme == .dark ? accent : Palette.ink)
        let change = untracked ? nil : series.previousTotal.flatMap { Metric.change(Double(series.total), from: Double($0)) }

        return Button {
            guard !isEditing, metric != item else { return }
            model?.feedback.select()
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .snappy(duration: 0.24)) {
                metric = item
            }
        } label: {
            // Laid out like the card's stats row: a refresh's rise beside the name, the change on the period before under
            // the number, so both show at once.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: item.shortTitle)
                        .font(.system(size: 12, weight: active ? .bold : .medium))
                        .foregroundStyle(active ? Palette.ink : Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    DeltaChip(text: delta.map { "+\(Format.number($0))" }, visible: showDelta, size: 10)
                        .layoutPriority(1)
                }
                .frame(height: 16, alignment: .leading)

                if isMonthLoading {
                    ShimmerBar()
                        .frame(width: 60, height: 22)
                        .padding(.vertical, 4)
                } else {
                    // As big as the card's other numbers: these three are what the curve is about.
                    Odometer(text: valueText, size: NumberSize.fit(valueText, base: 28), color: color)
                        .padding(.horizontal, 1)
                        .background(alignment: .bottomLeading) {
                            Highlighter(on: showDelta, fading: fading, height: 10)
                        }
                        .frame(height: 30, alignment: .leading)
                }

                Text(verbatim: isMonthLoading || isMonthFailed ? " " : (change?.text ?? " "))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isStale ? Palette.mute : (change?.tone.color ?? Palette.ink2))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(height: 16, alignment: .leading)

                Text(verbatim: perPersonText(perPerson, untracked: untracked))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Palette.mute)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(height: 14, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Palette.pill : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isEditing)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("trafficMetric-\(item.id)")
    }

    private var midnightPrompt: some View {
        HStack(spacing: 8) {
            Text("刚过零点，切 24h 看跨夜走势")
                .font(.system(size: 11))
                .foregroundStyle(Palette.ink2)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                model?.feedback.select()
                onSelectRange(.last24Hours)
            } label: {
                Text("切 24h")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.ink)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: Plot area

    private func plotArea(series: TrafficSeries, isStale: Bool) -> some View {
        let plotHeight: CGFloat = compactHeight ? 60 : 68
        let axisHeight: CGFloat = 15
        let totalHeight = plotHeight + axisHeight

        return ZStack {
            if isMonthFailed {
                VStack(spacing: 6) {
                    Text("近 30 天暂时没读出来")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                    Button {
                        model?.feedback.tap()
                        onRetryMonth()
                    } label: {
                        Text("重试")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Palette.paper)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Palette.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, minHeight: totalHeight, maxHeight: totalHeight)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if isUntracked(metric), !isMonthLoading {
                VStack(spacing: 3) {
                    Text("还没有来访数据")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                    Text("来访按 PostHog 会话统计，30 分钟没动静就算下一次")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.mute)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: totalHeight, maxHeight: totalHeight)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .combine)
            } else {
                VStack(spacing: 2) {
                    GeometryReader { proxy in
                        TrafficCurvePlot(
                            points: series.points,
                            previousPoints: series.previousPoints,
                            totalSlots: totalSlots,
                            scrubIndex: scrubIndex,
                            hotRise: activeRise,
                            rippleToken: rippleToken,
                            isStale: isStale,
                            isGhost: isMonthLoading,
                            reduceMotion: reduceMotion
                        )
                        .overlay {
                            if isMonthLoading {
                                ShimmerSweep()
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(ChartPan(
                            isEnabled: !isEditing && !isMonthLoading && !series.points.isEmpty,
                            end: { scrubIndex = nil }
                        ) { location in
                            scrub(at: location.x, width: proxy.size.width, pointCount: series.points.count)
                        })
                    }
                    .frame(height: plotHeight)

                    axisLabels
                        .frame(height: axisHeight)
                }
                .frame(height: totalHeight)
            }
        }
    }

    private func scrub(at x: CGFloat, width: CGFloat, pointCount: Int) {
        let usable = max(1, width - 6)
        let ratio = min(1, max(0, (x - 2) / usable))
        let raw = Int((ratio * CGFloat(max(1, totalSlots - 1))).rounded())
        let clamped = min(max(0, pointCount - 1), max(0, raw))
        if scrubIndex != clamped {
            scrubIndex = clamped
            model?.feedback.select()
        }
    }

    private var axisLabels: some View {
        let labels = axisEdgeLabels
        return HStack {
            Text(verbatim: labels.0)
            Spacer()
            Text(verbatim: labels.1)
            Spacer()
            Text(verbatim: labels.2)
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundStyle(Palette.mute)
        .lineLimit(1)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var axisEdgeLabels: (String, String, String) {
        switch range {
        case .today:
            return ("00:00", "12:00", "23:00")
        case .last24Hours:
            let endHour = currentHourComponent
            let startHour = (endHour + 1) % 24
            let midHour = (startHour + 12) % 24
            return (
                String(format: "%02d:00", startHour),
                String(format: "%02d:00", midHour),
                String(localized: "现在")
            )
        case .week:
            let zone = project.zone
            let now = traffic?.hourStart ?? .now
            let cal = projectCalendar(zone)
            let start = cal.date(byAdding: .day, value: -6, to: now) ?? now
            let mid = cal.date(byAdding: .day, value: -3, to: now) ?? now
            return (Format.day(start, in: zone), Format.day(mid, in: zone), String(localized: "今天"))
        case .month:
            let zone = project.zone
            let now = month?.readAt ?? traffic?.hourStart ?? .now
            let cal = projectCalendar(zone)
            let start = cal.date(byAdding: .day, value: -29, to: now) ?? now
            let mid = cal.date(byAdding: .day, value: -15, to: now) ?? now
            return (Format.day(start, in: zone), Format.day(mid, in: zone), String(localized: "今天"))
        }
    }

    private var currentHourComponent: Int {
        guard let traffic else { return Calendar.current.component(.hour, from: .now) }
        return max(0, min(23, traffic.hoursToday - 1))
    }

    private func projectCalendar(_ zone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal
    }

    private func bucketLabel(at index: Int, count: Int) -> String {
        switch range {
        case .today:
            return String(format: "%02d:00", max(0, min(23, index)))
        case .last24Hours:
            let endHour = currentHourComponent
            let hour = (endHour - (max(1, count) - 1 - index) + 24) % 24
            return String(format: "%02d:00", hour)
        case .week, .month:
            let daysBack = (max(1, count) - 1) - index
            if daysBack == 0 { return String(localized: "今天") }
            let zone = project.zone
            let base = (range == .month ? month?.readAt : traffic?.hourStart) ?? .now
            let date = projectCalendar(zone).date(byAdding: .day, value: -daysBack, to: base) ?? base
            return Format.day(date, in: zone)
        }
    }
}

// MARK: Interactive Curve Canvas with Smooth Morph & Refresh Ripple

struct TrafficCurvePlot: View {
    var points: [Int]
    var previousPoints: [Int]
    var totalSlots: Int
    var scrubIndex: Int?
    var hotRise: Int?
    var rippleToken: Int
    var isStale: Bool
    var isGhost: Bool
    var reduceMotion: Bool
    @Environment(\.accent) private var accent

    @State private var ripplePhase: CGFloat = 0

    private var peak: Int {
        max(1, points.max() ?? 0, previousPoints.max() ?? 0)
    }

    private var ratios: [CGFloat] {
        let scale = CGFloat(peak) * 1.16
        return points.map { CGFloat($0) / scale }
    }

    private var previousRatios: [CGFloat] {
        let scale = CGFloat(peak) * 1.16
        return previousPoints.map { CGFloat($0) / scale }
    }

    var body: some View {
        let strokeColor: Color = isStale ? Palette.ink2 : Palette.ink
        GeometryReader { proxy in
            let size = proxy.size
            let tip = endpoint(in: size)
            ZStack(alignment: .topLeading) {
                TrafficCurveCanvas(
                    ratios: ratios,
                    previousRatios: previousRatios,
                    totalSlots: totalSlots,
                    scrubIndex: scrubIndex,
                    strokeColor: strokeColor,
                    accentColor: accent,
                    hotTip: hotRise != nil && scrubIndex == nil && !isGhost
                )
                .opacity(isGhost ? 0.16 : (isStale ? 0.58 : 1))
                .animation(reduceMotion ? .easeOut(duration: 0.16) : .timingCurve(0.2, 0.9, 0.25, 1, duration: 0.45), value: ratios)

                // Expanding concentric accent ripples when the curve rises on refresh.
                if let tip, hotRise != nil, scrubIndex == nil, !isGhost, !reduceMotion {
                    Circle()
                        .strokeBorder(accent, lineWidth: max(0.5, 2.2 * (1 - ripplePhase)))
                        .frame(width: 8 + ripplePhase * 22, height: 8 + ripplePhase * 22)
                        .opacity(Double(1 - ripplePhase) * 0.9)
                        .position(tip)
                        .allowsHitTesting(false)
                }
            }
        }
        // The "+N" is already on the metric above; the tip only ripples once.
        .task(id: rippleToken) {
            guard hotRise != nil, !reduceMotion else { return }
            ripplePhase = 0
            withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: 1.05)) {
                ripplePhase = 1
            }
        }
    }

    private func endpoint(in size: CGSize) -> CGPoint? {
        guard !ratios.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let plotW = max(1, size.width - CurvePlotMetrics.padL - CurvePlotMetrics.padR)
        let plotH = max(1, size.height - CurvePlotMetrics.padT - CurvePlotMetrics.padB)
        let idx = ratios.count - 1
        let x = CurvePlotMetrics.padL + (totalSlots <= 1 ? plotW : (CGFloat(idx) / CGFloat(totalSlots - 1)) * plotW)
        let y = CurvePlotMetrics.padT + plotH - min(1, max(0, ratios[idx])) * plotH
        return CGPoint(x: x, y: y)
    }
}

private enum CurvePlotMetrics {
    static let padL: CGFloat = 2
    static let padR: CGFloat = 4
    static let padT: CGFloat = 10
    static let padB: CGFloat = 5
}

private struct TrafficCurveCanvas: View, Animatable {
    var ratios: [CGFloat]
    var previousRatios: [CGFloat]
    var totalSlots: Int
    var scrubIndex: Int?
    var strokeColor: Color
    var accentColor: Color
    var hotTip: Bool

    var animatableData: AnimatableCurveRatios {
        get { AnimatableCurveRatios(ratios) }
        set { ratios = newValue.values }
    }

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let padL = CurvePlotMetrics.padL
            let padR = CurvePlotMetrics.padR
            let padT = CurvePlotMetrics.padT
            let padB = CurvePlotMetrics.padB
            let plotW = max(1, size.width - padL - padR)
            let plotH = max(1, size.height - padT - padB)
            let slots = max(1, totalSlots)

            func point(_ index: Int, _ ratio: CGFloat) -> CGPoint {
                let x = padL + (slots <= 1 ? plotW : (CGFloat(index) / CGFloat(slots - 1)) * plotW)
                let y = padT + plotH - min(1, max(0, ratio)) * plotH
                return CGPoint(x: x, y: y)
            }

            // Only a baseline: the numbers above give the scale, and the scrub readout each point's value.
            var baseLine = Path()
            baseLine.move(to: CGPoint(x: padL, y: padT + plotH))
            baseLine.addLine(to: CGPoint(x: size.width - padR, y: padT + plotH))
            context.stroke(baseLine, with: .color(Palette.line), lineWidth: 1)

            // Previous period dashed curve (yesterday 24h or prior 7d).
            if previousRatios.count > 1 {
                let prevPts = previousRatios.enumerated().map { point($0.offset, $0.element) }
                let prevPath = smoothPath(prevPts)
                context.stroke(prevPath, with: .color(Palette.faint), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [3, 3]))
            }

            // Current curve + soft area fill.
            guard !ratios.isEmpty else { return }
            let currPts = ratios.enumerated().map { point($0.offset, $0.element) }
            if currPts.count > 1 {
                let linePath = smoothPath(currPts)
                var areaPath = linePath
                areaPath.addLine(to: CGPoint(x: currPts.last!.x, y: padT + plotH))
                areaPath.addLine(to: CGPoint(x: currPts.first!.x, y: padT + plotH))
                areaPath.closeSubpath()
                let gradient = Gradient(colors: [strokeColor.opacity(0.15), strokeColor.opacity(0)])
                context.fill(areaPath, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: padT), endPoint: CGPoint(x: 0, y: padT + plotH)))
                // The last bucket is the hour or day still under way, so it always reads low: its segment is dashed
                // rather than looking like a drop.
                let settled = smoothPath(currPts, through: currPts.count - 2)
                let underway = smoothPath(currPts, from: currPts.count - 2)
                context.stroke(settled, with: .color(strokeColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                context.stroke(underway, with: .color(strokeColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [3, 3.5]))
            }

            // Scrubbing crosshair or live endpoint dot.
            if let scrubIndex, scrubIndex < currPts.count {
                let pt = currPts[scrubIndex]
                var rule = Path()
                rule.move(to: CGPoint(x: pt.x, y: padT - 2))
                rule.addLine(to: CGPoint(x: pt.x, y: padT + plotH))
                context.stroke(rule, with: .color(Palette.ink2), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                let dot = Path(ellipseIn: CGRect(x: pt.x - 4.2, y: pt.y - 4.2, width: 8.4, height: 8.4))
                context.fill(dot, with: .color(accentColor))
                context.stroke(dot, with: .color(Palette.ink), lineWidth: 1.8)
            } else if let last = currPts.last {
                let r: CGFloat = hotTip ? 4.3 : (currPts.count == 1 ? 4.0 : 3.3)
                let dot = Path(ellipseIn: CGRect(x: last.x - r, y: last.y - r, width: r * 2, height: r * 2))
                context.fill(dot, with: .color(hotTip ? accentColor : strokeColor))
                context.stroke(dot, with: .color(hotTip ? Palette.ink : Palette.card), lineWidth: 1.6)
            }
        }
    }

    /// A Catmull-Rom curve through `pts`, limited to the segments between the points `from` and `through`.
    private func smoothPath(_ pts: [CGPoint], from start: Int = 0, through end: Int? = nil) -> Path {
        Path { path in
            let last = min(end ?? pts.count - 1, pts.count - 1)
            guard pts.indices.contains(start), start < last else { return }
            path.move(to: pts[start])
            for i in start..<last {
                let p0 = pts[max(0, i - 1)]
                let p1 = pts[i]
                let p2 = pts[i + 1]
                let p3 = pts[min(pts.count - 1, i + 2)]
                let cp1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                let cp2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                path.addCurve(to: p2, control1: cp1, control2: cp2)
            }
        }
    }
}

private struct AnimatableCurveRatios: VectorArithmetic {
    var values: [CGFloat]
    init(_ values: [CGFloat]) { self.values = values }
    static var zero: Self { Self([]) }
    var magnitudeSquared: Double { values.reduce(0) { $0 + Double($1 * $1) } }
    mutating func scale(by rhs: Double) {
        let f = CGFloat(rhs)
        for i in values.indices { values[i] *= f }
    }
    static func + (lhs: Self, rhs: Self) -> Self {
        let count = max(lhs.values.count, rhs.values.count)
        return Self((0..<count).map { (i: Int) in
            let l = lhs.values.isEmpty ? 0 : lhs.values[min(i, lhs.values.count - 1)]
            let r = rhs.values.isEmpty ? 0 : rhs.values[min(i, rhs.values.count - 1)]
            return (i < lhs.values.count ? lhs.values[i] : l) + (i < rhs.values.count ? rhs.values[i] : r)
        })
    }
    static func - (lhs: Self, rhs: Self) -> Self {
        let count = max(lhs.values.count, rhs.values.count)
        return Self((0..<count).map { (i: Int) in
            let l = lhs.values.isEmpty ? 0 : lhs.values[min(i, lhs.values.count - 1)]
            let r = rhs.values.isEmpty ? 0 : rhs.values[min(i, rhs.values.count - 1)]
            return (i < lhs.values.count ? lhs.values[i] : l) - (i < rhs.values.count ? rhs.values[i] : r)
        })
    }
}

// MARK: Loading Shimmer Helpers

private struct LoadingPulseDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    var body: some View {
        Circle()
            .fill(Palette.ink2)
            .frame(width: 6, height: 6)
            .opacity(reduceMotion ? 0.7 : (on ? 1 : 0.3))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

private struct ShimmerBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Palette.track)
            .opacity(reduceMotion ? 0.7 : (pulse ? 0.9 : 0.45))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

private struct ShimmerSweep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = -1

    var body: some View {
        GeometryReader { proxy in
            if !reduceMotion {
                LinearGradient(
                    colors: [.clear, Palette.ink.opacity(0.06), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: proxy.size.width * 0.6)
                .offset(x: offset * proxy.size.width)
                .onAppear {
                    withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                        offset = 1.4
                    }
                }
            }
        }
    }
}

// MARK: Display Strings

extension TrafficMetric {
    var shortTitle: String {
        switch self {
        case .uv: String(localized: "UV")
        case .pv: String(localized: "traffic.metric.visits", defaultValue: "来访次数", comment: "Short label (one word where possible) for visits (sessions) inside the compact 3-column traffic selector on Overview cards.")
        case .newUsers: String(localized: "traffic.metric.new", defaultValue: "新增", comment: "Short 1-word label for New UV inside the compact 3-column traffic selector on Overview cards.")
        }
    }

    var accessibilityName: String {
        switch self {
        case .uv: String(localized: "UV")
        case .pv: String(localized: "来访次数")
        case .newUsers: String(localized: "新增")
        }
    }
}

extension TrafficRange {
    var shortTitle: LocalizedStringKey {
        switch self {
        case .today: "今日"
        case .last24Hours: "24h"
        case .week: "7天"
        case .month: "30天"
        }
    }

    func accessibilityTitle(locked: Bool) -> String {
        let base: String = switch self {
        case .today: String(localized: "今日")
        case .last24Hours: String(localized: "近 24 小时")
        case .week: String(localized: "近 7 天")
        case .month: String(localized: "近 30 天")
        }
        return locked ? String(localized: "\(base)，需 Pro") : base
    }

    /// Number of crisp vertical bars drawn in each surface row for this range.
    var surfaceBarSlots: Int {
        switch self {
        case .today, .last24Hours: 12
        case .week: 7
        case .month: 15
        }
    }
}
