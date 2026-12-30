import SnuffleKit
import SwiftUI

/// Refreshes as a barcode, each where its time falls: a wide bar for a sale, a bar for anything else new, a hairline
/// for nothing. Time runs left to right in every language, as the hours under it do.
struct RecapBarcode: View {
    enum Span {
        /// From the first refresh to the last, a day on its own.
        case fit
        /// Midnight to midnight, so days line up.
        case day
    }

    var looks: [RefreshLook]
    var span: Span
    var quiet: Color
    var hit: Color
    var sale: Color
    /// Bars' width against the 5, 2.6 and 1 pt of the app's own.
    var scale: CGFloat = 1

    var body: some View {
        Canvas { context, size in
            let first = span == .fit ? Double(looks.first?.minute ?? 0) : 0
            let last = span == .fit ? Double(looks.last?.minute ?? 0) : 1440
            // Wide bars last, over the narrow ones they touch.
            for (width, color, chosen) in [
                (1, quiet, looks.filter { !$0.isHit }), (2.6, hit, looks.filter { $0.isHit && !$0.isSale }), (5, sale, looks.filter(\.isSale))
            ] as [(CGFloat, Color, [RefreshLook])] {
                for look in chosen {
                    let place = last > first ? (Double(look.minute) - first) / (last - first) : 0.5
                    let x = 2.5 * scale + place * (size.width - 5 * scale)
                    context.fill(Path(CGRect(x: x - width * scale / 2, y: 0, width: width * scale, height: size.height)), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The colours of a week's barcodes on their ground: the accent marks sales where it shows, on ink.
struct RecapBarColors {
    var quiet: Color
    var hit: Color
    var sale: Color

    init(accent: Color, dark: Bool) {
        quiet = dark ? Color(hex: 0x77776F) : Palette.onAccent.opacity(0.5)
        hit = Palette.ink
        sale = dark ? accent : Palette.ink
    }
}

/// Seven days of barcodes under one another, the hours they share, and what the bars mean. `scale` 1 is the app's page.
struct RecapWeekChart: View {
    var week: WeekRecap
    var colors: RecapBarColors
    var rowHeight: CGFloat
    var spacing: CGFloat
    var scale: CGFloat = 1
    var today: Date?
    var pick: ((DayRecap) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(week.days, id: \.date) { day in
                if let pick, !day.looks.isEmpty {
                    Button { pick(day) } label: { row(day).contentShape(Rectangle()) }
                        .buttonStyle(TactilePressStyle(scale: 0.98, dim: 0.7))
                        .accessibilityIdentifier("recapWeekDay")
                } else {
                    row(day)
                }
            }
            // The hours, as wide as the bars.
            line(label: Text(verbatim: ""), count: Text(verbatim: "")) {
                HStack(spacing: 0) {
                    ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                        if hour > 0 { Spacer(minLength: 0) }
                        Text(hour == 0 ? String(localized: "0 点", comment: "The hour axis starts here: midnight. The hours after it are bare numbers: 6, 12, 18, 24.") : String(hour))
                    }
                }
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(Palette.ink2)
                .lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
            }
            .accessibilityHidden(true)
            legend.padding(.top, 4 * scale)
        }
    }

    private func row(_ day: DayRecap) -> some View {
        let ahead = today.map { day.date > $0 } ?? false
        return line(
            label: Text(verbatim: Format.weekdayName(day.date)).foregroundStyle(day.date == today ? Palette.ink : Palette.ink2),
            count: Text(verbatim: ahead ? "" : String(day.looks.count)).foregroundStyle(day.looks.isEmpty ? Palette.mute : Palette.ink)
        ) {
            RecapBarcode(looks: day.looks, span: .day, quiet: colors.quiet, hit: colors.hit, sale: colors.sale, scale: scale)
                .frame(height: rowHeight)
                .background { if day.looks.isEmpty { Capsule().fill(Palette.line).frame(height: 1) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Format.dayAndWeekday(day.date)))
        .accessibilityValue(Text(verbatim: ahead ? "" : String(localized: "\(day.looks.count) 次刷新") + " · " + RecapText.hits(day.hits)))
    }

    /// A row with the label's and the count's columns as wide as the widest.
    private func line(label: Text, count: Text, @ViewBuilder bars: () -> some View) -> some View {
        HStack(spacing: 10 * scale) {
            ZStack(alignment: .leading) {
                ForEach(week.days, id: \.date) { Text(verbatim: Format.weekdayName($0.date)).hidden().accessibilityHidden(true) }
                label
            }
            .font(.system(size: 13 * scale, weight: .semibold))
            bars().frame(maxWidth: .infinity)
            ZStack(alignment: .trailing) {
                Text(verbatim: String((week.days.map(\.looks.count).max() ?? 0) > 99 ? 888 : 88)).hidden().accessibilityHidden(true)
                count
            }
            .font(Typeface.number(24 * scale))
        }
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var legend: some View {
        HStack(spacing: 16 * scale) {
            mark(5, colors.sale, RecapText.sale)
            mark(2.6, colors.hit, String(localized: "有新增", comment: "Legend: this refresh found something new, no sale."))
            mark(1, colors.quiet, RecapText.nothing)
        }
        .font(.system(size: 12 * scale, weight: .semibold))
        .foregroundStyle(Palette.ink2)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private func mark(_ width: CGFloat, _ color: Color, _ text: String) -> some View {
        HStack(spacing: 6 * scale) {
            Rectangle().fill(color).frame(width: width * scale, height: 13 * scale)
            Text(verbatim: text)
        }
    }
}
