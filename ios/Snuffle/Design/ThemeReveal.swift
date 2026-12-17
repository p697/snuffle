import UIKit

/// The app's colours changing in one frame look like a cut. A picture of the screen as it was, laid over it and taken
/// away around a point, turns the change into light: going out, the old screen shrinks into the point; coming on, the
/// new one spreads from it. With no point, or with Reduce Motion, the picture fades.
@MainActor
enum ThemeReveal {
    /// Whether the phone itself is dark, whatever the app's windows are set to.
    static var systemDark: Bool {
        // The scene follows the phone; the app's own setting overrides only its windows.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.traitCollection.userInterfaceStyle == .dark
    }

    /// Lays the picture over the screen, makes `change`, then takes the picture away: into `center` for `dark`,
    /// from it otherwise.
    static func run(around center: CGPoint?, dark: Bool, change: @escaping () -> Void) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
              let cover = window.snapshotView(afterScreenUpdates: false) else {
            change()
            return
        }
        cover.frame = window.bounds
        cover.isUserInteractionEnabled = false
        window.addSubview(cover)
        change()
        guard let center, !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut]) {
                cover.alpha = 0
            } completion: { _ in
                cover.removeFromSuperview()
            }
            return
        }
        let bounds = window.bounds
        let far = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                   CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)]
            .map { hypot($0.x - center.x, $0.y - center.y) }.max() ?? 1000
        // Going out, the old screen is what is left inside the circle; coming on, what is left outside it.
        func path(_ radius: CGFloat) -> CGPath {
            let circle = UIBezierPath(arcCenter: center, radius: max(0.5, radius), startAngle: 0, endAngle: 2 * .pi, clockwise: true)
            guard !dark else { return circle.cgPath }
            let outside = UIBezierPath(rect: bounds.insetBy(dx: -2, dy: -2))
            outside.append(circle)
            return outside.cgPath
        }
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.fillRule = .evenOdd
        let from = dark ? far : 0.5, to = dark ? 0.5 : far
        mask.path = path(to)
        cover.layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { cover.removeFromSuperview() }
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = path(from)
        animation.toValue = path(to)
        // Going out accelerates into the bulb; coming on flickers first, then bursts out and settles.
        animation.duration = dark ? 0.4 : 0.45
        animation.beginTime = CACurrentMediaTime() + (dark ? 0 : 0.08)
        animation.fillMode = .backwards
        animation.timingFunction = dark
            ? CAMediaTimingFunction(controlPoints: 0.55, 0.055, 0.675, 0.19)
            : CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1)
        mask.add(animation, forKey: "reveal")
        CATransaction.commit()
    }
}
