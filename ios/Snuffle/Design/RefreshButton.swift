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
    @State private var pressed = false
    @State private var spinStart = Date()

    var body: some View {
        let head = CatPlace.buttonHead(size)
        let home = director.sitting(at: .home)
        let cat = director.homeState(model.cat)
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ZStack(alignment: .top) {
                CatCatch(token: director.landingToken(at: .home), direction: director.lastDirection) { motion in
                    if home {
                        PeekingCat(state: cat, ready: isCharged(at: context.date) && !model.isRefreshing, width: head, motion: motion, touchable: true)
                            .opacity(director.faded ? 0 : 1)
                    }
                }
                button
                // Down the rim's curve a little, where the paws sit either side of the chin.
                CatPaws(out: home && cat.out && !director.faded, width: head)
                    .offset(y: head * CatPaws.roundDrop)
            }
            .frame(width: size, height: size)
        }
        .catSpot(.home, .button)
    }

    private var button: some View {
        let ink = StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
        let done = model.refreshDone
        return Button(action: refresh) {
            face(done: done, ink: ink)
                .shadow(color: Palette.shadow.opacity(pressed ? 0.14 : 0.18), radius: pressed ? 4 : 10, y: pressed ? 2 : 6)
                .scaleEffect(pressed ? 0.94 : 1)
                .animation(pressed ? .easeOut(duration: 0.08) : .spring(response: 0.3, dampingFraction: 0.55), value: pressed)
                .contentShape(Circle())
        }
        // Fires when the finger lifts on it, not when it slides away. It looks pressed only when the tap will do
        // something: not while a refresh is still reading its cards.
        .buttonStyle(PressTracking { isPressing in
            if isPressing {
                pressed = model.pressBegan()
            } else if pressed {
                pressed = false
                model.pressEnded()
            }
        })
        .accessibilityLabel(model.isRefreshing && !model.cardsLanded ? "正在刷新" : "刷新全部项目")
        .accessibilityIdentifier("refreshButton")
    }

    private func face(done: Bool, ink: StrokeStyle) -> some View {
        ZStack {
            Circle().fill(accent)
            ZStack {
                // Turned from the clock rather than a repeating animation, which keeps going after it is stopped.
                // Upright again at once when it stops, under the tick or after a failed refresh.
                TimelineView(.animation(paused: !model.isRefreshing)) { context in
                    RefreshArrow(sweep: arrowSweep)
                        .stroke(Palette.onAccent, style: ink)
                        .animation(.easeInOut(duration: 0.3), value: arrowSweep)
                        .rotationEffect(.degrees(spin(at: context.date)))
                }
                .scaleEffect(done ? 0.2 : 1)
                .opacity(done ? 0 : 1)
                RefreshTick()
                    .stroke(Palette.onAccent, style: ink)
                    .scaleEffect(done ? 1 : 0.2)
                    .opacity(done ? 1 : 0)
            }
            .frame(width: size * 0.43, height: size * 0.43)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: done)
        }
        .animation(.easeOut(duration: 0.2), value: model.isRefreshing)
        .onChange(of: model.isRefreshing) { _, refreshing in if refreshing { spinStart = .now } }
    }

    private func refresh() {
        Task { await model.refreshAll(first: model.openProjects[tab]) }
    }

    /// While refreshing the arrow shrinks to a short arc and grows back with each project read.
    private var arrowSweep: Double {
        model.isRefreshing ? 40 + 275 * model.refreshProgress : 315
    }

    /// One turn every 0.8 s while refreshing.
    private func spin(at date: Date) -> Double {
        guard model.isRefreshing else { return 0 }
        return date.timeIntervalSince(spinStart).truncatingRemainder(dividingBy: 0.8) / 0.8 * 360
    }

    private func isCharged(at date: Date) -> Bool {
        guard let last = model.lastRefresh else { return true }
        return date.timeIntervalSince(last) >= AppModel.chargeDuration
    }
}

/// Draws the label as it is and reports the finger going down and up, for the button's own press.
private struct PressTracking: ButtonStyle {
    let changed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, isPressing in changed(isPressing) }
    }
}

/// The circular refresh arrow from the design (24-point grid). `sweep` is how much of the circle its arc covers,
/// ending under the head; 315° is the full arrow.
nonisolated struct RefreshArrow: Shape {
    var sweep: Double = 315

    var animatableData: Double {
        get { sweep }
        set { sweep = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        var path = Path()
        path.addArc(center: CGPoint(x: 12 * s, y: 12 * s), radius: 8 * s, startAngle: .degrees(315 - sweep), endAngle: .degrees(-45), clockwise: false)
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
