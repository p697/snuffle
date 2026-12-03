import Foundation

/// One tool call the model made while answering a question (`server/PROTOCOL.md`, "Tools"). The phone runs it
/// against the project's own sources; only the aggregate result goes back.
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
    /// The source it read; nil for the app's own last refresh.
    public var source: ConnectorID?
    public var projectId: UUID?
    /// What was run, for the card's 口径 page: the HogQL, or the API request without credentials.
    public var query: String?
    /// The source failed; `failure.kind?.needsSignIn` offers signing in again.
    public var failure: SourceFailure?
    /// What the app may draw of the result under the answer, when the model points at it.
    public var visual: AskVisual?
    /// The reviews the result lists, by `Review.id`, in the order it numbers them: the answer may show them.
    public var reviews: [String]?

    public static let maxOutput = 24_000

    public init(callId: String, output: String, title: String, detail: String? = nil, source: ConnectorID? = nil, projectId: UUID? = nil, query: String? = nil, failure: SourceFailure? = nil, visual: AskVisual? = nil, reviews: [String]? = nil) {
        self.callId = callId
        self.output = output
        self.title = title
        self.detail = detail
        self.source = source
        self.projectId = projectId
        self.query = query
        self.failure = failure
        self.visual = visual
        self.reviews = reviews
    }
}
