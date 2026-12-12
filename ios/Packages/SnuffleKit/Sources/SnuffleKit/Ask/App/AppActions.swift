import Foundation

// The app as something to arrange: one table of what the person can set (how it looks, 总览, each project's card and
// details, how a project counts), read and written the same way by 问问's app tools (`AppTools`) and by the change log
// (改动记录), which keeps every change, by the person or by 问问, field by field, and takes any field back.

/// A part of the app the table covers.
public enum AppPart: String, Codable, CaseIterable, Sendable {
    /// How the app looks and behaves: theme, highlight colour, haptics, sound, refreshing on open, failures it keeps
    /// quiet about.
    case appearance
    /// 总览: the cards' order, and 待你处理.
    case home
    /// A project's card on 总览.
    case card
    /// A project's name, colour, whether a refresh reads it, and its dashboard chips.
    case project
    /// How a project counts. In the log only: 问问 changes it with `counting_update`, after the person's yes.
    case counting

    /// Whether it belongs to one project.
    public var isProject: Bool { self == .card || self == .project || self == .counting }

    /// The parts `app_change` takes.
    public static let changeable: [AppPart] = [.appearance, .home, .card, .project]
}

/// The app as the table reads and writes it. The app builds it from what it keeps and saves what comes back.
public struct AppState: Sendable {
    /// A question about a project can arrange only that project. An all-project question
    /// can also change global switches, but replacing a list requires the whole workspace.
    public enum Scope: Equatable, Sendable { case project, limited, all }
    public let scope: Scope
    public var settings: AppSettings
    /// The projects, in 总览's order.
    public var projects: [Project]
    /// Where 待你处理 sits and what it holds.
    public var toDos: ToDoLayout
    /// Every cell 待你处理 could hold (`ToDos.list`), in standard order.
    public var cells: [ToDo]
    /// Each project's dashboard chips as its page shows them, by project.
    public var shelves: [UUID: [DashboardRef]]
    /// A number's name as the person reads it on a project's card.
    public var title: @Sendable (Metric, Project) -> String

    public init(
        settings: AppSettings, projects: [Project], toDos: ToDoLayout, cells: [ToDo] = [], shelves: [UUID: [DashboardRef]] = [:],
        scope: Scope = .all,
        title: @escaping @Sendable (Metric, Project) -> String = { metric, _ in metric.title }
    ) {
        self.scope = scope
        self.settings = settings
        self.projects = projects
        self.toDos = toDos
        self.cells = cells
        self.shelves = shelves
        self.title = title
    }

    public func project(_ id: UUID?) -> Project? {
        id.flatMap { id in projects.first { $0.id == id } }
    }
}

/// One change to a part of the app, field by field: what each field was and became, as the table writes them, so it
/// can be shown and taken back.
public struct AppEdit: Codable, Hashable, Sendable {
    public struct Field: Codable, Hashable, Sendable {
        public var key: String
        public var before: JSONValue
        public var after: JSONValue

        public init(key: String, before: JSONValue, after: JSONValue) {
            self.key = key
            self.before = before
            self.after = after
        }
    }

    public var part: AppPart
    public var projectId: UUID?
    public var fields: [Field]

    public init(part: AppPart, projectId: UUID? = nil, fields: [Field]) {
        self.part = part
        self.projectId = projectId
        self.fields = fields
    }

    /// The same field changed again: from what this edit started with to where `later` left it. Fields back where
    /// they started drop out.
    public func merged(with later: AppEdit) -> AppEdit {
        var fields = fields
        for field in later.fields {
            if let index = fields.firstIndex(where: { $0.key == field.key }) {
                fields[index].after = field.after
            } else {
                fields.append(field)
            }
        }
        return AppEdit(part: part, projectId: projectId, fields: fields.filter { $0.before != $0.after })
    }
}

/// One field of the table: what it is called, what the model is told about it, and how it is read and written.
struct AppField: Sendable {
    let part: AppPart
    let key: String
    /// For the model: what it takes.
    let help: String
    let read: @Sendable (AppState, Project?) -> JSONValue
    /// Puts `value` in place in the project at the index (for a project's part) or the app; throws what to fix.
    let write: @Sendable (inout AppState, Int?, JSONValue) throws(ToolInvalid) -> Void
}

/// The table: every field of every part, and what reads, changes, compares and takes back through it.
public enum AppActions {
    static let fields: [AppField] = appearance + home + card + project + [counting]
    static let homeSwitches: Set<String> = ["todo_hidden", "todo_folds_when_clear"]

    static func fields(of part: AppPart) -> [AppField] { fields.filter { $0.part == part } }

    static func field(_ part: AppPart, _ key: String) -> AppField? { fields.first { $0.part == part && $0.key == key } }

    /// The keys of a part, in table order.
    public static func keys(of part: AppPart) -> [String] { fields(of: part).map(\.key) }

    // MARK: Reading

    /// A field's value now; nil when its project is gone.
    public static func value(_ part: AppPart, _ key: String, projectId: UUID?, in state: AppState) -> JSONValue? {
        guard let field = field(part, key) else { return nil }
        if part.isProject {
            guard let project = state.project(projectId) else { return nil }
            return field.read(state, project)
        }
        return field.read(state, nil)
    }

    /// Every field of a part, read.
    static func values(_ part: AppPart, project: Project?, in state: AppState) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: fields(of: part).map { ($0.key, $0.read(state, project)) })
    }

    // MARK: Changing

    /// Sets `values` on a part (of `projectId`'s project for a project's part), all or nothing: an unknown field or a
    /// value it does not take changes nothing and says what to fix. Returns what changed, empty when every value was
    /// already so.
    @discardableResult
    public static func change(_ part: AppPart, projectId: UUID?, set values: [String: JSONValue], in state: inout AppState) throws(ToolInvalid) -> AppEdit {
        guard AppPart.changeable.contains(part) else {
            throw ToolInvalid(detail: "\(part.rawValue) cannot be changed here; counting changes with counting_update.")
        }
        guard part.isProject || state.scope != .project else {
            throw ToolInvalid(detail: "Appearance and home require an all-project conversation.")
        }
        if part == .home, state.scope == .limited, !Set(values.keys).isSubset(of: homeSwitches) {
            throw ToolInvalid(detail: "Only todo_hidden and todo_folds_when_clear are available without access to every project.")
        }
        let index = projectId.flatMap { id in state.projects.firstIndex { $0.id == id } }
        if part.isProject, index == nil { throw ToolInvalid(detail: "Say which project.") }
        let known = fields(of: part)
        if let unknown = values.keys.sorted().first(where: { key in !known.contains { $0.key == key } }) {
            throw ToolInvalid(detail: "\(part.rawValue) has no field \"\(unknown)\". Fields: \(known.map(\.key).joined(separator: ", ")).")
        }
        guard !values.isEmpty else { throw ToolInvalid(detail: "set is empty; give the fields to change.") }
        let before = state
        var next = state
        for field in known where values[field.key] != nil {
            try field.write(&next, index, values[field.key]!)
        }
        let edit = diff(part, projectId: projectId, from: before, to: next)
        state = next
        return edit
    }

    /// The fields of `part` that differ between two states.
    static func diff(_ part: AppPart, projectId: UUID?, from before: AppState, to after: AppState) -> AppEdit {
        let old = part.isProject ? before.project(projectId) : nil
        let new = part.isProject ? after.project(projectId) : nil
        let changed = fields(of: part).compactMap { field -> AppEdit.Field? in
            if part == .home, before.scope == .limited, !homeSwitches.contains(field.key) { return nil }
            let was = field.read(before, old)
            let now = field.read(after, new)
            return was == now ? nil : AppEdit.Field(key: field.key, before: was, after: now)
        }
        return AppEdit(part: part, projectId: projectId, fields: changed)
    }

    /// Everything that differs between two states, part by part and project by project: what the person changed in a
    /// screen, for the change log. Projects added or removed are not edits of a part.
    public static func diff(from before: AppState, to after: AppState) -> [AppEdit] {
        // A project added or deleted moves 总览 with it; that is not an arrangement to keep or take back.
        let same = Set(before.projects.map(\.id)) == Set(after.projects.map(\.id))
        var edits = (same ? [AppPart.appearance, .home] : [.appearance]).map { diff($0, projectId: nil, from: before, to: after) }
        for project in after.projects where before.project(project.id) != nil {
            edits += [AppPart.card, .project, .counting].map { diff($0, projectId: project.id, from: before, to: after) }
        }
        return edits.filter { !$0.fields.isEmpty }
    }

    /// Takes back `keys` of an edit (every field when nil): each goes back to what it was, unless it changed again
    /// since, which is left as it is. Returns the keys taken back.
    @discardableResult
    public static func undo(_ edit: AppEdit, keys: Set<String>? = nil, in state: inout AppState) -> [String] {
        let index = edit.projectId.flatMap { id in state.projects.firstIndex { $0.id == id } }
        if edit.part.isProject, index == nil { return [] }
        var undone: [String] = []
        for change in edit.fields where keys?.contains(change.key) ?? true {
            guard let field = field(edit.part, change.key),
                  field.read(state, index.map { state.projects[$0] }) == change.after else { continue }
            var next = state
            do {
                try field.write(&next, index, change.before)
            } catch {
                continue
            }
            state = next
            undone.append(change.key)
        }
        return undone
    }

    /// Whether `key` of an edit can still be taken back: it is as the edit left it.
    public static func canUndo(_ edit: AppEdit, key: String, in state: AppState) -> Bool {
        guard let change = edit.fields.first(where: { $0.key == key }) else { return false }
        return value(edit.part, key, projectId: edit.projectId, in: state) == change.after
    }
}

// MARK: The fields

extension AppActions {
    static func invalid(_ key: String, _ detail: String) -> ToolInvalid { ToolInvalid(detail: "\(key): \(detail)") }

    static func bool(_ key: String, _ value: JSONValue) throws(ToolInvalid) -> Bool {
        guard case .bool(let on) = value else { throw invalid(key, "true or false.") }
        return on
    }

    static func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ value: JSONValue, _ type: T.Type) throws(ToolInvalid) -> T where T.RawValue == String {
        guard let raw = value.text, let found = T(rawValue: raw) else {
            throw invalid(key, "one of \(T.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return found
    }

    static func strings(_ key: String, _ value: JSONValue) throws(ToolInvalid) -> [String] {
        guard let items = value.items else { throw invalid(key, "a list.") }
        var strings: [String] = []
        for item in items {
            guard let text = item.text ?? item.int.map(String.init) else { throw invalid(key, "a list of ids.") }
            strings.append(text)
        }
        return strings
    }

    /// Names by id: a name, or "" or null for the standard one.
    static func names(_ key: String, _ value: JSONValue, into names: [String: String]) throws(ToolInvalid) -> [String: String] {
        guard let fields = value.fields else { throw invalid(key, "an object of id to name.") }
        var names = names
        for (id, name) in fields {
            switch name {
            case .null: names[id] = nil
            case .string(let text):
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.count <= 24 else { throw invalid(key, "a name is at most 24 characters.") }
                names[id] = text.isEmpty ? nil : text
            default: throw invalid(key, "an object of id to name.")
            }
        }
        return names
    }

    static func setting(_ key: String, _ help: String, _ path: WritableKeyPath<AppSettings, Bool> & Sendable) -> AppField {
        AppField(part: .appearance, key: key, help: help, read: { state, _ in .bool(state.settings[keyPath: path]) }) { state, _, value throws(ToolInvalid) in
            state.settings[keyPath: path] = try bool(key, value)
        }
    }

    static let appearance: [AppField] = [
        AppField(part: .appearance, key: "theme", help: "system, light or dark", read: { state, _ in .string(state.settings.theme.rawValue) }) { state, _, value throws(ToolInvalid) in
            state.settings.theme = try choice("theme", value, AppSettings.Theme.self)
        },
        AppField(part: .appearance, key: "accent", help: "the highlight colour: lemon (yellow), mint (green), peach (orange) or lilac (purple)", read: { state, _ in .string(state.settings.accent.rawValue) }) { state, _, value throws(ToolInvalid) in
            state.settings.accent = try choice("accent", value, AppSettings.Accent.self)
        },
        setting("haptics", "true or false: taps and refreshes buzz", \.haptics),
        setting("sound", "true or false: a refresh plays a sound", \.sound),
        setting("refresh_on_open", "true or false: opening the app refreshes", \.refreshOnOpen),
        AppField(
            part: .appearance, key: "quiet_sources",
            help: "services whose failures the app does not point out (their numbers are still marked), by id as notConnected names them",
            read: { state, _ in .array(Connectors.ordered(state.settings.mutedSources).map { .string($0.rawValue) }) }
        ) { state, _, value throws(ToolInvalid) in
            var muted = Set<ConnectorID>()
            for id in try strings("quiet_sources", value) {
                guard let connector = AppTools.connector(id) else { throw invalid("quiet_sources", "unknown service \"\(id)\".") }
                muted.insert(connector)
            }
            state.settings.mutedSources = muted
        }
    ]

    /// What the order names 待你处理 by among the projects' ids.
    static let toDoId = "todo"

    static let home: [AppField] = [
        AppField(
            part: .home, key: "order",
            help: "总览's cards top to bottom: every project id once, and \"todo\" for 待你处理", // l10n-ignore
            read: { state, _ in
                var ids = state.projects.map { JSONValue.string(AskContext.id($0)) }
                ids.insert(.string(toDoId), at: state.toDos.index(among: ids.count))
                return .array(ids)
            }
        ) { state, _, value throws(ToolInvalid) in
            let ids = try strings("order", value).map(AskRun.normalized)
            let projects = Dictionary(grouping: state.projects, by: AskContext.id)
            var ordered: [Project] = []
            var seen = Set<String>()
            for id in ids where id != toDoId {
                guard let matching = projects[id], matching.count == 1, let project = matching.first else {
                    throw invalid("order", "use the project ids from app_read once each.")
                }
                guard seen.insert(id).inserted else { throw invalid("order", "\(id) is there twice.") }
                ordered.append(project)
            }
            guard ordered.count == state.projects.count else { throw invalid("order", "list every project once.") }
            state.projects = ordered
            if let slot = ids.firstIndex(of: toDoId) { state.toDos.place(at: slot, among: ordered.count) }
        },
        AppField(part: .home, key: "todo_hidden", help: "true or false: 待你处理 is taken off 总览", read: { state, _ in .bool(state.toDos.hidden) }) { state, _, value throws(ToolInvalid) in // l10n-ignore
            state.toDos.hidden = try bool("todo_hidden", value)
        },
        AppField(part: .home, key: "todo_folds_when_clear", help: "true or false: 待你处理 leaves 总览 while nothing waits", read: { state, _ in .bool(state.toDos.foldsWhenClear) }) { state, _, value throws(ToolInvalid) in // l10n-ignore
            state.toDos.foldsWhenClear = try bool("todo_folds_when_clear", value)
        },
        AppField(
            part: .home, key: "todo_cells",
            help: "the cells on 待你处理, in order, by id from app_read; the rest are taken off", // l10n-ignore
            read: { state, _ in
                let shown = state.toDos.arrange(state.cells).card
                return .array(shown.map { .string($0.id) })
            }
        ) { state, _, value throws(ToolInvalid) in
            let ids = try strings("todo_cells", value)
            let selected = Set(ids)
            guard selected.count == ids.count, selected.isSubset(of: Set(state.cells.map(\.id))) else {
                throw invalid("todo_cells", "use each selected cell id from app_read once.")
            }
            var shown = state.toDos.shown
            for cell in state.cells { shown[cell.id] = selected.contains(cell.id) }
            state.toDos.shown = shown
            state.toDos.order = ids
        },
        AppField(part: .home, key: "todo_names", help: "names for cells by id; \"\" goes back to the standard name", read: { state, _ in
            .object(state.toDos.names.mapValues(JSONValue.string))
        }) { state, _, value throws(ToolInvalid) in
            state.toDos.names = try names("todo_names", value, into: state.toDos.names)
        }
    ]

    // MARK: A project's card

    static func cardField(_ key: String, _ help: String, read: @escaping @Sendable (CardLayout) -> JSONValue, write: @escaping @Sendable (inout CardLayout, Project, JSONValue) throws(ToolInvalid) -> Void) -> AppField {
        AppField(part: .card, key: key, help: help, read: { _, project in project.map { read($0.card) } ?? .null }) { state, index, value throws(ToolInvalid) in
            guard let index else { return }
            let project = state.projects[index]
            var card = project.card
            try write(&card, project, value)
            state.projects[index].card = card
        }
    }

    /// A number the card can show in `project`, by id.
    static func metric(_ key: String, _ id: String, in project: Project) throws(ToolInvalid) -> Metric {
        guard let metric = Metric(id: id), metric.isAvailable(in: project) else {
            throw invalid(key, "\"\(id)\" is not a number this project's card can show; app_read part card lists them.")
        }
        return metric
    }

    static func metrics(_ key: String, _ value: JSONValue, in project: Project) throws(ToolInvalid) -> [Metric] {
        var metrics: [Metric] = []
        for id in try strings(key, value) { metrics.append(try metric(key, id, in: project)) }
        return metrics
    }

    static func ids(_ metrics: [Metric]) -> JSONValue { .array(metrics.map { .string($0.id) }) }

    static let card: [AppField] = [
        cardField("big", "the card's big numbers, 1 or 2 metric ids", read: { ids($0.big) }) { card, project, value throws(ToolInvalid) in
            let big = try metrics("big", value, in: project)
            guard (1...CardLayout.maxBig).contains(big.count), Set(big).count == big.count else { throw invalid("big", "1 or 2 different numbers.") }
            let rows = card.rows.map { $0.filter { !big.contains($0) } }
            card = CardLayout(big: big, rows: rows, trend: card.trend, split: card.split, perSurface: card.perSurface, names: card.names)
        },
        cardField("rows", "the smaller numbers under them: up to 2 rows of 1 to 3 metric ids ([] for none)", read: { .array($0.rows.map(ids)) }) { card, project, value throws(ToolInvalid) in
            guard let items = value.items else { throw invalid("rows", "a list of rows, each a list of ids.") }
            guard items.count <= CardLayout.maxRows else { throw invalid("rows", "at most \(CardLayout.maxRows) rows.") }
            var rows: [[Metric]] = []
            for item in items {
                let row = try metrics("rows", item, in: project)
                guard (1...CardLayout.perRow).contains(row.count) else { throw invalid("rows", "each row holds 1 to \(CardLayout.perRow) numbers.") }
                rows.append(row)
            }
            let all = rows.flatMap(\.self)
            guard Set(all).count == all.count else { throw invalid("rows", "a number appears once.") }
            let big = card.big.filter { !all.contains($0) }
            guard !big.isEmpty else { throw invalid("rows", "the big number cannot also be in a row; change big too.") }
            card = CardLayout(big: big, rows: rows, trend: card.trend, split: card.split, perSurface: card.perSurface, names: card.names)
        },
        cardField("trend", "true or false: bars of the last 14 days' active people beside the big number (PostHog only)", read: { .bool($0.trend) }) { card, _, value throws(ToolInvalid) in
            card.trend = try bool("trend", value)
        },
        cardField("split", "true or false: a row per surface (iOS, Android, web…) when two or more were used (PostHog only)", read: { .bool($0.split) }) { card, _, value throws(ToolInvalid) in
            card.split = try bool("split", value)
        },
        cardField("per_surface", "what each surface's row shows: active_today, active_week or active_month", read: { .string($0.perSurface.id) }) { card, _, value throws(ToolInvalid) in
            guard let id = value.text, let metric = CardLayout.perSurfaceChoices.first(where: { $0.id == id }) else {
                throw invalid("per_surface", "active_today, active_week or active_month.")
            }
            card.perSurface = metric
        },
        cardField("names", "names for the card's numbers by metric id; \"\" goes back to the standard name", read: { .object($0.names.mapValues(JSONValue.string)) }) { card, _, value throws(ToolInvalid) in
            card.names = try names("names", value, into: card.names)
        }
    ]

    // MARK: A project

    static func projectField(_ key: String, _ help: String, read: @escaping @Sendable (Project, AppState) -> JSONValue, write: @escaping @Sendable (inout Project, AppState, JSONValue) throws(ToolInvalid) -> Void) -> AppField {
        AppField(part: .project, key: key, help: help, read: { state, project in project.map { read($0, state) } ?? .null }) { state, index, value throws(ToolInvalid) in
            guard let index else { return }
            var project = state.projects[index]
            try write(&project, state, value)
            state.projects[index] = project
        }
    }

    static func boards(_ refs: [DashboardRef]) -> JSONValue {
        .array(refs.map { ["id": .number(Double($0.id)), "name": .string($0.name)] })
    }

    static let project: [AppField] = [
        projectField("name", "the project's name, 1 to 40 characters", read: { project, _ in .string(project.name) }) { project, _, value throws(ToolInvalid) in
            guard let name = value.text?.trimmingCharacters(in: .whitespacesAndNewlines), (1...40).contains(name.count) else {
                throw invalid("name", "1 to 40 characters.")
            }
            project.name = name
        },
        projectField("tint", "its badge colour: ink, coral, cocoa, ocean, moss or plum", read: { project, _ in .string(project.tint.rawValue) }) { project, _, value throws(ToolInvalid) in
            project.tint = try choice("tint", value, ProjectTint.self)
        },
        projectField("refresh", "true or false: the refresh button reads it", read: { project, _ in .bool(project.includeInRefresh) }) { project, _, value throws(ToolInvalid) in
            project.includeInRefresh = try bool("refresh", value)
        },
        projectField(
            "dashboards",
            "the PostHog dashboards on its page as chips, in order: ids already there, or {id, name} from the dashboards tool",
            read: { project, _ in project.boards.map(boards) ?? .null }
        ) { project, state, value throws(ToolInvalid) in
            guard project.posthog != nil else { throw invalid("dashboards", "the project has no PostHog.") }
            if value == .null {
                project.boards = nil
                return
            }
            guard let items = value.items else { throw invalid("dashboards", "a list of dashboard ids or {id, name}.") }
            let known = (state.shelves[project.id] ?? []) + (project.boards ?? [])
            var refs: [DashboardRef] = []
            for item in items {
                let id = item.int ?? item["id"]?.int
                guard let id else { throw invalid("dashboards", "a list of dashboard ids or {id, name}.") }
                guard let name = item["name"]?.string ?? known.first(where: { $0.id == id })?.name else {
                    throw invalid("dashboards", "dashboard \(id) is not on the page yet; give it as {id, name} from the dashboards tool.")
                }
                guard !refs.contains(where: { $0.id == id }) else { continue }
                refs.append(DashboardRef(id: id, name: name))
            }
            project.boards = refs
        }
    ]

    /// How the project counts, whole: in the log only.
    static let counting = AppField(part: .counting, key: "counting", help: "", read: { _, project in
        guard let project, let data = try? JSONEncoder().encode(project.metrics) else { return .null }
        return JSONValue.parse(data) ?? .null
    }) { state, index, value throws(ToolInvalid) in
        guard let index, let settings = try? JSONDecoder().decode(MetricSettings.self, from: value.wireData) else {
            throw ToolInvalid(detail: "counting: not a counting.")
        }
        state.projects[index].metrics = settings
    }

    /// A counting as the log keeps it.
    public static func counting(_ value: JSONValue) -> MetricSettings? {
        try? JSONDecoder().decode(MetricSettings.self, from: value.wireData)
    }
}
