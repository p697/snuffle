import SnuffleKit
import SwiftUI

struct FoldedRangePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            option(rolling: false)
            option(rolling: true)
        }
        .padding(.horizontal, 3)
        .background { Capsule().fill(Palette.track).frame(height: 34) }
    }

    private func option(rolling: Bool) -> some View {
        let selected = model.foldedRolling == rolling
        return Button {
            model.selectFoldedRange(rolling: rolling)
        } label: {
            Text(rolling ? "近 24h" : "今日")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Palette.ink : Palette.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 9)
                .frame(minWidth: 44, minHeight: 28)
                .background {
                    if selected { Capsule().fill(Palette.card).shadow(color: .black.opacity(0.09), radius: 2, y: 1) }
                }
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rolling ? Text("折叠卡片，近 24 小时") : Text("折叠卡片，今日"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(rolling ? "fold24h" : "foldToday")
    }
}

/// A nil reading leaves the original metric untouched. Missing rolling data must never show a calendar value.
struct RollingReading {
    let title: String
    let text: String
    let reference: Metric.ReferenceText?

    init?(_ metric: Metric, project: Project, snapshot: ProjectSnapshot?) {
        let traffic = snapshot?.traffic
        let range = traffic?.rollingDay
        let currency = project.revenueCurrency
        if metric == .activeToday, project.card.names[metric.id] == nil {
            title = project.metrics.unit == .install ? String(localized: "活跃安装") : String(localized: "活跃用户")
        } else {
            title = metric.title(in: project)
        }
        if metric.usesRollingDay(in: project) {
            let pair = metric == .pageviews && traffic?.tracksPageviews() == false ? nil : range?[metric]
            text = metric.text(pair?.current, currency: currency)
            if let pair, let previous = pair.previous {
                let before = metric.text(previous, currency: currency)
                reference = Metric.change(pair.current, from: previous)
                    ?? .init(text: String(localized: "前 24h \(before)"), tone: .muted)
            } else {
                reference = range == nil && snapshot != nil ? .init(text: String(localized: "刷新后可见"), tone: .muted) : nil
            }
        } else if metric == .totalUsers {
            text = metric.text(snapshot?[metric], currency: currency)
            reference = range?.firstUsers.map { .init(text: String(localized: "24h \(Format.delta(users: $0))"), tone: .plain) }
        } else if metric == .revenue || metric == .orders {
            text = metric.text(snapshot?[metric], currency: currency)
            reference = .init(text: String(localized: "今日 · UTC"), tone: .muted)
        } else {
            return nil
        }
    }
}
