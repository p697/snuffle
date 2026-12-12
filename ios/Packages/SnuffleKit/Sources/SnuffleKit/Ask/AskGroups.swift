import Foundation

/// Group the dimension on each event before counting. The same person can send several versions in one day.
struct AskGroup: Equatable, Sendable {
    var label: String
    var values: [String]

    static let parameter = ToolParameter("groups", [
        "type": "array",
        "description": "For app_version or property. Up to 5 named groups, 12 exact values or trailing-* prefixes in all. Group before deduplication, e.g. Old: 1.*, 2.*. Unmatched and missing stay separate.",
        "items": [
            "type": "object", "additionalProperties": false,
            "properties": ["label": ["type": "string"], "values": ["type": "array", "items": ["type": "string"]]],
            "required": ["label", "values"]
        ]
    ])

    static func read(_ read: ToolArguments, breakdown: AskBreakdown) throws(ToolInvalid) -> [Self] {
        guard read.has("groups") else { return [] }
        guard breakdown == .appVersion || breakdown == .property,
              let rows = read.values["groups"]?.items, (1...5).contains(rows.count) else {
            throw ToolInvalid(detail: "Use 1–5 groups with breakdown app_version or property.")
        }
        var groups: [Self] = [], seen: [String] = []
        var labels: Set<String> = ["day", "total", AskQueries.other, AskQueries.missing]
        for row in rows {
            guard row.fields?.count == 2, let label = row["label"]?.text, safe(label),
                  labels.insert(label.lowercased()).inserted, let raw = row["values"]?.items, !raw.isEmpty,
                  seen.count + raw.count <= 12 else {
                throw ToolInvalid(detail: "Give each group a unique label and at least one value (12 values total, 64 bytes each).")
            }
            var values: [String] = []
            for value in raw {
                guard let text = value.text, safe(text), text != "*", !text.dropLast().contains("*"),
                      text != AskQueries.missing, text != AskQueries.other,
                      !seen.contains(where: { matches($0, text) || matches(text, $0) }) else {
                    throw ToolInvalid(detail: "Group values must be disjoint. Only a trailing * denotes a prefix.")
                }
                seen.append(text)
                values.append(text)
            }
            groups.append(Self(label: label, values: values))
        }
        return groups
    }

    private static func safe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.trimmingCharacters(in: .whitespacesAndNewlines) == value
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func matches(_ pattern: String, _ value: String) -> Bool {
        pattern.last == "*" ? value.hasPrefix(pattern.dropLast()) : value == pattern
    }

    static func name(_ value: String, groups: [Self]) -> String {
        guard !groups.isEmpty, value != AskQueries.missing else { return value }
        return groups.first { $0.values.contains { matches($0, value) } }?.label ?? AskQueries.other
    }

    static func expression(_ dimension: String, groups: [Self]) -> String {
        guard !groups.isEmpty else { return dimension }
        var parts = ["\(dimension) = \(PostHogQueries.literal(AskQueries.missing))", PostHogQueries.literal(AskQueries.missing)]
        for group in groups {
            parts.append(group.values.map { value in
                value.last == "*"
                    ? "startsWith(\(dimension), \(PostHogQueries.literal(String(value.dropLast()))))"
                    : "\(dimension) = \(PostHogQueries.literal(value))"
            }.joined(separator: " OR "))
            parts.append(PostHogQueries.literal(group.label))
        }
        parts.append(PostHogQueries.literal(AskQueries.other))
        return "multiIf(\(parts.joined(separator: ", ")))"
    }
}
