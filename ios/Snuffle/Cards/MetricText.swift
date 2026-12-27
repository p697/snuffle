import SnuffleKit
import SwiftUI

/// How a metric reads on screen: its value, its "+N", what it is set against and the line that explains it.
extension Metric {
    /// "+48" or "+$300".
    func delta(_ rise: Double) -> String {
        isMoney ? Format.delta(money: rise) : Format.delta(users: Int(rise.rounded()))
    }

    func delta(_ rise: Double, currency: String) -> String {
        guard isRevenue else { return delta(rise) }
        return Format.delta(money: rise, currency: currency)
    }

    func text(_ value: Double?, currency: String) -> String {
        value.map { format($0, revenueCurrency: currency) } ?? "–"
    }

    /// The value as shown on a card or a board; "–" when unknown.
    func text(_ value: Double?) -> String {
        value.map(format) ?? "–"
    }

    /// What the number is called on `project`'s card: the person's name for it, else `standardTitle(in:)`.
    func title(in project: Project) -> String {
        project.card.names[id] ?? standardTitle(in: project)
    }

    /// The number's own name in `project`: a project counting installations has installs, not users, and a surface's
    /// number is named after its surface.
    func standardTitle(in project: Project) -> String {
        if case .surface(let id, let number) = self {
            let surface = project.metrics.surfaces?[id: id]?.title ?? id
            return String(localized: "\(surface) \(number.metric.standardTitle(in: project))", comment: "One surface's number: the surface's name, then the number's, as in \"Visitors 7-day active\".")
        }
        guard project.metrics.unit == .install else { return title }
        switch self {
        case .totalUsers: return String(localized: "累计安装")
        case .newUsers where project.metrics.newUsers == .firstSeen: return String(localized: "新增安装")
        default: return title
        }
    }

    /// What a number is set against, ready to show: "今天 +6", "昨天此时 54", "▲ 20.7%" or "阈值 1.09%".
    struct ReferenceText: Equatable {
        enum Tone { case plain, up, down, muted }
        var text: String
        var tone: Tone
    }

    /// `compact` is for a narrow column: today's numbers read as a change on yesterday by now instead of its count.
    func reference(in snapshot: ProjectSnapshot?, compact: Bool = false) -> ReferenceText? {
        guard let snapshot else { return nil }
        return reference(now: snapshot[self], before: snapshot.previous[self], compact: compact)
    }

    /// The same from the number and what it is set against, as a number attached to a question keeps them.
    func reference(now: Double?, before: Double?, compact: Bool = false) -> ReferenceText? {
        guard let reference else { return nil }
        if reference == .threshold {
            guard let threshold, let now else { return nil }
            let limit = Format.rate(threshold)
            return now > threshold
                ? ReferenceText(text: String(localized: "超过阈值 \(limit)"), tone: .down)
                : ReferenceText(text: String(localized: "阈值 \(limit)"), tone: .muted)
        }
        guard let before else { return nil }
        switch reference {
        case .today:
            guard let now else { return nil }
            return ReferenceText(text: String(localized: "今天 \(Format.delta(users: max(0, Int((now - before).rounded()))))"), tone: .plain)
        case .sameTimeYesterday:
            if compact, let now, let change = Self.change(now, from: before) { return change }
            return ReferenceText(text: String(localized: "昨天此时 \(Format.number(Int(before.rounded())))"), tone: .muted)
        case .previousPeriod:
            guard let now else { return nil }
            return Self.change(now, from: before)
        case .threshold:
            return nil
        }
    }

    /// "▲ 20.7%", "▼ 9.4%" or "持平" against the period before; nil when there was nothing to compare with.
    static func change(_ now: Double, from before: Double) -> ReferenceText? {
        guard before > 0 else { return nil }
        return formattedChange((now - before) / before)
    }

    /// Ask can also compare signed amounts. Keep the same direction and precision after it computes the fraction.
    static func formattedChange(_ change: Double) -> ReferenceText {
        let magnitude = abs(change)
        if magnitude < 0.0005 || (magnitude == 0.0005 && Format.percent(magnitude) == Format.percent(0)) {
            return ReferenceText(text: String(localized: "持平"), tone: .muted)
        }
        return change > 0
            ? ReferenceText(text: "▲ " + Format.percent(change), tone: .up)
            : ReferenceText(text: "▼ " + Format.percent(-change), tone: .down)
    }

    /// What the number counts, in a line: shown in the library and under it on the board. The definition card says
    /// the rest.
    func explanation(in project: Project) -> String {
        let settings = project.metrics
        let installs = settings.unit == .install
        switch self {
        case .newUsers:
            switch settings.newUsers {
            case .event(let name) where name == MetricSettings.signupEvent: return String(localized: "今天 · 按注册事件算")
            case .event(let name): return String(localized: "今天 · 按 \(name) 的人数算")
            case .firstSeen: return installs ? String(localized: "今天第一次打开的安装") : String(localized: "今天第一次出现的人")
            }
        case .activeToday: return installs ? String(localized: "今天打开过的安装") : String(localized: "今天用过的人")
        case .activeWeek: return installs ? String(localized: "最近 7 天打开过的安装，含今天") : String(localized: "最近 7 天用过的人，含今天")
        case .activeMonth: return installs ? String(localized: "最近 30 天打开过的安装，含今天 · 每小时更新") : String(localized: "最近 30 天用过的人，含今天 · 每小时更新")
        case .newWeek:
            if case .event(let name) = settings.newUsers {
                return name == MetricSettings.signupEvent ? String(localized: "最近 7 天注册的人，含今天") : String(localized: "最近 7 天发过 \(name) 的人，含今天")
            }
            return installs ? String(localized: "最近 7 天第一次打开的安装，含今天") : String(localized: "最近 7 天第一次出现的人，含今天")
        case .totalUsers:
            if let since = settings.since {
                let day = Format.day(since, in: project.zone)
                return installs ? String(localized: "\(day) 起打开过的所有安装") : String(localized: "\(day) 起出现过的所有人")
            }
            return installs ? String(localized: "打开过的所有安装") : String(localized: "出现过的所有人")
        case .online: return String(localized: "最近 1 分钟")
        case .pageviews: return String(localized: "今天来了几次：连续使用算一次，隔 30 分钟再来算下一次")
        case .event(let name, let people):
            return people ? String(localized: "今天发过 \(name) 的人数") : String(localized: "今天 \(name) 发生的次数")
        case .revenue:
            switch settings.revenue {
            case .posthogEvent(let event, _): return String(localized: "今天 · PostHog 事件 \(event) 的金额合计")
            case .stripe: return String(localized: "今天 · Stripe 当日总额（UTC）")
            case .revenueCat: return String(localized: "今天 · RevenueCat 当日总额（UTC）")
            case .none: return String(localized: "还没选怎么算收入")
            }
        case .revenueWeek, .revenueMonth:
            let week = self == .revenueWeek
            switch settings.revenue {
            case .posthogEvent(let event, _):
                return week ? String(localized: "最近 7 天，含今天 · PostHog 事件 \(event) 的金额合计") : String(localized: "最近 30 天，含今天 · PostHog 事件 \(event) 的金额合计")
            case .stripe:
                return week ? String(localized: "最近 7 天，含今天 · Stripe 按 UTC 日期") : String(localized: "最近 30 天，含今天 · Stripe 按 UTC 日期")
            case .revenueCat:
                return week ? String(localized: "最近 7 天，含今天 · RevenueCat 按 UTC 日期") : String(localized: "最近 30 天，含今天 · RevenueCat 按 UTC 日期")
            case .none: return String(localized: "还没选怎么算收入")
            }
        case .revenueYear:
            switch settings.revenue {
            case .posthogEvent(let event, _): return String(localized: "最近 12 个月，含本月 · PostHog 事件 \(event) 的金额合计 · 每小时更新")
            case .stripe: return String(localized: "最近 12 个月，含本月 · Stripe 按 UTC 月份 · 每小时更新")
            case .revenueCat: return String(localized: "最近 12 个月，含本月 · RevenueCat 按 UTC 月份 · 每小时更新")
            case .none: return String(localized: "还没选怎么算收入")
            }
        case .revenueTotal:
            switch settings.revenue {
            case .posthogEvent(let event, _): return String(localized: "有收入以来 · PostHog 事件 \(event) 的金额合计 · 每小时更新")
            case .stripe: return String(localized: "有收入以来 · Stripe 全部交易 · 每小时更新")
            case .revenueCat: return String(localized: "有收入以来 · RevenueCat 全部交易 · 每小时更新")
            case .none: return String(localized: "还没选怎么算收入")
            }
        case .orders: return String(localized: "今天的付费笔数")
        case .ordersWeek: return String(localized: "最近 7 天的付费笔数，含今天")
        case .ordersMonth: return String(localized: "最近 30 天的付费笔数，含今天")
        case .mrr: return String(localized: "RevenueCat 月经常性收入 · 每小时更新")
        case .activeSubscriptions: return String(localized: "RevenueCat 在订人数 · 每小时更新")
        case .activeTrials: return String(localized: "RevenueCat 试用中的人 · 每小时更新")
        case .revenueLast28Days: return String(localized: "RevenueCat 近 28 天收入 · 每小时更新")
        case .reviewsToAnswer: return String(localized: "App Store 最近 200 条 + Google Play 连接以来")
        case .reading(let id): return spec?.detail(in: project) ?? id
        case .surface(let id, let number):
            let surface = project.metrics.surfaces?[id: id]?.title ?? id
            return switch number {
            case .total: installs ? String(localized: "第一次出现在 \(surface) 的所有安装") : String(localized: "第一次出现在 \(surface) 的所有人")
            case .today: installs ? String(localized: "今天在 \(surface) 打开过的安装") : String(localized: "今天在 \(surface) 用过的人")
            case .week: installs ? String(localized: "最近 7 天在 \(surface) 打开过的安装，含今天") : String(localized: "最近 7 天在 \(surface) 用过的人，含今天")
            case .month: installs ? String(localized: "最近 30 天在 \(surface) 打开过的安装，含今天 · 每小时更新") : String(localized: "最近 30 天在 \(surface) 用过的人，含今天 · 每小时更新")
            }
        case .chart(let number):
            return switch number.pick {
            case .latest: String(localized: "看板图「\(number.source)」最近一期")
            case .previous: String(localized: "看板图「\(number.source)」上一期")
            case .total: String(localized: "看板图「\(number.source)」整段加起来")
            }
        }
    }
}

extension Metric.ReferenceText.Tone {
    var color: Color {
        switch self {
        case .plain: Palette.ink
        case .up: Palette.up
        case .down: Palette.bad
        case .muted: Palette.ink2
        }
    }
}

extension Project {
    /// The zone the project's days start in.
    var zone: TimeZone { reportingTimeZone.flatMap(TimeZone.init(identifier:)) ?? .current }

    /// "UTC" when the project's days start at another hour than the phone's, so a "today" that ends at 8 in the
    /// morning is never a surprise; nil when they start together.
    var dayZoneLabel: String? {
        let now = Date()
        guard posthog != nil, zone.secondsFromGMT(for: now) != TimeZone.current.secondsFromGMT(for: now) else { return nil }
        if zone.secondsFromGMT(for: now) == 0 { return "UTC" }
        if zone.identifier == "Asia/Shanghai" { return "UTC+8" }
        return zone.localizedName(for: .shortGeneric, locale: .current) ?? zone.identifier
    }
}

/// The names and colours of a project's surfaces (or its platform property's values), the same on every chart: the
/// web green, iOS blue, Android orange, a browser extension violet, any other surface the next free colour, and
/// visitors, tests, servers and the rest grey.
struct PlatformStyle {
    private(set) var names: [String: String] = [:]
    private(set) var colors: [String: Color] = [:]
    /// The key of the part a split folds its smallest platforms into.
    static let rest = "+rest"

    init(_ project: Project) {
        let surfaces = project.metrics.surfaces ?? []
        names = Dictionary(surfaces.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        var free = Hue.allCases
        // The counted surfaces are charted, so they pick first.
        for surface in surfaces.filter(\.counted) + surfaces.filter({ !$0.counted }) {
            guard let wanted = Hue.preferred(surface.rule) else { continue }
            let hue = free.contains(wanted) ? wanted : free.first
            if let hue {
                colors[surface.id] = hue.color
                free.removeAll { $0 == hue }
            }
        }
    }

    func name(_ key: String) -> String { names[key] ?? Self.name(key) }
    func color(_ key: String) -> Color { colors[key] ?? Self.color(key) }

    /// A value of PostHog's own properties (`$os`, a platform property) or a breakdown.
    static func name(_ key: String) -> String {
        switch key.lowercased() {
        case "ios", "ipados": "iOS"
        case "android": "Android"
        case "web": String(localized: "网页")
        case rest: String(localized: "其他")
        case "", "null": String(localized: "未知")
        default: key
        }
    }

    static func color(_ key: String) -> Color {
        switch key.lowercased() {
        case "ios", "ipados": Hue.blue.color
        case "android": Hue.orange.color
        case "web": Hue.green.color
        default: grey
        }
    }

    private static let grey = Color(light: 0x8A8A80, dark: 0x6E6E66)

    private enum Hue: CaseIterable {
        case green, blue, orange, violet, teal, pink, gold

        var color: Color {
            switch self {
            case .green: Color(light: 0x1E8C6E, dark: 0x22A07B)
            case .blue: Color(light: 0x2F6FDB, dark: 0x4F84E8)
            case .orange: Color(light: 0xD2691E, dark: 0xD06E22)
            case .violet: Color(light: 0x7A4FD6, dark: 0x9673E6)
            case .teal: Color(light: 0x14879C, dark: 0x2AA3B8)
            case .pink: Color(light: 0xC2417A, dark: 0xDB5F95)
            case .gold: Color(light: 0xA77C00, dark: 0xC99A1E)
            }
        }

        /// The colour a surface asks for; nil for the grey ones.
        static func preferred(_ rule: SurfaceRule) -> Hue? {
            switch rule {
            case .web(_, true?), .testHosts, .server, .other: nil
            case .web: .green
            case .browserExtension: .violet
            case .app(let library, let systems):
                systems == ["Android"] || library == "posthog-android" ? .orange : .blue
            case .condition: .teal
            case .merged(let rules): rules.first.flatMap(preferred) ?? .teal
            }
        }
    }
}

enum NumberSize {
    /// A big number's size: smaller as it gets longer, so seven digits still fit half a card.
    static func fit(_ text: String, base: CGFloat) -> CGFloat {
        let length = text.count
        if length <= 5 { return base }
        if length <= 7 { return (base * 0.84).rounded() }
        if length <= 9 { return (base * 0.7).rounded() }
        return (base * 0.58).rounded()
    }
}
