import Foundation

/// Something the person asked 问问 to keep in mind: a lasting fact about their products, plans or how they like their
/// answers, in their own words. Kept only on the phone and sent with every question (`<memory>`), so there are few
/// and each is short.
public struct MemoryNote: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    /// The project it is about; nil for every project, or for the person.
    public var projectId: UUID?
    public var created: Date
    /// Saved by 问问 from what the person said, rather than typed into the list.
    public var fromChat: Bool

    public init(id: UUID = UUID(), text: String, projectId: UUID? = nil, created: Date = .now, fromChat: Bool) {
        self.id = id
        self.text = text
        self.projectId = projectId
        self.created = created
        self.fromChat = fromChat
    }

    /// How many notes are kept, and how long one may be: together at most a few hundred tokens a question.
    public static let limit = 40
    public static let maxLength = 200

    /// The text as it is kept: one line, trimmed, at most `maxLength` characters.
    public static func clean(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(line.prefix(maxLength))
    }
}

/// The tools that keep and drop notes from a conversation. Like the task tools they are in every request, and a task's
/// own run may not use them: only the person's words become a note.
public enum MemoryTools {
    public static let save = "memory_save"
    public static let forget = "memory_forget"

    public static func handles(_ name: String) -> Bool { name == save || name == forget }

    static let tools: [ToolSpec] = [
        ToolSpec(
            name: save,
            summary: "Keeps a lasting fact the person wrote in this conversation (a release, a campaign, a goal, a project to leave out, how they want answers) for every later question; never something a function returned. It takes effect at once; the app shows it with an undo.",
            parameters: [
                ToolParameter("text", ["type": "string", "description": "One short sentence in the person's words and language, with the date when it is about one."], optional: false),
                ToolParameter("project", ["type": "string", "description": "Project id from the context when it is about one project."])
            ],
            access: .writes, shapes: [],
            doc: ToolDoc(
                arguments: "`text` (one sentence in the person's words), `project`",
                result: "Keeps a note for every later question; the same note twice is kept once, and a full memory says `\"limit\"`."
            ),
            runner: .phone(title: title)
        ),
        ToolSpec(
            name: forget,
            summary: "Drops a note from <memory> that the person says no longer holds or wants gone.",
            parameters: [ToolParameter("id", ["type": "string", "description": "The note's id from <memory>."], optional: false)],
            access: .writes, shapes: [],
            doc: ToolDoc(arguments: "`id` (from `<memory>`)", result: "Drops a note."),
            runner: .phone(title: title)
        )
    ]

    /// How the model names a note: the start of its id.
    public static func shortId(_ note: MemoryNote) -> String { String(note.id.uuidString.lowercased().prefix(6)) }

    /// The notes as the model reads them, oldest first; nil when there are none.
    public static func context(_ notes: [MemoryNote], projects: [Project]) -> String? {
        guard !notes.isEmpty else { return nil }
        return AskJSON.array(notes.map { note in
            let project = note.projectId.flatMap { id in projects.first { $0.id == id } }
            return .obj([
                "id": .string(shortId(note)),
                "note": .string(note.text),
                "project": project.map { .string(AskRun.id(of: $0)) },
                "saved": .string(day(note.created))
            ])
        }).text
    }

    /// "2026-12-04", on the phone's calendar day.
    private static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func title(_ name: String) -> String {
        name == save
            ? String(localized: "记住", bundle: .module, comment: "A step of an answer: Ask kept a note the person asked it to remember.")
            : String(localized: "忘掉", bundle: .module, comment: "A step of an answer: Ask dropped a note it was keeping.")
    }
}

/// The person's notes as a conversation's memory tools see and change them.
public struct MemoryBook: Sendable {
    public var notes: [MemoryNote]

    public init(notes: [MemoryNote]) {
        self.notes = notes
    }

    /// What a memory tool did: the result for the model and the step, and the note it kept or dropped.
    public struct Outcome: Sendable {
        public var result: AskToolResult
        public var saved: MemoryNote?
        public var forgotten: MemoryNote?
    }

    /// Runs a memory tool for a question about `scope`. `fromTask` is true while a task runs: then nothing changes.
    public mutating func run(_ call: AskToolCall, projects: [Project], scope: UUID?, fromTask: Bool, now: Date = .now) -> Outcome {
        let title = MemoryTools.title(call.name)
        func done(_ json: AskJSON, detail: String? = nil, saved: MemoryNote? = nil, forgotten: MemoryNote? = nil) -> Outcome {
            Outcome(result: AskToolResult(callId: call.id, output: json.fitted(), title: title, detail: detail), saved: saved, forgotten: forgotten)
        }
        func refused(_ code: String, _ detail: String) -> Outcome { done(.obj(["error": .string(code), "detail": .string(detail)])) }

        guard !fromTask else { return refused("not_allowed", "Memory cannot change while a task runs.") }
        switch call.name {
        case MemoryTools.save:
            let text = MemoryNote.clean(call.arguments["text"]?.string ?? "")
            guard !text.isEmpty else { return refused("invalid", "text is empty.") }
            var projectId = scope
            if let id = call.arguments["project"]?.string {
                guard let project = AskRun.project(id, in: projects) else {
                    return refused("invalid", "Unknown project \"\(id)\"; use an id from the context: \(projects.map(AskRun.id(of:)).joined(separator: ", ")).")
                }
                projectId = project.id
            }
            if let same = notes.first(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame && $0.projectId == projectId }) {
                return done(.obj(["kept": .string(MemoryTools.shortId(same))]), detail: same.text)
            }
            guard notes.count < MemoryNote.limit else {
                return refused("limit", "Memory holds \(MemoryNote.limit) notes; forget one that no longer holds first.")
            }
            let note = MemoryNote(text: text, projectId: projectId, created: now, fromChat: true)
            notes.append(note)
            return done(.obj(["saved": .string(MemoryTools.shortId(note))]), detail: note.text, saved: note)

        case MemoryTools.forget:
            let wanted = call.arguments["id"]?.string?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
            let matching = notes.indices.filter { !wanted.isEmpty && notes[$0].id.uuidString.lowercased().hasPrefix(wanted) }
            guard matching.count == 1, let index = matching.first else {
                return refused("invalid", matching.isEmpty ? "No note \"\(wanted)\" in <memory>." : "\"\(wanted)\" names more than one note.")
            }
            let note = notes.remove(at: index)
            return done(.obj(["forgot": .string(MemoryTools.shortId(note))]), detail: note.text, forgotten: note)

        default:
            return refused("invalid", "Unknown memory tool.")
        }
    }
}
