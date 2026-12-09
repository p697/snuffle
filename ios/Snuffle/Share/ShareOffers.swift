import SnuffleKit
import SwiftUI

/// After a screenshot of the numbers: 「换成战报卡」 above the tab bar, with its ×. It leaves after six seconds; ignored
/// three times running, it stops coming until the share panel is used again.
struct ScreenshotOffer: View {
    var open: () -> Void
    var close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: "photo.badge.checkmark")
                        .font(.rowIcon)
                        .foregroundStyle(Palette.ink)
                    Text("换成战报卡")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.mute)
                }
                .padding(.leading, 16)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("screenshotOffer")
            CloseButton(action: close).accessibilityIdentifier("screenshotOfferClose")
        }
        .padding(.trailing, 4)
        .frame(height: 52)
        .background(Palette.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.line))
        .shadow(color: Palette.shadow.opacity(0.14), radius: 16, y: 8)
    }

    /// How many offers in a row went untouched (neither opened nor closed), and whether to offer again.
    enum Patience {
        static let key = "screenshotOffersIgnored"
        static let limit = 3

        static var offers: Bool { UserDefaults.standard.integer(forKey: key) < limit }
        static func ignored() { UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) + 1, forKey: key) }
        /// Opened, closed, or the panel used another way: the person knows it is there.
        static func reset() { UserDefaults.standard.removeObject(forKey: key) }
    }
}
