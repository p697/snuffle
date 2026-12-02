import Foundation

/// One place people use a product from (an "端"): the website, a browser extension, an app, a desktop client. One
/// PostHog project often holds several, and the marketing site, test hosts and servers besides. A project's surfaces
/// are found from the properties PostHog's SDKs set themselves (`SurfaceDetection`), so none need setting up, and the
/// person can rename, merge or add one by a condition, and say what it is to the numbers (`SurfaceRole`). People
/// numbers (total, active, new, online, page views) count only its users' surfaces; the card shows those and the ones
/// watched alone.
public struct ProjectSurface: Codable, Hashable, Sendable, Identifiable {
    /// Stable within the project: "web", "ios", "lib:posthog-ios", "host:example.com", "c:<uuid>". The surface's
    /// value in queries and in totals by platform.
    public var id: String
    public var rule: SurfaceRule
    /// The person's name for it; nil shows the detected name (`SurfaceRule.title`).
    public var name: String?
    /// The person's icon for it; nil shows the rule's.
    public var icon: SurfaceIcon?
    public var role: SurfaceRole
    /// An app on iOS and Android shows each system's people under its number.
    public var splitBySystem: Bool
    /// The dashboard chart (`InsightTile.id`, kept in `Project.cardCharts`) whose days its card row shows instead of
    /// Snuffle's own (`SurfaceNumbers.board`); nil for Snuffle's own. The people numbers and the counted total still
    /// count the surface by its rule.
    public var chart: Int?

    public init(id: String, rule: SurfaceRule, name: String? = nil, icon: SurfaceIcon? = nil, role: SurfaceRole = .user, splitBySystem: Bool = false, chart: Int? = nil) {
        self.id = id
        self.rule = rule
        self.name = name
        self.icon = icon
        self.role = role
        self.splitBySystem = splitBySystem
        self.chart = chart
    }

    public var title: String { name ?? rule.title }
    public var shownIcon: SurfaceIcon { icon ?? rule.icon }
    /// Counted in the people numbers: its people are users.
    public var counted: Bool { role == .user }
    /// Has a row on the card: a users' surface or one watched alone.
    public var shown: Bool { role != .hidden }

    /// What the people numbers depend on: which events it takes and whether its people are users. Names, icons, the
    /// split by system and whether one left out is watched alone only change what is shown, so changing them never
    /// reads the total again.
    var counting: ProjectSurface { ProjectSurface(id: id, rule: rule, role: counted ? .user : .hidden) }

    enum CodingKeys: String, CodingKey { case id, rule, name, icon, role, counted, splitBySystem, chart }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        rule = try container.decode(SurfaceRule.self, forKey: .rule)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        icon = try? container.decodeIfPresent(SurfaceIcon.self, forKey: .icon)
        // Surfaces saved before roles were counted or not (`counted`): left-out website visitors are watched alone,
        // anything else left out is hidden (`MetricSettings.migratingRoles` does the rest). Remove once builds before
        // December 2026 are out of use.
        if let role = try? container.decodeIfPresent(SurfaceRole.self, forKey: .role) {
            self.role = role
        } else if try container.decodeIfPresent(Bool.self, forKey: .counted) ?? true {
            role = .user
        } else if case .web(_, true?) = rule {
            role = .alone
        } else {
            role = .hidden
        }
        splitBySystem = try container.decodeIfPresent(Bool.self, forKey: .splitBySystem) ?? false
        chart = try container.decodeIfPresent(Int.self, forKey: .chart)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(rule, forKey: .rule)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encode(role, forKey: .role)
        if splitBySystem { try container.encode(true, forKey: .splitBySystem) }
        try container.encodeIfPresent(chart, forKey: .chart)
    }
}

/// What a surface is to a project's numbers.
public enum SurfaceRole: String, Codable, CaseIterable, Sendable {
    /// Its people are the product's users: counted in every people number, with a row on the card.
    case user
    /// Left out of the people numbers but kept in sight with a row of its own ("单独看"): website visitors beside an
    /// app, say.
    case alone
    /// Neither counted nor shown ("不看").
    case hidden
}

/// Which events belong to a surface, by the properties PostHog's SDKs set (`$lib`, `$host`, `$os`, `$is_identified`)
/// or a HogQL condition the person wrote. An event belongs to the first surface that takes it, in `SurfaceRule.rank`
/// order, so surfaces never overlap.
public indirect enum SurfaceRule: Hashable, Sendable {
    /// posthog-js on these hosts (lowercased, with port; "" for events without a host); none means any host no other
    /// surface takes. `visitors`: true takes only visits by people not signed in, false every other visit, nil both.
    case web(hosts: [String], visitors: Bool?)
    /// posthog-js in a browser extension.
    case browserExtension
    /// posthog-js on a local, preview or staging host (`PostHogQueries.testHost`).
    case testHosts
    /// A mobile SDK (`PostHogQueries.mobileLibraries`): one of them or any, on these systems (`$os`) or any.
    case app(library: String?, systems: [String])
    /// A server SDK, or events sent to the capture API without one.
    case server
    /// Anything no other surface takes.
    case other
    /// The person's own HogQL condition, checked before every detected rule.
    case condition(String)
    /// Surfaces put together: an event of any of them.
    case merged([SurfaceRule])

    public var title: String {
        switch self {
        case .web(let hosts, let visitors):
            switch visitors {
            case false?: String(localized: "网页", bundle: .module)
            case true?: String(localized: "网站访客", bundle: .module)
            case nil: hosts.count == 1 && !hosts[0].isEmpty ? hosts[0] : String(localized: "其他网站", bundle: .module)
            }
        case .browserExtension: String(localized: "浏览器插件", bundle: .module)
        case .testHosts: String(localized: "测试环境", bundle: .module)
        case .app(let library, let systems):
            if let library { SurfaceRule.libraryTitle(library) }
            else if systems.contains("iOS") { "iOS" }
            else if systems.contains("Android") { "Android" }
            else { String(localized: "其他 App", bundle: .module) }
        case .server: String(localized: "服务端事件", bundle: .module)
        case .other: String(localized: "其他来源", bundle: .module)
        case .condition: String(localized: "自定义", bundle: .module)
        case .merged(let rules): rules.first?.title ?? String(localized: "其他来源", bundle: .module)
        }
    }

    static func libraryTitle(_ library: String) -> String {
        switch library {
        case "posthog-ios": String(localized: "iOS App", bundle: .module)
        case "posthog-android": String(localized: "Android App", bundle: .module)
        case "posthog-react-native": "React Native App"
        case "posthog-flutter": "Flutter App"
        default: library
        }
    }

    public var icon: SurfaceIcon {
        switch self {
        case .web: .web
        case .browserExtension: .browserExtension
        case .testHosts: .test
        case .app: .phone
        case .server: .server
        case .other, .condition: .other
        case .merged(let rules): rules.first?.icon ?? .other
        }
    }

    /// How the rule reads on the surfaces page: "$host · example.com +2", "$lib · posthog-ios".
    public var summary: String {
        switch self {
        case .web(let hosts, let visitors):
            // Named by the shortest host, the root domain before its subdomains.
            let named = hosts.filter { !$0.isEmpty }.sorted { ($0.count, $0) < ($1.count, $1) }
            let site = switch named.count {
            case 0: "$lib · web"
            case 1: "$host · \(named[0])"
            default: "$host · \(named[0]) +\(named.count - 1)"
            }
            switch visitors {
            case false?: return String(localized: "\(site) · 登录过", bundle: .module)
            case true?: return String(localized: "\(site) · 没登录", bundle: .module)
            case nil: return site
            }
        case .browserExtension: return "$host · chrome-extension"
        case .testHosts: return "localhost · preview · staging"
        case .app(let library, let systems):
            let os = "$os · \(systems.joined(separator: " / "))"
            switch (library, systems.isEmpty) {
            case (let library?, true): return "$lib · \(library)"
            case (let library?, false): return "$lib · \(library) · \(os)"
            case (nil, false): return os
            case (nil, true): return "$lib · posthog-ios / android / react-native / flutter"
            }
        case .server: return String(localized: "没有 $lib，或服务端 SDK", bundle: .module)
        case .other: return String(localized: "其他事件", bundle: .module)
        case .condition(let condition): return condition
        case .merged(let rules): return rules.map(\.summary).joined(separator: " + ")
        }
    }

    /// The order rules are checked in: the person's conditions first, then the narrowest detected ones, the catch-alls
    /// last.
    var rank: Int {
        switch self {
        case .condition: 0
        case .browserExtension: 1
        case .testHosts: 2
        case .web(let hosts, _): hosts.isEmpty ? 4 : 3
        case .app(let library, let systems): library != nil && !systems.isEmpty ? 5 : library != nil || !systems.isEmpty ? 6 : 7
        case .server: 8
        case .other: 9
        case .merged(let rules): rules.map(\.rank).min() ?? 9
        }
    }

    /// The rules this one is made of: itself, or each part of a merge.
    public var parts: [SurfaceRule] {
        if case .merged(let rules) = self { return rules.flatMap(\.parts) }
        return [self]
    }

    /// An app or a browser extension, or a merge with one: something people install, so its people use the product.
    var isInstalled: Bool {
        parts.contains { part in
            switch part {
            case .app, .browserExtension: true
            default: false
            }
        }
    }

    /// Whether this is an app whose people can be split by system: one SDK, or any, on every system.
    public var spansSystems: Bool {
        guard case .app(_, let systems) = self else { return false }
        return systems.isEmpty
    }
}

extension SurfaceRule: Codable {
    private enum Kind: String, Codable { case web, browserExtension, testHosts, app, server, other, condition, merged }
    private enum CodingKeys: String, CodingKey { case kind, hosts, visitors, library, systems, condition, rules }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .web: self = .web(hosts: try container.decodeIfPresent([String].self, forKey: .hosts) ?? [], visitors: try container.decodeIfPresent(Bool.self, forKey: .visitors))
        case .browserExtension: self = .browserExtension
        case .testHosts: self = .testHosts
        case .app: self = .app(library: try container.decodeIfPresent(String.self, forKey: .library), systems: try container.decodeIfPresent([String].self, forKey: .systems) ?? [])
        case .server: self = .server
        case .other: self = .other
        case .condition: self = .condition(try container.decode(String.self, forKey: .condition))
        case .merged: self = .merged(try container.decode([SurfaceRule].self, forKey: .rules))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .web(let hosts, let visitors):
            try container.encode(Kind.web, forKey: .kind)
            if !hosts.isEmpty { try container.encode(hosts, forKey: .hosts) }
            try container.encodeIfPresent(visitors, forKey: .visitors)
        case .browserExtension: try container.encode(Kind.browserExtension, forKey: .kind)
        case .testHosts: try container.encode(Kind.testHosts, forKey: .kind)
        case .app(let library, let systems):
            try container.encode(Kind.app, forKey: .kind)
            try container.encodeIfPresent(library, forKey: .library)
            if !systems.isEmpty { try container.encode(systems, forKey: .systems) }
        case .server: try container.encode(Kind.server, forKey: .kind)
        case .other: try container.encode(Kind.other, forKey: .kind)
        case .condition(let condition):
            try container.encode(Kind.condition, forKey: .kind)
            try container.encode(condition, forKey: .condition)
        case .merged(let rules):
            try container.encode(Kind.merged, forKey: .kind)
            try container.encode(rules, forKey: .rules)
        }
    }
}

/// The picture beside a surface. Stored by name.
public enum SurfaceIcon: String, Codable, CaseIterable, Sendable {
    case web, browserExtension, phone, tablet, desktop, server, test, other

    /// The ones a person picks from; the server and test pictures belong to those detected surfaces.
    public static let choices: [SurfaceIcon] = [.web, .browserExtension, .phone, .tablet, .desktop, .other]
}

extension Array where Element == ProjectSurface {
    /// The users' surfaces.
    public var counted: [ProjectSurface] { filter(\.counted) }
    /// The surfaces with a row on the card: the users', then those watched alone.
    public var shown: [ProjectSurface] { filter(\.counted) + filter { $0.role == .alone } }

    public subscript(id id: String) -> ProjectSurface? { first { $0.id == id } }

    /// The surfaces with `id` merged into `target`: one surface under the target's name (a merged rule is titled
    /// after its first part) that takes both's events.
    public func merging(_ id: String, into target: String) -> [ProjectSurface] {
        guard id != target, let moved = self[id: id], let index = firstIndex(where: { $0.id == target }) else { return self }
        var list = self
        var kept = list[index]
        kept.rule = .merged(kept.rule.parts + moved.rule.parts)
        kept.role = kept.counted || moved.counted ? .user : kept.shown || moved.shown ? .alone : .hidden
        kept.splitBySystem = false
        list[index] = kept
        list.removeAll { $0.id == id }
        return list
    }
}

/// What the surfaces page shows: the project's surfaces with any newly seen ones added (`SurfaceDetection.updating`),
/// each one's people today, and today's people of the counted ones, each counted once.
public struct SurfaceReading: Hashable, Sendable {
    public var surfaces: [ProjectSurface]
    public var today: [String: Int]
    public var countedToday: Int?

    public init(surfaces: [ProjectSurface], today: [String: Int] = [:], countedToday: Int? = nil) {
        self.surfaces = surfaces
        self.today = today
        self.countedToday = countedToday
    }
}

/// One row of `PostHogQueries.sightings`: people in the last 30 days by where their events came from.
public struct SurfaceSighting: Hashable, Sendable {
    public enum Kind: String, Sendable { case web, browserExtension = "extension", test, app, server, other }

    public var kind: Kind
    /// The host for the web, the SDK for apps and the rest.
    public var detail: String
    /// For apps: "iOS" (iPadOS too), "Android" or "".
    public var system: String
    /// For the web: whether the visit was by someone signed in; nil when the SDK did not say.
    public var signedIn: Bool?
    public var people: Int

    public init(kind: Kind, detail: String = "", system: String = "", signedIn: Bool? = nil, people: Int) {
        self.kind = kind
        self.detail = detail
        self.system = system
        self.signedIn = signedIn
        self.people = people
    }
}

/// Turns where a project's events came from into its surfaces.
public enum SurfaceDetection {
    /// Past the product's own hosts, a host with at least this share of the web's people gets a surface of its own
    /// (left out until the person counts it); smaller ones share "其他网站".
    static let ownHostShare = 0.01
    static let maxOwnHosts = 4
    /// App events without a system count as an app of their own past this share of the app's people.
    static let unknownSystemShare = 0.05

    /// The surfaces `sightings` show. `appHosts`: the hosts of the PostHog project's app URLs, which tell the
    /// product's own website from other sites sending to the same project; when none of them was seen, every host is
    /// the product's. `legacy`: what the person left out before surfaces were detected, kept.
    public static func detect(_ sightings: [SurfaceSighting], appHosts: [String] = [], legacy: Set<Surface>? = nil) -> [ProjectSurface] {
        let seen = sightings.filter { $0.people > 0 }
        var surfaces: [ProjectSurface] = []

        // The web: the product's hosts, signed in and not, then other sites.
        let web = seen.filter { $0.kind == .web }
        let hosts = Set(web.map(\.detail))
        // The product's own hosts: its app URLs' and their subdomains ("app.example.com" under "www.example.com").
        let roots = appHosts.map(normalizedHost).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }.filter { !$0.isEmpty }
        let own = hosts.filter { host in roots.contains { host == $0 || host.hasSuffix(".\($0)") } }
        let product: [String] = own.isEmpty ? [] : own.union(hosts.contains("") ? [""] : []).sorted()
        let onProduct = web.filter { product.isEmpty || product.contains($0.detail) }
        if onProduct.contains(where: { $0.signedIn != false }) {
            surfaces.append(ProjectSurface(id: "web", rule: .web(hosts: product, visitors: false)))
        }
        if onProduct.contains(where: { $0.signedIn == false }) {
            surfaces.append(ProjectSurface(id: "visitors", rule: .web(hosts: product, visitors: true)))
        }
        if !product.isEmpty {
            var others: [String: Int] = [:]
            for row in web where !product.contains(row.detail) { others[row.detail, default: 0] += row.people }
            let total = web.reduce(0) { $0 + $1.people }
            let big = others.filter { Double($0.value) >= Double(total) * ownHostShare }
                .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
                .prefix(maxOwnHosts)
                .map(\.key)
            for host in big {
                surfaces.append(ProjectSurface(id: "host:\(host)", rule: .web(hosts: [host], visitors: nil), role: .hidden))
            }
            // Smaller sites, and new hosts later.
            surfaces.append(ProjectSurface(id: "sites", rule: .web(hosts: [], visitors: nil), role: .hidden))
        }
        if seen.contains(where: { $0.kind == .browserExtension }) {
            surfaces.append(ProjectSurface(id: "extension", rule: .browserExtension))
        }

        // Apps: by system when one SDK covers them, by SDK when there are several (a cross-platform app and a native
        // one side by side).
        let apps = seen.filter { $0.kind == .app }
        let libraries = Set(apps.map(\.detail))
        if libraries.count > 1 {
            for library in libraries.sorted(by: { (people(apps, library: $0), $1) > (people(apps, library: $1), $0) }) {
                let systems = Set(apps.filter { $0.detail == library }.map(\.system).filter { !$0.isEmpty })
                surfaces.append(ProjectSurface(id: "lib:\(library)", rule: .app(library: library, systems: []), splitBySystem: systems.count > 1))
            }
        } else {
            let systems = Dictionary(apps.map { ($0.system, $0.people) }, uniquingKeysWith: +)
            for system in ["iOS", "Android"].filter({ systems[$0] != nil }).sorted(by: { systems[$0]! > systems[$1]! }) {
                let names = system == "iOS" ? ["iOS", "iPadOS"] : ["Android"]
                surfaces.append(ProjectSurface(id: system.lowercased(), rule: .app(library: nil, systems: names)))
            }
            // Events without a system are mostly the same people's, sent before the SDK knew it: counted only when
            // they are more than a sliver. An SDK that never says the system is named by itself.
            if let unknown = systems[""] {
                if systems.count == 1, let library = libraries.first {
                    surfaces.append(ProjectSurface(id: "lib:\(library)", rule: .app(library: library, systems: [])))
                } else {
                    let share = Double(unknown) / Double(max(1, systems.values.reduce(0, +)))
                    surfaces.append(ProjectSurface(id: "app", rule: .app(library: nil, systems: []), role: share >= unknownSystemShare ? .user : .hidden))
                }
            }
        }

        if seen.contains(where: { $0.kind == .test }) {
            surfaces.append(ProjectSurface(id: "test", rule: .testHosts, role: .hidden))
        }
        if seen.contains(where: { $0.kind == .server }) {
            surfaces.append(ProjectSurface(id: "server", rule: .server))
        }
        // Clients no other rule knows, counted when some were seen; and anything new, which the surfaces page shows.
        surfaces.append(ProjectSurface(id: "other", rule: .other, role: seen.contains { $0.kind == .other } ? .user : .hidden))

        return applyingDefaults(surfaces, legacy: legacy)
    }

    /// Website visitors who never signed in are watched alone where people sign in on the website or use an app or an
    /// extension, so passing readers of a product's pages never count as its users; on a website nobody signs in to
    /// with nothing else beside it, the readers are its users. Servers are hidden while the product has a website or
    /// an app, so background jobs never count as users. What a person left out before (`legacy`) stays out, visitors
    /// they counted on purpose stay users, and leaving nothing out still counts everything. When that would leave no
    /// users at all (a product seen only on test hosts so far), every surface is a users' one.
    static func applyingDefaults(_ surfaces: [ProjectSurface], legacy: Set<Surface>?) -> [ProjectSurface] {
        let clients = surfaces.contains { surface in
            switch surface.rule {
            case .web(_, _?), .browserExtension, .app: true
            default: false
            }
        }
        let chosen = surfaces.map { surface in
            var surface = surface
            if case .web(_, true?) = surface.rule, MetricSettings.watchesVisitorsAlone(surfaces) { surface.role = .alone }
            if clients, surface.rule == .server { surface.role = .hidden }
            // Nothing left out counted every event.
            if legacy?.isEmpty == true { surface.role = .user }
            if let legacy, let old = legacyEquivalent(surface.rule) {
                if legacy.contains(old) { surface.role = old == .visitors ? .alone : .hidden } else if old == .visitors { surface.role = .user }
            }
            return surface
        }
        guard !chosen.contains(where: \.counted) else { return chosen }
        return chosen.map { surface in
            var surface = surface
            surface.role = .user
            return surface
        }
    }

    /// Whether a counting reaches every surface the product's people use: `counted` are the same sightings as `all`
    /// with only the people the counting keeps. Each surface counted by default (`detect`) must keep someone; one
    /// that keeps nobody on a website, an extension or an app (a dashboard of the mobile app alone) counts part of
    /// the product, not all of it.
    public static func reaches(_ all: [SurfaceSighting], counted: [SurfaceSighting], appHosts: [String] = []) -> Bool {
        let reached = Set(detect(counted, appHosts: appHosts).map(\.id))
        return detect(all, appHosts: appHosts).filter { $0.counted && $0.rule != .other }.allSatisfy { reached.contains($0.id) }
    }

    /// The source a project counted or left out before surfaces were detected (`MetricSettings.excludedSurfaces`).
    static func legacyEquivalent(_ rule: SurfaceRule) -> Surface? {
        switch rule {
        case .web(_, false?): .web
        case .web(_, true?): .visitors
        case .app(_, let systems): systems.contains("Android") ? .android : systems.contains("iOS") ? .ios : nil
        case .server, .other: .other
        default: nil
        }
    }

    /// `surfaces` with any surface `detected` has and they lack (a new site, an extension, an app on a new system),
    /// added as detected before the catch-alls that took its events so far. One whose events another surface already
    /// takes (a second app SDK on a system an app surface covers) is not added, so no surface loses its people; the
    /// person's own surfaces stay as they are.
    public static func updating(_ surfaces: [ProjectSurface], with detected: [ProjectSurface]) -> [ProjectSurface] {
        var list = surfaces
        for (position, surface) in detected.enumerated() where list[id: surface.id] == nil {
            let known = list.flatMap(\.rule.parts)
            guard !surface.rule.parts.contains(where: { part in known.contains { overlaps($0, part) } }) else { continue }
            // Where detection lists it: after the surface it follows there, else before the first checked after it.
            let after = detected[..<position].reversed().lazy.compactMap { previous in list.firstIndex { $0.id == previous.id } }.first
            let index = after.map { $0 + 1 } ?? list.firstIndex { $0.rule.rank > surface.rule.rank } ?? list.endIndex
            list.insert(surface, at: index)
        }
        return list
    }

    /// Whether events of `new` already belong to `old`: the same rule (merged into another surface, say), or one
    /// that takes some of the same events. Other sites (no hosts, any visit) are a catch-all a newly found site may
    /// take from; a website rule without hosts otherwise takes every host.
    static func overlaps(_ old: SurfaceRule, _ new: SurfaceRule) -> Bool {
        if old == new { return true }
        switch (old, new) {
        case (.app(let l1, let s1), .app(let l2, let s2)):
            return (l1 == nil || l2 == nil || l1 == l2) && (s1.isEmpty || s2.isEmpty || !Set(s1).isDisjoint(with: s2))
        case (.web(let h1, let v1), .web(let h2, let v2)):
            if h1.isEmpty, v1 == nil { return false }
            return (h1.isEmpty || !Set(h1).isDisjoint(with: h2)) && (v1 == nil || v2 == nil || v1 == v2)
        default:
            return false
        }
    }

    static func people(_ rows: [SurfaceSighting], library: String) -> Int {
        rows.filter { $0.detail == library }.reduce(0) { $0 + $1.people }
    }

    /// "https://www.Example.com:8443/path" → "www.example.com:8443"; a bare host stays itself.
    public static func normalizedHost(_ url: String) -> String {
        let text = url.trimmingCharacters(in: .whitespaces).lowercased()
        if let components = URLComponents(string: text), let host = components.host {
            return components.port.map { "\(host):\($0)" } ?? host
        }
        return text
    }
}

extension Project {
    /// The surfaces whose people are read one by one for the card: the users' and those watched alone, two or more,
    /// on a card that shows a row per surface. The card shows those somebody used (`surfaceRows(in:)`).
    public var surfaceRows: [ProjectSurface] {
        guard posthog != nil, card.split, let shown = metrics.surfaces?.shown, shown.count >= Self.minSurfaceRows else { return [] }
        return shown
    }

    /// The surfaces the card gives a row each: those of `surfaceRows` somebody used in the last 14 days, two or more
    /// of them. A surface the counting never reaches (a website under a dashboard that counts an app event) or a
    /// catch-all nothing fell into has no row.
    public func surfaceRows(in snapshot: ProjectSnapshot?) -> [ProjectSurface] {
        let used = surfaceRows.filter { surface in
            snapshot?.surfaces.contains { $0.id == surface.id && $0.system.isEmpty && $0.isUsed } ?? false
        }
        return used.count >= Self.minSurfaceRows ? used : []
    }

    static let minSurfaceRows = 2

    /// The surfaces `metric`, a project-wide people number, can also be counted on one at a time (`Metric.surface`):
    /// every surface with a row for active people; for the total, the users' alone, as it is tallied by the surface
    /// each person was first seen on (so not under the project's own platform property).
    public func scopes(_ metric: Metric) -> [ProjectSurface] {
        guard let surfaces = metrics.surfaces, SurfaceNumber(metric) != nil else { return [] }
        if metric == .totalUsers { return metrics.platformProperty == nil ? surfaces.counted : [] }
        return surfaces.shown
    }

    /// What `metric` is called on this project's card: the person's name for it, else `standardTitle(of:)`.
    public func title(of metric: Metric) -> String {
        card.names[metric.id] ?? standardTitle(of: metric)
    }

    /// A number's own name: a surface's by that surface ("网站访客 7 日活跃"), the rest by `Metric.title`.
    public func standardTitle(of metric: Metric) -> String {
        guard case .surface(let id, let number) = metric else { return metric.title }
        let surface = metrics.surfaces?[id: id]?.title ?? id
        return String(localized: "\(surface) \(number.metric.title)", bundle: .module)
    }
}

/// The fixed sources of earlier builds, kept only to carry a person's choices (`MetricSettings.excludedSurfaces`)
/// into the detected surfaces. Remove once builds before December 2026 are out of use.
public enum Surface: String, Codable, CaseIterable, Sendable {
    case ios, android, web, visitors, other

    /// Earlier builds' sources as surfaces, users' unless `leftOut`: how a project counts until its own surfaces are
    /// found (a first read that could not look at its events).
    static func surfaces(leavingOut leftOut: Set<Surface>) -> [ProjectSurface] {
        [(Surface.web, "web", SurfaceRule.web(hosts: [], visitors: false)), (.visitors, "visitors", .web(hosts: [], visitors: true)),
         (.ios, "ios", .app(library: nil, systems: ["iOS", "iPadOS"])), (.android, "android", .app(library: nil, systems: ["Android"])), (.other, "other", .other)]
            .map { ProjectSurface(id: $1, rule: $2, role: leftOut.contains($0) ? .hidden : .user) }
    }
}
