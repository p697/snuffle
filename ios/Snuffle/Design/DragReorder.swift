import ObjectiveC
import SwiftUI
import UniformTypeIdentifiers

/// Long press and drag a row onto another to move it there, on every iOS: 设置 › 项目, 编辑待你处理.
struct DragReorder<ID: Hashable>: ViewModifier {
    var id: ID
    @Binding var dragging: ID?
    var enabled = true
    /// Puts the row being dragged where `target` is.
    var move: (_ dragged: ID, _ target: ID) -> Void
    @Environment(AppModel.self) private var model: AppModel?

    func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(dragging == id ? 0.4 : 1)
                .animation(.easeOut(duration: 0.16), value: dragging == id)
                .onDrag {
                    dragging = id
                    model?.feedback.tap()
                    model?.feedback.prepareSelection()
                    let provider = NSItemProvider(object: String(describing: id) as NSString)
                    // UIKit releases the provider when a drag finishes or cancels outside any drop target,
                    // ensuring the row never stays stuck dimmed.
                    let binding = $dragging
                    let draggedId = id
                    DragCleanup.attach(to: provider) {
                        if binding.wrappedValue == draggedId { binding.wrappedValue = nil }
                    }
                    return provider
                }
                .onDrop(of: [.text], delegate: Drop(target: id, dragging: $dragging, feedback: model?.feedback, move: move))
        } else {
            content
        }
    }

    private struct Drop: DropDelegate {
        var target: ID
        @Binding var dragging: ID?
        var feedback: Feedback?
        var move: (ID, ID) -> Void

        func dropEntered(info: DropInfo) {
            guard let dragging, dragging != target else { return }
            feedback?.select()
            withAnimation(.snappy) { move(dragging, target) }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

        func performDrop(info: DropInfo) -> Bool {
            dragging = nil
            return true
        }
    }
}

private final class DragCleanup: NSObject {
    private nonisolated(unsafe) static var key: UInt8 = 0
    private nonisolated(unsafe) let action: @MainActor () -> Void

    private init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    deinit {
        let action = self.action
        Task { @MainActor in action() }
    }

    static func attach(to provider: NSItemProvider, action: @escaping @MainActor () -> Void) {
        objc_setAssociatedObject(provider, &key, DragCleanup(action), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

extension View {
    func dragReorder<ID: Hashable>(_ id: ID, dragging: Binding<ID?>, enabled: Bool = true, move: @escaping (ID, ID) -> Void) -> some View {
        modifier(DragReorder(id: id, dragging: dragging, enabled: enabled, move: move))
    }
}
