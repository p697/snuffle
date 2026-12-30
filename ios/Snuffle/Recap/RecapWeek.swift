import SnuffleKit
import SwiftUI

/// A week's refreshes, a barcode a day, on ink. A day opens its receipt.
struct RecapWeek: View {
    var recap: WeekRecap
    var today: Date
    var pick: (DayRecap) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @Environment(\.adaptive) private var adaptive

    private static let catWidth: CGFloat = 92

    var body: some View {
        let short = adaptive.isShortHeight
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    Text(verbatim: String(recap.count))
                        .font(Typeface.number(short ? 72 : 100))
                        .foregroundStyle(accent)
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: RecapText.refreshes(recap.count))
                        Text(verbatim: RecapText.hits(recap.hits))
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Spacer(minLength: Self.catWidth + 4)
                }
                .padding(.top, short ? 4 : 10)
                .padding(.bottom, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("recapWeekCount")
                edge
                RecapWeekChart(week: recap, colors: RecapBarColors(accent: accent, dark: true), rowHeight: short ? 30 : 38, spacing: short ? 6 : 9, today: today, pick: pick)
                    .padding(.top, short ? 14 : 22)
                if recap.count > 0 {
                    Text(verbatim: RecapText(model).total(recap.users, recap.money, sales: recap.days.reduce(0) { $0 + $1.sales }))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .padding(.top, short ? 14 : 22)
                        .accessibilityIdentifier("recapWeekTotal")
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("recapWeek")
    }

    /// The line the cat looks over.
    private var edge: some View {
        Rectangle()
            .fill(Palette.faint)
            .frame(height: 2)
            .background(alignment: .topTrailing) {
                PeekingCat(state: CatState(out: true, watching: true), width: Self.catWidth, touchable: true).catEndsBelowEdge(1).padding(.trailing, 10)
            }
            .overlay(alignment: .topTrailing) {
                CatPaws(out: true, width: Self.catWidth).offset(y: -Self.catWidth * CatPaws.flatDrop).padding(.trailing, 10)
            }
    }
}
