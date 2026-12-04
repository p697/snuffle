import Foundation

/// A finished answer (`server/PROTOCOL.md`, "Answer").
public struct AskAnswer: Codable, Hashable, Sendable {
    public var answer: String
    public var cards: [AskCard]
    /// Function calls to draw under the answer (`AskVisual`), by id.
    public var charts: [String]
    /// Reviews to show under the answer, each with a reply 问问 drafted for it.
    public var reviews: [AskReviewPick]
    /// Pictures from pull requests and issues to show under the answer, by `AskImage.id` once checked.
    public var images: [String]
    public var followUps: [String]
    public var links: [AskLink]
    /// How the news lands for the person, which the cat shows when the answer comes back.
    public var mood: AskMood
    /// What the person wrote in this message to keep in mind, and the notes they say no longer hold (`<memory>` ids).
    /// The app changes the notes once the answer is done (`MemoryBook.apply`): an answer, written once at the end, is
    /// no scratchpad, where a tool called mid-answer was one.
    public var remember: [AskNote]
    public var forget: [String]

    public init(answer: String, cards: [AskCard] = [], charts: [String] = [], reviews: [AskReviewPick] = [], images: [String] = [], followUps: [String] = [], links: [AskLink] = [], mood: AskMood = .calm, remember: [AskNote] = [], forget: [String] = []) {
        self.answer = answer
        self.cards = cards
        self.charts = charts
        self.reviews = reviews
        self.images = images
        self.followUps = followUps
        self.links = links
        self.mood = mood
        self.remember = remember
        self.forget = forget
    }

    enum CodingKeys: String, CodingKey { case answer, cards, charts, reviews, images, followUps, links, mood, remember, forget }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        answer = try container.decodeIfPresent(String.self, forKey: .answer) ?? ""
        cards = (try? container.decodeIfPresent([AskCard].self, forKey: .cards)) ?? []
        charts = (try? container.decodeIfPresent([String].self, forKey: .charts)) ?? []
        reviews = (try? container.decodeIfPresent([AskReviewPick].self, forKey: .reviews)) ?? []
        images = (try? container.decodeIfPresent([String].self, forKey: .images)) ?? []
        followUps = (try? container.decodeIfPresent([String].self, forKey: .followUps)) ?? []
        links = (try? container.decodeIfPresent([AskLink].self, forKey: .links)) ?? []
        mood = (try? container.decodeIfPresent(AskMood.self, forKey: .mood)) ?? .calm
        remember = (try? container.decodeIfPresent([AskNote].self, forKey: .remember)) ?? []
        forget = (try? container.decodeIfPresent([String].self, forKey: .forget)) ?? []
    }

    /// The model's final message read as `server/PROTOCOL.md` ("Answer") describes it: unusable cards and those past
    /// six dropped (and their markers with them), at most three follow-ups, and only links to `pages` a web search
    /// returned. A message that is not that JSON is a plain answer without cards; nil when there is no answer at all.
    public static func read(_ message: String, pages: [String: String]) -> AskAnswer? {
        var body = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            body = String(body.drop { $0 != "\n" }).trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasSuffix("```") { body = String(body.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard let raw = JSONValue.parse(body)?.fields != nil ? JSONValue.parse(body) : embedded(in: body) else {
            // Cut-off JSON is not an answer; plain text from a model that ignored the shape is.
            guard !body.hasPrefix("{") else { return nil }
            let text = plain(body)
            return text.isEmpty ? nil : AskAnswer(answer: text)
        }
        let answer = plain(raw["answer"]?.text ?? "")
        guard !answer.isEmpty else { return nil }

        var cards: [AskCard] = []
        var renumber: [Int: Int] = [:]
        for (index, item) in (raw["cards"]?.items ?? []).enumerated() where cards.count < 6 {
            guard let label = item["label"]?.string?.trimmingCharacters(in: .whitespaces), !label.isEmpty,
                  case .number(let value) = item["value"], value.isFinite,
                  let format = item["format"]?.text, formats.contains(format),
                  let source = item["source"]?.text, sources.contains(source) else { continue }
            let currency = item["currency"]?.string?.trimmingCharacters(in: .whitespaces)
            let previous: Double? = if case .number(let previous) = item["previous"], previous.isFinite { previous } else { nil }
            renumber[index + 1] = cards.count + 1
            cards.append(AskCard(
                label: label,
                value: value,
                // A number with a currency is money, whatever format the model gave it.
                format: currency != nil && (format == "count" || format == "number") ? "money" : format,
                currency: currency,
                previous: previous,
                previousLabel: item["previousLabel"]?.string,
                note: item["note"]?.string,
                source: source,
                callId: source == "context" || source == "web" ? nil : item["callId"]?.string
            ))
        }
        var charts: [String] = []
        for id in (raw["charts"]?.items ?? []).compactMap({ $0.string?.trimmingCharacters(in: .whitespaces) }) where !id.isEmpty && !charts.contains(id) {
            charts.append(id)
        }
        var reviews: [AskReviewPick] = []
        for item in raw["reviews"]?.items ?? [] {
            guard let ref = item["review"]?.string?.trimmingCharacters(in: .whitespaces), !ref.isEmpty, !reviews.contains(where: { $0.review == ref }) else { continue }
            let reply = item["reply"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            reviews.append(AskReviewPick(review: ref, reply: reply.flatMap { $0.isEmpty ? nil : String($0.prefix(AskReviewPick.maxReply)) }))
        }
        var images: [String] = []
        for name in (raw["images"]?.items ?? []).compactMap({ $0.string?.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty && !images.contains(name) {
            images.append(name)
        }
        let followUps = (raw["followUps"]?.items ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var links: [AskLink] = []
        for item in raw["links"]?.items ?? [] {
            guard let url = item["url"]?.string.flatMap(webURL), let found = pages[url], !links.contains(where: { $0.url == url }) else { continue }
            let title = item["title"]?.string ?? (found.isEmpty ? URL(string: url)?.host() ?? url : found)
            links.append(AskLink(title: title, url: url))
        }
        var remember: [AskNote] = []
        for item in raw["remember"]?.items ?? [] {
            let text = MemoryNote.clean(item["text"]?.string ?? "")
            let project = item["project"]?.string?.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !remember.contains(where: { $0.text == text }) else { continue }
            remember.append(AskNote(text: text, project: project?.isEmpty == false ? project : nil))
        }
        let forget = (raw["forget"]?.items ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        return AskAnswer(
            answer: AskText.renumber(answer, renumber), cards: cards, charts: Array(charts.prefix(2)), reviews: Array(reviews.prefix(AskReviewPick.limit)),
            images: Array(images.prefix(AskImage.limit)), followUps: Array(followUps.prefix(3)), links: Array(links.prefix(5)),
            mood: raw["mood"]?.text.flatMap(AskMood.init(rawValue:)) ?? .calm,
            remember: Array(remember.prefix(AskNote.limit)), forget: forget.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        )
    }

    /// The answer object a Chat Completions model wrote after some text of its own.
    static func embedded(in text: String) -> JSONValue? {
        guard let start = text.firstMatch(of: /\{\s*"answer"\s*:/)?.range.lowerBound,
              let end = text.lastIndex(of: "}"), start < end,
              let raw = JSONValue.parse(String(text[start...end])), raw.fields != nil else { return nil }
        return raw
    }

    static let formats: Set = ["count", "money", "percent", "rating", "number"]
    static let sources = Set(AskTools.cardSources)

    /// An http(s) URL without tracking parameters, or nil.
    public static func webURL(_ text: String) -> String? {
        guard var components = URLComponents(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              components.host?.isEmpty == false else { return nil }
        if let items = components.queryItems {
            let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        return components.string
    }

    /// Models that search tend to cite in Markdown; the app shows plain text and lists the pages under links.
    static func plain(_ text: String) -> String {
        text.replacing(/\s*\(\[[^\]]*\]\(https?:\/\/[^)\s]+\)\)/, with: "")
            .replacing(/\[([^\]]+)\]\(https?:\/\/[^)\s]+\)/) { String($0.output.1) }
            .replacing(/\*\*([^*\n]+)\*\*/) { String($0.output.1) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The answer with only the cards whose numbers are where they came from: `outputs` by tool call id, and the context
    /// sent with the question. Markers of dropped cards go, the rest are renumbered. Charts are kept for the calls the
    /// app can draw, `charts` by the names the answer may use, and turned into call ids; reviews and pictures for those
    /// a result listed, `reviews` and `images` by their names, and turned into their ids.
    public func verified(outputs: [String: String], context: String, charts names: [String: String] = [:], reviews listed: [String: String] = [:], images pictures: [String: String] = [:]) -> AskAnswer {
        var kept: [AskCard] = []
        var renumber: [Int: Int] = [:]
        for (index, var card) in cards.enumerated() {
            let percent = card.format == "percent"
            func holds(_ value: Double?, _ text: String) -> Bool {
                value.map { AskNumbers.mentions($0, in: text, percent: percent) } ?? true
            }
            switch card.source {
            // A web card comes from a page, which the app cannot check: kept only with a link to read it on.
            case "web": guard links.contains(where: \.isWeb) else { continue }
            case "context": guard holds(card.value, context) else { continue }
            default:
                // The call the card names, else one of the question's calls holding its number (and the one it is set
                // against): the model often leaves the id out. The card then shows that call's step as its source.
                if let id = card.callId, let text = outputs[id], holds(card.value, text) { break }
                let calls = outputs.keys.sorted().filter { holds(card.value, outputs[$0]!) }
                guard let id = calls.first(where: { holds(card.previous, outputs[$0]!) }) ?? calls.first else { continue }
                card.callId = id
            }
            kept.append(card)
            renumber[index + 1] = kept.count
        }
        var result = self
        result.cards = kept
        result.charts = charts.compactMap { names[$0] }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        result.reviews = reviews.reduce(into: []) { kept, pick in
            guard let id = listed[pick.review], !kept.contains(where: { $0.review == id }) else { return }
            kept.append(AskReviewPick(review: id, reply: pick.reply))
        }
        result.images = images.compactMap { pictures[$0] }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        result.answer = AskText.renumber(answer, renumber)
        return result
    }
}

/// How an answer's news lands for the person: a first sale or a new high (`cheer`), good news (`glad`), a drop, a bad
/// review or a failure (`concerned`), a question the data cannot answer (`puzzled`), or none of these (`calm`).
public enum AskMood: String, Codable, CaseIterable, Sendable {
    case calm, glad, cheer, concerned, puzzled
}

/// A note an answer asks to keep: one sentence in the person's words, and the project it is about by its id in the
/// context.
public struct AskNote: Codable, Hashable, Sendable {
    public var text: String
    public var project: String?

    public init(text: String, project: String? = nil) {
        self.text = text
        self.project = project
    }

    /// At most this many from one answer.
    static let limit = 3
}

/// A review an answer shows (`Review.id` once checked; "r3.2" as the model names it), with the reply 问问 drafted
/// for the person to change and publish themselves.
public struct AskReviewPick: Codable, Hashable, Sendable {
    public var review: String
    public var reply: String?

    public init(review: String, reply: String? = nil) {
        self.review = review
        self.reply = reply
    }

    /// At most this many under an answer.
    static let limit = 3
    static var maxReply: Int { AskActions.reviewReply.field("reply")?.maxLength ?? 0 }
}

public struct AskCard: Codable, Hashable, Sendable {
    public var label: String
    public var value: Double
    /// `count`, `money`, `percent`, `rating` or `number`.
    public var format: String
    public var currency: String?
    public var previous: Double?
    public var previousLabel: String?
    public var note: String?
    /// `posthog`, `revenuecat`, `app_store`, `google_play`, `web` or `context`.
    public var source: String
    public var callId: String?

    public init(label: String, value: Double, format: String = "count", currency: String? = nil, previous: Double? = nil, previousLabel: String? = nil, note: String? = nil, source: String, callId: String? = nil) {
        self.label = label
        self.value = value
        self.format = format
        self.currency = currency
        self.previous = previous
        self.previousLabel = previousLabel
        self.note = note
        self.source = source
        self.callId = callId
    }

    /// The platform the number was read from, when it was one.
    public var platform: ConnectorID? {
        Connectors.all.first { $0.wireName == source }?.id
    }

    /// The number as the card shows it.
    public func text(_ value: Double) -> String {
        switch format {
        case "money": currency.map { Format.money(value, currency: $0) } ?? Format.money(value)
        case "percent": Format.percent(value / 100)
        case "rating": Format.rating(value)
        case "count": Format.number(Int(value.rounded()))
        default: Format.decimal(value)
        }
    }

    /// The change against `previous`, as a share; nil when there is nothing to set it against.
    public var change: Double? {
        guard let previous, previous != 0, format != "percent" else { return nil }
        return (value - previous) / abs(previous)
    }
}

public struct AskLink: Codable, Hashable, Sendable {
    public var title: String
    public var url: String

    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }

    /// A page from the web rather than a pull request or issue the team's tools returned.
    public var isWeb: Bool {
        guard let host = URL(string: url)?.host()?.lowercased() else { return true }
        return !(host == "github.com" || host == "linear.app")
    }
}

/// Finding a card's number in what a tool returned.
public enum AskNumbers {
    /// Every number written in `text`.
    public static func all(in text: String) -> [Double] {
        let pattern = /-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?/
        return text.matches(of: pattern).compactMap { Double($0.output) }
    }

    /// Whether `value` is one of the numbers in `text`, allowing for the rounding a sentence does ("1.26" read as
    /// 1.3) and, for a percentage, a share written as a fraction (0.047 shown as 4.7%).
    public static func mentions(_ value: Double, in text: String, percent: Bool) -> Bool {
        let decimals = places(value)
        let scales: [Double] = percent ? [1, 100] : [1]
        return all(in: text).contains { candidate in
            scales.contains { scale in
                // A change written as a drop ("跌了 38.3%") is the size of a negative share.
                let scaled = percent ? abs(candidate * scale) : candidate * scale
                let wanted = percent ? abs(value) : value
                return abs(scaled - wanted) <= max(abs(wanted) * 0.005, 1e-9) || rounded(scaled, decimals) == wanted
            }
        }
    }

    static func places(_ value: Double) -> Int {
        for digits in 0...3 where rounded(value, digits) == value { return digits }
        return 4
    }

    static func rounded(_ value: Double, _ digits: Int) -> Double {
        let factor = pow(10, Double(digits))
        return (value * factor).rounded() / factor
    }
}

/// The answer's text: "[n]" right after a number cites card n.
public enum AskText {
    public struct Run: Hashable, Sendable {
        public var text: String
        /// The card the run cites, 1-based; nil for plain text.
        public var card: Int?
    }

    /// A space before the marker belongs to it: "seven days [1]." loses both, and "58 [1]" still cites 58.
    static var marker: Regex<(Substring, Substring)> { /\ ?\[(\d{1,2})\]/ }

    /// The text as runs: plain text, and each cited number with its card. The marker itself is not in any run.
    public static func runs(_ text: String) -> [Run] {
        var runs: [Run] = []
        var rest = Substring(text)
        while let match = rest.firstMatch(of: marker) {
            let before = rest[..<match.range.lowerBound]
            let number = citedNumber(in: before)
            let plain = before[..<number.startIndex]
            if !plain.isEmpty { runs.append(Run(text: String(plain), card: nil)) }
            // "12[1][2]": a second marker right after the first has no number of its own and is dropped.
            if !number.isEmpty { runs.append(Run(text: String(number), card: Int(match.output.1))) }
            rest = rest[match.range.upperBound...]
        }
        if !rest.isEmpty { runs.append(Run(text: String(rest), card: nil)) }
        return runs
    }

    /// The number written just before a marker: digits with their separators, sign, currency and unit, no spaces;
    /// or such a number and a word of at most two letters after it ("21 人[1]", "9,572 美元[1]"), which is where a
    /// sentence in Chinese tends to put the marker.
    static func citedNumber(in text: Substring) -> Substring {
        let none = text[text.endIndex...]
        let number = trailingNumber(text)
        if !number.isEmpty { return number }
        var unit = text.endIndex
        while unit > text.startIndex, text.distance(from: unit, to: text.endIndex) < 3 {
            let previous = text.index(before: unit)
            guard text[previous].isLetter else { break }
            unit = previous
        }
        guard unit < text.endIndex, text.distance(from: unit, to: text.endIndex) <= 2 else { return none }
        var end = unit
        if end > text.startIndex, text[text.index(before: end)] == " " { end = text.index(before: end) }
        let before = trailingNumber(text[..<end])
        return before.isEmpty ? none : text[before.startIndex...]
    }

    private static func trailingNumber(_ text: Substring) -> Substring {
        let allowed = Set("0123456789.,%$¥€£₩₹+-−万千亿kKmMbB×x") // l10n-ignore
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            guard allowed.contains(text[previous]) else { break }
            start = previous
        }
        let candidate = text[start...]
        return candidate.contains(where: \.isNumber) ? candidate : text[text.endIndex...]
    }

    /// Markers renumbered by `map` (old → new); markers not in it are removed.
    public static func renumber(_ text: String, _ map: [Int: Int]) -> String {
        text.replacing(marker) { match in
            Int(match.output.1).flatMap { map[$0] }.map { "[\($0)]" } ?? ""
        }
    }

    /// The text without markers, for copying and for VoiceOver.
    public static func plain(_ text: String) -> String {
        text.replacing(marker, with: "")
    }
}
