import Foundation

/// The demo projects' code and issues, dated from today, so 问问 has something real to line up with their numbers:
/// Lumen Notes ran a launch-week sale on Pro yearly (in its revenue, `DemoWorld.history`) that #482 ended yesterday,
/// and its 3.2 storage migration lost iPad notebooks (LUM-212, a 1★ review); Pocket Ferry fixed the widget and the
/// Sunday timetable in 2.5.0, which is in review; Quiet Atlas's new tile cache crashes when storage runs out (its
/// crash rate on Google Play). Links have no URLs: the repositories are made up.
enum DemoWork {
    /// The demo projects' repositories and teams.
    static let links: [UUID: [SourceLink]] = [
        DemoWorld.lumenId: [
            SourceLink(connector: .github, connectionId: DemoWorld.demoAccount, resourceId: "demo-lumen-app", name: "lumen/app"),
            SourceLink(connector: .github, connectionId: DemoWorld.demoAccount, resourceId: "demo-lumen-web", name: "lumen/web"),
            SourceLink(connector: .linear, connectionId: DemoWorld.demoAccount, resourceId: "demo-lumen-team", name: "Lumen")
        ],
        DemoWorld.ferryId: [SourceLink(connector: .github, connectionId: DemoWorld.demoAccount, resourceId: "demo-ferry-app", name: "pocketferry/app")],
        DemoWorld.atlasId: [SourceLink(connector: .linear, connectionId: DemoWorld.demoAccount, resourceId: "demo-atlas-team", name: "Atlas")]
    ]

    /// Lumen's launch-week sale on Pro yearly, in days from today: from 8 days ago through the day before yesterday.
    static let saleDays = -8 ... -2
    /// Pro yearly in the sale, 30% off.
    static let salePrice = 134.4
    /// The extra Pro yearly orders a sale day brings at least, about doubling its revenue, the last day most (four
    /// more come on average).
    static func saleOrders(_ offset: Int) -> Int { offset == saleDays.upperBound ? 16 : 10 }
    /// Pro yearly before the price rise 20 days ago.
    static let oldPrice = 168.0
    static let priceRiseDay = -20

    /// Each work source's items for `projectId` as of `now`, none dated after it.
    static func reads(for projectId: UUID, today: Date, now: Date, calendar: Calendar = .current) -> [WorkRead] {
        let entries = entries(for: projectId, today: today, calendar: calendar).map(\.item).compactMap { item -> WorkItem? in
            guard (item.created ?? item.closed ?? now) <= now else { return nil }
            var item = item
            if let closed = item.closed, closed > now { item.closed = nil; item.state = "open" }
            return item
        }
        return [ConnectorID.github, .linear].compactMap { source in
            let items = entries.filter { $0.source == source }
            return items.isEmpty ? nil : WorkRead(source: source, items: items)
        }
    }

    /// The first item `matching` with what `change_detail` adds to it.
    static func detail(for projectId: UUID, today: Date, now: Date, matching: (WorkItem) -> Bool, calendar: Calendar = .current) -> WorkDetail? {
        guard let item = reads(for: projectId, today: today, now: now, calendar: calendar).flatMap(\.items).first(where: matching) else { return nil }
        guard var detail = entries(for: projectId, today: today, calendar: calendar).first(where: { $0.item.ref == item.ref && $0.item.place == item.place }) else { return nil }
        detail.item = item
        detail.comments = detail.comments.filter { ($0.date ?? now) <= now }
        return detail
    }

    // MARK: The story

    private static func entries(for projectId: UUID, today: Date, calendar: Calendar) -> [WorkDetail] {
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(byAdding: .minute, value: hour * 60 + minute, to: calendar.date(byAdding: .day, value: day, to: today)!)!
        }
        func pull(_ place: String, _ ref: String, _ title: String, merged: Date?, opened: Date, labels: [String] = [], text: String? = nil) -> WorkItem {
            WorkItem(source: .github, kind: .pullRequest, place: place, ref: ref, title: title, text: text, state: merged == nil ? "open" : "merged",
                     labels: labels, created: opened, updated: merged ?? opened, closed: merged)
        }
        func issue(_ place: String, _ ref: String, _ title: String, priority: Int?, state: String, filed: Date, done: Date? = nil,
                   labels: [String] = [], text: String? = nil) -> WorkItem {
            WorkItem(source: .linear, kind: .issue, place: place, ref: ref, title: title, text: text, state: state, labels: labels,
                     priority: priority, created: filed, updated: done ?? filed, closed: done)
        }
        switch projectId {
        case DemoWorld.lumenId:
            let app = "lumen/app", web = "lumen/web", team = "Lumen"
            return [
                WorkDetail(
                    item: pull(app, "lumen/app#431", "Pricing: raise Pro yearly from $168 to $192", merged: at(priceRiseDay, 16, 10), opened: at(priceRiseDay - 2, 11), labels: ["pricing"],
                               text: "Pro yearly goes from $168 to $192 for new subscribers on iOS, Android and the web. Existing yearly subscribers keep $168 until their next renewal. Monthly plans don't change."),
                    files: files([("config/pricing.json", 2, 2, "-    \"pro_yearly\": 168,\n+    \"pro_yearly\": 192,")])
                ),
                WorkDetail(item: WorkItem(source: .github, kind: .release, place: app, ref: "android-3.4.1", title: "Android 3.4.1",
                                          text: "PDF attachments now open inline. Crash fixes.", closed: at(-9, 10))),
                WorkDetail(
                    item: pull(app, "lumen/app#468", "Paywall: launch-week sale, 30% off Pro yearly", merged: at(-9, 18, 20), opened: at(-10, 15), labels: ["pricing", "paywall"],
                               text: "Turns on the launch-week promo: Pro yearly at $134.40 (30% off $192) on every platform, with a banner on the paywall. Stays on until we turn it off (LUM-210)."),
                    files: files([
                        ("config/promos.json", 6, 0, "+  \"launch_week\": {\n+    \"enabled\": true,\n+    \"product\": \"pro_yearly\",\n+    \"discount\": 0.3\n+  }"),
                        ("app/Paywall/PaywallBanner.swift", 41, 0, nil)
                    ])
                ),
                WorkDetail(
                    item: pull(app, "lumen/app#470", "Sync: move notebooks to the new storage engine", merged: at(-7, 15, 45), opened: at(-14, 10), labels: ["sync"],
                               text: "Migrates local notebooks to the new SQLite store on the first launch of 3.2, in batches. A batch that fails is retried on the next launch."),
                    commits: ["Add SQLite notebook store", "Migrate notebooks in batches on first launch", "Retry failed batches"]
                ),
                WorkDetail(item: pull(app, "lumen/app#474", "Editor: faster scrolling in long notes", merged: at(-5, 11, 20), opened: at(-8, 9), labels: ["editor"])),
                WorkDetail(item: WorkItem(source: .github, kind: .release, place: app, ref: "v3.2.0", title: "3.2.0 — Offline sync",
                                          text: "Offline sync for every notebook, on a new storage engine. Faster search. Widget layout fixes on iPad.", closed: at(-6, 11))),
                WorkDetail(item: pull(web, "lumen/web#91", "Web: fix the dark-mode flicker on settings", merged: at(-4, 20, 15), opened: at(-5, 17), labels: ["web"])),
                WorkDetail(item: pull(app, "lumen/app#478", "Deps: update posthog-js to 1.240", merged: at(-3, 17, 5), opened: at(-3, 9), labels: ["dependencies"])),
                WorkDetail(item: pull(web, "lumen/web#88", "Docs: update the self-hosting guide", merged: at(-2, 13), opened: at(-4, 16), labels: ["docs"])),
                WorkDetail(
                    item: pull(app, "lumen/app#482", "Paywall: end the launch-week sale", merged: at(-1, 9, 30), opened: at(-2, 17, 40), labels: ["pricing", "paywall"],
                               text: "Turns the launch-week promo off: Pro yearly back to $192, banner removed. Closes LUM-210."),
                    files: files([
                        ("config/promos.json", 1, 1, "   \"launch_week\": {\n-    \"enabled\": true,\n+    \"enabled\": false,"),
                        ("app/Paywall/PaywallBanner.swift", 0, 41, nil)
                    ])
                ),
                WorkDetail(
                    item: pull(app, "lumen/app#485", "Sync: restore notebooks the 3.2 migration skipped", merged: nil, opened: at(0, 10, 40), labels: ["sync", "bug"],
                               text: "Notebooks over 200 MB timed out in the 3.2 migration and were left out of the new store (LUM-212). On the next launch, find them in the old store and migrate them again. Needs a 3.2.1 release."),
                    commits: ["Find notebooks left in the old store", "Migrate large notebooks one at a time"]
                ),
                WorkDetail(item: issue(team, "LUM-199", "Export: keep nested lists in Markdown export", priority: 3, state: "Done", filed: at(-19, 10), done: at(-11, 16))),
                WorkDetail(item: issue(team, "LUM-204", "Web: highlight matches in search results", priority: 4, state: "Done", filed: at(-15, 12), done: at(-5, 15))),
                WorkDetail(item: issue(team, "LUM-208", "Android: crash attaching PDFs over 50 MB (3.4.1)", priority: 2, state: "Todo", filed: at(-3, 9, 10), labels: ["bug", "android"],
                                       text: "Crashes when attaching a PDF over 50 MB on 3.4.1, seen on Galaxy S23 and Pixel 7. Likely the inline preview added in 3.4.1 loading the whole file.")),
                WorkDetail(item: issue(team, "LUM-210", "Turn off the launch-week promo", priority: 2, state: "Done", filed: at(-10, 15, 5), done: at(-1, 9, 35), labels: ["pricing"],
                                       text: "The 30% off Pro yearly runs for launch week only; switch the price back and take the banner down afterwards."),
                           related: ["GitHub lumen/app#482 Paywall: end the launch-week sale"]),
                WorkDetail(
                    item: issue(team, "LUM-212", "iPad: notebooks missing after the 3.2 update", priority: 1, state: "In Progress", filed: at(-1, 14), labels: ["bug", "sync", "ios"],
                                text: "Paying users report notebooks gone from their iPad after updating to 3.2 (one App Store review too). The data is still in the old store: the migration skipped notebooks over 200 MB."),
                    comments: [
                        WorkDetail.Comment(date: at(-1, 16, 20), text: "Reproduced with a 250 MB notebook: its migration batch times out and the notebook is skipped, not deleted."),
                        WorkDetail.Comment(date: at(0, 10, 45), text: "Fix in lumen/app#485, shipping as 3.2.1.")
                    ],
                    related: ["GitHub lumen/app#485 Sync: restore notebooks the 3.2 migration skipped", "GitHub lumen/app#470 Sync: move notebooks to the new storage engine"]
                )
            ]
        case DemoWorld.ferryId:
            let app = "pocketferry/app"
            return [
                WorkDetail(item: pull(app, "#209", "Settings: polish the Japanese translation", merged: at(-6, 12), opened: at(-7, 10), labels: ["localization"])),
                WorkDetail(item: WorkItem(source: .github, kind: .issue, place: app, ref: "#211", title: "Widget stuck on yesterday's departures", text: "The home screen widget keeps showing last night's final departure until I open the app.",
                                          state: "closed", labels: ["bug", "widget"], created: at(-12, 8), updated: at(-2, 18, 40), closed: at(-2, 18, 40)),
                           related: ["#212 Widget: reload the departure timeline after midnight (merged)"]),
                WorkDetail(
                    item: pull(app, "#212", "Widget: reload the departure timeline after midnight", merged: at(-2, 18, 40), opened: at(-4, 14), labels: ["bug", "widget"],
                               text: "The widget kept showing yesterday's last departure until the app was opened. Reload the timeline at midnight and whenever the timetable changes. Ships in 2.5.0. Fixes #211."),
                    related: ["#211 Widget stuck on yesterday's departures (closed)"]
                ),
                WorkDetail(item: pull(app, "#214", "Timetable: fix the Sunday 7:40 departure", merged: at(-1, 11, 15), opened: at(-1, 9), labels: ["bug", "timetable"],
                                      text: "Sunday's 7:40 boat was missing: the service calendar treated every Sunday as a holiday. Ships in 2.5.0 with the widget fix.")),
                WorkDetail(item: pull(app, "#216", "Release 2.5.0", merged: at(-1, 15), opened: at(-1, 14, 20), labels: ["release"],
                                      text: "Bumps the version to 2.5.0 (widget reload, Sunday timetable). Submitted to App Review.")),
                WorkDetail(item: WorkItem(source: .github, kind: .issue, place: app, ref: "#215", title: "Live Activity for the next departure", state: "open",
                                          labels: ["feature"], created: at(-1, 20), updated: at(-1, 20)))
            ]
        case DemoWorld.atlasId:
            let team = "Atlas"
            return [
                WorkDetail(item: issue(team, "ATL-85", "Route sharing: open shared routes from links", priority: 3, state: "Done", filed: at(-21, 10), done: at(-10, 17))),
                WorkDetail(item: issue(team, "ATL-88", "Offline maps v2: new tile cache", priority: 2, state: "Done", filed: at(-30, 11), done: at(-4, 10), labels: ["offline-maps"],
                                       text: "Keep downloaded tiles in one SQLite file instead of loose files; a third less storage. Ships in Android 2.0.3.")),
                WorkDetail(
                    item: issue(team, "ATL-93", "Crash when storage runs out with offline maps (2.0.3)", priority: 1, state: "In Progress", filed: at(-2, 9, 20), labels: ["bug", "android", "crash"],
                                text: "Since 2.0.3, writing tiles to the new cache crashes the app when the phone's storage is full: SQLITE_FULL isn't caught. Play Console's crash rate is over the bad-behavior threshold."),
                    comments: [WorkDetail.Comment(date: at(-1, 17, 30), text: "Fix ready: catch the error, stop the download and say storage is full. Going out as 2.0.4.")],
                    related: ["ATL-88 Offline maps v2: new tile cache (Done)"]
                )
            ]
        default:
            return []
        }
    }

    private static func files(_ list: [(String, Int, Int, String?)]) -> WorkDetail.Files {
        WorkDetail.Files(
            changed: list.count, added: list.reduce(0) { $0 + $1.1 }, removed: list.reduce(0) { $0 + $1.2 },
            list: list.map { WorkDetail.File(path: $0.0, status: $0.1 > 0 && $0.2 == 0 ? "added" : $0.1 == 0 ? "removed" : "modified", added: $0.1, removed: $0.2, patch: $0.3) }
        )
    }
}

extension AskDemo {
    /// The project's demo work, as each source would give it.
    func work(_ project: Project) -> [WorkRead] {
        DemoWork.reads(for: project.id, today: world.dayStart, now: now).filter { !project.links($0.source).isEmpty }
    }

    /// Synthetic assignments for the connected demo account, including a closed issue.
    func issueReads(_ project: Project, scope: IssueScope) -> [WorkRead] {
        guard scope != .project else { return work(project) }
        if scope == .reviewRequested {
            let prs = DemoWorld.projects.flatMap { work($0) }.flatMap(\.items).filter { $0.ref == "lumen/app#485" }
            return project.links(.github).isEmpty ? [] : [WorkRead(source: .github, items: prs)]
        }
        let assigned = ["LUM-208", "LUM-210", "ATL-93"]
        return work(project).map { read in
            let items = scope == .mine && read.source == .linear
                ? DemoWorld.projects.flatMap { work($0) }.filter { $0.source == .linear }.flatMap(\.items)
                : read.items
            return WorkRead(source: read.source, items: items.filter { assigned.contains($0.ref) })
        }
    }

    func workDetail(_ project: Project, matching: (WorkItem) -> Bool) -> WorkDetail? {
        DemoWork.detail(for: project.id, today: world.dayStart, now: now, matching: matching)
    }
}
