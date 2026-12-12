import Foundation

/// Group the dimension on each event before counting. The same person can send several versions in one day.
struct AskGroup: Equatable, Sendable {
    var label: String
    var values: [String]
    var sdk: String?

    static let scope = "React Native and Flutter span systems. To compare with native SDKs, set platform to app:ios (includes iPadOS), app:android, app:mobile (both), a project platform or app:all (no sender filter)."

    static let parameter = ToolParameter("groups", [
        "type": "array",
        "description": "For app_version or property. Up to 5 disjoint groups, 12 values or trailing-* prefixes total. Group events before counting people.",
        "items": [
            "type": "object", "additionalProperties": false,
            "properties": [
                "label": ["type": "string"], "values": ["type": "array", "items": ["type": "string"]],
                "sdk": ["type": ["string", "null"], "description": .string("app_version only. Exact $lib AND version match. Null for any SDK. " + scope)]
            ],
            "required": ["label", "values", "sdk"]
        ]
    ])

    static let only = ToolParameter("groups_only", [
        "type": "boolean",
        "description": "With groups, true limits the population and total to their union. Default false includes unmatched and missing values. Platform still applies."
    ])

    static func read(_ read: ToolArguments, breakdown: AskBreakdown) throws(ToolInvalid) -> [Self] {
        guard read.has("groups") else { return [] }
        guard breakdown == .appVersion || breakdown == .property,
              let rows = read.values["groups"]?.items, (1...5).contains(rows.count) else {
            throw ToolInvalid(detail: "Use 1–5 groups with breakdown app_version or property.")
        }
        var groups: [Self] = []
        var seen: [(value: String, sdk: String?)] = []
        var labels: Set<String> = ["day", "total", AskQueries.other, AskQueries.missing]
        for row in rows {
            guard row.fields?.count == (row["sdk"] == nil ? 2 : 3), let label = row["label"]?.text, safe(label),
                  labels.insert(label.lowercased()).inserted, let raw = row["values"]?.items, !raw.isEmpty,
                  seen.count + raw.count <= 12 else {
                throw ToolInvalid(detail: "Give each group a unique label and at least one value (12 values total, 64 bytes each).")
            }
            var sdk: String?
            if let raw = row["sdk"], raw != .null {
                guard breakdown == .appVersion, let name = raw.text, senderValue(name) else {
                    throw ToolInvalid(detail: "sdk requires app_version and an exact non-empty $lib string (64 bytes max).")
                }
                sdk = name
            }
            // Inside one group the predicate is a union. A family prefix can subsume a
            // literal in that same group. Check overlap only against earlier groups, and
            // keep every supplied value in the input budget even when it is redundant.
            let earlier = seen[...]
            var values: [String] = []
            for value in raw {
                guard let text = value.text, safe(text), text != "*", !text.dropLast().contains("*"),
                      text != AskQueries.missing, text != AskQueries.other,
                      !earlier.contains(where: { prior in
                          (sdk == nil || prior.sdk == nil || prior.sdk == sdk)
                              && (matches(prior.value, text) || matches(text, prior.value))
                      }) else {
                    throw ToolInvalid(detail: "Group values must be disjoint. Only a trailing * denotes a prefix.")
                }
                seen.append((text, sdk))
                if values.contains(where: { matches($0, text) }) { continue }
                values.removeAll { matches(text, $0) }
                values.append(text)
            }
            groups.append(Self(label: label, values: values, sdk: sdk))
        }
        return groups
    }

    static func senderValue(_ value: String) -> Bool {
        safe(value) && !value.contains("*") && !["null", AskQueries.other, AskQueries.missing].contains(value.lowercased())
    }

    private static func safe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.trimmingCharacters(in: .whitespacesAndNewlines) == value
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func matches(_ pattern: String, _ value: String) -> Bool {
        pattern.last == "*" ? value.hasPrefix(pattern.dropLast()) : value == pattern
    }

    static func name(_ value: String, groups: [Self], sdk: String? = nil) -> String {
        guard !groups.isEmpty, value != AskQueries.missing else { return value }
        return groups.first { group in
            (group.sdk == nil || group.sdk == sdk) && group.values.contains { matches($0, value) }
        }?.label ?? AskQueries.other
    }

    static func expression(_ dimension: String, groups: [Self]) -> String {
        guard !groups.isEmpty else { return dimension }
        var parts = ["\(dimension) = \(PostHogQueries.literal(AskQueries.missing))", PostHogQueries.literal(AskQueries.missing)]
        for group in groups {
            let versions = group.values.map { value in
                value.last == "*"
                    ? "startsWith(\(dimension), \(PostHogQueries.literal(String(value.dropLast()))))"
                    : "\(dimension) = \(PostHogQueries.literal(value))"
            }.joined(separator: " OR ")
            if let sdk = group.sdk {
                parts.append("(\(versions)) AND \(PostHogQueries.lib) = \(PostHogQueries.literal(sdk))")
            } else {
                parts.append(versions)
            }
            parts.append(PostHogQueries.literal(group.label))
        }
        parts.append(PostHogQueries.literal(AskQueries.other))
        return "multiIf(\(parts.joined(separator: ", ")))"
    }
}
