import SnuffleKit
import SwiftUI

extension ReportingZone {
    var title: String {
        switch self {
        case .postHog: String(localized: "跟随 PostHog")
        case .fixed("Asia/Shanghai"): String(localized: "北京时间")
        case .fixed(let name): name.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// One picker for the workspace and a project's optional override. Nothing is written to PostHog.
struct ReportingZonePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptive) private var adaptive
    @State private var search = ""
    let selection: ReportingZone?
    var inherited: ReportingZone?
    var source: String?
    let select: (ReportingZone?) -> Void

    private static let cities = TimeZone.knownTimeZoneIdentifiers.filter { $0 != "UTC" && $0 != "Asia/Shanghai" }.sorted()
    private var choices: [ReportingZone] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = [ReportingZone.utc, .fixed("Asia/Shanghai"), .postHog] + Self.cities.map(ReportingZone.fixed)
        guard !query.isEmpty else { return all }
        return all.filter { zone in
            zone.title.localizedCaseInsensitiveContains(query) || subtitle(zone).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty {
                    Section {
                        if let inherited { row(nil, detail: inherited.title) }
                        row(.utc, detail: nil)
                        row(.fixed("Asia/Shanghai"), detail: "UTC+8")
                        row(.postHog, detail: source)
                    } footer: {
                        Text("只影响 Snuffle 的统计。RevenueCat 和 Stripe 仍按 UTC 计日。")
                    }
                }
                Section {
                    ForEach(search.isEmpty ? Self.cities.map(ReportingZone.fixed) : choices, id: \.self) { zone in
                        row(zone, detail: subtitle(zone))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.paper)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("统计时区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .readableWidth(640, active: adaptive.isRegularWidth)
        .disableVerticalToolbarIfAvailable()
        .background(Palette.paper.ignoresSafeArea())
    }

    private func subtitle(_ zone: ReportingZone) -> String {
        guard case .fixed(let id) = zone, let timeZone = TimeZone(identifier: id) else { return source ?? "" }
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = timeZone
        formatter.dateFormat = "VVV · ZZZZ"
        return formatter.string(from: .now)
    }

    private func identifier(_ zone: ReportingZone?) -> String {
        switch zone {
        case nil: "inherit"
        case .postHog: "posthog"
        case .fixed(let id): id
        }
    }

    private func row(_ zone: ReportingZone?, detail: String?) -> some View {
        let title = zone?.title ?? String(localized: "跟随全局设置")
        return Button {
            select(zone)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.body.weight(.medium)).foregroundStyle(Palette.ink)
                    if let detail, !detail.isEmpty {
                        Text(verbatim: detail).font(.footnote).foregroundStyle(Palette.ink2)
                    }
                }
                Spacer()
                if selection == zone {
                    Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(Palette.ink)
                }
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Palette.card)
        .accessibilityAddTraits(selection == zone ? .isSelected : [])
        .accessibilityIdentifier("zone-" + identifier(zone))
    }
}
