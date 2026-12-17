import SnuffleKit
import SwiftUI

/// The last 30 days' money, today on the right: the days added up are dark, the rest faded, refunds hang below the
/// line. A tap picks a day (or lets it go), and a horizontal drag scrubs across days before committing on release.
/// With several projects each day stacks their colours.
struct RevenueBars: View {
    struct Part {
        var color: Color
        var value: Double
    }

    /// Today first.
    var days: [[Part]]
    var currency = "USD"
    /// A column's name: "今天", "11/26", or a month.
    var label: (Int) -> String = { MoneyText.day($0) }
    var range: Range<Int>
    var picked: Int?
    /// True while a horizontal drag is actively scrubbing across columns.
    var scrubbing = false
    /// Today's bar takes the accent while a refresh's "+$" is up.
    var hot: Bool
    var canScrub = true
    var pick: (Int) -> Void
    var onScrub: (Int) -> Void = { _ in }
    var onScrubEnd: (Bool) -> Void = { _ in }
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.accent) private var accent
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var stripWidth: CGFloat = 0

    private static let up: CGFloat = 72
    private static let down: CGFloat = 32

    /// Maps an x position along the bar strip to its day index (0 = today), respecting layout direction.
    static func dayIndex(at x: CGFloat, width: CGFloat, count: Int, layoutDirection: LayoutDirection) -> Int? {
        guard width > 0, count > 0 else { return nil }
        let clamped = max(0, min(width - 0.5, x))
        let slot = Int(clamped / width * CGFloat(count))
        let visual = max(0, min(count - 1, slot))
        return layoutDirection == .rightToLeft ? visual : (count - 1 - visual)
    }

    var body: some View {
        let peak = max(0.01, days.map { $0.reduce(0) { $0 + max(0, $1.value) } }.max() ?? 0)
        let trough = days.map { $0.reduce(0) { $0 - min(0, $1.value) } }.max() ?? 0
        let scale = Self.up / peak
        // Refunds share the scale unless one would run past the space below.
        let down = trough > 0.004 ? min(Self.down, max(8, trough * scale)) : 0
        let downScale = trough > 0.004 ? down / trough : 0
        VStack(spacing: 4) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(days.indices.reversed()), id: \.self) { index in
                    Button {
                        model?.feedback.select()
                        pick(index)
                    } label: {
                        column(index, scale: scale, down: down, downScale: downScale)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: label(index) + ", " + Format.money(days[index].reduce(0) { $0 + $1.value }, currency: currency)))
                    .accessibilityAddTraits(picked == index ? .isSelected : [])
                }
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
            .gesture(ChartPan(
                isEnabled: canScrub && !days.isEmpty,
                end: { onScrubEnd(true) },
                cancel: { onScrubEnd(false) }
            ) { location in
                if let index = Self.dayIndex(at: location.x, width: stripWidth, count: days.count, layoutDirection: layoutDirection) {
                    onScrub(index)
                }
            })
            .overlay(alignment: .top) {
                Palette.line.frame(height: 1).offset(y: Self.up).allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("revenueBars")
            HStack {
                Text(verbatim: label(days.count - 1))
                Spacer()
                Text(verbatim: label(days.count / 2))
                Spacer()
                Text(verbatim: label(0))
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.mute)
            .accessibilityHidden(true)
        }
        .animation(scrubbing ? nil : .easeOut(duration: 0.2), value: range)
        .animation(.easeOut(duration: 0.3), value: hot)
    }

    private func column(_ index: Int, scale: CGFloat, down: CGFloat, downScale: CGFloat) -> some View {
        let parts = days[index]
        let rises = parts.filter { $0.value > 0.004 }
        let falls = parts.filter { $0.value < -0.004 }
        let inRange = range.contains(index)
        return VStack(spacing: 0) {
            VStack(spacing: 1) {
                if rises.isEmpty {
                    // A day without money keeps a stub, so the 30 days still read as days.
                    (inRange && (picked != nil || scrubbing) ? Palette.ink : Palette.line).frame(height: 2)
                } else {
                    ForEach(rises.indices.reversed(), id: \.self) { part in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(color(rises[part].color, index: index, inRange: inRange))
                            // A small sale still stands taller than a day without one.
                            .frame(height: max(4, rises[part].value * scale))
                    }
                }
            }
            .frame(height: Self.up, alignment: .bottom)
            VStack(spacing: 1) {
                ForEach(falls.indices, id: \.self) { part in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(inRange ? Palette.bad : Palette.badLine)
                        .frame(height: max(4, -falls[part].value * downScale))
                }
            }
            .padding(.top, down > 0 ? 1 : 0)
            .frame(height: down, alignment: .top)
        }
        .padding(.horizontal, 1.5)
        .frame(maxWidth: .infinity)
        .background {
            if scrubbing, inRange {
                Palette.faint.frame(width: 1)
            }
        }
        .contentShape(Rectangle())
    }

    private func color(_ color: Color, index: Int, inRange: Bool) -> Color {
        guard inRange else { return color.opacity(0.25) }
        return hot && index == 0 ? accent : color
    }
}

/// One order, or orders that cannot be told apart: where it came from, what it was, the store and what was left after
/// its fees, and the amount. Orders a refresh just brought are marked.
struct MoneyOrderRow: View {
    var order: Order
    var currency = "USD"
    /// Shown on the flag when the list mixes projects.
    var project: Project?
    var fresh: Bool
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: MoneyText.title(of: order))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    if let tag = MoneyText.tag(of: order) {
                        Text(verbatim: tag.text)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(tag.tone.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tag.tone.fill, in: Capsule())
                    }
                }
                if let meta = MoneyText.meta(of: order, currency: currency) {
                    Text(verbatim: meta)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(verbatim: Format.money(order.amount, currency: currency))
                .font(Typeface.number(24))
                .foregroundStyle(order.isRefund ? Palette.bad : Palette.ink)
                .fixedSize()
            Image(systemName: "chevron.right")
                .font(.metaIcon)
                .foregroundStyle(Palette.faint)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(fresh ? accent.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.4), value: fresh)
        .accessibilityElement(children: .combine)
    }

    private var tile: some View {
        Group {
            if let flag = order.country.flatMap(MoneyText.flag) {
                Text(verbatim: flag).font(.system(size: 20))
            } else {
                Image(systemName: order.country == nil && order.count != nil ? "square.stack" : "globe")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
            }
        }
        .frame(width: 38, height: 38)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if let project {
                ProjectBadge(project: project, size: 16)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.card, lineWidth: 1.5))
                    .offset(x: 4, y: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The days' money split one way (country, plan, new or renewal, store), largest first, with a chip per way.
struct Breakdown: View {
    struct Part: Identifiable {
        var id: String
        /// A flag for a country.
        var icon: String?
        var label: String
        var orders: Int
        var revenue: Double
    }

    /// The id of the part that stands for the smaller ones together.
    static let rest = "rest"

    var ways: [RevenueDetail.Split]
    @Binding var way: RevenueDetail.Split
    var parts: [Part]
    var currency = "USD"
    var attachment: ((Part) -> AskAttachment)?
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let peak = max(0.01, parts.map(\.revenue).max() ?? 0)
        VStack(alignment: .leading, spacing: 6) {
            if ways.count > 1 {
                // Long languages scroll the chips sideways rather than squeeze them.
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(ways, id: \.self) { option in
                            let chosen = option == way
                            Button {
                                if !chosen { model?.feedback.select() }
                                withAnimation(.snappy(duration: 0.2)) { way = option }
                            } label: {
                                Text(MoneyText.way(option))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(chosen ? Palette.paper : Palette.ink)
                                    .lineLimit(1)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 36)
                                    .background(chosen ? Palette.ink : Palette.pill, in: Capsule())
                            }
                            .buttonStyle(TactilePressStyle(scale: 0.96))
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -16)
                .padding(.bottom, 6)
            }
            ForEach(parts) { part in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if let icon = part.icon {
                            Text(verbatim: icon).font(.system(size: 17)).accessibilityHidden(true)
                        }
                        Text(verbatim: part.label).font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                        if part.orders > 0 {
                            Text("\(part.orders) 笔", comment: "Number of sales, after the revenue amount.")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.mute)
                        }
                        Spacer(minLength: 4)
                        Text(verbatim: Format.money(part.revenue, currency: currency))
                            .font(Typeface.number(20))
                            .foregroundStyle(part.revenue < 0 ? Palette.bad : Palette.ink)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(Palette.pill)
                            .overlay(alignment: .leading) {
                                // The smaller parts together are lighter: no one place.
                                Capsule().fill(part.id == Breakdown.rest ? Palette.faint : Palette.ink)
                                    .frame(width: proxy.size.width * max(0, part.revenue) / peak)
                            }
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .contextMenu {
                    if let attachment, part.id != Breakdown.rest {
                        AskThisButton(title: "问问这项", item: { attachment(part) }, suggestions: {
                            [String(localized: "\(part.label)最近收入变化怎么样？"), String(localized: "和前一段时间比有什么变化？")]
                        })
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// RevenueCat's subscriptions of a project: monthly recurring revenue and its last 30 days, who is subscribed and
/// whether they will renew, and the subscriptions won and lost over the days chosen.
struct SubscriptionCard: View {
    /// Named when several projects take revenue.
    var project: Project?
    var subscriptions: RevenueDetail.Subscriptions
    var range: Range<Int>
    /// "近 7 天", "11/28": the days the moves are counted over.
    var rangeLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let project {
                HStack(spacing: 8) {
                    ProjectBadge(project: project, size: 22)
                    Text(verbatim: project.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                }
            }
            mrr
            RowDivider()
            active
            RowDivider()
            moves
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var mrr: some View {
        let values = subscriptions.mrr
        return HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("月经常性收入").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                Text(verbatim: Format.money(values.first ?? 0)).font(Typeface.number(36)).foregroundStyle(Palette.ink)
                if values.count > 1, let past = values.last {
                    Text("\(values.count - 1) 天前 \(Format.money(past))", comment: "Monthly recurring revenue that many days ago.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mute)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if values.count > 1 {
                Sparkline(values: values.reversed())
                    .frame(width: 120, height: 48)
                    .accessibilityHidden(true)
            }
        }
    }

    private var active: some View {
        let parts: [(count: Int, color: Color)] = [
            (subscriptions.renewing, Palette.ink), (subscriptions.cancelling, Palette.warn), (subscriptions.billingIssue, Palette.bad)
        ].filter { $0.count > 0 }
        let sum = max(1, parts.reduce(0) { $0 + $1.count })
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("在订人数").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                Text(verbatim: Format.number(subscriptions.active)).font(Typeface.number(28)).foregroundStyle(Palette.ink)
            }
            .accessibilityElement(children: .combine)
            if !parts.isEmpty {
                GeometryReader { proxy in
                    HStack(spacing: 3) {
                        ForEach(parts.indices, id: \.self) { index in
                            Capsule().fill(parts[index].color)
                                .frame(width: max(6, (proxy.size.width - CGFloat(parts.count - 1) * 3) * CGFloat(parts[index].count) / CGFloat(sum)))
                        }
                    }
                }
                .frame(height: 10)
                .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { legend }
                    VStack(alignment: .leading, spacing: 4) { legend }
                }
                .font(.system(size: 12))
            }
        }
    }

    @ViewBuilder
    private var legend: some View {
        if subscriptions.renewing > 0 {
            key(Text("会续费 \(subscriptions.renewing)"), color: Palette.ink, text: Palette.ink2)
        }
        if subscriptions.cancelling > 0 {
            key(Text("已关自动续费 \(subscriptions.cancelling)").fontWeight(.bold), color: Palette.warn, text: Palette.warn)
        }
        if subscriptions.billingIssue > 0 {
            key(Text("扣款失败 \(subscriptions.billingIssue)").fontWeight(.bold), color: Palette.bad, text: Palette.bad)
        }
    }

    private func key(_ label: Text, color: Color, text: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            label.foregroundStyle(text).fixedSize()
        }
    }

    private var moves: some View {
        let indices = range.clamped(to: subscriptions.started.indices)
        let started = subscriptions.started[indices].reduce(0, +)
        let churned = max(0, subscriptions.churned[range.clamped(to: subscriptions.churned.indices)].reduce(0, +))
        return HStack(alignment: .bottom, spacing: 24) {
            Text(verbatim: rangeLabel)
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .padding(.bottom, 3)
            move(Text("新订"), value: Format.delta(users: started), color: started > 0 ? Palette.up : Palette.ink)
            move(Text("退订"), value: "−" + Format.number(churned), color: churned > 0 ? Palette.bad : Palette.ink)
        }
        .accessibilityElement(children: .combine)
    }

    private func move(_ label: Text, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            label.font(.system(size: 12)).foregroundStyle(Palette.ink2)
            Text(verbatim: value).font(Typeface.number(24)).foregroundStyle(color)
        }
    }
}

/// A line of values, oldest first, over a soft area, with a dot on the last.
private struct Sparkline: View {
    var values: [Double]

    var body: some View {
        GeometryReader { proxy in
            let points = points(in: proxy.size)
            ZStack {
                Path { path in
                    guard let first = points.first, let last = points.last else { return }
                    path.move(to: CGPoint(x: first.x, y: proxy.size.height))
                    points.forEach { path.addLine(to: $0) }
                    path.addLine(to: CGPoint(x: last.x, y: proxy.size.height))
                    path.closeSubpath()
                }
                .fill(Palette.pill)
                Path { path in path.addLines(points) }
                    .stroke(Palette.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if let last = points.last {
                    Circle().fill(Palette.ink).frame(width: 7, height: 7).position(last)
                }
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1, let low = values.min(), let high = values.max() else { return [] }
        let inset: CGFloat = 4
        let span = high - low
        return values.enumerated().map { index, value in
            let x = inset + (size.width - inset * 2) * CGFloat(index) / CGFloat(values.count - 1)
            // A flat line sits in the middle.
            let y = span < 0.005 ? size.height / 2 : inset + (size.height - inset * 2) * CGFloat(1 - (value - low) / span)
            return CGPoint(x: x, y: y)
        }
    }
}

/// A section's title over its card, with a count or source on the right.
struct MoneyHeading<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center) {
            Text(verbatim: title)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink2)
        }
        .padding(.horizontal, 6)
        .padding(.top, 8)
    }
}

/// The 收入 tab's words for days, places, plans, stores and kinds of sale.
enum MoneyText {
    /// "本月", then "2026年11月": `index` months ago, in the months' own zone.
    static func month(_ index: Int, zone: TimeZone) -> String {
        guard index > 0 else { return String(localized: "本月") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.dateInterval(of: .month, for: .now)?.start ?? .now
        return Format.month(calendar.date(byAdding: .month, value: -index, to: start) ?? start, in: zone)
    }

    /// "今天", "昨天", then "11/26": `index` days ago.
    static func day(_ index: Int) -> String {
        switch index {
        case 0: return String(localized: "今天")
        case 1: return String(localized: "昨天")
        default: return Format.day(Calendar.current.date(byAdding: .day, value: -index, to: .now) ?? .now)
        }
    }

    /// The flag of an ISO alpha-2 country code. iOS draws no Taiwan flag for a phone set to mainland China, only a
    /// missing glyph.
    static func flag(_ code: String) -> String? {
        let letters = code.uppercased().unicodeScalars
        guard letters.count == 2, letters.allSatisfy({ ("A"..."Z").contains($0) }) else { return nil }
        if code.uppercased() == "TW", Locale.current.region?.identifier == "CN" { return nil }
        return String(String.UnicodeScalarView(letters.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
    }

    static func way(_ split: RevenueDetail.Split) -> LocalizedStringKey {
        switch split {
        case .country: "国家"
        case .plan: "方案"
        case .kind: "新 / 续"
        case .store: "商店"
        }
    }

    /// A part of a split: a country's name, a plan, new money or renewals, a store.
    static func part(_ key: String, of split: RevenueDetail.Split) -> String {
        if key == "unknown" { return String(localized: "未知") }
        switch split {
        case .country: return Format.place(key) ?? key
        case .plan: return plan(key)
        case .kind: return key == Order.Kind.renewal.rawValue ? String(localized: "续订") : String(localized: "新增")
        case .store: return store(key)
        }
    }

    /// A kind of sale (`Order.Kind`) on its own: "新订", "续订", "买断".
    static func kind(_ id: String) -> String {
        switch Order.Kind(rawValue: id) {
        case .new: String(localized: "新订")
        case .renewal: String(localized: "续订")
        case .comeback: String(localized: "回归")
        case .change: String(localized: "换方案")
        case .purchase: String(localized: "买断")
        case .other, nil: id == "unknown" ? String(localized: "未知") : String(localized: "其他")
        }
    }

    /// "其他 4 个地区": the smaller parts together.
    static func rest(_ count: Int, of split: RevenueDetail.Split) -> String {
        split == .country ? String(localized: "其他 \(count) 个地区") : String(localized: "其他 \(count) 项")
    }

    /// A plan's length as RevenueCat gives it ("P1M", "lifetime"), or a PostHog product's name as it is.
    static func plan(_ id: String) -> String {
        switch id.uppercased() {
        case "LIFETIME": return String(localized: "买断")
        case "P1W", "P7D": return String(localized: "周付")
        case "P1M": return String(localized: "月付")
        case "P3M": return String(localized: "季付")
        case "P6M": return String(localized: "半年付")
        case "P1Y", "P12M": return String(localized: "年付")
        default: return duration(id) ?? id
        }
    }

    /// "2 months" for "P2M", in the person's language.
    private static func duration(_ id: String) -> String? {
        guard id.hasPrefix("P"), let unit = id.last, let count = Int(id.dropFirst().dropLast()) else { return nil }
        var parts = DateComponents()
        switch unit {
        case "D": parts.day = count
        case "W": parts.weekOfMonth = count
        case "M": parts.month = count
        case "Y": parts.year = count
        default: return nil
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        return formatter.string(from: parts)
    }

    /// A RevenueCat store; the stores' own names stay as they are.
    static func store(_ id: String) -> String {
        switch id {
        case "app_store", "mac_app_store": "App Store"
        case "play_store": "Google Play"
        case "amazon": "Amazon Appstore"
        case "stripe": "Stripe"
        case "rc_billing": "Web Billing"
        case "paddle": "Paddle"
        case "roku": "Roku"
        case "promotional": String(localized: "赠送")
        default: id
        }
    }

    /// Where the order came from, or how many orders a row without a country stands for.
    static func title(of order: Order) -> String {
        if order.country == nil, let count = order.count {
            return String(localized: "\(count) 笔订单")
        }
        return Format.place(order.country) ?? String(localized: "未知地区")
    }

    enum Tone {
        case up, plain, bad

        var fill: Color {
            switch self {
            case .up: Palette.upSoft
            case .plain: Palette.pill
            case .bad: Palette.badSoft
            }
        }

        var ink: Color {
            switch self {
            case .up: Palette.up
            case .plain: Palette.ink2
            case .bad: Palette.bad
            }
        }
    }

    /// "新订 · 月付", "续订 · 年付", "买断", "退款 · 年付"; a PostHog order's product.
    static func tag(of order: Order) -> (text: String, tone: Tone)? {
        let length = order.plan.map(Self.plan)
        if order.isRefund {
            return ([String(localized: "退款"), length].compactMap { $0 }.joined(separator: " · "), .bad)
        }
        let kind: (String, Tone)?
        switch order.kind {
        case .new: kind = (String(localized: "新订"), .up)
        case .renewal: kind = (String(localized: "续订"), .plain)
        case .comeback: kind = (String(localized: "回归"), .up)
        case .change: kind = (String(localized: "换方案"), .plain)
        case .purchase: return (length ?? String(localized: "买断"), .up)
        case .other, nil: kind = nil
        }
        if let kind { return ([kind.0, length].compactMap { $0 }.joined(separator: " · "), kind.1) }
        if let named = length ?? order.product { return (named, .plain) }
        return nil
    }

    /// "Android · 1.1.1": where a customer last opened the app.
    static func platform(_ platform: String?, version: String?) -> String? {
        let name: String? = switch platform?.lowercased() {
        case "android": "Android"
        case "ios": "iOS"
        case "ipados": "iPadOS"
        case "macos": "macOS"
        default: platform
        }
        let parts = [name, version].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A customer's payment in their history.
    static func payment(_ kind: Payer.Payment.Kind) -> String {
        switch kind {
        case .first: String(localized: "新订")
        case .trial: String(localized: "开始试用")
        case .renewal: String(localized: "续订")
        case .change: String(localized: "换方案")
        case .purchase: String(localized: "购买")
        case .refund: String(localized: "退款")
        }
    }

    /// "14:05 · 2 笔 · App Store · 到手 $5.08": each part only when it is known; without the time where it is shown
    /// already.
    static func meta(of order: Order, currency: String = "USD", clock: Bool = true) -> String? {
        var parts: [String] = []
        if clock, order.dayOnly != true { parts.append(Format.clock(order.date)) }
        if let count = order.count, order.country != nil { parts.append(String(localized: "\(count) 笔", comment: "Number of sales, after the revenue amount.")) }
        if let id = order.store { parts.append(store(id)) }
        if let proceeds = order.proceeds, !order.isRefund { parts.append(String(localized: "到手 \(Format.money(proceeds, currency: currency))")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
