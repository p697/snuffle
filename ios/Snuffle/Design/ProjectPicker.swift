import SnuffleKit
import SwiftUI

/// A row of chips that scrolls sideways: 全部项目, then each project with its badge; the picked one is ink. Narrows a
/// tab (商店, 收入) to one project.
struct ProjectPicker<Extra: View>: View {
    var projects: [Project]
    var picked: UUID?
    /// The chips' accessibility identifiers: "<identifier>-all", "<identifier>-<project name>".
    var identifier: String
    var includesAll = true
    var pick: (UUID?) -> Void
    /// Shown after a project's name, like the reviews waiting for a reply.
    @ViewBuilder var extra: (Project) -> Extra
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive

    var body: some View {
        let clipToBounds = adaptive.hasHorizontalSafeAreaStrip || adaptive.usesDualPane
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    if includesAll {
                        chip(nil) {
                            Text("全部项目")
                        }
                        .accessibilityIdentifier("\(identifier)-all")
                        .id(UUID?.none)
                    }
                    ForEach(projects) { project in
                        chip(project.id) {
                            // A dark badge would vanish into the picked chip.
                            ProjectBadge(project: project, size: 24)
                                .overlay {
                                    if picked == project.id {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.paper.opacity(0.5), lineWidth: 1)
                                    }
                                }
                            Text(verbatim: project.name).lineLimit(1)
                            extra(project)
                        }
                        .accessibilityIdentifier("\(identifier)-\(project.name)")
                        .id(Optional(project.id))
                    }
                }
                .padding(.horizontal, clipToBounds ? 2 : 16)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, clipToBounds ? 0 : -16)
            .clipped()
            // The picked chip may sit past the edge, as when a project is picked from 全部.
            .onChange(of: picked, initial: true) { previous, id in
                if previous == id {
                    if id != nil { proxy.scrollTo(id, anchor: .center) }
                    return
                }
                withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .snappy(duration: 0.28)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func chip(_ id: UUID?, @ViewBuilder label: () -> some View) -> some View {
        let selected = picked == id
        return Button {
            if !selected { model?.feedback.select() }
            pick(id)
        } label: {
            HStack(spacing: 6) { label() }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(selected ? Palette.paper : Palette.ink)
                .padding(.leading, id == nil ? 14 : 8)
                .padding(.trailing, 12)
                .frame(minHeight: 44)
                .background(selected ? Palette.ink : Palette.card, in: Capsule())
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(TactilePressStyle(scale: 0.96, dim: 0.9))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension ProjectPicker where Extra == EmptyView {
    init(projects: [Project], picked: UUID?, identifier: String, includesAll: Bool = true, pick: @escaping (UUID?) -> Void) {
        self.init(projects: projects, picked: picked, identifier: identifier, includesAll: includesAll, pick: pick) { _ in EmptyView() }
    }
}
