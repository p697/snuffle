import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class AskOfferTests: XCTestCase {
    func testOnlyTheOpenedConnectionForThisQuestionCompletesIt() async {
        let project = UUID()
        let offer = AppOffer(id: "call", kind: .connect, projectId: project, connector: .linear, why: "", status: .waiting, waits: true)
        let first = AskOfferSession(offer, turn: AskTurn(question: "First"))
        let second = AskOfferSession(offer, turn: AskTurn(question: "Second"))
        XCTAssertNotEqual(first.key, second.key)
        first.saved(project, .linear)
        XCTAssertEqual(first.offer.status, .waiting)
        XCTAssertTrue(first.open())
        XCTAssertFalse(first.open())
        first.saved(UUID(), .linear)
        first.saved(project, .github)
        first.saved(project, nil)
        first.signedIn()
        first.upgraded()
        XCTAssertEqual(first.offer.status, .waiting)
        first.saved(project, .linear)
        first.close()
        let done = await first.wait()
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(second.offer.status, .waiting)
        second.open()
        second.close()
        second.saved(project, .linear)
        let closed = await second.wait()
        XCTAssertEqual(closed.status, .closed)
        let result = AskToolResult.offered(closed, title: "Connect", project: nil, tools: [])
        XCTAssertEqual(JSONValue.parse(result.output)?["done"], false)
        XCTAssertNil(JSONValue.parse(result.output)?["error"])
        XCTAssertNil(result.addsTools)
    }

    func testExpiredButtonsCanFinishOnlyAfterAnExplicitReopen() {
        let project = UUID()
        let offer = AppOffer(id: "call", kind: .connect, projectId: project, connector: .linear, why: "", status: .expired, waits: true)
        let session = AskOfferSession(offer, turn: AskTurn(question: "Connect", status: .done))
        session.saved(project, .linear)
        XCTAssertEqual(session.offer.status, .expired)
        let result = AskToolResult.offered(session.offer, title: "Connect", project: nil, tools: [])
        XCTAssertEqual(JSONValue.parse(result.output)?["done"], false)
        XCTAssertNil(JSONValue.parse(result.output)?["error"])
        session.open()
        session.saved(project, .linear)
        session.close()
        XCTAssertEqual(session.offer.status, .done)
        XCTAssertFalse(session.open())
    }

    func testCompletionsAreSpecificToThePresentedAction() {
        func session(_ kind: AppOffer.Kind) -> AskOfferSession {
            let offer = AppOffer(id: "call", kind: kind, why: "", status: .shown)
            return AskOfferSession(offer, turn: AskTurn(question: "Show"))
        }
        let project = UUID()
        let add = session(.newProject)
        add.open()
        add.saved(project, .github)
        XCTAssertNil(add.offer.projectId)
        XCTAssertEqual(add.offer.status, .shown)
        add.saved(project, nil)
        XCTAssertEqual(add.offer.status, .done)
        XCTAssertEqual(add.offer.projectId, project)

        let pro = session(.pro)
        pro.upgraded()
        pro.open()
        pro.signedIn()
        XCTAssertEqual(pro.offer.status, .shown)
        pro.upgraded()
        XCTAssertEqual(pro.offer.status, .done)
        let signIn = session(.signIn)
        signIn.open()
        signIn.upgraded()
        XCTAssertEqual(signIn.offer.status, .shown)
        signIn.signedIn()
        XCTAssertEqual(signIn.offer.status, .done)
    }

    func testSavedButtonsCannotOpenAnotherProjectEvenIfItsInTheWorkspace() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let project = try XCTUnwrap(model.projects.first)
        let other = try XCTUnwrap(model.projects.dropFirst().first)
        let good = AppOffer(id: "here", kind: .open, projectId: project.id, screen: .cardEditor, why: "", status: .shown)
        let stale = AppOffer(id: "elsewhere", kind: .open, projectId: other.id, screen: .cardEditor, why: "", status: .shown)
        let turn = AskTurn(question: "Open", status: .done, offers: [good, stale])
        let chat = AskConversation(projectId: project.id, demo: true, turns: [turn])
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        FileStore<[AskConversation]>(directory: folder, name: "conversations.json").save([chat])
        let store = AskStore(model: model, directory: folder)
        XCTAssertNil(store.offerOpened(stale, in: turn.id))
        XCTAssertNil(store.offerOpened(good, in: UUID()))
        let opened = try XCTUnwrap(store.offerOpened(good, in: turn.id))
        store.offerClosed(opened)
        XCTAssertEqual(store.conversation(chat.id)?.turns, [turn])
    }
}
