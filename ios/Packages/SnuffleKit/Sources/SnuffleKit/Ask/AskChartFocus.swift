import Foundation

extension AskAttachment {
    /// Only a chart the person explicitly attached has a selection. Keep it with the local snapshot so reopening
    /// the draft or retrying sends what they picked, even when the graph has since been redrawn.
    public var selection: JSONValue? {
        guard kind == .answerChart || kind == .screenChart else { return nil }
        return values?["selection"]
    }

    /// One condition for all attachments sharing a date. A compact history mention omits the row itself.
    public var selectionCondition: JSONValue? {
        if let day = selection?["date"] { return ["date": day] }
        return selection
    }

    /// The original chart and query always travel together. Clearing a selection leaves both intact.
    public func withoutSelection() -> Self { selecting(nil) }

    public func focused(onDate date: String, panel: AskExploration.Panel? = nil) -> Self {
        guard let chart, AskDay(date)?.description == date else { return withoutSelection() }
        let matches: Bool
        switch chart.kind {
        case .trend:
            matches = chart.points.suffix(AskVisual.maxDays).contains { $0.label == date }
        case .insight:
            // A verified day panel may come from a PostHog series or a SQL table.
            guard let result = chart.result else { return withoutSelection() }
            matches = result.rows.prefix(AskVisual.maxDays).contains { $0.first?.text == date } ||
                result.series.first?.labels.prefix(AskVisual.maxDays).contains(date) == true
        default: return withoutSelection()
        }
        guard matches else { return withoutSelection() }
        var selected: [String: JSONValue] = ["date": .string(date)]
        // A grouped read may draw a total in its original chart. Keep the one row from the verified
        // panel for the two groups the person saw, instead of inferring them from that total.
        if let panel {
            guard panel.style == .days, (1...2).contains(panel.labels.count),
                  let row = panel.rows.prefix(14).first(where: { $0.label == date }),
                  row.values.count == panel.labels.count, row.values.allSatisfy(\.isFinite) else { return withoutSelection() }
            selected["series"] = .array(zip(panel.labels, row.values).map { ["name": .string($0), "value": .number($1)] })
            if panel.money, let currency = panel.currency { selected["currency"] = .string(currency) }
        }
        return selecting(.object(selected))
    }

    public func focused(onRetentionDay day: Int) -> Self {
        guard let chart, chart.kind == .retention, chart.retention?.period == "Day", day > 0,
              chart.retentionDays?.contains(where: { $0.day == day && $0.eligible > 0 }) == true else { return withoutSelection() }
        return selecting(["retentionDay": .number(Double(day))])
    }

    /// Dates are inclusive calendar days from the chart's own source. Use wire names for metric and source.
    public func focusedOnComparison(
        currentFrom: String, currentTo: String, comparedFrom: String, comparedTo: String,
        metric: String, currency: String, source: String, dailyAverage: Bool = false
    ) -> Self {
        guard [currentFrom, currentTo, comparedFrom, comparedTo].allSatisfy({ AskDay($0)?.description == $0 }),
              currentFrom <= currentTo, comparedFrom <= comparedTo,
              [metric, source].allSatisfy(Self.isWireName), currency.utf8.count == 3,
              currency.utf8.allSatisfy({ (65...90).contains($0) }) else { return withoutSelection() }
        return selecting([
            "currentFrom": .string(currentFrom), "currentTo": .string(currentTo),
            "comparedFrom": .string(comparedFrom), "comparedTo": .string(comparedTo),
            "metric": .string(metric), "currency": .string(currency), "source": .string(source), "dailyAverage": .bool(dailyAverage)
        ])
    }

    private static func isWireName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    private func selecting(_ selection: JSONValue?) -> Self {
        guard kind == .answerChart || kind == .screenChart, selection != self.selection,
              values == nil || values?.fields != nil else { return self }
        var copy = self
        var fields = values?.fields ?? [:]
        fields["selection"] = selection
        copy.values = fields.isEmpty && kind == .answerChart ? nil : .object(fields)
        return copy
    }
}
