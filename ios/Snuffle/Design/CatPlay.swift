import SnuffleKit
import SwiftUI

/// Holding the refresh button plays with the cat behind it; a tap still refreshes. Held `peekAt` it peeks up at the
/// finger, and the lift no longer refreshes. At `petAt` it comes out to be petted, kneading the button and purring
/// while a heart in the button fills. Full at `fullAt`, it dives into the button, rummages, and brings back the day's
/// best news (`CatGift`), or a sock. A refresh that reaches a milestone sends it in the same way for its award
/// (`bring`). Dragged off the button after the peek, the finger becomes a laser dot: the cat
/// watches it and pounces whenever it stops, and goes home once the finger lifts. Timers here only step the phases;
/// frames are drawn only while something moves.
@MainActor
@Observable
final class CatPlay {
    enum Phase: Equatable {
        case idle
        /// Up to its eyes, watching the finger.
        case peek
        /// Out with its eyes shut, kneading; with a heart filling until the gift, after it just being petted.
        case pet
        /// Into the button for a gift and back up with it. Carries on after the finger lifts.
        case fetch
        /// Its last reaction, then back to rest.
        case after
        /// The finger is a laser dot.
        case chase
    }

    /// A gift on its card above the button: `gift` nil is the sock, for a day with nothing new.
    struct Card: Equatable, Identifiable {
        var id = UUID()
        var gift: CatGift?
        var project: Project?
    }

    /// How long a gift's card stays up.
    static let cardShown = 6.5
    /// How long the share button beside the refresh button waits.
    static let badgeShown = 30.0

    /// The cat away from home after the dot, drawn by `CatPlayLayer`.
    struct Chaser: Equatable {
        enum Move: Equatable {
            case sit
            /// Wiggling before a pounce.
            case wiggle
            /// In the air to `perch`.
            case jump(CatJump)

            var airborne: Bool {
                if case .jump = self { true } else { false }
            }
        }

        /// Where it sits, wiggles, or lands.
        var perch: CatPerch
        var move: Move
        var since = Date.now
        var state = CatState(out: true)
    }

    /// The tabs' space, where the finger, the button and the layer meet.
    static let space = "catPlay"
    static let peekAt = 0.45, petAt = 0.65, fullAt = 1.35
    /// How far from the button's middle the finger goes before it is a dot, or before the peek lets go of the press.
    static let reach: CGFloat = 62
    /// The dot sits this far above the finger, so the finger does not hide it.
    static let dotLift: CGFloat = 56

    private(set) var phase = Phase.idle
    /// The home cat while playing; nil leaves it to the refresh and the director.
    private(set) var cat: CatState?
    /// The button's heart, 0…1; nil shows the arrow.
    private(set) var heart: Double?
    /// Bumped to shake the button while the cat rummages inside.
    private(set) var wobble = 0
    /// The envelope between its paws, just brought up.
    private(set) var envelope = false
    private(set) var card: Card?
    /// A milestone it brought after a refresh, on its card above the button.
    private(set) var award: Award?
    /// The award open on its certificate.
    var certificate: Award?
    /// The share button beside the refresh button, after a manual refresh with no gift to bring.
    private(set) var badge = false
    /// Three paws on the other side of the button: the third day in a row (`StreakPaws`).
    private(set) var paws = false
    /// The laser dot, in `space`.
    private(set) var dot: CGPoint?
    private(set) var chaser: Chaser?

    /// The refresh button's frame in `space`.
    @ObservationIgnored var button: CGRect = .zero
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private weak var director: CatDirector?
    /// The drag on the button is under way, whether or not it still plays.
    @ObservationIgnored private var tracking = false
    /// The finger is down and the cat still answers it.
    @ObservationIgnored private var holding = false
    /// Until when the button's action is swallowed: the press played with the cat, so its lift does not refresh.
    /// Kept a moment past the lift, which may reach the button before or after the drag ends; never longer, since a
    /// quick tap's action can come before its drag begins.
    @ObservationIgnored private var swallowUntil: Date?
    /// Gifts brought this launch, so each comes once.
    @ObservationIgnored private var given: Set<String> = []
    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var purring: Task<Void, Never>?
    @ObservationIgnored private var hunt: Task<Void, Never>?
    @ObservationIgnored private var still: Task<Void, Never>?
    @ObservationIgnored private var cardTimer: Task<Void, Never>?
    @ObservationIgnored private var awardTimer: Task<Void, Never>?
    @ObservationIgnored private var badgeTimer: Task<Void, Never>?
    @ObservationIgnored private var pawsTimer: Task<Void, Never>?
    @ObservationIgnored private var heartDrain: Task<Void, Never>?
    @ObservationIgnored private var stillAt: CGPoint?
    @ObservationIgnored private var reactions = 0
    @ObservationIgnored private var chased = false

    func bind(model: AppModel, director: CatDirector) {
        self.model = model
        self.director = director
    }

    // MARK: The finger

    /// The drag on the button moved, or began: `free` says whether the cat may play now.
    func touch(_ finger: CGPoint, free: Bool) {
        if !tracking {
            tracking = true
            began(free: free)
            return
        }
        guard holding else { return }
        let off = hypot(finger.x - button.midX, finger.y - button.midY)
        switch phase {
        case .idle:
            // Slid off before the peek: an ordinary press let go.
            if off > Self.reach {
                holding = false
                script?.cancel()
            }
        case .peek, .pet:
            if off > Self.reach, !reduceMotion { startChase(finger) }
        case .chase:
            moveDot(finger)
        case .fetch, .after:
            break
        }
    }

    /// The finger lifted, or the system took the touch.
    func released() {
        tracking = false
        if swallowUntil != nil { swallowUntil = .now.addingTimeInterval(0.3) }
        guard holding else { return }
        holding = false
        switch phase {
        case .idle:
            script?.cancel()
        case .peek:
            script?.cancel()
            settle(.puzzled, for: 0.6)
        case .pet:
            script?.cancel()
            purring?.cancel()
            drainHeart()
            settle(.calm, for: 1.1)
        case .chase:
            endChase()
        case .fetch, .after:
            break
        }
    }

    /// The button's action asks first: false once the press played with the cat.
    func takeTap() -> Bool {
        defer { swallowUntil = nil }
        return (swallowUntil ?? .distantPast) <= .now
    }

    private func began(free: Bool) {
        swallowUntil = nil
        // Mid-fetch or on its way home, the button only waits.
        guard phase == .idle || phase == .after else {
            swallowUntil = .distantFuture
            return
        }
        guard free else { return }
        if phase == .after {
            cat = nil
            phase = .idle
        }
        holding = true
        director?.touched()
        script?.cancel()
        script = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.peekAt))
            guard !Task.isCancelled, let self else { return }
            peek()
            try? await Task.sleep(for: .seconds(Self.petAt - Self.peekAt))
            guard !Task.isCancelled else { return }
            pet()
            try? await Task.sleep(for: .seconds(Self.fullAt - Self.petAt))
            guard !Task.isCancelled else { return }
            fetch()
        }
    }

    // MARK: Petting

    private func peek() {
        swallowUntil = .distantFuture
        phase = .peek
        cat = CatState(gaze: CGPoint(x: 0, y: 0.5), nudge: 1, peeking: true)
        model?.feedback.poke()
    }

    private func pet() {
        heartDrain?.cancel()
        heartDrain = nil
        phase = .pet
        cat = CatState(out: true, petted: true)
        heart = 0
        withAnimation(.linear(duration: Self.fullAt - Self.petAt)) { heart = 1 }
        Analytics.catPlayed(.pet)
        purr()
    }

    /// A purr's beat about nine times a second, and a firmer one each time a paw comes down (`CatPaws.press`).
    private func purr() {
        purring?.cancel()
        purring = Task { [weak self] in
            var step = Int(Date.now.timeIntervalSinceReferenceDate / CatPaws.kneadStep)
            while !Task.isCancelled {
                guard let feedback = self?.model?.feedback else { return }
                let now = Int(Date.now.timeIntervalSinceReferenceDate / CatPaws.kneadStep)
                if now != step {
                    step = now
                    feedback.knead()
                } else {
                    feedback.purr()
                }
                try? await Task.sleep(for: .milliseconds(110))
            }
        }
    }

    private func drainHeart() {
        guard heart != nil else { return }
        heartDrain?.cancel()
        withAnimation(.easeOut(duration: 0.3)) { heart = 0 }
        heartDrain = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            if self?.heart == 0 { self?.heart = nil }
        }
    }

    // MARK: The gift

    private func fetch() {
        phase = .fetch
        purring?.cancel()
        rummage { [weak self] in
            guard let self else { return }
            let card = nextCard() ?? Card()
            show(card)
            Analytics.catPlayed(.gift, gift: card.gift?.kind.name ?? "sock")
        }
    }

    /// Down into the button, a rummage, and back up with an envelope that becomes what `reveal` shows; a look up at it,
    /// then more petting if the finger is still down, else back to rest.
    private func rummage(_ reveal: @escaping @MainActor () -> Void) {
        script = Task { [weak self] in
            guard let self else { return }
            // Down into the button.
            cat = CatState(ducking: true)
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            if !reduceMotion { wobble += 1 }
            for _ in 0..<2 {
                model?.feedback.rummage()
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
            }
            // Up with an envelope.
            heart = nil
            envelope = true
            reactions += 1
            cat = CatState(out: true, reaction: .cheer, reactionToken: reactions)
            model?.feedback.cheer()
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            envelope = false
            reveal()
            cat = CatState(out: true, gaze: CGPoint(x: 0, y: -0.9))
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            if holding {
                phase = .pet
                cat = CatState(out: true, petted: true)
                purr()
            } else {
                settle(.calm, for: 1.1)
            }
        }
    }

    /// The day's best news not brought yet, if any.
    private func nextCard() -> Card? {
        guard let model else { return nil }
        let projects = model.projects
        let gifts = CatGift.today(projects: projects, snapshots: model.cache.snapshots, reviews: model.cache.reviews)
        guard let gift = gifts.first(where: { !given.contains($0.id) }) else { return nil }
        given.insert(gift.id)
        return Card(gift: gift, project: projects.first { $0.id == gift.projectId })
    }

    private func show(_ card: Card) {
        dismissBadge()
        self.card = card
        AccessibilityNotification.Announcement(CatGiftCard.spoken(card)).post()
        cardTimer?.cancel()
        cardTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.cardShown))
            guard !Task.isCancelled, self?.card?.id == card.id else { return }
            self?.card = nil
        }
    }

    func dismissCard() {
        cardTimer?.cancel()
        card = nil
    }

    // MARK: Awards

    /// A refresh ended on a milestone (`AppModel.arrivedAward`), the cat staring at the cards: it dives into the button
    /// and comes back up with the award's card. Away from the button, the card comes up alone.
    func bring(_ award: Award) {
        Analytics.awardBrought(award.kind)
        dismissBadge()
        // The same news is not brought again as the day's gift.
        if case .users(let mark) = award.kind { given.insert("milestone:\(award.projectId):\(mark)") }
        guard phase == .idle || phase == .after, director?.seat == .home, director?.flight == nil else {
            show(award)
            return
        }
        script?.cancel()
        purring?.cancel()
        card = nil
        phase = .fetch
        rummage { [weak self] in self?.show(award) }
    }

    private func show(_ award: Award) {
        self.award = award
        AccessibilityNotification.Announcement(AwardText(award).spoken).post()
        awardTimer?.cancel()
        // It stays a while longer than a gift: it is worth opening, and it waits on the wall after.
        awardTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, self?.award?.id == award.id else { return }
            self?.award = nil
        }
    }

    /// Opens the award's certificate from its card.
    func openAward() {
        awardTimer?.cancel()
        certificate = award
        award = nil
    }

    func dismissAward() {
        awardTimer?.cancel()
        award = nil
    }

    /// After a manual refresh that went through, the share button comes out beside the refresh button, clear of the
    /// numbers: nothing is put over them. The day's news on a card is for holding the button. Not while the cat is at
    /// play or a card is up.
    func offerAfterRefresh() {
        guard phase == .idle, chaser == nil, card == nil, award == nil, certificate == nil else { return }
        badge = true
        Analytics.shareOffered(.refresh)
        badgeTimer?.cancel()
        badgeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.badgeShown))
            guard !Task.isCancelled else { return }
            self?.badge = false
        }
    }

    func dismissBadge() {
        badgeTimer?.cancel()
        badge = false
    }

    /// A refresh on the third day in a row is about to ask for a rating: a paw for each day stamps in beside the
    /// button, clear of the numbers, and goes once the question has had its moment. Not over a card or the chase.
    func stampStreak() {
        guard chaser == nil, card == nil, award == nil, certificate == nil else { return }
        paws = true
        pawsTimer?.cancel()
        pawsTimer = Task { [weak self] in
            try? await Task.sleep(for: StreakPaws.length + .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.paws = false
        }
    }

    func stamped() { model?.feedback.stamp() }

    /// VoiceOver's 「摸摸 Snuffle」: a moment's petting, then the gift.
    func petForAccessibility(free: Bool) {
        guard free, phase == .idle || phase == .after else { return }
        script?.cancel()
        phase = .pet
        cat = CatState(out: true, petted: true)
        Analytics.catPlayed(.pet)
        script = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fullAt - Self.petAt))
            guard !Task.isCancelled else { return }
            self?.fetch()
        }
    }

    /// One last face, then back to rest.
    private func settle(_ reaction: CatState.Reaction, for seconds: Double) {
        phase = .after
        purring?.cancel()
        reactions += 1
        cat = CatState(out: true, reaction: reaction, reactionToken: reactions)
        let token = reactions
        script = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, reactions == token else { return }
            cat = nil
            phase = .idle
        }
    }

    // MARK: The dot

    private func startChase(_ finger: CGPoint) {
        script?.cancel()
        purring?.cancel()
        drainHeart()
        phase = .chase
        model?.feedback.found()
        if !chased {
            chased = true
            Analytics.catPlayed(.chase)
        }
        moveDot(finger)
    }

    private func moveDot(_ finger: CGPoint) {
        let point = CGPoint(x: finger.x, y: finger.y - Self.dotLift)
        dot = point
        if chaser == nil {
            // From home it follows the dot with its eyes.
            let eyes = home.head
            cat = CatState(out: true, gaze: CGPoint(x: max(-1, min(1, (point.x - eyes.midX) / 140)), y: max(-1, min(1, (point.y - eyes.midY) / 140))))
        }
        if let stillAt, hypot(point.x - stillAt.x, point.y - stillAt.y) < 6 { return }
        stillAt = point
        still?.cancel()
        still = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled else { return }
            self?.pounce()
        }
    }

    /// The dot stopped: off it goes, unless it is already on it or in the air.
    private func pounce() {
        guard phase == .chase, holding, let target = dot, hunt == nil else { return }
        let from = chaser?.perch ?? home
        let paws = Self.pawsCenter(of: from)
        guard hypot(target.x - paws.x, target.y - paws.y) > (chaser == nil ? 90 : 30) else { return }
        if chaser == nil {
            director?.playTook()
            cat = nil
        }
        chaser = Chaser(perch: from, move: .wiggle)
        hunt = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let end = Self.perch(on: target)
            let jump = CatJump(start: from, end: end)
            chaser = Chaser(perch: end, move: .jump(jump))
            try? await Task.sleep(for: .seconds(jump.total))
            guard !Task.isCancelled else { return }
            chaser = Chaser(perch: end, move: .sit)
            model?.feedback.poke()
            hunt = nil
            if holding {
                // It may have moved on meanwhile.
                stillAt = nil
                if let dot { moveDot(CGPoint(x: dot.x, y: dot.y + Self.dotLift)) }
            } else {
                goHome()
            }
        }
    }

    private func endChase() {
        still?.cancel()
        stillAt = nil
        dot = nil
        if chaser == nil {
            hunt?.cancel()
            hunt = nil
            settle(.calm, for: 1.1)
        } else if hunt == nil {
            goHome()
        }
        // In the air, it lands first and then goes home (`pounce`).
    }

    /// It looks about for the dot, then jumps home.
    private func goHome() {
        guard let start = chaser else { return }
        reactions += 1
        chaser?.state = CatState(out: true, reaction: .look, reactionToken: reactions)
        hunt = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard let self, !Task.isCancelled else { return }
            let end = home
            let jump = CatJump(start: start.perch, end: end)
            chaser = Chaser(perch: end, move: .jump(jump))
            try? await Task.sleep(for: .seconds(jump.total))
            guard !Task.isCancelled else { return }
            chaser = nil
            hunt = nil
            director?.playReturned(direction: jump.direction(to: end))
            phase = .idle
        }
    }

    /// Something else needs the cat (a refresh, another seat, the app leaving): play stops where it is.
    func abort() {
        guard phase != .idle || chaser != nil else { return }
        for task in [script, purring, hunt, still, heartDrain] { task?.cancel() }
        heartDrain = nil
        hunt = nil
        holding = false
        stillAt = nil
        dot = nil
        envelope = false
        heart = nil
        cat = nil
        if chaser != nil {
            chaser = nil
            director?.playReturned(direction: 0)
        }
        phase = .idle
    }

    // MARK: Places

    private var home: CatPerch { CatPlace.button.perch(in: button) }

    /// The paws' middle under a perch's chin, as the button draws them (`CatPaws.roundDrop`).
    static func pawsCenter(of perch: CatPerch) -> CGPoint {
        let unit = perch.width / CatGeometry.size.width
        let top = perch.chin.y - (CatGeometry.chin.y - CatGeometry.Rim.out) * unit + perch.width * CatPaws.roundDrop
        return CGPoint(x: perch.chin.x, y: top + perch.width * 0.192 * 0.67 / 2)
    }

    /// Sitting on the dot, its paws over it.
    static func perch(on dot: CGPoint) -> CatPerch {
        let width = CatPlace.buttonHead(92)
        let probe = CatPerch(chin: dot, width: width)
        let paws = pawsCenter(of: probe)
        return CatPerch(chin: CGPoint(x: dot.x, y: dot.y + (dot.y - paws.y)), width: width)
    }
}

/// Over the tabs: the dot, the cat while it chases it, the gift's card and an award's, and the award's certificate.
struct CatPlayLayer: View {
    @Binding var tab: Tab
    @Environment(CatPlay.self) private var play
    @Environment(AppModel.self) private var model
    @Environment(CatDirector.self) private var director
    @Environment(RootSheets.self) private var sheets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var play = play
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(CatPlay.space)).origin
            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                LaserOverlay(origin: origin)
                if let card = play.card {
                    CatGiftCard(card: card, share: card.gift.map { gift in {
                        sheets.openShare(moment(for: gift), from: .gift)
                        play.dismissCard()
                    } }, close: play.dismissCard) {
                        if let gift = card.gift { tab = Self.tab(for: gift.kind) }
                        play.dismissCard()
                    }
                    .frame(maxWidth: 260)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .bottom).combined(with: .opacity))
                    // Its foot clear of the cat's ears over the button.
                    .frame(width: 280, height: 240, alignment: .bottom)
                    .position(x: play.button.midX - origin.x, y: CatPlace.button.perch(in: play.button).head.minY - 14 - 120 - origin.y)
                }
                if let award = play.award {
                    AwardCard(award: award, project: model.projects.first { $0.id == award.projectId }, open: play.openAward, close: play.dismissAward)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .bottom).combined(with: .opacity))
                        .frame(width: 280, height: 240, alignment: .bottom)
                        .position(x: play.button.midX - origin.x, y: CatPlace.button.perch(in: play.button).head.minY - 14 - 120 - origin.y)
                }
                if play.paws {
                    StreakPaws(reduceMotion: reduceMotion, stamp: play.stamped)
                        .transition(.opacity)
                        // Mirroring the share button, on the other side of the cat's head.
                        .position(x: play.button.midX - 62 - origin.x, y: play.button.minY - 14 - origin.y)
                        .allowsHitTesting(false)
                }
                if play.badge {
                    ShareBadge {
                        sheets.openShare(.today(project: nil), from: .refresh)
                        play.dismissBadge()
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.2, anchor: .bottomLeading).combined(with: .opacity))
                    // Beside the cat's head on the button, clear of the tabs either side of it.
                    .position(x: play.button.midX + 57 - origin.x, y: play.button.minY - 16 - origin.y)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: play.card?.id)
            .animation(.spring(response: 0.4, dampingFraction: 0.62), value: play.award?.id)
            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: play.badge)
            .animation(.easeOut(duration: 0.35), value: play.paws)
        }
        .onAppear {
            play.bind(model: model, director: director)
            play.reduceMotion = reduceMotion
        }
        .onChange(of: reduceMotion) { _, value in play.reduceMotion = value }
        .onChange(of: model.isRefreshing) { _, refreshing in
            if refreshing {
                play.abort()
                play.dismissBadge()
            }
        }
        .onChange(of: model.shareOffers) { play.offerAfterRefresh() }
        .onChange(of: model.streakStamps) { play.stampStreak() }
        // A scroll anywhere puts the share button away.
        .background { if play.badge { ScrollWatch { play.dismissBadge() } } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { play.abort() } }
        .onChange(of: director.flight != nil || director.seat != .home) { _, away in if away { play.abort() } }
        .onChange(of: tab) {
            play.dismissCard()
            play.dismissAward()
            play.dismissBadge()
        }
        .onChange(of: model.arrivedAward) { _, award in
            guard let award else { return }
            model.awardTaken()
            play.bring(award)
        }
        .fullScreenCover(item: $play.certificate, onDismiss: { model.reviews.moment(.award) }) { award in
            AwardCertificate(award: award, project: model.projects.first { $0.id == award.projectId })
        }
    }

    /// What 晒一晒 shares for a gift: a five-star review is shown whole.
    private func moment(for gift: CatGift) -> ShareMoment {
        if case .review = gift.kind, let review = model.cache.reviews[gift.projectId]?.first(where: { "review:\($0.id)" == gift.id }) {
            return .review(review)
        }
        return ShareMoment(gift)
    }

    static func tab(for kind: CatGift.Kind) -> Tab {
        switch kind {
        case .milestone, .ahead: .today
        case .firstOrder, .orders: .money
        case .review: .store
        }
    }
}

/// Isolated from `CatPlayLayer.body` so 120 Hz laser-dot tracking never invalidates cards, badges or covers.
private struct LaserOverlay: View {
    var origin: CGPoint
    @Environment(CatPlay.self) private var play

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let dot = play.dot {
                LaserDot()
                    .position(x: dot.x - origin.x, y: dot.y - origin.y)
                    .transition(.scale.combined(with: .opacity))
                    .allowsHitTesting(false)
            }
            if let chaser = play.chaser {
                ChasingCat(chaser: chaser, dot: play.dot, origin: origin)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.15), value: play.dot == nil)
    }
}

/// The cat off its seat: sitting by the dot looking at it, wiggling before a pounce, or in the air.
private struct ChasingCat: View {
    var chaser: CatPlay.Chaser
    var dot: CGPoint?
    var origin: CGPoint
    /// Keeps the timeline alive for the 0.4 s landing spring-out before pausing at rest.
    @State private var settling = false

    var body: some View {
        let paused = chaser.move == .sit && !settling && chaser.state.reaction == nil
        TimelineView(.animation(paused: paused)) { context in
            let t = context.date.timeIntervalSince(chaser.since)
            let frame = frame(at: t)
            let head = CatPerch(chin: frame.chin, width: frame.width).head
            ZStack(alignment: .topLeading) {
                CatHead(state: chaser.state, width: frame.width, motion: frame.motion)
                    .position(x: head.midX - origin.x, y: head.midY - origin.y)
                    .modifier(OptionalCatCoverMask(cover: frame.cover, origin: origin))
                if !chaser.move.airborne {
                    let paws = CatPlay.pawsCenter(of: chaser.perch)
                    CatPaws(out: true, width: chaser.perch.width)
                        .position(x: paws.x - origin.x, y: paws.y - origin.y)
                }
            }
        }
        .task(id: chaser.since) {
            guard chaser.move == .sit else { settling = false; return }
            settling = true
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            settling = false
        }
    }

    private func frame(at t: Double) -> CatJump.Frame {
        let perch = chaser.perch
        switch chaser.move {
        case .jump(let jump):
            return jump.frame(at: max(0, t), to: perch)
        case .wiggle:
            let k = min(1, t / 0.35)
            let motion = CatMotion(squash: 0.1 * k, tilt: 7 * sin(2 * .pi * 6 * t), ears: -4 * k, look: look(from: perch))
            return CatJump.Frame(chin: perch.chin, width: perch.width, motion: motion, cover: perch.cover)
        case .sit:
            // The landing's squash springs out.
            let k = max(0, 1 - t / 0.4)
            let motion = CatMotion(squash: 0.18 * k * k, look: chaser.state.reaction == nil ? look(from: perch) : nil)
            return CatJump.Frame(chin: perch.chin, width: perch.width, motion: motion, cover: perch.cover)
        }
    }

    private func look(from perch: CatPerch) -> CGPoint? {
        guard let dot else { return nil }
        let eyes = perch.head
        return CGPoint(x: max(-1, min(1, (dot.x - eyes.midX) / 140)), y: max(-1, min(1, (dot.y - eyes.midY) / 140)))
    }
}

private struct OptionalCatCoverMask: ViewModifier {
    var cover: CatPerch.Cover?
    var origin: CGPoint

    func body(content: Content) -> some View {
        if let cover {
            content.mask { CatCover(cover: cover).fill().offset(x: -origin.x, y: -origin.y) }
        } else {
            content
        }
    }
}

/// A red laser dot with a soft glow drawn with a radial gradient instead of a real-time blur pass.
private struct LaserDot: View {
    private static let red = Color(red: 1, green: 0.22, blue: 0.2)

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [Self.red.opacity(0.45), Self.red.opacity(0.18), Self.red.opacity(0)],
                    center: .center,
                    startRadius: 4,
                    endRadius: 20
                ))
                .frame(width: 40, height: 40)
            Circle()
                .fill(Self.red)
                .frame(width: 12, height: 12)
        }
        .accessibilityHidden(true)
    }
}

/// What the cat brought, on a small card above the button. A tap opens where the news is.
struct CatGiftCard: View {
    var card: CatPlay.Card
    /// 晒一晒, for good news.
    var share: (() -> Void)?
    var close: () -> Void
    var open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            news
            if let share {
                Button(action: share) { Label("晒一晒", systemImage: "square.and.arrow.up") }
                    .buttonStyle(SmallButtonStyle())
                    .accessibilityIdentifier("catGiftShare")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 36)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Palette.card)
                .shadow(color: Palette.shadow.opacity(0.16), radius: 14, y: 6)
        }
        .overlay(alignment: .topTrailing) {
            CloseButton(action: close).accessibilityIdentifier("catGiftClose")
        }
    }

    private var news: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                if let project = card.project {
                    HStack(spacing: 6) {
                        ProjectBadge(project: project, size: 16)
                        Text(verbatim: project.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.mute)
                            .lineLimit(1)
                    }
                }
                Text(Self.caption(card))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink2)
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(Self.spoken(card)))
        .accessibilityIdentifier("catGift")
    }

    @ViewBuilder
    private var value: some View {
        switch card.gift?.kind {
        case .milestone(let mark):
            Text(verbatim: Format.number(mark)).font(Typeface.number(30)).foregroundStyle(Palette.ink)
        case .firstOrder(let revenue), .orders(_, let revenue):
            Text(verbatim: Format.money(revenue, currency: card.project?.revenueCurrency ?? "USD")).font(Typeface.number(30)).foregroundStyle(Palette.up)
        case .review(let line):
            Text("“\(line)”").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
        case .ahead(let lead):
            Text(verbatim: "+\(Format.number(lead))").font(Typeface.number(30)).foregroundStyle(Palette.up)
        case nil:
            HStack(spacing: 6) {
                Text("先送你一只袜子")
                Text(verbatim: "🧦")
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Palette.ink)
        }
    }

    static func caption(_ card: Card) -> String {
        switch card.gift?.kind {
        case .milestone: String(localized: "总用户刚过")
        case .firstOrder: String(localized: "今天第一单")
        case .orders(let count, _): String(localized: "今天 \(count) 单", comment: "Today's number of sales, above the money they brought in.")
        case .review: String(localized: "新的五星评论")
        case .ahead: String(localized: "新用户比昨天此时多")
        case nil: String(localized: "今天很安静")
        }
    }

    typealias Card = CatPlay.Card

    /// The card read out in one line, for VoiceOver.
    static func spoken(_ card: Card) -> String {
        let value: String = switch card.gift?.kind {
        case .milestone(let mark): Format.number(mark)
        case .firstOrder(let revenue), .orders(_, let revenue): Format.money(revenue, currency: card.project?.revenueCurrency ?? "USD")
        case .review(let line): String(localized: "“\(line)”")
        case .ahead(let lead): "+" + Format.number(lead)
        case nil: String(localized: "先送你一只袜子")
        }
        return [card.project?.name, caption(card), value].compactMap(\.self).joined(separator: ", ")
    }
}
