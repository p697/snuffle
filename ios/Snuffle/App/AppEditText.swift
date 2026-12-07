import SnuffleKit
import SwiftUI

/// How a change to the app reads (`AppEdit`), on 问问's change card and in 改动记录: each field by the name its screen
/// gives it, from what it was to what it became, with numbers, colours and services named as the app names them.
enum AppEditText {
    /// What the change is to: "外观", "总览", a project's card or the project.
    static func title(_ edit: AppEdit, in state: AppState) -> String {
        let project = state.project(edit.projectId)?.name ?? String(localized: "已删除的项目")
        switch edit.part {
        case .appearance: return String(localized: "外观")
        case .home: return String(localized: "总览")
        case .card: return String(localized: "\(project) 的卡片", comment: "A change log entry's title: the project's card on the overview.")
        case .project: return project
        case .counting: return String(localized: "\(project) 的口径", comment: "A change log entry's title: how the project counts.")
        }
    }

    static func symbol(_ part: AppPart) -> String {
        switch part {
        case .appearance: "paintpalette"
        case .home: "square.stack"
        case .card: "rectangle.grid.1x2"
        case .project: "folder"
        case .counting: "ruler"
        }
    }

    /// A field's name, as its screen has it.
    static func label(_ part: AppPart, _ key: String) -> String {
        switch (part, key) {
        case (.appearance, "theme"): String(localized: "主题")
        case (.appearance, "accent"): String(localized: "高亮色")
        case (.appearance, "haptics"): String(localized: "触感反馈")
        case (.appearance, "sound"): String(localized: "提示音")
        case (.appearance, "refresh_on_open"): String(localized: "打开 App 时自动刷新")
        case (.appearance, "quiet_sources"): String(localized: "连不上时不提醒")
        case (.home, "order"): String(localized: "顺序")
        case (.home, "todo_hidden"): String(localized: "收起待你处理")
        case (.home, "todo_folds_when_clear"): String(localized: "没事时收起待你处理")
        case (.home, "todo_cells"): String(localized: "待你处理的格子")
        case (.home, "todo_names"), (.card, "names"): String(localized: "改过的名字")
        case (.card, "big"): String(localized: "大数字")
        case (.card, "rows"): String(localized: "小数字")
        case (.card, "trend"): String(localized: "近 14 天柱")
        case (.card, "split"): String(localized: "每端一行")
        case (.card, "per_surface"): String(localized: "每端显示")
        case (.project, "name"): String(localized: "名字")
        case (.project, "tint"): String(localized: "颜色")
        case (.project, "refresh"): String(localized: "一键刷新时包含它")
        case (.project, "dashboards"): String(localized: "看板")
        default: String(localized: "口径")
        }
    }

    /// Each field from what it was to what it became. A counting reads as its own lines (`MetricSettings.lines`).
    static func lines(_ edit: AppEdit, in state: AppState) -> [AskChange.Line] {
        let project = state.project(edit.projectId)
        return edit.fields.flatMap { field -> [AskChange.Line] in
            if edit.part == .counting {
                guard let before = AppActions.counting(field.before), let after = AppActions.counting(field.after) else { return [] }
                return before.lines(to: after, zone: project?.zone ?? .current)
            }
            return [AskChange.Line(
                label(edit.part, field.key),
                before: value(edit.part, field.key, field.before, project: project, in: state),
                after: value(edit.part, field.key, field.after, project: project, in: state)
            )]
        }
    }

    /// A field's value as the app names it.
    static func value(_ part: AppPart, _ key: String, _ value: JSONValue, project: Project?, in state: AppState) -> String {
        let none = String(localized: "无")
        func list(_ items: [String]) -> String { items.isEmpty ? none : items.formatted(.list(type: .and, width: .narrow)) }
        func metric(_ id: JSONValue) -> String? {
            guard let id = id.text, let metric = Metric(id: id) else { return nil }
            return project.map { metric.title(in: $0) } ?? metric.title
        }
        if case .bool(let on) = value { return on ? String(localized: "开") : String(localized: "关") }
        switch (part, key) {
        case (.appearance, "theme"):
            switch AppSettings.Theme(rawValue: value.text ?? "") {
            case .light: return String(localized: "浅色")
            case .dark: return String(localized: "深色")
            default: return String(localized: "跟随系统")
            }
        case (.appearance, "accent"):
            return AppSettings.Accent(rawValue: value.text ?? "")?.label ?? none
        case (.appearance, "quiet_sources"):
            return list((value.items ?? []).compactMap { $0.text.flatMap(ConnectorID.init(rawValue:))?.displayName })
        case (.home, "order"):
            let names = (value.items ?? []).compactMap { item -> String? in
                guard let id = item.text else { return nil }
                if id == "todo" { return String(localized: "待你处理") }
                return state.projects.first { AskContext.id($0) == id }?.name
            }
            return names.isEmpty ? none : names.joined(separator: " · ")
        case (.home, "todo_cells"):
            let names = state.toDos.names
            return list((value.items ?? []).compactMap { item in
                item.text.flatMap { id in names[id] ?? state.cells.first { $0.id == id }?.title }
            })
        case (.home, "todo_names"), (.card, "names"):
            return list((value.fields ?? [:]).sorted { $0.key < $1.key }.compactMap { $0.value.text })
        case (.card, "big"):
            return list((value.items ?? []).compactMap(metric))
        case (.card, "rows"):
            let rows = (value.items ?? []).map { row in (row.items ?? []).compactMap(metric).formatted(.list(type: .and, width: .narrow)) }
            return rows.isEmpty ? none : rows.joined(separator: " / ")
        case (.card, "per_surface"):
            return metric(value) ?? none
        case (.project, "tint"):
            return ProjectTint(rawValue: value.text ?? "")?.label ?? none
        case (.project, "dashboards"):
            guard let items = value.items else { return String(localized: "默认") }
            return list(items.compactMap { $0["name"]?.string })
        default:
            return value.text ?? none
        }
    }
}
