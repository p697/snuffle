import SnuffleKit
import SwiftUI

/// The share button that comes out beside the cat on the refresh button after a refresh: an icon on the accent, the
/// same width in every language, so the header keeps its two buttons.
struct ShareBadge: View {
    var action: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Palette.onAccent)
                .offset(y: -1)
                .frame(width: 42, height: 42)
                .background(accent, in: Circle())
                .overlay(Circle().strokeBorder(Palette.onAccent.opacity(0.12)))
                .shadow(color: Palette.shadow.opacity(0.18), radius: 10, y: 4)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "分享今天的战报"))
        .accessibilityIdentifier("shareBadge")
    }
}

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

/// Reports a finger dragging anywhere in the window (a scroll), without taking part in any gesture.
struct ScrollWatch: UIViewRepresentable {
    var dragged: () -> Void

    func makeUIView(context: Context) -> Watcher { Watcher(dragged: dragged) }

    func updateUIView(_ view: Watcher, context: Context) { view.recognizer.dragged = dragged }

    static func dismantleUIView(_ view: Watcher, coordinator: ()) {
        view.recognizer.view?.removeGestureRecognizer(view.recognizer)
    }

    final class Watcher: UIView {
        let recognizer: Recognizer

        init(dragged: @escaping () -> Void) {
            recognizer = Recognizer(dragged: dragged)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    final class Recognizer: UIGestureRecognizer {
        var dragged: () -> Void
        private var start: CGPoint?

        init(dragged: @escaping () -> Void) {
            self.dragged = dragged
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            start = touches.first?.location(in: nil)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let start, let now = touches.first?.location(in: nil), hypot(now.x - start.x, now.y - start.y) > 12 else { return }
            self.start = nil
            dragged()
            state = .failed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func reset() { start = nil }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }
}
