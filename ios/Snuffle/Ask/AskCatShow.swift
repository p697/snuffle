import Foundation

/// One turn's show, from its first lookup until the words start: a single act, in which what the agent does becomes
/// beats rather than changes of act. A lookup that starts drops a fish in the water (or another tile into the act);
/// one that comes back is landed on the act's next beat, and only then joins the stamps below. Thinking between
/// lookups keeps the act going with thoughts rising over its head. A show running past `encoreAfter` changes act once,
/// where a bar ends with nothing on the line.
///
/// Times are seconds since the show began; the stage and the status line both read the same `scene(at:)`.
nonisolated struct AskCatShow: Equatable {
    struct Lookup: Equatable {
        var id: String
        var began: Double
        var ended: Double?
    }

    struct Scene: Equatable {
        var act: AskCatAct
        /// Seconds into the act, for its frame.
        var clock: Double
        /// Fishing: where the cast stands, nil while the float bobs.
        var reel: Double?
        /// The tiles in the act, those on the line first.
        var props: [String]
        /// Fishing: how many of `props` hang on the line.
        var hooked: Int
        /// Nothing under way for a moment and nothing being landed: thoughts rise over its head.
        var thinking: Bool
        /// Lookups already among the stamps.
        var landed: Set<String>
    }

    struct Cast: Equatable {
        var start: Double
        var ids: [String]
    }

    /// From the bite to the rod back up: a cast runs 0.3 to 2.4 on the fishing clock.
    static let cast = 2.1
    static let encoreAfter = 25.0
    static let thinkAfter = 0.6

    let start: Date
    let act: AskCatAct
    private(set) var lookups: [Lookup] = []

    init(seed: UInt8, start: Date) {
        self.start = start
        act = AskCatAct.opening(seed: seed)
    }

    /// Notes what started and what came back since the last call. A lookup already back when the show first sees it
    /// (a conversation opened again mid-answer) is landed before the show.
    mutating func record(_ tiles: [(id: String, done: Bool)], at time: Double) {
        let fresh = lookups.isEmpty
        for tile in tiles {
            if let index = lookups.firstIndex(where: { $0.id == tile.id }) {
                if tile.done, lookups[index].ended == nil { lookups[index].ended = time }
            } else {
                let before = tile.done && fresh ? -Double.infinity : nil
                lookups.append(Lookup(id: tile.id, began: before ?? time, ended: tile.done ? before ?? time : nil))
            }
        }
    }

    /// When the first lookup of the show itself began.
    private var first: Double { lookups.first { $0.began.isFinite }?.began ?? 0 }

    /// Where every lookup lands, the casts that land them and when the act changes, from what came back by `t`.
    struct Plan: Equatable {
        var casts: [Cast] = []
        var landings: [String: Double] = [:]
        var encore: Double
    }

    func plan(upTo t: Double) -> Plan {
        let threshold = first + Self.encoreAfter
        var plan = Plan(encore: .infinity)
        for lookup in lookups where lookup.ended == -.infinity { plan.landings[lookup.id] = -.infinity }
        let back = lookups.compactMap { lookup in lookup.ended.flatMap { $0 <= t && $0.isFinite ? (lookup.id, $0) : nil } }
            .sorted { $0.1 < $1.1 }
        var i = 0
        // Lands every lookup back from `i` on by casting, the line free from `free` and casting no later than `until`.
        func fish(from free: Double, until: Double) -> Double {
            var free = free
            while i < back.count {
                let start = max(back[i].1, free)
                guard start < until else { break }
                var ids: [String] = []
                while i < back.count, back[i].1 <= start {
                    ids.append(back[i].0)
                    i += 1
                }
                plan.casts.append(Cast(start: start, ids: ids))
                for id in ids { plan.landings[id] = start + AskCatAct.landing - 0.3 }
                free = start + Self.cast
            }
            return free
        }
        // Lands the rest on the next beat of `act`, counted from `origin`.
        func onBeat(_ act: AskCatAct, from origin: Double, until: Double) {
            while i < back.count, back[i].1 < until {
                let (id, ended) = back[i]
                let beats = max(1, ((ended - origin) / act.beat).rounded(.up))
                plan.landings[id] = origin + beats * act.beat
                i += 1
            }
        }
        if act == .fish {
            let free = fish(from: -.infinity, until: threshold)
            plan.encore = max(threshold, free)
            onBeat(act.encore, from: plan.encore, until: .infinity)
        } else {
            plan.encore = first + (Self.encoreAfter / act.bar).rounded(.up) * act.bar
            onBeat(act, from: first, until: plan.encore)
            _ = fish(from: plan.encore, until: .infinity)
        }
        return plan
    }

    func scene(at t: Double) -> Scene {
        let plan = plan(upTo: t)
        let encored = t >= plan.encore
        let act = encored ? self.act.encore : self.act
        let clock = t - (encored ? plan.encore : first)
        let landed = Set(plan.landings.filter { $0.value <= t }.keys)
        let running = lookups.filter { $0.began <= t && ($0.ended.map { $0 > t } ?? true) }
        let lastBack = lookups.compactMap(\.ended).filter { $0 <= t }.max() ?? first
        let onStage = lookups.filter { $0.began <= t && !landed.contains($0.id) }
        if act == .fish {
            let cast = plan.casts.last { $0.start <= t && t < $0.start + Self.cast }
            let reel = cast.map { 0.3 + t - $0.start }
            let line = reel.map { $0 < AskCatAct.landing } == true ? cast?.ids ?? [] : []
            let pond = onStage.map(\.id).filter { id in !plan.casts.contains { $0.start <= t && $0.ids.contains(id) } }
            let hooked = reel == nil ? min(1, pond.count) : min(3, line.count)
            let props = reel == nil ? Array(pond.prefix(3)) : Array(line.prefix(3)) + pond.prefix(2)
            let thinking = running.isEmpty && cast == nil && t - lastBack >= Self.thinkAfter
            return Scene(act: act, clock: clock, reel: reel, props: props, hooked: hooked, thinking: thinking, landed: landed)
        }
        // Another act keeps what it last caught in play while it thinks, so it never stands empty-handed.
        var props = onStage.suffix(3).map(\.id)
        if props.isEmpty, let last = lookups.last(where: { $0.began <= t }) { props = [last.id] }
        let thinking = running.isEmpty && onStage.isEmpty && t - lastBack >= Self.thinkAfter
        return Scene(act: act, clock: clock, reel: nil, props: props, hooked: 0, thinking: thinking, landed: landed)
    }

    /// The next moment something lands among the stamps after `t`, from what came back by then.
    func nextLanding(after t: Double) -> Double? {
        plan(upTo: t).landings.values.filter { $0 > t }.min()
    }

    func time(_ date: Date) -> Double { date.timeIntervalSince(start) }
}
