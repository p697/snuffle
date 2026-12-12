import Foundation

/// A place in the code a search found: the file and the lines around what matched.
public struct CodeHit: Hashable, Sendable, Identifiable {
    public var repository: String
    public var path: String
    public var lines: [String]
    public var url: URL?

    public var id: String { "\(repository):\(path)" }

    public init(repository: String, path: String, lines: [String], url: URL? = nil) {
        self.repository = repository
        self.path = path
        self.lines = lines
        self.url = url
    }
}

/// One file, or a folder's entries, as the code tool reads it.
enum CodeFile: Hashable, Sendable {
    case file(repository: String, path: String, text: String?, url: URL?, blob: String? = nil)
    case folder(repository: String, path: String, entries: [String], url: URL?)
}

/// The product's own code, read from its GitHub repositories when 问问 asks (`CodeTool`): code search takes 10
/// requests a minute, a file one point of the 5,000 an hour.
extension GitHubClient {
    /// Files in `repositories` where all of `words` appear, best match first, with the lines that matched.
    func codeSearch(_ words: [String], repositories: [String]) async throws -> (total: Int, hits: [CodeHit], partial: Bool) {
        guard !repositories.isEmpty, !words.isEmpty else { return (0, [], false) }
        let query = (words.map(CodeTool.quoted) + repositories.map { "repo:\($0)" }).joined(separator: " ")
        var request = rest("search/code", ["q": query, "per_page": "\(CodeTool.maxResults)"])
        request.setValue("application/vnd.github.text-match+json", forHTTPHeaderField: "Accept")
        struct Page: Decodable {
            struct Item: Decodable {
                struct Repository: Decodable { let full_name: String }
                struct Match: Decodable { let fragment: String? }
                let path: String
                let html_url: String?
                let repository: Repository
                let text_matches: [Match]?
            }
            let total_count: Int
            let incomplete_results: Bool?
            let items: [Item]
        }
        let page = try await http.decode(Page.self, request, connector: .github)
        let allowed = Set(repositories.map { $0.lowercased() })
        guard page.items.allSatisfy({ allowed.contains($0.repository.full_name.lowercased()) }) else {
            throw SourceError.invalidResponse(.github, "Search returned a repository outside this project.")
        }
        let hits = page.items.prefix(CodeTool.maxResults).map { item in
            CodeHit(
                repository: item.repository.full_name, path: item.path,
                lines: (item.text_matches ?? []).compactMap(\.fragment),
                url: item.html_url.flatMap(URL.init(string:))
            )
        }
        return (page.total_count, hits, page.incomplete_results == true)
    }

    /// One Contents request, at the requested ref or the default branch. A missing ref never retries at HEAD.
    func codeFile(_ path: String, repository: String, ref: String? = nil) async throws -> CodeFile? {
        let encoded = path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        let data: Data
        do {
            let query = ref.map { ["ref": $0] } ?? [:]
            data = try await http.send(rest("repos/\(repository)/contents/\(encoded)", query), connector: .github)
        } catch SourceError.http(.github, 404, _) {
            return nil
        }
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        if let entries = json.items {
            let names = entries.compactMap { entry -> String? in
                guard let name = entry["name"]?.string else { return nil }
                return entry["type"]?.string == "dir" ? name + "/" : name
            }
            return .folder(repository: repository, path: path, entries: names, url: CodeTool.webURL(repository, encoded, ref: ref))
        }
        guard json["type"]?.string == "file" else { return nil }
        let url = json["html_url"]?.string.flatMap(URL.init(string:))
        let text: String?
        if let content = json["content"]?.text, content.utf8.count <= 1_500_000, json["encoding"]?.string != "none",
           let bytes = Data(base64Encoded: content.replacingOccurrences(of: "\n", with: "")),
           bytes.count <= 1_048_576, !bytes.contains(0) {
            text = String(data: bytes, encoding: .utf8)
        } else {
            text = nil
        }
        return .file(repository: repository, path: path, text: text, url: url, blob: json["sha"]?.string)
    }
}

/// `code`: what the product's code says, for what an event means and when it is sent, how a feature works or is
/// gated, and what a screen offers. Search reads the default branch. File reads can pin a version.
struct CodeTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var words: [String]
        var path: String?
        var repository: String?
        var around: String?
        var ref: String?
    }

    static let maxResults = 10
    /// Characters of one search hit's lines, and of a file read at once.
    static let hitCharacters = 700
    static let fileCharacters = 14_000
    /// Lines kept before and after each place `around` names, and how many places.
    static let context = 40
    static let places = 3

    let name = "code"
    let summary = "Search GitHub's default branch for matching lines in up to 10 files, then read a path near a word. For event meaning, follow declarations to the executing branch or callback. Compare the same path at known refs for version questions. A merge alone does not prove release or adoption. If search is rate_limited, stop searching; file reads use a separate quota."
    let parameters = [
        ToolParameter("search", ToolParameter.string("Words or a name all of which a file must contain, as written in code (often English): \"paywall_shown\", \"onboarding step\". At most five words.")),
        ToolParameter("path", ToolParameter.string("A file or folder from a search result or a pull request, e.g. \"apps/mobile/src/services/analytics/events.ts\"; \"\" is the repository's top folder.")),
        ToolParameter("repository", ToolParameter.string("owner/repo, for path when the project has several repositories, or to search one.")),
        ToolParameter("ref", ToolParameter.string("With path only: a known GitHub tag, branch or commit SHA. Omit for the default branch.")),
        ToolParameter("around", ToolParameter.string("With path: only the lines near this word (each of its first \(CodeTool.places) places, \(CodeTool.context) lines either side)."))
    ]
    let shapes: [ToolResultShape] = []
    let doc = ToolDoc(
        arguments: "`project`, `search` (words a file must all contain) or `path` (a file or folder), optional `repository` (required for a path with multiple repositories), `ref` (branch, tag or commit for a path, default HEAD) and `around` (a word to read near)",
        result: "search: the files where the words appear (≤ \(CodeTool.maxResults), best first; GitHub's code search over the default branch), each with its repository, path, URL and the lines that matched (≤ \(CodeTool.hitCharacters) characters). path: the requested ref, file blob SHA when available and numbered lines (≤ \(CodeTool.fileCharacters / 1_000),000 characters; with `around`, the \(CodeTool.context) lines either side of each of its first \(CodeTool.places) places), or a folder's entries. Never an author."
    )

    func offered(to project: Project) -> Bool { !project.links(.github).isEmpty }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let words = Self.words(try read.text("search"))
        // "" is the repository's top folder, which `string` would read as no path.
        var path: String?
        if case .string(let text)? = read.values["path"] { path = text.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
        let around = try read.text("around")
        guard words.isEmpty != (path == nil) else { throw ToolInvalid(detail: "Give either \"search\" (words) or \"path\" (a file or folder).") }
        if let path, path.utf8.count > 1024 || path.contains("..") || path.contains(where: { $0.isNewline }) {
            throw ToolInvalid(detail: "\"path\" must be a path in the repository, up to 1024 bytes.")
        }
        if around != nil, path == nil { throw ToolInvalid(detail: "\"around\" goes with \"path\".") }
        let ref = try read.text("ref")
        if let ref {
            guard path != nil, ref.utf8.count <= 200, !ref.contains(".."), !ref.hasPrefix("-"), !ref.hasSuffix("."),
                  ref.wholeMatch(of: /[\p{L}\p{N}._\/-]+/) != nil,
                  ref.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock") }) else {
                throw ToolInvalid(detail: "Use ref with a path and a branch, tag or commit SHA (up to 200 bytes). Search reads only the default branch.")
            }
        }
        return Arguments(words: words, path: path, repository: try read.text("repository"), around: around, ref: ref)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        if let path = arguments.path {
            let name = path.split(separator: "/").last.map(String.init) ?? (arguments.repository ?? path)
            return String(localized: "读代码：\(name)", bundle: .module)
        }
        return String(localized: "在代码里找「\(arguments.words.joined(separator: " "))」", bundle: .module)
    }

    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { .github }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let links = try Self.repositories(arguments, project: project)
        guard let first = links.first, let connectionId = first.connectionId else { return AskRun.notAvailable(.github, "This project has no GitHub connected.") }
        do {
            if let path = arguments.path {
                return try await provider.tokens.withGitHub(connectionId, http: provider.http) { client in
                    guard let repository = try await client.names(of: [first.resourceId]).first else { return AskWork.notFound(path, .github) }
                    return Self.read(try await client.codeFile(path, repository: repository, ref: arguments.ref), arguments: arguments, project: project)
                }
            }
            // Each connection's token sees only its own repositories (a personal account and an organization).
            var connections: [UUID] = []
            for link in links { if let id = link.connectionId, !connections.contains(id) { connections.append(id) } }
            var (hits, total, read): ([CodeHit], Int, [String]) = ([], 0, [])
            var failures: [WorkFailure] = []
            for connectionId in connections {
                let connected = links.filter { $0.connectionId == connectionId }
                let ids = connected.map(\.resourceId)
                do {
                    let (names, found) = try await provider.tokens.withGitHub(connectionId, http: provider.http) { client in
                        let names = try await client.names(of: ids)
                        guard !names.isEmpty else { throw SourceError.invalidResponse(.github, "No accessible repository returned.") }
                        return (names, try await client.codeSearch(arguments.words, repositories: names))
                    }
                    read += names
                    hits += found.hits
                    total += found.total
                    if names.count < ids.count || found.partial {
                        failures.append(WorkFailure(source: .github, error: SourceError.invalidResponse(.github, "Incomplete code search."), part: "search"))
                    }
                } catch {
                    failures.append(WorkFailure(source: .github, error: error, part: connected.map(\.name).joined(separator: ", ")))
                }
            }
            if read.isEmpty, let failure = failures.first { return AskRun.failed(.github, failure.error) }
            return Self.found(hits, total: total, arguments: arguments, project: project, read: read, failures: failures)
        } catch {
            return AskRun.failed(.github, error)
        }
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        let links = try Self.repositories(arguments, project: project)
        guard !links.isEmpty else { return AskRun.notAvailable(.github, "This project has no GitHub connected.") }
        let files = DemoCode.files(at: arguments.ref).filter { file in links.contains { $0.name == file.repository } }
        if let path = arguments.path {
            guard let repository = links.first?.name else { return AskWork.notFound(path, .github) }
            let inside = files.filter { $0.repository == repository }
            if let file = inside.first(where: { $0.path == path }) {
                return Self.read(.file(repository: repository, path: path, text: file.text, url: nil), arguments: arguments, project: project)
            }
            let prefix = path.isEmpty ? "" : path + "/"
            let entries = Set(inside.filter { $0.path.hasPrefix(prefix) }.compactMap { file -> String? in
                let rest = file.path.dropFirst(prefix.count)
                guard let first = rest.split(separator: "/").first else { return nil }
                return rest.contains("/") ? first + "/" : String(first)
            })
            guard !entries.isEmpty else { return Self.read(nil, arguments: arguments, project: project) }
            return Self.read(.folder(repository: repository, path: path, entries: entries.sorted(), url: nil), arguments: arguments, project: project)
        }
        let hits = files.compactMap { file -> CodeHit? in
            let lines = file.text.components(separatedBy: "\n")
            guard arguments.words.allSatisfy({ word in file.text.localizedCaseInsensitiveContains(word) || file.path.localizedCaseInsensitiveContains(word) }) else { return nil }
            let at = lines.firstIndex { line in arguments.words.contains { line.localizedCaseInsensitiveContains($0) } } ?? 0
            let fragment = lines[max(0, at - 2)..<min(lines.count, at + 4)].joined(separator: "\n")
            return CodeHit(repository: file.repository, path: file.path, lines: [fragment], url: nil)
        }
        return Self.found(hits, total: hits.count, arguments: arguments, project: project, read: links.map(\.name))
    }

    // MARK: Output

    /// The search's files as the model reads them.
    static func found(_ hits: [CodeHit], total: Int, arguments: Arguments, project: Project, read: [String], failures: [WorkFailure] = []) -> AskOutcome {
        let results: [AskJSON] = hits.prefix(maxResults).map { hit in
            let lines = hit.lines.joined(separator: "\n…\n")
            return .obj([
                "repository": .string(hit.repository),
                "path": .string(hit.path),
                "url": hit.url.map { .string($0.absoluteString) },
                "lines": .string(lines.count > hitCharacters ? String(lines.prefix(hitCharacters)) + "…" : lines)
            ])
        }
        let fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "search", value: .array(arguments.words.map { .string($0) })),
            AskJSON.Field(key: "ref", value: "HEAD"),
            AskJSON.Field(key: "read", value: .array(read.map { .string($0) })),
            AskJSON.Field(key: "files", value: .int(total)),
            AskWork.unread(failures).map { AskJSON.Field(key: "unread", value: $0) },
            failures.isEmpty ? nil : AskJSON.Field(key: "status", value: "partial"),
            total == 0 && failures.isEmpty ? AskJSON.Field(key: "note", value: "No matching indexed file. Try fewer words or the name as written in code.") : nil,
            total > results.count ? AskJSON.Field(key: "more", value: "More files match: add a word or search one repository.") : nil,
            AskJSON.Field(key: "results", value: .array(results))
        ].compactMap { $0 }
        return AskOutcome(json: .object(fields), detail: String(localized: "\(total) 个文件", bundle: .module), source: .github)
    }

    /// A file's lines, numbered, or a folder's entries; a path that is neither says so.
    static func read(_ file: CodeFile?, arguments: Arguments, project: Project) -> AskOutcome {
        switch file {
        case nil:
            let ref = arguments.ref ?? "HEAD"
            let path = arguments.path ?? ""
            return AskOutcome(json: .obj([
                "error": "not_found", "source": "github", "path": .string(path), "ref": .string(ref),
                "detail": "The path or ref was not found or is inaccessible. No other version was read."
            ]), detail: String(localized: "没找到 \(path)", bundle: .module), source: .github)
        case .folder(let repository, let path, let entries, let url)?:
            return AskOutcome(json: .obj([
                "project": .string(AskRun.id(of: project)),
                "repository": .string(repository),
                "path": .string(path),
                "ref": .string(arguments.ref ?? "HEAD"),
                "url": url.map { .string($0.absoluteString) },
                "entries": .array(entries.prefix(200).map { .string($0) }),
                "note": entries.count > 200 ? .string("The first 200 of \(entries.count) entries.") : nil
            ]), detail: String(localized: "\(entries.count) 项", bundle: .module), source: .github)
        case .file(let repository, let path, let text, let url, let blob)?:
            guard let text else {
                return AskOutcome(json: .obj([
                    "error": "unreadable", "source": "github", "path": .string(path), "ref": .string(arguments.ref ?? "HEAD"),
                    "detail": "The file is over 1 MiB, binary, or unavailable as UTF-8 text."
                ]), source: .github)
            }
            let lines = text.components(separatedBy: "\n")
            let (shown, note) = text.isEmpty ? ("", "Empty file.") : excerpt(lines, around: arguments.around)
            return AskOutcome(json: .obj([
                "project": .string(AskRun.id(of: project)),
                "repository": .string(repository),
                "path": .string(path),
                "ref": .string(arguments.ref ?? "HEAD"),
                "blobSHA": blob.map { .string($0) },
                "url": url.map { .string($0.absoluteString) },
                "lineCount": .int(lines.count),
                "note": note.map { .string($0) },
                "text": .string(shown)
            ]), detail: String(localized: "\(lines.count) 行", bundle: .module), source: .github)
        }
    }

    /// The lines to show, numbered: near each of `around`'s first places, else from the top; cut to
    /// `fileCharacters`, with a note on what was left out.
    static func excerpt(_ lines: [String], around: String?) -> (String, String?) {
        func numbered(_ range: Range<Int>) -> String {
            var text = "", remaining = fileCharacters + 1
            for index in range {
                let line = "\(index + 1)\t\(lines[index].prefix(remaining))"
                if !text.isEmpty { text.append("\n") }
                text += line
                remaining -= line.count
                if remaining <= 0 { break }
            }
            return text
        }
        var note: String?
        var text: String
        if let around {
            let places = Array(lines.indices.lazy.filter { lines[$0].localizedCaseInsensitiveContains(around) }.prefix(Self.places + 1))
            guard !places.isEmpty else { return ("", "\"\(around)\" is not in this file.") }
            var ranges: [Range<Int>] = []
            for place in places.prefix(Self.places) {
                let range = max(0, place - context)..<min(lines.count, place + context + 1)
                if let last = ranges.last, last.upperBound >= range.lowerBound {
                    ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else if ranges.count < Self.places {
                    ranges.append(range)
                }
            }
            text = ranges.map(numbered).joined(separator: "\n…\n")
            if places.count > Self.places { note = "Showing the first \(Self.places) matches for \"\(around)\"." }
        } else {
            text = numbered(0..<lines.count)
        }
        if text.count > fileCharacters {
            text = String(text.prefix(fileCharacters))
            if let cut = text.lastIndex(of: "\n") { text = String(text[..<cut]) }
            let last = text.split(separator: "\n").last.flatMap { $0.split(separator: "\t").first }.map(String.init) ?? "?"
            note = [note, "Cut after line \(last) of \(lines.count): read on with around."].compactMap { $0 }.joined(separator: " ")
        }
        return (text, note)
    }

    // MARK: Arguments

    /// The repositories a call reads: the one named, or every one the project has; a path needs exactly one.
    static func repositories(_ arguments: Arguments, project: Project) throws(ToolInvalid) -> [SourceLink] {
        let links = project.links(.github)
        if let name = arguments.repository {
            guard let link = links.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolInvalid(detail: "\(name) is not one of this project's repositories: \(links.map(\.name).joined(separator: ", ")).")
            }
            return [link]
        }
        if arguments.path != nil, links.count > 1 {
            throw ToolInvalid(detail: "Say which repository the path is in: \(links.map(\.name).joined(separator: ", ")).")
        }
        return links
    }

    /// Up to five words, without what GitHub's search reads as a qualifier or operator.
    static func words(_ text: String?) -> [String] {
        guard let text else { return [] }
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" }).map { word in
            String(word.unicodeScalars.filter { !"\":()[]{}\\".unicodeScalars.contains($0) }.map(Character.init))
        }
        return Array(words.filter { !$0.isEmpty && !["AND", "OR", "NOT"].contains($0) }.prefix(5).map { String($0.prefix(60)) })
    }

    /// A word as code search takes it: quoted when it holds anything but letters and digits.
    static func quoted(_ word: String) -> String {
        word.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) ? word : "\"\(word)\""
    }

    static func webURL(_ repository: String, _ path: String, ref: String? = nil) -> URL? {
        URL(string: "https://github.com/\(repository)/tree/\(ref ?? "HEAD")/\(path)")
    }
}
