import SnuffleKit
import SwiftUI

/// How a project's numbers are counted, in project settings: who counts as a user (the 口径 page) and where revenue
/// comes from (收入从哪来). Which numbers the card shows is the card editor's.
struct MetricsCard: View {
    @Binding var project: Project
    @Environment(AppModel.self) private var model
    @State private var editingCounting = false
    @State private var choosingRevenue = false
    @State private var source = Analytics.CountingSource.manual
    @State private var events: [RevenueEvent]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "口径"))
            CardGroup {
                if project.posthog != nil {
                    Button { editingCounting = true } label: {
                        row(title: String(localized: "用户")) {
                            Text(verbatim: project.countingLine).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                        } value: { EmptyView() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("countingRow")
                    RowDivider()
                }
                Button { choosingRevenue = true } label: {
                    row(title: String(localized: "收入")) {
                        HStack(spacing: 6) {
                            Text(verbatim: project.revenueSourceName).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                            if let event = countedEvent, let reach = project.partialReach(of: event) { ReachTag(surfaces: reach) }
                        }
                    } value: {
                        if let today {
                            Text(verbatim: Metric.revenue.text(today, currency: project.revenueCurrency))
                                .font(Typeface.number(24))
                                .foregroundStyle(Palette.ink)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("revenueRow")
            }
        }
        .task(id: project.posthog?.projectId) {
            guard project.posthog != nil else { return }
            events = try? await model.revenueEvents(for: project)
        }
        .sheet(isPresented: $editingCounting) {
            CountingSheet(project: $project, source: $source)
        }
        .sheet(isPresented: $choosingRevenue) {
            NavigationStack { RevenueSourcePage(project: $project) }
        }
    }

    /// The PostHog event revenue is counted by, as the search found it.
    private var countedEvent: RevenueEvent? {
        guard case .posthogEvent(let event, _) = project.metrics.revenue else { return nil }
        return events?.first { $0.event == event }
    }

    /// Today's revenue as the last refresh counted it, while it is still counted that way.
    private var today: Double? {
        guard project.metrics.revenue != .none,
              model.projects.first(where: { $0.id == project.id })?.metrics.revenue == project.metrics.revenue else { return nil }
        return model.snapshot(project.id)?[.revenue]
    }

    private func row<Detail: View, Value: View>(title: String, @ViewBuilder detail: () -> Detail, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                detail()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            value()
            Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
        }
        .frame(minHeight: 64)
        .contentShape(Rectangle())
    }
}
