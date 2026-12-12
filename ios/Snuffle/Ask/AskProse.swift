import SnuffleKit
import SwiftUI

/// What `AskProse` places between its paragraphs: figures, or the tiles of the numbers a paragraph cites.
enum AskInsert: Hashable {
    case figures([AskFigure])
    /// Cited numbers by card (1-based), in the order the text first cites them.
    case cards([Int])
}

/// An answer's text, the same while it streams and once it is done so nothing jumps when it finishes: a short first
/// paragraph as the conclusion, "- " items with a hanging indent, cited numbers in semibold with a highlighter drawn
/// under them, each figure after the paragraph that speaks of it, and, while streaming, the newest words fading in.
struct AskProse<Insert: View>: View {
    var text: String
    /// Cited numbers link to these cards (1-based); none while the answer streams.
    var cards = 0
    /// Each cited number's tile follows the paragraph, or the list, that first cites it; while the answer streams, its
    /// place is held so the text below does not move when it comes.
    var tiles = false
    var inline: Set<Int> = []
    /// When each stretch of the text arrived, while it streams (`AskArrivals`).
    var arrivals: [AskArrivals.Stretch] = []
    var streaming = false
    /// Not on screen: nothing fades in until it is.
    var paused = false
    /// Once settled (not streaming and not drawn into a still share picture), consecutive text blocks between figures
    /// render in one `UITextView` so the person can select across paragraphs and bullet items.
    var selectable = false
    /// What each figure marker in the text shows, in order (`AskText.figures`); nil for one that shows nothing.
    var figures: [AskFigure?] = []
    /// Called when a cited number is tapped in selectable mode.
    var onCite: ((Int) -> Void)?
    /// Optional feedback item offered alongside Copy in the selection edit menu (for own-key answers).
    var feedback: AskSelectionFeedback?
    /// Draws the figures or tiles that follow a paragraph.
    var insert: (AskInsert) -> Insert
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.stillFigures) private var stillFigures
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(text: String, cards: Int = 0, tiles: Bool = false, arrivals: [AskArrivals.Stretch] = [], streaming: Bool = false, paused: Bool = false,
         selectable: Bool = false, figures: [AskFigure?] = [], onCite: ((Int) -> Void)? = nil,
         feedback: AskSelectionFeedback? = nil, inline: Set<Int> = [], @ViewBuilder insert: @escaping (AskInsert) -> Insert) {
        self.text = text
        self.cards = cards
        self.tiles = tiles
        self.inline = inline
        self.arrivals = arrivals
        self.streaming = streaming
        self.paused = paused
        self.selectable = selectable
        self.figures = figures
        self.onCite = onCite
        self.feedback = feedback
        self.insert = insert
    }

    private var usesSelectable: Bool { selectable && !streaming && !stillFigures }

    private var highlightColor: Color { accent.opacity(scheme == .dark ? 0.55 : 0.9) }

    var body: some View {
        let blocks = AskParagraphs.blocks(text, arrivals: arrivals)
        let grouped = usesSelectable
        VStack(alignment: .leading, spacing: 14) {
            ForEach(rows(blocks, grouped: grouped)) { row in
                switch row.content {
                case .text(let group):
                    if grouped {
                        let segment = group.map { blocks[$0] }
                        AskSelectableText(
                            contentKey: SegmentKey(blocks: segment, cards: cards),
                            makeAttributedText: { AskAttributedText.prose(segment, cards: cards, layoutDirection: layoutDirection) },
                            fillsWidth: true,
                            highlightColor: highlightColor,
                            onCite: onCite,
                            feedback: feedback
                        )
                    } else if blocks[group[0]].item {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(group, id: \.self) { index in
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    Text(verbatim: "•").font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink2)
                                        .frame(width: 18, alignment: .leading)
                                    paragraph(blocks[index])
                                }
                            }
                        }
                    } else {
                        paragraph(blocks[group[0]])
                    }
                case .insert(let inserted):
                    insert(inserted)
                }
            }
        }
    }

    private struct SegmentKey: Equatable {
        var blocks: [AskParagraphs.Block]
        var cards: Int
    }

    private struct Row: Identifiable {
        enum Content {
            case text([Int])
            case insert(AskInsert)
        }

        var id: String
        var content: Content
    }

    /// Groups text blocks between figures and tiles: when `grouped` is true (settled selectable prose), all consecutive
    /// text blocks between them share one row so selection spans paragraphs and bullets seamlessly; otherwise
    /// consecutive items share a row and each other paragraph stands alone. A paragraph's new citations bring their tiles
    /// after it, a list's after the whole list, and then its figures. While streaming, figures and tiles wait until the
    /// line before them is whole, so they never land inside a sentence still being written; tiles cited by a list still
    /// being written wait at its end.
    private func rows(_ blocks: [AskParagraphs.Block], grouped: Bool) -> [Row] {
        var rows: [Row] = []
        var cited = Set<Int>()
        var waiting: [Int] = []
        func tile() {
            // Named by its first tile, so it stays the same row as the text above it grows.
            guard let first = waiting.first else { return }
            rows.append(Row(id: "c\(first)", content: .insert(.cards(waiting))))
            waiting = []
        }
        for (index, block) in blocks.enumerated() {
            if !block.pieces.isEmpty {
                if let last = rows.last, case .text(let group) = last.content, grouped || (block.item && blocks[group[0]].item) {
                    rows[rows.count - 1].content = .text(group + [index])
                } else {
                    rows.append(Row(id: "t\(index)", content: .text([index])))
                }
            }
            guard !streaming || block.closed else { continue }
            if tiles {
                for card in block.cards where (streaming || card <= cards) && !inline.contains(card) && cited.insert(card).inserted { waiting.append(card) }
                if !(block.item && blocks.indices.contains(index + 1) && blocks[index + 1].item) { tile() }
            }
            let shown = block.figures.compactMap { figures.indices.contains($0) ? figures[$0] : nil }
            if !shown.isEmpty { rows.append(Row(id: "f\(index)", content: .insert(.figures(shown)))) }
        }
        tile()
        return rows
    }

    /// A paragraph drawn once, or, while words in it are still arriving, every frame until they have come in.
    @ViewBuilder
    private func paragraph(_ block: AskParagraphs.Block) -> some View {
        let text = text(of: block)
        if streaming, !reduceMotion, block.pieces.contains(where: { $0.at != nil }) {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { context in
                styled(text, lead: block.lead, now: context.date.timeIntervalSinceReferenceDate)
            }
        } else {
            styled(text, lead: block.lead, now: .infinity)
        }
    }

    private func styled(_ text: Text, lead: Bool, now: Double) -> some View {
        text
            .font(.system(size: lead ? 18 : 16, weight: lead ? .semibold : .regular))
            .lineSpacing(lead ? 3 : 4.5)
            .foregroundStyle(Palette.ink)
            .textRenderer(AskProseRenderer(now: now, highlight: highlightColor))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(of block: AskParagraphs.Block) -> Text {
        block.pieces.reduce(Text(verbatim: "")) { result, piece in
            var text: Text
            if let card = piece.card {
                var string = AttributedString(piece.text)
                // A picture has nothing to open.
                if card <= cards, !stillFigures { string.link = URL(string: "snuffle-card://\(card)") }
                text = Text(string).fontWeight(.semibold).customAttribute(AskCite(at: piece.at ?? 0))
            } else {
                text = Text(verbatim: piece.text)
            }
            if let at = piece.at { text = text.customAttribute(AskFresh(at: at)) }
            return result + text
        }
    }
}

extension AskProse where Insert == EmptyView {
    /// Text alone, as what streamed before a question stopped.
    init(text: String, selectable: Bool = false) {
        self.init(text: text, selectable: selectable, insert: { _ in EmptyView() })
    }
}

/// How `AskProse` reads an answer's text: its paragraphs and items, what they cite, the figures placed after them,
/// and where recent stretches begin.
enum AskParagraphs {
    struct Block: Hashable {
        var lead = false
        var item = false
        var pieces: [Piece] = []
        /// The figure markers placed after it, by their place among the text's markers.
        var figures: [Int] = []
        /// A line break follows it.
        var closed = false

        /// The cards it cites, in order.
        var cards: [Int] { pieces.compactMap(\.card) }
    }

    struct Piece: Hashable {
        var text: String
        var card: Int?
        /// When it arrived, if recently enough to still be fading in.
        var at: Double?
    }

    /// Paragraphs and items, each split where a recent stretch of text begins. A marker on a line of its own follows
    /// the paragraph before it; one before any text, the first.
    static func blocks(_ text: String, arrivals: [AskArrivals.Stretch]) -> [Block] {
        var blocks: [Block] = []
        var waiting: [Int] = []
        var offset = 0
        for line in lines(text) {
            guard !line.text.isEmpty else {
                if blocks.isEmpty { waiting += line.figures } else { blocks[blocks.count - 1].figures += line.figures }
                continue
            }
            var block = Block(lead: blocks.isEmpty && !line.item && lead(line.text), item: line.item, figures: waiting + line.figures, closed: line.closed)
            waiting = []
            for run in AskText.runs(line.text) {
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
        // Markers and no text: they still show.
        if !waiting.isEmpty { blocks.append(Block(figures: waiting, closed: true)) }
        return blocks
    }

    /// Whether a first paragraph reads as a conclusion: about two lines at most, a CJK character counting as two
    /// letters. A longer one set large and bold would be a slab, so it reads as the rest do.
    static func lead(_ text: String) -> Bool {
        var width = 0
        for scalar in text.unicodeScalars {
            width += scalar.value >= 0x2E80 ? 2 : 1
            if width > leadWidth { return false }
        }
        return true
    }

    static let leadWidth = 90

    /// The text's length as `blocks` counts it, for marking where new text begins.
    static func length(_ text: String) -> Int {
        lines(text).reduce(0) { total, line in
            line.text.isEmpty ? total : total + AskText.runs(line.text).reduce(0) { $0 + $1.text.count } + 1
        }
    }

    private struct Line {
        var index: Int
        var text: String
        var item: Bool
        var figures: [Int]
        var closed: Bool
    }

    /// Lines with text or figure markers, trimmed, with whether each is a "- " item, its text without the dash or
    /// markers, and its markers.
    private static func lines(_ text: String) -> [Line] {
        lines(text.components(separatedBy: "\n"))
    }

    /// Only a report's explicit opening paragraphs. Keep the original citation markers, including a
    /// standalone chart immediately following the conclusion. Never shorten a line or cut a list.
    static func summary(_ text: String, paragraphs: Int) -> String? {
        guard (1...2).contains(paragraphs) else { return nil }
        let raw = text.components(separatedBy: "\n")
        let body = lines(raw).filter { !$0.text.isEmpty }
        guard body.count >= paragraphs + 2 else { return nil }
        for line in body.prefix(paragraphs) {
            guard !line.item, !line.text.hasPrefix("#"), !line.text.hasSuffix(":"), !line.text.hasSuffix("：") else { return nil }
        }
        return raw.prefix(body[paragraphs].index).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func lines(_ raw: [String]) -> [Line] {
        var markers = 0
        return raw.enumerated().compactMap { index, raw in
            let hasMarker = raw.contains("[[")
            let count = hasMarker ? raw.matches(of: AskText.figureMarker).count : 0
            let figures = count == 0 ? [] : Array(markers..<markers + count)
            markers += count
            var line = (count == 0 ? raw : raw.replacing(AskText.figureMarker, with: "").replacing(/\ {2,}/, with: " "))
                .trimmingCharacters(in: .whitespaces)
            var item = false
            for dash in ["- ", "• ", "* "] where line.hasPrefix(dash) {
                line = String(line.dropFirst(dash.count)).trimmingCharacters(in: .whitespaces)
                item = true
                break
            }
            guard !line.isEmpty || !figures.isEmpty else { return nil }
            return Line(index: index, text: line, item: item, figures: figures, closed: index < raw.count - 1)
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

    /// A marker cut off at the end of what streamed so far ("212 [", "212 [1", "[[r", "[[r2]") stays hidden until it
    /// is whole.
    static func streamed(_ draft: String) -> String {
        guard let match = draft.firstMatch(of: /\ ?\[(?:\d{0,2}|\[\s*[A-Za-z0-9_.:\-]{0,80}\s*\]?)$/) else { return draft }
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
        let count = AskParagraphs.length(text)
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

    /// Lets go of the stretches long done fading in (highlight sweep is 0.35s, text fade is 0.16s).
    mutating func settle(now: Double = Date.now.timeIntervalSinceReferenceDate) {
        stretches.removeAll { now - $0.at > 0.45 }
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
