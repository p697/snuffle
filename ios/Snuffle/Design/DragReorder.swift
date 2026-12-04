import SwiftUI
import UniformTypeIdentifiers

/// Long press and drag a row onto another to move it there, on every iOS: 设置 › 项目, 编辑待你处理.
struct DragReorder<ID: Hashable>: ViewModifier {
    var id: ID
    @Binding var dragging: ID?
    var enabled = true
    /// Puts the row being dragged where `target` is.
    var move: (_ dragged: ID, _ target: ID) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(dragging == id ? 0.4 : 1)
                .onDrag {
                    dragging = id
                    return NSItemProvider(object: String(describing: id) as NSString)
                }
                .onDrop(of: [.text], delegate: Drop(target: id, dragging: $dragging, move: move))
        } else {
            content
        }
    }

    private struct Drop: DropDelegate {
        var target: ID
        @Binding var dragging: ID?
        var move: (ID, ID) -> Void

        func dropEntered(info: DropInfo) {
            guard let dragging, dragging != target else { return }
            withAnimation(.snappy) { move(dragging, target) }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

        func performDrop(info: DropInfo) -> Bool {
            dragging = nil
            return true
        }
    }
}

extension View {
    func dragReorder<ID: Hashable>(_ id: ID, dragging: Binding<ID?>, enabled: Bool = true, move: @escaping (ID, ID) -> Void) -> some View {
        modifier(DragReorder(id: id, dragging: dragging, enabled: enabled, move: move))
    }
}
