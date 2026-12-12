import Foundation

/// 问问 reads what a product's Linear teams hold (`AskWork`).
extension LinearConnector: ProvidesTools {
    public var tools: [ToolSpec] { AskWork.tools }
}

/// What 问问 reads of a product's Linear teams, on demand, one request each. Words are matched in titles and
/// descriptions with filters rather than `searchIssues`, which Linear allows only 30 times a minute.
extension LinearClient {
    /// Issues of `teams` completed in `span`, and urgent or high-priority ones filed in it.
    func changes(teams: [String], span: DateInterval, words: [String]) async throws -> WorkRead {
        guard !teams.isEmpty else { return WorkRead(source: .linear, items: []) }
        let iso = ISO8601DateFormatter()
        let window: [String: Any] = ["gte": iso.string(from: span.start), "lt": iso.string(from: span.end)]
        let data = try await query(Self.changesQuery, variables: [
            "done": Self.filter(teams: teams, words: words, ["completedAt": window]),
            "filed": Self.filter(teams: teams, words: words, ["createdAt": window, "priority": ["in": [1, 2]]])
        ])
        let parts = ["done", "filed"]
        let lists = parts.compactMap { data[$0] }.filter { $0["nodes"]?.items != nil }
        let missing = parts.filter { data[$0]?["nodes"]?.items == nil }
        guard !lists.isEmpty else { throw SourceError.invalidResponse(.linear, "Missing changes pages.") }
        var seen = Set<String>()
        let items = lists.flatMap { $0["nodes"]?.items ?? [] }.compactMap(Self.item).filter { seen.insert($0.ref).inserted }
        let incomplete = missing.map { WorkFailure(source: .linear, error: SourceError.invalidResponse(.linear, "Missing changes page."), part: $0) }
        return WorkRead(source: .linear, items: items, more: lists.contains { $0["pageInfo"]?["hasNextPage"] == .bool(true) }, incomplete: incomplete)
    }

    /// The project reads its teams, while a personal read starts at the authenticated viewer. Only the
    /// unsearched team overview excludes backlog to match the project card. Read at most 100 candidates.
    func issues(teams: [String], words: [String], state: WorkState, limit: Int, scope: IssueScope = .project, label: String? = nil, project: String? = nil) async throws -> WorkRead {
        guard !teams.isEmpty else { return WorkRead(source: .linear, items: []) }
        let types: [String]? = switch state {
        case .open: words.isEmpty && scope == .project ? ["triage", "unstarted", "started"] : ["triage", "backlog", "unstarted", "started"]
        case .closed: ["completed", "canceled"]
        case .all: nil
        }
        var filter = Self.filter(teams: teams, words: words, types.map { ["state": ["type": ["in": $0]]] } ?? [:])
        if scope == .mine { filter.removeValue(forKey: "team") }
        if let label { filter["labels"] = ["some": ["name": ["eqIgnoreCase": label]]] }
        if let project { filter["project"] = ["name": ["containsIgnoreCase": project]] }
        let personal = scope != .project
        let data = try await query(personal ? Self.assignedQuery : Self.issuesQuery, variables: [
            "filter": filter, "first": words.isEmpty && state == .open ? 100 : limit
        ])
        let page = personal ? data["viewer"]?["assignedIssues"] : data["issues"]
        guard let nodes = page?["nodes"]?.items else { throw SourceError.invalidResponse(.linear, "Missing issues page") }
        return WorkRead(source: .linear, items: nodes.compactMap(Self.item), more: page?["pageInfo"]?["hasNextPage"] == .bool(true))
    }

    /// The issue `identifier` names ("LUM-212") with its team's id, which says whether the project reads it; nil when
    /// the workspace has none.
    func detail(identifier: String) async throws -> (team: String, detail: WorkDetail)? {
        let issue: JSONValue?
        do {
            issue = try await query(Self.detailQuery, variables: ["id": identifier])["issue"]
        } catch SourceError.http(.linear, _, let message) where message.localizedCaseInsensitiveContains("not found") {
            return nil
        }
        guard let issue, issue != .null, let team = issue["team"]?["id"]?.string, let item = Self.item(issue) else { return nil }
        var detail = WorkDetail(item: item)
        detail.comments = (issue["comments"]?["nodes"]?.items ?? []).compactMap { comment in
            comment["body"]?.string.map { WorkDetail.Comment(date: comment["createdAt"]?.string.flatMap(ISO8601.parse), text: $0) }
        }
        .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        let parent = issue["parent"].flatMap { node -> String? in
            guard let ref = node["identifier"]?.string, let title = node["title"]?.string else { return nil }
            return "parent \(ref) \(title)"
        }
        let children = (issue["children"]?["nodes"]?.items ?? []).compactMap { node -> String? in
            guard let ref = node["identifier"]?.string, let title = node["title"]?.string else { return nil }
            return "\(ref) \(title) (\(node["state"]?["name"]?.string ?? ""))"
        }
        // Pull requests and other links attached to it.
        let attached = (issue["attachments"]?["nodes"]?.items ?? []).compactMap { node -> String? in
            guard let title = node["title"]?.string else { return nil }
            return [title, node["url"]?.string].compactMap { $0 }.joined(separator: " ")
        }
        detail.related = [parent].compactMap { $0 } + children + attached
        return (team, detail)
    }

    /// The teams, the extra conditions, and any of `words` in the title or description.
    static func filter(teams: [String], words: [String], _ extra: [String: Any]) -> [String: Any] {
        var filter = extra
        filter["team"] = ["id": ["in": teams]]
        if !words.isEmpty {
            filter["or"] = words.flatMap { word in
                [["title": ["containsIgnoreCase": word]], ["description": ["containsIgnoreCase": word]]]
            }
        }
        return filter
    }

    /// An issue as 问问 reads it.
    static func item(_ node: JSONValue) -> WorkItem? {
        guard let ref = node["identifier"]?.string, let title = node["title"]?.string else { return nil }
        let completed = node["completedAt"]?.string.flatMap(ISO8601.parse)
        let canceled = node["canceledAt"]?.string.flatMap(ISO8601.parse)
        return WorkItem(
            source: .linear, kind: .issue, place: node["team"]?["name"]?.string ?? "", ref: ref, title: title,
            text: node["description"]?.string, state: node["state"]?["name"]?.string,
            labels: (node["labels"]?["nodes"]?.items ?? []).compactMap { $0["name"]?.string },
            priority: node["priority"]?.int.flatMap { $0 == 0 ? nil : $0 },
            created: node["createdAt"]?.string.flatMap(ISO8601.parse), updated: node["updatedAt"]?.string.flatMap(ISO8601.parse),
            closed: completed ?? canceled, canceled: completed == nil && canceled != nil,
            url: node["url"]?.string.flatMap(URL.init(string:))
        )
    }

    static let fields = "identifier title description priority createdAt updatedAt completedAt canceledAt url state { name } team { id name } labels(first: 5) { nodes { name } }"

    static let changesQuery = """
    query($done: IssueFilter!, $filed: IssueFilter!) {
      done: issues(first: 100, filter: $done, orderBy: updatedAt) { pageInfo { hasNextPage } nodes { \(fields) } }
      filed: issues(first: 50, filter: $filed, orderBy: createdAt) { pageInfo { hasNextPage } nodes { \(fields) } }
    }
    """

    static let issuesQuery = """
    query($filter: IssueFilter!, $first: Int!) {
      issues(first: $first, filter: $filter, orderBy: updatedAt) { pageInfo { hasNextPage } nodes { \(fields) } }
    }
    """

    static let assignedQuery = """
    query($filter: IssueFilter!, $first: Int!) {
      viewer { assignedIssues(first: $first, filter: $filter, orderBy: updatedAt) { pageInfo { hasNextPage } nodes { \(fields) } } }
    }
    """

    static let detailQuery = """
    query($id: String!) {
      issue(id: $id) {
        \(fields)
        comments(last: 5) { nodes { body createdAt } }
        attachments(first: 10) { nodes { title url } }
        parent { identifier title }
        children(first: 10) { nodes { identifier title state { name } } }
      }
    }
    """
}
