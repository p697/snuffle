import Foundation

extension ConnectorID {
    public static let linear = ConnectorID(rawValue: "linear")
}

/// Linear: the teams a product is planned in, read with a read-only token for one workspace. A product's card can show
/// its unfinished issues, those in progress and those done in the last seven days, added up over its teams; 待你处理
/// shows the issues assigned to the person and their unread inbox.
public struct LinearConnector: Connector, ReadsNumbers {
    public let id = ConnectorID.linear
    public let name = "Linear"
    public var purpose: String { String(localized: "issue 进度", bundle: .module) }
    public let wireName = "linear"
    public var sendsToModel: String { String(localized: "issue 的数量；问问用到时还有它们的标题、描述和评论，不含作者", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-linear", scale: 0.6)

    public static let openIssues = "linear.open_issues"
    public static let inProgress = "linear.in_progress"
    public static let doneWeek = "linear.done_7d"
    public static let assignedIssues = "linear.assigned_issues"
    public static let unreadInbox = "linear.unread_inbox"

    /// Linear's lists carry no total, so a number is counted page by page and stops here, ten pages in: past what most
    /// teams have open, and still a few seconds' read for the largest.
    static let cap = 2_500

    public init() {}

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        try await LinearAuth.refresh(token, http: http)
    }

    public var numbers: [NumberSpec] {
        [
            NumberSpec(
                id: Self.openIssues, connector: id, shelf: .work, better: .down, cap: Self.cap,
                title: String(localized: "未完成 issue", bundle: .module),
                detail: { String(localized: "Linear · \(Self.teams($0)) 排上日程还没做完的 issue，不含 Backlog", bundle: .module) }
            ),
            NumberSpec(
                // Work moving is neither good nor bad news.
                id: Self.inProgress, connector: id, shelf: .work, cap: Self.cap, rise: .ignore,
                title: String(localized: "进行中", bundle: .module),
                detail: { String(localized: "Linear · \(Self.teams($0)) 已经开始做的 issue", bundle: .module) }
            ),
            NumberSpec(
                id: Self.doneWeek, connector: id, shelf: .work, cap: Self.cap,
                title: String(localized: "近 7 天完成", bundle: .module),
                detail: { String(localized: "Linear · \(Self.teams($0)) 近 7 天做完的 issue", bundle: .module) }
            ),
            NumberSpec(
                id: Self.assignedIssues, connector: id, owner: .person, shelf: .work, better: .down, cap: Self.cap,
                title: String(localized: "指派给你", bundle: .module),
                // Pages of the connection's workspace (`Connection.home`).
                link: URL(string: "my-issues/assigned"),
                detail: { _ in String(localized: "Linear · 指派给你、排上日程还没做完的 issue", bundle: .module) }
            ),
            NumberSpec(
                id: Self.unreadInbox, connector: id, owner: .person, shelf: .work, better: .down, cap: Self.cap,
                title: String(localized: "收件箱未读", bundle: .module),
                link: URL(string: "inbox"),
                detail: { _ in String(localized: "Linear · 收件箱里还没读的通知", bundle: .module) }
            )
        ]
    }

    /// "Mobile、Web": what a project's numbers are added up over.
    static func teams(_ project: Project) -> String {
        project.links(.linear).map(\.name).formatted(.list(type: .and))
    }

    /// What is left and what got done: the two a product's planner checks first.
    public var cardRow: [String] { [Self.openIssues, Self.doneWeek] }

    public func read(_ request: NumberRequest, context: NumberContext) async throws -> NumberValues {
        guard let connectionId = request.connectionId else { return NumberValues() }
        var wanted: [LinearClient.Count] = []
        for (link, numbers) in request.links {
            for number in numbers.sorted() where !wanted.contains(.team(link.resourceId, number: number)) {
                wanted.append(.team(link.resourceId, number: number))
            }
        }
        wanted += request.personal.sorted().map { .person(number: $0) }
        guard !wanted.isEmpty else { return NumberValues() }
        let counts = try await context.tokens.withLinear(connectionId, http: context.http) { [wanted] client in
            try await client.counts(wanted, since: context.now.addingTimeInterval(-7 * 86_400))
        }
        var values = NumberValues(personal: counts.personal)
        for (link, numbers) in request.links {
            guard let read = counts.teams[link.resourceId] else { continue }
            values.links[link.id] = read.filter { numbers.contains($0.key) }
        }
        return values
    }

    /// Made-up counts that stay the same through a day and differ by team.
    public func demo(_ request: NumberRequest, at now: Date) -> NumberValues {
        let day = Int(now.timeIntervalSince1970 / 86_400)
        func count(_ seed: String, _ range: ClosedRange<Int>) -> Double {
            let hash = (seed + String(day)).utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0x7fff_ffff }
            return Double(range.lowerBound + hash % range.count)
        }
        var values = NumberValues()
        for (link, wanted) in request.links {
            values.links[link.id] = [
                Self.openIssues: Reading(count(link.resourceId + "open", 12...48)),
                Self.inProgress: Reading(count(link.resourceId + "started", 2...7)),
                Self.doneWeek: Reading(count(link.resourceId + "done", 4...20))
            ].filter { wanted.contains($0.key) }
        }
        values.personal = [Self.assignedIssues: Reading(count("assigned", 2...6)), Self.unreadInbox: Reading(count("inbox", 0...5))]
            .filter { request.personal.contains($0.key) }
        return values
    }
}

extension TokenBroker {
    /// Runs a Linear call, once more with a renewed token after a 401.
    public nonisolated func withLinear<T: Sendable>(_ connectionId: UUID, http: HTTPClient, _ body: @Sendable (LinearClient) async throws -> T) async throws -> T {
        try await using(connectionId, for: .linear) { credential in
            guard case .oauth(let token) = credential, let access = token.accessToken else { throw SourceError.missingCredential(.linear) }
            return try await body(LinearClient(http: http, token: access))
        }
    }
}
