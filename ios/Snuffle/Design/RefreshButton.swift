import SnuffleKit
import SwiftUI

/// The big yellow button with the cat's home behind it: a flat circle and the arrow. While refreshing the arrow spins
/// and is its own progress, then turns into a tick. Ten minutes after the last refresh the cat starts flicking an ear:
/// worth another sniff. The cat is here unless it went to 问问 (`CatDirector`). Held, the button plays with it
/// (`CatPlay`).
struct RefreshButton: View {
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @Environment(CatDirector.self) private var director
    @Environment(CatPlay.self) private var play
    @GestureState private var held = false
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat = 92
    /// The tab in front: a project page open on it is read first.
    var tab: Tab = .today
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let head = CatPlace.buttonHead(size)
        ZStack(alignment: .top) {
            HomePeekingCat(head: head)
            button
            HomeCatPaws(head: head)
            if play.envelope {
                Envelope()
                    .offset(y: head * CatPaws.roundDrop - 6)
                    .transition(.scale(scale: 0.3, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: play.envelope)
        .frame(width: size, height: size)
        .catSpot(.home, .button)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CatPlay.space)) } action: { play.button = $0 }
    }

    /// The cat may play: at home, nothing else going on.
    private var free: Bool {
        !model.isRefreshing && model.cat == CatState(ducking: model.cat.ducking)
            && director.sitting(at: .home) && director.reaction == nil && !director.poppedOut
    }

    private var button: some View {
        let done = model.refreshDone
        return Button(action: refresh) {
            face(done: done)
        }
        // Shaken from inside while the cat rummages for a gift.
        .keyframeAnimator(initialValue: 0.0, trigger: play.wobble) { content, angle in
            content.rotationEffect(.degrees(angle))
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-6, duration: 0.07)
                CubicKeyframe(4, duration: 0.12)
                CubicKeyframe(0, duration: 0.09)
            }
        }
        // Alongside the button's own press, so a tap refreshes as before.
        .simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(CatPlay.space))
                .updating($held) { _, held, _ in held = true }
                .onChanged { play.touch($0.location, free: free) }
        )
        .onChange(of: held) { _, held in if !held { play.released() } }
        .accessibilityAction(named: Text("摸摸 Snuffle")) { play.petForAccessibility(free: free) }
        // Fires when the finger lifts on the button. Sliding away releases the cat without toggling the refresh.
        .buttonStyle(RefreshPressStyle(accent: accent, chased: play.phase == .chase) { isPressing in
            if isPressing {
                model.pressBegan()
            } else {
                model.pressEnded()
            }
        })
        .accessibilityLabel(model.canStopRefresh ? Text("停止刷新") : Text("刷新全部项目"))
        .accessibilityIdentifier("refreshButton")
    }

    private func face(done: Bool) -> some View {
        let heart = play.heart
        return ZStack {
            ProgressArrow(
                progress: model.isRefreshing ? model.refreshProgress : nil,
                spinning: model.isRefreshing && !reduceMotion && scenePhase == .active
            )
            .scaleEffect(done || heart != nil ? 0.2 : 1)
            .opacity(done || heart != nil ? 0 : 1)
            FillingHeart(fill: heart ?? 0)
                .scaleEffect(heart != nil ? 1 : 0.2)
                .opacity(heart != nil ? 1 : 0)
            RefreshTick()
                .stroke(Palette.onAccent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .scaleEffect(done ? 1 : 0.2)
                .opacity(done ? 1 : 0)
        }
        .frame(width: size * 0.43, height: size * 0.43)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: done)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: heart != nil)
        .frame(width: size, height: size)
    }

    private func refresh() {
        guard play.takeTap() else { return }
        let desk = tab == .today ? sheets.deskProject : nil
        model.tapRefresh(first: desk ?? model.openProjects[tab])
    }
}

/// The heart the arrow turns into while the cat is petted, filling from the bottom.
private struct FillingHeart: View {
    var fill: Double

    var body: some View {
        ZStack {
            Image(systemName: "heart.fill")
                .resizable().scaledToFit()
                .mask { Rectangle().scaleEffect(x: 1, y: fill, anchor: .bottom) }
            Image(systemName: "heart")
                .resizable().scaledToFit()
                .fontWeight(.semibold)
        }
        .foregroundStyle(Palette.onAccent)
        .padding(1)
        .accessibilityHidden(true)
    }
}

/// The letter the cat brings up from inside the button.
private struct Envelope: View {
    var body: some View {
        ZStack {
            Image(systemName: "envelope.fill").foregroundStyle(Palette.card)
            Image(systemName: "envelope").foregroundStyle(Palette.ink)
        }
        .font(.system(size: 20, weight: .medium))
        .rotationEffect(.degrees(-8))
        .accessibilityHidden(true)
    }
}

/// Isolated from `RefreshButton.body` so 120 Hz laser-gaze updates only invalidate the peeking cat.
private struct HomePeekingCat: View {
    var head: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(CatDirector.self) private var director
    @Environment(CatPlay.self) private var play

    var body: some View {
        let home = director.sitting(at: .home)
        let cat = play.cat ?? director.homeState(model.cat)
        CatCatch(token: director.landingToken(at: .home), direction: director.lastDirection) { motion in
            if home {
                // Readiness changes once between refreshes. Wake at that deadline.
                let charged = model.lastRefresh?.addingTimeInterval(AppModel.chargeDuration) ?? .distantPast
                TimelineView(.explicit([Date.distantPast, charged])) { context in
                    // A short hop keeps the chin close to the paws on the curved rim.
                    PeekingCat(state: cat, ready: context.date >= charged && !model.isRefreshing, width: head, hopLimit: 7, motion: motion)
                        .opacity(director.faded ? 0 : 1)
                }
            }
        }
    }
}

private struct HomeCatPaws: View {
    var head: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(CatDirector.self) private var director
    @Environment(CatPlay.self) private var play

    var body: some View {
        let home = director.sitting(at: .home)
        let cat = play.cat ?? director.homeState(model.cat)
        // Down the rim's curve a little, where the paws sit either side of the chin.
        CatPaws(out: home && cat.out && !director.faded, width: head, kneading: cat.petted)
            .offset(y: head * CatPaws.roundDrop)
    }
}

/// Draw the press directly from the button's touch state; the callback drives the cat and haptics.
private struct RefreshPressStyle: ButtonStyle {
    let accent: Color
    let chased: Bool
    let changed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let visualPressed = pressed && !chased
        return configuration.label
            .background {
                Circle().fill(accent)
                    .shadow(color: Palette.shadow.opacity(visualPressed ? 0.14 : 0.18), radius: visualPressed ? 4 : 10, y: visualPressed ? 2 : 6)
                    .overlay(Circle().fill(Palette.onAccent.opacity(visualPressed ? 0.15 : 0)))
            }
            .scaleEffect(visualPressed ? 0.94 : 1)
            .animation(visualPressed ? .easeOut(duration: 0.08) : .spring(response: 0.32, dampingFraction: 0.56), value: visualPressed)
            .contentShape(Circle())
            .onChange(of: pressed) { _, isPressing in changed(isPressing) }
    }
}

/// The render server turns the arrow and grows its arc even while SwiftUI is laying out new card values.
private struct ProgressArrow: UIViewRepresentable {
    let progress: Double?
    let spinning: Bool

    func makeUIView(context: Context) -> RefreshArrowView { RefreshArrowView() }

    func updateUIView(_ view: RefreshArrowView, context: Context) {
        view.update(progress: progress, spinning: spinning)
    }
}

final class RefreshArrowView: UIView {
    private let head = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for part in [head, arc] {
            part.fillColor = nil
            part.strokeColor = UIColor(Palette.onAccent).cgColor
            part.lineWidth = 2.4
            part.lineCap = .round
            part.lineJoin = .round
        }
        layer.addSublayer(head)
        head.addSublayer(arc)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        head.frame = bounds
        arc.frame = head.bounds
        head.path = RefreshArrow.head(in: head.bounds).cgPath
        arc.path = RefreshArrow.arc(in: arc.bounds).cgPath
        CATransaction.commit()
    }

    func update(progress: Double?, spinning: Bool) {
        // The arc spans 40° at the start and the full 315° after the last project.
        let start = CGFloat((1 - (progress ?? 1)) * 275 / 315)
        if arc.strokeStart != start {
            let grow = CABasicAnimation(keyPath: "strokeStart")
            grow.fromValue = arc.presentation()?.strokeStart ?? arc.strokeStart
            grow.toValue = start
            grow.duration = 0.3
            grow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arc.strokeStart = start
            arc.add(grow, forKey: "progress")
            CATransaction.commit()
        }
        if !spinning {
            head.removeAnimation(forKey: "spin")
        } else if head.animation(forKey: "spin") == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = 2 * Double.pi
            spin.duration = 0.8
            spin.repeatCount = .infinity
            head.add(spin, forKey: "spin")
        }
    }
}

/// The same 24-point arrow at rest and in motion. Only the arc is trimmed to show progress.
nonisolated struct RefreshArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Self.arc(in: rect)
        path.addPath(Self.head(in: rect))
        return path
    }

    static func arc(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        var path = Path()
        path.addArc(center: CGPoint(x: 12 * s, y: 12 * s), radius: 8 * s, startAngle: .zero, endAngle: .degrees(-45), clockwise: false)
        return path.offsetBy(dx: rect.minX, dy: rect.minY)
    }

    static func head(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        var path = Path()
        path.move(to: CGPoint(x: 20 * s, y: 4 * s))
        path.addLine(to: CGPoint(x: 20 * s, y: 8 * s))
        path.addLine(to: CGPoint(x: 16 * s, y: 8 * s))
        return path.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// The tick the arrow turns into when a refresh finishes, on the arrow's grid.
nonisolated struct RefreshTick: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        var path = Path()
        path.move(to: CGPoint(x: 7 * s, y: 12.5 * s))
        path.addLine(to: CGPoint(x: 10.5 * s, y: 16 * s))
        path.addLine(to: CGPoint(x: 17.5 * s, y: 8.5 * s))
        return path.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
