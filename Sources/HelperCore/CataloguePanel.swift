import Foundation

/// What the menu bar icon and its panel show. It is one entry of the catalogue, so the owner and an agent change it the same way.
/// It only decides what is drawn. A hidden item is still read, still counted and still warned about.
public struct CataloguePanel: Codable, Sendable, Equatable {
    /// `needs` is the one alert. `graph` is drawn inside an open account and under Today. `history` is one line: chats today, and when they were last saved.
    /// `awake`, `vpn` and `sync` are extras: switches in the footer, there when they are chosen, and while they are on.
    public enum Section: String, Codable, Sendable, CaseIterable { case needs, usage, agents, macs, history, today, storage, backups, graph, awake, vpn, sync }
    /// What the list is made of: each Mac with the accounts signed in there, or each account with the Macs it is on.
    public enum Group: String, Codable, Sendable, CaseIterable { case mac, account }
    public enum Size: String, Codable, Sendable, CaseIterable { case comfortable, compact }
    /// `activity` is the three posts. `number` counts agents at work, `usage` shows the fullest limit, `alerts` stays still until something needs doing.
    public enum Icon: String, Codable, Sendable, CaseIterable { case activity, number, usage, alerts }
    public enum Limits: String, Codable, Sendable, CaseIterable { case used, left }
    /// The lists that can be cut short, put in order, or have items hidden. Their items are account ids, claude|codex|antigravity, and Mac ids.
    public enum List: String, Codable, Sendable, CaseIterable { case usage, agents, macs }
    public enum Preset: String, Codable, Sendable, CaseIterable { case simple, limits, macs, waiting }

    public var sections: [Section], size: Size, icon: Icon, limits: Limits
    /// Rows before "Show all", by list. A list that is not named shows every row.
    public var rows: [String: Int]
    public var onlyWhenNeeded: [List]
    public var order: [String: [String]], hidden: [String: [String]]
    /// Nil is not chosen: by Mac with several Macs, by account with one.
    public var group: Group?
    /// Chart overrides by provider or "account:<usage row id>". Missing keys use the provider's colour.
    public var colours: [String: String]?
    /// The graph above the list. Nil follows the standard seven-day token graph. An explicit off survives sync.
    public var chart: PanelChart?
    /// Providers > Tokens. Independent of the graph in the menu.
    public enum UsageChart: String, Codable, Sendable, CaseIterable { case lines, running, bars, split, total, columns, area, layers, rowLines }
    public var usageChart: UsageChart?
    /// The first graph keeps its original wire format. New choices live with it even when its kind is off.
    public enum Detail: String, Codable, Sendable, CaseIterable { case bar, reset, mac, plan }
    public var details: [Detail]? {
        get { chart?.details }
        set { var c = chart ?? .init(); c.details = newValue; keep(c) }
    }
    /// nil, "highest", "tokens" or "account:<id>".
    public var beside: String? {
        get { chart?.beside }
        set { var c = chart ?? .init(); c.beside = newValue; keep(c) }
    }
    /// Which limit every row of the list shows. Nil is not chosen: the week where every account has one, so that the rows compare, else the one that runs out first.
    public var list: PanelChart.List? {
        get { chart?.list }
        set { var c = chart ?? .init(); c.list = newValue; keep(c) }
    }
    /// The order the owner chose for the accounts. Nil is not chosen: their own order if they made one, else the next reset first. The own order itself is in `order` and stays there whatever is chosen here.
    public var sort: PanelChart.Sort? {
        get { chart?.sort }
        set { var c = chart ?? .init(); c.sort = newValue; keep(c) }
    }
    /// The face plays one short scene in the open panel when a limit has started again. Off until somebody wants it.
    public var celebrates: Bool {
        get { chart?.celebrates == true }
        set { var c = chart ?? .init(); c.celebrates = newValue ? true : nil; keep(c) }
    }
    public var charts: [PanelChart] {
        get { let c = chart ?? PanelChart(); return c.kind == .off ? [] : [c.single] + Array((c.more ?? []).prefix(2)) }
        set {
            var c = newValue.first?.single ?? .init(.off)
            c.more = newValue.count > 1 ? newValue.dropFirst().map(\.single) : nil
            c.details = details; c.beside = beside; c.list = list; c.strip = chart?.strip; c.sort = sort; c.celebrates = chart?.celebrates; keep(c)
        }
    }
    mutating func keep(_ c: PanelChart) { chart = c == .init() ? nil : c }
    public var needsToday: Bool { shows(.today) || shows(.history) || menuStrip.needsToday }

    /// Which of these layouts wrote it. One without a number is from before the History line, which is added when it is read, and so only once.
    private let edition = 2

    public static let standard: [Section] = [.needs, .usage, .macs, .agents, .history, .graph]
    public init(sections: [Section] = standard, size: Size = .comfortable, icon: Icon = .activity, limits: Limits = .used, rows: [String: Int] = ["agents": 3], onlyWhenNeeded: [List] = [], order: [String: [String]] = [:], hidden: [String: [String]] = [:], group: Group? = nil, colours: [String: String]? = nil, chart: PanelChart? = nil) {
        self.sections = sections; self.size = size; self.icon = icon; self.limits = limits; self.rows = rows; self.onlyWhenNeeded = onlyWhenNeeded; self.order = order; self.hidden = hidden; self.group = group; self.colours = colours; self.chart = chart == .init() ? nil : chart
    }
    public init(_ p: Preset) {
        switch p {
        case .simple: self.init()
        case .limits: self.init(sections: [.needs, .usage, .today, .history, .graph], icon: .usage, rows: ["usage": 6], group: .account)
        case .macs: self.init(sections: [.needs, .macs, .usage, .agents, .history], size: .compact, rows: ["agents": 4], group: .mac)
        case .waiting: self.init(sections: [.needs, .agents], size: .compact, icon: .alerts, rows: ["agents": 3], onlyWhenNeeded: [.agents])
        }
    }
    /// The ready-made layout this is, leaving aside personal choices: colours, the graph above the list, used or left, the order of items, hidden ones, and by Mac or by account where the layout leaves that open. Nil is a layout of the owner's own.
    public var preset: Preset? {
        Preset.allCases.first { applying($0) == self }
    }
    public func applying(_ p: Preset) -> CataloguePanel { var n = CataloguePanel(p); n.limits = limits; n.order = order; n.hidden = hidden; n.colours = colours; n.chart = chart; n.usageChart = usageChart; n.group = n.group ?? group; return n }
    public func shows(_ s: Section) -> Bool { sections.contains(s) }
    /// With one Mac the standard layout has no list of Macs: there is nothing to compare it with. Somebody who arranged the lists sees what they chose.
    public func leavesOutMacs(macs: Int) -> Bool { macs == 1 && isStandard }
    /// The lists of the standard layout in their order, whatever extras are on.
    public var isStandard: Bool { sections.filter { ![.graph, .awake, .vpn, .sync].contains($0) } == Self.standard.filter { $0 != .graph } }
    /// What is drawn. One Mac has nothing to be grouped by, and each arrangement needs both lists.
    public func grouped(macs: Int) -> Group { macs > 1 && shows(.macs) && shows(.usage) ? group ?? .mac : .account }

    // MARK: Reading what is kept

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self.init()
        sections = try c.decode([Section].self, forKey: .sections); size = try c.decode(Size.self, forKey: .size)
        colours = try c.decodeIfPresent([String: String].self, forKey: .colours); chart = try c.decodeIfPresent(PanelChart.self, forKey: .chart)
        usageChart = try c.decodeIfPresent(UsageChart.self, forKey: .usageChart)
        guard let l = try c.decodeIfPresent(Limits.self, forKey: .limits) else { sections = Self.widened(sections); addHistory(); return }
        limits = l; icon = try c.decodeIfPresent(Icon.self, forKey: .icon) ?? .activity; rows = try c.decodeIfPresent([String: Int].self, forKey: .rows) ?? [:]
        onlyWhenNeeded = try c.decodeIfPresent([List].self, forKey: .onlyWhenNeeded) ?? []; order = try c.decodeIfPresent([String: [String]].self, forKey: .order) ?? [:]; hidden = try c.decodeIfPresent([String: [String]].self, forKey: .hidden) ?? [:]
        if try c.decodeIfPresent(Int.self, forKey: .edition) == nil { addHistory() } else { group = try c.decodeIfPresent(Group.self, forKey: .group) }
    }
    /// The one thing added to a layout from before there was a History line. Somebody who had arranged their lists goes on seeing them arranged so.
    private mutating func addHistory() {
        if sections != Self.before { group = .account }
        if !sections.contains(.history) { sections.insert(.history, at: (sections.lastIndex { [.needs, .usage, .agents, .macs, .today].contains($0) } ?? -1) + 1) }
    }
    private static let before: [Section] = [.needs, .usage, .agents, .macs, .graph, .awake]
    /// Before December's panel, `macs` stood for agents too, Today came with the accounts, Sync always showed, and storage and backups were never drawn.
    /// The old standard layout becomes the one after it. Anything the owner chose keeps what it really showed.
    private static func widened(_ s: [Section]) -> [Section] {
        if s == [.needs, .usage, .graph, .macs, .awake, .storage, .vpn, .backups] { return before }        // in this order: another order was chosen
        var out = s.filter { $0 != .storage && $0 != .backups }.flatMap { $0 == .macs ? [.agents, .macs] : [$0] }
        if out.contains(.usage), let i = out.lastIndex(where: { [.usage, .agents, .macs].contains($0) }) { out.insert(.today, at: i + 1) }
        return out + [.sync]
    }

    // MARK: Changing it

    /// The whole of this layout as one change. A list that is not named here is cleared, not left as it was.
    public var edit: JSONValue {
        guard case .object(var o) = Wire.value(self) else { return .null }; o["edition"] = nil; o["group"] = o["group"] ?? .null
        // A whole layout replaces even account colours whose keys it cannot enumerate.
        o["preset"] = "reset"; o["colours"] = o["colours"] ?? .object([:]); o["chart"] = Wire.value(chart ?? .init())
        o["usageChart"] = o["usageChart"] ?? .null
        for k in ["rows", "order", "hidden"] { var l: [String: JSONValue] = [:]; if case .object(let had)? = o[k] { l = had }; for x in List.allCases where l[x.rawValue] == nil { l[x.rawValue] = .null }; o[k] = .object(l) }
        return .object(o)
    }

    /// Only the fields that were sent change. A preset comes first, then the rest of the request on top of it.
    public func changed(by v: JSONValue) throws -> CataloguePanel {
        let o = try CatalogueRules.fields(v, ["chart", "usageChart", "colours", "group", "sections", "size", "icon", "limits", "rows", "onlyWhenNeeded", "order", "hidden", "preset"], "The panel"); var p = self
        func words<T: RawRepresentable & CaseIterable>(_: T.Type) -> String where T.RawValue == String { T.allCases.map(\.rawValue).joined(separator: ", ") }
        guard !o.isEmpty else { throw CatalogueRules.no("The panel has nothing to change.") }
        if let w = o["preset"] {
            if w == "reset" { p = .init() } else { p = p.applying(try CatalogueRules.typed(Preset.self, w, "The panel's preset (\(words(Preset.self)), reset)")) }
        }
        if let w = o["group"] { p.group = w == .null || w == "auto" ? nil : try CatalogueRules.typed(Group.self, w, "The panel's group (\(words(Group.self)), or auto to choose by the number of Macs)") }
        if let w = o["sections"] { p.sections = try CatalogueRules.typed([Section].self, w, "The panel's sections (\(words(Section.self)))") }
        if let w = o["size"] { p.size = try CatalogueRules.typed(Size.self, w, "The panel's size (\(words(Size.self)))") }
        if let w = o["icon"] { p.icon = try CatalogueRules.typed(Icon.self, w, "The menu bar icon (\(words(Icon.self)))") }
        if let w = o["limits"] { p.limits = try CatalogueRules.typed(Limits.self, w, "How limits are shown (\(words(Limits.self)))") }
        if let w = o["onlyWhenNeeded"] { p.onlyWhenNeeded = try CatalogueRules.typed([List].self, w, "The panel's onlyWhenNeeded (\(words(List.self)))") }
        if let w = o["usageChart"] { p.usageChart = w == .null ? nil : try CatalogueRules.typed(UsageChart.self, w, "The usage chart (\(words(UsageChart.self)))") }
        if let w = o["chart"] { if w == .null { p.charts = [PanelChart()] } else { let c = try (p.chart ?? .init()).changed(by: w, had: strip?.words ?? []); p.keep(c) } }
        let lists = Set(List.allCases.map(\.rawValue))
        if let w = o["rows"] { for (k, n) in try CatalogueRules.fields(w, lists, "The panel's rows") { p.rows[k] = n == .null ? nil : try CatalogueRules.typed(Int.self, n, "The panel's rows") } }
        if let w = o["order"] { for (k, n) in try CatalogueRules.fields(w, lists, "The panel's order") { p.order[k] = try CatalogueRules.typed([String]?.self, n, "The panel's order").flatMap { $0.isEmpty ? nil : $0 } } }
        if let w = o["hidden"] { for (k, n) in try CatalogueRules.fields(w, lists, "The panel's hidden items") { p.hidden[k] = try CatalogueRules.typed([String]?.self, n, "The panel's hidden items").flatMap { $0.isEmpty ? nil : $0 } } }
        if let w = o["colours"] {
            var colours = p.colours ?? [:]
            if w == .null { colours.removeAll() }
            else {
                let changes = try CatalogueRules.typed([String: String?].self, w, "The panel's colours")
                for (key, value) in changes {
                    if value == nil { try CatalogueRules.colourKey(key) }
                    colours[key] = value
                }
            }
            p.colours = colours.isEmpty ? nil : colours
        }
        try CatalogueRules.check(p); return p
    }
}

extension CatalogueRules {
    static func panelID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 80 && id.utf8.allSatisfy { isWord($0) || "._-/:".utf8.contains($0) }
    }
    /// The ids of products whose colour can be picked: those of `Brand` with accounts, apps or models here.
    public static let colourProducts = Set(Provider.allCases.map(\.rawValue) + Brand.providers.map(\.id))
    static func colourKey(_ key: String) throws {
        let prefix = "account:"
        guard colourProducts.contains(key) || (key.hasPrefix(prefix) && panelID(String(key.dropFirst(prefix.count)))) else {
            throw no("\(q(key)) is not the id of an account, tool or Mac.")
        }
    }
    static func check(_ p: CataloguePanel) throws {
        let lists = Set(CataloguePanel.List.allCases.map(\.rawValue))
        guard Set(p.sections).count == p.sections.count, Set(p.onlyWhenNeeded).count == p.onlyWhenNeeded.count else { throw no("A panel section is listed twice.") }
        guard p.sections.contains(.needs) else { throw no("The needs section cannot be hidden: it is where the owner is warned.") }
        guard Set(p.rows.keys).union(p.order.keys).union(p.hidden.keys).isSubset(of: lists) else { throw no("The panel has no such list. Use \(lists.sorted().joined(separator: ", ")).") }
        guard p.rows.values.allSatisfy((1...6).contains) else { throw no("Choose 1 to 6 rows, or null for all of them.") }
        if let c = p.chart {
            guard (c.more?.count ?? 0) <= 2, c.kind != .off || c.more == nil else { throw no("Choose up to three graphs.") }
            if let d = c.details, Set(d).count != d.count { throw no("Choose each account detail once.") }
            if let b = c.beside, !["highest", "tokens"].contains(b), !(b.hasPrefix("account:") && panelID(String(b.dropFirst(8)))) {
                throw no("Choose highest, tokens, account:<id> or null beside the icon.")
            }
            if let s = c.strip { try MenuStrip.check(s, isOwn: false) }
            for g in [c.single] + (c.more ?? []) {
                guard g == g.single, g.kind != .off || c.kind == .off, g.style.map(g.styles.contains) ?? true else { throw no("Choose a style that fits this graph.") }
                if let ids = g.only {
                    guard g.kind != .off, !g.kind.isTotal || g.by != .total,
                          g.macs != .this || !(g.kind == .cpu || g.kind.isTotal && g.by == .mac), (1...4).contains(ids.count), Set(ids).count == ids.count,
                          ids.allSatisfy(panelID), !g.kind.isTotal || g.by != .project || ids.allSatisfy({ g.by.selectionID($0) == $0 }),
                          !g.kind.isTotal || g.by != .provider || ids.allSatisfy({ Provider(rawValue: $0) != nil })
                    else { throw no("Choose one to four distinct ids for this graph, or null for all.") }
                }
            }
        }
        if let colours = p.colours {
            guard colours.count <= 64 else { throw no("There would be more than 64 colours.") }
            for (key, value) in colours {
                try colourKey(key)
                guard value.utf8.count == 7, value.hasPrefix("#"), value.utf8.dropFirst().allSatisfy({ "0123456789ABCDEF".utf8.contains($0) }) else {
                    throw no("The panel's colours (#RRGGBB): \(q(key)) is not allowed here.")
                }
            }
        }
        for ids in Array(p.order.values) + Array(p.hidden.values) {
            guard ids.count <= 60, Set(ids).count == ids.count else { throw no("An item of the panel is listed twice, or there are more than 60.") }
            // An id, never an address: this travels to the other Macs and is shown to agents.
            for id in ids { guard panelID(id) else { throw no("\(q(id)) is not the id of an account, tool or Mac.") } }
        }
    }
}
