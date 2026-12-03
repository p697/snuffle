import SnuffleKit
import SwiftUI

/// An answer's text, the same while it streams and once it is done so nothing jumps when it finishes: the first
/// paragraph as the conclusion, "- " items with a hanging indent, cited numbers in semibold with a highlighter drawn
/// under them, and, while streaming, the newest words fading in.
struct AskProse: View {
    var text: String
    /// Cited numbers link to these cards (1-based); none while the answer streams.
    var cards = 0
    /// When each stretch of the text arrived, while it streams (`AskArrivals`).
    var arrivals: [AskArrivals.Stretch] = []
    var streaming = false
    /// Not on screen: nothing fades in until it is.
    var paused = false
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let blocks = Self.blocks(text, arrivals: arrivals)
        let texts = blocks.map { (block: $0, text: self.text(of: $0)) }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.groups(blocks), id: \.self) { group in
                if texts[group[0]].block.item {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(group, id: \.self) { index in
                            HStack(alignment: .firstTextBaseline, spacing: 0) {
                                Text(verbatim: "•").font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink2)
                                    .frame(width: 18, alignment: .leading)
                                paragraph(texts[index])
                            }
                        }
                    }
                } else {
                    paragraph(texts[group[0]])
                }
            }
        }
    }

    /// A paragraph drawn once, or, while words in it are still arriving, every frame until they have come in.
    @ViewBuilder
    private func paragraph(_ entry: (block: Block, text: Text)) -> some View {
        if streaming, entry.block.pieces.contains(where: { $0.at != nil }) {
            TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
                styled(entry, now: context.date.timeIntervalSinceReferenceDate)
            }
        } else {
            styled(entry, now: .infinity)
        }
    }

    private func styled(_ entry: (block: Block, text: Text), now: Double) -> some View {
        entry.text
            .font(.system(size: entry.block.lead ? 18 : 16, weight: entry.block.lead ? .semibold : .regular))
            .lineSpacing(entry.block.lead ? 3 : 4.5)
            .foregroundStyle(Palette.ink)
            .textRenderer(AskProseRenderer(now: now, highlight: accent.opacity(scheme == .dark ? 0.55 : 0.9)))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(of block: Block) -> Text {
        block.pieces.reduce(Text(verbatim: "")) { result, piece in
            var text: Text
            if let card = piece.card {
                var string = AttributedString(piece.text)
                if card <= cards { string.link = URL(string: "snuffle-card://\(card)") }
                text = Text(string).fontWeight(.semibold).customAttribute(AskCite(at: piece.at ?? 0))
            } else {
                text = Text(verbatim: piece.text)
            }
            if let at = piece.at { text = text.customAttribute(AskFresh(at: at)) }
            return result + text
        }
    }

    // MARK: Blocks

    struct Block: Hashable {
        var lead = false
        var item = false
        var pieces: [Piece] = []
    }

    struct Piece: Hashable {
        var text: String
        var card: Int?
        /// When it arrived, if recently enough to still be fading in.
        var at: Double?
    }

    /// Paragraphs and items, each split where a recent stretch of text begins.
    static func blocks(_ text: String, arrivals: [AskArrivals.Stretch]) -> [Block] {
        var blocks: [Block] = []
        var offset = 0
        for (line, item) in lines(text) {
            var block = Block(lead: blocks.isEmpty && !item, item: item)
            for run in AskText.runs(line) {
                let count = run.text.count
                if let card = run.card {
                    block.pieces.append(Piece(text: run.text, card: card, at: arrivals.last { $0.start < offset + count && $0.end > offset }?.at))
                } else {
                    block.pieces += split(run.text, from: offset, arrivals: arrivals)
                }
                offset += count
            }
            offset += 1
            blocks.append(block)
        }
        return blocks
    }

    /// The text's length as `blocks` counts it, for marking where new text begins.
    static func length(_ text: String) -> Int {
        lines(text).reduce(0) { total, line in total + AskText.runs(line.text).reduce(0) { $0 + $1.text.count } + 1 }
    }

    /// Non-empty lines, trimmed, with whether each is a "- " item and its text without the dash.
    private static func lines(_ text: String) -> [(text: String, item: Bool)] {
        text.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            for dash in ["- ", "• ", "* "] where line.hasPrefix(dash) {
                return (String(line.dropFirst(dash.count)).trimmingCharacters(in: .whitespaces), true)
            }
            return (line, false)
        }
    }

    private static func split(_ text: String, from start: Int, arrivals: [AskArrivals.Stretch]) -> [Piece] {
        let end = start + text.count
        let fresh = arrivals.filter { $0.end > start && $0.start < end }
        guard !fresh.isEmpty else { return [Piece(text: text)] }
        var pieces: [Piece] = []
        let characters = Array(text)
        var cursor = start
        for stretch in fresh {
            let from = max(stretch.start, start)
            if from > cursor { pieces.append(Piece(text: String(characters[(cursor - start)..<(from - start)]))) }
            let to = min(stretch.end, end)
            if to > from { pieces.append(Piece(text: String(characters[(from - start)..<(to - start)]), at: stretch.at)) }
            cursor = max(cursor, to)
        }
        if cursor < end { pieces.append(Piece(text: String(characters[(cursor - start)...]))) }
        return pieces
    }

    /// Runs of consecutive items together, each other block alone; as indices into `blocks`.
    private static func groups(_ blocks: [Block]) -> [[Int]] {
        var groups: [[Int]] = []
        for (index, block) in blocks.enumerated() {
            if block.item, let last = groups.last, blocks[last[0]].item {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        return groups
    }

    /// A marker cut off at the end of what streamed so far ("212 [", "212 [1") stays hidden until it is whole.
    static func streamed(_ draft: String) -> String {
        guard let match = draft.firstMatch(of: /\ ?\[\d{0,2}$/) else { return draft }
        return String(draft[..<match.range.lowerBound])
    }
}

/// Where the newest text of a streaming answer begins and when it came, so it can fade in.
struct AskArrivals {
    struct Stretch: Hashable {
        var start: Int
        var end: Int
        var at: Double
    }

    private(set) var stretches: [Stretch] = []
    private var length: Int?

    /// The text grew (or started over, after the model went to read more).
    mutating func update(_ text: String, now: Double = Date.now.timeIntervalSinceReferenceDate) {
        let count = AskProse.length(text)
        defer { length = count }
        // Text already on screen when the view appeared does not fade in again.
        guard let length else { return }
        if count < length {
            stretches = []
        } else if count > length {
            stretches.append(Stretch(start: length, end: count, at: now))
        }
        settle(now: now)
    }

    /// Lets go of the stretches long done fading in.
    mutating func settle(now: Double = Date.now.timeIntervalSinceReferenceDate) {
        stretches.removeAll { now - $0.at > 1 }
    }
}

/// A cited number, and when it came.
struct AskCite: TextAttribute {
    var at: Double
}

/// Text that came within the last moment.
struct AskFresh: TextAttribute {
    var at: Double
}

/// Draws a highlighter under each cited number, swept in over 0.35 s when it arrives, and fades new text in from 35%
/// over 0.16 s.
struct AskProseRenderer: TextRenderer {
    var now: Double
    var highlight: Color

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if let cite = run[AskCite.self] {
                    let progress = min(1, max(0, (now - cite.at) / 0.35))
                    let eased = 1 - pow(1 - progress, 3)
                    let bounds = run.typographicBounds.rect
                    let band = CGRect(x: bounds.minX - 1, y: bounds.minY + bounds.height * 0.48, width: (bounds.width + 2) * eased, height: bounds.height * 0.4)
                    context.fill(Path(roundedRect: band, cornerRadius: 2), with: .color(highlight))
                }
                if let fresh = run[AskFresh.self] {
                    var faded = context
                    faded.opacity = 0.35 + 0.65 * min(1, max(0, (now - fresh.at) / 0.16))
                    faded.draw(run)
                } else {
                    context.draw(run)
                }
            }
        }
    }
}
