import Foundation

/// Turns what a tool read (live or demo) into the JSON the model reads and the short line the person sees. Numbers
/// the model may quote are written exactly once, already rounded; people over several days are never added up.
enum AskOutput {
    // MARK: What was counted

    /// What a metric counts in this project, for the model: the unit, the events, the surfaces and conditions, the
    /// days' time zone.
    static func definition(_ measure: AskMeasure, project: Project, platform: String?) -> String {
        let settings = project.metrics
        let unit = settings.unit == .install ? "installations (distinct_id)" : "people (person_id)"
        let surfaces = surfaceText(settings) + conditionText(settings)
        let unrestricted = platform == nil && !measure.filters.contains { $0.property == "$lib" }
            && !(measure.groupsOnly && measure.groups.contains { $0.sdk != nil })
        let senders = unrestricted ? ", across reporting SDKs" : ""
        var text: String
        switch measure.metric {
        case .activeUsers:
            let activity = settings.activityEvent.map { "sent \(quoted($0))" } ?? "sent any event"
            text = "distinct \(unit) who \(activity) \(surfaces)"
        case .newUsers:
            switch settings.newUsers {
            case .event(let name):
                text = "distinct people (person_id) on \(quoted(name)) events\(senders)"
            case .firstSeen:
                let lookback = settings.since.map { "counted from \(AskDay($0, in: zone(project)))" }
                    ?? "nothing counted in the \(PostHogQueries.firstSeenLookbackDays) days before"
                let activity = settings.activityEvent.map { "sending \(quoted($0))" } ?? "sending any event"
                text = "\(unit) seen for the first time (\(lookback)), \(activity) \(surfaces)"
            }
        case .pageviews:
            text = "visits: distinct PostHog sessions (a new one after 30 idle minutes), plus each $pageview or $screen event sent without a session, \(surfaces); a day's visits are its own, so a visit across midnight counts on both days"
        case .event:
            let name = quoted(measure.event ?? "")
            text = measure.people ? "distinct people (person_id) on \(name) events\(senders)" : "number of \(name) events\(senders)"
        case .revenue, .orders:
            guard case .posthogEvent(let event, let property) = settings.revenue else { return "" }
            text = measure.metric == .revenue
                ? "sum of the \(quoted(property)) property of \(quoted(event)) events, in the amounts the events carry"
                : "number of \(quoted(event)) events"
        }
        if let filters = filterText(measure.filters) {
            text += "; \(filters)"
            if unrestricted { text += "; these conditions describe event fields, with no SDK filter" }
        }
        if measure.comparesSharedAndNativeSDKs, let platform, platform.hasPrefix("app:"), AskQueries.systems(platform, settings: settings) != nil {
            text += "; \(platformScope(platform, in: project))"
        } else if let platform {
            text += "; \(platformText(platform, settings: settings))"
        } else if measure.comparesSharedAndNativeSDKs {
            text += "; no additional sender filter, including shared SDKs across systems"
        }
        if !measure.groups.isEmpty {
            if measure.metric == .newUsers, case .firstSeen = settings.newUsers { text += "; group on the original first event" }
            text += measure.groupsOnly ? "; total covers the union of named groups" : "; total includes missing and unmatched values"
        }
        let scope = measure.metric == .revenue ? ". \(AskSales.eventBasis)" : ""
        return text + "; days in \(zone(project).identifier)" + scope
    }

    /// What keeping to `platform` keeps: a surface's events, or for "ios" and "android" what the apps sent from it.
    static func platformText(_ platform: String, settings: MetricSettings) -> String {
        AskQueries.systems(platform, settings: settings) == nil
            ? "only events whose platform is \(quoted(platform))"
            : "only events an app SDK sent from \(quoted(platform)) (any of its apps; no web)"
    }

    static func surfaceText(_ settings: MetricSettings) -> String {
        guard let surfaces = settings.surfaces else { return "on every surface but website visitors" }
        let counted = surfaces.counted.map(\.id)
        let left = surfaces.filter { !$0.counted }.map(\.id)
        if left.isEmpty { return "on every surface" }
        if counted.isEmpty { return "on no surface (all are left out)" }
        return "on the counted surfaces \(counted.joined(separator: ", ")) (left out: \(left.joined(separator: ", ")))"
    }

    static func conditionText(_ settings: MetricSettings) -> String {
        settings.conditions.isEmpty ? "" : ", where " + settings.conditions.joined(separator: " and ")
    }

    static func quoted(_ text: String) -> String { "'\(text)'" }

    static func zone(_ project: Project) -> TimeZone {
        project.posthog.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current
    }

    /// A platform as the card names it: a surface's title, or the value of the project's own platform property.
    static func platformName(_ value: String, in project: Project) -> String {
        if let surface = project.metrics.surfaces?[id: value] { return surface.title }
        if project.metrics.platformProperty != nil { return value }
        switch value {
        case "ios": return "iOS"
        case "android": return "Android"
        case "web": return String(localized: "网页", bundle: .module)
        case "other": return String(localized: "其他来源", bundle: .module)
        default: return value
        }
    }

    /// The one platform a call reads, for a chart's legend; nil for every platform, or for entry and return on two.
    static func side(_ arguments: JSONValue, in project: Project) -> String? {
        let named = Set(AskProjection.platformArguments.compactMap { arguments[$0]?.text })
        guard named.count == 1, let value = named.first else { return nil }
        switch value {
        case "app:ios": return "iOS"
        case "app:android": return "Android"
        default: return platformName(value, in: project)
        }
    }

    /// A platform as a definition names it: "ios" or "android" that no surface is named after reads every app on that
    /// system, which the bare name leaves open (the website on a phone sends the same system).
    static func platformScope(_ value: String, in project: Project) -> String {
        if value == "app:mobile" { return "iPhone, iPad and Android apps across SDKs" }
        if value == "app:ios" { return "iOS and iPadOS apps across SDKs" }
        if value == "app:android" { return "Android apps across SDKs" }
        let name = platformName(value, in: project)
        return AskQueries.systems(value, settings: project.metrics) == nil ? name : "\(name) (any of its apps on \(name), not the website)"
    }

    /// The names the card gives the platforms in `values` where they differ from the value, so the model can call
    /// them that.
    static func platformLabels(_ values: [String], project: Project) -> AskJSON? {
        let fields = values.compactMap { value -> AskJSON.Field? in
            let name = platformName(value, in: project)
            return name == value ? nil : AskJSON.Field(key: value, value: .string(name))
        }
        return fields.isEmpty ? nil : .object(fields)
    }

    /// The same unit and precision for a result, its step and its chart. A PostHog event may have no
    /// configured currency. Its amounts remain decimals without a made-up dollar sign.
    private struct Scale {
        let revenue: Bool
        let currency: String?
        var unit: AskVisual.Unit? { revenue && currency == nil ? .amount : nil }

        init(_ measure: AskMeasure, _ project: Project) {
            revenue = measure.metric == .revenue
            currency = revenue ? project.askRevenueCurrency : nil
        }

        func value(_ number: Double, average: Bool = false) -> AskJSON {
            .number(number, digits: revenue ? currency.map(Format.moneyDigits) ?? 2 : average ? 1 : 0)
        }

        /// Use the displayed precision so e.g. cent-sized offsets cancelling to zero cannot yield a huge contribution.
        func difference(_ current: Double, _ previous: Double) -> Double {
            revenue ? AskSales.difference(current, previous, currency: currency) : current - previous
        }

        func shown(_ number: Double) -> String {
            guard revenue else { return Format.number(Int(number.rounded())) }
            return currency.map { Format.money(number, currency: $0) } ?? Format.decimal(number)
        }
    }

    static func header(_ project: Project, _ measure: AskMeasure, breakdown: AskBreakdown, platform: String?) -> [AskJSON.Field] {
        var fields = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "metric", value: .string(measure.metric.rawValue))
        ]
        if measure.metric == .revenue {
            fields.append(AskJSON.Field(key: "currency", value: project.askRevenueCurrency.map(AskJSON.string) ?? .null))
        }
        if let event = measure.event {
            fields.append(AskJSON.Field(key: "event", value: .string(event)))
            fields.append(AskJSON.Field(key: "count", value: .string(measure.people ? "people" : "times")))
            if measure.metric == .event, AskSales.paymentSignal(event, in: project) {
                fields.append(.init(key: "paymentScope", value: .string("Reported events only. A sender does not identify who collected the payment.")))
            }
        }
        fields.append(AskJSON.Field(key: "definition", value: .string(definition(measure, project: project, platform: platform))))
        if let sender = platform ?? (measure.comparesSharedAndNativeSDKs ? "app:all" : nil) {
            fields.append(AskJSON.Field(key: "platform", value: .string(sender)))
        }
        if platform == nil, measure.filters.contains(where: { $0.property == "$app_version" }),
           !measure.filters.contains(where: { $0.property == "$lib" }) {
            fields.append(.init(key: "versionScope", value: .string("All senders with this version. A version string alone cannot isolate a platform or SDK.")))
        }
        if project.metrics.platformProperty == nil, platform != nil || breakdown == .platform {
            let event: String? = switch measure.metric {
            case .newUsers: if case .event(let name) = project.metrics.newUsers { name } else { nil }
            case .event: measure.event
            case .orders, .revenue: if case .posthogEvent(let name, _) = project.metrics.revenue { name } else { nil }
            case .activeUsers, .pageviews: nil
            }
            if let event, breakdown != .appVersion, measure.groups.isEmpty,
               !measure.filters.contains(where: \.sender) {
                fields.append(.init(key: "platformScope", value: .string("Reporting surface for \(quoted(event)). Even zero here cannot rule out outcomes attributed to this surface by other senders.")))
            }
        }
        return fields
    }

    /// What a result is split by: "breakdown", and for an event property the property.
    static func breakdownFields(_ breakdown: AskBreakdown, measure: AskMeasure) -> [AskJSON.Field] {
        var fields = [AskJSON.Field(key: "breakdown", value: .string(breakdown.rawValue))]
            + (breakdown == .property ? [AskJSON.Field(key: "property", value: .string(measure.property ?? ""))] : [])
        if !measure.groups.isEmpty {
            fields.append(AskJSON.Field(key: "groups", value: .array(measure.groups.map { group in
                .obj(["label": .string(group.label), "values": .array(group.values.map(AskJSON.string)), "sdk": group.sdk.map(AskJSON.string)])
            })))
            fields.append(AskJSON.Field(key: "totalScope", value: .string(measure.groupsOnly ? "selected" : "all")))
        }
        return fields
    }

    static func spanFields(_ span: AskSpan) -> [AskJSON.Field] {
        var fields = [AskJSON.Field(key: "from", value: .string(span.first.description)), AskJSON.Field(key: "to", value: .string(span.last.description))]
        if let partial = span.partialDay { fields.append(AskJSON.Field(key: "partialDay", value: .string(partial.description))) }
        return fields
    }

    // MARK: metric_daily

    /// Each day's count, and per breakdown value when split: `total` holds each day's count over every value
    /// (people counted once), `values` each value's.
    struct Daily: Sendable {
        var total: [AskDay: Double] = [:]
        var values: [String: [AskDay: Double]] = [:]
    }

    /// Summarize exactly two event cohorts. Both columns use the same complete days. Ties
    /// and multiple changes of leader must never be described as a unique crossover.
    static func comparedDays(_ read: Daily, groups: [AskGroup], whole: [AskDay]) -> AskJSON? {
        guard groups.count == 2, (3...92).contains(whole.count), let last = whole.last else { return nil }
        let left = read.values[groups[0].label] ?? [:], right = read.values[groups[1].label] ?? [:]
        func values(_ day: AskDay) -> (Double, Double) { (left[day] ?? 0, right[day] ?? 0) }
        func row(_ day: AskDay) -> AskJSON {
            let (a, b) = values(day)
            return [.string(day.description), .int(Int(a)), .int(Int(b))]
        }
        // The endpoints and a change of leader do not establish a steady trend.
        struct Direction {
            var prior: Double?
            var rose = false, fell = false
            var mixed: Bool { rose && fell }

            mutating func add(_ value: Double) {
                if let prior {
                    if value > prior { rose = true }
                    if value < prior { fell = true }
                }
                prior = value
            }
        }
        var first = Direction(), second = Direction()
        var changes: [AskDay] = []
        var previous: Bool?
        for date in whole {
            let (a, b) = values(date)
            guard a >= 0, b >= 0, Int(exactly: a) != nil, Int(exactly: b) != nil else { return nil }
            first.add(a)
            second.add(b)
            guard a != b else { continue }
            let leads = a > b
            if let previous, previous != leads { changes.append(date) }
            previous = leads
        }
        return .obj(["lastComplete": row(last),
                     "leadChanged": changes.count == 1 ? changes.first.map(row) : nil,
                     "mixedDirection": first.mixed || second.mixed ? .bool(true) : nil])
    }

    static func daily(_ read: Daily, measure: AskMeasure, project: Project, span: AskSpan, breakdown: AskBreakdown, platform: String?, query: String?) -> AskOutcome {
        let zone = zone(project)
        let days = span.dayList(in: zone)
        // Keep requested groups in order, including groups with no events. Other splits rank by volume.
        let names: [String]
        if measure.groups.isEmpty {
            let totals = read.values.mapValues { $0.values.reduce(0, +) }
            let ranked = totals.keys.filter { $0 != AskQueries.other }
                .sorted { (totals[$0]!, $1) > (totals[$1]!, $0) }
            names = Array(ranked.prefix(AskQueries.dailyTop))
                + (measure.isAdditive && totals[AskQueries.other] != nil ? [AskQueries.other] : [])
        } else {
            names = measure.groups.map(\.label) + [AskQueries.missing, AskQueries.other].filter { read.values[$0] != nil }
        }
        let scale = Scale(measure, project)
        var fields = header(project, measure, breakdown: breakdown, platform: platform)
        fields.append(AskJSON.Field(key: "timeZone", value: .string(zone.identifier)))
        fields += spanFields(span)
        let rows: [AskJSON]
        if breakdown == .none {
            fields.append(AskJSON.Field(key: "columns", value: ["day", .string(measure.metric.rawValue)]))
            rows = days.map { day in [.string(day.description), scale.value(read.total[day] ?? 0)] }
        } else {
            fields += breakdownFields(breakdown, measure: measure)
            if breakdown == .platform, let labels = platformLabels(names, project: project) {
                fields.append(AskJSON.Field(key: "labels", value: labels))
            }
            fields.append(AskJSON.Field(key: "columns", value: .array((["day", "total"] + names).map { .string($0) })))
            rows = days.map { day in
                .array([.string(day.description), scale.value(read.total[day] ?? 0)] + names.map { scale.value(read.values[$0]?[day] ?? 0) })
            }
        }
        fields.append(AskJSON.Field(key: "rows", value: .array(rows)))
        if breakdown != .none, !measure.isAdditive {
            if names.count < read.values.count { fields.append(AskJSON.Field(key: "more", value: .bool(true))) }
            fields.append(AskJSON.Field(key: "note", value: "A day's total counts each person once; the values can add up to more."))
        }
        // Whole days only: today is not over.
        let whole = days.filter { $0 != span.partialDay }.map { (day: $0, value: read.total[$0] ?? 0) }
        var summary: [AskJSON.Field] = []
        if breakdown != .none { summary.append(AskJSON.Field(key: "series", value: "total")) }
        if measure.isAdditive, span.anchorDay == nil {
            summary.append(AskJSON.Field(key: "sum", value: scale.value(days.reduce(0) { $0 + (read.total[$1] ?? 0) })))
        }
        var comparisonDetail: String?
        if let anchor = span.anchorDay {
            // AskSpan centers the read on the anchor. Keep it visible in the trend but out of both means.
            let count = whole.count / 2
            func side(_ days: ArraySlice<(day: AskDay, value: Double)>) -> (mean: Double, period: AskJSON) {
                let mean = days.reduce(0) { $0 + $1.value } / Double(count)
                return (mean, .obj([
                    "from": .string(days.first!.day.description), "to": .string(days.last!.day.description),
                    "days": .int(count), "averageWholeDay": scale.value(mean, average: true)
                ]))
            }
            let before = side(whole.prefix(count)), after = side(whole.suffix(count))
            summary.append(.init(key: "comparison", value: .obj([
                "excludedDay": .string(anchor.description), "before": before.period, "after": after.period,
                "delta": scale.value(scale.difference(after.mean, before.mean), average: true),
                "changePercent": .change(after.mean, from: before.mean)
            ])))
            func shown(_ mean: Double) -> String {
                scale.revenue ? scale.shown(mean) : Format.decimal(mean, digits: 1)
            }
            let comparison = "\(shown(before.mean)) → \(shown(after.mean))"
            comparisonDetail = String(localized: "日均 \(comparison)", bundle: .module)
        } else if let high = whole.max(by: { $0.value < $1.value }), let low = whole.min(by: { $0.value < $1.value }) {
            func statistic(_ value: Double) -> AskJSON {
                scale.value(value, average: true)
            }
            let average = whole.reduce(0) { $0 + $1.value } / Double(whole.count)
            if (whole.count > 7 || span.partialDay != nil), let first = whole.first, let last = whole.last {
                summary.append(.init(key: "wholeDays", value: .obj([
                    "from": .string(first.day.description), "to": .string(last.day.description), "days": .int(whole.count)
                ])))
            }
            if !measure.groups.isEmpty {
                let groups = measure.groups.map { group -> AskJSON in
                    let sum = whole.reduce(0.0) { $0 + (read.values[group.label]?[$1.day] ?? 0) }
                    return .obj(["label": .string(group.label), "averageWholeDay": statistic(sum / Double(whole.count))])
                }
                summary.append(AskJSON.Field(key: "groups", value: .array(groups)))
                if measure.metric != .revenue,
                   let pair = comparedDays(read, groups: measure.groups, whole: whole.map(\.day)) {
                    summary.append(.init(key: "dayAndTwoGroups", value: pair))
                }
            }
            if whole.count > 7 {
                let sorted = whole.map(\.value).sorted()
                let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
                let recent = whole.suffix(7).reduce(0) { $0 + $1.value } / 7
                summary.append(AskJSON.Field(key: "medianWholeDay", value: statistic(median)))
                summary.append(AskJSON.Field(key: "last7WholeDaysAverage", value: statistic(recent)))
                if measure.metric == .activeUsers, breakdown == .none, whole.count.isMultiple(of: 7) {
                    // The rows are consecutive project dates. Full weeks give every day equal
                    // weight. Use civil dates, never elapsed hours across timezone changes.
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.timeZone = .gmt
                    let first = calendar.component(.weekday, from: whole[0].day.start(in: .gmt)) - 1
                    var work = 0.0, rest = 0.0
                    for (offset, row) in whole.enumerated() {
                        let day = (first + offset) % 7
                        if day == 0 || day == 6 { rest += row.value } else { work += row.value }
                    }
                    let weeks = Double(whole.count / 7)
                    summary.append(.init(key: "monToFriAverage", value: statistic(work / (5 * weeks))))
                    summary.append(.init(key: "satSunAverage", value: statistic(rest / (2 * weeks))))
                }
            }
            summary += [
                AskJSON.Field(key: "averageWholeDay", value: statistic(average)),
                AskJSON.Field(key: "highest", value: [.string(high.day.description), scale.value(high.value)]),
                AskJSON.Field(key: "lowest", value: [.string(low.day.description), scale.value(low.value)])
            ]
        }
        if !summary.isEmpty { fields.append(AskJSON.Field(key: "summary", value: .object(summary))) }

        let detail: String
        if let comparisonDetail {
            detail = comparisonDetail
        } else if breakdown == .none || names.isEmpty {
            if measure.isAdditive {
                detail = String(localized: "共 \(scale.shown(days.reduce(0) { $0 + (read.total[$1] ?? 0) }))", bundle: .module)
            } else {
                let average = whole.isEmpty ? (read.total[days.last!] ?? 0) : whole.reduce(0) { $0 + $1.value } / Double(whole.count)
                detail = String(localized: "日均 \(scale.shown(average))", bundle: .module)
            }
        } else {
            detail = names.filter { $0 != AskQueries.other && $0 != AskQueries.missing }.prefix(3).map { name in
                let label = breakdown == .platform ? platformName(name, in: project) : name
                let values = read.values[name] ?? [:]
                if measure.isAdditive { return "\(label) \(scale.shown(values.values.reduce(0, +)))" }
                let complete = whole.isEmpty ? days : whole.map(\.day)
                let sum = complete.reduce(0.0) { $0 + (values[$1] ?? 0) }
                return "\(label) \(Format.decimal(sum / Double(complete.count), digits: 1))"
            }.joined(separator: " · ")
        }
        let trend = AskVisual.trend(days.map { AskVisual.Point(label: $0.description, value: read.total[$0] ?? 0) },
                                    money: scale.currency != nil, currency: scale.currency, unit: scale.unit, partialLast: span.partialDay == days.last)
        return AskOutcome(json: .object(fields), detail: detail, source: .posthog, query: query, visual: trend)
    }

    // MARK: metric_window

    struct Window: Sendable {
        var current: Double
        var previous: Double
        /// Breakdown values, ranked before the query was limited.
        typealias Row = (value: String, current: Double, previous: Double)
        var rows: [Row] = []
        /// Event occurrences beside distinct people. The empty key is the independent overall aggregate.
        var eventCounts: [String: (current: Int, previous: Int)] = [:]
        /// More values than `rows` holds.
        var more = false

        /// Compare exactly the integer cells sent to the model, including any (none) and (other) rows.
        /// With a truncated ranking the absence of a visible (none) row does not imply zero.
        var groupCheck: AskJSON? {
            guard rows.count <= AskQueries.windowTop else { return nil }
            let missing = rows.first { $0.value == AskQueries.missing }
            func period(total: Double, value: (Row) -> Double) -> AskJSON {
                let sum = rows.reduce(0.0) { $0 + value($1).rounded() }
                return .obj([
                    "shownSum": .number(sum, digits: 0),
                    "minusTotal": .number(sum - total.rounded(), digits: 0),
                    "missing": missing.map { .number(value($0), digits: 0) } ?? (more ? .null : 0)
                ])
            }
            return .obj([
                "truncated": .bool(more),
                "current": period(total: current) { $0.current },
                "previous": period(total: previous) { $0.previous }
            ])
        }

        /// All groups fit inside one query. Restore requested groups with no matching events, then use the
        /// same ranking as HogQL. Demo supplies its complete set here before limiting too.
        mutating func rank(_ measure: AskMeasure) {
            for group in measure.groups where !rows.contains(where: { $0.value == group.label }) {
                rows.append((group.label, 0, 0))
                if measure.includesEventCounts { eventCounts[group.label] = (0, 0) }
            }
            let counts = eventCounts
            func key(_ row: Row) -> (Int, Int, Double, Double, Double) {
                let score = measure.order.score(current: row.current, previous: row.previous, events: counts[row.value]?.current ?? 0)
                let known = measure.order == .current || ![AskQueries.missing, AskQueries.other].contains(row.value)
                return (score.isFinite ? 1 : 0, known ? 1 : 0, score, row.current, row.previous)
            }
            rows.sort { lhs, rhs in
                let a = key(lhs), b = key(rhs)
                return a == b ? lhs.value < rhs.value : a > b
            }
            if rows.count > AskQueries.windowTop {
                more = true
                rows.removeLast(rows.count - AskQueries.windowTop)
            }
        }
    }

    static func window(_ read: Window, measure: AskMeasure, project: Project, window: AskWindow, pair: AskWindowPair, breakdown: AskBreakdown, platform: String?, now: Date, query: String?) -> AskOutcome {
        let zone = zone(project)
        func describe(_ span: AskSpan, until: Date?) -> AskJSON {
            var fields = [
                AskJSON.Field(key: "from", value: .string(span.first.description)),
                AskJSON.Field(key: "to", value: .string(span.last.description)),
                AskJSON.Field(key: "days", value: .int(span.days))
            ]
            if let until { fields.append(AskJSON.Field(key: "until", value: .string(time(until, in: zone)))) }
            if let partial = span.partialDay, until == nil { fields.append(AskJSON.Field(key: "partialDay", value: .string(partial.description))) }
            return .object(fields)
        }
        let scale = Scale(measure, project)
        var fields = header(project, measure, breakdown: breakdown, platform: platform)
        fields.append(AskJSON.Field(key: "window", value: .string(window.rawValue)))
        fields.append(AskJSON.Field(key: "current", value: describe(pair.current, until: pair.sameTime ? pair.current.end : nil)))
        fields.append(AskJSON.Field(key: "previous", value: describe(pair.previous, until: pair.sameTime ? pair.previous.end : nil)))
        let counts = read.eventCounts[""]
        let order = measure.order
        let compareDelta = order == .increase || order == .decrease
        let net = scale.difference(read.current, read.previous)
        func ratio(_ value: Double?, _ base: Double) -> Double? { base > 0 ? value.map { $0 / base } : nil }
        func perPerson(_ events: Int?, _ people: Double) -> Double? { ratio(events.map(Double.init), people) }
        func chartValues(_ row: Window.Row) -> (current: Double?, previous: Double?) {
            let events = read.eventCounts[row.value]
            switch order {
            case .events: return (events.map { Double($0.current) }, events.map { Double($0.previous) })
            case .perPerson: return (perPerson(events?.current, row.current), perPerson(events?.previous, row.previous))
            case .share: return (ratio(row.current, read.current).map { $0 * 100 }, ratio(row.previous, read.previous).map { $0 * 100 })
            default: return (row.current, row.previous)
            }
        }
        fields.append(AskJSON.Field(key: "total", value: .obj([
            "current": scale.value(read.current), "previous": scale.value(read.previous),
            "changePercent": AskJSON.change(read.current, from: read.previous),
            "delta": compareDelta ? scale.value(net) : nil,
            "currentEvents": counts.map { .int($0.current) }, "previousEvents": counts.map { .int($0.previous) }
        ])))
        if breakdown != .none {
            fields += breakdownFields(breakdown, measure: measure)
            if breakdown == .platform, let labels = platformLabels(read.rows.map(\.value), project: project) {
                fields.append(AskJSON.Field(key: "labels", value: labels))
            }
            var columns = [measure.property ?? breakdown.rawValue, "current", "previous", "changePercent"]
            let withCounts = read.eventCounts[""] != nil
            if withCounts { columns += ["currentEvents", "previousEvents"] }
            if order != .current { fields.append(AskJSON.Field(key: "orderBy", value: .string(order.rawValue))) }
            if order == .share { columns += ["currentSharePercent", "previousSharePercent"] }
            if order == .perPerson { columns += ["currentPerPerson", "previousPerPerson"] }
            if compareDelta { columns += measure.isAdditive ? ["delta", "contributionPercent"] : ["delta"] }
            fields.append(AskJSON.Field(key: "columns", value: .array(columns.map(AskJSON.string))))
            fields.append(AskJSON.Field(key: "rows", value: .array(read.rows.map { row in
                var cells: [AskJSON] = [.string(row.value), scale.value(row.current), scale.value(row.previous), AskJSON.change(row.current, from: row.previous) ?? .null]
                if withCounts {
                    cells += [read.eventCounts[row.value].map { .int($0.current) } ?? .null, read.eventCounts[row.value].map { .int($0.previous) } ?? .null]
                }
                if order == .share || order == .perPerson {
                    let values = chartValues(row)
                    let digits = order == .share ? 1 : 2
                    cells += [values.current, values.previous].map { value in value.map { .number($0, digits: digits) } ?? .null }
                }
                if compareDelta {
                    let delta = scale.difference(row.current, row.previous)
                    cells.append(scale.value(delta))
                    if measure.isAdditive { cells.append(net == 0 ? .null : .percent(delta / net)) }
                }
                return .array(cells)
            })))
            if read.more { fields.append(AskJSON.Field(key: "more", value: .bool(true))) }
            if compareDelta && measure.isAdditive {
                fields.append(AskJSON.Field(key: "basis", value: "contributionPercent = delta / total.delta; offsets allow negatives or over 100%."))
            }
        }
        if !measure.isAdditive {
            var note = "Distinct across the whole window. For a daily average use metric_daily; whole_days selects a trailing window."
            if breakdown != .none, let check = read.groupCheck {
                fields.append(.init(key: "groupCheck", value: check))
                if measure.metric == .newUsers, case .firstSeen = project.metrics.newUsers {
                    note = "Each ID belongs to the group of its first event. Use the independent total."
                } else {
                    note = "Each ID counts once per group and once in total. Groups can overlap. Equality here does not make them additive in general."
                    note += read.more ? " Omitted groups can hide overlap. The gap is for shown rows only." : " Excess counts extra group memberships, not unique IDs."
                }
                if read.more { note += " A null missing count is unknown." }
            }
            fields.append(AskJSON.Field(key: "note", value: .string(note)))
        }
        let detail: String
        if breakdown == .none {
            let current = scale.shown(read.current), previous = scale.shown(read.previous)
            switch window {
            case .today: detail = String(localized: "\(current)，昨天此时 \(previous)", bundle: .module)
            case .yesterday: detail = String(localized: "\(current)，前一天 \(previous)", bundle: .module)
            case .thisMonth: detail = String(localized: "\(current)，上月同期 \(previous)", bundle: .module)
            case .lastMonth: detail = String(localized: "\(current)，前一个月 \(previous)", bundle: .module)
            default: detail = String(localized: "\(current)，上 \(pair.previous.days) 天 \(previous)", bundle: .module)
            }
        } else {
            detail = read.rows.filter { $0.value != AskQueries.other && $0.value != AskQueries.missing }.prefix(3).compactMap { row -> String? in
                let label = breakdown == .platform ? platformName(row.value, in: project) : row.value
                guard let value = chartValues(row).current else { return nil }
                let text = switch order {
                case .share: Format.percent(value / 100)
                case .perPerson: Format.decimal(value)
                default: scale.shown(value)
                }
                return "\(label) \(text)"
            }.joined(separator: " · ")
        }
        let points = read.rows.compactMap { row -> AskVisual.Point? in
            guard row.value != AskQueries.other, row.value != AskQueries.missing else { return nil }
            let values = chartValues(row)
            guard let value = values.current else { return nil }
            let label = breakdown == .platform ? platformName(row.value, in: project) : breakdown == .country ? Format.place(row.value) ?? row.value : row.value
            return AskVisual.Point(label: label, value: value, previous: values.previous)
        }
        let currency = order == .share ? nil : scale.currency
        let unit: AskVisual.Unit? = order == .share ? .percent : order == .perPerson ? .amount : scale.unit
        let bars = breakdown == .none ? nil : AskVisual.bars(points, money: currency != nil, currency: currency, unit: unit)
        return AskOutcome(json: .object(fields), detail: detail.isEmpty ? nil : detail, source: .posthog, query: query, visual: bars)
    }

    /// "16:05" in the project's zone: up to when today (and yesterday) were read.
    static func time(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    // MARK: events

    static func events(_ rows: [(name: String, people: Int, times: Int)], _ arguments: EventsTool.Arguments, project: Project, span: AskSpan, query: String?) -> AskOutcome {
        var scope = arguments.platform.map { platformText($0, settings: project.metrics) } ?? "from any surface"
        if !arguments.search.isEmpty { scope += "; only names containing " + arguments.search.map(quoted).joined(separator: " or ") + ", case ignored" }
        var fields = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("every event the project received, \(scope); distinct person_id per event, ranked by people. Rows can overlap. No version filter. Excludes PostHog bookkeeping events. Days in \(zone(project).identifier)"))
        ]
        fields += spanFields(span)
        fields.append(AskJSON.Field(key: "columns", value: ["event", "people", "times"]))
        fields.append(AskJSON.Field(key: "rows", value: .array(rows.map { [.string($0.name), .int($0.people), .int($0.times)] })))
        if rows.isEmpty, arguments.platform != nil, project.metrics.platformProperty == nil {
            fields.append(.init(key: "senderScope", value: .string("No match on this sender. For outcomes search names across all senders and check event_properties for origin.")))
        }
        if rows.count >= AskQueries.eventsLimit {
            fields.append(AskJSON.Field(key: "more", value: .bool(true)))
            if arguments.search.isEmpty { fields.append(AskJSON.Field(key: "note", value: "Smaller events are past these: search by words in a name to find one.")) }
        }
        // Where the model meets an event name is where it guesses what the event means.
        if !rows.isEmpty, !project.links(.github).isEmpty {
            fields.append(AskJSON.Field(key: "meaning", value: "A name says less than the code: code with an event's name shows where it is sent and what it means."))
        }
        // The ranking the answer shows instead of reciting it: people per event, most first.
        let bars = AskVisual.bars(rows.map { AskVisual.Point(label: $0.name, value: Double($0.people)) }, money: false)
        return AskOutcome(json: .object(fields), detail: String(localized: "\(rows.count) 个事件", bundle: .module), source: .posthog, query: query, visual: bars)
    }

    // MARK: retention

    /// Weekly: each cohort's size and how many came back each later week (index 1 on), by cohort week start. By day:
    /// each cohort's people whose day N is over and how many of them came back on it (day 0: the cohort's size).
    struct Retention: Sendable {
        var cohorts: [AskDay: [Int: Int]] = [:]
        var days: [AskDay: [Int: (eligible: Int, back: Int)]] = [:]
    }

    /// The observation days the answer can select, a subset of what the query reads.
    static let retentionShown = [1, 3, 7, 14, 30]

    static func retention(_ read: Retention, _ arguments: RetentionTool.Arguments, project: Project, span: AskSpan,
                          clock: ProjectClock, mondays: Bool, query: String?) -> AskOutcome {
        let settings = project.metrics
        let who = settings.unit == .install ? "installations (distinct_id)" : "people (person_id)"
        func describe(_ event: String?, fallback: String, filters: [AskFilter], platform: String?) -> String {
            var text = event.map(quoted) ?? fallback
            if let filter = filterText(filters) { text += "; " + filter }
            if let platform { text += "; sender: " + platformScope(platform, in: project) }
            return text
        }
        let entry = describe(arguments.entryEvent(settings), fallback: "first seen \(who)", filters: arguments.startFilters, platform: arguments.entrySurface)
        let back = describe(arguments.returning ?? settings.activityEvent, fallback: "any counted activity (including other actions)", filters: arguments.returnFilters, platform: arguments.returnSurface)
        let history = AskDay(PeopleScope(settings).lookback(from: span.start), in: clock.timeZone)
        let definition = "Entry: first matching \(entry) since \(history), joining \(span.first) through \(span.last) inclusive. Return: \(back). "
            + (arguments.byDay ? "Day N means exactly N calendar days after entry. " : "")
            + "Weeks start on \(mondays ? "Monday" : "Sunday") in \(clock.timeZone.identifier)."
        let weeks = span.cohortWeeks(mondays: mondays, zone: clock.timeZone)
        let current = AskDay(LiveProvider.weekStart(of: clock.todayStart, mondays: mondays, zone: clock.timeZone), in: clock.timeZone)
        return arguments.byDay
            ? retentionByDay(read, definition: definition, project: project, weeks: weeks, query: query)
            : retentionByWeek(read, definition: definition, project: project, weeks: weeks, current: current, periods: arguments.weeks, query: query)
    }

    private static func retentionByDay(_ read: Retention, definition: String, project: Project, weeks: [AskDay], query: String?) -> AskOutcome {
        var rows: [AskJSON] = []
        var drawn: [InsightResult.Retention.Row] = []
        var eligible: [Int: Int] = [:], back: [Int: Int] = [:]
        // Positions are actual days. Unqueried days between the second week and day 30 remain nil.
        let days = 1...(AskQueries.retentionDays.last ?? 30)
        func rate(_ cell: (eligible: Int, back: Int)?) -> Double? {
            guard let cell, cell.eligible > 0 else { return nil }
            return Double(cell.back) / Double(cell.eligible)
        }
        for week in weeks {
            let cells = read.days[week] ?? [:]
            let size = cells[0]?.eligible ?? 0
            guard size > 0 else { continue }
            let counts: [AskJSON] = retentionShown.map { day in
                guard let cell = cells[day], let fraction = rate(cell) else { return .null }
                return [.int(cell.back), .int(cell.eligible), .percent(fraction)]
            }
            rows.append(.array([.string(week.description), .int(size)] + counts))
            for (day, cell) in cells where day > 0 {
                eligible[day, default: 0] += cell.eligible
                back[day, default: 0] += cell.back
            }
            // A day some of the cohort have not reached yet is still filling up.
            let partial = AskQueries.retentionDays.dropFirst().first { (cells[$0]?.eligible ?? 0) < size }
            drawn.append(InsightResult.Retention.Row(date: InsightResult.day(week.description), size: Double(size),
                                                      rates: [1] + days.map { rate(cells[$0]) }, partial: partial))
        }
        let pooled = { (day: Int) -> Double? in
            guard let people = eligible[day], people > 0 else { return nil }
            return Double(back[day] ?? 0) / Double(people)
        }
        let milestones = retentionShown.compactMap { day -> AskVisual.RetentionDay? in
            guard let people = eligible[day], people > 0 else { return nil }
            return .init(day: day, returned: back[day] ?? 0, eligible: people)
        }
        func observations(_ value: (AskVisual.RetentionDay) -> AskJSON) -> AskJSON {
            .object(milestones.map { .init(key: "day\($0.day)", value: value($0)) })
        }
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string(definition)),
            AskJSON.Field(key: "columns", value: .array((["cohort", "new"] + retentionShown.map { "day\($0)" }).map { .string($0) })),
            AskJSON.Field(key: "rows", value: .array(rows)),
            AskJSON.Field(key: "averagePercent", value: observations { .percent($0.rate) }),
            AskJSON.Field(key: "averageOverPeople", value: observations { .int($0.eligible) }),
            AskJSON.Field(key: "cohortPeople", value: .int(weeks.reduce(0) { $0 + (read.days[$1]?[0]?.eligible ?? 0) })),
            AskJSON.Field(key: "returnedPeople", value: observations { .int($0.returned) }),
            AskJSON.Field(key: "note", value: "Day cells are [returned, eligible, percent]. Only completed observation days are eligible; null means none. averagePercent pools the eligible people across cohorts.")
        ]
        let detail = pooled(1).map { String(localized: "次日留存 \(Format.percent($0))", bundle: .module) }
        let visual = AskVisual.retention(InsightResult.Retention(period: "Day", rows: drawn, mean: [1] + days.map(pooled)),
                                         days: milestones)
        return AskOutcome(json: .object(fields), detail: detail, source: .posthog, query: query, visual: visual)
    }

    private static func retentionByWeek(_ read: Retention, definition: String, project: Project, weeks: [AskDay], current: AskDay, periods: Int, query: String?) -> AskOutcome {
        var rows: [AskJSON] = []
        var drawn: [InsightResult.Retention.Row] = []
        var returned = Array(repeating: 0.0, count: periods), base = Array(repeating: 0.0, count: periods)
        for week in weeks {
            let age = (week.days(through: current) - 1) / 7
            let cells = read.cohorts[week] ?? [:]
            let size = cells[0] ?? 0
            var row: [AskJSON] = [.string(week.description), .int(size)]
            var rates: [Double?] = [size > 0 ? 1 : nil]
            for later in 1..<periods {
                guard later <= age else {
                    row.append(.null)
                    rates.append(nil)
                    continue
                }
                let count = cells[later] ?? 0
                row.append(.int(count))
                rates.append(size > 0 ? Double(count) / Double(size) : nil)
                // Only weeks that are over count towards the average.
                if later < age {
                    returned[later] += Double(count)
                    base[later] += Double(size)
                }
            }
            rows.append(.array(row))
            drawn.append(InsightResult.Retention.Row(date: InsightResult.day(week.description), size: Double(size), rates: rates, partial: age > 0 && age < periods ? age : nil))
        }
        // The chart's mean row: the same averages, the current week left out.
        let mean: [Double?] = [1] + (1..<periods).map { base[$0] > 0 ? returned[$0] / base[$0] : nil }
        let averages = (1..<periods).compactMap { later -> AskJSON.Field? in
            base[later] > 0 ? AskJSON.Field(key: "week\(later)", value: .percent(returned[later] / base[later])) : nil
        }
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string(definition)),
            AskJSON.Field(key: "currentWeek", value: .string(current.description)),
            AskJSON.Field(key: "columns", value: .array((["cohort", "new"] + (1..<periods).map { "week\($0)" }).map { .string($0) })),
            AskJSON.Field(key: "rows", value: .array(rows)),
            AskJSON.Field(key: "averagePercent", value: .object(averages)),
            AskJSON.Field(key: "note", value: "Cells in the current week are partial and left out of averagePercent; null means that week has not come yet.")
        ]
        let detail = averages.first.flatMap { field -> String? in
            guard case .number(let percent, _) = field.value else { return nil }
            return String(localized: "次周留存 \(Format.percent(percent / 100))", bundle: .module)
        }
        let visual = AskVisual.retention(InsightResult.Retention(period: "Week", rows: drawn, mean: mean))
        return AskOutcome(json: .object(fields), detail: detail, source: .posthog, query: query, visual: visual)
    }

    // MARK: engagement

    /// One platform's use over a range, or everyone's (empty platform): `AskQueries.engagement`'s row.
    struct Engagement: Sendable, Equatable {
        var platform: String
        /// The row for every platform together.
        var total = false
        var personDays: Int
        var people: Int
        var sessions: Int
        var mean: Double
        var median: Double
        var p90: Double
        /// Person-days under a minute.
        var short: Int
    }

    static func engagement(_ rows: [Engagement], project: Project, span: AskSpan, platform: String?, query: String?) -> AskOutcome {
        let settings = AskQueries.counting(project.metrics, platform: platform)
        let days = Double(span.days)
        let who = settings.unit == .install ? "installations (distinct_id)" : "people (person_id)"
        let on = platform.map { " on \(platformScope($0, in: project))" } ?? " \(surfaceText(settings))"
        let definition = "active: \(who) who sent any counted event with a session\(on)\(conditionText(settings)), \(span.first) through \(span.last) "
            + "(\(span.days) whole days, \(zone(project).identifier)); minutes per active day: each session that started that day, first to last event, "
            + "added up per person (time after the last event is not seen, so this runs low); dailyOverWindowPercent: average daily active over "
            + "people active in the range (DAU/MAU for a month, DAU/WAU for a week)"
        let total = rows.first(where: \.total) ?? (rows.count == 1 ? rows.first : nil)
        let parts = rows.filter { !$0.total }
        func line(_ row: Engagement, name: String) -> AskJSON {
            let daily = Double(row.personDays) / days
            let people = Double(max(1, row.people))
            return .array([
                .string(name), .int(row.people), .number(daily, digits: 0), .percent(daily / people),
                .number(Double(row.personDays) / people, digits: 1), .number(Double(row.sessions) / Double(row.personDays), digits: 1),
                .number(row.mean, digits: 1), .number(row.median, digits: 1), .number(row.p90, digits: 1),
                .percent(Double(row.short) / Double(row.personDays))
            ])
        }
        var lines: [AskJSON] = []
        if platform == nil, let total { lines.append(line(total, name: "all")) }
        lines += (platform == nil ? parts : rows).map { line($0, name: platform ?? ($0.platform.isEmpty ? "unknown" : $0.platform)) }
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string(definition)),
            AskJSON.Field(key: "columns", value: .array(["platform", "activePeople", "dailyActiveAvg", "dailyOverWindowPercent", "activeDaysPerPerson",
                                                        "sessionsPerActiveDay", "minutesMean", "minutesMedian", "minutesP90", "underAMinutePercent"].map { .string($0) })),
            AskJSON.Field(key: "rows", value: .array(lines))
        ] + (rows.isEmpty ? [AskJSON.Field(key: "note", value: "No events with a session ($session_id) in these days: a server or an SDK that sends no sessions shows no time here, which is not zero use.")] : [])
        let detail = total.map { row in
            String(localized: "日均 \(Format.compact(Int((Double(row.personDays) / days).rounded()))) 人 · 每人每天 \(Format.decimal(row.mean, digits: 1)) 分钟", bundle: .module)
        }
        let bars = parts.count >= 2
            ? AskVisual.bars(parts.map { AskVisual.Point(label: platformName($0.platform, in: project), value: $0.mean) }, money: false, unit: .minutes)
            : nil
        return AskOutcome(json: .object(fields), detail: detail, source: .posthog, query: query, visual: bars)
    }

    // MARK: funnel

    static func funnel(_ weeks: [(week: AskDay, steps: [Int])], steps: [String], project: Project, span: AskSpan, windowDays: Int,
                       byWeek: Bool, mondays: Bool, now: Date, query: String?, throughEnd: Bool = false) -> AskOutcome {
        let totals = (0..<steps.count).map { index in weeks.reduce(0) { $0 + ($1.steps.indices.contains(index) ? $1.steps[index] : 0) } }
        func conversion(_ counts: [Int]) -> AskJSON {
            guard let first = counts.first, first > 0, let last = counts.last else { return .null }
            return .percent(Double(last) / Double(first))
        }
        let scope = throughEnd ? "all steps in range, so late entrants have less time" : "entry in range, later steps may follow after it"
        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("people (person_id) reaching each step in order within \(windowDays) days of the first; \(scope). Filters apply only on the named step. Entry weeks start \(mondays ? "Monday" : "Sunday") in \(zone(project).identifier)")),
            AskJSON.Field(key: "steps", value: .array(steps.map { .string($0) })),
            AskJSON.Field(key: "throughEnd", value: .bool(throughEnd)),
            AskJSON.Field(key: "windowDays", value: .int(windowDays))
        ]
        fields += spanFields(span)
        let bases = totals.indices.map { totals[max(0, $0 - 1)] }
        let stepPercent: [AskJSON] = zip(totals, bases).map { count, base in
            base > 0 ? .percent(Double(count) / Double(base)) : .null
        }
        fields.append(AskJSON.Field(key: "total", value: .obj([
            "people": .array(totals.map { .int($0) }),
            "conversionPercent": conversion(totals),
            "stepPercent": .array(stepPercent),
            "stepBase": .array(bases.map(AskJSON.int)),
            "notYetReached": .array(zip(totals, bases).map { .int($1 - $0) })
        ])))
        if byWeek {
            fields.append(AskJSON.Field(key: "columns", value: .array((["week"] + steps.indices.map { "step\($0 + 1)" } + ["conversionPercent"]).map { .string($0) })))
            fields.append(AskJSON.Field(key: "rows", value: .array(weeks.map { row in
                .array([.string(row.week.description)] + row.steps.map { .int($0) } + [conversion(row.steps)])
            })))
        }
        let lastObservation = throughEnd ? span.end : span.end.addingTimeInterval(Double(windowDays) * 86_400)
        fields.append(AskJSON.Field(key: "observationComplete", value: .bool(lastObservation <= now)))
        if lastObservation > now {
            let cutoff = now.addingTimeInterval(-Double(windowDays) * 86_400)
            let note = throughEnd ? "The final day is still in progress. Only steps through now count."
                : "Observed conversion includes unfinished windows for people entering after \(AskWork.time(cutoff, zone: zone(project))). They can still advance."
            fields.append(AskJSON.Field(key: "note", value: .string(note)))
        }
        let detail = totals.first.flatMap { $0 > 0 ? String(localized: "转化 \(Format.percent(Double(totals.last ?? 0) / Double($0)))", bundle: .module) : nil }
        return AskOutcome(json: .object(fields), detail: detail, source: .posthog, query: query, visual: AskVisual.funnel(steps, people: totals))
    }

    // MARK: traffic_sources

    struct Traffic: Sendable {
        var visitors = 0
        var sessions = 0
        var rows: [(source: String, visitors: Int, sessions: Int)] = []
        var more = false
    }

    static func traffic(_ read: Traffic, project: Project, span: AskSpan, breakdown: AskTrafficBreakdown, query: String?) -> AskOutcome {
        let by = switch breakdown {
        case .referringDomain: "the referring domain ($referring_domain; $direct is none)"
        case .utmSource: "utm_source"
        case .country: "country ($geoip_country_code)"
        }
        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("web sessions (posthog-js page views, test hosts and extensions left out) by \(by) of their first page view; visitors are distinct people (person_id); days in \(zone(project).identifier)"))
        ]
        fields += spanFields(span)
        fields.append(AskJSON.Field(key: "total", value: .obj(["visitors": .int(read.visitors), "sessions": .int(read.sessions)])))
        fields.append(AskJSON.Field(key: "columns", value: [.string(breakdown.rawValue), "visitors", "sessions"]))
        fields.append(AskJSON.Field(key: "rows", value: .array(read.rows.map { [.string($0.source), .int($0.visitors), .int($0.sessions)] })))
        if read.more { fields.append(AskJSON.Field(key: "more", value: .bool(true))) }
        let detail = read.rows.prefix(3).map { "\($0.source) \(Format.number($0.visitors))" }.joined(separator: " · ")
        let bars = AskVisual.bars(read.rows.map { row in
            AskVisual.Point(label: breakdown == .country ? Format.place(row.source) ?? row.source : row.source, value: Double(row.visitors))
        }, money: false)
        return AskOutcome(json: .object(fields), detail: detail.isEmpty ? nil : detail, source: .posthog, query: query, visual: bars)
    }

    // MARK: revenue

    /// RevenueCat's overview by metric id, and each UTC day's chart measures.
    struct Revenue: Sendable {
        var overview: [String: Double] = [:]
        var days: [String: [String: Double]] = [:]
        /// Charts that could not be read; their columns are left out.
        var missing: [String] = []
    }

    /// The overview metrics shown, by RevenueCat id and the key the model reads.
    static let overviewKeys: [(id: String, key: String, money: Bool)] = [
        ("mrr", "mrr", true), ("active_subscriptions", "activeSubscriptions", false), ("active_trials", "activeTrials", false),
        ("revenue", "revenueLast28Days", true), ("new_customers", "newCustomersLast28Days", false), ("active_users", "activeUsersLast28Days", false)
    ]

    /// The daily columns: key, the chart measure it comes from, money, and whether days add up.
    static let revenueColumns: [(key: String, measure: String, chart: RevenueCatClient.ChartName, money: Bool, additive: Bool)] = [
        ("revenue", "revenue", .revenue, true, true),
        ("transactions", "transactions", .revenue, false, true),
        ("newCustomers", "new customers", .customersNew, false, true),
        ("activeSubscriptions", "actives", .actives, false, false),
        ("mrr", "mrr", .mrr, true, false),
        ("refunds", "refunded transactions", .refunds, false, true),
        ("refundedRevenue", "refunded revenue", .refunds, true, true)
    ]

    static func revenue(_ read: Revenue, project: Project, span: AskSpan, chart: AskRevenueChart, query: String?) -> AskOutcome {
        let utc = TimeZone(identifier: "UTC")!
        let days = span.dayList(in: utc)
        let columns = revenueColumns.filter { !read.missing.contains($0.chart.rawValue) }
        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("\(AskSales.revenueCatBasis) MRR normalizes active recurring subscriptions to one month. It excludes one-time sales and cannot predict cash receipts. Use revenue_breakdown to verify the mix. Overview shows current MRR, subscriptions and trials alongside 28-day revenue, new customers and active users."))
        ]
        let overview = overviewKeys.compactMap { item -> AskJSON.Field? in
            read.overview[item.id].map { AskJSON.Field(key: item.key, value: item.money ? .amount($0) : .number($0, digits: 0)) }
        }
        if !overview.isEmpty { fields.append(AskJSON.Field(key: "overview", value: .object(overview))) }
        fields += spanFields(span)
        fields.append(AskJSON.Field(key: "columns", value: .array((["day"] + columns.map(\.key)).map { .string($0) })))
        fields.append(AskJSON.Field(key: "rows", value: .array(days.map { day in
            let measures = read.days[day.description] ?? [:]
            return .array([.string(day.description)] + columns.map { column in
                measures[column.measure].map { column.money ? .amount($0) : .number($0, digits: 0) } ?? .null
            })
        })))
        var incomplete: [AskJSON] = []
        let sums = columns.filter(\.additive).compactMap { column -> AskJSON.Field? in
            let amounts = days.compactMap { read.days[$0.description]?[column.measure] }
            // A missing cell is unknown. A reported zero, including today so far, is still a reading.
            guard amounts.count == days.count else {
                incomplete.append(.string(column.key))
                return nil
            }
            let total = amounts.reduce(0, +)
            return AskJSON.Field(key: column.key, value: column.money ? .amount(total) : .number(total, digits: 0))
        }
        fields.append(AskJSON.Field(key: "sums", value: .object(sums)))
        if !incomplete.isEmpty { fields.append(.init(key: "incompleteSums", value: .array(incomplete))) }
        if !read.missing.isEmpty { fields.append(AskJSON.Field(key: "unavailable", value: .array(read.missing.map { .string($0) }))) }
        let detail = read.overview["mrr"].map { String(localized: "MRR \(Format.money($0))", bundle: .module) }
        // The line asked for, a value a day; money in USD like the rest of RevenueCat's numbers. Only a sum (revenue, new
        // customers) has a day not over yet; MRR and subscriptions are as they stand.
        let trend = columns.firstIndex { $0.key == chart.column }.flatMap { index -> AskVisual? in
            let line = columns[index]
            let points = days.compactMap { day in
                read.days[day.description]?[line.measure].map { AskVisual.Point(label: day.description, value: $0) }
            }
            guard points.count == days.count else { return nil }
            var visual = AskVisual.trend(points, money: line.money, partialLast: line.additive && span.partialDay == days.last)
            visual?.trendColumn = index + 1
            visual?.trendTotal = line.additive ? "sums." + line.key : nil
            return visual
        }
        return AskOutcome(json: .object(fields), detail: detail, source: .revenueCat, query: query, visual: trend)
    }
}

extension AskOutput.Engagement {
    /// A row of `AskQueries.engagement`: platform, total flag, then the counts.
    init?(_ row: [JSONValue]) {
        guard row.count >= 9, let personDays = row[2].int, personDays > 0 else { return nil }
        self.init(platform: row[0].string ?? "", total: row[1].int == 1, personDays: personDays, people: row[3].int ?? 0, sessions: row[4].int ?? 0,
                  mean: row[5].double ?? 0, median: row[6].double ?? 0, p90: row[7].double ?? 0, short: row[8].int ?? 0)
    }
}
