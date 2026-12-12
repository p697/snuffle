import Foundation
import SnuffleKit

// Runs 问问 questions × models through the app's own engine, prompt and tools, against a fixed demo world (or, with
// --live, real projects), and writes every answer with its steps, tokens, cost and time. See README.md.

struct Question: Codable, Sendable {
    var id: String
    var question: String
    /// The project the question is asked in, by name; nil asks across all of them.
    var project: String?
    var history: [AskHistoryTurn]?
    /// Follow-ups asked after it in the same conversation, as the app asks them: each goes on from the one before.
    /// Their results are named `<id>.2`, `<id>.3`.
    var then: [String]?
    var locale: String?
    /// Notes the person asked 问问 to keep, all projects', sent as `<memory>`.
    var memory: [String]?
    /// What the person attached, from the question's project: "chart:101/1011" (dashboard 101's chart 1011, with the
    /// result the dashboard holds for it) or "number:new_week" (a number on the card).
    var attach: [String]?
    /// What the person does with a button 问问 puts under its answer and waits on (`app_offer` with `wait`): "done" (a
    /// GitHub or Linear connection is added to the project) or, when not given, "closed". One that does not wait shows.
    var offer: String?
    /// Services the question's projects start without, to connect while it runs ("linear", "github").
    var unlinked: [String]?
    /// JPEGs sent with the question, as the app sends photos: paths from the questions file's folder.
    var photos: [String]?
    /// What a good answer says, for grading. Not shown to the model.
    var checks: EvalChecks?
    var followUpChecks: [EvalChecks?]?

    var turns: [(id: String, words: String, checks: EvalChecks?)] {
        [(id, question, checks)] + (then ?? []).enumerated().map { (id + ".\($0 + 2)", $1, followUpChecks?[$0]) }
    }

    var projectID: String? { DemoWorld.projects.first { $0.name == project }.map(AskContext.id) }
    var truth: String
}

struct Result: Codable, Sendable {
    var id: String
    var config: String
    var question: String
    var answer: AskAnswer?
    var error: String?
    var checkFailures: [String]?
    /// Ids actually drawable in the active thread, including retained earlier turns.
    var availableCharts: [String]?
    /// Scope for each applied change. "*" denotes a personal or all-project note.
    var memoryScopes: [String]?
    /// What the answer's `remember` and `forget` did to the question's notes: "saved: …", "forgotten: …", "full: …".
    var memory: [String]?
    /// What `app_change` left changed, field by field, and what became of each `app_offer`.
    var app: [String]?
    var steps: [AskThread.Step]
    var calls: Int
    var usage: Usage
    /// The first model call's tokens: for a follow-up, how much of the conversation the provider read from its cache.
    var firstCall: Usage?
    var costUsd: Double?
    var seconds: Double
    /// When the answer's first words came: what the person waits through before reading.
    var firstWords: Double?
    var firstRead: Double?
    var firstSentence: Double?
    /// The first answer showed nothing and was asked for again (`AskThread.retold`).
    var retold: Bool?
}

/// What the questions are asked about: the demo world at a fixed time and seed, so every run and every model reads the
/// same numbers, or real projects (`LiveSetup`).
struct Eval: Sendable {
    var environment: [String: String]
    var zone: TimeZone
    var all: [Project]
    var cache = RefreshCache()
    var clock: @Sendable () -> Date
    var read: @Sendable (AskToolCall, [Project], RefreshCache) async -> AskToolResult
    var dashboard: @Sendable (Int, Project) async throws -> DashboardDetail

    init(environment: [String: String], zone: TimeZone, now: Date) {
        self.environment = environment
        self.zone = zone
        var generator = SplitMix64(seed: 2026)
        let world = DemoWorld.make(now: now, random: &generator)
        let demo = DemoProvider(world: world, latency: .zero, persist: { _ in })
        for project in DemoWorld.projects {
            guard var snapshot = world.snapshot(for: project) else { continue }
            snapshot.fetchedAt = world.simulatedNow
            _ = cache.land(RefreshResult(snapshot: snapshot, reviews: world.reviews(of: project)), for: project)
            _ = cache.land(world.listings(for: project, at: world.simulatedNow), for: project)
        }
        all = DemoWorld.projects
        let simulated = world.simulatedNow
        clock = { simulated }
        read = { call, projects, cache in await demo.ask(call, projects: projects, cache: cache) }
        dashboard = { id, project in
            let name = try await demo.dashboards(for: project).first { $0.id == id }?.name ?? ""
            return try await demo.dashboard(DashboardRef(id: id, name: name), for: project)
        }
    }

    /// Real projects, refreshed once as the app would before the first question.
    init(live setup: LiveSetup, environment: [String: String], zone: TimeZone) async throws {
        self.environment = environment
        self.zone = zone
        let (projects, provider) = try await setup.make(environment: environment)
        for project in projects {
            _ = cache.land(await provider.refresh(project, metrics: Set(project.card.metrics), previous: nil), for: project)
        }
        all = projects
        clock = { Date() }
        read = { call, projects, cache in await provider.ask(call, projects: projects, cache: cache) }
        dashboard = { id, project in
            let name = try await provider.dashboards(for: project).first { $0.id == id }?.name ?? ""
            return try await provider.dashboard(DashboardRef(id: id, name: name), for: project)
        }
    }

    func projects(_ question: Question) -> [Project] {
        let unlinked = Set(question.unlinked ?? [])
        return (question.project.map { name in all.filter { $0.name == name } } ?? all).map { project in
            var project = project
            // As the app unlinks: what the service counted (revenue) stops being counted.
            for link in project.links where unlinked.contains(link.connector.rawValue) { link.connector.connector?.unbound(&project) }
            project.links.removeAll { unlinked.contains($0.connector.rawValue) }
            return project
        }
    }

    func context(_ question: Question) -> String {
        AskContext.make(projects: projects(question), cache: cache, now: clock())
    }

    /// The question's attachments, as the app makes them when the person picks them.
    func attachments(_ question: Question) async throws -> [AskAttachment] {
        guard let project = projects(question).first else { return [] }
        var made: [AskAttachment] = []
        for item in question.attach ?? [] {
            let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
            switch (parts.first, parts.count == 2 ? parts[1] : nil) {
            case ("chart", let ids?):
                let ids = ids.split(separator: "/").compactMap { Int($0) }
                guard ids.count == 2 else { throw EvalError("chart attachments are chart:<dashboard>/<chart>") }
                let detail = try await dashboard(ids[0], project)
                guard let tile = detail.tiles.first(where: { $0.id == ids[1] }) else { throw EvalError("no chart \(ids[1]) on dashboard \(ids[0])") }
                // The demo draws its results at the wall clock, after the demo's own now.
                var result = detail.cachedResult(for: tile)
                if let read = result?.fetchedAt, read > clock() { result?.fetchedAt = clock() }
                made.append(.dashboardChart(tile, name: tile.name, result: result, project: project.id, now: clock()))
            case ("number", let id?):
                guard let metric = Metric(id: id), let snapshot = cache.snapshots[project.id],
                      let number = AskAttachment.cardNumber(metric, label: metric.title, text: Format.number(Int(snapshot[metric] ?? 0)), project: project, snapshot: snapshot)
                else { throw EvalError("no number \(id) on \(project.name)'s card") }
                made.append(number)
            default:
                throw EvalError("unknown attachment \(item)")
            }
        }
        return made
    }

    /// The question, then its follow-ups, each with the notes the answers before it kept and the photos sent before.
    func ask(_ question: Question, _ config: Config) async -> [Result] {
        let now = clock()
        var notes = (question.memory ?? []).map { MemoryNote(text: $0, created: now.addingTimeInterval(-86_400), fromChat: true) }
        var history = question.history ?? []
        var previous: AskThread?
        var photos: [UUID: [Data]] = [:]
        var results: [Result] = []
        for (index, (id, words, _)) in question.turns.enumerated() {
            var asked = question
            if index > 0 {
                asked.id = id
                asked.question = words
                (asked.attach, asked.photos, asked.offer) = (nil, nil, nil)
            }
            let turnId = UUID()
            let sent: [Data]
            do {
                sent = try (asked.photos ?? []).map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
            } catch {
                results.append(Result(id: asked.id, config: config.id, question: words, error: String(describing: error), steps: [], calls: 0, usage: Usage(), seconds: 0))
                break
            }
            photos[turnId] = sent.isEmpty ? nil : sent
            let (completed, thread) = await ask(asked, config, notes: &notes, history: history, previous: previous, photos: photos, turnId: turnId)
            results.append(completed)
            guard let thread, let answer = completed.answer else { break }
            history.append(AskHistoryTurn(question: words, answer: String(AskText.plain(answer.answer).prefix(2_000)), turnId: turnId, photoCount: sent.isEmpty ? nil : sent.count))
            previous = thread
        }
        return results
    }

    private func ask(
        _ question: Question, _ config: Config, notes: inout [MemoryNote], history: [AskHistoryTurn], previous: AskThread?, photos: [UUID: [Data]], turnId: UUID
    ) async -> (Result, AskThread?) {
        let projects = projects(question)
        let now = clock()
        let attached: [AskAttachment]
        do {
            attached = try await attachments(question)
        } catch {
            return (Result(id: question.id, config: config.id, question: question.question, error: String(describing: error), steps: [], calls: 0, usage: Usage(), seconds: 0), nil)
        }
        let counting = AskCounting(projects: projects)
        var thread = AskThread(
            api: config.api, model: config.id, question: question.question, context: context(question),
            memory: MemoryBook.context(notes, projects: projects, full: notes.count >= MemoryNote.limit, counting: counting),
            attached: AskAttachment.context(attached, projects: projects),
            attachedReviews: AskAttachment.reviewRefs(attached),
            history: history, previous: previous, tools: AskTools.offered(for: projects), locale: question.locale ?? "zh-Hans",
            timeZone: zone.identifier, access: AskAccess(projects: projects), counting: counting.stamp
        )
        let meter = Meter()
        let (read, cache, environment) = (read, cache, environment)
        let app = AppBox(projects: projects, cells: ToDos.list(projects: projects, connections: [], cache: cache, now: now),
                         scope: question.project == nil ? .all : .project, offer: question.offer)
        let engine = AskEngine(
            send: { _, request in
                let (url, headers) = try config.endpoint(environment)
                return events(config, url: url, headers: headers, body: config.body(request).wireData, meter: meter)
            },
            run: { call in
                if AppTools.handles(call.name) { return await app.run(call) }
                return await read(call, await app.projects, cache)
            },
            search: { query in try await parallelSearch(query, key: environment["PARALLEL_API_KEY"]) }
        )
        // By turn, as the app loads them: this question's and those of the turns its conversation kept.
        var sent: [Int: [Data]] = [:]
        for (index, turn) in (thread.history.map(\.turnId) + [turnId]).enumerated() {
            if let id = turn, let images = photos[id] { sent[index] = images }
        }
        let started = Date()
        var firstRead: Date?
        var firstWords: Date?
        var firstSentence: Date?
        var lastWasPeriod = false
        var answer: AskAnswer?
        var failure: String?
        // One retry, from the last finished step as the app does: connections drop now and then.
        for attempt in 1...2 {
            do {
                answer = try await engine.answer(&thread, photos: sent) { progress in
                    switch progress {
                    // Text before a call or the answer was not it.
                    case .calling:
                        firstWords = nil
                        firstSentence = nil
                        lastWasPeriod = false
                    case .result(let result):
                        if firstRead == nil, result.failure == nil, JSONValue.parse(result.output)?["error"] == nil { firstRead = Date() }
                    case .text(let part):
                        if firstWords == nil { firstWords = Date() }
                        if firstSentence == nil {
                            if part.contains(where: { "。！？!?\n".contains($0) }) || (lastWasPeriod && part.first?.isWhitespace == true)
                                || part.contains(/\.\s/) { firstSentence = Date() }
                            lastWasPeriod = part.last == "."
                        }
                    default: break
                    }
                }
                failure = nil
                break
            } catch {
                failure = String(describing: error)
                if error is AskModelError { break }
                if attempt == 1 { print("\(question.id) \(config.id): retrying after \(failure!)") }
            }
        }
        let usage = meter.total
        var book = MemoryBook(notes: notes)
        let scope = question.project == nil ? nil : projects.first?.id
        let changes = answer.flatMap { book.apply($0, projects: projects, scope: scope, question: question.question, now: now, counting: counting) } ?? []
        let scopes = changes.map { change in
            guard let id = change.note.projectId else { return "*" }
            return projects.first { $0.id == id }?.name ?? "unknown"
        }
        notes = book.notes
        let arranged = await app.report()
        func seconds(_ date: Date) -> Double { (date.timeIntervalSince(started) * 10).rounded() / 10 }
        return (Result(
            id: question.id, config: config.id, question: question.question, answer: answer, error: failure,
            availableCharts: Set(thread.charts.values).sorted(), memoryScopes: scopes.isEmpty ? nil : scopes,
            memory: changes.isEmpty ? nil : changes.map { "\($0.kind): \($0.note.text)" }, app: arranged.isEmpty ? nil : arranged, steps: thread.steps,
            calls: thread.calls, usage: usage, firstCall: meter.first, costUsd: config.cost(usage), seconds: seconds(Date()),
            firstWords: firstWords.map(seconds), firstRead: firstRead.map(seconds), firstSentence: firstSentence.map(seconds), retold: thread.retold
        ), thread)
    }
}

/// The app as a question finds it, for `app_read`, `app_change` and `app_offer`, as `AskStore` runs them: a change
/// stays for the rest of the question, and a button 问问 waits on is done or closed as the question says.
actor AppBox {
    private let start: AppState
    private var state: AppState
    private let outcome: String?
    private var offers: [String] = []

    init(projects: [Project], cells: [ToDo], scope: AppState.Scope, offer: String?) {
        start = AppState(settings: AppSettings(), projects: projects, toDos: ToDoLayout(), cells: cells, scope: scope)
        state = start
        outcome = offer
    }

    var projects: [Project] { state.projects }

    func run(_ call: AskToolCall) -> AskToolResult {
        guard call.name == AppTools.offer else { return AppActions.run(call, state: &state, fromTask: false).result }
        var offer: AppOffer
        switch AppOffer.step(call, projects: state.projects, fromTask: false) {
        case .refused(let result): return result
        case .offer(let found): offer = found
        }
        let title = call.title(in: state.projects)
        guard offer.waits else {
            offers.append("offer \(offer.kind.rawValue) \(offer.connector?.rawValue ?? offer.screen?.rawValue ?? ""): shown")
            return .offered(offer, title: title, project: nil, tools: [])
        }
        let before = Set(AskTools.offered(for: state.projects).map(\.name))
        offer.status = outcome == "done" ? .done : .closed
        var project: Project?
        if offer.status == .done, offer.kind == .connect, let connector = offer.connector, [.github, .linear].contains(connector),
           let index = state.projects.firstIndex(where: { $0.id == offer.projectId }) {
            let name = state.projects[index].name
            state.projects[index].links.append(SourceLink(connector: connector, connectionId: UUID(), resourceId: "eval-\(connector.rawValue)", name: name))
            project = state.projects[index]
        } else if offer.status == .done, offer.kind != .pro {
            offer.status = .closed
        }
        offers.append("offer \(offer.kind.rawValue) \(offer.connector?.rawValue ?? ""): \(offer.status.rawValue)")
        let added = offer.status == .done ? AskTools.offered(for: state.projects).map(\.name).filter { !before.contains($0) } : []
        return .offered(offer, title: title, project: project, tools: added)
    }

    /// Every field `app_change` left changed, then the offers.
    func report() -> [String] {
        let edits = AppActions.diff(from: start, to: state).flatMap { edit in
            let place = edit.projectId.flatMap { id in state.projects.first { $0.id == id }?.name }.map { "(\($0))" } ?? ""
            return edit.fields.map { "\(edit.part.rawValue)\(place).\($0.key): \($0.before.json) -> \($0.after.json)" }
        }
        return edits + offers
    }
}

@main
enum AskEvalCommand {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        var options: [String: String] = [:]
        for argument in CommandLine.arguments.dropFirst() {
            let parts = argument.drop { $0 == "-" }.split(separator: "=", maxSplits: 1).map(String.init)
            options[parts[0]] = parts.count == 2 ? parts[1] : ""
        }

        let questionsFile = options["questions"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "questions.json")
        let only = options["only"].map { Set($0.split(separator: ",").map(String.init)) }
        let folder = questionsFile.deletingLastPathComponent()
        let data = try Data(contentsOf: questionsFile)
        let inputs = try JSONDecoder().decode([Question].self, from: data)
        for (question, raw) in zip(inputs, JSONValue.parse(data)?.items ?? []) {
            let fields = JSONValue.parse(try JSONEncoder().encode(question))
            for key in ["checks", "followUpChecks"] where raw[key] != nil && raw[key] != .null && raw[key] != fields?[key] {
                throw EvalError("\(question.id): unknown or discarded field in \(key).")
            }
        }
        let questions = inputs.filter { only?.contains($0.id) ?? true }.map { question in
            var question = question
            question.photos = question.photos?.map { URL(fileURLWithPath: $0, relativeTo: folder).path }
            return question
        }

        try validate(questions, only: only)
        let out = options["out"].map { URL(fileURLWithPath: $0) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let file = options["replay"] {
            guard let out, options["live"] == nil else { throw EvalError("Replay needs --out=<dir> and cannot use --live.") }
            let data = try Data(contentsOf: URL(fileURLWithPath: file))
            let grades = try grade(data, questions: questions)
            try report(grades, in: out, encoder: encoder)
            return
        }

        // The demo projects take the process's time zone, set before anything reads it.
        setenv("TZ", options["zone"] ?? "Asia/Shanghai", 1)
        let zone = TimeZone.current
        let now = try Date(options["now"] ?? "2026-12-02T15:30:00+08:00", strategy: .iso8601)
        let eval = if let file = options["live"] {
            try await Eval(live: JSONDecoder().decode(LiveSetup.self, from: Data(contentsOf: URL(fileURLWithPath: file))), environment: environment, zone: zone)
        } else {
            Eval(environment: environment, zone: zone, now: now)
        }
        for question in questions where question.project.map({ name in !eval.all.contains { $0.name == name } }) ?? false {
            throw EvalError("\(question.id): no project named \(question.project!)")
        }
        if options["context"] != nil {
            for question in questions {
                let attached = try AskAttachment.context(await eval.attachments(question), projects: eval.projects(question))
                print("\(question.id): \(eval.context(question))\n\(attached.map { "\($0)\n" } ?? "")")
            }
            return
        }
        if let tool = options["tool"] {
            let parts = tool.split(separator: ":", maxSplits: 1).map(String.init)
            let call = AskToolCall(id: "tool", name: parts[0], arguments: parts.count == 2 ? JSONValue.parse(parts[1]) ?? .null : [:])
            for question in questions {
                print("\(question.id): \(await eval.read(call, eval.projects(question), eval.cache).output)\n")
            }
            return
        }

        let configs = try (options["configs"] ?? "openai/gpt-6.1-terra:low").split(separator: ",").map { spec in
            guard let config = Config(String(spec)) else { throw EvalError("Not a configuration: \(spec)") }
            _ = try config.endpoint(environment)
            return config
        }
        guard let out, !configs.isEmpty, Set(configs.map(\.id)).count == configs.count else {
            throw EvalError("Needs --out=<dir> and distinct configurations.")
        }
        let concurrency = max(1, Int(options["concurrency"] ?? "") ?? 4)

        let jobs = questions.flatMap { question in configs.map { (question, $0) } }
        var results: [Result] = []
        await withTaskGroup(of: [Result].self) { group in
            var next = 0
            func start() {
                guard next < jobs.count else { return }
                let (question, config) = jobs[next]
                next += 1
                group.addTask { await eval.ask(question, config) }
            }
            for _ in 0..<concurrency { start() }
            for await asked in group {
                results += asked
                for result in asked {
                    print("\(result.id) \(result.config): \(result.error ?? "\(result.calls) calls, \(result.steps.count) tools, \(result.seconds) s" + (result.retold == true ? ", asked again" : ""))")
                }
                start()
            }
        }
        results.sort { ($0.id, $0.config) < ($1.id, $1.config) }

        let grades = try grade(JSONEncoder().encode(results), questions: questions)
        let checked = Dictionary(uniqueKeysWithValues: grades.map { ([$0.id, $0.config], $0.failures) })
        for index in results.indices {
            let row = results[index]
            results[index].checkFailures = checked[[row.id, row.config]] ?? nil
        }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try encoder.encode(results).write(to: out.appending(path: "results.json"), options: .atomic)
        print(summary(results, configs: configs))
        print("Wrote \(out.appending(path: "results.json").path)")
        try report(grades, in: out, encoder: encoder)
    }

    /// Per configuration: answered, mean cost, median time and time to the answer's first words, mean model and tool
    /// calls, web searches, and how much of a follow-up's first call the provider read from its cache; then how its
    /// answers are laid out (`Shape`).
    static func summary(_ results: [Result], configs: [Config]) -> String {
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        var lines = ["", "| Configuration | Answered | Checks passed | Mean cost | Median time | First words | Model calls | Tool calls | Web searches | Follow-ups cached |", "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
        for config in configs {
            let mine = results.filter { $0.config == config.id }
            let checks = mine.compactMap(\.checkFailures)
            let costs = mine.compactMap(\.costUsd)
            let times = mine.map(\.seconds).sorted()
            let first = mine.compactMap(\.firstWords).sorted()
            let searches = mine.flatMap(\.steps).filter { $0.name == SnuffleTools.webSearch.name }.count
            let followUps = mine.filter { $0.id.contains(".") }.compactMap(\.firstCall)
            let read = followUps.reduce(0) { $0 + $1.cached }, sent = followUps.reduce(0) { $0 + $1.cached + $1.input + $1.written }
            lines.append([
                config.id,
                "\(mine.filter { $0.answer != nil }.count)/\(mine.count)",
                checks.isEmpty ? "–" : "\(checks.filter(\.isEmpty).count)/\(checks.count)",
                costs.isEmpty ? "–" : String(format: "$%.4f", mean(costs)),
                times.isEmpty ? "–" : "\(times[times.count / 2]) s",
                first.isEmpty ? "–" : "\(first[first.count / 2]) s",
                String(format: "%.1f", mean(mine.map { Double($0.calls) })),
                String(format: "%.1f", mean(mine.map { Double($0.steps.count) })),
                "\(searches)",
                sent == 0 ? "–" : "\(read * 100 / sent)%"
            ].joined(separator: " | ").wrapped)
        }
        lines += ["", (["Configuration"] + Shape.headers).joined(separator: " | ").wrapped, Array(repeating: "---", count: Shape.headers.count + 1).joined(separator: " | ").wrapped]
        for config in configs {
            lines.append(([config.id] + Shape.columns(results.filter { $0.config == config.id }.compactMap(\.answer))).joined(separator: " | ").wrapped)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

private extension String {
    var wrapped: String { "| \(self) |" }
}
