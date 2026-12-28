import SnuffleKit
import SwiftUI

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
