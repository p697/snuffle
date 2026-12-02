import Foundation

/// The dashboards a project's page shows as chips, and how their names read on a phone.
public enum DashboardShelf {
    /// How many dashboards the chips start with.
    public static let starterCount = 5

    /// The dashboards to start with when the person has not chosen any: the project's home dashboard, the ones Snuffle
    /// already follows (the counting's, the charts brought over), then pinned ones the person opened most recently.
    public static func starters(_ list: [DashboardSummary], following: [DashboardRef]) -> [DashboardRef] {
        let followed = Set(following.map(\.id))
        let pinned = list.filter { $0.pinned && !$0.generated }.sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
        var seen = Set<Int>()
        let picked = list.filter(\.primary) + list.filter { followed.contains($0.id) } + pinned
        return Array(picked.filter { seen.insert($0.id).inserted }.prefix(starterCount)).map(\.ref)
    }

    /// A dashboard's name inside its project: "Acme Mobile📱" in Acme reads "Mobile📱". The project's name has to be a
    /// word of its own: "Acmes" stays.
    public static func name(_ dashboard: String, in project: String) -> String {
        let trimmed = dashboard.trimmingCharacters(in: .whitespaces)
        guard let last = project.last, trimmed.lowercased().hasPrefix(project.lowercased()) else { return trimmed }
        let tail = trimmed.dropFirst(project.count)
        guard let next = tail.first, next.unicodeScalars.allSatisfy(separators.contains) || (last.isASCII && !next.isASCII) else { return trimmed }
        let rest = String(tail).trimmingCharacters(in: separators)
        return rest.isEmpty ? trimmed : rest
    }

    /// Chart names without what every chart on the dashboard starts with ("iOS Next · 今日活跃用户" → "今日活跃用户"), by
    /// tile id; a name with nothing shared is left as it is. Needs three charts or more to tell a shared start.
    public static func tileNames(_ tiles: [InsightTile]) -> [Int: String] {
        let charts = tiles.filter { $0.kind != .text && !$0.name.isEmpty }
        let names = Dictionary(charts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        guard charts.count >= 3 else { return names }
        var shared = Array(charts[0].name)
        for tile in charts.dropFirst() {
            shared = Array(zip(shared, tile.name).prefix { $0 == $1 }.map(\.0))
            if shared.isEmpty { return names }
        }
        // Cut back to the last separator, so a shared first letter or half a word stays.
        guard let cut = shared.lastIndex(where: { $0.unicodeScalars.allSatisfy(separators.contains) }) else { return names }
        let prefix = String(shared[...cut])
        guard prefix.trimmingCharacters(in: separators).count >= 2 else { return names }
        return names.mapValues { name in
            let rest = String(name.dropFirst(prefix.count)).trimmingCharacters(in: separators)
            return rest.isEmpty ? name : rest
        }
    }

    /// What separates a shared start from the rest of a name.
    static let separators = CharacterSet(charactersIn: " ·•:：|｜-–—/>›»_,，")
}

/// A dashboard chart summed up in one row, for going through a large dashboard quickly: its latest number, what that
/// number is set against, the last few periods as small bars, or the parts of a whole.
public struct Glance: Hashable, Sendable {
    public var value: String?
    /// What the number is, and the one before it: "今天 · 昨天 523", "次日".
    public var note: String?
    /// The last periods, oldest first; the last is `value`'s.
    public var spark: [Double]
    /// Parts of a whole, largest first.
    public var parts: [InsightResult.NamedNumber]
    public var format: ValueFormat

    public init(value: String? = nil, note: String? = nil, spark: [Double] = [], parts: [InsightResult.NamedNumber] = [], format: ValueFormat = .number) {
        self.value = value
        self.note = note
        self.spark = spark
        self.parts = parts
        self.format = format
    }
}

extension InsightResult.Shape {
    /// How many periods a glance's small bars show.
    static let sparkLength = 14

    /// The chart in one row. `zone` is the project's, which its dates are counted in; `now` says which period is today.
    public func glance(zone: TimeZone, now: Date = Date()) -> Glance {
        switch self {
        case .numbers(let numbers, let format):
            guard let first = numbers.first else { return Glance() }
            let name = numbers.count > 1 ? first.name : nil
            let before = first.previous.map { String(localized: "之前 \(format.text($0))", bundle: .module) }
            return Glance(value: format.text(first.value), note: [name, before].compactMap { $0 }.joined(separator: " · ").nilIfEmpty, format: format)
        case .split(let parts, let format):
            let total = parts.reduce(0) { $0 + $1.value }
            return Glance(value: format.text(total), parts: parts, format: format)
        case .ranking(let items, let format):
            guard let first = items.first else { return Glance() }
            return Glance(value: format.text(first.value), note: first.name, format: format)
        case .chart(let chart):
            return chartGlance(chart, zone: zone, now: now)
        case .funnel(let funnel):
            guard let conversion = funnel.conversion else { return Glance() }
            return Glance(value: Format.percent(conversion), note: String(localized: "\(funnel.steps.count) 步转化", bundle: .module), format: .percent)
        case .retention(let retention):
            guard retention.mean.count > 1, let rate = retention.mean[1] else { return Glance() }
            return Glance(value: Format.percent(rate), note: Self.nextPeriod(retention.period), format: .percent)
        case .lifecycle(let lifecycle):
            let active = lifecycle.labels.indices.map { lifecycle.new[$0] + lifecycle.returning[$0] + lifecycle.resurrecting[$0] }
            guard let last = active.last else { return Glance() }
            return Glance(value: Format.decimal(last, digits: 0, compact: false), note: Self.period(lifecycle.labels.last, interval: lifecycle.interval, zone: zone, now: now), spark: Array(active.suffix(Self.sparkLength)))
        case .table(let columns, let rows):
            // One cell is a number; more is a table, which only says how long it is.
            if rows.count == 1, columns.count == 1 { return Glance(value: rows[0][0]) }
            return Glance(note: String(localized: "\(rows.count) 行", bundle: .module))
        case .paths, .empty:
            return Glance()
        }
    }

    private func chartGlance(_ chart: InsightResult.Chart, zone: TimeZone, now: Date) -> Glance {
        let format = chart.format
        guard let first = chart.series.first, !first.values.isEmpty else { return Glance(format: format) }
        let stacked = chart.isStacked
        let values = chart.totals
        let parts = stacked && !chart.percentStack
            ? chart.series.map { InsightResult.NamedNumber(name: $0.name, value: $0.values.last ?? 0) }.filter { $0.value != 0 }.sorted { $0.value > $1.value }
            : []
        guard case .dates(let interval) = chart.axis else {
            // Categories: the largest one.
            let best = zip(chart.labels, values).max { $0.1 < $1.1 }
            return Glance(value: best.map { format.text($0.1) }, note: best?.0, format: format)
        }
        let latest = Self.period(chart.labels.last, interval: interval, zone: zone, now: now)
        let before = values.count > 1
            ? Self.period(chart.labels.dropLast().last, interval: interval, zone: zone, now: now).map { "\($0) \(format.text(values[values.count - 2]))" }
            : nil
        return Glance(
            value: chart.percentStack ? nil : format.text(values[values.count - 1]),
            note: [chart.leadSeries, latest, before].compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
            spark: chart.percentStack ? [] : Array(values.suffix(Self.sparkLength)),
            parts: parts,
            format: format
        )
    }

    /// The period a date label stands for, said relative to today when it is today or just before: "今天", "昨天", "这周",
    /// "上个月"; otherwise the date.
    static func period(_ label: String?, interval: String, zone: TimeZone, now: Date) -> String? {
        guard let label, let date = InsightResult.day(label), let today = today(zone: zone, now: now), let days = daysAgo(label, zone: zone, now: now) else { return label }
        let utc = Self.utc
        switch interval {
        case "day":
            if days == 0 { return String(localized: "今天", bundle: .module) }
            if days == 1 { return String(localized: "昨天", bundle: .module) }
        case "week":
            if (0..<7).contains(days) { return String(localized: "这周", bundle: .module) }
            if (7..<14).contains(days) { return String(localized: "上周", bundle: .module) }
        case "month":
            let monthsAgo = (utc.component(.year, from: today) - utc.component(.year, from: date)) * 12 + utc.component(.month, from: today) - utc.component(.month, from: date)
            if monthsAgo == 0 { return String(localized: "这个月", bundle: .module) }
            if monthsAgo == 1 { return String(localized: "上个月", bundle: .module) }
        default:
            break
        }
        return Format.period(date, interval: interval)
    }

    /// Today as the chart's labels write dates: the project's date, as UTC.
    private static func today(zone: TimeZone, now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return utc.date(from: calendar.dateComponents([.year, .month, .day], from: now))
    }

    /// How many days before today (in `zone`) a date label is; nil for a label that is not a date.
    static func daysAgo(_ label: String, zone: TimeZone, now: Date) -> Int? {
        guard let date = InsightResult.day(label), let today = today(zone: zone, now: now) else { return nil }
        return Int((today.timeIntervalSince(utc.startOfDay(for: date)) / 86_400).rounded())
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Retention's first period after the start: "次日", "次周", "次月".
    static func nextPeriod(_ period: String) -> String {
        switch period.lowercased() {
        case "hour": String(localized: "下一小时", bundle: .module)
        case "week": String(localized: "次周", bundle: .module)
        case "month": String(localized: "次月", bundle: .module)
        default: String(localized: "次日", bundle: .module)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
