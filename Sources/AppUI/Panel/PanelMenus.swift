import AppKit
import HelperCore

/// The menus under the controls. Real AppKit menus, made only when asked for.
@MainActor enum PanelMenus {
    /// Everything the button itself does not do. Rules, limits and shortcuts are in Settings.
    static func awake(_ s: PanelStore) -> NSMenu {
        // From the reading itself: the icon opens this menu while the panel is closed, and the panel's picture is then as old as its last opening.
        let facts = s.isDown ? nil : s.model.fleet.map { PanelFacts($0) }, r = facts?.me?.awake?.report, m = PanelMenu(), ready = r != nil && !s.actions.busy.contains("awake"), now = Date()
        func set(_ x: [String: JSONValue]) { s.awake(x) }
        if let facts, let r, r.mode == .auto { let act = PanelStore.timer(r); m.add(facts.awake.title, enabled: ready) { set(act) }; m.addItem(.separator()) }      // the usual thing first
        for (mode, title, note) in [(AwakeMode.auto, PanelWords.automatic, PanelWords.automaticHelp as String?), (.on, PanelWords.always, nil), (.off, PanelWords.off, nil)] { m.add(title, note: note, on: r?.mode == mode, enabled: ready) { set(["action": "mode", "mode": .string(mode.rawValue)]) } }
        m.addItem(.separator())
        let time = PanelMenu()
        for h in [1, 2, 4, 8] { time.add(PanelWords.hours(h)) { set(["action": "start", "for_s": .number(Double(h) * 3600)]) } }
        if let morning = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 8), matchingPolicy: .nextTime) { time.add(PanelWords.until(PanelWords.when(morning, now: now))) { set(["action": "start", "until": Wire.value(morning)]) } }
        m.add(PanelWords.keepAwakeFor, enabled: ready, menu: time) {}
        if let r, !r.rules.isEmpty { m.add(r.rulesPaused ? PanelWords.resumeRules : PanelWords.pauseRules, enabled: ready) { set(["action": r.rulesPaused ? "resume" : "pause", "id": "rules"]) } }   // what it says, even if a shortcut has just done it
        // What is saved but not in force is kept apart, so nobody thinks it keeps the Mac awake.
        for (title, all) in [(PanelWords.requests, r?.reasons.filter { $0.state == .active } ?? []), (PanelWords.pausedRequests, r?.reasons.filter { $0.state != .active } ?? [])] where !all.isEmpty {
            m.addItem(.separator()); m.addItem(.sectionHeader(title: title))
            for x in all.prefix(8) {
                let name = Text.safe(x.title, max: 40), title = PanelWords.join([x.quoted ? PanelWords.quote(name) : name, x.until.map { PanelWords.until(PanelWords.when($0, now: now)) }])
                if x.can.contains("end") { let end = PanelMenu(); end.add(PanelWords.end, enabled: ready) { set(["action": "end", "id": .string(x.id)]) }; m.add(title, menu: end) {} } else { m.add(title, enabled: false) {} }
            }
        }
        if let others = r?.others, !others.isEmpty {
            m.addItem(.separator()); m.addItem(.sectionHeader(title: PanelWords.alsoAwake))
            for n in Set(others.map { Text.safe($0.name, max: 40) }).sorted().prefix(6) { m.add(n, enabled: false) {} }
        }
        m.addItem(.separator()); m.add(PanelWords.awakeSettings) { s.links.openSettings("awake") }
        return m
    }
    static func vpn(_ s: PanelStore) -> NSMenu {
        let m = PanelMenu(), macs = s.model.fleet?.macs ?? [], me = s.model.me
        func flip(_ on: Bool, _ mac: String) { s.actions.run("vpn", "vpn", ["action": on ? "on" : "off", "on": .string(mac)]) }
        func both(_ mac: String) -> PanelMenu { let b = PanelMenu(); b.add(PanelWords.turnOn) { flip(true, mac) }; b.add(PanelWords.turnOff) { flip(false, mac) }; return b }
        m.addItem(.sectionHeader(title: PanelWords.vpnScope))
        for mac in macs {
            let r = mac.state == .live && !s.framePart.down ? mac.proxy.map(PanelFacts.vpnRoute) : nil, id = mac.id, name = Text.safe(mac.title, max: 30)
            let title = id == me?.id ? PanelWords.thisMac(name) : name, word = r?.word ?? PanelWords.unknown
            // A tick is only for one that works. With several Macs, after a failure or when nobody knows, it asks which way: a click could mean either.
            if let r, r.state != .notSetUp, macs.count > 1 || r.on == nil || [.failed, .stopped, .unknown].contains(r.state) { m.add(title, badge: word, on: r.works, menu: both(id)) {} }
            else { m.add(title, badge: word, on: r?.works == true, enabled: r != nil && r?.state != .notSetUp) { flip(r?.on != true, id) } }
        }
        if macs.count > 1 {
            m.add(PanelWords.allMacs, enabled: !s.framePart.down, menu: both("all")) {}
        }
        m.addItem(.separator()); m.add(PanelWords.vpnSettings) { s.links.openSettings("vpn") }
        return m
    }
    static func sync(_ s: PanelStore) -> NSMenu {
        let m = PanelMenu(), ready = !s.framePart.down && s.model.fleet.map { $0.macs.count > 1 } == true && !s.actions.busy.contains("sync")
        m.add(PanelWords.syncNow, enabled: ready) { s.actions.run("sync", "sync") }
        m.addItem(.separator()); m.add(PanelWords.showMacs) { s.links.openSettings("macs") }
        return m
    }
    /// Under the button only what the panel itself has no place for. From the icon, where nothing is open, the way to the window and to Settings as well.
    static func more(_ s: PanelStore, fromIcon: Bool = false) -> NSMenu {
        let m = PanelMenu()
        if fromIcon { m.add(PanelWords.openWindow, key: "d") { s.links.openDashboard() }; m.addItem(.separator()) }
        if fromIcon || !s.switches.contains(.awake) { m.add(PanelWords.keepAwake, menu: awake(s)) {}; m.addItem(.separator()) }
        let n = s.model.panel.charts.count
        if n < 3 { m.add(GraphWords.add, menu: graph(s, at: n)) {} }
        m.add(PanelWords.customise) { s.links.openSettings("menubar") }
        if fromIcon { m.add(PanelWords.settings, key: ",") { s.links.openSettings("") } }
        m.addItem(.separator()); m.add(PanelWords.quit, key: "q") { s.links.quit() }
        return m
    }
    /// What the graph shows. Everything is one press away, and what is chosen has its tick.
    /// `isInList`: by account the list itself is the limits side by side, so only running totals and the Macs are left to stand above it.
    static func graph(_ s: PanelStore, at slot: Int = 0, isInList: Bool = false) -> NSMenu {
        let charts = s.model.panel.charts
        let m = PanelMenu(), c = charts.indices.contains(slot) ? charts[slot] : PanelChart(.off), ready = !s.actions.busy.contains("graph")
        func set(_ f: (inout PanelChart) -> Void) -> () -> Void { var n = c; f(&n); return { [n] in s.choose(chart: n, at: slot) } }
        // By account the bars are already in the list. Draw a new week as lines and the shorter limit as rings.
        let macs = s.model.fleet?.macs.count ?? 1
        func isList(_ x: PanelChart) -> Bool { var p = s.model.panel; p.charts = [x]; return p.listGraph(macs: macs) != nil }
        for k in isInList ? [PanelChart.Kind.tokens, .cost, .cpu] : [.week, .hours, .tokens, .cost, .cpu] { m.add(GraphWords.kind(k), on: c.kind == k, enabled: ready, set { $0.select(k); if c.kind != k { if k == .week, $0.style == nil { $0.draw(.lines) } else if isList($0) { $0.style = .rings } } }) }
        if isInList {
            m.add(say("Panel.graph.weekStack"), enabled: ready, set { $0.select(.week); $0.draw(.lines) })
            return m
        }
        let drawings = c.styles.filter { x in var n = c; n.style = x; return c.drawing == x || !isList(n) }
        if drawings.count > 1 {
            let styles = PanelMenu()
            for style in drawings { styles.add(GraphWords.style(style, for: c.kind), on: c.drawing == style, enabled: ready, set { $0.draw(style) }) }
            m.add(GraphWords.type, menu: styles) {}
        }
        if c.kind.isTotal {
            if c.drawing != .year { m.addItem(.separator()); for p in PanelChart.Period.allCases { m.add(GraphWords.period(p), on: c.period == p, enabled: ready, set { $0.period = p; $0.select($0.kind) }) } }
            m.addItem(.separator()); m.addItem(.sectionHeader(title: say("Chat.split"))); for b in PanelChart.Split.allCases { m.add(GraphWords.split(b), on: c.by == b, enabled: ready, set { $0.split(b) }) }
        }
        if c.kind != .off, c.macs == .this || s.model.fleet.map({ $0.macs.count > 1 }) == true { m.addItem(.separator()); for x in PanelChart.Macs.allCases { m.add(x == .all ? PanelWords.allMacs : GraphWords.thisMac, on: c.macs == x, enabled: ready, set { $0.macs = x; if $0.kind == .cpu || $0.kind.isTotal && $0.by == .mac { $0.only = nil } }) } }
        m.addItem(.separator()); m.add(say("Panel.graph.edit")) { MenuGraphs.edit(slot); s.links.openSettings("menubar") }
        if c.kind != .off { m.add(GraphWords.hide, enabled: ready, set { $0.kind = .off }) }
        return m
    }
    /// What the figures of the list are: used or left, and of which limit. Then the graph, one step deeper.
    static func column(_ s: PanelStore) -> NSMenu {
        let m = PanelMenu(), ready = !s.actions.busy.contains("graph"), l = s.model.panel.limits, list = s.listLimit
        m.add(PanelWords.usedColumn, on: l == .used, enabled: ready) { s.choose(limits: .used) }; m.add(PanelWords.leftColumn, on: l == .left, enabled: ready) { s.choose(limits: .left) }
        m.addItem(.separator())
        let has5 = list == .hours || s.accounts.all.contains { $0.meters.contains { $0.id == "5h" } }
        for x in [PanelChart.List.week, .hours, .first] where x != .hours || has5 { m.add(GraphWords.list(x), on: list == x, enabled: ready) { s.choose(list: x) } }
        // A graph that stands above the list has its own menu.
        if let slot = s.listSlot ?? s.graphsAbove.first(where: { $0.graph.chart.kind == .week })?.slot ?? s.graphsAbove.first?.slot,
           !s.isByMac, s.model.panel.charts.indices.contains(slot) {
            var weekly = s.model.panel.charts[slot]
            let selected = weekly.weeklyLines
            weekly.select(.week); weekly.draw(.lines)
            m.add(say("Panel.graph.weekStack"), on: selected, enabled: ready) { s.choose(chart: weekly, at: slot) }
        }
        guard s.graph == nil else { return m }
        m.addItem(.separator()); m.add(say("Field.menubar.chart"), enabled: ready, menu: graph(s, at: s.model.panel.charts.count, isInList: !s.isByMac)) {}
        if s.limitList != nil { m.add(PanelWords.openWindow) { s.showGraph(at: s.listSlot ?? 0) } }
        return m
    }
    /// What else can be done with a request. The three dots stay the same while a request is answered, so it is given the very one it was opened for.
    static func answers(_ s: PanelStore, _ i: PanelPicture.Item) -> NSMenu {
        let m = PanelMenu(); m.add(PanelWords.clearItem) { s.clear(i) }; m.add(PanelWords.snooze) { s.snooze(i) }; return m
    }
    /// A right click on a Mac.
    static func mac(_ s: PanelStore, _ id: String) -> NSMenu {
        let m = PanelMenu()
        m.add(PanelWords.rename) { Renaming.shared.open = PanelStore.nameKey(.mac(id)) }
        let ended = s.picture.signIns.filter { $0.mac == id }; if !ended.isEmpty { m.addItem(.separator()); for x in ended { m.add(PanelWords.signInAgainHere(x.provider.title)) { s.activate(x.stop) } } }
        m.addItem(.separator()); m.add(PanelWords.showMac) { s.activate(.showMac(id)) }
        return m
    }
}

/// A menu whose items run closures.
@MainActor public final class PanelMenu: NSMenu {
    private final class Act: NSObject { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f }; @objc func go() { f() } }
    public static let showMenu = PanelWords.showMenu
    public convenience init() { self.init(title: ""); autoenablesItems = false }
    public func add(_ title: String, note: String? = nil, badge: String? = nil, on: Bool = false, enabled: Bool = true, key: String = "", menu: NSMenu? = nil, _ f: @escaping () -> Void) {
        let a = Act(f), i = NSMenuItem(title: title, action: #selector(Act.go), keyEquivalent: key)
        i.target = a; i.representedObject = a; i.state = on ? .on : .off; i.isEnabled = enabled; i.subtitle = note; i.submenu = menu
        if let badge { i.badge = NSMenuItemBadge(string: badge) }
        addItem(i)
    }
    /// Takes over what a newly made menu says while this one is open. A submenu somebody is in stays the same one, and stays open.
    public func become(_ new: NSMenu) { Self.join(self, new) }
    private static func join(_ old: NSMenu, _ new: NSMenu) {
        let fresh = new.items; new.removeAllItems()
        for (i, n) in fresh.enumerated() {
            if i < old.numberOfItems {
                let o = old.items[i]
                if o.isSeparatorItem == n.isSeparatorItem, o.isSectionHeader == n.isSectionHeader, (o.submenu == nil) == (n.submenu == nil) {
                    if o.title != n.title { o.title = n.title }; if o.subtitle != n.subtitle { o.subtitle = n.subtitle }; o.state = n.state; o.isEnabled = n.isEnabled
                    o.representedObject = n.representedObject; o.target = n.target; o.action = n.action
                    if let a = o.submenu, let b = n.submenu { join(a, b) }
                    continue
                }
                old.removeItem(at: i)
            }
            old.insertItem(n, at: i)
        }
        while old.numberOfItems > fresh.count { old.removeItem(at: old.numberOfItems - 1) }
    }
}
