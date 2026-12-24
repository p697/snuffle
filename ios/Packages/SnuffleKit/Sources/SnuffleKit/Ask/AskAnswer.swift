import Foundation

/// A finished answer (`server/PROTOCOL.md`, "Answer").
public struct AskAnswer: Codable, Hashable, Sendable {
    /// The text, with "[n]" after a cited number and, once checked, "[[chart1]]" where a figure goes (`AskFigure`).
    public var answer: String
    public var cards: [AskCard]
    /// Function calls to draw (`AskVisual`), by id: those the text places first, in its order.
    public var charts: [String]
    /// How the charts show where that is not simply as their tool draws them (`AskProjection.figures`). The model's
    /// selection itself is never persisted.
    public var explorations: [AskExploration]?
    /// Number of introductory paragraphs when the model deliberately structured a long investigation.
    public var summaryParagraphs: Int?
    private var plan: [JSONValue]?
    /// Reviews to show, each with a reply 问问 drafted for it.
    public var reviews: [AskReviewPick]
    /// Pictures from pull requests and issues to show, by `AskImage.id` once checked.
    public var images: [String]
    public var followUps: [String]
    /// When the answer asks which of a few things they mean: the options, one tap each, in place of `followUps`.
    public var choices: [AskChoice]
    public var links: [AskLink]
    /// How the news lands for the person, which the cat shows when the answer comes back.
    public var mood: AskMood
    /// What the person wrote in this message to keep in mind, and the notes they say no longer hold (`<memory>` ids).
    /// The app changes the notes once the answer is done (`MemoryBook.apply`): an answer, written once at the end, is
    /// no scratchpad, where a tool called mid-answer was one.
    public var remember: [AskNote]
    public var forget: [String]
    /// The local receipt must not imply that an invalid proposal took effect.
    public private(set) var memoryRejected = false

    public init(answer: String, cards: [AskCard] = [], charts: [String] = [], reviews: [AskReviewPick] = [], images: [String] = [], followUps: [String] = [], choices: [AskChoice] = [], links: [AskLink] = [], mood: AskMood = .calm, remember: [AskNote] = [], forget: [String] = []) {
        self.answer = answer
        self.cards = cards
        self.charts = charts
        self.reviews = reviews
        self.images = images
        self.followUps = followUps
        self.choices = choices
        self.links = links
        self.mood = mood
        self.remember = remember
        self.forget = forget
    }

    enum CodingKeys: String, CodingKey { case answer, cards, charts, explorations, summaryParagraphs, reviews, images, followUps, choices, links, mood, remember, forget }

    /// An answer kept before several charts could each have a form of their own.
    private enum LegacyKeys: String, CodingKey { case exploration }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        answer = try container.decodeIfPresent(String.self, forKey: .answer) ?? ""
        cards = (try? container.decodeIfPresent([AskCard].self, forKey: .cards)) ?? []
        charts = (try? container.decodeIfPresent([String].self, forKey: .charts)) ?? []
        explorations = try? container.decodeIfPresent([AskExploration].self, forKey: .explorations)
        if explorations == nil, let one = try? decoder.container(keyedBy: LegacyKeys.self).decode(AskExploration.self, forKey: .exploration) {
            explorations = [one]
        }
        if let count = try? container.decode(Int.self, forKey: .summaryParagraphs), (1...2).contains(count) {
            summaryParagraphs = count
        }
        reviews = (try? container.decodeIfPresent([AskReviewPick].self, forKey: .reviews)) ?? []
        images = (try? container.decodeIfPresent([String].self, forKey: .images)) ?? []
        followUps = (try? container.decodeIfPresent([String].self, forKey: .followUps)) ?? []
        choices = (try? container.decodeIfPresent([AskChoice].self, forKey: .choices)) ?? []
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
        let parsed = JSONValue.parse(body)
        guard var raw = parsed?.fields != nil ? parsed : embedded(in: body) else {
            // Cut-off JSON is not an answer; plain text from a model that ignored the shape is.
            guard !body.hasPrefix("{") else { return nil }
            let text = plain(body)
            return text.isEmpty ? nil : AskAnswer(answer: text)
        }
        // The call written out inside the answer it should have filled.
        if let inner = raw["answer"]?.text.flatMap(called(in:)) { raw = inner }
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
                callId: source == "web" ? nil : item["callId"]?.text,
                previousCallId: previous == nil || source == "web" ? nil : item["previousCallId"]?.text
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
        var choices: [AskChoice] = []
        for item in raw["choices"]?.items ?? [] {
            guard let label = item["label"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                  !choices.contains(where: { $0.label == label }) else { continue }
            let detail = item["detail"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            choices.append(AskChoice(label: label, detail: detail?.isEmpty == false ? detail : nil))
        }
        // One option is no choice.
        if choices.count < 2 { choices = [] }
        var links: [AskLink] = []
        for item in raw["links"]?.items ?? [] {
            guard let url = item["url"]?.string.flatMap(webURL), let found = pages[url], !links.contains(where: { $0.url == url }) else { continue }
            let title = item["title"]?.string ?? (found.isEmpty ? URL(string: url)?.host() ?? url : found)
            links.append(AskLink(title: title, url: url))
        }
        let (remember, forget) = AskNote.changes(in: raw)
        let requested = ["remember", "forget"].contains { key in
            guard let field = raw[key], field != .null else { return false }
            return field.items?.isEmpty != true
        }
        var result = AskAnswer(
            answer: AskText.renumber(answer, renumber), cards: cards, charts: Array(charts.prefix(AskFigure.Kind.chart.limit)),
            reviews: Array(reviews.prefix(AskFigure.Kind.review.limit)), images: Array(images.prefix(AskFigure.Kind.image.limit)),
            followUps: choices.isEmpty ? Array(followUps.prefix(3)) : [], choices: Array(choices.prefix(AskChoice.limit)), links: Array(links.prefix(5)),
            mood: raw["mood"]?.text.flatMap(AskMood.init(rawValue:)) ?? .calm,
            remember: remember, forget: forget
        )
        result.memoryRejected = requested && remember.isEmpty && forget.isEmpty
        if case .number(let n) = raw["summaryParagraphs"], n == 1 || n == 2 {
            result.summaryParagraphs = Int(n)
        }
        result.plan = AskProjection.plans(raw[chartsField])
        return result
    }

    /// The field that says how a chart shows. The answer's fields are written in the order of their names, and this
    /// one has to come before `answer`: a chart is on screen as soon as the text reaches it, in its final form.
    static let chartsField = "aboutCharts"

    /// The answer object a Chat Completions model wrote after some text of its own.
    static func embedded(in text: String) -> JSONValue? {
        if let called = called(in: text) { return called }
        guard let start = text.firstMatch(of: /\{\s*"(?:aboutCharts|answer)"\s*:/)?.range.lowerBound,
              let end = text.lastIndex(of: "}"), start < end,
              let raw = JSONValue.parse(String(text[start...end])), raw.fields != nil else { return nil }
        return raw
    }

    /// The answer when Claude wrote its `answer` call out as text instead of making it (`<parameter name="answer">…`,
    /// or the answer in `<answer>…</answer>` and the rest as parameters): each value, as JSON where it is JSON.
    static func called(in text: String) -> JSONValue? {
        guard text.contains("<parameter name=\"") else { return nil }
        var fields: [String: JSONValue] = [:]
        if let answer = text.firstMatch(of: /<answer>((?s).*?)<\/answer>/) { fields["answer"] = .string(String(answer.output.1)) }
        for match in text.matches(of: /<parameter name="(\w+)">((?s).*?)<\/parameter>/) {
            let value = String(match.output.2)
            fields[String(match.output.1)] = JSONValue.parse(value).flatMap { $0.items != nil || $0.fields != nil ? $0 : nil } ?? .string(value)
        }
        return fields["answer"] == nil ? nil : .object(fields)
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
        AskText.droppingEmptyFences(
            text.replacing(/\s*\(\[[^\]]*\]\(https?:\/\/[^)\s]+\)\)/, with: "")
                .replacing(/\[([^\]]+)\]\(https?:\/\/[^)\s]+\)/) { String($0.output.1) }
                .replacing(/\*\*([^*\n]+)\*\*/) { String($0.output.1) }
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Check against the phone's scoped results, including only earlier reads that this follow-up kept. `shown` is
    /// how the charts showed while the answer streamed, which they keep.
    public func verified(in thread: AskThread, shown: [String: AskExploration]? = nil) -> AskAnswer {
        let figures = shown ?? AskProjection.figures(plan ?? [], in: thread)
        // Either read of a pair names the one chart they share.
        let charts = thread.charts.mapValues { figures[$0]?.callId ?? $0 }
        var result = verified(evidence: AskEvidence(thread, cards: cards), charts: charts,
                              reviews: thread.listed(.review), images: thread.listed(.image))
        result.plan = nil
        if result.reviews.isEmpty {
            result.answer = AskText.locating(result.cards, in: result.answer)
        }
        let kept = result.charts.compactMap { figures[$0] }
        result.explorations = kept.isEmpty ? nil : kept
        return result
    }

    /// Kept cards and figures in the order they appear, with missing references removed and markers renumbered.
    func verified(evidence: AskEvidence = AskEvidence(), charts names: [String: String] = [:],
                  reviews listed: [String: String] = [:], images pictures: [String: String] = [:]) -> AskAnswer {
        var kept: [AskCard] = []
        var renumber: [Int: Int] = [:]
        let cited = AskText.runs(answer).filter { $0.card != nil }
        for (index, card) in cards.prefix(6).enumerated() {
            guard let checked = evidence.check(card, linked: links.contains(where: \.isWeb)),
                  !cited.contains(where: { $0.card == index + 1 && !checked.agrees(with: $0.text) }) else { continue }
            kept.append(checked)
            renumber[index + 1] = kept.count
        }
        var result = self
        result.cards = kept
        let placed = AskText.figures(in: answer) { name in
            names[name].map(AskFigure.chart) ?? listed[name].map(AskFigure.review) ?? pictures[name].map(AskFigure.image)
        }
        let drafts = reviews.reduce(into: [String: String]()) { drafts, pick in
            if let id = listed[pick.review], drafts[id] == nil, let reply = pick.reply { drafts[id] = reply }
        }
        result.charts = []
        result.reviews = []
        result.images = []
        func add(_ figure: AskFigure) {
            switch figure {
            case .chart(let id) where !result.charts.contains(id) && result.charts.count < AskFigure.Kind.chart.limit:
                result.charts.append(id)
            case .review(let id) where !result.reviews.contains(where: { $0.review == id }) && result.reviews.count < AskFigure.Kind.review.limit:
                result.reviews.append(AskReviewPick(review: id, reply: drafts[id]))
            case .image(let id) where !result.images.contains(id) && result.images.count < AskFigure.Kind.image.limit:
                result.images.append(id)
            default: break
            }
        }
        placed.compactMap { $0 }.forEach(add)
        charts.compactMap { names[$0] }.forEach { add(.chart($0)) }
        reviews.compactMap { listed[$0.review] }.forEach { add(.review($0)) }
        images.compactMap { pictures[$0] }.forEach { add(.image($0)) }
        var marker = 0
        result.answer = AskText.renumber(answer, renumber).replacing(AskText.figureMarker) { _ in
            defer { marker += 1 }
            return placed[marker].flatMap(result.token).map { "[[\($0)]]" } ?? ""
        }
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    /// A checked number in a sentence is already a link to its evidence. Keep the extra tile when
    /// the answer would otherwise lose a comparison. Older cards have no resolved field.
    public var needsNumberTiles: Bool {
        guard cards.count == 1, let card = cards.first, card.field != nil else { return !cards.isEmpty }
        guard card.previous != nil else { return false }
        return card.previousCallId != card.callId || !inlineComparisons.contains(1)
    }

    /// One-based cards whose previous value is already readable in the answer.
    public var inlineComparisons: Set<Int> {
        let checked = cards.prefix(6)
        guard checked.contains(where: { $0.previous != nil && $0.field != nil }) else { return [] }
        let amounts = AskText.comparisonAmounts(in: answer)
        return Set(checked.enumerated().compactMap { index, card in
            guard let previous = card.previous, card.field != nil else { return nil }
            let before = card.text(previous)
            return before != card.text(card.value) && amounts.contains(before) ? index + 1 : nil
        })
    }

    /// How the checked text names a figure it places: its kind and its place among that kind's ("chart1").
    func token(_ figure: AskFigure) -> String? {
        let index: Int? = switch figure {
        case .chart(let id): charts.firstIndex(of: id)
        case .review(let id): reviews.firstIndex { $0.review == id }
        case .image(let id): images.firstIndex(of: id)
        }
        return index.map { "\(figure.kind.rawValue)\($0 + 1)" }
    }

    /// The figure a checked text's marker names ("chart1"); nil for any other name.
    public func figure(_ token: String) -> AskFigure? {
        for kind in AskFigure.Kind.allCases where token.hasPrefix(kind.rawValue) {
            guard let place = Int(token.dropFirst(kind.rawValue.count)), place > 0 else { return nil }
            let index = place - 1
            return switch kind {
            case .chart: charts.indices.contains(index) ? .chart(charts[index]) : nil
            case .review: reviews.indices.contains(index) ? .review(reviews[index].review) : nil
            case .image: images.indices.contains(index) ? .image(images[index]) : nil
            }
        }
        return nil
    }

    /// Has anything to show after the phone has removed unavailable or invalid references.
    var hasContent: Bool {
        !answer.isEmpty || !cards.isEmpty || !charts.isEmpty || !reviews.isEmpty || !images.isEmpty
    }

    /// How one of the charts shows; nil as its tool draws it.
    public func exploration(of id: String) -> AskExploration? { explorations?.first { $0.callId == id } }

    /// The figures the text does not place, which follow it: charts, then reviews, then pictures.
    public var unplaced: [AskFigure] {
        let placed = Set(AskText.figures(in: answer, resolve: figure).compactMap { $0 })
        let all = charts.map(AskFigure.chart) + reviews.map { AskFigure.review($0.review) } + images.map(AskFigure.image)
        return all.filter { !placed.contains($0) }
    }
}

/// What an answer shows between its paragraphs, or after its text when the text does not place it: a result the app
/// draws, a review, or a picture from a pull request or issue.
public enum AskFigure: Hashable, Sendable {
    /// A function call's result (`AskVisual`), by call id.
    case chart(String)
    /// A review, by `Review.id`.
    case review(String)
    /// A picture, by `AskImage.id`.
    case image(String)

    public enum Kind: String, CaseIterable, Sendable {
        case chart, review, image

        /// At most this many in one answer.
        public var limit: Int {
            switch self {
            case .chart: 4
            case .review: 3
            case .image: 4
            }
        }
    }

    public var kind: Kind {
        switch self {
        case .chart: .chart
        case .review: .review
        case .image: .image
        }
    }
}

/// How an answer's news lands for the person: a first sale or a new high (`cheer`), good news (`glad`), a drop, a bad
/// review or a failure (`concerned`), a question the data cannot answer (`puzzled`), or none of these (`calm`).
public enum AskMood: String, Codable, CaseIterable, Sendable {
    case calm, glad, cheer, concerned, puzzled
}

/// A note an answer asks to keep. Nil inherits the question's scope or a corrected note's previous scope.
public struct AskNote: Codable, Hashable, Sendable {
    public var text: String
    public var project: String?

    public var definition: AskCounting.Kind?
    /// The current user message is the only source of an automatic write. Drop the temporary
    /// excerpt before encoding an answer or saving any notes.
    var quote: String? = nil
    enum CodingKeys: String, CodingKey { case text, project, definition }

    public init(text: String, project: String? = nil, definition: AskCounting.Kind? = nil, quote: String? = nil) {
        self.text = text
        self.project = project
        self.definition = definition
        self.quote = quote
    }

    /// No word lists. Require the user's own words and enough text to identify the claim. A short
    /// assent or coincidental fragment is not evidence for a fact found in a tool or prior turn.
    func isAnchored(in question: String) -> Bool {
        guard let quote, quote.count <= 80, !quote.isEmpty else { return false }
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
        }
        let anchor = normalized(quote)
        let note = normalized(text)
        guard Self.isSubstantive(anchor), normalized(question).contains(anchor) else { return false }
        return note.filter { $0.isLetter || $0.isNumber }.count >= 4 && anchor.contains(note)
    }

    static func isSubstantive(_ text: String, allowShortReference: Bool = false) -> Bool {
        let letters = text.filter { $0.isLetter || $0.isNumber }
        guard Set(letters).count >= 3 else { return false }
        // A three-ideograph instruction can refer to the last note. Limit this exception to
        // one exact, visible target. It cannot create a note or authorize a batch of deletions.
        return letters.count >= 4 || (allowShortReference && letters.unicodeScalars.allSatisfy { $0.properties.isIdeographic })
    }

    /// At most this many from one answer.
    static let limit = 3
    /// Explicitly global even when asked about one project. Project ids are hexadecimal.
    public static let allProjects = "all"

    /// Read both lists together. A malformed scope or half of a correction must never become a global note or a
    /// standalone delete. The strict answer schema requires an explicit string or null for each scope.
    static func changes(in raw: JSONValue) -> ([AskNote], [String]) {
        let requested = raw["remember"]?.items ?? []
        let dropped = raw["forget"]?.items ?? []
        guard raw["remember"] == nil || raw["remember"]?.items != nil,
              raw["forget"] == nil || raw["forget"]?.items != nil,
              requested.count <= limit, dropped.count <= MemoryNote.limit else { return ([], []) }
        var ids: [String] = []
        for value in dropped {
            guard case .string(let name) = value else { return ([], []) }
            let id = AskRun.normalized(name)
            guard !id.isEmpty else { return ([], []) }
            ids.append(id)
        }
        var remember: [AskNote] = []
        var forget: [String] = []
        for (index, item) in requested.enumerated() {
            // A single verbatim field avoids asking the model to duplicate the same phrase.
            // A separate proposed text, if present, must still pass the same containment check.
            guard case .string(let value) = item["text"] ?? item["quote"] else { return ([], []) }
            let text = MemoryNote.clean(value)
            let project: String?
            switch item["project"] {
            case .null: project = nil
            case .string(let value):
                let id = AskRun.normalized(value)
                guard !id.isEmpty else { return ([], []) }
                project = id
            default: return ([], [])
            }
            guard !text.isEmpty else { return ([], []) }
            let kind: AskCounting.Kind?
            switch item["definition"] {
            case nil, .null, .string("note"): kind = nil
            case .string(let value):
                guard let parsed = AskCounting.Kind(rawValue: value) else { return ([], []) }
                kind = parsed
            default: return ([], [])
            }
            guard item["quote"] == nil || item["quote"] == .null || item["quote"]?.text != nil else { return ([], []) }
            let note = AskNote(text: text, project: project, definition: kind, quote: item["quote"]?.text)
            // Identical replacements can inherit different projects. Collapse only repeated pairs.
            if ids.indices.contains(index) {
                if let earlier = forget.firstIndex(of: ids[index]) {
                    guard remember[earlier] == note else { return ([], []) }
                    continue
                }
                forget.append(ids[index])
            } else if remember.dropFirst(forget.count).contains(note) { continue }
            remember.append(note)
        }
        for id in ids.dropFirst(requested.count) where !forget.contains(id) { forget.append(id) }
        return (remember, forget)
    }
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

    static var maxReply: Int { AskActions.reviewReply.field("reply")?.maxLength ?? 0 }
}

public struct AskCard: Codable, Hashable, Sendable {
    public var label: String
    public var value: Double
    /// `count`, `money`, `percent`, `rating` or `number`.
    public var format: String
    /// Display units are taken from the cited field on the phone.
    public var unit: AskVisual.Unit?
    public var currency: String?
    public var previous: Double?
    public var previousLabel: String?
    public var note: String?
    /// `posthog`, `revenuecat`, `app_store`, `google_play`, `web` or `context`.
    public var source: String
    public var callId: String?
    /// The coordinates in the phone's results, filled only by verification. Array positions start at zero.
    public var field: String?
    public var previousCallId: String?
    public var previousField: String?
    /// Exact source dates for two independent reads. Partial windows retain the tool's own description.
    public var period: Period?
    public var previousPeriod: Period?

    public var comparisonLabel: String? {
        // An anchored daily comparison skips the change date within one read.
        if previousCallId != callId || previousField?.hasPrefix("summary.comparison.") == true {
            return previousPeriod?.label ?? previousLabel
        }
        return previousLabel
    }

    public struct Period: Codable, Hashable, Sendable {
        public let from: String
        public let to: String

        init?(day: String) {
            guard AskDay(day) != nil else { return nil }
            from = day
            to = day
        }

        init?(_ span: JSONValue?) {
            guard span?["until"] == nil, span?["partialDay"] == nil,
                  let first = span?["from"]?.text, let last = span?["to"]?.text,
                  first <= last, AskDay(first) != nil, AskDay(last) != nil else { return nil }
            from = first
            to = last
        }

        public var label: String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return (from == to ? [from] : [from, to]).compactMap(AskDay.init).map {
                Format.date($0.start(in: .gmt), now: .now, calendar: calendar)
            }.joined(separator: "–")
        }
    }

    public init(label: String, value: Double, format: String = "count", currency: String? = nil, previous: Double? = nil, previousLabel: String? = nil, note: String? = nil, source: String, callId: String? = nil, previousCallId: String? = nil) {
        self.label = label
        self.value = value
        self.format = format
        self.currency = currency
        self.previous = previous
        self.previousLabel = previousLabel
        self.note = note
        self.source = source
        self.callId = callId
        self.previousCallId = previousCallId
    }

    /// The platform the number was read from, when it was one.
    public var platform: ConnectorID? {
        Connectors.all.first { $0.wireName == source }?.id
    }

    /// The number as the card shows it.
    public func text(_ value: Double) -> String {
        if let unit { return unit.text(value) }
        return switch format {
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

/// One of the few things an answer asks the person to pick between ("which project?"): sent as their next message when
/// they tap it.
public struct AskChoice: Codable, Hashable, Sendable {
    public var label: String
    /// A few words that tell it apart; nil when the label says enough.
    public var detail: String?

    public static let limit = 4

    public init(label: String, detail: String? = nil) {
        self.label = label
        self.detail = detail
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
        guard text.utf8.contains(0x5B) else { return text.isEmpty ? [] : [Run(text: text, card: nil)] }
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

    /// The number written just before a marker: digits with their localized separators, sign, currency and unit;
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
        if end > text.startIndex, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
        let before = trailingNumber(text[..<end])
        return before.isEmpty ? none : text[before.startIndex...]
    }

    private static let numberMarks = Set(".,٫٬+−-万千亿kKmMbB×x\u{200e}\u{200f}\u{061c}\u{2066}\u{2069}") // l10n-ignore
    private static func decimalDigit(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
    }

    private static let units = Set("%٪％$¥€£₩₹")
    private static let separators = Set("\u{a0}\u{202f}\u{2009}")

    private static func trailingNumber(_ text: Substring) -> Substring {
        var start = text.endIndex
        var sawDigit = false
        while start > text.startIndex {
            let previous = text.index(before: start)
            let character = text[previous]
            let digit = decimalDigit(character)
            if digit || numberMarks.contains(character) || units.contains(character) {
                sawDigit = sawDigit || digit
                start = previous
                continue
            }
            // Locale formatters put spaces beside currency and percent symbols, and narrow
            // nonbreaking spaces between groups of digits. Don't join adjacent prose numbers.
            guard previous > text.startIndex, start < text.endIndex,
                  character == " " || separators.contains(character) else { break }
            let leftIndex = text.index(before: previous)
            let left = text[leftIndex], right = text[start]
            let suffix = !sawDigit && decimalDigit(left) && units.contains(right)
            let prefix = units.contains(left) && decimalDigit(right) &&
                (leftIndex == text.startIndex || !decimalDigit(text[text.index(before: leftIndex)]))
            guard suffix || prefix || separators.contains(character) && decimalDigit(left) && decimalDigit(right) else { break }
            start = previous
        }
        let candidate = text[start...]
        return sawDigit ? candidate : text[text.endIndex...]
    }

    /// The cards the text cites, each once, in the order it first cites them.
    public static func cited(_ text: String) -> [Int] {
        runs(text).compactMap(\.card).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Markers renumbered by `map` (old → new); markers not in it are removed.
    public static func renumber(_ text: String, _ map: [Int: Int]) -> String {
        text.replacing(marker) { match in
            Int(match.output.1).flatMap { map[$0] }.map { "[\($0)]" } ?? ""
        }
    }

    /// The text without markers, for copying, for VoiceOver and for a follow-up's history.
    public static func plain(_ text: String) -> String {
        text.replacing(marker, with: "")
            .replacing(figureMarker, with: "")
            .replacing(/[ \t]+\n/, with: "\n")
            .replacing(/\n{3,}/, with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An empty code block ending the text ("```cards\n```", "```json\n{}\n```"): Sonnet now and then closes an answer
    /// with one where cards would go, and the app, which draws no code blocks, would show its backticks.
    static var emptyFence: Regex<Substring> { /\s*\n[ \t]*```[A-Za-z0-9_-]*\s*(?:\{\s*\}|\[\s*\])?\s*```\s*$/ }

    /// The end of text still streaming that may yet turn into an `emptyFence`.
    static var emptyFenceStart: Regex<Substring> { /\s*\n[ \t]*(?:`{1,2}|```[A-Za-z0-9_-]*\s*(?:\{\s*\}?|\[\s*\]?)?\s*`{0,3}\s*)?$/ }

    /// A model sometimes serializes its UI metadata after prose. Treat the reserved block as
    /// neither a card nor instructions. Keep code in other languages, including real JSON samples.
    static var metadataFence: Regex<Substring> { /\n[ \t]*```(?:cards|panels|aboutCharts)[ \t]*\r?\n\s*[\[\{]/ }

    /// The visible text before any reserved metadata and without empty trailing code blocks.
    static func droppingEmptyFences(_ text: String) -> String {
        var text = text
        if let marker = text.firstMatch(of: metadataFence) {
            text = String(text[..<marker.range.lowerBound]).replacing(/\s+$/, with: "")
        }
        while let match = text.firstMatch(of: emptyFence) { text = String(text[..<match.range.lowerBound]) }
        return text
    }

    /// "[[r2]]": a figure shown where it stands, named as the model names a result ("r2", "r3.2", "a1" or a call id)
    /// while the answer is written, and by its place once checked ("chart1", `AskAnswer.verified`).
    public static var figureMarker: Regex<(Substring, Substring)> { /\[\[\s*([A-Za-z0-9_.:\-]{1,80})\s*\]\]/ }

    /// For each figure marker in `text`, in order, the figure to show there: the first time a name `resolve` knows
    /// comes up, while its kind has room (`AskFigure.Kind.limit`). The same while the answer streams and once it is
    /// checked, so a figure that shows while it is written stays.
    public static func figures(in text: String, resolve: (String) -> AskFigure?) -> [AskFigure?] {
        guard text.contains("[[") else { return [] }
        var shown = Set<AskFigure>()
        var counts: [AskFigure.Kind: Int] = [:]
        return text.matches(of: figureMarker).map { match in
            guard let figure = resolve(String(match.output.1)), !shown.contains(figure),
                  counts[figure.kind, default: 0] < figure.kind.limit else { return nil }
            shown.insert(figure)
            counts[figure.kind, default: 0] += 1
            return figure
        }
    }
}
