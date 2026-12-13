import SnuffleKit
import SwiftUI

/// Every PostHog dashboard of a project: the starred ones (the page's chips), the ones pinned in PostHog, the rest,
/// and those PostHog made itself folded away. A star adds a dashboard to the chips; a row opens it on the page.
struct AllBoardsView: View {
    var project: Project
    var open: (DashboardRef) -> Void
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var tag: String?
    @State private var expanded: Set<Group> = []
    @State private var failure: String?
    @State private var reloading = false

    enum Group: Hashable { case pinned, other, generated }

    private var list: [DashboardSummary]? { model.dashboardLists[project.id] }
    private var starred: [DashboardRef] { model.shelf(for: project) ?? [] }
    private var filtering: Bool { !query.isEmpty || tag != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let list {
                    let choices = tags(list)
                    if !choices.isEmpty { tagPicker(choices) }
                    sections(list)
                } else if let failure {
                    ErrorText(text: failure)
                    Button("再试一次") { Task { await load() } }.font(.system(size: 15, weight: .bold))
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(16)
        }
        .pullToRefresh {
            guard !reloading else { return }
            reloading = true
            Task {
                await load(again: true)
                reloading = false
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper)
        .navigationTitle(list.map { String(localized: "看板 \($0.count)") } ?? String(localized: "看板"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("搜索"))
        .toolbar {
            if reloading { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
        }
        .task { await load() }
    }

    private func load(again: Bool = false) async {
        do {
            _ = try await model.listDashboards(project, again: again)
            failure = nil
        } catch {
            if !Task.isCancelled { failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    // MARK: Tags

    /// The tags more than one dashboard carries, most used first.
    private func tags(_ list: [DashboardSummary]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for dashboard in list where !dashboard.generated {
            for tag in Set(dashboard.tags) { counts[tag, default: 0] += 1 }
        }
        return counts.filter { $0.value > 1 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8).map { ($0.key, $0.value) }
    }

    private func tagPicker(_ choices: [(name: String, count: Int)]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tagChip(String(localized: "全部"), count: nil, value: nil)
                ForEach(choices, id: \.name) { tagChip($0.name, count: $0.count, value: $0.name) }
            }
        }
        .scrollClipDisabled()
    }

    private func tagChip(_ title: String, count: Int?, value: String?) -> some View {
        let on = tag == value
        return Button {
            model.feedback.select()
            withAnimation(.snappy(duration: 0.22)) { tag = value }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title)
                if let count { Text(Format.number(count)).opacity(0.6).font(.system(size: 12, weight: .semibold)) }
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(on ? Palette.card : Palette.ink)
            .padding(.horizontal, 13)
            .frame(minHeight: 34)
            .background(on ? Palette.ink : Palette.card, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.95))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Sections

    private func matches(_ dashboard: DashboardSummary) -> Bool {
        if let tag, !dashboard.tags.contains(tag) { return false }
        guard !query.isEmpty else { return true }
        return dashboard.name.localizedCaseInsensitiveContains(query) || dashboard.tags.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    @ViewBuilder
    private func sections(_ list: [DashboardSummary]) -> some View {
        let starredIds = Set(starred.map(\.id))
        let byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recent: (DashboardSummary, DashboardSummary) -> Bool = { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
        let favorites = starred.compactMap { byId[$0.id] }.filter(matches)
        let pinned = list.filter { $0.pinned && !$0.generated && !starredIds.contains($0.id) && matches($0) }.sorted(by: recent)
        let other = list.filter { !$0.pinned && !$0.generated && !starredIds.contains($0.id) && matches($0) }.sorted(by: recent)
        let generated = list.filter { $0.generated && !starredIds.contains($0.id) && matches($0) }.sorted(by: recent)
        if !favorites.isEmpty { section(String(localized: "常看"), rows: favorites, group: nil, limit: nil) }
        if !pinned.isEmpty { section(String(localized: "置顶"), rows: pinned, group: .pinned, limit: 6) }
        if !other.isEmpty { section(String(localized: "其他"), rows: other, group: .other, limit: 4) }
        if !generated.isEmpty { generatedSection(generated) }
        if favorites.isEmpty && pinned.isEmpty && other.isEmpty && generated.isEmpty {
            Text(list.isEmpty ? "这个项目在 PostHog 里还没有看板" : "没有对得上的看板")
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink2)
                .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func section(_ title: String, rows: [DashboardSummary], group: Group?, limit: Int?) -> some View {
        let shown = filtering || group.map(expanded.contains) == true ? rows : Array(rows.prefix(limit ?? rows.count))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: title).font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink2)
                if group != nil { Text(Format.number(rows.count)).font(.system(size: 12)).foregroundStyle(Palette.mute) }
            }
            .padding(.horizontal, 4)
            .padding(.top, 6)
            LazyVStack(spacing: 0) {
                ForEach(shown) { dashboard in
                    VStack(spacing: 0) {
                        row(dashboard)
                        if dashboard.id != shown.last?.id || shown.count < rows.count { Divider().overlay(Palette.line).padding(.leading, 44) }
                    }
                }
                if shown.count < rows.count, let group {
                    Button {
                        model.feedback.select()
                        withAnimation(.snappy(duration: 0.25)) { expanded.insert(group) }
                    } label: {
                        Text("还有 \(rows.count - shown.count) 个")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .padding(.leading, 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.98))
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 12)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    /// PostHog's own dashboards (one per feature flag and the like), folded into one line until opened.
    @ViewBuilder
    private func generatedSection(_ rows: [DashboardSummary]) -> some View {
        if expanded.contains(.generated) || filtering {
            section(String(localized: "自动生成"), rows: rows, group: nil, limit: nil)
        } else {
            Button { expanded.insert(.generated) } label: {
                HStack {
                    Text("自动生成 \(rows.count)")
                    Spacer()
                    Image(systemName: "chevron.down").font(.metaIcon)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.mute)
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
    }

    private func row(_ dashboard: DashboardSummary) -> some View {
        let on = starred.contains { $0.id == dashboard.id }
        return HStack(spacing: 0) {
            Button {
                model.star(dashboard.ref, !on, in: project)
            } label: {
                Image(systemName: on ? "star.fill" : "star")
                    .font(.rowIcon)
                    .foregroundStyle(on ? Color(hex: 0xF5C400) : Palette.faint)
                    .frame(width: 40, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? Text("移出常看") : Text("加入常看"))
            .accessibilityIdentifier("star-\(dashboard.id)")
            Button { open(dashboard.ref) } label: {
                HStack(spacing: 8) {
                    Text(verbatim: DashboardShelf.name(dashboard.name, in: project.name))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    if dashboard.primary {
                        Text("主看板")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Palette.card)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Palette.ink, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .fixedSize()
                    }
                    Spacer(minLength: 8)
                    if let seen = dashboard.lastSeen {
                        Text(verbatim: Self.seen(seen)).font(.system(size: 12)).foregroundStyle(Palette.mute).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("board-\(dashboard.id)")
        }
    }

    /// When the dashboard was last opened: "今天", "昨天", else the day.
    static func seen(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "今天") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: "昨天") }
        return Format.day(date)
    }
}
