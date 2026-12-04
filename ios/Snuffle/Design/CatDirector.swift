import SwiftUI

/// Where the one cat can be. It sits in one seat at a time and jumps between seats (`CatStage`).
nonisolated enum CatSeat: Hashable {
    /// Behind the refresh button, where it lives.
    case home
    /// Beside the status line of 问问's newest answer.
    case answer(UUID)
    /// On the top edge of 问问's input while the person types.
    case composer
    /// On 「回答好了」 above the tab bar, for an answer that came back while 问问 was not in front.
    case landed
    /// On the card that asks before 问问's first question.
    case consent

    /// A seat on 问问's page, gone from the screen when another tab is in front.
    var inAsk: Bool {
        switch self {
        case .answer, .composer, .consent: true
        case .home, .landed: false
        }
    }
}

/// What the cat follows: the app's state, read by `CatCues`, and two things the director keeps itself.
nonisolated struct CatInputs: Equatable {
    var askInFront = false
    /// The keyboard is up over 问问.
    var typingInAsk = false
    /// A refresh runs, or the cat still reacts to the last one.
    var refreshing = false
    /// The question being answered in the conversation 问问 has open.
    var answering: UUID?
    /// Any question is being answered: away from it, the cat thinks at home.
    var thinking = false
    /// The newest turn of the conversation 问问 has open, while it has a line for the cat (`AskTurn.hasCatLine`).
    var newest: UUID?
    var landedShown = false
    var consentShown = false
    /// The answer it stays beside once done, until the person does something else (the director's).
    var stayingWith: UUID?
    /// The newest answer's line is in view, settled a moment after a scroll (the director's).
    var answerInView = true
}

/// Decides where the one cat is: which seat draws it, when it jumps and where to. Seats draw it while it sits; the
/// stage draws it in the air. Nothing here runs per frame.
@Observable
final class CatDirector {
    /// Where it sits, or sat before the jump under way.
    private(set) var seat: CatSeat = .home
    /// Where it is going; the same as `seat` once it is there.
    private(set) var target: CatSeat = .home
    /// In the air; the stage draws it until it lands.
    private(set) var flight: CatFlight?
    /// Bumped each time it lands, so the seat catches it.
    private(set) var landings = 0
    /// Which way the last jump went, -1 (left) to 1, for the landing's lean.
    private(set) var lastDirection: Double = 0
    /// Faded out between two seats it does not jump between (Reduce Motion, or a seat that never showed up).
    private(set) var faded = false
    /// Up over the button to leave home, or just back.
    private(set) var poppedOut = false
    /// The paywall is up and plays its own cat, so home shows none.
    private(set) var panels = 0
    private(set) var inputs = CatInputs()

    /// Seats on screen now, from the stage.
    @ObservationIgnored var onStage: Set<CatSeat> = []
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored private var move: Task<Void, Never>?
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var viewing: Task<Void, Never>?

    /// Debug builds launched with `-catProbe` let UI tests find every cat drawn (`CatProbe`).
    static let probe: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-catProbe")
        #else
        false
        #endif
    }()

    /// The seat for a moment of the app: what the person is doing now, then whatever is still going, else home.
    static func seat(for inputs: CatInputs) -> CatSeat {
        if inputs.consentShown, inputs.askInFront { return .consent }
        if inputs.typingInAsk, inputs.answering == nil { return .composer }
        if inputs.refreshing { return .home }
        if let turn = inputs.answering {
            return inputs.askInFront && inputs.answerInView ? .answer(turn) : .home
        }
        if inputs.landedShown { return .landed }
        if let turn = inputs.stayingWith, inputs.askInFront, inputs.answerInView { return .answer(turn) }
        return .home
    }

    // MARK: Following the app

    func update(_ new: CatInputs) {
        let old = inputs
        var next = new
        next.stayingWith = old.stayingWith
        next.answerInView = old.answerInView
        // A new question's line, or another conversation's, counts as in view until it reports.
        if new.newest != old.newest || (new.answering != nil && new.answering != old.answering) {
            viewing?.cancel()
            next.answerInView = true
        }
        // Done while it sat beside it: it stays,
        if let done = old.answering, new.answering == nil, new.newest == done, target == .answer(done) {
            next.stayingWith = done
        }
        // until the person leaves 问问, types, refreshes, asks again or opens another conversation.
        if !new.askInFront || new.typingInAsk || (new.refreshing && !old.refreshing) || new.answering != nil || new.newest != next.stayingWith {
            next.stayingWith = nil
        }
        apply(next)
    }

    /// The person opened the conversation of 「回答好了」: the cat goes with them to its answer once 问问 is in front, if
    /// its line is in view there. Still open in 问问, the conversation is where it was left.
    func stay(with turn: UUID) {
        inputs.stayingWith = turn
        if turn != inputs.newest { inputs.answerInView = true }
    }

    /// From the line of the open conversation's newest answer, followed even while the cat is elsewhere. Where it
    /// first shows counts at once (a conversation opened at its bottom, the line far above); after that, as it
    /// scrolls, the cat leaves a second after the line goes out of view and comes back once it has stayed in view for
    /// 0.6 s, so scrolling back and forth does not set it jumping.
    func answerSeen(_ turn: UUID, _ visible: Bool, first: Bool = false) {
        guard turn == inputs.newest || turn == inputs.answering || turn == inputs.stayingWith else { return }
        viewing?.cancel()
        guard visible != inputs.answerInView else { return }
        if first { return answerInView(visible) }
        viewing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(visible ? 0.6 : 1))
            guard !Task.isCancelled else { return }
            self?.answerInView(visible)
        }
    }

    private func answerInView(_ visible: Bool) {
        var next = inputs
        next.answerInView = visible
        apply(next)
    }

    func panelOpened() { panels += 1 }
    func panelClosed() { panels = max(0, panels - 1) }

    private func apply(_ next: CatInputs) {
        if next != inputs { inputs = next }
        go(to: Self.seat(for: next))
    }

    // MARK: Moving

    /// Jumps to a seat on screen, else fades across; in the air it turns toward the new seat.
    private func go(to destination: CatSeat) {
        guard destination != target else { return }
        target = destination
        move?.cancel()
        if let flight {
            self.flight = CatFlight(from: flight.from, to: destination, fromHidden: flight.fromHidden, turning: flight.id)
            return
        }
        // Turned back before it left.
        if destination == seat {
            faded = false
            poppedOut = false
            return
        }
        let from = seat
        move = Task { [weak self] in await self?.travel(from: from, to: destination) }
    }

    private func travel(from: CatSeat, to destination: CatSeat) async {
        // A seat that is just appearing (a new answer's line, 「回答好了」) gets a moment to be laid out.
        for _ in 0..<6 where !onStage.contains(destination) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled else { return }
        // An answer whose line never came on screen is out of view, too far up a long conversation to be laid out.
        if case .answer = destination, !onStage.contains(destination) { return answerInView(false) }
        if reduceMotion || !onStage.contains(destination) {
            withAnimation(.easeOut(duration: 0.12)) { faded = true }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            seat = destination
            poppedOut = false
            withAnimation(.easeIn(duration: 0.18)) { faded = false }
            return
        }
        faded = false
        // From its ear tips at home, it comes up over the button first.
        let homeShown = onStage.contains(.home)
        if from == .home, homeShown, !(inputs.refreshing || inputs.thinking || poppedOut) {
            poppedOut = true
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
        }
        // Leaving a page that just went (another tab came to the front), it leaps from where it sat.
        let fromHidden = from.inAsk ? !inputs.askInFront : from == .home ? !homeShown : !onStage.contains(from)
        flight = CatFlight(from: from, to: destination, fromHidden: fromHidden)
    }

    /// From the stage, once the jump's time is up.
    func landed(_ id: UUID, direction: Double) {
        guard let flight, flight.id == id else { return }
        self.flight = nil
        seat = flight.to
        lastDirection = direction
        landings += 1
        settle?.cancel()
        guard seat == .home else {
            poppedOut = false
            return
        }
        // Back home it stays up a moment, then sinks to its ear tips.
        poppedOut = true
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled, let self, seat == .home, self.flight == nil else { return }
            poppedOut = false
        }
    }

    // MARK: What seats draw

    /// This seat draws the cat now.
    func sitting(at seat: CatSeat) -> Bool { flight == nil && self.seat == seat && !(seat == .home && panels > 0) }

    /// The seat keeps room for the cat: it is there, on its way, or just leaving.
    func expected(at seat: CatSeat) -> Bool { target == seat || self.seat == seat }

    /// Changes each time it lands on this seat, for the seat's catch.
    func landingToken(at seat: CatSeat) -> Int { flight == nil && self.seat == seat ? landings : 0 }

    /// The cat at home: the refresh's own choreography; out on the button thinking while an answer is found out of
    /// sight; up while it leaves or just came back.
    func homeState(_ refresh: CatState) -> CatState {
        var state = refresh
        if inputs.thinking, seat == .home, !refresh.out {
            state.out = true
            state.sniffing = target == .home
        }
        if poppedOut { state.out = true }
        return state
    }
}

/// A jump from one seat to another. One that turned in the air starts where the last one had got to.
nonisolated struct CatFlight: Equatable, Identifiable {
    var id = UUID()
    var from: CatSeat
    var to: CatSeat
    /// What hid the cat at `from` is gone from the screen, so nothing covers it as it leaves.
    var fromHidden = false
    var turning: UUID?
}

// MARK: - Seats

/// Where a seat holds the cat, in the stage's space: its chin, its head's width, and what hides it below the seat's
/// edge.
nonisolated struct CatPerch: Equatable {
    var chin: CGPoint
    var width: CGFloat
    var cover: Cover?

    enum Cover: Equatable {
        /// Below this line is the seat's edge.
        case below(CGFloat)
        /// The refresh button: below its middle and its top half.
        case button(CGRect)
    }

    /// The head's frame for this chin and width.
    var head: CGRect {
        let unit = width / CatGeometry.size.width
        return CGRect(x: chin.x - width / 2, y: chin.y - CatGeometry.chin.y * unit, width: width, height: CatGeometry.size.height * unit)
    }
}

/// How a seat holds the cat in its bounds.
nonisolated enum CatPlace: Equatable {
    /// Behind the refresh button, which is the bounds.
    case button
    /// Peeking over the top edge of the bounds, its middle `x` in from their leading side (from the trailing side
    /// when negative).
    case edge(width: CGFloat, x: CGFloat)
    /// Sitting in the bounds, which are its head.
    case free

    /// The head's width behind a button this wide.
    static func buttonHead(_ size: CGFloat) -> CGFloat { size * 0.78 }

    /// Seated and out, its chin on the edge.
    func perch(in bounds: CGRect) -> CatPerch {
        let below = CatGeometry.chin.y - CatGeometry.Rim.out
        switch self {
        case .button:
            let width = Self.buttonHead(bounds.width)
            return CatPerch(chin: CGPoint(x: bounds.midX, y: bounds.minY + below * width / CatGeometry.size.width), width: width, cover: .button(bounds))
        case .edge(let width, let x):
            let middle = x >= 0 ? bounds.minX + x : bounds.maxX + x
            return CatPerch(chin: CGPoint(x: middle, y: bounds.minY + below * width / CatGeometry.size.width), width: width, cover: .below(bounds.minY))
        case .free:
            return CatPerch(chin: CGPoint(x: bounds.midX, y: bounds.minY + CatGeometry.chin.y * bounds.width / CatGeometry.size.width), width: bounds.width)
        }
    }
}

nonisolated struct CatSpot {
    var bounds: Anchor<CGRect>
    var place: CatPlace
}

/// Every seat on screen, collected for the stage.
nonisolated struct CatSpots: PreferenceKey {
    static let defaultValue: [CatSeat: CatSpot] = [:]

    static func reduce(value: inout [CatSeat: CatSpot], nextValue: () -> [CatSeat: CatSpot]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Reports this view as a seat, held as `place` says, while `active`.
    func catSpot(_ seat: CatSeat, _ place: CatPlace, active: Bool = true) -> some View {
        anchorPreference(key: CatSpots.self, value: .bounds) { active ? [seat: CatSpot(bounds: $0, place: place)] : [:] }
    }

    /// A seat on this view's top edge: while the cat sits here its head is behind the view and its paws over the
    /// edge, its middle `x` in from the leading side (from the trailing side when negative).
    func catPerch(_ seat: CatSeat, width: CGFloat, x: CGFloat) -> some View {
        modifier(CatPerchSeat(seat: seat, width: width, x: x))
    }
}

private struct CatPerchSeat: ViewModifier {
    var seat: CatSeat
    var width: CGFloat
    var x: CGFloat
    @Environment(CatDirector.self) private var director

    func body(content: Content) -> some View {
        let sitting = director.sitting(at: seat)
        let alignment: Alignment = x >= 0 ? .topLeading : .topTrailing
        let shift = x >= 0 ? x - width / 2 : x + width / 2
        content
            .background(alignment: alignment) {
                CatCatch(token: director.landingToken(at: seat), direction: director.lastDirection) { motion in
                    if sitting {
                        PeekingCat(state: CatState(out: true), width: width, motion: motion)
                            .opacity(director.faded ? 0 : 1)
                    }
                }
                .frame(width: width)
                .offset(x: shift)
            }
            .overlay(alignment: alignment) {
                CatPaws(out: sitting && !director.faded, width: width)
                    .offset(x: shift, y: -width * CatPaws.flatDrop)
            }
            .catSpot(seat, .edge(width: width, x: x))
    }
}

/// The cat beside the status line of an answer. The line makes room only while the cat is there or on its way.
struct CatSlot: View {
    var turn: UUID
    /// Still looking for the answer, before any words.
    var sniffing = false
    @Environment(CatDirector.self) private var director
    @State private var reported = false

    static let width: CGFloat = 26

    var body: some View {
        let seat = CatSeat.answer(turn)
        let room = director.expected(at: seat)
        CatCatch(token: director.landingToken(at: seat), direction: director.lastDirection) { motion in
            if director.sitting(at: seat) {
                CatHead(state: CatState(out: true, sniffing: sniffing), width: Self.width, motion: motion)
                    .opacity(director.faded ? 0 : 1)
            }
        }
        .frame(width: Self.width, height: Self.width * CatGeometry.size.height / CatGeometry.size.width)
        .catSpot(seat, .free, active: room)
        // Half of it within the scroll view, reported from when it first shows.
        .onGeometryChange(for: Bool.self) { proxy in
            guard let clip = proxy.bounds(of: .scrollView) else { return true }
            let frame = proxy.frame(in: .local)
            return min(frame.maxY, clip.maxY) - max(frame.minY, clip.minY) >= frame.height / 2
        } action: { visible in
            director.answerSeen(turn, visible, first: !reported)
            reported = true
        }
        // Closed, the head's place stays at the line's start.
        .frame(width: room ? Self.width : 0, alignment: .leading)
        .padding(.trailing, room ? 8 : 0)
        .animation(.snappy(duration: 0.25), value: room)
    }
}

/// A seat catching the cat as it lands: squashed, leaning back from the jump with its ears flung up, all springing
/// back.
struct CatCatch<Content: View>: View {
    var token: Int
    var direction: Double
    @ViewBuilder var content: (CatMotion) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            content(CatMotion())
        } else {
            // Each starts at its impact at once and springs back from rest: a ramp up to it would hand the spring
            // the ramp's speed and fling it far past.
            KeyframeAnimator(initialValue: CatMotion(), trigger: token) { motion in
                content(motion)
            } keyframes: { _ in
                KeyframeTrack(\.squash) {
                    MoveKeyframe(0.2)
                    SpringKeyframe(0, duration: 0.7, spring: Spring(mass: 1, stiffness: 320, damping: 16), startVelocity: 0)
                }
                KeyframeTrack(\.tilt) {
                    MoveKeyframe(-11 * direction)
                    SpringKeyframe(0, duration: 0.7, spring: Spring(mass: 1, stiffness: 180, damping: 13), startVelocity: 0)
                }
                KeyframeTrack(\.ears) {
                    MoveKeyframe(-9)
                    SpringKeyframe(0, duration: 0.7, spring: Spring(mass: 1, stiffness: 200, damping: 14), startVelocity: 0)
                }
            }
        }
    }
}

// MARK: - The jump

/// A jump between two perches: a crouch, then an arc whose top clears both ends, the head stretching as it goes,
/// leaning the way it goes, ears back and eyes ahead. The end is read again every frame, so a seat still moving (the
/// input riding up with the keyboard) is landed on.
nonisolated struct CatJump: Equatable {
    var start: CatPerch
    var duration: Double

    static let crouch = 0.11

    init(start: CatPerch, end: CatPerch) {
        self.start = start
        duration = min(0.78, 0.34 + hypot(end.chin.x - start.chin.x, end.chin.y - start.chin.y) / 1500)
    }

    var total: Double { Self.crouch + duration }

    struct Frame {
        var chin: CGPoint
        var width: CGFloat
        var motion: CatMotion
        var cover: CatPerch.Cover?
    }

    func frame(at elapsed: Double, to end: CatPerch) -> Frame {
        let a = start.chin, d = end.chin
        func toward(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let length = max(1, hypot(x, y))
            return CGPoint(x: x / length, y: y / length)
        }
        if elapsed < Self.crouch {
            let k = elapsed / Self.crouch
            let crouch = CatMotion(squash: 0.13 * (1 - (1 - k) * (1 - k)), look: toward(d.x - a.x, d.y - a.y))
            return Frame(chin: a, width: start.width, motion: crouch, cover: start.cover)
        }
        let t = min(1, (elapsed - Self.crouch) / duration)
        let smooth = t * t * (3 - 2 * t)
        let height = min(150, max(36, 0.28 * hypot(d.x - a.x, d.y - a.y)))
        // Its top clears the taller of the two heads.
        let reach = (CatGeometry.chin.y - 8) * 0.3 / CatGeometry.size.width
        let control = CGPoint(x: (a.x + d.x) / 2, y: min(a.y - reach * start.width, d.y - reach * end.width) - height)
        let u = 0.6 * t + 0.4 * smooth
        let x = (1 - u) * (1 - u) * a.x + 2 * (1 - u) * u * control.x + u * u * d.x
        let y = (1 - u) * (1 - u) * a.y + 2 * (1 - u) * u * control.y + u * u * d.y
        let wave = cos(.pi * t)
        let motion = CatMotion(
            squash: -0.14 * wave * wave,
            tilt: 11 * direction(to: end) * wave,
            ears: 9 * wave,
            look: hypot(d.x - x, d.y - y) > 4 ? toward(d.x - x, d.y - y) : CGPoint(x: 0, y: 0.3)
        )
        return Frame(chin: CGPoint(x: x, y: y), width: start.width + (end.width - start.width) * smooth, motion: motion, cover: t < 0.3 ? start.cover : t > 0.62 ? end.cover : nil)
    }

    /// Which way it goes, -1 (left) to 1.
    func direction(to end: CatPerch) -> Double { min(1, max(-1, (end.chin.x - start.chin.x) / 120)) }
}

/// Over the tabs: draws the cat while it is in the air, between the seats' places collected as preferences.
struct CatStage: View {
    var spots: [CatSeat: CatSpot]
    @Environment(CatDirector.self) private var director
    @State private var trip: Trip?
    /// Where each seat was last seen, for a jump from a seat that just went (「回答好了」 tapped, another tab).
    @State private var seen = Seen()

    struct Trip: Equatable {
        var flight: CatFlight
        var jump: CatJump
        var start: Date
    }

    final class Seen {
        var perches: [CatSeat: CatPerch] = [:]
    }

    var body: some View {
        GeometryReader { proxy in
            let perches = spots.mapValues { $0.place.perch(in: proxy[$0.bounds]) }
            ZStack(alignment: .topLeading) {
                Color.clear
                if let trip, let end = perches[trip.flight.to] ?? seen.perches[trip.flight.to] {
                    FlyingCat(trip: trip, end: end)
                }
            }
            .onChange(of: perches, initial: true) { _, perches in remember(perches) }
            .onChange(of: director.flight, initial: true) { _, flight in begin(flight, perches) }
        }
        .task(id: trip?.flight.id) {
            guard let trip else { return }
            try? await Task.sleep(for: .seconds(max(0, trip.jump.total - Date.now.timeIntervalSince(trip.start))))
            guard !Task.isCancelled else { return }
            let direction = seen.perches[trip.flight.to].map(trip.jump.direction(to:)) ?? 0
            director.landed(trip.flight.id, direction: direction)
        }
        .allowsHitTesting(false)
    }

    private func remember(_ perches: [CatSeat: CatPerch]) {
        director.onStage = Set(perches.keys)
        seen.perches.merge(perches) { $1 }
        // Answers come and go; only the one it is at or going to is worth keeping.
        for seat in Array(seen.perches.keys) where perches[seat] == nil {
            if case .answer = seat, seat != director.seat, seat != director.target { seen.perches[seat] = nil }
        }
    }

    private func begin(_ flight: CatFlight?, _ perches: [CatSeat: CatPerch]) {
        guard let flight else {
            trip = nil
            return
        }
        let now = Date.now
        guard let end = perches[flight.to] ?? seen.perches[flight.to] else {
            director.landed(flight.id, direction: 0)
            return
        }
        // Turned in the air: the new arc leaves from where the last one had got to, without a crouch.
        if let turning = flight.turning, let trip, trip.flight.id == turning, let last = perches[trip.flight.to] ?? seen.perches[trip.flight.to] {
            let here = trip.jump.frame(at: now.timeIntervalSince(trip.start), to: last)
            let start = CatPerch(chin: here.chin, width: here.width)
            self.trip = Trip(flight: flight, jump: CatJump(start: start, end: end), start: now.addingTimeInterval(-CatJump.crouch))
        } else if var start = perches[flight.from] ?? seen.perches[flight.from] {
            if flight.fromHidden || perches[flight.from] == nil { start.cover = nil }
            trip = Trip(flight: flight, jump: CatJump(start: start, end: end), start: now)
        } else {
            director.landed(flight.id, direction: 0)
        }
    }
}

private struct FlyingCat: View {
    var trip: CatStage.Trip
    var end: CatPerch

    var body: some View {
        TimelineView(.animation) { context in
            let frame = trip.jump.frame(at: max(0, context.date.timeIntervalSince(trip.start)), to: end)
            let head = CatPerch(chin: frame.chin, width: frame.width).head
            CatHead(state: CatState(out: true), width: frame.width, motion: frame.motion)
                .position(x: head.midX, y: head.midY)
                .mask { CatCover(cover: frame.cover).fill() }
        }
    }
}

/// Where the cat shows: everywhere but behind the seat it leaves or lands on.
nonisolated private struct CatCover: Shape {
    var cover: CatPerch.Cover?

    func path(in rect: CGRect) -> Path {
        let all = rect.insetBy(dx: -400, dy: -400)
        switch cover {
        case nil:
            return Path(all)
        case .below(let y):
            return Path(CGRect(x: all.minX, y: all.minY, width: all.width, height: y - all.minY))
        case .button(let button):
            // Above the button's middle, less its top half.
            let r = button.width / 2, c = CGPoint(x: button.midX, y: button.midY), k: CGFloat = 0.5523
            var path = Path()
            path.move(to: CGPoint(x: all.minX, y: all.minY))
            path.addLine(to: CGPoint(x: all.maxX, y: all.minY))
            path.addLine(to: CGPoint(x: all.maxX, y: c.y))
            path.addLine(to: CGPoint(x: c.x + r, y: c.y))
            path.addCurve(to: CGPoint(x: c.x, y: c.y - r), control1: CGPoint(x: c.x + r, y: c.y - k * r), control2: CGPoint(x: c.x + k * r, y: c.y - r))
            path.addCurve(to: CGPoint(x: c.x - r, y: c.y), control1: CGPoint(x: c.x - k * r, y: c.y - r), control2: CGPoint(x: c.x - r, y: c.y - k * r))
            path.addLine(to: CGPoint(x: all.minX, y: c.y))
            path.closeSubpath()
            return path
        }
    }
}

// MARK: - Cues

/// Reads what the cat follows from the app for the director. A view of its own, so a streaming answer redraws only
/// this and not the root.
struct CatCues: View {
    var tab: Tab
    var typing: Bool
    var landedShown: Bool
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(CatDirector.self) private var director
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let newest = ask.openId.flatMap { ask.conversation($0) }?.turns.last
        let inputs = CatInputs(
            askInFront: tab == .ask,
            typingInAsk: typing && tab == .ask,
            refreshing: model.isRefreshing || model.cat.out,
            answering: newest.flatMap { $0.isRunning ? $0.id : nil },
            thinking: ask.isAnswering,
            newest: newest.flatMap { $0.hasCatLine ? $0.id : nil },
            landedShown: landedShown,
            consentShown: ask.openId == nil && (!ask.consented || ask.waiting != nil)
        )
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: reduceMotion, initial: true) { _, value in director.reduceMotion = value }
            .onChange(of: inputs, initial: true) { _, value in director.update(value) }
    }
}
