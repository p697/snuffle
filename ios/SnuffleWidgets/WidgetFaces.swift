import SnuffleKit
import SwiftUI
import WidgetKit

/// What a widget draws: the same cache the app writes after every refresh, and the numbers its configuration picked.
nonisolated struct TodayEntry: TimelineEntry {
    struct Row: Identifiable {
        var id: UUID
        var name: String
        var monogram: String
        var tint: ProjectTint
        /// The project's picture, when the person chose one in the app.
        var icon: UIImage? = nil
        var currency = "USD"
        var values: [Metric: Double]
        var failed: Bool
    }

    var date: Date
    var rows: [Row]
    var lastRefresh: Date?
    var unlocked: Bool
    var demo: Bool
    var accent: AppSettings.Accent
    var primary: Metric = .newUsers
    var secondary: Metric? = .revenueMonth
    /// The one project picked in the configuration; nil adds up every project.
    var projectName: String?
    /// How the cat in the corner looks, and what it wears today.
    var cat = WidgetCatMood.plain
    var wear = CatWear()
    var look = CatLook()

    /// `metric` added up over the rows that have it; nil when none does.
    func total(_ metric: Metric) -> Double? {
        if metric.isRevenue, Set(rows.filter { $0.values[metric] != nil }.map(\.currency)).count > 1 { return nil }
        let values = rows.compactMap { $0.values[metric] }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    func totalText(_ metric: Metric) -> String? {
        total(metric).map { metric.format($0, revenueCurrency: rows.first { $0.values[metric] != nil }?.currency ?? "USD") }
    }

    /// "新增用户 · 全部项目" or "MRR · Clawket", with "示例" in demo mode.
    var heading: String {
        [demo ? String(localized: "示例") : nil, primary.title, projectName].compactMap { $0 }.joined(separator: " · ")
    }

    static func load(now: Date = .now, primary: Metric = .newUsers, secondary: Metric? = .revenueMonth, project: UUID? = nil) -> TodayEntry {
        let settings = SharedContainer.settings.load() ?? AppSettings()
        var cache = (settings.demoMode ? SharedContainer.demoCache : SharedContainer.liveCache).load() ?? RefreshCache()
        let all = settings.demoMode ? DemoWorld.projects : (SharedContainer.workspace.load()?.projects ?? [])
        _ = cache.discardMismatchedDays(for: all)
        let chosen = project.flatMap { id in all.first { $0.id == id } }
        let projects = chosen.map { [$0] } ?? all.filter(\.includeInRefresh)
        let rows = projects.map { project in
            let snapshot = cache.snapshots[project.id]
            let icon = project.iconVersion.flatMap { UIImage(contentsOfFile: SharedContainer.projectIcon(project.id, version: $0).path()) }
            let values = (snapshot?.values ?? [:]).filter { $0.key.isAvailable(in: project) }
            return Row(id: project.id, name: project.name, monogram: project.monogram, tint: project.tint, icon: icon, currency: project.revenueCurrency, values: values, failed: snapshot?.failures.contains { !settings.mutedSources.contains($0.connector) } ?? false)
        }
        let pro = UserDefaults(suiteName: SharedContainer.appGroup)?.bool(forKey: "isPro") ?? false
        let memory = SharedContainer.catMemory.load() ?? CatMemory()
        return TodayEntry(
            date: now, rows: rows, lastRefresh: cache.lastRefresh, unlocked: pro || settings.demoMode,
            demo: settings.demoMode && !SharedContainer.hidesDemoMarks, accent: settings.accent,
            primary: primary, secondary: secondary, projectName: chosen?.name,
            cat: .after(rows.map { (cache.overviewMarks[$0.id], $0.failed) }, lastRefresh: settings.demoMode ? nil : cache.lastRefresh, now: now),
            wear: .today(memory: memory, now: now),
            look: settings.catLook
        )
    }

    static let placeholder = TodayEntry(
        date: .now,
        rows: [
            Row(id: UUID(), name: "Lumen Notes", monogram: "L", tint: .ink, values: [.newUsers: 3_406, .revenueMonth: 26_480], failed: false),
            Row(id: UUID(), name: "Pocket Ferry", monogram: "P", tint: .coral, values: [.newUsers: 17, .revenueMonth: 142.5], failed: false),
            Row(id: UUID(), name: "Quiet Atlas", monogram: "Q", tint: .cocoa, values: [.newUsers: 45], failed: false)
        ],
        lastRefresh: .now.addingTimeInterval(-900),
        unlocked: true,
        demo: true,
        accent: .lemon,
        cat: .glad
    )
}

/// How the cat in a widget's corner looks: as the app's cat ended the last refresh, still. It grins when a number
/// went up, puts its ears back when a source failed, looks aside when nothing changed, and falls asleep once nothing
/// has been refreshed for days (`CatMemory.away`).
nonisolated enum WidgetCatMood: Equatable {
    case plain, glad, worried, quiet, asleep

    /// The last refresh's marks and failures for the projects shown, by the app's order: a rise over a failure, a
    /// failure over nothing new. `lastRefresh` is nil in demo mode, whose cat never sleeps.
    static func after(_ projects: [(mark: SnapshotChange?, failed: Bool)], lastRefresh: Date?, now: Date) -> Self {
        if CatMemory.away(lastRefresh: lastRefresh, now: now) { return .asleep }
        if projects.contains(where: { $0.mark?.isUp == true }) { return .glad }
        if projects.contains(where: \.failed) { return .worried }
        if !projects.isEmpty, projects.allSatisfy({ $0.mark == SnapshotChange.none }) { return .quiet }
        return .plain
    }

    var pose: CatPose {
        switch self {
        case .plain: CatPose()
        case .glad: CatPose(happy: true)
        case .worried: CatPose(look: CGPoint(x: 0, y: 0.35), leftEar: 40, rightEar: 40)
        case .quiet: CatPose(look: CGPoint(x: -1, y: 0), tilt: -5)
        case .asleep: CatPose(look: CGPoint(x: 0, y: 0.3), lid: 1, leftEar: 8, rightEar: 8, asleep: true)
        }
    }
}

/// The cat in a widget's top trailing corner, its head `width` wide.
struct WidgetCat: View {
    var entry: TodayEntry
    var width: CGFloat

    var body: some View {
        let unit = width / CatGeometry.size.width
        let accentColor = WidgetPalette.accent(entry.accent)
        let colors = CatColors.resolved(cat: WidgetPalette.cat, accent: entry.accent, accentColor: accentColor, pupil: WidgetPalette.onAccent, look: entry.look)
        CatFace(
            pose: entry.cat.pose, unit: unit,
            colors: colors,
            wear: entry.wear,
            look: entry.look
        )
        .frame(width: width, height: CatGeometry.size.height * unit)
        .accessibilityHidden(true)
    }
}

nonisolated enum WidgetPalette {
    static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.10, green: 0.10, blue: 0.09, alpha: 1) : .white })
    static let ink = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.96, green: 0.96, blue: 0.95, alpha: 1) : UIColor(red: 0.07, green: 0.07, blue: 0.06, alpha: 1) })
    static let ink2 = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.73, green: 0.73, blue: 0.69, alpha: 1) : UIColor(red: 0.33, green: 0.33, blue: 0.31, alpha: 1) })
    static let bad = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.76, blue: 0.71, alpha: 1) : UIColor(red: 0.55, green: 0.14, blue: 0.07, alpha: 1) })
    static let onAccent = Color(red: 0.07, green: 0.07, blue: 0.06)
    /// The app's `Palette.cat`.
    static let cat = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.353, green: 0.353, blue: 0.322, alpha: 1) : UIColor(red: 0.07, green: 0.07, blue: 0.06, alpha: 1) })

    static func accent(_ accent: AppSettings.Accent) -> Color {
        switch accent {
        case .lemon: Color(red: 1, green: 0.867, blue: 0.2)
        case .mint: Color(red: 0.486, green: 0.941, blue: 0.659)
        case .peach: Color(red: 1, green: 0.62, blue: 0.478)
        case .lilac: Color(red: 0.722, green: 0.651, blue: 1)
        }
    }

    static func tint(_ tint: ProjectTint) -> Color {
        switch tint {
        case .ink: ink
        case .coral: Color(red: 0.894, green: 0.341, blue: 0.18)
        case .cocoa: Color(red: 0.478, green: 0.337, blue: 0.267)
        case .ocean: Color(red: 0.184, green: 0.435, blue: 0.859)
        case .moss: Color(red: 0.247, green: 0.49, blue: 0.306)
        case .plum: Color(red: 0.482, green: 0.294, blue: 0.659)
        }
    }
}

nonisolated enum WidgetText {
    static func ago(_ date: Date?, now: Date) -> String {
        guard let date else { return String(localized: "还没刷新") }
        return Format.ago(date, now: now)
    }
}

/// The round refresh button's face, wrapped in an intent button by the widget.
struct WidgetRefreshCircle: View {
    var accent: AppSettings.Accent

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(WidgetPalette.onAccent)
            .frame(width: 44, height: 44)
            .background(WidgetPalette.accent(accent), in: Circle())
    }
}

/// systemSmall: the big number, the line under it, and the refresh button.
struct TodaySmallFace<Refresh: View>: View {
    var entry: TodayEntry
    @ViewBuilder var refresh: Refresh

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.heading)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WidgetPalette.ink2)
                .lineLimit(1)
                .padding(.trailing, 40)
            Text(entry.totalText(entry.primary) ?? "–")
                .font(.system(size: 44, weight: .heavy).width(.compressed))
                .foregroundStyle(WidgetPalette.ink)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .contentTransition(.numericText())
            if let secondary = entry.secondary, let text = entry.totalText(secondary) {
                Text(verbatim: "\(secondary.title) \(text)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WidgetPalette.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                Text(WidgetText.ago(entry.lastRefresh, now: entry.date)).font(.system(size: 11)).foregroundStyle(WidgetPalette.ink2)
                Spacer()
                refresh
            }
        }
        // Beside the heading, its ears up in the margin and its z's clear of the rounded corner, above the number.
        .overlay(alignment: .topTrailing) { WidgetCat(entry: entry, width: 34).offset(y: -10) }
    }
}

/// systemMedium: up to three projects with the big number each (and the line's number beside it), and the button.
struct TodayMediumFace<Refresh: View>: View {
    var entry: TodayEntry
    @ViewBuilder var refresh: Refresh

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.heading + " · " + WidgetText.ago(entry.lastRefresh, now: entry.date))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WidgetPalette.ink2)
                    .lineLimit(1)
                ForEach(entry.rows.prefix(3)) { row in
                    HStack(spacing: 8) {
                        if let icon = row.icon {
                            Image(uiImage: icon)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 22, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else {
                            Text(row.monogram)
                                .font(.system(size: 12, weight: .heavy))
                                .foregroundStyle(row.tint == .ink ? WidgetPalette.card : .white)
                                .frame(width: 22, height: 22)
                                .background(WidgetPalette.tint(row.tint), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        Text(row.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(WidgetPalette.ink).lineLimit(1)
                        Spacer(minLength: 4)
                        if row.failed {
                            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(WidgetPalette.bad)
                        }
                        if let secondary = entry.secondary, let value = row.values[secondary] {
                            Text(secondary.format(value, revenueCurrency: row.currency)).font(.system(size: 12, weight: .semibold)).foregroundStyle(WidgetPalette.ink2).lineLimit(1)
                        }
                        Text(row.values[entry.primary].map { entry.primary.format($0, revenueCurrency: row.currency) } ?? "–")
                            .font(.system(size: 24, weight: .heavy).width(.compressed))
                            .foregroundStyle(WidgetPalette.ink)
                            .lineLimit(1)
                            .contentTransition(.numericText())
                    }
                }
                Spacer(minLength: 0)
            }
            VStack {
                WidgetCat(entry: entry, width: 38).padding(.top, -6)
                Spacer(minLength: 0)
                refresh
                Text("刷新").font(.system(size: 11, weight: .bold)).foregroundStyle(WidgetPalette.ink)
            }
        }
    }
}

/// systemLarge: built for spacious canvases like iPhone Duo's unfolded home screen — combined hero total,
/// up to five projects with primary & secondary metrics, peeking cat, and one-tap refresh.
struct TodayLargeFace<Refresh: View>: View {
    var entry: TodayEntry
    @ViewBuilder var refresh: Refresh

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.heading)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WidgetPalette.ink2)
                        .lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.totalText(entry.primary) ?? "–")
                            .font(.system(size: 52, weight: .heavy).width(.compressed))
                            .foregroundStyle(WidgetPalette.ink)
                            .minimumScaleFactor(0.55)
                            .lineLimit(1)
                            .contentTransition(.numericText())
                        if let secondary = entry.secondary, let text = entry.totalText(secondary) {
                            Text(verbatim: "\(secondary.title) \(text)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(WidgetPalette.ink2)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 8)
                WidgetCat(entry: entry, width: 46)
                    .offset(y: -8)
            }

            Rectangle()
                .fill(WidgetPalette.ink.opacity(0.1))
                .frame(height: 1)

            VStack(spacing: 10) {
                ForEach(entry.rows.prefix(5)) { row in
                    HStack(spacing: 10) {
                        if let icon = row.icon {
                            Image(uiImage: icon)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 24, height: 24)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else {
                            Text(row.monogram)
                                .font(.system(size: 13, weight: .heavy))
                                .foregroundStyle(row.tint == .ink ? WidgetPalette.card : .white)
                                .frame(width: 24, height: 24)
                                .background(WidgetPalette.tint(row.tint), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        Text(row.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(WidgetPalette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if row.failed {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(WidgetPalette.bad)
                        }
                        if let secondary = entry.secondary, let value = row.values[secondary] {
                            Text(secondary.format(value, revenueCurrency: row.currency))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(WidgetPalette.ink2)
                                .lineLimit(1)
                        }
                        Text(row.values[entry.primary].map { entry.primary.format($0, revenueCurrency: row.currency) } ?? "–")
                            .font(.system(size: 26, weight: .heavy).width(.compressed))
                            .foregroundStyle(WidgetPalette.ink)
                            .lineLimit(1)
                            .contentTransition(.numericText())
                    }
                }
            }

            Spacer(minLength: 0)

            HStack(alignment: .center) {
                Text(WidgetText.ago(entry.lastRefresh, now: entry.date))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WidgetPalette.ink2)
                Spacer()
                HStack(spacing: 8) {
                    Text("刷新")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(WidgetPalette.ink)
                    refresh
                }
            }
        }
    }
}

/// accessoryRectangular: three lines on the lock screen.
struct LockRectangularFace: View {
    var entry: TodayEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: "\(entry.primary.title) · \(WidgetText.ago(entry.lastRefresh, now: entry.date))").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(entry.totalText(entry.primary) ?? "–").font(.system(size: 20, weight: .heavy).width(.compressed))
            if let secondary = entry.secondary, let text = entry.totalText(secondary) {
                Text(verbatim: "\(secondary.title) \(text)").font(.system(size: 13)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// accessoryInline: one line above the clock.
struct LockInlineFace: View {
    var entry: TodayEntry

    var body: some View {
        let first = "\(entry.primary.title) \(entry.totalText(entry.primary) ?? "–")"
        let second = entry.secondary.flatMap { metric in entry.totalText(metric).map { " · " + $0 } } ?? ""
        Text(first + second)
    }
}
