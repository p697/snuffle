import Foundation
import Testing
@testable import SnuffleKit

@Suite("App actions")
struct AppActionsTests {
    static let ferry = AskToolsTests.project()
    static let atlas = AskToolsTests.project(name: "Atlas", id: UUID(uuidString: "5F2C9A1E-0000-4000-8000-000000000002")!)

    static func state(_ projects: [Project] = [ferry, atlas]) -> AppState {
        AppState(settings: AppSettings(), projects: projects, toDos: ToDoLayout())
    }

    static func call(_ name: String, _ arguments: [String: JSONValue]) -> AskToolCall {
        AskToolCall(id: "c1", name: name, arguments: .object(arguments))
    }

    static func output(_ run: AppRun) throws -> [String: Any] { try AskToolsTests.object(run.result.output) }

    // MARK: Changing

    @Test func changesAFieldAndSaysWhatItWas() throws {
        var state = Self.state()
        let edit = try AppActions.change(.appearance, projectId: nil, set: ["accent": "mint", "haptics": false], in: &state)
        #expect(state.settings.accent == .mint && !state.settings.haptics)
        #expect(edit.fields == [
            AppEdit.Field(key: "accent", before: "lemon", after: "mint"),
            AppEdit.Field(key: "haptics", before: true, after: false)
        ], "in table order")
    }

    @Test func changesAllOrNothing() {
        var state = Self.state()
        #expect(throws: ToolInvalid.self) { try AppActions.change(.appearance, projectId: nil, set: ["accent": "mint", "theme": "sepia"], in: &state) }
        #expect(state.settings.accent == .lemon, "a value it does not take changes nothing")
        #expect(throws: ToolInvalid.self) { try AppActions.change(.appearance, projectId: nil, set: ["font": "big"], in: &state) }
        #expect(throws: ToolInvalid.self) { try AppActions.change(.counting, projectId: Self.ferry.id, set: ["counting": .null], in: &state) }
        #expect(throws: ToolInvalid.self) { try AppActions.change(.card, projectId: nil, set: ["trend": false], in: &state) }
    }

    @Test func aCardKeepsItsBigNumberOutOfItsRows() throws {
        var state = Self.state()
        #expect(Self.ferry.card.big == [.totalUsers])
        // The big number moves down into a row only with a new big number.
        #expect(throws: ToolInvalid.self) {
            try AppActions.change(.card, projectId: Self.ferry.id, set: ["rows": [["total_users", "active_today"]]], in: &state)
        }
        let edit = try AppActions.change(.card, projectId: Self.ferry.id, set: ["big": ["active_today"], "rows": [["total_users", "new_week"]]], in: &state)
        #expect(state.projects[0].card.big == [.activeToday])
        #expect(state.projects[0].card.rows == [[.totalUsers, .newWeek]])
        #expect(edit.fields.map(\.key) == ["big", "rows"])
        #expect(throws: ToolInvalid.self, "revenue needs a revenue source") {
            try AppActions.change(.card, projectId: Self.ferry.id, set: ["big": ["revenue"]], in: &state)
        }
        #expect(throws: ToolInvalid.self) {
            try AppActions.change(.card, projectId: Self.ferry.id, set: ["rows": [["active_week", "active_month", "new_week", "online"]]], in: &state)
        }
    }

    @Test func ordersHomeWithToDosAmongTheProjects() throws {
        var state = Self.state()
        let ferry = AskContext.id(Self.ferry)
        let atlas = AskContext.id(Self.atlas)
        #expect(AppActions.value(.home, "order", projectId: nil, in: state) == .array([.string("todo"), .string(ferry), .string(atlas)]))
        try AppActions.change(.home, projectId: nil, set: ["order": [.string(atlas), .string(ferry), "todo"]], in: &state)
        #expect(state.projects.map(\.id) == [Self.atlas.id, Self.ferry.id])
        #expect(AppActions.value(.home, "order", projectId: nil, in: state) == .array([.string(atlas), .string(ferry), .string("todo")]))
        #expect(throws: ToolInvalid.self, "every project once") {
            try AppActions.change(.home, projectId: nil, set: ["order": [.string(atlas)]], in: &state)
        }
    }

    @Test func aProjectsDashboardChipsNeedTheirNames() throws {
        var state = Self.state()
        state.shelves[Self.ferry.id] = [DashboardRef(id: 7, name: "Growth")]
        try AppActions.change(.project, projectId: Self.ferry.id, set: ["dashboards": [7, ["id": 9, "name": "Retention"]]], in: &state)
        #expect(state.projects[0].boards == [DashboardRef(id: 7, name: "Growth"), DashboardRef(id: 9, name: "Retention")])
        #expect(throws: ToolInvalid.self, "a dashboard not on the page comes with its name") {
            try AppActions.change(.project, projectId: Self.ferry.id, set: ["dashboards": [11]], in: &state)
        }
        try AppActions.change(.project, projectId: Self.ferry.id, set: ["dashboards": .null], in: &state)
        #expect(state.projects[0].boards == nil, "null goes back to the dashboards to start with")
    }

    // MARK: Taking back

    @Test func undoesOnlyWhatIsStillAsTheChangeLeftIt() throws {
        var state = Self.state()
        let edit = try AppActions.change(.appearance, projectId: nil, set: ["accent": "mint", "sound": true], in: &state)
        try AppActions.change(.appearance, projectId: nil, set: ["accent": "peach"], in: &state)
        #expect(!AppActions.canUndo(edit, key: "accent", in: state) && AppActions.canUndo(edit, key: "sound", in: state))
        #expect(AppActions.undo(edit, in: &state) == ["sound"])
        #expect(state.settings.accent == .peach && !state.settings.sound, "the later colour stays")
    }

    @Test func comparesStatesPartByPart() throws {
        let before = Self.state()
        var after = before
        try AppActions.change(.appearance, projectId: nil, set: ["theme": "dark"], in: &after)
        try AppActions.change(.project, projectId: Self.atlas.id, set: ["tint": "moss"], in: &after)
        after.projects[0].metrics.unit = .install
        let edits = AppActions.diff(from: before, to: after)
        #expect(edits.map(\.part) == [.appearance, .counting, .project], "the app's, then project by project")
        #expect(edits[1].projectId == Self.ferry.id && edits[2].projectId == Self.atlas.id)
        let counting = try #require(edits[1].fields.first)
        #expect(AppActions.counting(counting.after)?.unit == .install)
        var back = after
        AppActions.undo(edits[1], in: &back)
        #expect(back.projects[0].metrics == Self.ferry.metrics, "a counting goes back whole")
    }

    @Test func aProjectAddedOrDeletedIsNoArrangement() {
        let before = Self.state([Self.ferry])
        let after = Self.state([Self.ferry, Self.atlas])
        #expect(AppActions.diff(from: before, to: after).isEmpty)
        #expect(AppActions.diff(from: after, to: before).isEmpty)
    }

    @Test func mergesTheSameFieldChangedAgain() {
        let first = AppEdit(part: .appearance, fields: [.init(key: "accent", before: "lemon", after: "mint")])
        let again = AppEdit(part: .appearance, fields: [.init(key: "accent", before: "mint", after: "peach"), .init(key: "sound", before: true, after: false)])
        #expect(first.merged(with: again).fields == [.init(key: "accent", before: "lemon", after: "peach"), .init(key: "sound", before: true, after: false)])
        let back = AppEdit(part: .appearance, fields: [.init(key: "accent", before: "mint", after: "lemon")])
        #expect(first.merged(with: back).fields.isEmpty, "back where it started")
    }

    // MARK: The tools

    @Test func aChangeComesBackWithThePartAsItIsNow() throws {
        var state = Self.state([Self.ferry])
        let run = AppActions.run(Self.call(AppTools.change, ["part": "card", "set": #"{"trend":false}"#, "change": "No bars"]), state: &state, fromTask: false)
        #expect(run.edit?.projectId == Self.ferry.id, "the only project needs no id")
        let output = try Self.output(run)
        #expect(output["changed"] as? Bool == true && output["fields"] as? [String] == ["trend"])
        let again = AppActions.run(Self.call(AppTools.change, ["part": "card", "set": #"{"trend":false}"#]), state: &state, fromTask: false)
        let unchanged = try Self.output(again)
        #expect(again.edit == nil && unchanged["changed"] as? Bool == false)
    }

    @Test func aNumberPushedOffTheCardIsNamed() throws {
        var state = Self.state([Self.ferry])
        let set = #"{"big":["active_week"],"rows":[["new_week"]]}"#
        let run = AppActions.run(Self.call(AppTools.change, ["part": "card", "set": .string(set)]), state: &state, fromTask: false)
        let output = try Self.output(run)
        let gone = Self.ferry.card.metrics.filter { ![.activeWeek, .newWeek].contains($0) }.map(\.id)
        #expect(!gone.isEmpty && output["offCard"] as? [String] == gone)
        let again = try Self.output(AppActions.run(Self.call(AppTools.change, ["part": "card", "set": #"{"trend":false}"#]), state: &state, fromTask: false))
        #expect(again["offCard"] == nil, "nothing left the card")
    }

    @Test func aMistakeSaysWhatToFix() throws {
        var state = Self.state()
        let run = AppActions.run(Self.call(AppTools.change, ["part": "card", "set": #"{"trend":false}"#]), state: &state, fromTask: false)
        let output = try Self.output(run)
        #expect(output["error"] as? String == "invalid" && (output["detail"] as? String)?.contains("project") == true)
        #expect(run.edit == nil)
        let text = AppActions.run(Self.call(AppTools.change, ["part": "appearance", "set": "mint"]), state: &state, fromTask: false)
        let mistake = try Self.output(text)
        #expect(mistake["error"] as? String == "invalid")
    }

    @Test func readingAProjectsCardListsWhatElseItCanShow() throws {
        var state = Self.state()
        let all = try Self.output(AppActions.run(Self.call(AppTools.read, [:]), state: &state, fromTask: true))
        #expect(Set(all.keys) == ["appearance", "home", "projects", "note", "next"])
        let one = try Self.output(AppActions.run(Self.call(AppTools.read, ["part": "card", "project": .string(AskContext.id(Self.ferry))]), state: &state, fromTask: false))
        let card = try #require(((one["projects"] as? [[String: Any]])?.first)?["card"] as? [String: Any])
        let more = try #require(card["canShow"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        #expect(more.contains("active_month") && !more.contains("total_users") && !more.contains("revenue"))
    }

    @Test func projectOnlyToolsNeverReadOrChangeAnotherProjectOrGlobalSettings() throws {
        var state = AppState(settings: AppSettings(), projects: [Self.ferry], toDos: .init(names: ["gone": "Old title"]),
                             shelves: [Self.atlas.id: [.init(id: 1, name: "Other board")]], scope: .project)
        let other = AskContext.id(Self.atlas)
        let read = AppActions.run(Self.call(AppTools.read, [:]), state: &state, fromTask: false)
        let result = try #require(JSONValue.parse(read.result.output))
        #expect(result["home"] == nil && result["appearance"] == nil && result["projects"]?.items?.count == 1)
        #expect(!read.result.output.contains("Old title") && !read.result.output.contains("Other board"))
        for call in [
            Self.call(AppTools.read, ["part": "home"]),
            Self.call(AppTools.read, ["part": "appearance"]),
            Self.call(AppTools.read, ["project": .string(other)]),
            Self.call(AppTools.change, ["part": "project", "project": .string(other), "set": #"{"name":"Wrong"}"#]),
            Self.call(AppTools.change, ["part": "home", "set": #"{"todo_hidden":true}"#]),
            Self.call(AppTools.change, ["part": "appearance", "set": #"{"theme":"dark"}"#])
        ] {
            let run = AppActions.run(call, state: &state, fromTask: false)
            #expect(run.edit == nil && !run.result.output.contains(other))
            #expect(JSONValue.parse(run.result.output)?["projects"] == .array([.string(AskContext.id(Self.ferry))]))
        }
        let update = Self.call(AppTools.change, ["part": "project", "set": #"{"name":"First"}"#])
        let changed = AppActions.run(update, state: &state, fromTask: false)
        #expect(changed.edit?.projectId == Self.ferry.id)
        #expect(state.projects.first?.name == "First")
        let request = Self.call(AppTools.offer, ["do": "open", "project": .string(other), "screen": "project_settings"])
        guard case .refused(let refusal) = AppOffer.step(request, projects: state.projects, fromTask: false) else {
            Issue.record("An out-of-scope project cannot get an offer")
            return
        }
        #expect(!refusal.output.contains(other) && !refusal.output.contains(Self.atlas.name))
    }

    @Test func lockedProjectsKeepGlobalSwitchesButPreventPartialListEdits() throws {
        let layout = ToDoLayout(slot: 2, order: ["private"], names: ["private": "Hidden"])
        var state = AppState(settings: AppSettings(), projects: [Self.ferry], toDos: layout, scope: .limited)
        let output = AppActions.run(Self.call(AppTools.read, [:]), state: &state, fromTask: false).result.output
        let fields = try #require(JSONValue.parse(output)?["home"]?.fields)
        #expect(Set(fields.keys) == ["todo_hidden", "todo_folds_when_clear"])
        #expect(!output.contains("Hidden") && !output.contains("private"))
        for key in ["order", "todo_cells", "todo_names"] {
            let set = #"{"todo_hidden":true,"\#(key)":\#(key == "todo_names" ? "{}" : "[]")}"#
            let run = AppActions.run(Self.call(AppTools.change, ["part": "home", "set": .string(set)]), state: &state, fromTask: false)
            #expect(run.edit == nil && state.toDos == layout)
            #expect(JSONValue.parse(run.result.output)?["error"] == "invalid")
        }
        let hide = Self.call(AppTools.change, ["part": "home", "set": #"{"todo_hidden":true}"#])
        let hidden = AppActions.run(hide, state: &state, fromTask: false)
        #expect(hidden.edit?.fields.map(\.key) == ["todo_hidden"] && !hidden.result.output.contains("Hidden"))
        #expect(state.toDos.hidden && state.toDos.names == layout.names && state.toDos.slot == layout.slot)
        let theme = Self.call(AppTools.change, ["part": "appearance", "set": #"{"theme":"dark"}"#])
        let applied = AppActions.run(theme, state: &state, fromTask: false)
        #expect(applied.edit?.part == .appearance)
        #expect(state.settings.theme == .dark)
    }

    @Test func todoTokensRoundTripWithoutExposingConnectionIdsOrObsoleteNames() throws {
        let connection = UUID()
        let cell = ToDo(kind: .number(id: "issues", connection: connection), title: "Issues", connectors: [.linear], count: 1)
        let layout = ToDoLayout(names: [cell.id: "Open work", "gone": "Removed account"])
        var state = AppState(settings: AppSettings(), projects: [Self.ferry, Self.atlas], toDos: layout, cells: [cell])
        let output = AppActions.run(Self.call(AppTools.read, ["part": "home"]), state: &state, fromTask: false).result.output
        let home = try #require(JSONValue.parse(output)?["home"])
        let token = try #require(home["cells"]?.items?.first?["id"]?.text)
        #expect(home["todo_names"]?[token] == "Open work" && home["todo_cells"] == .array([.string(token)]))
        #expect(!output.contains(connection.uuidString) && !output.contains("Removed account"))
        let edit = #"{"todo_names":{"\#(token)":"New label"},"todo_cells":["\#(token)"],"order":["\#(AskContext.id(Self.atlas))","todo","\#(AskContext.id(Self.ferry))"]}"#
        let updated = AppActions.run(Self.call(AppTools.change, ["part": "home", "set": .string(edit)]), state: &state, fromTask: false)
        #expect(updated.edit != nil && state.projects.first?.id == Self.atlas.id && state.toDos.slot == 1)
        #expect(state.toDos.names[cell.id] == "New label" && state.toDos.names["gone"] == "Removed account")
        #expect(!updated.result.output.contains(connection.uuidString) && !updated.result.output.contains("Removed account"))
        let invalid = Self.call(AppTools.change, ["part": "home", "set": #"{"todo_names":{"gone":"No"}}"#])
        let error = AppActions.run(invalid, state: &state, fromTask: false)
        #expect(error.edit == nil && state.toDos.names["gone"] == "Removed account")
        #expect(!error.result.output.contains(connection.uuidString) && !error.result.output.contains("Removed account"))
    }

    // MARK: Offers

    @Test func anOfferIsCheckedAgainstTheProjects() throws {
        let offer = { (arguments: [String: JSONValue]) in AppOffer.step(Self.call(AppTools.offer, arguments), projects: [Self.ferry], fromTask: false) }
        guard case .offer(let linear) = offer(["do": "connect", "service": "linear", "wait": true, "why": "See issues"]) else { Issue.record(); return }
        #expect(linear.connector == .linear && linear.projectId == Self.ferry.id && linear.status == .waiting && linear.waits)
        guard case .offer(let gap) = offer(["do": "connect", "service": "linear", "wait": false, "why": "See issues"]) else { Issue.record(); return }
        #expect(gap.status == .shown && !gap.waits, "only filling a gap: the answer goes on")
        let shown = try AskToolsTests.object(AskToolResult.offered(gap, title: "t", project: nil, tools: []).output)
        #expect((shown["detail"] as? String)?.contains("answer now") == true)
        guard case .refused(let connected) = offer(["do": "connect", "service": "posthog", "why": "x"]) else { Issue.record("already connected"); return }
        #expect(connected.output.contains("already has"))
        guard case .refused(let missing) = offer(["do": "sign_in", "service": "linear", "why": "x"]) else { Issue.record("nothing to sign in to"); return }
        #expect(missing.output.contains("connect it"))
        guard case .offer(let open) = offer(["do": "open", "screen": "settings", "why": ""]), open.status == .shown else { Issue.record("a blank line is left out"); return }
        guard case .refused = AppOffer.step(Self.call(AppTools.offer, ["do": "pro", "why": ""]), projects: [], fromTask: true) else {
            Issue.record("a task's question has nobody to wait for")
            return
        }
    }

    @Test func aDoneOfferBringsTheNewServicesTools() throws {
        var offer = AppOffer(id: "c1", kind: .connect, projectId: Self.ferry.id, connector: .linear, why: "", status: .done, waits: true)
        let result = AskToolResult.offered(offer, title: "t", project: Self.ferry, tools: ["changes", "issues"])
        #expect(result.addsTools == ["changes", "issues"])
        let output = try AskToolsTests.object(result.output)
        #expect(output["done"] as? Bool == true && output["tools"] as? [String] == ["changes", "issues"])
        offer.status = .closed
        #expect(AskToolResult.offered(offer, title: "t", project: nil, tools: []).addsTools == nil)
    }

    @Test func newProjectOutsideThisConversationOnlyReportsCompletion() throws {
        let offer = AppOffer(id: "new", kind: .newProject, projectId: Self.atlas.id, why: "", status: .done, waits: true)
        let result = AskToolResult.offered(offer, title: "t", project: nil, tools: [])
        #expect(result.projectId == nil && result.addsTools == nil)
        let output = try #require(JSONValue.parse(result.output))
        #expect(output["done"] == true && output["project"] == nil)
    }
}
