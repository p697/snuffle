import SnuffleKit
import SwiftUI

/// The big yellow button with the cat's home behind it: a flat circle and the arrow. While refreshing the arrow spins
/// and is its own progress, then turns into a tick. Ten minutes after the last refresh the cat starts flicking an ear:
/// worth another sniff. The cat is here unless it went to 问问 (`CatDirector`).
struct RefreshButton: View {
    @Environment(AppModel.self) private var model
    @Environment(CatDirector.self) private var director
    @Environment(\.accent) private var accent
    var size: CGFloat = 92
    /// The tab in front: a project page open on it is read first.
    var tab: Tab = .today
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let head = CatPlace.buttonHead(size)
        let home = director.sitting(at: .home)
        let cat = director.homeState(model.cat)
        ZStack(alignment: .top) {
            CatCatch(token: director.landingToken(at: .home), direction: director.lastDirection) { motion in
                if home {
                    // Readiness changes once between refreshes. Wake at that deadline.
                    let charged = model.lastRefresh?.addingTimeInterval(AppModel.chargeDuration) ?? .distantPast
                    TimelineView(.explicit([Date.distantPast, charged])) { context in
                        PeekingCat(state: cat, ready: context.date >= charged && !model.isRefreshing, width: head, motion: motion)
                            .opacity(director.faded ? 0 : 1)
                    }
                }
            }
            button
            // Down the rim's curve a little, where the paws sit either side of the chin.
            CatPaws(out: home && cat.out && !director.faded, width: head)
                .offset(y: head * CatPaws.roundDrop)
        }
        .frame(width: size, height: size)
        .catSpot(.home, .button)
    }

    private var button: some View {
        let done = model.refreshDone
        return Button(action: refresh) {
            face(done: done)
        }
        // Fires when the finger lifts on the button. Sliding away releases the cat without toggling the refresh.
        .buttonStyle(RefreshPressStyle(accent: accent) { isPressing in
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
        ZStack {
            ProgressArrow(
                progress: model.isRefreshing ? model.refreshProgress : nil,
                spinning: model.isRefreshing && !done && scenePhase == .active
            )
            .scaleEffect(done ? 0.2 : 1)
            .opacity(done ? 0 : 1)
            RefreshTick()
                .stroke(Palette.onAccent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .scaleEffect(done ? 1 : 0.2)
                .opacity(done ? 1 : 0)
        }
        .frame(width: size * 0.43, height: size * 0.43)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: done)
        .frame(width: size, height: size)
    }

    private func refresh() {
        model.tapRefresh(first: model.openProjects[tab])
    }
}

/// Draw the press directly from the button's touch state; the callback drives the cat and haptics.
private struct RefreshPressStyle: ButtonStyle {
    let accent: Color
    let changed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .background {
                Circle().fill(accent)
                    .shadow(color: Palette.shadow.opacity(pressed ? 0.14 : 0.18), radius: pressed ? 4 : 10, y: pressed ? 2 : 6)
                    .overlay(Circle().fill(Palette.onAccent.opacity(pressed ? 0.15 : 0)))
            }
            .scaleEffect(pressed ? 0.94 : 1)
            .animation(pressed ? nil : .spring(response: 0.3, dampingFraction: 0.55), value: pressed)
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
