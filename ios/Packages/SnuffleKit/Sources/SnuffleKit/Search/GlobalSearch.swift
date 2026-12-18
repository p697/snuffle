import Foundation

/// One saved PostHog insight returned by metadata search, with any cached result PostHog already kept.
public struct InsightSearchHit: Hashable, Sendable, Identifiable {
    public var tile: InsightTile
    public var cachedResult: InsightResult?

    public var id: Int { tile.id }

    public init(tile: InsightTile, cachedResult: InsightResult? = nil) {
        self.tile = tile
        self.cachedResult = cachedResult
    }
}

/// Issues, pull requests and releases returned by a remote search across GitHub and Linear for one project.
public struct WorkSearchResult: Sendable, Equatable {
    public var items: [WorkItem]
    public var failedSources: [ConnectorID]

    public init(items: [WorkItem] = [], failedSources: [ConnectorID] = []) {
        self.items = items
        self.failedSources = failedSources
    }
}

/// Files matched by an explicit GitHub code search.
public struct CodeSearchResult: Sendable, Equatable {
    public var total: Int
    public var hits: [CodeHit]

    public init(total: Int = 0, hits: [CodeHit] = []) {
        self.total = total
        self.hits = hits
    }
}

/// Parsed query for global search and the 问问 attachment picker: normalized terms, bilingual analytics synonyms,
/// and exact issue/PR references (`LUM-212`, `#485`, `owner/repo#485`).
public struct SearchTerms: Hashable, Sendable {
    public let raw: String
    /// Individual whitespace-separated tokens from the user's input.
    public let tokens: [String]
    /// English / bilingual aliases expanded from the user's tokens (never including the original tokens themselves).
    public let synonyms: [String]
    /// An explicit GitHub PR/issue ref (`#485`, `owner/repo#485`) or Linear identifier (`LUM-212`). Bare digits like
    /// `"30"` are not treated as refs so searches like `"30"` still find "30 日活跃".
    public let exactRef: WorkRef?
    /// Words safe to pass to GitHub/Linear search APIs (original tokens + primary English aliases when the query is
    /// non-ASCII, up to 5 words).
    public let remoteWorkWords: [String]
    /// Queries to send to PostHog's `insights/?search=` endpoint: the user's trimmed query, plus the primary English
    /// synonym when a CJK/localized term maps to one (e.g. "留存" → "retention").
    public let remoteInsightQueries: [String]

    public init(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        raw = trimmed
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace || $0 == "、" || $0 == "," || $0 == "，" }).map(String.init)
        tokens = parts

        // Detect explicit ticket refs (`LUM-212`, `#485`, `owner/repo#485`, or full GitHub/Linear URLs).
        if let parsed = WorkRef(trimmed), Self.isExplicitRef(trimmed, parsed: parsed) {
            exactRef = parsed
        } else {
            exactRef = nil
        }

        // Expand bilingual product/analytics synonyms so Chinese queries find English PostHog charts and vice versa.
        var expanded: [String] = []
        var seen = Set(parts.map { $0.lowercased() } + [trimmed.lowercased()])
        var primaryEnglishAlias: String?
        let lowerRaw = trimmed.lowercased()
        for group in Self.synonymGroups {
            let hit = group.triggers.contains { trigger in
                lowerRaw.contains(trigger) || parts.contains { $0.lowercased() == trigger }
            }
            guard hit else { continue }
            if primaryEnglishAlias == nil, !trimmed.allSatisfy(\.isASCII) {
                primaryEnglishAlias = group.englishLead
            }
            for alias in group.aliases where seen.insert(alias.lowercased()).inserted {
                expanded.append(alias)
            }
        }
        synonyms = expanded

        // Remote PostHog insight queries: original query + at most one English lead alias for non-ASCII queries.
        var insightQueries: [String] = trimmed.isEmpty ? [] : [trimmed]
        if let primaryEnglishAlias, !insightQueries.contains(where: { $0.caseInsensitiveCompare(primaryEnglishAlias) == .orderedSame }) {
            insightQueries.append(primaryEnglishAlias)
        }
        remoteInsightQueries = insightQueries

        // Remote GitHub/Linear words: sanitized tokens (+ English lead alias if non-ASCII).
        var work = AskWork.words(trimmed)
        if let primaryEnglishAlias, !work.contains(where: { $0.caseInsensitiveCompare(primaryEnglishAlias) == .orderedSame }), work.count < 5 {
            work.append(primaryEnglishAlias)
        }
        remoteWorkWords = work
    }

    public var isEmpty: Bool { raw.isEmpty }

    /// Whether the query is specific enough to issue remote metadata searches (at least 2 ASCII chars or 1 CJK char).
    public var allowsRemote: Bool {
        guard !raw.isEmpty else { return false }
        if exactRef != nil { return true }
        return raw.count >= 2 || raw.contains(where: { !$0.isASCII })
    }

    /// All terms worth highlighting in matched text (user tokens first, longest first, then synonyms).
    public var highlightTerms: [String] {
        let base = tokens.isEmpty ? (raw.isEmpty ? [] : [raw]) : tokens
        return (base + synonyms).sorted { $0.count > $1.count }
    }

    /// Additional searchable keywords representing an `InsightTile.Kind`.
    public static func kindKeywords(for kind: InsightTile.Kind) -> [String] {
        switch kind {
        case .retention: ["留存", "retention", "cohort"] // l10n-ignore
        case .funnel: ["漏斗", "转化", "funnel", "conversion"] // l10n-ignore
        case .lifecycle: ["生命周期", "lifecycle"] // l10n-ignore
        case .stickiness: ["粘性", "stickiness"] // l10n-ignore
        case .paths: ["路径", "paths"] // l10n-ignore
        case .trends: ["趋势", "走势", "trends"] // l10n-ignore
        case .table: ["表格", "sql", "hogql", "table"] // l10n-ignore
        case .text, .unsupported: []
        }
    }

    private static func isExplicitRef(_ text: String, parsed: WorkRef) -> Bool {
        switch parsed {
        case .linear:
            return true
        case .github(let repository, _):
            return repository != nil || text.hasPrefix("#") || text.lowercased().hasPrefix("http")
        }
    }

    private struct SynonymGroup {
        /// Substrings that activate this group (lowercased).
        var triggers: [String]
        /// Primary English term sent to PostHog/GitHub/Linear when the user searches in Chinese.
        var englishLead: String
        /// All related terms matched locally.
        var aliases: [String]
    }

    private static let synonymGroups: [SynonymGroup] = [
        SynonymGroup(triggers: ["留存", "回访", "retention", "cohort"], englishLead: "retention", aliases: ["留存", "回访", "retention", "cohort"]), // l10n-ignore
        SynonymGroup(triggers: ["漏斗", "转化", "funnel", "conversion"], englishLead: "funnel", aliases: ["漏斗", "转化", "funnel", "conversion"]), // l10n-ignore
        SynonymGroup(triggers: ["活跃", "日活", "周活", "月活", "dau", "wau", "mau", "active"], englishLead: "active", aliases: ["活跃", "active", "dau", "wau", "mau"]), // l10n-ignore
        SynonymGroup(triggers: ["新增", "注册", "signup", "sign_up", "new user"], englishLead: "signup", aliases: ["新增", "注册", "signup", "sign_up", "new"]), // l10n-ignore
        SynonymGroup(triggers: ["收入", "营收", "付费", "金额", "revenue", "mrr", "purchase"], englishLead: "revenue", aliases: ["收入", "营收", "付费", "revenue", "mrr", "purchase", "pricing"]), // l10n-ignore
        SynonymGroup(triggers: ["订阅", "会员", "付费墙", "subscription", "paywall", "trial"], englishLead: "subscription", aliases: ["订阅", "试用", "付费墙", "subscription", "paywall", "trial", "mrr"]), // l10n-ignore
        SynonymGroup(triggers: ["订单", "order"], englishLead: "order", aliases: ["订单", "order", "purchase"]), // l10n-ignore
        SynonymGroup(triggers: ["崩溃", "闪退", "报错", "crash", "anr"], englishLead: "crash", aliases: ["崩溃", "闪退", "crash", "anr", "bug"]), // l10n-ignore
        SynonymGroup(triggers: ["粘性", "stickiness"], englishLead: "stickiness", aliases: ["粘性", "stickiness"]), // l10n-ignore
        SynonymGroup(triggers: ["生命周期", "lifecycle"], englishLead: "lifecycle", aliases: ["生命周期", "lifecycle"]), // l10n-ignore
        SynonymGroup(triggers: ["路径", "paths"], englishLead: "paths", aliases: ["路径", "paths"]), // l10n-ignore
        SynonymGroup(triggers: ["评分", "评论", "评价", "rating", "review"], englishLead: "review", aliases: ["评分", "评论", "rating", "review"]), // l10n-ignore
        SynonymGroup(triggers: ["引导", "新手", "onboarding"], englishLead: "onboarding", aliases: ["引导", "onboarding"]), // l10n-ignore
        SynonymGroup(triggers: ["同步", "sync"], englishLead: "sync", aliases: ["同步", "sync"]), // l10n-ignore
        SynonymGroup(triggers: ["安装", "下载", "install"], englishLead: "install", aliases: ["安装", "install"]), // l10n-ignore
        SynonymGroup(triggers: ["浏览", "访问", "pageview", "visit", "visitor", "session"], englishLead: "visit", aliases: ["浏览", "访问", "访客", "pageview", "visit", "visitor", "session"]) // l10n-ignore
    ]
}

/// How strongly a candidate item matched `SearchTerms`, plus an optional snippet showing where a secondary field
/// (description, body, explanation, tags) matched.
public struct SearchMatch: Hashable, Sendable {
    public var score: Int
    /// Whether the title/ref itself contained a match (false means only description/tags/explanation/kind matched).
    public var matchedPrimary: Bool
    /// Compact excerpt from the matching secondary field when helpful for readability.
    public var snippet: String?

    public init(score: Int, matchedPrimary: Bool, snippet: String? = nil) {
        self.score = score
        self.matchedPrimary = matchedPrimary
        self.snippet = snippet
    }

    /// Evaluates `primary` texts (e.g. title, ref) and `secondary` fields (labeled excerpts such as description,
    /// explanation, tags, body) against `terms`. Returns nil when nothing matches.
    public static func evaluate(
        _ terms: SearchTerms,
        primary: [String],
        secondary: [(text: String, showSnippet: Bool)] = [],
        exactRefMatch: Bool = false
    ) -> SearchMatch? {
        guard !terms.isEmpty else { return nil }
        if exactRefMatch {
            return SearchMatch(score: 120, matchedPrimary: true, snippet: nil)
        }

        let cleanPrimary = primary.filter { !$0.isEmpty }
        let cleanSecondary = secondary.filter { !$0.text.isEmpty }

        // 1. Direct user query match on primary fields.
        if let primaryScore = directScore(terms, in: cleanPrimary) {
            return SearchMatch(score: primaryScore, matchedPrimary: true, snippet: nil)
        }

        // 2. Direct user query match on secondary fields (description, body, explanation, tags).
        for field in cleanSecondary {
            if containsAllTokens(terms, in: field.text) {
                let snippet = field.showSnippet ? excerpt(from: field.text, matching: terms.tokens.isEmpty ? [terms.raw] : terms.tokens) : nil
                return SearchMatch(score: 48, matchedPrimary: false, snippet: snippet)
            }
        }

        // 3. Multi-token match spanning primary + secondary combined (e.g. "lumen retention").
        if terms.tokens.count > 1 {
            let combined = (cleanPrimary + cleanSecondary.map(\.text)).joined(separator: " ")
            if containsAllTokens(terms, in: combined) {
                let snippet = cleanSecondary.first { field in
                    field.showSnippet && terms.tokens.contains { tok in field.text.localizedStandardContains(tok) }
                }.flatMap { excerpt(from: $0.text, matching: terms.tokens) }
                return SearchMatch(score: 44, matchedPrimary: false, snippet: snippet)
            }
        }

        // 4. Bilingual synonym match on primary fields (e.g. "留存" matching "Weekly retention").
        if !terms.synonyms.isEmpty {
            for text in cleanPrimary {
                if terms.synonyms.contains(where: { text.localizedStandardContains($0) }) {
                    return SearchMatch(score: 40, matchedPrimary: true, snippet: nil)
                }
            }
            for field in cleanSecondary {
                if let alias = terms.synonyms.first(where: { field.text.localizedStandardContains($0) }) {
                    let snippet = field.showSnippet ? excerpt(from: field.text, matching: [alias]) : nil
                    return SearchMatch(score: 26, matchedPrimary: false, snippet: snippet)
                }
            }
        }

        return nil
    }

    private static func directScore(_ terms: SearchTerms, in texts: [String]) -> Int? {
        var best: Int?
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.localizedCaseInsensitiveCompare(terms.raw) == .orderedSame {
                best = max(best ?? 0, 100)
            } else if trimmed.range(of: terms.raw, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil {
                best = max(best ?? 0, 82)
            } else if trimmed.localizedStandardContains(terms.raw) {
                best = max(best ?? 0, 68)
            } else if terms.tokens.count > 1 && containsAllTokens(terms, in: trimmed) {
                best = max(best ?? 0, 60)
            }
        }
        return best
    }

    private static func containsAllTokens(_ terms: SearchTerms, in text: String) -> Bool {
        if text.localizedStandardContains(terms.raw) { return true }
        guard !terms.tokens.isEmpty else { return false }
        return terms.tokens.allSatisfy { text.localizedStandardContains($0) }
    }

    /// Returns a compact single-line excerpt centered around the first matching word in `text`.
    public static func excerpt(from text: String, matching words: [String], maxLength: Int = 84) -> String? {
        let singleLine = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        guard singleLine.count > maxLength else { return singleLine }

        let hitRange = words.compactMap { word in
            singleLine.range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
        }.min { $0.lowerBound < $1.lowerBound }

        guard let hitRange else {
            return String(singleLine.prefix(maxLength)) + "…"
        }

        let leadingContext = 24
        var start = singleLine.startIndex
        if let back = singleLine.index(hitRange.lowerBound, offsetBy: -leadingContext, limitedBy: singleLine.startIndex) {
            start = back
        }
        let end = singleLine.index(start, offsetBy: maxLength, limitedBy: singleLine.endIndex) ?? singleLine.endIndex
        let prefix = start > singleLine.startIndex ? "…" : ""
        let suffix = end < singleLine.endIndex ? "…" : ""
        return prefix + String(singleLine[start..<end]).trimmingCharacters(in: .whitespaces) + suffix
    }

    /// Non-overlapping match ranges of `terms.highlightTerms` in `text`, in order.
    public static func highlightRanges(in text: String, terms: SearchTerms) -> [Range<String.Index>] {
        guard !text.isEmpty, !terms.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        for word in terms.highlightTerms where !word.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
                if !ranges.contains(where: { $0.overlaps(found) }) {
                    ranges.append(found)
                }
                searchStart = found.upperBound
            }
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}
