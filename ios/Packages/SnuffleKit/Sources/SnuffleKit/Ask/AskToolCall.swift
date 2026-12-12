import Foundation

/// One tool call the model made while answering a question (`server/PROTOCOL.md`, "Tools"). The phone runs it
/// against the project's own sources and sends back what it found.
public struct AskToolCall: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// The visual category of a tool call for 问问's step stamps and timeline, so built-in tools
/// (counting, benchmarks, tasks, app arrangement) each have their own icon instead of falling back to one sign.
public enum AskToolKind: String, Codable, Hashable, Sendable {
    case source
    case web
    case counting
    case benchmarks
    case task
    case app
}

/// What running an `AskToolCall` produced: the JSON the model reads, and what the app shows for the step and for a
/// data card that cites it.
public struct AskToolResult: Codable, Hashable, Sendable {
    public var callId: String
    /// JSON text for the model, at most `AskToolResult.maxOutput` characters.
    public var output: String
    /// The step in the person's language: "7 日新增，对比上 7 天".
    public var title: String
    /// The numbers it found, short: "58，上 7 天 94". Nil when it found nothing worth a line.
    public var detail: String?
    /// The single source it read; nil when multiple sources or a built-in tool ran.
    public var source: ConnectorID?
    /// All sources it read, in registry order (e.g. GitHub + Linear, or App Store + Google Play).
    public var sources: [ConnectorID]?
    public var projectId: UUID?
    /// What was run, for the card's 口径 page: the HogQL, or the API request without credentials.
    public var query: String?
    /// The source failed; `failure.kind?.needsSignIn` offers signing in again.
    public var failure: SourceFailure?
    /// What the app may draw of the result in the answer, where the model places it.
    public var visual: AskVisual?
    /// The items the result lists, in the order it numbers them: the answer may show them.
    public var items: AskItems?
    /// Tools the question is given from now on, by name: a service the person just connected (`app_offer`).
    public var addsTools: [String]?
    /// How the answer names the result ("r2", its place in the run), set by `AskEngine` as it comes back.
    public var name: String?

    /// Set only by the phone on successful metric and store reads. Tools are offered across the whole
    /// conversation, so seeing a changes tool does not mean this particular project has history.
    var canCheckChanges: Bool?

    public static let maxOutput = 24_000

    /// Every source read by this result, falling back to `source` for single-source or persisted results.
    public var resolvedSources: [ConnectorID] {
        if let sources, !sources.isEmpty { return sources }
        return source.map { [$0] } ?? []
    }

    /// Whether the tool rejected the model's arguments (`AskRun.invalid`) so the model can retry; internal self-correction, not a user-facing lookup.
    public var isInvalid: Bool {
        output.hasPrefix(#"{"error":"invalid""#)
    }

    public init(callId: String, output: String, title: String, detail: String? = nil, source: ConnectorID? = nil, sources: [ConnectorID]? = nil, projectId: UUID? = nil, query: String? = nil, failure: SourceFailure? = nil, visual: AskVisual? = nil, items: AskItems? = nil, addsTools: [String]? = nil) {
        self.callId = callId
        self.output = output
        self.title = title
        self.detail = detail
        self.source = source
        self.sources = sources
        self.projectId = projectId
        self.query = query
        self.failure = failure
        self.visual = visual
        self.items = items
        self.addsTools = addsTools
    }
}

/// The items a result lists for the answer to show, in the order it numbers them (`"n"`): the answer names one by the
/// result and its number, "r3.2".
public struct AskItems: Codable, Hashable, Sendable {
    public var kind: Kind
    /// Each item's id as the app keeps it (`Review.id`).
    public var ids: [String]

    public init(_ kind: Kind, ids: [String]) {
        self.kind = kind
        self.ids = ids
    }

    /// What the items are. Open, so a connector adds its own (an issue, a pull request) without touching the rest.
    public struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        public var rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public static let review = Kind(rawValue: "review")
        /// Pictures in a pull request or issue, by `AskImage.id`.
        public static let image = Kind(rawValue: "image")
    }
}
