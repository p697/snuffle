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
    var locale: String?
    /// Notes the person asked 问问 to keep, all projects', sent as `<memory>`.
    var memory: [String]?
    /// What a good answer says, for grading. Not shown to the model.
    var truth: String
}

struct Result: Codable, Sendable {
    var id: String
    var config: String
    var question: String
    var answer: AskAnswer?
    var error: String?
    var steps: [AskThread.Step]
    var calls: Int
    var usage: Usage
    var costUsd: Double?
    var seconds: Double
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
    }

    func projects(_ question: Question) -> [Project] {
        question.project.map { name in all.filter { $0.name == name } } ?? all
    }

    func context(_ question: Question) -> String {
        AskContext.make(projects: projects(question), cache: cache, now: clock())
    }

    func ask(_ question: Question, _ config: Config) async -> Result {
        let projects = projects(question)
        let now = clock()
        let notes = (question.memory ?? []).map { MemoryNote(text: $0, created: now.addingTimeInterval(-86_400), fromChat: true) }
        let memory = Memory(book: MemoryBook(notes: notes), now: now)
        var thread = AskThread(
            api: config.api, model: config.id, question: question.question, context: context(question),
            memory: MemoryTools.context(notes, projects: projects),
            history: question.history ?? [], tools: AskTools.offered(for: projects), locale: question.locale ?? "zh-Hans", timeZone: zone.identifier
        )
        let meter = Meter()
        let (read, cache, environment) = (read, cache, environment)
        let engine = AskEngine(
            send: { _, request in
                let (url, headers) = try config.endpoint(environment)
                return events(config, url: url, headers: headers, body: config.body(request).wireData, meter: meter)
            },
            run: { call in
                guard MemoryTools.handles(call.name) else { return await read(call, projects, cache) }
                return await memory.run(call, projects: projects)
            },
            search: { query in try await parallelSearch(query, key: environment["PARALLEL_API_KEY"]) }
        )
        let started = Date()
        var answer: AskAnswer?
        var failure: String?
        // One retry, from the last finished step as the app does: connections drop now and then.
        for attempt in 1...2 {
            do {
                answer = try await engine.answer(&thread) { _ in }
                failure = nil
                break
            } catch {
                failure = String(describing: error)
                if error is AskModelError { break }
                if attempt == 1 { print("\(question.id) \(config.id): retrying after \(failure!)") }
            }
        }
        let usage = meter.total
        return Result(
            id: question.id, config: config.id, question: question.question, answer: answer, error: failure, steps: thread.steps,
            calls: thread.calls, usage: usage, costUsd: config.cost(usage), seconds: (Date().timeIntervalSince(started) * 10).rounded() / 10
        )
    }
}

/// The question's memory, as its tools change it.
actor Memory {
    var book: MemoryBook
    let now: Date

    init(book: MemoryBook, now: Date) {
        self.book = book
        self.now = now
    }

    func run(_ call: AskToolCall, projects: [Project]) -> AskToolResult {
        book.run(call, projects: projects, scope: nil, fromTask: false, now: now).result
    }
}

@main
enum AskEvalCommand {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        var options: [String: String] = [:]
        for argument in CommandLine.arguments.dropFirst() {
            let parts = argument.drop { $0 == "-" }.split(separator: "=", maxSplits: 1).map(String.init)
            options[parts[0]] = parts.count == 2 ? parts[1] : ""
        }

        let questionsFile = options["questions"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "questions.json")
        let only = options["only"].map { Set($0.split(separator: ",").map(String.init)) }
        let questions = try JSONDecoder().decode([Question].self, from: Data(contentsOf: questionsFile)).filter { only?.contains($0.id) ?? true }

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
            for question in questions { print("\(question.id): \(eval.context(question))\n") }
            return
        }
        if let tool = options["tool"] {
            let parts = tool.split(separator: ":", maxSplits: 1).map(String.init)
            let call = AskToolCall(id: "tool", name: parts[0], arguments: parts.count == 2 ? JSONValue.parse(parts[1]) ?? [:] : [:])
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
        guard let out = options["out"].map({ URL(fileURLWithPath: $0) }), !questions.isEmpty else {
            throw EvalError("Needs --out=<dir> and at least one question.")
        }
        let concurrency = max(1, Int(options["concurrency"] ?? "") ?? 4)

        let jobs = questions.flatMap { question in configs.map { (question, $0) } }
        var results: [Result] = []
        await withTaskGroup(of: Result.self) { group in
            var next = 0
            func start() {
                guard next < jobs.count else { return }
                let (question, config) = jobs[next]
                next += 1
                group.addTask { await eval.ask(question, config) }
            }
            for _ in 0..<concurrency { start() }
            for await result in group {
                results.append(result)
                print("\(result.id) \(result.config): \(result.error ?? "\(result.calls) calls, \(result.steps.count) tools, \(result.seconds) s")")
                start()
            }
        }
        results.sort { ($0.id, $0.config) < ($1.id, $1.config) }

        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(results).write(to: out.appending(path: "results.json"))
        print(summary(results, configs: configs))
        print("Wrote \(out.appending(path: "results.json").path)")
    }

    /// Per configuration: answered, mean cost, median time, mean model and tool calls, web searches.
    static func summary(_ results: [Result], configs: [Config]) -> String {
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        var lines = ["", "| Configuration | Answered | Mean cost | Median time | Model calls | Tool calls | Web searches |", "| --- | --- | --- | --- | --- | --- | --- |"]
        for config in configs {
            let mine = results.filter { $0.config == config.id }
            let costs = mine.compactMap(\.costUsd)
            let times = mine.map(\.seconds).sorted()
            let searches = mine.flatMap(\.steps).filter { $0.name == SnuffleTools.webSearch.name }.count
            lines.append([
                config.id,
                "\(mine.filter { $0.answer != nil }.count)/\(mine.count)",
                costs.isEmpty ? "–" : String(format: "$%.4f", mean(costs)),
                times.isEmpty ? "–" : "\(times[times.count / 2]) s",
                String(format: "%.1f", mean(mine.map { Double($0.calls) })),
                String(format: "%.1f", mean(mine.map { Double($0.steps.count) })),
                "\(searches)"
            ].joined(separator: " | ").wrapped)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

private extension String {
    var wrapped: String { "| \(self) |" }
}
