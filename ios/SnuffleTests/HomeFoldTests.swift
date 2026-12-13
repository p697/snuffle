import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

@MainActor @Observable
private final class Posture {
    var metrics: AdaptiveMetrics
    init(_ metrics: AdaptiveMetrics) { self.metrics = metrics }
}

/// Folding and unfolding an iPhone Duo on a project page keeps that project open and must not trap in SwiftUI's
/// navigation (a stack nested in the overview's bound stack crashed with `comparisonTypeMismatch`).
@MainActor
final class HomeFoldTests: XCTestCase {
    private struct Host: View {
        let posture: Posture
        var body: some View { HomeView().environment(\.adaptive, posture.metrics) }
    }

    private static let outer = CGSize(width: 466, height: 678)
    private static let inner = CGSize(width: 951, height: 669)

    private static func metrics(_ size: CGSize) -> AdaptiveMetrics {
        let wide = size.width > size.height
        return AdaptiveMetrics.resolve(
            horizontalSizeClass: wide ? .regular : .compact, verticalSizeClass: .regular, windowSize: size,
            safeAreaInsets: EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 80),
            verticalToolbarEdge: .trailing, hingePartiallyOpen: false
        )
    }

    func testUnfoldingAndFoldingKeepsTheOpenProject() async throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previous = model.settings.demoMode
        model.update { $0.demoMode = true }
        let project = try XCTUnwrap(model.projects.first { !model.isLocked($0) })
        // HomeView's DEBUG hook pushes this project's page a second after it appears.
        UserDefaults.standard.set(project.name, forKey: "openProject")
        let ask = AskStore(model: model)
        let tasks = TaskStore(model: model, ask: ask)
        ask.tasks = tasks
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            UserDefaults.standard.removeObject(forKey: "openProject")
            model.update { $0.demoMode = previous }
        }

        XCTAssertFalse(Self.metrics(Self.outer).usesDualPane)
        XCTAssertTrue(Self.metrics(Self.inner).usesDualPane)
        let posture = Posture(Self.metrics(Self.outer))
        let root = Host(posture: posture)
            .environment(model)
            .environment(ask)
            .environment(tasks)
            .environment(ReviewTranslator())
            .environment(RootSheets())
            .environment(CatDirector())
            .environment(CatPlay())
            .environment(CatNudgeCoordinator())
            .environment(AskDrawer())
        window.frame = CGRect(origin: .zero, size: Self.outer)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()

        try await waitForStack(in: window, depth: 2, "the project page is pushed on the outer display")
        for _ in 0..<2 {
            window.frame.size = Self.inner
            posture.metrics = Self.metrics(Self.inner)
            try await waitForStack(in: window, depth: 1, "the project fills the right pane, not a pushed page")
            window.frame.size = Self.outer
            posture.metrics = Self.metrics(Self.outer)
            try await waitForStack(in: window, depth: 2, "folding pushes the same project again")
        }
    }

    /// Waits until the window shows exactly one navigation stack of the given depth.
    private func waitForStack(in window: UIWindow, depth: Int, _ message: String) async throws {
        var stacks: [Int] = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            stacks = navigationDepths(window.rootViewController)
            if stacks == [depth] { return }
        }
        XCTFail("\(message): stacks \(stacks)")
    }

    private func navigationDepths(_ controller: UIViewController?) -> [Int] {
        guard let controller else { return [] }
        let own = (controller as? UINavigationController).map { [$0.viewControllers.count] } ?? []
        let children = (controller as? UINavigationController)?.viewControllers ?? controller.children
        return own + children.flatMap(navigationDepths)
    }
}
