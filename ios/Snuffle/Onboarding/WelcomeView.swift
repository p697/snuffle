import SnuffleKit
import SwiftUI

/// First launch: a poster of what one refresh brings, with the cat peeking over the panel that offers
/// connecting a product or looking at sample data.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive
    @State private var adding = false
    @State private var cat = CatState()
    /// Which rows have rolled up to their number; until then they show a little less.
    @State private var arrived = Array(repeating: false, count: 3)

    private static func rows(_ arrived: [Bool]) -> [(value: String, label: String)] {
        [
            (Format.delta(users: arrived[0] ? 48 : 41), String(localized: "新用户")),
            (Format.delta(money: arrived[1] ? 300 : 260), String(localized: "收入")),
            (Format.number(arrived[2] ? 7 : 5), String(localized: "条评论待回复", comment: "Follows the big number of reviews to answer on a store-only project card."))
        ]
    }

    /// Room above the panel for the cat's head once it is out.
    private var catHeadroom: CGFloat { adaptive.isShortHeight ? 72 : 104 }

    private var colors: PosterColors { PosterColors(accent: accent, scheme: colorScheme) }

    var body: some View {
        Group {
            if adaptive.usesDualPane {
                HStack(spacing: max(20, adaptive.paneGap)) {
                    VStack(spacing: 0) {
                        header
                            .padding(.top, 16)
                        GeometryReader { geometry in
                            poster(height: geometry.size.height)
                        }
                        .padding(.top, 28)
                        .padding(.bottom, 20)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    VStack {
                        Spacer(minLength: 82)
                        panel(floatingCard: true)
                            .frame(maxWidth: 420)
                        Spacer(minLength: 24)
                    }
                    .padding(.trailing, 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    header
                        .padding(.top, 10)
                    GeometryReader { geometry in
                        poster(height: geometry.size.height)
                    }
                    .padding(.top, adaptive.isShortHeight ? 14 : 22)
                    .padding(.bottom, catHeadroom)
                    panel(floatingCard: false)
                }
            }
        }
        .background(colors.fill.ignoresSafeArea())
        .disableVerticalToolbarIfAvailable()
        .overlay {
            if adding {
                Rectangle()
                    .fill(.thinMaterial)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .animation(.easeOut(duration: 0.2), value: adding)
        .sheet(isPresented: $adding) { AddProjectFlow(model: model, offersDemo: true) }
        .task(id: adding) {
            if !adding { await play() }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(colors.ink)
                .frame(width: 24, height: 24)
                .overlay(RefreshArrow().stroke(colors.fill, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)).frame(width: 14, height: 14))
                .accessibilityHidden(true)
            Text(verbatim: "Snuffle")
                .font(.system(size: 17, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("示例")
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(colors.ink, lineWidth: 1.5))
                .accessibilityHidden(true)
        }
        .foregroundStyle(colors.ink)
        .frame(height: 28)
        .padding(.horizontal, 24)
    }

    /// Three ruled rows of giant numbers, as large as the screen allows (96 pt on a 6.1" phone).
    private func poster(height: CGFloat) -> some View {
        let rows = Self.rows(arrived)
        let size = min(96, max(44, (height - 2) / CGFloat(rows.count) - 12))
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                VStack(spacing: 0) {
                    Rectangle().fill(colors.ink).frame(height: 2)
                    // First baseline: an odometer's last baseline is the bottom of its hidden digit strip.
                    HStack(alignment: .firstTextBaseline) {
                        Odometer(text: row.value, size: size, color: colors.ink)
                        Spacer(minLength: 12)
                        Text(row.label)
                            .font(.system(size: min(19, max(15, size * 0.2)), weight: .bold))
                            .foregroundStyle(colors.ink)
                            .lineLimit(1)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                }
            }
            Rectangle().fill(colors.ink).frame(height: 2)
        }
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("示例：新增 48 位用户，收入 300 美元，7 条评论待回复")
    }

    private func panel(floatingCard: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("按一下，\n看看今天涨了多少")
                .font(Typeface.title(adaptive.isShortHeight && !floatingCard ? 26 : 30))
                .foregroundStyle(Palette.ink)
            Text("你所有产品的新增用户、收入和商店评论，一个按钮全部刷新。")
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            Button("连接我的产品") {
                adding = true
                Analytics.addProjectOpened(.welcome)
            }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("startConnecting")
                .padding(.top, adaptive.isShortHeight && !floatingCard ? 20 : 28)
            Button {
                model.feedback.tap()
                model.update { $0.demoMode = true }
            } label: {
                Text("先用示例数据看看")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TactilePressStyle(scale: 0.98, dim: 0.7))
            .accessibilityIdentifier("tryDemo")
            .padding(.top, 4)
        }
        .readableWidth(520, active: !floatingCard && adaptive.isRegularWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, adaptive.isShortHeight && !floatingCard ? 26 : 34)
        .padding(.bottom, floatingCard ? 20 : 8)
        .catPanel(cat, compact: adaptive.isShortHeight && !floatingCard, floatingCard: floatingCard)
    }

    /// Only its ears show at first; the right one flicks, it comes up for a sniff, and each row rolls up to its number
    /// on a sniff (`CatHead.sniffPhase`: two every 1.2 s, at 8% and 24%), then it grins and stays.
    private func play() async {
        guard !arrived.allSatisfy({ $0 }) else { return }
        if reduceMotion {
            arrived = [true, true, true]
            cat = CatState(out: true)
            return
        }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        cat.notice += 1
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        cat = CatState(out: true, sniffing: true, notice: cat.notice)
        // The second round's two sniffs and the third's first.
        var elapsed = 0
        for (index, at) in [1296, 1488, 2496].enumerated() {
            try? await Task.sleep(for: .milliseconds(at - elapsed))
            guard !Task.isCancelled else { return }
            elapsed = at
            arrived[index] = true
            model.feedback.tick(column: index)
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        cat = CatState(out: true, reaction: .glee, reactionToken: 1)
        try? await Task.sleep(for: .milliseconds(900))
        guard !Task.isCancelled else { return }
        cat = CatState(out: true)
    }
}
