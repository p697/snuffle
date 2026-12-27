import SnuffleKit
import SwiftUI

/// A separate three-number layout. Tapping another occupied metric swaps the two.
struct FoldedRowEditor: View {
    let project: Project
    let snapshot: ProjectSnapshot
    let multiple: Bool
    @Binding var ids: [String]?
    @Binding var everywhere: Bool
    @State private var dragging: Metric?
    @State private var slot: Position?
    @Environment(\.adaptive) private var adaptive

    private struct Position: Identifiable { let id: Int }

    private var draft: Project {
        var copy = project
        copy.foldedMetricIDs = ids
        return copy
    }

    var body: some View {
        let row = draft.foldedMetrics
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(String(localized: "收起时显示"))
                Spacer()
                if ids != nil {
                    Button("恢复默认") { ids = nil }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.ink2)
                        .accessibilityIdentifier("resetFolded")
                }
            }
            CardGroup {
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { metric in
                        let index = row.firstIndex(of: metric) ?? 0
                        Button { slot = Position(id: index) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 4) {
                                    Text(verbatim: metric.title(in: project)).font(.subheadline)
                                        .lineLimit(2).minimumScaleFactor(0.8)
                                    Image(systemName: "chevron.down").font(.caption2.bold())
                                }
                                .foregroundStyle(Palette.ink2)
                                Text(verbatim: metric.text(snapshot[metric], currency: project.revenueCurrency))
                                    .font(Typeface.title(26)).foregroundStyle(Palette.ink)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            }
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("foldSlot-\(index)")
                        .dragReorder(metric, dragging: $dragging) { from, to in
                            guard let target = row.firstIndex(of: to) else { return }
                            place(from, at: target)
                        }
                    }
                }
                .padding(.vertical, 8)
                if multiple {
                    RowDivider()
                    Toggle("应用到所有项目", isOn: $everywhere)
                        .toggleStyle(InkToggleStyle())
                        .frame(minHeight: 48)
                        .accessibilityIdentifier("foldAll")
                }
            }
        }
        .sheet(item: $slot) { position in
            NavigationStack {
                List(Metric.library.filter { $0.isAvailable(in: project) }, id: \.self) { metric in
                    Button {
                        place(metric, at: position.id)
                        slot = nil
                    } label: {
                        HStack {
                            Text(verbatim: metric.title(in: project))
                            Spacer()
                            if row[position.id] == metric {
                                Image(systemName: "checkmark").font(.body.bold())
                            } else if row.contains(metric) {
                                Image(systemName: "arrow.left.arrow.right").foregroundStyle(Palette.ink2)
                            }
                        }
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("foldMetric-" + metric.id)
                    .listRowBackground(Palette.card)
                }
                .scrollContentBackground(.hidden)
                .background(Palette.paper)
                .navigationTitle("收起时显示")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { slot = nil } } }
            }
            .readableWidth(640, active: adaptive.isRegularWidth)
            .disableVerticalToolbarIfAvailable()
        }
    }

    private func place(_ metric: Metric, at index: Int) {
        var copy = draft
        copy.placeFolded(metric, at: index)
        ids = copy.foldedMetricIDs
    }
}
