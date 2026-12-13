import Observation
import UIKit

/// One running attempt. Only the view drawing this reply observes the text. A token never mutates the
/// conversation list, invalidates badges or walks old turns. A retry owns a different stream.
@MainActor
@Observable
final class AskStream {
    let demo: Bool

    init(demo: Bool = false) {
        self.demo = demo
    }

    private(set) var visible = ""
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var background: UIBackgroundTaskIdentifier = .invalid

    /// Include the last unpainted characters on stop, interruption, error and save.
    var snapshot: String { pending.isEmpty ? visible : visible + pending }

    func append(_ piece: String) {
        guard !piece.isEmpty else { return }
        pending += piece
        guard timer == nil else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        timer?.cancel()
        timer = nil
        guard !pending.isEmpty else { return }
        visible += pending
        pending = ""
    }

    /// The next model call replaces any text from before the latest tool result.
    func restart() {
        timer?.cancel()
        timer = nil
        pending = ""
        if !visible.isEmpty { visible = "" }
    }

    @discardableResult
    func close(cancel: Bool = false) -> String {
        if cancel {
            task?.cancel()
            endBackground()
        }
        task = nil
        timer?.cancel()
        timer = nil
        return snapshot
    }

    func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}
