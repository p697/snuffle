import SnuffleKit
import SwiftUI

enum InboxPreference {
    static let pin = "overview.pinInbox"
    static let dot = "overview.inboxDot"
    static let seen = "overview.lastArrival"
    static let demoSeen = "overview.demoLastArrival"
}

struct InboxButton: View {
    var todos: [ToDo]
    var demo: Bool
    var open: () -> Void
    @AppStorage(InboxPreference.dot) private var showDot = true
    @AppStorage(InboxPreference.seen) private var seen = 0.0
    @AppStorage(InboxPreference.demoSeen) private var demoSeen = 0.0
    @Environment(\.accent) private var accent

    var body: some View {
        let latest = todos.compactMap(\.arrival).max()?.timeIntervalSince1970 ?? 0
        let unread = showDot && latest > (demo ? demoSeen : seen)
        RoundIconButton(systemName: "tray", label: String(localized: "待你处理")) {
            // Acknowledge arrivals on screen only. Reviews still wait for a reply in Store.
            if demo { demoSeen = max(latest, demoSeen) } else { seen = max(latest, seen) }
            Analytics.inboxOpened(badged: unread)
            open()
        }
        .overlay(alignment: .topTrailing) {
            if unread {
                Circle().fill(accent).frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Palette.paper, lineWidth: 2))
                    .padding(3).allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("homeInbox")
    }
}

struct InboxSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @AppStorage(InboxPreference.pin) private var pinned = false
    @AppStorage(InboxPreference.dot) private var showDot = true
    @State private var editing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    let items = model.toDos.card
                    if !items.isEmpty {
                        ToDoCard(todos: items, reads: model.toDoReads, inbox: true)
                        Button("问问待办", image: .askBubble) {
                            dismiss()
                            ask.ask(String(localized: "帮我看看现在待处理的事情，哪些最急？"), about: nil, from: .todo)
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                    }
                    CardGroup {
                        Toggle("在总览显示卡片", isOn: $pinned)
                            .accessibilityIdentifier("pinInbox")
                        RowDivider()
                        Toggle("新消息提示点", isOn: $showDot)
                    }
                    .toggleStyle(InkToggleStyle())
                }
                .padding(16)
            }
            .background(Palette.paper.ignoresSafeArea())
            .navigationTitle("待你处理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("编辑卡片", systemImage: "slider.horizontal.3") { editing = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("closeInbox")
                }
            }
            .sheet(isPresented: $editing) {
                ToDoEditor(layout: model.toDoLayout).disableVerticalToolbarIfAvailable()
            }
        }
    }
}
