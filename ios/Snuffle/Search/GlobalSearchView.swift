import SnuffleKit
import SwiftUI

/// Global cross-project search content shown below the expanded top search bar on 总览.
struct GlobalSearchView: View {
    @Bindable var store: GlobalSearchStore
    var openProject: (Project, DashboardRef?) -> Void
    var dismissSearch: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accent) private var accent

    @State private var openedMetric: MetricTarget?
    @State private var openedInsight: InsightTarget?
    @State private var openedPageChart: PageChartTarget?
    @State private var openedWork: WorkTarget?
    @State private var openedReview: ReviewTarget?

    private struct MetricTarget: Identifiable {
        var project: Project
        var metric: Metric
        var id: String { "\(project.id.uuidString):\(metric.id)" }
    }

    private struct InsightTarget: Identifiable {
        var project: Project
        var tile: InsightTile
        var board: DashboardRef?
        var id: String { "\(project.id.uuidString):\(tile.id)" }
    }

    private struct PageChartTarget: Identifiable {
        var project: Project
        var attachment: AskAttachment
        var id: String { attachment.id }
    }

    private struct WorkTarget: Identifiable {
        var project: Project
        var item: WorkItem
        var id: String { "\(project.id.uuidString):\(item.id)" }
    }

    private struct ReviewTarget: Identifiable {
        var project: Project
        var review: Review
        var id: String { review.id }
    }

    var body: some View {
        let currentTerms = store.terms
        let groups = currentTerms.isEmpty ? [] : store.groups(model: model)
        let filters = currentTerms.isEmpty ? [] : store.availableFilters(groups: groups, model: model)
        let activeFilter: GlobalSearchStore.Filter = filters.contains(where: { $0.filter == store.filter }) ? store.filter : .all

        VStack(spacing: 0) {
            if !currentTerms.isEmpty, filters.count > 1 {
                filterStrip(filters, active: activeFilter)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if currentTerms.isEmpty {
                        emptyState
                    } else if activeFilter == .code {
                        codeTabContent(terms: currentTerms)
                    } else {
                        resultsContent(groups: groups, filter: activeFilter, terms: currentTerms)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Palette.paper)
        .sheet(item: $openedMetric) { target in
            MetricSheet(project: target.project, metric: target.metric)
        }
        .sheet(item: $openedInsight) { target in
            SearchInsightSheet(
                project: target.project,
                tile: target.tile,
                board: target.board,
                store: store,
                onOpenBoard: target.board.map { ref in
                    {
                        openedInsight = nil
                        openProject(target.project, ref)
                    }
                },
                onAsk: {
                    openedInsight = nil
                    dismissSearch()
                }
            )
        }
        .sheet(item: $openedPageChart) { target in
            SearchPageChartSheet(
                project: target.project,
                attachment: target.attachment,
                onOpenProject: {
                    openedPageChart = nil
                    openProject(target.project, nil)
                },
                onAsk: {
                    openedPageChart = nil
                    dismissSearch()
                }
            )
        }
        .sheet(item: $openedWork) { target in
            WorkDetailSheet(project: target.project, item: target.item) {
                openedWork = nil
                dismissSearch()
            }
        }
        .sheet(item: $openedReview) { target in
            SearchReviewSheet(project: target.project, review: target.review)
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !store.recent.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SectionLabel(String(localized: "最近搜索"))
                        Spacer()
                        Button("清空") {
                            model.feedback.select()
                            withAnimation(.snappy(duration: 0.2)) { store.clearRecent() }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.mute)
                        .padding(.horizontal, 6)
                        .accessibilityIdentifier("searchClearRecent")
                    }
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(store.recent, id: \.self) { term in
                            Button {
                                model.feedback.select()
                                store.search(term, model: model, immediate: true)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Palette.mute)
                                    Text(verbatim: term)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Palette.ink)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(Palette.card, in: Capsule())
                            }
                            .buttonStyle(TactilePressStyle(scale: 0.96))
                            .contextMenu {
                                Button("移除", systemImage: "trash", role: .destructive) { store.removeRecent(term) }
                            }
                        }
                    }
                }
            }

            let suggestions = quickSuggestions
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(String(localized: "试试搜"))
                    VStack(spacing: 0) {
                        ForEach(Array(suggestions.enumerated()), id: \.element.query) { index, item in
                            if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 44) }
                            Button {
                                model.feedback.select()
                                store.recordRecent(item.query)
                                store.search(item.query, model: model, immediate: true)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Palette.mute)
                                        .frame(width: 20)
                                    Text(verbatim: item.query)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Palette.ink)
                                    Spacer()
                                    Text(verbatim: item.hint)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Palette.mute)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 48)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("searchSuggestion-\(item.query)")
                        }
                    }
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
        }
    }

    private var quickSuggestions: [(query: String, hint: String)] {
        let unlocked = model.projects.filter { !model.isLocked($0) }
        var list: [(String, String)] = []
        if unlocked.contains(where: { $0.posthog != nil }) {
            list.append((String(localized: "留存"), String(localized: "图表与看板")))
            list.append((String(localized: "漏斗"), String(localized: "转化图表")))
        }
        if unlocked.contains(where: { $0.metrics.revenue != .none || $0.revenueCat != nil || $0.stripe != nil }) {
            list.append((String(localized: "收入"), String(localized: "数值与走势")))
        }
        if model.settings.demoMode {
            list.append(("sync", String(localized: "PR · Issue · 评论")))
            list.append(("LUM-212", String(localized: "Linear 单号")))
        } else {
            if unlocked.contains(where: { !$0.links(.github).isEmpty || !$0.links(.linear).isEmpty }) {
                list.append(("bug", String(localized: "PR 与 Issue")))
            }
            if unlocked.contains(where: { !(model.cache.reviews[$0.id] ?? []).isEmpty }) {
                list.append((String(localized: "崩溃"), String(localized: "指标与评论")))
            }
        }
        return Array(list.prefix(5))
    }

    // MARK: Filter strip

    private func filterStrip(_ filters: [(filter: GlobalSearchStore.Filter, count: Int?)], active: GlobalSearchStore.Filter) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.filter) { entry in
                    let on = active == entry.filter
                    Button {
                        model.feedback.select()
                        withAnimation(.snappy(duration: 0.2)) { store.filter = entry.filter }
                        if entry.filter == .code, !store.codeTriggered {
                            store.runCodeSearch(model: model)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: entry.filter.title)
                            if let count = entry.count {
                                Text(verbatim: Format.number(count))
                                    .font(.system(size: 12, weight: .semibold))
                                    .opacity(on ? 0.72 : 0.55)
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? Palette.paper : Palette.ink2)
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .background(on ? Palette.ink : Palette.card, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.96))
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("searchFilter-\(entry.filter.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    // MARK: Results content

    @ViewBuilder
    private func resultsContent(groups: [GlobalSearchStore.ProjectGroup], filter: GlobalSearchStore.Filter, terms: SearchTerms) -> some View {
        if !store.failedSources.isEmpty {
            failedBanner
        }

        let visibleGroups = groups.compactMap { group -> (GlobalSearchStore.ProjectGroup, [GlobalSearchStore.ResultItem])? in
            if group.isLocked { return (group, []) }
            let items = filter == .all ? group.items : group.items.filter { $0.kind == filter }
            return items.isEmpty ? nil : (group, items)
        }
        let hasAnyItem = visibleGroups.contains { !$0.1.isEmpty }

        ForEach(visibleGroups, id: \.0.id) { group, items in
            if group.isLocked {
                lockedProjectRow(group.project)
            } else {
                projectSection(group.project, items: items, filter: filter, terms: terms)
            }
        }

        if store.isLoadingRemote {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在搜索…").font(.system(size: 13)).foregroundStyle(Palette.mute)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        } else if !hasAnyItem {
            Text("没有找到「\(terms.raw)」")
                .font(.system(size: 15))
                .foregroundStyle(Palette.mute)
                .frame(maxWidth: .infinity, minHeight: 96)
        }

        // On-demand GitHub code search card (shown in `全部` when GitHub is connected).
        let hasGitHub = model.projects.contains { !model.isLocked($0) && !$0.links(.github).isEmpty }
        if filter == .all, hasGitHub, terms.allowsRemote {
            if store.codeTriggered {
                codeResultsBlocks(terms: terms)
            } else {
                codePromptCard(query: terms.raw)
            }
        }

        askFallbackCard(query: terms.raw)
    }

    private var failedBanner: some View {
        let names = store.failedSources.map(\.displayName).sorted().joined(separator: "、")
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Palette.warn)
            Text("\(names) 这次没搜到")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.warn)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Palette.warnSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func projectSection(_ project: Project, items: [GlobalSearchStore.ResultItem], filter: GlobalSearchStore.Filter, terms: SearchTerms) -> some View {
        let expanded = filter != .all || store.expandedProjects.contains(project.id)
        let shown = expanded ? items : Array(items.prefix(GlobalSearchStore.collapsedProjectLimit))
        let hiddenCount = items.count - shown.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                ProjectBadge(project: project, size: 18)
                Text(verbatim: project.name)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.ink2)
            }
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 88)
                    }
                    resultRow(item, terms: terms)
                }
                if hiddenCount > 0 {
                    Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 88)
                    Button {
                        model.feedback.select()
                        withAnimation(.snappy(duration: 0.22)) { store.expand(project.id) }
                    } label: {
                        Text("展开其余 \(hiddenCount) 条")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            .padding(.leading, 88)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func lockedProjectRow(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                ProjectBadge(project: project, size: 18)
                Text(verbatim: project.name)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.ink2)
            }
            .padding(.horizontal, 4)
            Button {
                sheets.openPaywall(.projects)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("升级 Pro 搜索全部项目")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                        Text("免费版可搜索前 \(AppModel.freeProjectLimit) 个项目")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.mute)
                    }
                    Spacer()
                    Text(verbatim: "Pro")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.paper)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Palette.ink, in: Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Result row

    private func resultRow(_ item: GlobalSearchStore.ResultItem, terms: SearchTerms) -> some View {
        Button {
            handleTap(item)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                rowThumb(item)
                VStack(alignment: .leading, spacing: 2) {
                    highlightedText(item.title, terms: terms)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(verbatim: item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                    if let snippet = item.snippet, !snippet.isEmpty {
                        highlightedText(snippet, terms: terms)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.mute)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .padding(.top, 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("searchRow-\(item.id)")
        .contextMenu { rowMenu(item) }
        .task(id: item.id) {
            if case .insight(let tile, let project, _, _) = item.payload {
                await store.needInsight(tile, project: project, model: model)
            }
        }
    }

    @ViewBuilder
    private func rowThumb(_ item: GlobalSearchStore.ResultItem) -> some View {
        switch item.payload {
        case .project(let project):
            ProjectBadge(project: project, size: 32)
                .frame(width: 64, height: 48)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .metric(let metric, let project):
            let snapshot = model.snapshot(project.id)
            let value = metric.text(snapshot?[metric], currency: project.revenueCurrency)
            let reference = metric.reference(in: snapshot, compact: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: value)
                    .font(Typeface.number(18))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if let reference {
                    Text(verbatim: reference.text)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(reference.tone.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: 64, height: 48, alignment: .leading)
            .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .pageChart(let attachment, _):
            let thumb = attachment.thumb(in: model)
            chartThumbBox(value: thumb?.value, figure: thumb?.figure, computing: false)

        case .insight(let tile, let project, _, _):
            let shape = store.shape(for: tile, project: project, model: model)
            let thumb = shape.map { AskThumb($0, zone: project.zone) }
            let computing = shape == nil && store.isComputing(tile, project: project, model: model)
            chartThumbBox(value: thumb?.value, figure: thumb?.figure, computing: computing)

        case .board:
            Image(systemName: "rectangle.grid.2x2")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(width: 64, height: 48)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .work(let work, _):
            workThumb(work)

        case .review(let review, _):
            let bad = review.rating <= 2
            VStack(spacing: 1) {
                Text(verbatim: "\(review.rating)★")
                    .font(Typeface.number(18))
                    .foregroundStyle(bad ? Palette.bad : Palette.ink)
                Text("评论")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(bad ? Palette.bad.opacity(0.8) : Palette.ink2)
            }
            .frame(width: 64, height: 48)
            .background(bad ? Palette.badSoft : Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func chartThumbBox(value: String?, figure: AskThumb.Figure?, computing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if computing {
                RoundedRectangle(cornerRadius: 4).fill(Palette.line).frame(width: 38, height: 14).modifier(Pulse())
                RoundedRectangle(cornerRadius: 4).fill(Palette.line).frame(width: 48, height: 10).modifier(Pulse())
            } else {
                if let value {
                    Text(verbatim: value)
                        .font(Typeface.number(16))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                if let figure {
                    AskThumbFigure(figure: figure).frame(height: value == nil ? 28 : 13)
                } else if value == nil {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.metaIcon)
                        .foregroundStyle(Palette.mute)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 64, height: 48, alignment: .leading)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func workThumb(_ work: WorkItem) -> some View {
        let lower = (work.state ?? "").lowercased()
        let style: (tag: String, fg: Color, bg: Color) = {
            if work.source == .linear {
                let urgent = work.priority == 1 || lower.contains("progress")
                return ("Linear", urgent ? Palette.warn : Palette.ink2, urgent ? Palette.warnSoft : Palette.pill)
            }
            if work.kind == .release {
                return ("Rel", Color(light: 0x2F6FDB, dark: 0x6EA0F5), Color(light: 0xE6EFFD, dark: 0x1B2740))
            }
            if lower == "merged" {
                return ("Merged", Color(light: 0x7B4BA8, dark: 0xB58CE0), Color(light: 0xF1E9FA, dark: 0x2A1F38))
            }
            if lower == "open" {
                return (work.kind == .pullRequest ? "PR" : "Issue", Palette.up, Palette.upSoft)
            }
            return (work.kind == .pullRequest ? "PR" : "Issue", Palette.ink2, Palette.pill)
        }()
        let shortRef = work.ref.split(separator: "#").last.map { work.ref.contains("#") ? "#\($0)" : String($0) } ?? work.ref
        return VStack(spacing: 1) {
            Text(verbatim: style.tag)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(style.fg.opacity(0.85))
                .lineLimit(1)
            Text(verbatim: shortRef)
                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                .foregroundStyle(style.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(.horizontal, 4)
        .frame(width: 64, height: 48)
        .background(style.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: On-demand GitHub code search

    @ViewBuilder
    private func codeTabContent(terms: SearchTerms) -> some View {
        if !store.codeTriggered {
            codePromptCard(query: terms.raw)
        } else {
            codeResultsBlocks(terms: terms)
        }
        askFallbackCard(query: terms.raw)
    }

    private func codePromptCard(query: String) -> some View {
        Button {
            model.feedback.tap()
            store.runCodeSearch(model: model)
        } label: {
            HStack(spacing: 12) {
                Text(verbatim: "</>")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 34, height: 34)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("在 GitHub 代码里搜「\(query)」")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text("按需查找代码文件与埋点")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mute)
                }
                Spacer(minLength: 8)
                Text("搜索")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Palette.pill, in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
        }
        .buttonStyle(TactilePressStyle(scale: 0.98))
        .accessibilityIdentifier("searchCodeTrigger")
    }

    @ViewBuilder
    private func codeResultsBlocks(terms: SearchTerms) -> some View {
        if store.codeLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在搜代码…").font(.system(size: 13)).foregroundStyle(Palette.mute)
            }
            .padding(.horizontal, 4)
        } else if let error = store.codeError {
            ErrorText(text: error)
        } else if store.codeHits.isEmpty {
            Text("代码里没有找到「\(terms.raw)」")
                .font(.system(size: 14))
                .foregroundStyle(Palette.mute)
                .frame(maxWidth: .infinity, minHeight: 72)
        } else {
            ForEach(store.codeHits, id: \.project.id) { entry in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        ProjectBadge(project: entry.project, size: 18)
                        Text(verbatim: entry.project.name + " · " + String(localized: "代码"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Palette.ink2)
                    }
                    .padding(.horizontal, 4)
                    VStack(spacing: 0) {
                        ForEach(Array(entry.hits.enumerated()), id: \.element.id) { index, hit in
                            if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 14) }
                            Button {
                                Analytics.searchResultOpened(kind: .code, remote: true)
                                if let url = hit.url {
                                    openURL(url)
                                } else {
                                    dismissSearch()
                                    _ = ask.ask(String(localized: "帮我看看代码文件 \(hit.path) 里和「\(terms.raw)」相关的实现"), about: entry.project.id, from: .search)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        Text(verbatim: hit.path)
                                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                                            .foregroundStyle(Palette.ink)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(verbatim: hit.repository)
                                            .font(.system(size: 11))
                                            .foregroundStyle(Palette.mute)
                                            .lineLimit(1)
                                    }
                                    if let fragment = hit.lines.first?.trimmingCharacters(in: .whitespacesAndNewlines), !fragment.isEmpty {
                                        Text(verbatim: fragment)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(Palette.ink2)
                                            .lineLimit(3)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(8)
                                            .background(Palette.pill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("searchCodeHit-\(hit.path)")
                        }
                    }
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
        }
    }

    // MARK: Ask fallback

    private func askFallbackCard(query: String) -> some View {
        Button {
            store.recordRecent(query)
            Analytics.searchResultOpened(kind: .askFallback, remote: false)
            dismissSearch()
            _ = ask.ask(String(localized: "帮我查一下所有项目里和「\(query)」相关的数据"), about: nil, from: .search)
        } label: {
            HStack(spacing: 12) {
                AskIcon(size: 16)
                    .foregroundStyle(Palette.onAccent)
                    .frame(width: 34, height: 34)
                    .background(accent, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("让问问查一下「\(query)」")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.stripText)
                        .lineLimit(1)
                    Text("跨项目分析数值、现算图表或关联改动")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.stripMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.stripMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Palette.strip, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("searchAskFallback")
    }

    // MARK: Tap & Context Menu

    private func handleTap(_ item: GlobalSearchStore.ResultItem) {
        model.feedback.select()
        store.recordRecent(store.query)
        switch item.payload {
        case .project(let project):
            Analytics.searchResultOpened(kind: .project, remote: false)
            openProject(project, nil)
        case .metric(let metric, let project):
            Analytics.searchResultOpened(kind: .metric, remote: false)
            openedMetric = MetricTarget(project: project, metric: metric)
        case .pageChart(let attachment, let project):
            Analytics.searchResultOpened(kind: .chart, remote: false)
            openedPageChart = PageChartTarget(project: project, attachment: attachment)
        case .insight(let tile, let project, let board, _):
            Analytics.searchResultOpened(kind: .chart, remote: item.isRemote)
            openedInsight = InsightTarget(project: project, tile: tile, board: board)
        case .board(let summary, let project):
            Analytics.searchResultOpened(kind: .board, remote: false)
            openProject(project, summary.ref)
        case .work(let work, let project):
            Analytics.searchResultOpened(kind: work.source == .github ? .github : .linear, remote: true)
            openedWork = WorkTarget(project: project, item: work)
        case .review(let review, let project):
            Analytics.searchResultOpened(kind: .review, remote: false)
            openedReview = ReviewTarget(project: project, review: review)
        }
    }

    @ViewBuilder
    private func rowMenu(_ item: GlobalSearchStore.ResultItem) -> some View {
        switch item.payload {
        case .metric(let metric, let project):
            if let snapshot = model.snapshot(project.id) {
                AskThisButton(
                    title: "问问这个数",
                    entry: .search,
                    item: { .cardNumber(metric, label: metric.title(in: project), text: metric.text(snapshot[metric], currency: project.revenueCurrency), project: project, snapshot: snapshot) },
                    suggestions: { AskWays.number },
                    onAsk: dismissSearch
                )
            }
        case .insight(let tile, let project, let board, _):
            AskThisButton(
                title: "问问这张图",
                entry: .search,
                item: { AskAttachment.dashboardChart(tile, name: item.title, result: store.result(for: tile, project: project, model: model), project: project.id) },
                suggestions: { InsightCard.suggestions(for: store.shape(for: tile, project: project, model: model)) },
                onAsk: dismissSearch
            )
            if let board {
                Button("打开所在看板", systemImage: "rectangle.grid.2x2") { openProject(project, board) }
            }
            if let url = model.posthogURL(tile, in: project) {
                Button("在 PostHog 打开", systemImage: "safari") { openURL(url) }
            }
        case .work(let work, let project):
            Button("问问这条", image: .askBubble) {
                dismissSearch()
                _ = ask.ask(String(localized: "帮我看看 \(work.ref)「\(work.title)」的具体情况和影响"), about: project.id, from: .search)
            }
            if let url = work.url {
                Button(work.source == .github ? "在 GitHub 打开" : "在 Linear 打开", systemImage: "safari") { openURL(url) }
            }
        case .board(let summary, let project):
            Button("打开看板", systemImage: "rectangle.grid.2x2") { openProject(project, summary.ref) }
        case .project(let project):
            Button("打开项目", systemImage: "arrow.forward") { openProject(project, nil) }
        case .pageChart, .review:
            EmptyView()
        }
    }

    // MARK: Highlighting

    private func highlightedText(_ text: String, terms: SearchTerms) -> Text {
        let ranges = SearchMatch.highlightRanges(in: text, terms: terms)
        guard !ranges.isEmpty else { return Text(verbatim: text) }
        var attributed = AttributedString(text)
        let wash = accent.opacity(scheme == .dark ? 0.30 : 0.50)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].backgroundColor = wash
            }
        }
        return Text(attributed)
    }
}

// MARK: Detail sheets

private struct SearchInsightSheet: View {
    var project: Project
    var tile: InsightTile
    var board: DashboardRef?
    var store: GlobalSearchStore
    var onOpenBoard: (() -> Void)?
    var onAsk: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shape = store.shape(for: tile, project: project, model: model)
        let result = store.result(for: tile, project: project, model: model)
        let failure = tile.dashboard.id > 0
            ? (model.dashboardRun(for: project, tile.dashboard).failures[tile.id] ?? store.insightFailures[tile.id])
            : store.insightFailures[tile.id]

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    InsightCard(
                        project: project, tile: tile, shape: shape, failure: failure,
                        name: tile.name, result: result, showsAskCorner: false, onAsk: { dismiss(); onAsk() }
                    )
                    if let detail = tile.detail, !detail.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("说明")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Palette.ink2)
                            Text(verbatim: detail)
                                .font(.system(size: 14))
                                .foregroundStyle(Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    if let board, let onOpenBoard {
                        Button {
                            dismiss()
                            onOpenBoard()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "rectangle.grid.2x2")
                                    .font(.rowIcon)
                                    .foregroundStyle(Palette.ink)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("打开所在看板")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(Palette.ink)
                                    Text(verbatim: DashboardShelf.name(board.name, in: project.name))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Palette.ink2)
                                }
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .font(.metaIcon)
                                    .foregroundStyle(Palette.mute)
                            }
                            .padding(14)
                            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("searchOpenContainingBoard")
                    }
                }
                .padding(16)
            }
            .background(Palette.paper)
            .safeAreaInset(edge: .bottom) {
                AskSheetButton(title: "问问这张图", identifier: "searchAskTile") {
                    let item = AskAttachment.dashboardChart(tile, name: tile.name, result: result, project: project.id)
                    let ways = InsightCard.suggestions(for: shape)
                    dismiss()
                    onAsk()
                    ask.take(item, suggestions: ways, from: .search, onAsk: false)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
            .task(id: tile.id) {
                await store.needInsight(tile, project: project, model: model)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct SearchPageChartSheet: View {
    var project: Project
    var attachment: AskAttachment
    var onOpenProject: () -> Void
    var onAsk: () -> Void
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AskAttachmentPreview(attachment: attachment)
                    Button {
                        dismiss()
                        onOpenProject()
                    } label: {
                        HStack(spacing: 10) {
                            ProjectBadge(project: project, size: 22)
                            Text("打开 \(project.name)")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Palette.ink)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.metaIcon)
                                .foregroundStyle(Palette.mute)
                        }
                        .padding(14)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .background(Palette.paper)
            .safeAreaInset(edge: .bottom) {
                AskSheetButton(title: "问问这张图", identifier: "searchAskPageChart") {
                    dismiss()
                    onAsk()
                    ask.take(attachment, suggestions: AskWays.days(attachment.chart?.points.map(\.value) ?? []), from: .search, onAsk: false)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct SearchReviewSheet: View {
    var project: Project
    var review: Review
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @Environment(\.dismiss) private var dismiss
    @State private var replying = false

    var body: some View {
        NavigationStack {
            ScrollView {
                ReviewCard(review: review, project: project, showsProject: true) {
                    if review.canReply {
                        replying = true
                    } else if !model.settings.demoMode {
                        dismiss()
                        sheets.openSignIn(to: .appStore, of: project)
                    }
                }
                .padding(16)
            }
            .background(Palette.paper)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
            .sheet(isPresented: $replying) {
                ReplyView(review: review)
            }
        }
        .presentationDetents([.medium, .large])
    }
}
