import SnuffleKit
import SwiftUI

/// The PostHog person who paid an order: who they are, three numbers of their year and the surfaces they use, then
/// their year either as a calendar of the days they used the product and paid, or as the story from their first day
/// to now (the choice is remembered), and their most sent events. The year (`activity`) comes after the payer.
struct PersonCard: View {
    var payer: Payer
    var currency: String
    var activity: PayerActivityState
    @AppStorage(PersonCard.viewKey) private var view = PersonView.calendar
    @Environment(\.accent) private var accent

    enum PersonView: String { case calendar, timeline }

    static let viewKey = "payerView"

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            numbers
            if let year, year.surfaces.contains(where: { $0.count > 0 }) {
                SurfaceShare(uses: year.surfaces)
            } else if loading {
                SurfaceShare(uses: [.init(title: "Web", icon: .web, count: 9), .init(title: "iPhone", icon: .phone, count: 1)])
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
            }
            if year != nil || loading {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("显示方式", selection: $view) {
                        Text("日历").tag(PersonView.calendar)
                        Text("时间线").tag(PersonView.timeline)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("payerView")
                    switch view {
                    case .calendar:
                        calendar
                        PaymentList(payer: payer, currency: currency, products: true)
                    case .timeline:
                        PersonTimeline(payer: payer, currency: currency, year: year)
                    }
                }
            } else {
                PaymentList(payer: payer, currency: currency, products: true)
            }
            if let year, !year.top.isEmpty {
                features(year.top)
            } else if loading {
                features((1...3).map { PayerActivity.Tally(name: "feature_name", count: 40 / $0) })
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
            }
            Text(verbatim: payer.id)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Palette.mute)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.smooth(duration: 0.3), value: activity)
        .animation(.smooth(duration: 0.25), value: view)
    }

    private var year: PayerActivity? {
        if case .done(let activity?) = activity { return activity }
        return nil
    }

    private var loading: Bool { activity == .looking }

    // MARK: Who

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if let initial {
                    Text(verbatim: initial).font(.system(size: 20, weight: .heavy)).foregroundStyle(Palette.onAccent)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 20)).foregroundStyle(Palette.ink2)
                }
            }
            .frame(width: 48, height: 48)
            .background(initial == nil ? Palette.pill : accent, in: Circle())
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: payer.name ?? payer.email ?? String(localized: "匿名用户"))
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if payer.name != nil, let email = payer.email {
                    Text(verbatim: email)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if let origin {
                    Text(verbatim: origin).font(.system(size: 12)).foregroundStyle(Palette.mute).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let ordinal = payer.ordinal {
                Text("第 \(ordinal) 次购买", comment: "The order is the customer's Nth purchase.")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.stripText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Palette.strip, in: Capsule())
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The first letter of the name or email.
    private var initial: String? { (payer.name ?? payer.email)?.first.map { String($0).uppercased() } }

    /// "Los Angeles · 来自 google.com": the city (or else the country) and where the person first came from.
    private var origin: String? {
        let source = payer.source.map { $0 == "$direct" ? String(localized: "直接访问") : String(localized: "来自 \($0)", comment: "Where the customer first came from: a website or a campaign.") }
        let parts = [payer.city ?? payer.country.flatMap(Format.place), source].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: The year

    /// Days used and events in the year, and what the person paid in all (when every payment is known).
    private var numbers: some View {
        HStack(alignment: .top, spacing: 8) {
            if year != nil || loading {
                Group {
                    number(Format.number(year?.activeDays ?? 120), "活跃天")
                    number(Format.number(year?.events ?? 1200), "近一年事件")
                }
                .redacted(reason: loading ? .placeholder : [])
                .accessibilityHidden(loading)
            }
            if payer.complete {
                number(Format.money(payer.paid, currency: currency), "累计付款")
            }
        }
    }

    private func number(_ value: String, _ title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: value)
                .font(Typeface.number(30))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.mute).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The year in days: used ones in the accent, paid ones in ink, today last; then when they first and last came.
    private var calendar: some View {
        VStack(alignment: .leading, spacing: 8) {
            UseCalendar(used: year?.used ?? [], paid: paid, todayRow: todayRow)
            HStack {
                Text("首次使用 \(Format.date(payer.firstSeen))")
                Spacer(minLength: 8)
                if let last = year?.lastSeen { Text("最近使用 \(Format.ago(last))") }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.mute)
            .lineLimit(1)
            HStack(spacing: 14) {
                key(accent, "用过")
                key(Palette.ink, "付款")
                Spacer(minLength: 8)
                if let year {
                    Text("近 30 天用了 \(year.recentDays) 天", comment: "Days with use in the last 30 days.").lineLimit(1)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.ink2)
        }
        .redacted(reason: loading ? .placeholder : [])
        .accessibilityElement(children: .combine)
        .accessibilityLabel(year.map { Text("近一年用了 \($0.activeDays) 天", comment: "Days with use in the last year.") } ?? Text(verbatim: ""))
        .accessibilityIdentifier("payerCalendar")
    }

    private func key(_ color: Color, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }

    /// The days the person paid, as days before today.
    private var paid: Set<Int> {
        guard let year else { return [] }
        return Set(payer.payments.filter { $0.amount > 0 }.map { year.daysAgo($0.date) })
    }

    /// Today's row in the week, which starts as the person's calendar says.
    private var todayRow: Int {
        let first = Calendar.current.firstWeekday
        let today = year.map { $0.calendar.component(.weekday, from: $0.today) } ?? Calendar.current.component(.weekday, from: .now)
        return (today - first + 7) % 7
    }

    // MARK: What for

    /// The person's most sent events, each against the first.
    private func features(_ top: [PayerActivity.Tally]) -> some View {
        let most = Double(max(1, top.map(\.count).max() ?? 1))
        return VStack(alignment: .leading, spacing: 10) {
            Text("常用功能").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink)
            ForEach(top, id: \.name) { tally in
                HStack(spacing: 10) {
                    Text(verbatim: tally.name)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Capsule()
                        .fill(Palette.pill)
                        .frame(width: 90, height: 6)
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: max(5, 90 * Double(tally.count) / most), height: 6)
                        }
                        .accessibilityHidden(true)
                    Text(verbatim: Format.number(tally.count))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Palette.mute)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("payerFeatures")
    }
}

/// 53 weeks of days, a column a week and today at the end of the last: a used day in the accent, a paid day in ink.
private struct UseCalendar: View {
    var used: Set<Int>
    var paid: Set<Int>
    /// Today's row, 0 being the first day of the week.
    var todayRow: Int
    @Environment(\.accent) private var accent

    static let weeks = 53

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(Self.weeks)
            let gap = max(1, step * 0.18)
            for column in 0..<Self.weeks {
                for row in 0..<7 {
                    // Days before today: 0 at today's cell, counting back up the column and on through earlier weeks.
                    let ago = (Self.weeks - 1 - column) * 7 + todayRow - row
                    guard ago >= 0 else { continue }
                    let color = paid.contains(ago) ? Palette.ink : used.contains(ago) ? accent : Palette.track
                    let cell = CGRect(x: CGFloat(column) * step, y: CGFloat(row) * step, width: step - gap, height: step - gap)
                    context.fill(Path(roundedRect: cell, cornerRadius: (step - gap) * 0.25), with: .color(color))
                }
            }
        }
        .aspectRatio(CGFloat(Self.weeks) / 7, contentMode: .fit)
        .flipsForRightToLeftLayoutDirection(true)
        .accessibilityHidden(true)
    }
}

/// The surfaces of the project and the person's share of events on each: one bar split between them, each used one
/// with its share, then those never used on one line.
private struct SurfaceShare: View {
    var uses: [PayerActivity.Use]
    @Environment(\.accent) private var accent

    var body: some View {
        let total = Double(max(1, uses.reduce(0) { $0 + $1.count }))
        let used = uses.filter { $0.count > 0 }
        VStack(alignment: .leading, spacing: 10) {
            Text("用的端").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink)
            Canvas { context, size in
                let gap: CGFloat = 2
                let room = size.width - gap * CGFloat(max(0, used.count - 1))
                var x: CGFloat = 0
                for (index, use) in used.enumerated() {
                    let width = max(4, room * Double(use.count) / total)
                    context.fill(Path(CGRect(x: x, y: 0, width: min(width, size.width - x), height: size.height)), with: .color(color(index)))
                    x += width + gap
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            .flipsForRightToLeftLayoutDirection(true)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(used.enumerated()), id: \.offset) { index, use in
                    HStack(spacing: 8) {
                        Circle().fill(color(index)).frame(width: 8, height: 8)
                        Text(verbatim: use.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: share(Double(use.count) / total)).fontWeight(.bold).monospacedDigit()
                    }
                    .foregroundStyle(Palette.ink)
                    .accessibilityElement(children: .combine)
                }
                let unused = uses.filter { $0.count == 0 }.map(\.title)
                if !unused.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().strokeBorder(Palette.faint, lineWidth: 1.5).frame(width: 8, height: 8)
                        Text("没用过：\(unused.joined(separator: " · "))", comment: "The product's surfaces the customer never used, listed.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Palette.mute)
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.system(size: 13))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("payerSurfaces")
    }

    /// Ink, accent, then greys, most used first.
    private func color(_ index: Int) -> Color {
        [Palette.ink, accent, Palette.mute][safe: index] ?? Palette.faint
    }

    private func share(_ value: Double) -> String { value < 0.001 ? "<" + Format.percent(0.001) : Format.percent(value) }
}

/// The person's story from their first day: each payment, this order marked, what they used between them, and now.
/// Past five payments the middle ones fold, keeping the first, this order and the newest.
private struct PersonTimeline: View {
    var payer: Payer
    var currency: String
    var year: PayerActivity?
    @State private var unfolded = false
    @Environment(\.accent) private var accent

    private struct Step: Identifiable {
        enum Kind { case start, payment, order, refund, now, fold }
        var id: String
        var kind: Kind
        var title: String
        var meta: String
        var amount: String?
        var date: Date
        /// What came after it, before the next step.
        var gap: String?
    }

    var body: some View {
        let steps = self.steps
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 4) {
                        Circle()
                            .fill(dot(step.kind))
                            .frame(width: step.kind == .order ? 14 : 10, height: step.kind == .order ? 14 : 10)
                            .padding(.top, step.kind == .order ? 3 : 5)
                        if index < steps.count - 1 {
                            Rectangle().fill(Palette.line).frame(width: 2).frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 14)
                    .accessibilityHidden(true)
                    row(step).padding(.bottom, index < steps.count - 1 ? 18 : 0)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("payerTimeline")
    }

    @ViewBuilder
    private func row(_ step: Step) -> some View {
        if step.kind == .fold {
            Button(step.title) { withAnimation(.smooth(duration: 0.3)) { unfolded = true } }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .padding(.horizontal, 10)
                .frame(minHeight: 34)
                .background(Palette.pill, in: Capsule())
                .buttonStyle(TactilePressStyle(scale: 0.95))
        } else {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: step.title)
                        .font(.system(size: 15, weight: step.kind == .order ? .heavy : .semibold))
                        .foregroundStyle(Palette.ink)
                    if step.kind == .order {
                        Text("本单")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent, in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if let amount = step.amount {
                        Text(verbatim: amount)
                            .font(Typeface.number(20))
                            .foregroundStyle(step.kind == .refund ? Palette.bad : Palette.ink)
                            .lineLimit(1)
                    }
                }
                Text(verbatim: step.meta).font(.system(size: 12)).foregroundStyle(Palette.mute)
                if let gap = step.gap {
                    Text(verbatim: gap)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.top, 8)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func dot(_ kind: Step.Kind) -> Color {
        switch kind {
        case .order: accent
        case .payment: Palette.ink
        case .refund: Palette.bad
        case .start, .now, .fold: Palette.faint
        }
    }

    private var steps: [Step] {
        var steps = [Step(id: "start", kind: .start, title: String(localized: "第一次来"), meta: Format.date(payer.firstSeen), date: payer.firstSeen)]
        var count = payer.complete ? 0 : nil as Int?
        for payment in payer.payments.reversed() {
            let refund = payment.amount < 0
            if !refund { count = count.map { $0 + 1 } }
            let title = refund ? MoneyText.payment(.refund)
                : count.map { String(localized: "第 \($0) 次购买", comment: "The order is the customer's Nth purchase.") } ?? payment.product ?? MoneyText.payment(.purchase)
            let meta = [Format.date(payment.date), count != nil && !refund ? payment.product : nil].compactMap { $0 }.joined(separator: " · ")
            steps.append(Step(
                id: payment.id, kind: payment.id == payer.order.id ? .order : refund ? .refund : .payment, title: title, meta: meta,
                amount: Format.money(payment.amount, currency: currency), date: payment.date
            ))
        }
        if let year, let last = year.lastSeen, last > steps.last!.date {
            let recent = String(localized: "近 30 天用了 \(year.recentDays) 天", comment: "Days with use in the last 30 days.")
            steps.append(Step(id: "now", kind: .now, title: String(localized: "最近在用"), meta: Format.ago(last) + " · " + recent, date: last))
        }
        if let year {
            for index in steps.indices.dropLast() {
                let start = steps[index].date, end = steps[index + 1].date
                guard year.daysAgo(start) > year.daysAgo(end), let days = year.used(after: start, through: end) else { continue }
                steps[index].gap = String(localized: "之后\(Format.span(from: start, to: end))里用了 \(days) 天", comment: "Between two steps of the customer's story: the time, then the days with use in it.")
            }
        }
        return unfolded ? steps : fold(steps)
    }

    /// Past five payments, those between the first, this order and the newest become one step that unfolds them.
    private func fold(_ steps: [Step]) -> [Step] {
        let payments = steps.indices.filter { [.payment, .order, .refund].contains(steps[$0].kind) }
        guard payments.count > 5, let first = payments.first, let last = payments.last else { return steps }
        let kept = Set([first, last] + payments.filter { steps[$0].kind == .order })
        var folded: [Step] = []
        var run = 0
        for index in steps.indices {
            if payments.contains(index), !kept.contains(index) {
                run += 1
                continue
            }
            if run > 0 {
                folded[folded.count - 1].gap = nil
                folded.append(Step(id: "fold\(index)", kind: .fold, title: String(localized: "还有 \(run) 笔付款", comment: "Folded payments in the customer's story; tapping shows them."), meta: "", date: steps[index].date))
                run = 0
            }
            folded.append(steps[index])
        }
        return folded
    }
}

/// An order's customer's payments, newest first, this order highlighted.
struct PaymentList: View {
    var payer: Payer
    var currency: String
    /// PostHog's product names in place of RevenueCat's kinds of payment.
    var products = false
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(payer.payments) { payment in
                let current = payment.id == payer.order.id
                HStack {
                    Text(verbatim: label(payment))
                        .font(.system(size: 14, weight: current ? .bold : .regular))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(verbatim: Format.moment(payment.date))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mute)
                        .lineLimit(1)
                    Spacer()
                    Text(verbatim: Format.money(payment.amount, currency: currency))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(payment.amount < 0 ? Palette.bad : Palette.ink)
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 8)
                .background(current ? accent.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, -8)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func label(_ payment: Payer.Payment) -> String {
        products && payment.kind == .purchase ? payment.product ?? MoneyText.payment(.purchase) : MoneyText.payment(payment.kind)
    }
}
