import SnuffleKit
import SwiftUI

/// Words a day's or a week's refreshes.
@MainActor
struct RecapText {
    private var currencies: [UUID: String]

    init(_ model: AppModel) {
        currencies = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id, $0.revenueCurrency) })
    }

    /// "次刷新", "refreshes": what a big number beside it counts, so its own number is left out of the phrase.
    static func refreshes(_ count: Int) -> String {
        String(localized: "\(count) 次刷新", comment: "A count of refreshes. The number is taken out and drawn big beside the rest, so keep it first or last.")
            .replacing(/\d[\d.,\u{66C}\u{202F}\u{A0}]*/, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    static func hits(_ count: Int) -> String {
        String(localized: "\(count) 次有收获", comment: "How many of the refreshes found something new (users, a sale, a review).")
    }

    static func newUsers(_ count: Int) -> String {
        count < 0 ? Format.delta(users: count) : String(localized: "+\(count) 新用户", comment: "New users a day or a refresh brought.")
    }

    /// "+3 人": the same where there is little room.
    static func people(_ count: Int) -> String {
        count < 0 ? Format.delta(users: count) : String(localized: "+\(count) 人", comment: "New users one refresh brought, on a narrow receipt line. Very short.")
    }

    static var nothing: String { String(localized: "空手", comment: "On a receipt of refreshes: this refresh found nothing new. Short, playful.") }

    /// "+$44.96", or an amount per currency.
    func money(_ sums: [UUID: Double]) -> String? {
        let byCurrency = sums.reduce(into: [String: Double]()) { $0[currencies[$1.key] ?? "USD", default: 0] += $1.value }
            .filter { abs($0.value) >= 0.005 }
        guard !byCurrency.isEmpty else { return nil }
        return byCurrency.sorted { $0.value > $1.value }.map { Format.delta(money: $0.value, currency: $0.key) }.joined(separator: " · ")
    }

    /// What one refresh brought from one project.
    func find(_ find: RefreshFind) -> String {
        var parts: [String] = []
        if find.users != 0 { parts.append(Self.newUsers(find.users)) }
        if let money = money([find.project: find.money]) {
            parts.append(money)
        } else if find.orders > 0 {
            parts.append(Self.sale)
        }
        parts += find.stars.map(Self.review)
        parts += Self.others(find).map { $0.metric.title + " " + $0.text }
        return parts.joined(separator: " · ")
    }

    static var sale: String { String(localized: "开单", comment: "A sale came in; stands where the amount would.") }
    static func review(_ stars: Int) -> String { "★ \(stars)" }

    static func others(_ find: RefreshFind) -> [(metric: Metric, text: String)] {
        find.others.compactMap { id, change in Metric(id: id).map { ($0, "+" + $0.text(change)) } }.sorted { $0.0.id < $1.0.id }
    }

    /// "+53 新用户 · +$44.96".
    func total(_ users: Int, _ money: [UUID: Double], sales: Int, masked: Bool = false) -> String {
        let sum = masked ? (sales > 0 ? Self.sale : nil) : self.money(money)
        return [users != 0 || sum == nil ? Self.newUsers(users) : nil, sum].compactMap(\.self).joined(separator: " · ")
    }

    func total(_ recap: DayRecap, masked: Bool = false) -> String { total(recap.users, recap.money, sales: recap.sales, masked: masked) }

    // MARK: The picture shared

    func title(_ recap: DayRecap, today: Bool) -> String {
        let count = recap.looks.count
        return today ? String(localized: "今天刷了 \(count) 次", comment: "Title of a shared picture: how many times the person refreshed today.")
            : String(localized: "刷了 \(count) 次", comment: "Title of a shared picture: how many times the person refreshed on the day under it.")
    }

    func lines(_ recap: DayRecap, masked: Bool) -> [ShareContent.ReceiptLine] {
        recap.moments.map { moment in
            let look = moment.look
            let label: String, value: String
            switch moment.kind {
            case .first: label = String(localized: "第一次刷新")
            case .firstSale: label = String(localized: "第 \(look.id) 次，第一单", comment: "On a day's receipt: which refresh of the day brought the first sale.")
            case .best: label = String(localized: "最爽的一次", comment: "On a day's receipt: the refresh that brought the most.")
            case .crowd: label = String(localized: "来人最多", comment: "On a day's receipt: the refresh that brought the most new users.")
            case .dry: label = String(localized: "连着空手", comment: "On a day's receipt: the longest run of refreshes that found nothing; its count is beside it.")
            case .last: label = String(localized: "最后一次")
            }
            switch moment.kind {
            case .dry(let count): value = "× \(count)"
            case .crowd: value = Self.people(look.users)
            default: value = self.value(look, masked: masked)
            }
            return .init(time: Format.clock(look.at, in: look.zone), label: label, value: value, best: moment.kind == .best)
        }
    }

    /// A refresh in one piece: its money, else its new users, else a review.
    private func value(_ look: RefreshLook, masked: Bool) -> String {
        if look.isSale { return masked ? Self.sale : money(look.money) ?? Self.sale }
        if look.users > 0 { return Self.people(look.users) }
        if let stars = look.stars.max() { return Self.review(stars) }
        return look.finds.lazy.flatMap(Self.others).first?.text ?? Self.nothing
    }
}
