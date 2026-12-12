import Foundation

/// 问问 reads what a product's repositories hold (`AskWork`).
extension GitHubConnector: ProvidesTools {
    public var tools: [ToolSpec] { AskWork.tools + [ToolSpec(CodeTool())] }
}

/// What 问问 reads of a product's repositories, on demand: each costs GitHub a point or a few of its 5,000 an hour.
/// Repositories are named by their GraphQL ids, which survive renames; refs carry the repository when the project reads
/// several (`qualified`).
extension GitHubClient {
    /// Pull requests merged, commits pushed to the default branch outside any pull request, and releases, in `span`.
    /// Merged pull requests are searched for by `words`; commits and releases are matched here.
    func changes(repositories ids: [String], qualified: Bool, span: DateInterval, words: [String]) async throws -> WorkRead {
        guard !ids.isEmpty else { return WorkRead(source: .github, items: []) }
        let iso = ISO8601DateFormatter()
        let (since, until) = (iso.string(from: span.start), iso.string(from: span.end))
        // Each repository's pushes and releases on its own: a busy one's history alone can take GitHub's ten seconds,
        // and then only its direct pushes go unread, not every repository's merged pull requests with it.
        // Four at a time: GitHub asks for few concurrent requests.
        let reads = await withTaskGroup(of: (Int, JSONValue?).self) { group in
            func read(_ index: Int) {
                group.addTask {
                    (index, try? await self.graphql(Self.landedQuery, variables: ["ids": [ids[index]], "since": since, "until": until])["nodes"]?.items?.first)
                }
            }
            for index in ids.indices.prefix(4) { read(index) }
            var next = min(4, ids.count)
            var reads = [JSONValue?](repeating: nil, count: ids.count)
            for await (index, result) in group {
                reads[index] = result
                if next < ids.count { read(next); next += 1 }
            }
            return reads
        }
        let repositories = reads.compactMap { $0 }.filter { $0["nameWithOwner"]?.string != nil }
        let unread = reads.contains { $0 == nil }
        // A failed read names no repository; the light lookup does, and fails as the source does (signed out).
        let resolved = repositories.compactMap { $0["nameWithOwner"]?.string }
        var names = resolved
        var incomplete: [WorkFailure] = []
        if unread {
            do { names = try await self.names(of: ids) }
            catch {
                guard !resolved.isEmpty else { throw error }
                incomplete.append(WorkFailure(source: .github, error: error, part: "repository lookup"))
            }
        }
        guard !names.isEmpty else { throw SourceError.invalidResponse(.github, "No accessible repository returned.") }
        if names.count < ids.count {
            incomplete.append(WorkFailure(source: .github, error: SourceError.invalidResponse(.github, "Some repositories were inaccessible."), part: "repositories"))
        }
        let read = Set(resolved)
        let missed = names.filter { !read.contains($0) }
        let landed = Self.landed(repositories)
        let items = landed.items.filter { $0.matches(words) }
        // GitHub's ranges are inclusive.
        let range = "\(iso.string(from: span.start))..\(iso.string(from: span.end.addingTimeInterval(-1)))"
        let query = Self.search("is:pr is:merged merged:\(range)", names: names, words: words)
        // Two pages hold a few busy days of a big team's work.
        var merged: [WorkItem] = []
        var total = 0
        var after: String?
        do {
            for _ in 0..<2 {
                var variables: [String: Any] = ["q": query]
                if let after { variables["after"] = after }
                let search = try await graphql(Self.mergedQuery, variables: variables)["search"]
                guard let nodes = search?["nodes"]?.items, let count = search?["issueCount"]?.int else {
                    throw SourceError.invalidResponse(.github, "Missing merged pull requests.")
                }
                merged += nodes.compactMap { Self.item($0, qualified: qualified) }
                total = count
                guard search?["pageInfo"]?["hasNextPage"] == .bool(true), let cursor = search?["pageInfo"]?["endCursor"]?.string else { break }
                after = cursor
            }
        } catch {
            guard !resolved.isEmpty || after != nil else { throw error }
            incomplete.append(WorkFailure(source: .github, error: error, part: "merged pull requests"))
        }
        return WorkRead(source: .github, items: items + merged, more: landed.more || total > merged.count,
                        counted: total == 0 ? [:] : ["merged": total], missed: missed, places: names, incomplete: incomplete)
    }

    /// The commits pushed straight to each default branch and the releases, from `landedQuery`'s repositories; `more`
    /// when a branch that takes direct pushes had more commits than were read (one that only merges pull requests has
    /// none to miss).
    static func landed(_ repositories: [JSONValue]) -> (items: [WorkItem], more: Bool) {
        var items: [WorkItem] = []
        var more = false
        for repository in repositories {
            guard let name = repository["nameWithOwner"]?.string else { continue }
            let history = repository["defaultBranchRef"]?["target"]?["history"]
            let before = items.count
            for commit in history?["nodes"]?.items ?? [] {
                // Merges and pull requests' own commits are their pull request's.
                guard commit["associatedPullRequests"]?["totalCount"]?.int == 0, (commit["parents"]?["totalCount"]?.int ?? 1) <= 1,
                      let oid = commit["abbreviatedOid"]?.string, let headline = commit["messageHeadline"]?.string else { continue }
                items.append(WorkItem(
                    source: .github, kind: .commit, place: name, ref: oid, title: headline, text: commit["messageBody"]?.string,
                    closed: commit["committedDate"]?.string.flatMap(ISO8601.parse), url: commit["url"]?.string.flatMap(URL.init(string:))
                ))
            }
            if items.count > before, (history?["totalCount"]?.int ?? 0) > (history?["nodes"]?.items?.count ?? 0) { more = true }
            if repository["releases"]?["pageInfo"]?["hasNextPage"] == .bool(true) { more = true }
            for release in repository["releases"]?["nodes"]?.items ?? [] where release["isDraft"] != .bool(true) {
                guard let tag = release["tagName"]?.string, let published = release["publishedAt"]?.string.flatMap(ISO8601.parse) else { continue }
                items.append(WorkItem(
                    source: .github, kind: .release, place: name, ref: tag, title: release["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? tag,
                    text: release["description"]?.string, state: release["isPrerelease"] == .bool(true) ? "prerelease" : nil,
                    closed: published, url: release["url"]?.string.flatMap(URL.init(string:))
                ))
            }
        }
        return (items, more)
    }

    /// Issues and pull requests in `ids` with any of `words`, the latest first.
    func issues(repositories ids: [String], qualified: Bool, words: [String], state: WorkState, limit: Int, scope: IssueScope = .project, allRepositories: Bool = false, label: String? = nil) async throws -> WorkRead {
        let names = allRepositories ? [] : try await names(of: ids)
        guard allRepositories || !names.isEmpty else { return WorkRead(source: .github, items: []) }
        let filter = switch state {
        case .open: "is:open"
        case .closed: "is:closed"
        case .all: ""
        }
        let qualifier = switch scope {
        case .project: filter
        case .mine, .mineInProject: "is:issue assignee:@me " + filter
        case .reviewRequested: "is:pr is:open archived:false review-requested:@me"
        }
        let labeled = label.map { qualifier + " label:\"\($0)\"" } ?? qualifier
        let search = try await graphql(Self.issuesQuery, variables: ["q": Self.search(labeled, names: names, words: words), "first": limit])["search"]
        guard let nodes = search?["nodes"]?.items, let total = search?["issueCount"]?.int else { throw SourceError.invalidResponse(.github, "Missing search results") }
        let items = nodes.compactMap { Self.item($0, qualified: qualified) }
        return WorkRead(source: .github, items: items, more: total > items.count, issueCount: total)
    }

    /// Pull request or issue `number` of repository `id`, with its comments, links and, for a pull request, its commits
    /// and files; nil when there is none.
    func detail(repository id: String, number: Int, qualified: Bool) async throws -> WorkDetail? {
        let repository = try await graphql(Self.detailQuery, variables: ["id": id, "number": number])["node"]
        guard let name = repository?["nameWithOwner"]?.string, let node = repository?["issueOrPullRequest"], node != .null,
              var item = Self.item(node, qualified: qualified, defaultBranch: repository?["defaultBranchRef"]?["name"]?.string) else { return nil }
        item.place = name
        // Plain text drops pictures; the HTML has them, a private repository's signed for a few minutes.
        item.text = Self.withPictures(item.text, html: node["bodyHTML"]?.string)
        var detail = WorkDetail(item: item)
        detail.comments = (node["comments"]?["nodes"]?.items ?? []).compactMap { comment in
            comment["bodyText"]?.string.map {
                WorkDetail.Comment(date: comment["createdAt"]?.string.flatMap(ISO8601.parse), text: Self.withPictures($0, html: comment["bodyHTML"]?.string) ?? $0)
            }
        }
        let linked = (node["closingIssuesReferences"]?["nodes"]?.items ?? []) + (node["closedByPullRequestsReferences"]?["nodes"]?.items ?? [])
        detail.related = linked.compactMap { link in
            guard let number = link["number"]?.int, let title = link["title"]?.string else { return nil }
            return "#\(number) \(title) (\((link["state"]?.string ?? "").lowercased()))"
        }
        guard item.kind == .pullRequest else { return detail }
        if node["mergedAt"]?.string != nil { detail.mergeCommit = node["mergeCommit"]?["oid"]?.string }
        detail.commits = (node["commits"]?["nodes"]?.items ?? []).compactMap { $0["commit"]?["messageHeadline"]?.string }
        struct File: Decodable {
            let filename: String
            let status: String
            let additions: Int
            let deletions: Int
            let patch: String?
        }
        let files = try await http.decode([File].self, rest("repos/\(name)/pulls/\(number)/files", ["per_page": "50"]), connector: .github)
        detail.files = WorkDetail.Files(
            changed: node["changedFiles"]?.int ?? files.count, added: node["additions"]?.int ?? 0, removed: node["deletions"]?.int ?? 0,
            list: files.map { WorkDetail.File(path: $0.filename, status: $0.status, added: $0.additions, removed: $0.deletions, patch: $0.patch) }
        )
        return detail
    }

    /// Text with the pictures of its HTML after it, as Markdown (`AskPictures`).
    static func withPictures(_ text: String?, html: String?) -> String? {
        let pictures = AskPictures.markdown(fromHTML: html)
        guard !pictures.isEmpty else { return text }
        return [text, pictures].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The repositories' names now, for searches, which take names.
    func names(of ids: [String]) async throws -> [String] {
        guard !ids.isEmpty else { return [] }
        return (try await graphql("query($ids: [ID!]!) { nodes(ids: $ids) { ... on Repository { nameWithOwner } } }", variables: ["ids": ids])["nodes"]?.items ?? [])
            .compactMap { $0["nameWithOwner"]?.string }
    }

    /// A search over `names` with any of `words`, the latest first. GitHub reads the words in titles, descriptions and
    /// comments.
    static func search(_ filter: String, names: [String], words: [String]) -> String {
        ([filter] + names.map { "repo:\($0)" } + ["sort:updated-desc", words.joined(separator: " OR ")])
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// An issue or pull request from a search or a repository.
    static func item(_ node: JSONValue, qualified: Bool, defaultBranch: String? = nil) -> WorkItem? {
        guard let number = node["number"]?.int, let title = node["title"]?.string else { return nil }
        let place = node["repository"]?["nameWithOwner"]?.string ?? ""
        let pull = node["__typename"]?.string == "PullRequest" || node["mergedAt"] != nil || node["baseRefName"] != nil
        let merged = node["mergedAt"]?.string.flatMap(ISO8601.parse)
        let state: String = if merged != nil {
            "merged"
        } else if node["isDraft"] == .bool(true), node["state"]?.string == "OPEN" {
            "draft"
        } else {
            (node["state"]?.string ?? "open").lowercased()
        }
        let base = node["baseRefName"]?.string
        let main = defaultBranch ?? node["repository"]?["defaultBranchRef"]?["name"]?.string
        return WorkItem(
            source: .github, kind: pull ? .pullRequest : .issue, place: place, ref: qualified ? "\(place)#\(number)" : "#\(number)", title: title,
            text: node["bodyText"]?.string, state: state,
            labels: (node["labels"]?["nodes"]?.items ?? []).compactMap { $0["name"]?.string },
            created: node["createdAt"]?.string.flatMap(ISO8601.parse), updated: node["updatedAt"]?.string.flatMap(ISO8601.parse),
            closed: merged ?? node["closedAt"]?.string.flatMap(ISO8601.parse),
            into: base != nil && main != nil && base != main ? base : nil,
            url: node["url"]?.string.flatMap(URL.init(string:))
        )
    }

    /// Each repository's name, its default branch's commits in a window (with whether a pull request carried them), and
    /// its latest releases.
    static let landedQuery = """
    query($ids: [ID!]!, $since: GitTimestamp!, $until: GitTimestamp!) {
      nodes(ids: $ids) {
        ... on Repository {
          nameWithOwner
          defaultBranchRef { target { ... on Commit { history(since: $since, until: $until, first: 100) {
            totalCount
            nodes { abbreviatedOid committedDate messageHeadline messageBody url parents { totalCount } associatedPullRequests(first: 1) { totalCount } }
          } } } }
          releases(first: 10, orderBy: {field: CREATED_AT, direction: DESC}) { pageInfo { hasNextPage } nodes { name tagName publishedAt isDraft isPrerelease url description } }
        }
      }
    }
    """

    static let mergedQuery = """
    query($q: String!, $after: String) {
      search(type: ISSUE, query: $q, first: 100, after: $after) {
        issueCount
        pageInfo { hasNextPage endCursor }
        nodes { ... on PullRequest {
          __typename number title bodyText url createdAt updatedAt mergedAt baseRefName
          repository { nameWithOwner defaultBranchRef { name } }
          labels(first: 5) { nodes { name } }
        } }
      }
    }
    """

    static let issuesQuery = """
    query($q: String!, $first: Int!) {
      search(type: ISSUE, query: $q, first: $first) {
        issueCount
        nodes {
          ... on Issue { __typename number title bodyText url state createdAt updatedAt closedAt repository { nameWithOwner } labels(first: 5) { nodes { name } } }
          ... on PullRequest { __typename number title bodyText url state isDraft createdAt updatedAt closedAt mergedAt repository { nameWithOwner } labels(first: 5) { nodes { name } } }
        }
      }
    }
    """

    static let detailQuery = """
    query($id: ID!, $number: Int!) {
      node(id: $id) {
        ... on Repository {
          nameWithOwner
          defaultBranchRef { name }
          issueOrPullRequest(number: $number) {
            ... on Issue {
              __typename number title bodyText bodyHTML url state createdAt updatedAt closedAt
              labels(first: 10) { nodes { name } }
              comments(last: 5) { nodes { bodyText bodyHTML createdAt } }
              closedByPullRequestsReferences(first: 5) { nodes { number title state } }
            }
            ... on PullRequest {
              __typename number title bodyText bodyHTML url state isDraft createdAt updatedAt closedAt mergedAt baseRefName additions deletions changedFiles
              mergeCommit { oid }
              labels(first: 10) { nodes { name } }
              comments(last: 5) { nodes { bodyText bodyHTML createdAt } }
              commits(last: 20) { nodes { commit { messageHeadline } } }
              closingIssuesReferences(first: 5) { nodes { number title state } }
            }
          }
        }
      }
    }
    """
}
