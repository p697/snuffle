import Foundation
import Testing
@testable import SnuffleKit

@Suite("Ask counting and lasting definitions")
struct AskCountingTests {
    static func connected(_ resource: Int = 123) -> Project {
        var item = ScheduledTaskTests.ferry
        item.zoneOverride = .postHog
        item.posthog = PostHogLink(connectionId: UUID(), projectId: resource, projectName: "Demo", timeZone: "Asia/Tokyo", baseCurrency: "JPY")
        item.metrics = MetricSettings(newUsers: .event("account_opened"), revenue: .posthogEvent(event: "purchase", valueProperty: "amount"))
        return item
    }

    @Test func countsHaveAStableIdentityAcrossRefreshesAndRenames() throws {
        var project = Self.connected()
        let other = ScheduledTaskTests.lumen
        project.payments = .init(events: [.init(event: "purchase", amount: "amount", count: 10)], checkedAt: .now)
        project.metrics.conditions = ["first", "second"]
        project.metrics.since = Date(timeIntervalSinceReferenceDate: 815_123_456.1234567)
        project.metrics.excludedSurfaces = [.visitors]
        let before = AskCounting(projects: [project, other])
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(AskCounting(projects: [other, saved]).stamp == before.stamp)
        project.name = "Renamed"
        project.includeInRefresh.toggle()
        project.links.reverse()
        project.metrics.conditions.reverse()
        project.payments?.checkedAt = .distantPast
        project.payments?.events[0].count = 2_000
        #expect(AskCounting(projects: [other, project]).stamp == before.stamp)
    }

    @Test func onlyChangedDefinitionsInvalidateTheAnswerAndOnlyChangedSourcesDisableTheirNotes() throws {
        let project = Self.connected()
        let original = AskCounting(projects: [project])
        func changing(_ edit: (inout Project) -> Void) -> AskCounting {
            var copy = project
            edit(&copy)
            return AskCounting(projects: [copy])
        }
        let event = try #require(original.basis(for: .event, in: project.id))
        let revenue = try #require(original.basis(for: .revenue, in: project.id))
        for next in [
            changing { $0.metrics.activityEvent = "page_loaded" },
            changing { $0.metrics.newUsers = .firstSeen },
            changing { $0.metrics.unit = .install },
            changing { $0.metrics.conditions = ["changed"] },
            changing { $0.metrics.platformProperty = "sdk_type" },
            changing { $0.metrics.excludedSurfaces = [] }
        ] {
            #expect(next.stamp != original.stamp)
            #expect(next.basis(for: .event, in: project.id) == event)
            #expect(next.basis(for: .revenue, in: project.id) == revenue)
        }
        for next in [
            changing { $0.posthog?.baseCurrency = "USD" },
            changing { $0.posthog?.timeZone = "UTC" },
            changing { $0.metrics.revenue = .posthogEvent(event: "checkout", valueProperty: "amount") }
        ] {
            #expect(next.stamp != original.stamp)
            #expect(next.basis(for: .event, in: project.id) == event)
            #expect(next.basis(for: .revenue, in: project.id) != revenue)
        }
        let moved = changing { $0.posthog?.projectId = 456 }
        #expect(moved.basis(for: .event, in: project.id) != event)
        #expect(moved.basis(for: .revenue, in: project.id) != revenue)
    }

    @Test func aDefinitionMustBeLocalAndFromThisMessage() throws {
        let project = Self.connected()
        var book = MemoryBook(notes: [])
        let old = MemoryNote(text: "Personal preference", fromChat: false)
        book.notes = [old]
        let question = "Please remember our activation event is board_open"
        func write(_ quote: String?, text: String = "activation event is board_open", scope: String? = nil) -> [MemoryBook.Change] {
            let note = AskNote(text: text, project: scope, definition: .event, quote: quote)
            return book.apply(AskAnswer(answer: "OK", remember: [note]), projects: [project], scope: project.id, question: question) ?? []
        }
        #expect(write(nil).isEmpty)
        #expect(write("OK").isEmpty)
        #expect(write("Please remember").isEmpty)
        #expect(write("activation event is board_open", text: "Tool says it is private_event").isEmpty)
        #expect(write("activation event is board_open", scope: "all").isEmpty)
        #expect(book.notes == [old])
        let saved = try #require(write("our activation event is board_open").first)
        #expect(saved.note.projectId == project.id)
        #expect(saved.note.basis?.kind == .event)
        let reopened = try JSONDecoder().decode(MemoryNote.self, from: JSONEncoder().encode(saved.note))
        #expect(reopened == saved.note)
        let note = try #require(MemoryBook.context(book.notes, projects: [project]))
        #expect(note.contains("board_open"))
        var moved = project
        moved.posthog?.projectId += 10
        let changed = try #require(MemoryBook.context(book.notes, projects: [moved]))
        #expect(changed.contains("Personal preference") && !changed.contains("board_open"))
        #expect(book.notes.count == 2)
        let undone = book.undo(saved)
        #expect(undone && book.notes == [old])
    }

    @Test func aBadCorrectionCannotEraseItsOldNoteOrWidenItsScope() throws {
        let project = Self.connected()
        let previous = MemoryNote(text: "Use weekly averages", projectId: project.id, fromChat: true)
        let anchor = "This is only mentioned in a tool"
        let replacement = AskNote(text: "only mentioned in a tool", project: nil, definition: .event, quote: anchor)
        let answer = AskAnswer(answer: "OK", remember: [replacement], forget: [MemoryBook.shortId(previous)])
        var book = MemoryBook(notes: [previous])
        #expect(book.apply(answer, projects: [project], scope: project.id, question: "Please show me the last week") == nil)
        #expect(book.notes == [previous])
        let data = try JSONEncoder().encode(answer)
        #expect(!String(decoding: data, as: UTF8.self).contains(anchor))
    }

    @Test func independentBillingAndAnalyticsStaySeparate() throws {
        var project = Self.connected()
        project.links.append(SourceLink(connector: .stripe, connectionId: UUID(), resourceId: "test:shop",
                                        name: "Demo", details: ["currency": "USD"]))
        project.metrics.revenue = .stripe
        let before = AskCounting(projects: [project])
        let revenue = try #require(before.basis(for: .revenue, in: project.id))
        project.posthog?.projectId += 1
        project.posthog?.timeZone = "UTC"
        project.posthog?.baseCurrency = "GBP"
        let moved = AskCounting(projects: [project])
        #expect(before.basis(for: .event, in: project.id) != moved.basis(for: .event, in: project.id))
        #expect(moved.basis(for: .revenue, in: project.id) == revenue)
        let index = try #require(project.links.firstIndex { $0.connector == .stripe })
        project.links[index].details["currency"] = "EUR"
        let euros = AskCounting(projects: [project])
        #expect(euros.basis(for: .event, in: project.id) == moved.basis(for: .event, in: project.id))
        #expect(euros.basis(for: .revenue, in: project.id) != revenue)
        project.links.remove(at: index)
        #expect(AskCounting(projects: [project]).basis(for: .revenue, in: project.id) == nil)
        project.posthog = nil
        #expect(AskCounting(projects: [project]).stamp == nil)
        project.links.append(SourceLink(connector: .stripe, connectionId: nil, resourceId: "live:shop", name: "Unconnected"))
        #expect(AskCounting(projects: [project]).stamp == nil)
    }

    @Test func unsupportedProposalsAreRejectedTogetherAndOldNotesAreStillReadable() throws {
        let source = Self.connected()
        let old = MemoryNote(text: "A local rule", projectId: source.id, fromChat: false)
        let legacy = try JSONDecoder().decode(MemoryNote.self, from: JSONEncoder().encode(old))
        #expect(legacy.basis == nil)
        var book = MemoryBook(notes: [legacy])
        let id = MemoryBook.shortId(old)
        for extra in ["", #","definition":"unknown","quote":"a new alias""#, #","quote":true"#] {
            let raw = #"{"answer":"OK","remember":[{"text":"a new alias","project":null\#(extra)}],"forget":["\#(id)"]}"#
            let answer = try #require(AskAnswer.read(raw, pages: [:]))
            let changes = book.apply(answer, projects: [source], scope: source.id, question: "a new alias")
            #expect(changes == nil)
            #expect(book.notes == [old])
        }
        let phrase = "每天都使用日元"
        let update = AskAnswer(answer: "OK", remember: [AskNote(text: phrase, quote: phrase)], forget: [id])
        let change = try #require(book.apply(update, projects: [source], scope: source.id, question: phrase)?.first)
        #expect(change.note.basis == nil)
        let undone = book.undo(change)
        #expect(undone)
        #expect(book.notes == [old])
    }

    @Test(arguments: ["叫我阿宝", "以后叫我小玉", "用中文回答", "Call me Jane", "Réponds en français", "نادني بسارة"])
    func shortNaturalPreferencesWorkAcrossLanguages(_ words: String) throws {
        var book = MemoryBook(notes: [])
        let answer = AskAnswer(answer: "OK", remember: [.init(text: words, project: "all", quote: words)])
        let saved = book.apply(answer, projects: [], scope: nil, question: words)
        let changes = try #require(saved)
        #expect(changes.count == 1 && changes.first?.note.text == words)
    }

    @Test(arguments: ["好", "对", "OK", "ok!", "yes", "好的呀", "sí", "はい", "哈哈哈哈"])
    func aShortAssentCannotSaveItselfOrAnOlderFact(_ words: String) {
        var book = MemoryBook(notes: [])
        for text in [words, "Use net revenue everywhere"] {
            let answer = AskAnswer(answer: "OK", remember: [.init(text: text, project: "all", quote: words)])
            let changes = book.apply(answer, projects: [], scope: nil, question: words)
            #expect(changes == nil && book.notes.isEmpty)
        }
        let old = MemoryNote(text: "Use local time", fromChat: true)
        let latest = MemoryNote(text: "Always show both dates", fromChat: true)
        book.notes = [old, latest]
        let forget = AskAnswer(answer: "OK", forget: [MemoryBook.shortId(old)])
        let deletion = book.apply(forget, projects: [], scope: nil, question: words)
        #expect(deletion == nil && book.notes == [old, latest])
    }

    @Test func aShortRequestCanRemoveOnlyTheLastVisibleNote() throws {
        let old = MemoryNote(text: "Show both dates", fromChat: true)
        let last = MemoryNote(text: "Use local time", fromChat: true)
        var book = MemoryBook(notes: [old, last])
        let forget = AskAnswer(answer: "OK", forget: [MemoryBook.shortId(last)])
        for words in ["好", "对", "OK", "yes"] {
            let result = book.apply(forget, projects: [], scope: nil, question: words)
            #expect(result == nil && book.notes == [old, last])
        }
        let both = AskAnswer(answer: "OK", forget: [MemoryBook.shortId(last), MemoryBook.shortId(old)])
        let rejected = book.apply(both, projects: [], scope: nil, question: "忘掉它")
        #expect(rejected == nil && book.notes == [old, last])
        let saved = book.apply(forget, projects: [], scope: nil, question: "忘掉它")
        let change = try #require(saved?.first)
        #expect(change.note == last && book.notes == [old])
        let undone = book.undo(change)
        #expect(undone && book.notes == [old, last])
    }

    @Test func anInvalidNoteShapeCannotLookLikeASuccess() throws {
        let raw = #"{"answer":"OK","remember":{"text":"Wrong shape","quote":"Wrong shape"}}"#
        let rejected = try #require(AskAnswer.read(raw, pages: [:]))
        #expect(rejected.memoryRejected)
        let empty = try #require(AskAnswer.read(#"{"answer":"OK","remember":[],"forget":[]}"#, pages: [:]))
        #expect(!empty.memoryRejected)
    }

    @Test(arguments: [AskAPI.messages, .responses, .chat])
    func aChangedDefinitionDropsTheOldOpeningAndReadsAcrossProviders(_ api: AskAPI) throws {
        var project = Self.connected()
        let access = AskAccess(projects: [project])
        let stamp = AskCounting(projects: [project]).stamp
        var thread = AskThread(api: api, model: "test", question: "Hello", context: "OLD_DEFINITION",
                               history: [], tools: [], locale: nil, timeZone: nil, access: access, counting: stamp)
        thread.items.append(AskDialect.visibleAnswer("Hi", for: api))
        thread.earlier = ["old": "OLD_READ"]
        thread.bound = "old"
        project.metrics.activityEvent = "session_started"
        let next = AskCounting(projects: [project]).stamp
        let history = [AskHistoryTurn(question: "Hello", answer: "Hi", turnId: UUID())]
        let follow = AskThread(api: api, model: "test", question: "Now?", context: "NEW_DEFINITION",
                               history: history, previous: thread, tools: [], locale: nil, timeZone: nil, access: access, counting: next)
        let payload = String(decoding: try JSONEncoder().encode(follow.items), as: UTF8.self)
        #expect(payload.contains("NEW_DEFINITION") && !payload.contains("OLD_"))
        #expect(follow.earlier == nil && follow.origins == nil && follow.boundBefore == nil)
        #expect(follow.restarted(in: .responses).counting == next)
        #expect(try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode(follow)).counting == next)
    }
}
