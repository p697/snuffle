import SwiftUI
import UIKit

extension View {
    /// A project's place on screen while a refresh reveals it: on its turn (`CardStage.loading`) it lifts, with a
    /// stroke running round its outline. Every page that shows projects uses it, so the reveal reads the same wherever
    /// the refresh is watched. `bleed` lets a row inside a card group lift as a card of its own without moving.
    func refreshLift(_ stage: CardStage, cornerRadius: CGFloat, bleed: CGFloat = 0) -> some View {
        modifier(RefreshLift(lifted: stage == .loading, cornerRadius: cornerRadius, bleed: bleed))
    }
}

private struct RefreshLift: ViewModifier {
    var lifted: Bool
    var cornerRadius: CGFloat
    var bleed: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, bleed)
            .background {
                // Keep the shadow on the rounded rectangle alone so CA never rasterizes the full card subtree offscreen.
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Palette.card)
                    .shadow(color: Palette.shadow.opacity(lifted ? (colorScheme == .dark ? 0.6 : 0.16) : 0), radius: 17, y: 14)
            }
            .overlay {
                if lifted {
                    OutlineTrace(cornerRadius: cornerRadius, colorScheme: colorScheme, reduceMotion: reduceMotion)
                }
            }
            .scaleEffect(lifted && !reduceMotion ? 1.02 : 1)
            .padding(.horizontal, -bleed)
            .zIndex(lifted ? 1 : 0)
            .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.3, dampingFraction: 0.7), value: lifted)
    }
}

/// A short ink stroke running round a card's outline while its numbers are read. Driven by Core Animation on the render
/// server so 120 Hz card lifting uses zero main-thread CPU. With Reduce Motion the whole outline is drawn, still.
private struct OutlineTrace: UIViewRepresentable {
    var cornerRadius: CGFloat
    var colorScheme: ColorScheme
    var reduceMotion: Bool

    func makeUIView(context: Context) -> OutlineTraceView { OutlineTraceView() }

    func updateUIView(_ view: OutlineTraceView, context: Context) {
        view.update(cornerRadius: cornerRadius, reduceMotion: reduceMotion)
    }
}

private final class OutlineTraceView: UIView {
    private let primary = CAShapeLayer()
    private let wrap = CAShapeLayer()
    private var cornerRadius: CGFloat = 24
    private var reduceMotion = false
    private var lastBounds: CGRect = .zero
    private let inset: CGFloat = 1.25
    private static let length: Double = 0.16
    private static let duration: CFTimeInterval = 1.6

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for shape in [primary, wrap] {
            shape.fillColor = nil
            shape.lineWidth = 2.5
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
        applyStrokeColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyStrokeColor()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        rebuildPath()
    }

    func update(cornerRadius: CGFloat, reduceMotion: Bool) {
        let radiusChanged = self.cornerRadius != cornerRadius
        let motionChanged = self.reduceMotion != reduceMotion
        self.cornerRadius = cornerRadius
        self.reduceMotion = reduceMotion
        applyStrokeColor()
        if radiusChanged { rebuildPath() }
        if motionChanged || primary.animation(forKey: "trace") == nil && !reduceMotion {
            applyAnimations()
        }
    }

    private func applyStrokeColor() {
        let cgColor = UIColor(Palette.ink).resolvedColor(with: traitCollection).cgColor
        primary.strokeColor = cgColor
        wrap.strokeColor = cgColor
    }

    private func rebuildPath() {
        guard bounds.width > inset * 2, bounds.height > inset * 2 else { return }
        let path = RoundedRectangle(cornerRadius: max(0, cornerRadius - inset), style: .continuous)
            .path(in: bounds.insetBy(dx: inset, dy: inset)).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        primary.frame = bounds
        wrap.frame = bounds
        primary.path = path
        wrap.path = path
        CATransaction.commit()
    }

    private func applyAnimations() {
        primary.removeAllAnimations()
        wrap.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reduceMotion {
            primary.strokeStart = 0
            primary.strokeEnd = 1
            wrap.strokeStart = 0
            wrap.strokeEnd = 0
            wrap.opacity = 0
            CATransaction.commit()
            return
        }
        primary.strokeStart = 0
        primary.strokeEnd = CGFloat(Self.length)
        wrap.strokeStart = 0
        wrap.strokeEnd = 0
        wrap.opacity = 0
        CATransaction.commit()

        let split = 1.0 - Self.length
        let startAnim = CABasicAnimation(keyPath: "strokeStart")
        startAnim.fromValue = 0.0
        startAnim.toValue = 1.0

        let endAnim = CAKeyframeAnimation(keyPath: "strokeEnd")
        endAnim.values = [Self.length, 1.0, 1.0]
        endAnim.keyTimes = [0.0, NSNumber(value: split), 1.0]

        let primaryGroup = CAAnimationGroup()
        primaryGroup.animations = [startAnim, endAnim]
        primaryGroup.duration = Self.duration
        primaryGroup.repeatCount = .infinity
        primaryGroup.isRemovedOnCompletion = false
        primary.add(primaryGroup, forKey: "trace")

        let wrapEnd = CAKeyframeAnimation(keyPath: "strokeEnd")
        wrapEnd.values = [0.0, 0.0, Self.length]
        wrapEnd.keyTimes = [0.0, NSNumber(value: split), 1.0]

        let wrapOpacity = CAKeyframeAnimation(keyPath: "opacity")
        wrapOpacity.values = [0.0, 1.0, 1.0]
        wrapOpacity.keyTimes = [0.0, NSNumber(value: split), 1.0]
        wrapOpacity.calculationMode = .discrete

        let wrapGroup = CAAnimationGroup()
        wrapGroup.animations = [wrapEnd, wrapOpacity]
        wrapGroup.duration = Self.duration
        wrapGroup.repeatCount = .infinity
        wrapGroup.isRemovedOnCompletion = false
        wrap.add(wrapGroup, forKey: "trace")
    }
}
