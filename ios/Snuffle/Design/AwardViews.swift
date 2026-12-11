import SnuffleKit
import SwiftUI

/// What an award says: its big figure, what it counts, and when the cat brought it.
struct AwardText {
    var award: Award

    init(_ award: Award) { self.award = award }

    /// "1,000", "$100", "+312", "★★★★★".
    var headline: String {
        switch award.kind {
        case .users(let mark), .subscriptions(let mark), .ratings(let mark, _): Format.number(mark)
        case .mrr(let mark): Format.money(Double(mark), currency: award.currency ?? "USD")
        case .firstRevenue(let amount): amount.map { Format.money($0, currency: award.currency ?? "USD") } ?? "#1"
        case .bestDay(let users, _): Format.delta(users: users)
        case .firstFiveStar: "★★★★★"
        }
    }

    /// What the figure counts: 累计用户, MRR, 第一笔收入….
    var label: String {
        switch award.kind {
        case .users: Metric.totalUsers.title
        case .subscriptions: Metric.activeSubscriptions.title
        case .mrr: Metric.mrr.title
        case .firstRevenue: String(localized: "第一笔收入")
        case .bestDay: String(localized: "新用户最多的一天")
        case .firstFiveStar: String(localized: "第一个五星评分")
        case .ratings(_, let store): String(localized: "\(store.displayName) 评分人数", comment: "How many people rated an app on a store, under the number on an award. The store's name is App Store or Google Play.")
        }
    }

    /// Since when a best day is the best: "自 11/1 起".
    var since: String? {
        guard case .bestDay(_, let since) = award.kind else { return nil }
        return String(localized: "自 \(Format.day(since)) 起", comment: "Under the best-day label on an award: the day Snuffle began watching, so the best since then.")
    }

    /// "2026年12月7日 · 第 37 次刷新".
    var footer: String {
        let date = Format.date(award.date)
        guard let refresh = award.refresh, refresh > 0 else { return date }
        return date + " · " + String(localized: "第 \(refresh) 次刷新", comment: "On an award, after its date: which refresh brought it, counting every refresh since the app was installed.")
    }

    /// The award read out in one line, for VoiceOver.
    var spoken: String {
        [String(localized: "奖状"), award.projectName, label, headline, since].compactMap(\.self).joined(separator: ", ")
    }
}

/// An award's card, tilted above the refresh button where the cat brought it. A tap opens its certificate.
struct AwardCard: View {
    var award: Award
    var project: Project?
    var open: () -> Void
    var close: () -> Void

    var body: some View {
        let text = AwardText(award)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let project { ProjectBadge(project: project, size: 14) }
                    Text(verbatim: award.projectName + " · " + text.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.mute)
                        .lineLimit(1)
                }
                .padding(.trailing, 22)
                Text(verbatim: text.headline)
                    .font(Typeface.number(40))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Palette.card)
                    .shadow(color: Palette.shadow.opacity(0.18), radius: 14, y: 8)
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2.5))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(text.spoken))
        .accessibilityIdentifier("catAward")
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.mute)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TactilePressStyle(scale: 0.88, dim: 0.7))
            .accessibilityLabel(Text("关闭"))
            .accessibilityIdentifier("catAwardClose")
            .offset(x: 4, y: -4)
        }
        .frame(maxWidth: 240)
        .fixedSize(horizontal: false, vertical: true)
        .rotationEffect(.degrees(-3))
    }
}

/// An award on its certificate, the whole screen in the accent: the cat lies on top of it purring, a heart rising
/// over its head. Paper and ink in either appearance: it is a thing, not a page. 晒一晒 opens the share panel over it.
struct AwardCertificate: View {
    var award: Award
    var project: Project?
    /// Just brought, so it is taken (收下); from the wall, only looked at again.
    var brought = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive
    @Environment(AppModel.self) private var model
    @Environment(CatDirector.self) private var director: CatDirector?
    @State private var shown = false
    @State private var share: ShareRequest?
    @State private var woreKeepsake = false

    private static let ink = Color(hex: 0x121210)
    private static let catWidth: CGFloat = 112

    private var keepsake: CatKeepsake? { award.kind.keepsake }

    private var previewLook: CatLook {
        var look = model.catLook
        if let keepsake, woreKeepsake || keepsake.isWorn(in: look) {
            keepsake.apply(to: &look)
        }
        return look
    }

    var body: some View {
        let text = AwardText(award)
        ZStack {
            accent.ignoresSafeArea()
            Confetti(shown: shown || reduceMotion)
            VStack(spacing: 0) {
                Spacer(minLength: adaptive.isShortHeight ? 12 : 24)
                certificate(text)
                    .padding(.top, Self.catWidth * (adaptive.isShortHeight ? 0.6 : 0.72))
                    .scaleEffect(shown || reduceMotion ? 1 : 0.86)
                    .opacity(shown || reduceMotion ? 1 : 0)
                Spacer(minLength: adaptive.isShortHeight ? 12 : 24)
                HStack(spacing: 10) {
                    Button { share = ShareRequest(moment: .award(award), entry: .milestone) } label: {
                        Label("晒一晒", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryButtonStyle(filled: false))
                    .accessibilityIdentifier("awardShare")
                    Button(brought ? String(localized: "收下") : String(localized: "完成")) { dismiss() }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("awardTake")
                }
            }
            .readableWidth(520, active: adaptive.isRegularWidth)
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .disableVerticalToolbarIfAvailable()
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("awardCertificate")
        // Outside the certificate's light paper: the panel follows the phone's appearance.
        .sheet(item: $share) { request in ShareSheet(request: request) }
        .onAppear {
            director?.panelOpened()
            withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { shown = true }
        }
        .onDisappear { director?.panelClosed() }
        .task {
            // A purr under the finger while it settles on the certificate.
            let feedback = model.feedback
            feedback.cheer()
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                feedback.purr()
            }
        }
    }

    private func certificate(_ text: AwardText) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let project { ProjectBadge(project: project, size: 18) }
                Text(verbatim: award.projectName)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
            }
            Text(verbatim: text.headline)
                .font(Typeface.number(76))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .padding(.top, 6)
            Text(text.label)
                .font(.system(size: 16, weight: .bold))
            if let since = text.since {
                Text(since).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.mute)
            }
            Text(text.footer)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.mute)
                .padding(.top, 10)
            if let keepsake {
                keepsakeStrip(keepsake)
                    .padding(.top, 12)
            }
        }
        .foregroundStyle(Self.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .accessibilityElement(children: .contain)
        .background(alignment: .top) {
            // The cat behind the top edge, its chin on it.
            ZStack(alignment: .top) {
                PeekingCat(state: CatState(out: true, petted: !reduceMotion), width: Self.catWidth, look: previewLook)
                    .overlay(alignment: .topTrailing) { RisingHeart(still: reduceMotion).offset(x: 14, y: -Self.catWidth * 0.62) }
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Self.ink, lineWidth: 3))
        .overlay(alignment: .top) {
            CatPaws(out: true, width: Self.catWidth, kneading: !reduceMotion, coat: previewLook.coat)
                .offset(y: -Self.catWidth * CatPaws.flatDrop)
        }
    }

    private func keepsakeStrip(_ keepsake: CatKeepsake) -> some View {
        let wearing = woreKeepsake || keepsake.isWorn(in: model.settings.catLook)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(keepsake.headline)
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(Self.ink)
                Text("已放进「猫猫的样子」")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.mute)
            }
            Spacer(minLength: 6)
            if wearing {
                Text("已戴上")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.mute)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            } else {
                Button("马上戴上") {
                    woreKeepsake = true
                    model.feedback.cheer()
                    model.update { keepsake.apply(to: &$0.catLook) }
                    Analytics.catLookSaved(model.settings.catLook, accent: model.settings.accent)
                }
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Self.ink, in: Capsule())
                .buttonStyle(TactilePressStyle(scale: 0.94))
                .accessibilityIdentifier("awardWearKeepsake")
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(hex: 0xE4E4DE)).frame(height: 1)
        }
    }
}

/// A heart rising from the purring cat and fading, again and again; held still with Reduce Motion.
private struct RisingHeart: View {
    var still: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(paused: still || scenePhase != .active)) { context in
            let t = still ? 0.35 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            Image(systemName: "heart.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color(hex: 0x121210))
                .scaleEffect(0.6 + 0.5 * min(1, t * 3))
                .offset(y: -26 * t)
                .opacity(t < 0.7 ? 1 : (1 - t) / 0.3)
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}

/// A few bits of paper around the certificate, popping out when it opens.
private struct Confetti: View {
    var shown: Bool

    /// Where each bit sits as a fraction of the screen, its size, turn and colour (ink or white).
    private static let bits: [(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, turn: Double, ink: Bool, round: Bool)] = [
        (0.08, 0.14, 10, 10, 20, true, false), (0.86, 0.18, 8, 14, -25, false, false), (0.16, 0.30, 12, 7, 40, false, false),
        (0.92, 0.36, 9, 9, 0, true, true), (0.06, 0.62, 12, 8, 35, false, false), (0.9, 0.7, 10, 10, -15, true, false),
        (0.78, 0.09, 7, 7, 0, false, true), (0.24, 0.08, 8, 12, -30, true, false),
    ]

    var body: some View {
        GeometryReader { proxy in
            ForEach(Self.bits.indices, id: \.self) { index in
                let bit = Self.bits[index]
                Group {
                    if bit.round {
                        Circle().fill(bit.ink ? Color(hex: 0x121210) : .white)
                    } else {
                        Rectangle().fill(bit.ink ? Color(hex: 0x121210) : .white)
                    }
                }
                .frame(width: bit.w, height: bit.h)
                .rotationEffect(.degrees(bit.turn))
                .scaleEffect(shown ? 1 : 0.2)
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.5, dampingFraction: 0.55).delay(0.05 * Double(index)), value: shown)
                .position(x: proxy.size.width * bit.x, y: proxy.size.height * bit.y)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
