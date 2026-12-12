import Foundation

/// What a product's team does, as 问问 reads it from GitHub and Linear alike: what landed in a window (`changes`),
/// issues and pull requests by words or state (`issues`), and one of them in full (`change_detail`). Both connectors
/// list the three, so a project with either is offered them and each reads whichever of the two it has. They are read
/// only when the model asks, never on refresh; nothing names a person.
enum AskWork {
    static let tools: [ToolSpec] = [ToolSpec(ChangesTool()), ToolSpec(IssuesTool()), ToolSpec(ChangeDetailTool())]

    /// The work sources a project has, in registry order.
    static func sources(_ project: Project) -> [ConnectorID] {
        [ConnectorID.github, .linear].filter { !project.links($0).isEmpty }
    }

    /// The one work source a step reads, when the project has one.
    static func source(_ project: Project?) -> ConnectorID? {
        guard let project else { return nil }
        let sources = sources(project)
        return sources.count == 1 ? sources[0] : nil
    }

    /// The words of a `search` argument, any of which an item matches: at most five (GitHub's search takes four ORs),
    /// letters, digits and dashes only, so none reads as a search qualifier.
    static func words(_ text: String?) -> [String] {
        guard let text else { return [] }
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" || $0 == "、" }).map { word in
            String(word.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "." }.map(Character.init))
        }
        var seen = Set<String>()
        return words.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(5).map { String($0.prefix(40)) }
    }

    static let searchParameter = ToolParameter("search", ToolParameter.string("Up to five words, any of which an item must have in its title or description, as the team would write them (often English): \"sale discount promo\". Words past five are dropped."))

    // MARK: Output

    /// "2026-12-01 09:30" in the project's zone.
    static func time(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d %02d:%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!)
    }

    /// Text as the model reads it: comments and runs of blank space gone, pictures as "[image]" (`change_detail`
    /// numbers them first), cut to `limit` characters.
    static func excerpt(_ text: String?, limit: Int) -> String? {
        guard var text, !text.isEmpty else { return nil }
        // Pull request templates hide their hints in HTML comments.
        text = AskPictures.unnamed(text.replacing(/<!--[\s\S]*?-->/, with: ""))
        text = text.replacing(/[ \t]+/, with: " ").replacing(/\s*\n\s*(\n\s*)+/, with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// Where each source was read, for the model: "github: lumen/app, lumen/web".
    static func read(_ project: Project, reads: [WorkRead]? = nil) -> AskJSON {
        .array(sources(project).compactMap { source in
            let successful = reads?.filter { $0.source == source }
            guard successful?.isEmpty != true else { return nil }
            let places = successful?.flatMap(\.places) ?? []
            let names = places.isEmpty ? project.links(source).map(\.name) : places
            return .string("\(AskRun.sourceName(source)): \(names.joined(separator: ", "))")
        })
    }

    static func unread(_ failures: [WorkFailure]) -> AskJSON? {
        failures.isEmpty ? nil : .array(failures.map { failure in
            let outcome = AskRun.failed(failure.source, failure.error)
            return .obj(["source": .string(AskRun.sourceName(failure.source)), "error": outcome.json["error"],
                         "part": failure.part.map { .string($0) }, "detail": outcome.json["detail"]])
        })
    }

    /// Every source failed: the first one's error, as any tool's.
    static func failed(_ failures: [WorkFailure], reads: [WorkRead]) -> AskOutcome? {
        guard reads.isEmpty, let first = failures.first else { return nil }
        return AskRun.failed(first.source, first.error)
    }

    static let moreNote = "More than could be read: narrow the days or add search words."

    /// The repositories whose direct pushes and releases are missing, said as such: their merged pull requests are in.
    static func missed(_ reads: [WorkRead]) -> String? {
        let names = reads.flatMap(\.missed)
        return names.isEmpty ? nil : "GitHub did not return all direct pushes and releases of \(names.joined(separator: ", "))."
    }

    // MARK: changes

    /// What landed in `span`, newest first, from what each source read.
    static func changes(project: Project, span: AskSpan, words: [String], reads: [WorkRead], failures: [WorkFailure], asked: AskDay? = nil) -> AskOutcome {
        if let failed = failed(failures, reads: reads) { return failed }
        guard !reads.isEmpty else { return AskRun.notAvailable(.github, "This project has no work source to read.") }
        let failures = failures + reads.flatMap(\.incomplete)
        let zone = AskOutput.zone(project)
        let events = reads.flatMap { read in read.items.compactMap { $0.event(in: span) } }
            .sorted { ($0.at, $0.item.ref) > ($1.at, $1.item.ref) }
        var counts: [String: Int] = [:]
        for event in events { counts[event.name, default: 0] += 1 }
        for read in reads {
            for (name, count) in read.counted {
                let listed = read.items.filter { $0.event(in: span)?.name == name }.count
                counts[name, default: 0] += max(0, count - listed)
            }
        }
        // A busy window (a big team merges fifty pull requests a day) lists titles only, so the one that matters is
        // still in it; change_detail reads any of them in full.
        let brief = events.count > fullItems
        let shown = events.prefix(maxItems)
        let limited = reads.contains(where: \.more) || events.count > maxItems
        let shortened = asked.map { $0 < span.first } ?? false
        let missing = missed(reads)
        let partial = limited || shortened || missing != nil || !failures.isEmpty
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("Times in \(zone.identifier). merged = PR (into names a nondefault branch), pushed = direct default-branch commit, released = GitHub release, completed/filed = Linear done or urgent/high issue opened. None proves deployment, store availability, exposure or causation. Partial results cannot establish absence.")),
            AskJSON.Field(key: "status", value: .string(partial ? "partial" : events.isEmpty ? "empty" : "found")),
            AskJSON.Field(key: "from", value: .string(span.first.description)),
            AskJSON.Field(key: "to", value: .string(span.last.description)),
            asked.flatMap { $0 < span.first ? AskJSON.Field(key: "shortened", value: .string("Asked from \($0), read from \(span.first): at most \(AskSpan.maxDays) days at once; nothing earlier is in this list.")) : nil },
            words.isEmpty ? nil : AskJSON.Field(key: "search", value: .array(words.map { .string($0) })),
            AskJSON.Field(key: "read", value: read(project, reads: reads)),
            AskJSON.Field(key: "counts", value: .object(WorkEvent.names.compactMap { name in counts[name].map { AskJSON.Field(key: name, value: .int($0)) } })),
            limited ? AskJSON.Field(key: "more", value: .string(moreNote)) : nil,
            unread(failures).map { AskJSON.Field(key: "unread", value: $0) },
            missing.map { AskJSON.Field(key: "pushesUnread", value: .string($0)) },
            AskJSON.Field(key: "changes", value: .array(shown.map { $0.json(zone: zone, brief: brief) }))
        ].compactMap { $0 }
        let readSources = AskWork.sources(project).filter { source in reads.contains { $0.source == source } }
        let sources = readSources.isEmpty ? AskWork.sources(project) : readSources
        return AskOutcome(json: .object(fields), detail: String(localized: "\(events.count) 项改动", bundle: .module), source: AskWork.source(project), sources: sources.isEmpty ? nil : sources)
    }

    /// Up to this many changes come with their text; at most `maxItems` are listed.
    static let fullItems = 40
    static let maxItems = 150

    // MARK: issues

    /// The issues and pull requests found, the most urgent first when nothing was searched for, else the latest.
    static func issues(project: Project, arguments: IssuesTool.Arguments, reads: [WorkRead], failures: [WorkFailure]) -> AskOutcome {
        if let failed = failed(failures, reads: reads) { return failed }
        if let selectedSource = arguments.source, reads.isEmpty {
            return AskRun.notAvailable(selectedSource, "No connected account for this source in the project.")
        }
        let zone = AskOutput.zone(project)
        var seen = Set<URL>()
        let items = reads.flatMap(\.items).filter { item in item.url.map { seen.insert($0).inserted } ?? true }
        let total = reads.count == 1 ? reads[0].issueCount : nil
        let matched = total ?? (reads.contains(where: \.more) ? nil : items.count)
        let found = items.sorted { a, b in
            if arguments.words.isEmpty, a.urgency != b.urgency { return a.urgency < b.urgency }
            return (a.updated ?? a.created ?? .distantPast, a.ref) > (b.updated ?? b.created ?? .distantPast, b.ref)
        }
        let shown = found.prefix(arguments.limit)
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("dates in \(zone.identifier); state: GitHub's (open, draft, merged, closed) or the Linear workflow state; priority: Linear's")),
            arguments.words.isEmpty ? nil : AskJSON.Field(key: "search", value: .array(arguments.words.map { .string($0) })),
            arguments.label.map { AskJSON.Field(key: "label", value: .string($0)) },
            arguments.linearProject.map { AskJSON.Field(key: "linearProject", value: .string($0)) },
            AskJSON.Field(key: "state", value: .string(arguments.state.rawValue)),
            AskJSON.Field(key: "scope", value: .string(arguments.scope.rawValue)),
            AskJSON.Field(key: "candidatesRead", value: .int(found.count)),
            AskJSON.Field(key: "matchedTotal", value: failures.isEmpty ? matched.map(AskJSON.int) ?? .null : .null),
            AskJSON.Field(key: "read", value: .array(sources(project).filter { source in reads.contains { $0.source == source } }.map { source in
                if arguments.scope == .reviewRequested && arguments.repository == nil { return .string("github: pending review requests to viewer across accessible repositories") }
                let whereRead = arguments.scope == .mine && source == .linear ? "assigned to viewer in workspace" : project.links(source).map(\.name).joined(separator: ", ")
                return .string("\(AskRun.sourceName(source)): \(whereRead)")
            })),
            reads.contains(where: \.more) || found.count > arguments.limit ? AskJSON.Field(key: "more", value: .string(moreNote)) : nil,
            unread(failures).map { AskJSON.Field(key: "unread", value: $0) },
            AskJSON.Field(key: "items", value: .array(shown.map { $0.json(zone: zone, textLimit: arguments.scope == .reviewRequested ? 0 : 280) }))
        ].compactMap { $0 }
        let readSources = arguments.source.map { [$0] } ?? AskWork.sources(project).filter { source in reads.contains { $0.source == source } }
        let sources = readSources.isEmpty ? AskWork.sources(project) : readSources
        return AskOutcome(json: .object(fields), detail: String(localized: "\(found.count) 条", bundle: .module), source: arguments.source ?? AskWork.source(project), sources: sources.isEmpty ? nil : sources)
    }

    // MARK: change_detail

    /// One item in full. Its pictures are numbered "[image n]" where they were, in the description and then the
    /// comments shown, and listed for the answer to show (`AskImage`, read through `connectionId`).
    static func detail(project: Project, _ detail: WorkDetail, connectionId: UUID? = nil) -> AskOutcome {
        let zone = AskOutput.zone(project)
        var pictures: [URL] = []
        var item = detail.item
        item.text = item.text.map { AskPictures.numbered($0, into: &pictures) }
        let comments = detail.comments.suffix(5).map { comment in
            (date: comment.date, text: excerpt(AskPictures.numbered(comment.text, into: &pictures), limit: 400) ?? "")
        }
        guard case .object(var fields) = item.json(zone: zone, textLimit: 2_000) else { return AskOutcome(json: .null) }
        fields.insert(AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))), at: 0)
        if let commit = detail.mergeCommit {
            fields.append(AskJSON.Field(key: "mergeCommit", value: .string(commit)))
        }
        if !detail.related.isEmpty {
            fields.append(AskJSON.Field(key: "related", value: .array(detail.related.map { .string($0) })))
        }
        if !comments.isEmpty {
            fields.append(AskJSON.Field(key: "comments", value: .array(comments.map { comment in
                .obj(["date": comment.date.map { .string(time($0, zone: zone)) }, "text": .string(comment.text)])
            })))
        }
        if !detail.commits.isEmpty {
            fields.append(AskJSON.Field(key: "commits", value: .array(detail.commits.suffix(20).map { .string($0) })))
        }
        if let files = detail.files {
            var budget = 6_000
            let shown = files.list.prefix(30).map { file -> AskJSON in
                var diff: String?
                if let patch = file.patch, !WorkDetail.File.generated(file.path), budget > 0 {
                    diff = String(patch.prefix(min(800, budget)))
                    budget -= diff!.count
                }
                return .obj([
                    "path": .string(file.path), "status": .string(file.status), "added": .int(file.added), "removed": .int(file.removed),
                    "diff": diff.map { .string($0) }
                ])
            }
            fields.append(AskJSON.Field(key: "files", value: .obj([
                "changed": .int(files.changed), "added": .int(files.added), "removed": .int(files.removed), "shown": .array(shown)
            ])))
        }
        return AskOutcome(
            json: .object(fields), detail: detail.item.title, source: detail.item.source,
            items: pictures.isEmpty ? nil : AskItems(.image, ids: pictures.map { AskImage(source: item.source, connectionId: connectionId, url: $0).id })
        )
    }

    static func notFound(_ ref: String, _ source: ConnectorID) -> AskOutcome {
        AskOutcome(
            json: .obj(["error": "not_found", "source": .string(AskRun.sourceName(source)), "detail": .string("\(ref) is not in the repositories or teams this project reads.")]),
            detail: String(localized: "没找到 \(ref)", bundle: .module), source: source
        )
    }
}

/// A pull request, issue, commit or release as 问问 reads it, from GitHub or Linear.
public struct WorkItem: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        case pullRequest = "pr", issue, commit, release
    }

    public var source: ConnectorID
    public var kind: Kind
    /// The repository ("lumen/app") or the Linear team.
    public var place: String
    /// How the team names it: "#482" (with its repository when the project reads several: "lumen/app#482"),
    /// "LUM-212", "v3.2.0", or a commit's short hash.
    public var ref: String
    public var title: String
    /// Its description, release notes or commit message, as read.
    public var text: String?
    /// GitHub's open, draft, merged or closed, or the Linear workflow state ("In Progress").
    public var state: String?
    public var labels: [String] = []
    /// Linear's: 1 urgent, 2 high, 3 medium, 4 low; nil for none.
    public var priority: Int?
    public var created: Date?
    public var updated: Date?
    /// When it was merged, pushed, released, completed or closed.
    public var closed: Date?
    /// A Linear issue closed without being done.
    public var canceled = false
    /// The branch a pull request went into, when it is not the default one.
    public var into: String?
    public var url: URL?

    public var id: String { "\(source.rawValue):\(place):\(ref)" }

    public init(
        source: ConnectorID, kind: Kind, place: String, ref: String, title: String, text: String? = nil,
        state: String? = nil, labels: [String] = [], priority: Int? = nil, created: Date? = nil,
        updated: Date? = nil, closed: Date? = nil, canceled: Bool = false, into: String? = nil, url: URL? = nil
    ) {
        self.source = source
        self.kind = kind
        self.place = place
        self.ref = ref
        self.title = title
        self.text = text
        self.state = state
        self.labels = labels
        self.priority = priority
        self.created = created
        self.updated = updated
        self.closed = closed
        self.canceled = canceled
        self.into = into
        self.url = url
    }

    public static let priorities = [1: "urgent", 2: "high", 3: "medium", 4: "low"]

    /// Urgent first, no priority last.
    public var urgency: Int { priority.flatMap { (1...4).contains($0) ? $0 : nil } ?? 5 }

    /// Whether any of `words` is in its title, text, labels or ref.
    func matches(_ words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let haystack = ([title, text ?? "", ref] + labels).joined(separator: " ")
        return words.contains { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// What happened to it inside `span`: landing beats being filed.
    func event(in span: AskSpan) -> WorkEvent? {
        let inside = { (date: Date?) in date.map { $0 >= span.start && $0 < span.end } ?? false }
        switch kind {
        case .pullRequest where state == "merged" && inside(closed): return WorkEvent(name: "merged", at: closed!, item: self)
        case .commit where inside(closed): return WorkEvent(name: "pushed", at: closed!, item: self)
        case .release where inside(closed): return WorkEvent(name: "released", at: closed!, item: self)
        case .issue where source == .linear && inside(closed) && !canceled: return WorkEvent(name: "completed", at: closed!, item: self)
        case .issue where source == .linear && inside(created) && urgency <= 2: return WorkEvent(name: "filed", at: created!, item: self)
        default: return nil
        }
    }

    /// The item as the model reads it, without what does not apply.
    func json(zone: TimeZone, textLimit: Int = 280) -> AskJSON {
        .obj([
            "source": .string(AskRun.sourceName(source)),
            "kind": .string(kind.rawValue),
            "where": .string(place),
            "ref": .string(ref),
            "title": .string(title),
            "state": state.map { .string($0) },
            "priority": priority.flatMap { Self.priorities[$0] }.map { .string($0) },
            "labels": labels.isEmpty ? nil : .array(labels.map { .string($0) }),
            "into": into.map { .string($0) },
            "created": created.map { .string(AskWork.time($0, zone: zone)) },
            "updated": updated.map { .string(AskWork.time($0, zone: zone)) },
            "closed": closed.map { .string(AskWork.time($0, zone: zone)) },
            "text": textLimit == 0 ? nil : AskWork.excerpt(text, limit: textLimit).map { .string($0) },
            "url": url.map { .string($0.absoluteString) }
        ])
    }
}

/// Something that happened to an item inside a window, for `changes`.
struct WorkEvent: Sendable {
    /// merged, pushed, released, completed or filed.
    var name: String
    var at: Date
    var item: WorkItem

    static let names = ["merged", "pushed", "released", "completed", "filed"]

    /// `brief` leaves out the text, and where it happened when the ref says it.
    func json(zone: TimeZone, brief: Bool = false) -> AskJSON {
        .obj([
            "at": .string(AskWork.time(at, zone: zone)),
            "event": .string(name),
            "source": brief ? nil : .string(AskRun.sourceName(item.source)),
            "where": brief && (item.kind == .pullRequest || item.kind == .issue) ? nil : .string(item.place),
            "ref": .string(item.ref),
            "title": .string(item.title),
            "state": name == "filed" || name == "released" ? item.state.map { .string($0) } : nil,
            "priority": item.priority.flatMap { WorkItem.priorities[$0] }.map { .string($0) },
            "labels": item.labels.isEmpty ? nil : .array(item.labels.map { .string($0) }),
            "into": item.into.map { .string($0) },
            "text": brief ? nil : AskWork.excerpt(item.text, limit: item.kind == .release ? 600 : 280).map { .string($0) },
            "url": item.url.map { .string($0.absoluteString) }
        ])
    }
}

/// What one source gave for a read.
struct WorkRead: Sendable {
    var source: ConnectorID
    var items: [WorkItem]
    /// Whether there was more than it read.
    var more = false
    /// Issue search matches when the service supplies an exact total.
    var issueCount: Int?
    /// Totals the source counted past what it read, by event: GitHub's merged pull requests.
    var counted: [String: Int] = [:]
    /// Repositories whose direct pushes and releases GitHub did not return (a timeout on a busy one).
    var missed: [String] = []
    /// Resolved repositories or teams. Failed connections must not be presented as successful reads.
    var places: [String] = []
    var incomplete: [WorkFailure] = []
}

struct WorkFailure: Sendable {
    var source: ConnectorID
    var error: any Error
    var part: String?
}

/// Which issues and pull requests `issues` lists.
enum IssueScope: String, CaseIterable, Sendable {
    case project, mine
    case mineInProject = "mine_in_project"
    case reviewRequested = "review_requested"
}

enum WorkState: String, Sendable, CaseIterable {
    case open, closed, all
}

/// One pull request or issue in full, for `change_detail` and global search.
public struct WorkDetail: Sendable, Equatable {
    public var item: WorkItem
    public var comments: [Comment] = []
    /// Linked issues and pull requests, a parent or sub-issues: "LUM-210 Turn off the launch-week promo (Done)".
    public var related: [String] = []
    /// A pull request's commit messages, oldest first.
    public var commits: [String] = []
    /// A code ref for the merged change. It does not identify what ships in a particular version.
    public var mergeCommit: String?
    public var files: Files?

    public init(item: WorkItem, comments: [Comment] = [], related: [String] = [], commits: [String] = [], files: Files? = nil) {
        self.item = item
        self.comments = comments
        self.related = related
        self.commits = commits
        self.files = files
    }

    public struct Comment: Sendable, Equatable {
        public var date: Date?
        public var text: String

        public init(date: Date? = nil, text: String) {
            self.date = date
            self.text = text
        }
    }

    public struct Files: Sendable, Equatable {
        public var changed: Int
        public var added: Int
        public var removed: Int
        public var list: [File]

        public init(changed: Int, added: Int, removed: Int, list: [File]) {
            self.changed = changed
            self.added = added
            self.removed = removed
            self.list = list
        }
    }

    public struct File: Sendable, Equatable {
        public var path: String
        /// added, modified, removed or renamed.
        public var status: String
        public var added: Int
        public var removed: Int
        public var patch: String?

        public init(path: String, status: String, added: Int, removed: Int, patch: String? = nil) {
            self.path = path
            self.status = status
            self.added = added
            self.removed = removed
            self.patch = patch
        }

        /// Lock files and generated projects, whose diffs say nothing.
        static func generated(_ path: String) -> Bool {
            let name = path.split(separator: "/").last.map(String.init) ?? path
            return ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "Package.resolved", "Podfile.lock", "Cargo.lock", "go.sum", "Gemfile.lock"].contains(name)
                || [".pbxproj", ".xcstrings", ".min.js", ".snap", ".svg"].contains { name.hasSuffix($0) }
        }
    }
}

/// A pull request or issue as the model or search names it.
public enum WorkRef: Hashable, Sendable {
    /// A number in a repository, which may be left out when the project reads one.
    case github(repository: String?, number: Int)
    /// A Linear identifier: "LUM-212".
    case linear(String)

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: text), let host = url.host()?.lowercased() {
            let parts = url.pathComponents.filter { $0 != "/" }
            if host.hasSuffix("github.com"), parts.count >= 4, ["pull", "issues"].contains(parts[2]), let number = Int(parts[3]) {
                self = .github(repository: "\(parts[0])/\(parts[1])", number: number)
                return
            }
            if host.hasSuffix("linear.app"), let index = parts.firstIndex(of: "issue"), index + 1 < parts.count {
                self.init(parts[index + 1])
                return
            }
            return nil
        }
        if let match = text.wholeMatch(of: /(?:([\w.-]+\/[\w.-]+))?#?(\d+)/), let number = Int(match.2) {
            self = .github(repository: match.1.map(String.init), number: number)
        } else if text.wholeMatch(of: /[A-Za-z][A-Za-z0-9]{0,9}-\d+/) != nil {
            self = .linear(text.uppercased())
        } else {
            return nil
        }
    }

    public var description: String {
        switch self {
        case .github(let repository, let number): "\(repository ?? "")#\(number)"
        case .linear(let identifier): identifier
        }
    }
}

// MARK: - Tools

/// `changes`: what landed in a window, for lining up with a number that moved.
struct ChangesTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var range: AskRange
        var words: [String]
    }

    static let defaultDays = 14

    let name = "changes"
    let summary = "For an unexplained change, read alongside the metrics to check timing. Newest first: pull requests merged, commits pushed straight to the default branch and releases (GitHub), issues completed and urgent or high-priority issues filed (Linear), each with its time, title, labels and the start of its description (titles only past \(AskWork.fullItems)). Default: the last \(ChangesTool.defaultDays) days."
    let parameters = [MetricArguments.day("from", "First day"), MetricArguments.day("to", "Last day"), AskWork.searchParameter]
    let shapes: [ToolResultShape] = [.events]
    let doc = ToolDoc(
        arguments: "`project`, `from`, `to` (default the last \(ChangesTool.defaultDays) days), `search` (words, any of which a change has)",
        result: "Newest first: pull requests merged, commits pushed to the default branch outside a pull request, and releases (GitHub); issues completed, and urgent or high-priority issues filed (Linear): time, repository or team, ref, title, labels, priority and the start of the description (≤ 280 characters; release notes ≤ 600; none past \(AskWork.fullItems) changes, of which \(AskWork.maxItems) are listed), counts by kind and status (found, empty or partial). Partial reads list missing sources or coverage limits. Never an author."
    )

    func offered(to project: Project) -> Bool { !AskWork.sources(project).isEmpty }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        Arguments(range: try read.range(), words: AskWork.words(try read.text("search")))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        let range = arguments.range
        let base = if let from = range.from, let to = range.to {
            String(localized: "\(MetricTitle.day(from))–\(MetricTitle.day(to)) 的改动", bundle: .module)
        } else if let from = range.from {
            String(localized: "\(MetricTitle.day(from)) 以来的改动", bundle: .module)
        } else {
            String(localized: "近 \(ChangesTool.defaultDays) 天的改动", bundle: .module)
        }
        guard !arguments.words.isEmpty else { return base }
        return String(localized: "\(base)，找「\(arguments.words.joined(separator: " "))」", bundle: .module)
    }

    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { AskWork.source(project) }
    func sources(_ arguments: Arguments, project: Project?) -> [ConnectorID] { project.map(AskWork.sources) ?? [] }

    /// The days read: a `from` further back than one read reaches is held at the earliest it does, which the result's
    /// `from` shows, rather than refused.
    static func span(_ range: AskRange, now: Date, zone: TimeZone) throws(ToolInvalid) -> AskSpan {
        var range = range
        let today = AskDay(now, in: zone)
        let earliest = min(range.to ?? today, today).adding(days: -(AskSpan.maxDays - 1), in: zone)
        if let from = range.from, from < earliest { range.from = earliest }
        return try AskSpan.resolve(range, defaultDays: defaultDays, now: now, zone: zone)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let span = try Self.span(arguments.range, now: provider.now(), zone: AskOutput.zone(project))
        let words = arguments.words, several = project.links(.github).count > 1
        let interval = DateInterval(start: span.start, end: span.end)
        let (reads, failures) = await provider.readWork(project) { client, links in
            try await client.changes(repositories: links.map(\.resourceId), qualified: several, span: interval, words: words)
        } linear: { client, links in
            try await client.changes(teams: links.map(\.resourceId), span: interval, words: words)
        }
        return AskWork.changes(project: project, span: span, words: words, reads: reads, failures: failures, asked: arguments.range.from)
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        let span = try Self.span(arguments.range, now: world.now, zone: AskOutput.zone(project))
        let reads = world.work(project).map { read in
            WorkRead(source: read.source, items: read.items.filter { $0.event(in: span) != nil && $0.matches(arguments.words) })
        }
        return AskWork.changes(project: project, span: span, words: arguments.words, reads: reads, failures: [], asked: arguments.range.from)
    }
}

/// `issues`: what is known and being done about something.
struct IssuesTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var words: [String]
        var state: WorkState
        var scope: IssueScope
        var repository: String?
        var source: ConnectorID?
        var limit: Int
        /// Only items carrying this label, as the team names it ("Bug").
        var label: String? = nil
        /// Linear only: issues of the Linear project whose name contains this ("Product 2.0").
        var linearProject: String? = nil
    }

    let name = "issues"
    let summary = "Issues and pull requests in the project's GitHub repositories and Linear teams, or issues assigned to the connected account. For questions about my issues, use mine. Without search, open ones, the most urgent first. For what is known about a bug, complaint or feature, and whether it is being worked on."
    let parameters = [
        AskWork.searchParameter,
        ToolParameter("source", ToolParameter.string("Only the named service; omit to read both.", values: ["github", "linear"])),
        ToolParameter("repository", ToolParameter.string("Optional linked owner/repo for a GitHub query.")),
        ToolParameter("scope", ToolParameter.string("Whose issues? mine for personal questions (what issues do I have?, assigned to me); mine_in_project if they also ask for a specific project; project for the team. review_requested: open GitHub PRs requesting my review. mine covers the connected Linear workspace and linked GitHub repositories.", values: IssueScope.allCases.map(\.rawValue)), optional: false),
        ToolParameter("state", ToolParameter.string("Default open.", values: WorkState.allCases.map(\.rawValue))),
        ToolParameter("label", ToolParameter.string("Only items with this label, as the team names it (Bug, Feature, Improvement).")),
        ToolParameter("linearProject", ToolParameter.string("Linear only: issues of the Linear project whose name contains this (a roadmap project such as \"Product 2.0\").")),
        ToolParameter("limit", ToolParameter.integer("1–30, default 15."))
    ]
    let shapes: [ToolResultShape] = [.list]
    let doc = ToolDoc(
        arguments: "`project`, `source` (github or linear), optional `repository`, `scope` (project, mine, mine_in_project or review_requested), `search` (words, any of which an item has), `state` (`open`, `closed`, `all`; default `open`), `label`, `linearProject` (Linear only), `limit` (1–30, default 15)",
        result: "Issues and pull requests (GitHub) and issues (Linear), the most urgent first without `search`, else the latest: kind, repository or team, ref, title, state, priority, labels, dates and the start of the description (≤ 280 characters). Never an author or assignee."
    )

    func offered(to project: Project) -> Bool { !AskWork.sources(project).isEmpty }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let source = try read.text("source")
        if let source, !["github", "linear"].contains(source) {
            throw ToolInvalid(detail: "source must be github or linear.")
        }
        let scope = try read.choice("scope", IssueScope.self, default: nil)
        let state = try read.choice("state", WorkState.self, default: .open)
        let repository = try read.text("repository")
        if scope == .reviewRequested && state != .open { throw ToolInvalid(detail: "Pending review requests require open PRs.") }
        let githubOnly = scope == .reviewRequested || repository != nil
        if githubOnly && source == "linear" { throw ToolInvalid(detail: "Review requests and repositories require GitHub.") }
        let linearProject = try read.text("linearProject")
        if linearProject != nil && (githubOnly || source == "github") { throw ToolInvalid(detail: "linearProject reads Linear only.") }
        return Arguments(
            words: AskWork.words(try read.text("search")),
            state: state, scope: scope, repository: repository,
            source: githubOnly ? .github : linearProject != nil ? .linear : source.map(ConnectorID.init(rawValue:)),
            limit: try read.int("limit", in: 1...30, default: 15),
            label: try read.text("label").map { $0.replacingOccurrences(of: "\"", with: "") },
            linearProject: linearProject
        )
    }

    private func scopedProject(_ project: Project, repository: String?) throws(ToolInvalid) -> Project {
        guard let repository else { return project }
        guard let link = project.links(.github).first(where: { $0.name.caseInsensitiveCompare(repository) == .orderedSame }) else {
            throw ToolInvalid(detail: "Choose a linked repository: " + project.links(.github).map(\.name).joined(separator: ", "))
        }
        var selected = project
        selected.links.removeAll { $0.connector == .github && $0 != link }
        return selected
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        if arguments.scope == .reviewRequested { return String(localized: "等你 review", bundle: .module) }
        if arguments.scope != .project { return String(localized: "指派给你", bundle: .module) }
        if !arguments.words.isEmpty {
            return String(localized: "找「\(arguments.words.joined(separator: " "))」相关的 issue 和 PR", bundle: .module)
        }
        if let label = arguments.label { return String(localized: "标着「\(label)」的 issue", bundle: .module) }
        return switch arguments.state {
        case .open: String(localized: "还开着的 issue 和 PR", bundle: .module)
        case .closed: String(localized: "已关闭的 issue 和 PR", bundle: .module)
        case .all: String(localized: "最近的 issue 和 PR", bundle: .module)
        }
    }

    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { arguments.source ?? AskWork.source(project) }
    func sources(_ arguments: Arguments, project: Project?) -> [ConnectorID] {
        if let source = arguments.source { return [source] }
        return project.map(AskWork.sources) ?? []
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let project = try scopedProject(project, repository: arguments.repository)
        let (words, state, limit) = (arguments.words, arguments.state, arguments.limit)
        let several = project.links(.github).count > 1
        let (reads, failures) = await provider.readWork(project, source: arguments.source) { client, links in
            try await client.issues(repositories: links.map(\.resourceId), qualified: several || arguments.scope == .reviewRequested, words: words, state: state, limit: limit, scope: arguments.scope, allRepositories: arguments.scope == .reviewRequested && arguments.repository == nil, label: arguments.label)
        } linear: { client, links in
            try await client.issues(teams: links.map(\.resourceId), words: words, state: state, limit: limit, scope: arguments.scope, label: arguments.label, project: arguments.linearProject)
        }
        return AskWork.issues(project: project, arguments: arguments, reads: reads, failures: failures)
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        let project = try scopedProject(project, repository: arguments.repository)
        let reads = world.issueReads(project, scope: arguments.scope).filter { arguments.source == nil || $0.source == arguments.source }.map { read in
            WorkRead(source: read.source, items: read.items.filter { item in
                guard item.kind == .issue || item.kind == .pullRequest, item.matches(arguments.words) else { return false }
                if let label = arguments.label, !item.labels.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) { return false }
                if let name = arguments.repository, item.place.caseInsensitiveCompare(name) != .orderedSame { return false }
                let open = item.closed == nil
                return arguments.state == .all || (arguments.state == .open) == open
            })
        }
        return AskWork.issues(project: project, arguments: arguments, reads: reads, failures: [])
    }
}

/// `change_detail`: one pull request or issue in full.
struct ChangeDetailTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var ref: WorkRef
    }

    let name = "change_detail"
    let summary = "One pull request or issue in full, by its ref from changes or issues (\"#482\", \"lumen/app#482\", \"LUM-212\") or its URL: description, state, dates, labels, the latest comments, the pictures in them (screenshots, designs) as \"[image n]\", linked issues and pull requests, and for a pull request its commits and changed files with the start of each diff."
    let parameters = [ToolParameter("ref", ToolParameter.string("\"#482\", \"owner/repo#482\", \"LUM-212\" or the URL."), optional: false)]
    let shapes: [ToolResultShape] = [.images]
    let doc = ToolDoc(
        arguments: "`project`, `ref` (`#482`, `owner/repo#482`, `LUM-212`, or its URL)",
        result: "One pull request or issue: title, state, dates, labels, priority, the description (≤ 2,000 characters), the latest 5 comments (≤ 400 characters each) with each picture in them as \"[image n]\" for the answer to show, linked issues and pull requests; for a pull request its merge commit SHA when available, commit messages and changed files with the start of each diff (≤ 800 characters a file, 6,000 in all; none for lock files and generated projects). Never an author."
    )

    func offered(to project: Project) -> Bool { !AskWork.sources(project).isEmpty }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        guard let text = try read.text("ref") else { throw ToolInvalid(detail: "\"ref\" is required.") }
        guard let ref = WorkRef(text) else {
            throw ToolInvalid(detail: "\"ref\" must name a pull request or issue: \"#482\", \"owner/repo#482\", \"LUM-212\" or its URL.")
        }
        return Arguments(ref: ref)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        String(localized: "看看 \(arguments.ref.description)", bundle: .module)
    }

    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? {
        switch arguments.ref {
        case .github: .github
        case .linear: .linear
        }
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        switch arguments.ref {
        case .github(let repository, let number):
            let link = try Self.repository(repository, number: number, in: project)
            guard let connectionId = link.connectionId else { return AskRun.notAvailable(.github, "This project has no GitHub connected.") }
            do {
                let several = project.links(.github).count > 1
                let detail = try await provider.tokens.withGitHub(connectionId, http: provider.http) { client in
                    try await client.detail(repository: link.resourceId, number: number, qualified: several)
                }
                return detail.map { AskWork.detail(project: project, $0, connectionId: connectionId) } ?? AskWork.notFound(arguments.ref.description, .github)
            } catch {
                return AskRun.failed(.github, error)
            }
        case .linear(let identifier):
            let teams = project.links(.linear)
            guard let connectionId = teams.first?.connectionId else {
                return AskRun.notAvailable(.linear, "This project has no Linear connected.")
            }
            do {
                let found = try await provider.tokens.withLinear(connectionId, http: provider.http) { client in
                    try await client.detail(identifier: identifier)
                }
                guard let found, teams.contains(where: { $0.resourceId == found.team }) else { return AskWork.notFound(identifier, .linear) }
                return AskWork.detail(project: project, found.detail, connectionId: connectionId)
            } catch {
                return AskRun.failed(.linear, error)
            }
        }
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        switch arguments.ref {
        case .github(let repository, let number):
            _ = try Self.repository(repository, number: number, in: project)
        case .linear:
            guard !project.links(.linear).isEmpty else { return AskRun.notAvailable(.linear, "This project has no Linear connected.") }
        }
        let wanted = arguments.ref
        guard let detail = world.workDetail(project, matching: { WorkRef($0.ref).map { Self.same($0, wanted, project: project) } ?? false }) else {
            return AskWork.notFound(wanted.description, source(arguments, project: project) ?? .github)
        }
        return AskWork.detail(project: project, detail)
    }

    /// The project's repository a GitHub ref is in: the one named, or the only one.
    static func repository(_ name: String?, number: Int, in project: Project) throws(ToolInvalid) -> SourceLink {
        let links = project.links(.github)
        if let name {
            guard let link = links.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolInvalid(detail: "\(name) is not one of this project's repositories: \(links.map(\.name).joined(separator: ", ")).")
            }
            return link
        }
        switch links.count {
        case 0: throw ToolInvalid(detail: "This project has no GitHub connected.")
        case 1: return links[0]
        default: throw ToolInvalid(detail: "Say which repository: \(links.map { "\($0.name)#\(number)" }.joined(separator: " or ")).")
        }
    }

    /// Whether two refs name the same item, a bare number standing for the project's only repository.
    static func same(_ a: WorkRef, _ b: WorkRef, project: Project) -> Bool {
        switch (a, b) {
        case (.linear(let x), .linear(let y)): return x == y
        case (.github(let x, let m), .github(let y, let n)):
            let only = project.links(.github).count == 1 ? project.links(.github)[0].name : nil
            return m == n && (x ?? only)?.lowercased() == (y ?? only)?.lowercased()
        default: return false
        }
    }
}

// MARK: - Live

extension LiveProvider {
    /// Reads the project's repositories and Linear teams at the same time, each set with the connection it belongs to.
    /// A source that fails is named beside what the others read.
    func readWork(
        _ project: Project, source selected: ConnectorID? = nil,
        github: @escaping @Sendable (GitHubClient, [SourceLink]) async throws -> WorkRead,
        linear: @escaping @Sendable (LinearClient, [SourceLink]) async throws -> WorkRead
    ) async -> (reads: [WorkRead], failures: [WorkFailure]) {
        var jobs: [(source: ConnectorID, connection: UUID, links: [SourceLink])] = []
        for source in AskWork.sources(project) where selected == nil || source == selected {
            let byConnection = Dictionary(grouping: project.links(source).filter { $0.connectionId != nil }, by: { $0.connectionId! })
            for (connection, links) in byConnection.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                jobs.append((source, connection, links))
            }
        }
        let tokens = tokens, http = http
        var results: [Int: Result<WorkRead, any Error>] = [:]
        await withTaskGroup(of: (Int, Result<WorkRead, any Error>).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask {
                    do {
                        let read = job.source == .github
                            ? try await tokens.withGitHub(job.connection, http: http) { try await github($0, job.links) }
                            : try await tokens.withLinear(job.connection, http: http) { try await linear($0, job.links) }
                        return (index, .success(read))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for await (index, result) in group { results[index] = result }
        }
        var reads: [WorkRead] = [], failures: [WorkFailure] = []
        for (index, job) in jobs.enumerated() {
            switch results[index] {
            case .success(var read)?:
                if read.places.isEmpty { read.places = job.links.map(\.name) }
                reads.append(read)
            case .failure(let error)?:
                failures.append(WorkFailure(source: job.source, error: error, part: job.links.map(\.name).joined(separator: ", ")))
            case nil: break
            }
        }
        return (reads, failures)
    }
}
