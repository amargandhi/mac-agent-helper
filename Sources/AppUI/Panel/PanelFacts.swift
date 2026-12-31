import Foundation
import HelperCore
import HelperFacts

/// Turns one snapshot into the panel's picture and the menu bar icon's state. No drawing here, so it can be tested.
struct PanelFacts {
    static let veryLowDisk: Int64 = PanelRules.veryLowDisk
    let fleet: FleetSnapshot, down: Bool, readAt: Date?, panel: CataloguePanel, now: Date
    /// Antigravity's limits are only in its own app. Without that app here there is nowhere to send anybody.
    var hasAntigravity = true
    /// The first set-up on this Mac was left before Finish (SetupGuide.isUnfinished).
    var setupLeft = false
    init(_ fleet: FleetSnapshot, down: Bool = false, readAt: Date? = nil, panel: CataloguePanel = .init(), now: Date = Date()) { self.fleet = fleet; self.down = down; self.readAt = readAt; self.panel = panel; self.now = now }
    /// These rows are asked for once for each Mac and more, and nothing here can change, so they are made once.
    private final class Kept { var accounts: [PanelPicture.Account]?, agents: [PanelPicture.Agent]? }
    private let kept = Kept()

    @MainActor static func picture(_ m: AppModel, now: Date = Date()) -> PanelPicture {
        let down = if case .down = m.connection { true } else { false }
        var p: PanelPicture
        if let fleet = m.fleet {
            var f = PanelFacts(fleet, down: down, readAt: m.readAt, panel: m.panel, now: now)
            f.setupLeft = !m.isPreview && SetupGuide.isLeft(done: m.me?.setup?.done)      // found in review: set-up finished another way is not left
            f.hasAntigravity = m.isPreview || !fleet.accounts.contains { $0.provider == .antigravity } || AccountApp.here("antigravity") != nil
            p = f.picture; p.history = p.phase == .noAccounts ? nil : f.history(m.today); p.graphs = m.panel.charts.map { var g = f.graph($0, m.graph, tones: m.tones, years: m.years); g.isOut = p.phase == .noAccounts && $0.kind != .cpu; return g }
            if !down { p.spend = .init(m.today, now: now) }
        }
        else { p = PanelPicture(); p.down = down; if down { p.phase = .ready }; if down { p.alert = helperDown(PanelWords.noReadings); p.alerts = 1 } }
        if m.fleet == nil { p.layout = .init(m.panel); p.layout.middle = placed(p.layout.middle, m.panel, isByMac: p.layout.group == .mac) }
        if m.isUnreadable, var a = p.alert { a.title = PanelWords.unreadable; a.button = PanelWords.checkAgain; p.alert = a }
        else if down, m.needsApproval, var a = p.alert { a.title = PanelWords.needsApproval; a.button = PanelWords.openLoginItems; p.alert = a }   // starting it does not help until it is allowed
        return p
    }
    /// With the helper down, or before it has looked, nobody can say that there are no accounts.
    func phase(_ rows: [PanelPicture.Account]) -> PanelPicture.Phase { !rows.isEmpty || down ? .ready : fleet.isLookingForAccounts ? .reading : .noAccounts }
    var picture: PanelPicture {
        let rows = accounts, working = agents, needed = { (l: CataloguePanel.List) in panel.onlyWhenNeeded.contains(l) }
        var p = PanelPicture(phase: phase(rows), down: down)
        let hidden = Set(panel.hidden["usage"] ?? []), visible = sorted(rows).filter { !hidden.contains($0.id) }
        p.accounts = .init(all: visible.filter { !needed(.usage) || $0.needsAttention }, most: panel.rows["usage"] ?? .max)
        if !needed(.usage) {
            p.allowances = AllowanceRow.rows(fleet, down: down, now: now).filter { $0.leading != nil }
            if !p.allowances.isEmpty { p.phase = .ready }
        }
        p.agents = .init(all: chosen(working, .agents) { $0.provider?.rawValue ?? "" }.filter { !needed(.agents) || $0.state == .waiting }, most: panel.rows["agents"] ?? .max)
        p.macs = .init(all: chosen(fleet.macs.map(mac), .macs, id: \.id).filter { !needed(.macs) || $0.level == .critical || $0.level == .old }, most: panel.rows["macs"] ?? .max)
        p.layout = .init(panel, macs: rows.isEmpty ? 0 : fleet.macs.count); p.layout.middle = Self.placed(p.layout.middle, panel, isByMac: p.layout.group == .mac)
        if p.layout.group == .mac {
            p.groups = .init(all: p.macs.all.map { group($0, p.accounts.all, working) }, most: p.macs.most)
            let placed = Set(p.macs.all.map(\.id)); p.others = p.accounts.all.filter { a in placed.isDisjoint(with: a.places) && a.needsAttention }
        }
        let all = alerts
        p.alert = all.first.map(inPanel); p.alerts = all.count + max(0, needs.count - 1)
        p.snoozed = snoozed.map(item); p.signIns = signIns; p.agentsNote = agentsNote(working); p.syncFailed = has(.sync)
        p.storage = storage; p.backups = backups; p.awake = awake; p.awakeHeld = awakeHeld; p.vpn = vpn; p.sync = sync; p.list = shownLimit
        return p
    }
    /// By account the standard layout has the agents at work straight after the accounts, and then the Macs. Only the drawing says so: what is kept and shared stays the one standard order, and an order of the owner's own is drawn as it is.
    static func placed(_ all: [CataloguePanel.Section], _ p: CataloguePanel, isByMac: Bool) -> [CataloguePanel.Section] {
        guard p.isStandard, !isByMac, let a = all.firstIndex(of: .agents), let m = all.firstIndex(of: .macs), m < a else { return all }
        var out = all; out.swapAt(a, m); return out
    }
    /// The owner's order first, then the rest as they came, without the hidden ones.
    private func chosen<T>(_ all: [T], _ l: CataloguePanel.List, id: (T) -> String) -> [T] {
        let hidden = Set(panel.hidden[l.rawValue] ?? []), order = panel.order[l.rawValue] ?? []
        let seen = all.filter { !hidden.contains(id($0)) }; guard !order.isEmpty else { return seen }
        return seen.enumerated().map { (order.firstIndex(of: id($0.element)) ?? .max, $0.offset, $0.element) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    var me: MacSnapshot? { fleet.macs.first { $0.id == fleet.me } ?? fleet.macs.first }
    func live(_ m: MacSnapshot) -> Bool { PanelRules.live(m, down: down) }
    func title(_ id: String) -> String { Text.safe(fleet.macs.first { $0.id == id }?.title ?? id, max: 40) }
    /// For second lines, where a long name would push out the facts: "Desk - MacBook Pro" is Desk, unless that could be two Macs.
    func short(_ id: String) -> String {
        func cut(_ s: String) -> String { s.count > 10 ? s.components(separatedBy: " - ")[0].trimmingCharacters(in: .whitespaces) : s }
        let full = title(id), c = cut(full)
        return c.isEmpty || fleet.macs.contains(where: { $0.id != id && cut(title($0.id)) == c }) ? full : c
    }
    private func when(_ d: Date) -> String { PanelWords.when(d, now: now) }
    private func age(_ d: Date) -> String { PanelWords.age(max(0, now.timeIntervalSince(d))) }
    private static func tool(_ s: String) -> String { Provider(rawValue: s)?.title ?? Text.safe(s, max: 24) }

    // MARK: Work, for the icon and the headings

    static func state(_ r: AgentRun) -> PanelPicture.Agent.State? {
        switch PanelRules.state(r) {
        case .waiting: .waiting
        case .quiet: .quiet
        case .working: .working
        case nil: nil
        }
    }
    func workingRuns(_ macs: [MacSnapshot]) -> [AgentRun] { PanelRules.workingRuns(macs, down: down) }
    func work(_ macs: [MacSnapshot]) -> MenuBarState.Work {
        switch PanelRules.work(macs, down: down) {
        case .work: .work
        case .idle: .idle
        case .unknown: .unknown
        }
    }
    /// The largest share in use of the accounts the owner has not hidden.
    var fullest: MenuBarState.Fullest? {
        let hidden = Set(panel.hidden["usage"] ?? []), mine = fleet.accounts.filter { !hidden.contains($0.id) }; var isPartial = false
        let all = mine.flatMap { a -> [(Double, LimitWindow)] in
            let known = stale(a) ? [] : (a.limits.value ?? []).compactMap { w in w.isCurrent(at: now) ? w.usedPercent.map { ($0, w) } : nil }
            if known.isEmpty || known.count < a.limits.value?.count ?? 0 { isPartial = true }
            return known
        }
        return all.max { $0.0 < $1.0 }.map { .init(percent: Int(min(100, max(0, $0.0))), isUnderOne: $0.0 > 0 && $0.0 < 1, period: period($0.1), isPartial: isPartial) }
    }

    // MARK: What needs the owner

    /// What waits on each Mac, sorted the one way every reader does. nil when nobody can say.
    /// This Mac's helper keeps its own list, so another reading here that failed does not make it old. Only the list's own state does.
    private var list: RequestList? {
        guard !down else { return nil }; var f = fleet
        if let i = f.macs.firstIndex(where: isMe), f.macs[i].desk == nil { f.macs[i].state = .live }
        return RequestList(f, now: now)
    }
    /// Requests that wait now, on the Macs whose list is current. What another Mac last asked may be long settled, so it is only counted on that Mac's row.
    var needs: [NeedItem] { let all = (list?.pending ?? []).filter { LinkNotice($0) == nil }; return has(.storage) ? all.filter { $0.by != Self.helper } : all }   // a move that failed is already said as storage trouble
    /// Put off by the owner, the first to come back first.
    var snoozed: [NeedItem] { (list?.snoozed ?? []).sorted { ($0.snoozedUntil ?? now, $0.key) < ($1.snoozedUntil ?? now, $1.key) } }
    /// Who the helper's own notes are from. Only what an agent asks is worth a notification.
    static let helper = "Mac Agent Helper"
    private static func helperDown(_ detail: String) -> PanelPicture.Alert {
        .init(id: "helper", symbol: Symbols.warning, level: .critical, title: PanelWords.helperDown, lines: [detail], button: PanelWords.startHelper, fix: .startHelper)
    }
    /// The one thing at the top of the panel. The icon and the window use the same order.
    var alert: PanelPicture.Alert? { down ? alerts[0] : Issue.allCases.lazy.compactMap { alerts($0).first }.first }
    /// Everything that needs looking at, first the one that matters most. Two Macs with the same trouble are two.
    var alerts: [PanelPicture.Alert] { down ? [Self.helperDown(readAt.map { PanelWords.lastUpdate(when($0)) } ?? PanelWords.noReadings)] : Issue.allCases.flatMap(alerts) }
    /// Whether there is such a thing at all. Cheap enough for the icon to ask after each reading.
    func has(_ i: Issue) -> Bool {
        switch i {
        case .helper: down
        case .request: !needs.isEmpty || asked != nil
        case .waiting: !waiting.isEmpty
        case .link: !linkNotices.isEmpty
        case .vpn: macs.contains { Self.badVPN($0, known: false) }
        case .route: macs.contains { Self.badVPN($0, known: true) }
        case .storage: macs.contains { !Self.badStores($0).isEmpty }
        case .space: macs.contains { Self.fullDisk($0) != nil }
        case .sync: macs.contains { Self.syncTrouble($0) != nil }
        case .backup: macs.contains(where: Self.badBackup)
        }
    }
    private func alerts(_ i: Issue) -> [PanelPicture.Alert] {
        switch i {
        case .helper: []
        case .request: (request.map { [$0] } ?? []) + (asked.map { [settingsAlert($0)] } ?? [])
        case .waiting: waiting.map(waitingAlert)
        case .link: linkNotices.map(linkAlert)
        case .vpn, .route:
            each("vpn", macs.filter { Self.badVPN($0, known: i == .route) }) { m in
                guard let p = m.proxy else { return nil }
                return .init(id: "", symbol: Part.vpnProblem.name, part: Self.vpnPart(p), level: i == .vpn ? .critical : .fast, title: PanelWords.vpnFailed(title(m.id)), lines: Array(vpnLines(p).prefix(2)), button: PanelWords.openVPN, fix: .settings("vpn"), issue: i)
            }
        case .storage:
            each("storage", macs.flatMap { m in Self.badStores(m).map { (m, $0) } }, mac: \.0) { m, s in
                .init(id: "", symbol: Symbols.warning, part: .storage, level: .fast, title: PanelWords.storageTrouble(title(m.id)), lines: [Text.safe(s.spec.title, max: 40), Text.safe(s.message, max: 160)].filter { !$0.isEmpty }, button: PanelWords.openStorage, fix: .settings("storage"), issue: i)
            }
        case .space:
            each("disk", macs) { m in
                guard let d = Self.fullDisk(m) else { return nil }
                return .init(id: "", symbol: Symbols.internalDrive, level: .critical, title: PanelWords.diskNearlyFull(title(m.id), Figures.bytes(d.freeBytes)), button: isMe(m) ? PanelWords.freeSpace : PanelWords.openWindow, fix: isMe(m) ? .freeSpace : .dashboard, issue: i)
            }
        case .sync:
            each("sync", macs) { m in
                guard let p = Self.syncTrouble(m) else { return nil }
                return .init(id: "", symbol: Symbols.warning, part: .sync, level: .fast, title: p.error != nil ? PanelWords.syncFailed(title(m.id)) : PanelWords.syncTwo(title(m.id)), lines: [p.error.map { PanelWords.join([title(p.id), Text.safe($0, max: 160)]) } ?? PanelWords.twoVersions(p.conflicts)], button: PanelWords.showMacs, fix: .settings("macs"), issue: i)
            }
        case .backup:
            each("backup", macs.filter(Self.badBackup)) { m in
                guard let b = m.backup else { return nil }
                let missed = Self.notCopied(b)
                return .init(id: "", symbol: Symbols.driveProblem, part: .backups, level: .fast, title: missed > 0 ? PanelWords.backupIncomplete(title(m.id)) : PanelWords.backupFailed(title(m.id)), lines: [missed > 0 ? PanelWords.notCopied(missed) : Text.safe(b.message, max: 160)].filter { !$0.isEmpty }, button: PanelWords.openBackups, fix: .settings("backups"), issue: i)
            }
        }
    }
    /// The same alert for each Mac it is true of, with an id of its own.
    private func each<T>(_ id: String, _ all: [T], mac: (T) -> MacSnapshot, _ make: (T) -> PanelPicture.Alert?) -> [PanelPicture.Alert] {
        all.compactMap { x in make(x).map { ($0, mac(x).id) } }.enumerated().map { n, x in var a = x.0; a.mac = x.1; a.id = n == 0 ? id : "\(id)/\(x.1)/\(n)"; return a }
    }
    private func each(_ id: String, _ all: [MacSnapshot], _ make: (MacSnapshot) -> PanelPicture.Alert?) -> [PanelPicture.Alert] { each(id, all, mac: { $0 }, make) }
    /// A settings link only changes this Mac. A fault elsewhere opens the affected Mac.
    func routed(_ alert: PanelPicture.Alert) -> PanelPicture.Alert {
        guard let id = alert.mac, id != fleet.me, case .settings = alert.fix else { return alert }
        var a = alert; a.fix = .dashboard; a.button = PanelWords.showMac; return a
    }
    /// The same alert with the panel's own first step: read a request before going to its app, and look at another Mac in the window, because its settings are not on this one.
    private func inPanel(_ alert: PanelPicture.Alert) -> PanelPicture.Alert {
        var a = routed(alert)
        if a.issue == .request, case .openAgent = a.fix { a.app = a.fix; a.appButton = a.button; a.fix = .read; a.button = PanelWords.showItem }
        if a.issue == .waiting, a.fix == .dashboard { a.button = PanelWords.showAgent }
        else if a.mac != nil, a.issue == .space { a.fix = .dashboard; a.button = PanelWords.showMac }
        return a
    }
    private static func badVPN(_ m: MacSnapshot, known: Bool) -> Bool { m.proxy.map { let s = vpnRoute($0).state; return known ? s == .stopped || s == .direct : s == .failed } ?? false }
    private func isMe(_ m: MacSnapshot) -> Bool { m.id == me?.id }
    /// This Mac before the others, and those in the owner's order. Only Macs that answer now can report trouble.
    private var macs: [MacSnapshot] { fleet.macs.filter { live($0) && isMe($0) } + fleet.macs.filter { live($0) && !isMe($0) } }
    private static func badStores(_ m: MacSnapshot) -> [StoreStatus] { PanelRules.badStores(m) }
    static func badBackup(_ m: MacSnapshot) -> Bool { PanelRules.badBackup(m) }
    static func notCopied(_ b: BackupStatus) -> Int { PanelRules.notCopied(b) }
    /// A finished sync that failed with a Mac that could be reached, else one that kept two versions. A Mac that is away is not a failure.
    private static func syncTrouble(_ m: MacSnapshot) -> SyncStatus.PeerSync? {
        guard let s = m.sync, !s.running, s.lastFinished != nil else { return nil }
        return s.perPeer.first { $0.reachable && $0.error != nil } ?? s.perPeer.first { $0.reachable && $0.conflicts > 0 }
    }
    private static func lowDisk(_ m: MacSnapshot) -> DriveInfo? { PanelRules.lowDisk(m) }
    private static func fullDisk(_ m: MacSnapshot) -> DriveInfo? { PanelRules.fullDisk(m) }

    private var request: PanelPicture.Alert? {
        guard let first = needs.first(where: { $0.mac == me?.id }) ?? needs.first else { return nil }
        let items = ([first] + needs.filter { $0.key != first.key || $0.mac != first.mac }).map(item)
        let app = holder(first)
        return .init(id: "item", symbol: Symbols.question, part: .requests, level: .fast, title: PanelWords.needsYou(Self.tool(first.by), title(first.mac)), lines: [items[0].text],
                     button: app.map { PanelWords.openApp($0.host) } ?? PanelWords.showItem, fix: app.map { .openAgent(pid: $0.pid, host: $0.host) } ?? .read, items: items, issue: .request)
    }
    func item(_ n: NeedItem) -> PanelPicture.Item {
        .init(id: n.id, head: PanelWords.join([title(n.mac), Self.tool(n.by), asker(n)?.project.map { Text.safe($0, max: 40) }, age(n.createdAt)]), text: PanelWords.quote(Text.safe(n.text, max: 400)), asked: n.text, mac: n.mac == me?.id ? nil : n.mac,
              key: n.key, until: n.snoozedUntil.flatMap { $0 > now ? PanelWords.snoozedUntil(when($0)) : nil }, app: holder(n).map { .openAgent(pid: $0.pid, host: $0.host) })
    }
    /// The very run that asked, when its helper saw it ask and it is still there.
    func asker(_ n: NeedItem) -> AgentRun? { n.agentRun.flatMap { id in fleet.macs.first { $0.id == n.mac && live($0) }?.agents.first { $0.id == id } } }
    /// The choices an agent on this Mac may not make itself. Its Settings show each one, and only a person there can say yes.
    var asked: SetupRequest? { down ? nil : me?.setup?.asked.flatMap { $0.isOpen && $0.until > now ? $0 : nil } }
    private func settingsAlert(_ a: SetupRequest) -> PanelPicture.Alert {
        .init(id: "setup/\(a.id)", symbol: Symbols.question, part: .requests, level: .fast, title: a.from != nil ? SetupWord.unnamedAsks(a.fields.count) : PanelWords.asksToChange(Self.tool(a.by), a.fields.count), button: PanelWords.reviewChange, fix: .settings("setup"), issue: .request, mac: me?.id)
    }
    /// The one app on this Mac that holds the agent asking. nil when it is elsewhere, or could be more than one.
    private func holder(_ n: NeedItem) -> (pid: Int32, host: String)? {
        if n.agentRun != nil { return n.mac != me?.id ? nil : asker(n).flatMap { Self.isApp($0.host) ? ($0.pid, Text.safe($0.host, max: 16)) : nil } }
        guard n.mac == me?.id, let runs = me?.agents.filter({ $0.tool == n.by }), let first = runs.first, Self.isApp(first.host), Set(runs.map(\.host)).count == 1 else { return nil }
        return (first.pid, Text.safe(first.host, max: 16))
    }
    /// Runs stopped at a question. One that also sent it as a request is that request, waiting or put off, and is not said twice.
    private var waiting: [(MacSnapshot, AgentRun)] {
        let stopped = macs.flatMap { m in m.agents.filter { Self.state($0) == .waiting }.sorted { ($0.startedAt ?? .distantPast, $0.id) < ($1.startedAt ?? .distantPast, $1.id) }.map { (m, $0) } }
        guard !stopped.isEmpty, let l = list else { return [] }
        let said = Set((l.pending + l.snoozed).compactMap { n in n.agentRun.map { n.mac + "/" + $0 } }); return stopped.filter { !said.contains($0.0.id + "/" + $0.1.id) }
    }
    /// An agent stopped at a question, which only a person can answer.
    private func waitingAlert(_ m: MacSnapshot, _ r: AgentRun) -> PanelPicture.Alert {
        let here = isMe(m) && Self.isApp(r.host), host = Text.safe(r.host, max: 16), id = "\(m.id)/\(r.id)"
        return .init(id: "waiting/\(id)", symbol: Symbols.waiting, level: .fast, title: PanelWords.waitsFor(title(m.id), Self.tool(r.tool)), lines: r.project.map { [Text.safe($0, max: 40)] } ?? [],
                     button: here ? PanelWords.openApp(host) : PanelWords.openWindow, fix: here ? .openAgent(pid: r.pid, host: host) : .dashboard, issue: .waiting, mac: m.id, agent: id)
    }
    /// Linking's own notices, from this Mac's helper only: every Mac raises its own about the same Mac, and one is enough.
    var linkNotices: [LinkNotice] { down ? [] : (list?.pending ?? []).filter { $0.mac == me?.id }.compactMap(LinkNotice.init) }
    /// "New Mac joined", or a Mac whose key changed: Remove is the one button; trusting a new key is for Settings, Macs.
    /// A new Mac waiting for the owner: Allow is the button; Remove is beside it in Settings, Macs.
    private func linkAlert(_ n: LinkNotice) -> PanelPicture.Alert {
        let joined = n.kind != .keyChanged, body = n.title.map(n.kind.body) ?? Text.safe(n.need.text, max: 200), waiting = n.kind == .waiting
        return .init(id: "link/\(n.need.id)", symbol: joined ? "plus.circle" : "key", part: .macs, level: joined ? .fast : .critical, title: n.kind.title, lines: [body],
                     button: waiting ? LinkWords.noticeAllow : LinkWords.noticeRemove, fix: waiting ? .linkAllow(n.mac) : .linkRemove(n.mac), issue: .link, mac: me?.id)
    }
    static func isApp(_ host: String) -> Bool { !["", "unknown", "ssh", "screen", "tmux"].contains(host.lowercased()) }

    // MARK: Accounts

    func stale(_ a: AccountUsage) -> Bool { down || a.limits.state != .live }
    /// When the limits of an account were last checked. Nil for an old reading, which says its time by itself, and nil when one of them was not in that check, because one time would not be true of all. It is no part of the picture, so no row changes for it.
    func checked(_ id: String) -> String? {
        guard let a = fleet.accounts.first(where: { $0.id == id }), !stale(a), let all = a.limits.value, !all.isEmpty, all.allSatisfy({ $0.readAt == nil }), let at = a.limits.at else { return nil }
        return DashWords.checked(when(at))
    }
    @MainActor static func checked(_ id: String, _ m: AppModel, now: Date) -> String? {
        let down = if case .down = m.connection { true } else { false }
        return m.fleet.flatMap { PanelFacts($0, down: down, now: now).checked(id) }
    }
    /// When a live reading was made, once it is more than five minutes old and the account has been used since: its figures are behind then. That there was use is all the helper's estimate is asked for, and it is never shown as the figure. Where nobody worked the figure still holds, and nothing is said.
    func behind(_ a: AccountUsage) -> String? {
        guard !stale(a), let at = a.limits.at, now.timeIntervalSince(at) > 300 else { return nil }
        let isUsed = (a.limits.value ?? []).contains { w in
            guard w.isCurrent(at: now), let used = w.usedPercent, used < 100, let p = a.paces?.first(where: { $0.windowID == w.id }), p.at > at, let since = p.usedNow else { return false }
            return since >= used + 1
        }
        return isUsed || (workers(a) ?? 0) > 0 ? DashWords.checked(when(at)) : nil
    }
    private func period(_ w: LimitWindow) -> String { w.id == "5h" ? say("Panel.period.fiveHours") : w.isWeek && w.id == "week" ? say("Panel.period.week") : w.title }
    /// When it is all used at the pace the helper gives, only if that comes before the reset.
    private func runOut(_ a: AccountUsage, _ w: LimitWindow) -> (from: Date, to: Date?)? {
        guard !stale(a), w.isCurrent(at: now), let p = a.paces?.first(where: { $0.windowID == w.id }), p.cappedBy == nil, let at = p.allUsedAt, at > now, at < w.resetsAt ?? .distantFuture else { return nil }
        return (at, nil)
    }
    /// The share as the owner wants it. Used and left are both rounded down, so neither ever says more than there is.
    private func share(_ used: Double, _ id: String) -> (figure: String, said: String) {
        let f = PanelWords.percent(panel.limits == .left ? 100 - used : used); return (f, panel.limits == .left ? PanelWords.left(f) : PanelWords.used(f))
    }
    private func meter(_ w: LimitWindow, of a: AccountUsage, hue: Hue) -> PanelPicture.Meter {
        let kept = w.readAt, old = stale(a) || kept != nil, passed = w.resetPassed(at: now), used = passed ? nil : w.usedPercent.map { min(100, max(0, $0)) }, gone = passed || old ? nil : w.elapsedPercent(at: now)?.rounded()
        let it = AllowanceFacts.allowance(w, of: a, hue: hue, now: now, down: down)
        let level: PanelPicture.Level = old || used == nil || it?.isOld == true ? .old : .calm
        let reset = passed ? PanelWords.resetDue(when(w.resetsAt!)) : nil, said = used.map { share($0, w.id) }
        return .init(id: w.id, title: w.words, used: used, elapsed: gone, level: level, percent: used.map { "\(Int($0.rounded(.down)))%" } ?? "", resets: reset ?? w.resetsAt.map { PanelWords.resets(when($0)) },
                     lastRead: kept.map { PanelWords.lastRead(when($0)) },     // a limit the last answer left out
                     to: passed ? nil : w.resetsAt, until: passed ? nil : w.resetsAt.map(when), hue: hue, allowance: it, weeklyReset: WeekTrace.reset(for: w, account: a, now: now), short: w.short, figure: said?.figure ?? "", said: said?.said ?? "")
    }
    /// Which limit the rows are about. Not chosen: the week, if no account with limits is without one. A 5-hour figure beside a week says nothing about who has more left.
    var shownLimit: PanelChart.List {
        if let i = panel.listGraph(macs: fleet.macs.count) { return panel.charts[i].kind == .hours ? .hours : .week }
        if let l = panel.list { return l }
        let read = fleet.accounts.compactMap(\.limits.value).filter { !$0.isEmpty }; return !read.isEmpty && read.allSatisfy { Self.window(.week, in: $0) != nil } ? .week : .first
    }
    /// One limit of every account was chosen as the graph, and by account the list is that graph: it has a bar and a figure for each of them. The default order puts the account closest to that limit first.
    var isGraphList: Bool { panel.listGraph(macs: fleet.macs.count) != nil }
    /// Which of the three orders the list has now.
    var sort: PanelChart.Sort { panel.sort ?? (isGraphList ? .closest : panel.order["usage"]?.isEmpty == false ? .own : .reset) }
    /// Every account in that order, the hidden ones too.
    func sorted(_ all: [PanelPicture.Account]) -> [PanelPicture.Account] {
        func own() -> [PanelPicture.Account] { let order = panel.order["usage"] ?? []; return all.enumerated().sorted { (order.firstIndex(of: $0.element.id) ?? .max, $0.offset) < (order.firstIndex(of: $1.element.id) ?? .max, $1.offset) }.map(\.element) }
        return switch sort { case .own: own(); case .closest: Self.closestFirst(all); case .reset: all }
    }
    /// The largest share used stands first, whether the figures say used or left. Then the accounts without that limit, then figures that are old, then those nobody knows. Two alike stay as they were.
    static func closestFirst(_ all: [PanelPicture.Account]) -> [PanelPicture.Account] {
        func key(_ a: PanelPicture.Account) -> (Int, Double) { if let u = a.shown?.current { (a.isOther ? 1 : 0, -u) } else { (a.shown?.used == nil ? 3 : 2, 0) } }
        return all.enumerated().map { (key($0.element), $0.offset, $0.element) }.sorted { ($0.0.0, $0.0.1, $0.1) < ($1.0.0, $1.0.1, $1.1) }.map(\.2)
    }
    var accounts: [PanelPicture.Account] { if let a = kept.accounts { return a }; let a = madeAccounts; kept.accounts = a; return a }
    private var madeAccounts: [PanelPicture.Account] {
        let names = AccountNames.short(fleet.accounts), times = Dictionary(names.values.map { ($0.lowercased(), 1) }, uniquingKeysWith: +)
        let list = shownLimit, hues = ChartColours.hues(fleet.accounts, own: Colours.accounts), rooms = Dictionary(fleet.macs.map { ($0.id, mac($0).level) }) { a, _ in a }
        return AllowanceFacts.asShown(fleet.accounts.map { a in
            var row = account(a, hue: hues[a.id] ?? Hue.of(a.provider))
            row.name = names[a.id] ?? row.name; if row.name != a.provider.title { row.product = PanelWords.product(a.provider, row.product) }
            row.isNamesake = (times[row.name.lowercased()] ?? 0) > 1
            row.know(agents: workers(a), room: room(for: a, rooms))
            func meter(_ k: PanelChart.Kind) -> PanelPicture.Meter? { Self.window(k, in: a.limits.value ?? []).map { row.meters[$0] } }
            // A limit whose reset has passed keeps its row until a new reading comes: the row says when that was due. Another limit under the same heading would be taken for this one.
            let own = list == .week ? meter(.week) : meter(.hours)
            row.show(list, own, other: own?.due != nil ? nil : list == .week ? meter(.hours) : meter(.week))
            return row
        })
    }
    /// Agents working on this account. An agent does not say which account it uses, so where two of its kind are signed in on one Mac, or a Mac is silent, the number is not known.
    func workers(_ a: AccountUsage) -> Int? {
        guard !down, !a.signedInOn.isEmpty else { return nil }; var n = 0
        for id in a.signedInOn {
            guard let m = fleet.macs.first(where: { $0.id == id }), live(m) else { return nil }
            let runs = m.agents.count { $0.tool == a.provider.rawValue && $0.isWorking }; guard runs > 0 else { continue }
            if fleet.accounts.contains(where: { $0.id != a.id && $0.provider == a.provider && $0.signedInOn.contains(id) }) { return nil }
            n += runs
        }
        return n
    }
    /// Yes when a Mac it is signed in on can take another agent, no only when every Mac says that it is full. Limited and silent are neither.
    private func room(for a: AccountUsage, _ all: [String: PanelPicture.Level]) -> Bool? {
        a.signedInOn.contains { all[$0] == .calm } ? true : !all.isEmpty && all.values.allSatisfy { $0 == .critical } ? false : nil
    }
    /// Two limits that a short word does not tell apart, such as the five hours and the week of a second group of models, have their whole names.
    private static func apart(_ all: [PanelPicture.Meter]) -> [PanelPicture.Meter] {
        let times = Dictionary(grouping: all, by: \.short).mapValues(\.count)
        return all.map { m in var m = m; if times[m.short, default: 0] > 1 { m.short = m.title }; return m }
    }
    private func account(_ a: AccountUsage, hue: Hue) -> PanelPicture.Account {
        let windows = a.limits.value ?? [], meters = Self.apart(windows.map { meter($0, of: a, hue: hue) }), old = stale(a), read = a.limits.at.map { PanelWords.lastRead(when($0)) }
        // Prefer a current allowance that may be lost, then the existing choice of limit.
        func first(_ x: (LimitWindow, PanelPicture.Meter), _ y: (LimitWindow, PanelPicture.Meter)) -> Bool {
            if x.1.level != y.1.level { return x.1.level > y.1.level }
            if (x.1.lost >= 3) != (y.1.lost >= 3) { return x.1.lost >= 3 }
            // The week first: a 5-hour allowance is only a slice of it, and most of them are never needed in full.
            if x.1.lost >= 3, x.0.isWeek != y.0.isWeek { return x.0.isWeek }
            if x.1.lost >= 3 { return (x.1.to ?? .distantFuture) < (y.1.to ?? .distantFuture) }
            if (x.1.used! >= 100) != (y.1.used! >= 100) { return x.1.used! >= 100 }
            let p = runOut(a, x.0)?.from ?? .distantFuture, q = runOut(a, y.0)?.from ?? .distantFuture
            return p != q ? p < q : x.1.used! > y.1.used!
        }
        let tight = zip(windows, meters).filter { $0.1.used != nil }.min(by: first)?.1
        let line = if let tight { PanelWords.join([tight.title, old ? read : tight.words]) }
            else if let m = meters.first { PanelWords.join([PanelWords.usageUnknown, m.resets]) }
            else { a.limits.at == nil && a.limits.why == nil ? PanelWords.noReading : PanelWords.limitsUnknown }
        let due = tight == nil ? meters.lazy.compactMap(\.due).first : nil      // nothing but limits that should have begun again: that is why there is no figure
        let unknown = a.provider == .antigravity ? (hasAntigravity ? PanelWords.seeInApp(a.provider.title) : PanelWords.limitsUnknown) : a.limits.at == nil ? PanelWords.noReading : PanelWords.limitsUnknown
        let isInApp = !down && tight == nil && due == nil && a.provider == .antigravity && hasAntigravity
        let macs = a.signedInOn.map(short), again = (a.signInAgainOn ?? []).map { PanelWords.quote(title($0)) }, email = a.email ?? a.displayName
        let plan = PanelWords.accountPlan(a)
        return .init(id: a.id, provider: a.provider, name: Text.safe(a.displayName, max: 60), tightest: tight, meters: meters,
                     warning: again.isEmpty ? nil : PanelWords.signInAgain(PanelWords.list(again)),
                     line: line, macs: macs.count > 2 ? PanelWords.macCount(macs.count) : macs.joined(separator: ", "),
                     about: PanelWords.join([a.provider.title, plan.map(PanelWords.plan), macs.isEmpty ? PanelWords.noSignIn : PanelWords.signedIn(PanelWords.list(macs))]),
                     foot: meters.isEmpty ? a.limits.why.map { Text.safe($0, max: 120) } ?? (a.limits.at == nil ? PanelWords.noReading : PanelWords.limitsUnknown) : "", isOld: old,
                     note: down || tight != nil ? nil : due ?? unknown, app: isInApp ? "antigravity" : nil,
                     product: plan ?? "", marks: fleet.macs.count < 2 ? [] : fleet.macs.filter { a.signedInOn.contains($0.id) }.map { .init(id: $0.id, name: short($0.id), code: $0.modelCode, symbol: Self.symbol($0)) },
                     reset: old ? nil : (tight ?? meters.first)?.to.map(when), readAt: down ? nil : old ? read : behind(a), address: email.contains("@") ? Text.safe(email, max: 320) : "", places: a.signedInOn)
    }
    /// The helper knows only which tool lost its sign-in on a Mac, not always which account, so it is said once for the tool.
    private var signIns: [PanelPicture.SignIn] {
        Provider.allCases.flatMap { p -> [PanelPicture.SignIn] in
            let on = lostSignIns(p), names = fleet.macs.map(\.id).filter(on.contains) + on.filter { id in !fleet.macs.contains { $0.id == id } }.sorted()
            return names.map { PanelPicture.SignIn(provider: p, mac: $0, text: fleet.macs.count < 2 ? PanelWords.signInAgainHere(p.title) : PanelWords.signInAgain(p.title, PanelWords.quote(title($0)))) }
        }
    }

    private func lostSignIns(_ p: Provider) -> Set<String> { Set(fleet.accounts.filter { $0.provider == p }.flatMap { $0.signInAgainOn ?? [] }) }

    // MARK: By Mac

    /// One Mac with what works there, its room in a word, and the accounts signed in on it, in the order they have everywhere.
    private func group(_ m: PanelPicture.Mac, _ accounts: [PanelPicture.Account], _ working: [PanelPicture.Agent]) -> PanelPicture.MacGroup {
        let up = fleet.macs.first { $0.id == m.id }.map(live) ?? false, mine = working.filter { $0.id.hasPrefix(m.id + "/") }
        // The line under the Mac, what VoiceOver says of it and the rows of the opened Mac all go by what the owner lets the panel show.
        let shown = !panel.shows(.agents) ? [] : chosen(mine, .agents) { $0.provider?.rawValue ?? "" }.filter { !panel.onlyWhenNeeded.contains(.agents) || $0.state == .waiting }
        var on: [String] = []; for a in shown where !on.contains(a.name) { on.append(a.name) }
        return .init(mac: m, work: PanelWords.places(on), isSilent: !up, agents: .init(all: shown, most: panel.rows["agents"] ?? .max), accounts: accounts.filter { $0.places.contains(m.id) },
                     signIns: Provider.allCases.filter { lostSignIns($0).contains(m.id) }.map { .init(provider: $0, mac: m.id, text: PanelWords.signInAgainHere($0.title)) },
                     working: shown)
    }

    // MARK: Agents and Macs

    /// Waiting ones first, then quiet, then the newest.
    var agents: [PanelPicture.Agent] { if let a = kept.agents { return a }; let a = madeAgents; kept.agents = a; return a }
    private var madeAgents: [PanelPicture.Agent] {
        typealias Row = (row: PanelPicture.Agent, start: Date)
        let all: [Row] = fleet.macs.filter(live).flatMap { m -> [Row] in m.agents.compactMap { r -> Row? in Self.state(r).map { (agent(r, $0, on: m), r.startedAt ?? .distantPast) } } }
        return all.sorted { a, b in
            if a.row.state != b.row.state { return a.row.state.rawValue < b.row.state.rawValue }
            return a.start != b.start ? a.start > b.start : a.row.id < b.row.id
        }.map(\.row)
    }
    private func agent(_ r: AgentRun, _ state: PanelPicture.Agent.State, on m: MacSnapshot) -> PanelPicture.Agent {
        let here = isMe(m) && Self.isApp(r.host), host = r.host.isEmpty || r.host == "unknown" ? nil : Text.safe(r.host, max: 24)
        let word = switch state { case .waiting: PanelWords.waitsForYou; case .quiet: PanelWords.quiet(PanelWords.span(r.load?.quietSeconds ?? 0)); case .working: r.startedAt.map { PanelWords.span(now.timeIntervalSince($0)) } ?? "" }
        let route = PanelWords.route(r.product.map { Text.safe($0, max: 24) } ?? Self.tool(r.tool), host: host)
        return .init(id: "\(m.id)/\(r.id)", provider: Provider(rawValue: r.tool), name: r.project.map { Text.safe($0, max: 48) } ?? PanelWords.noProject, mac: short(m.id), state: state, word: word,
                     help: PanelWords.join([route, r.load?.mostly.map { PanelWords.running(PanelWords.quote(Text.safe($0, max: 28))) }, here ? PanelWords.openApp(Text.safe(r.host, max: 24)) : PanelWords.on(state, title(m.id))]), pid: here ? r.pid : nil, host: r.host, brands: .init(tool: r.tool, host: r.host))
    }
    /// Each agent is counted once. When a Mac has not answered, the count is only for those that have.
    private func agentsNote(_ all: [PanelPicture.Agent]) -> String {
        let up = fleet.macs.filter(live).count; guard up > 0 else { return "" }
        var said: [String] = []
        for (state, words) in [(PanelPicture.Agent.State.waiting, PanelWords.waitingCount), (.working, PanelWords.workingCount), (.quiet, PanelWords.quietCount)] { let n = all.count { $0.state == state }; if n > 0 { said.append(words(n)) } }
        if up < fleet.macs.count { said.append(PanelWords.macsChecked(up, of: fleet.macs.count)) }
        return PanelWords.join(said)
    }
    static func space(_ a: Room.Answer) -> PanelPicture.Mac.Space { switch a { case .yes: .room; case .tight: .limited; case .no: .full; case .unknown: .unknown } }
    static func level(_ a: Room.Answer) -> PanelPicture.Level { switch a { case .yes: .calm; case .tight: .fast; case .no: .critical; case .unknown: .old } }
    /// Whether agents can work there now, with one reason at most. The answer is the one that `show` and `fit` give.
    func mac(_ m: MacSnapshot) -> PanelPicture.Mac {
        let isLive = live(m), ready = isLive ? m.readiness : Readiness(.unknown), a = ready.answer, first = a == .yes ? nil : ready.reasons.first
        let seen = isLive || down || m.takenAt.timeIntervalSince1970 <= 0 || m.state == .unknown ? nil : DashWords.lastOn(when(m.takenAt))
        func row(_ reason: String?, _ short: String, why: String?) -> PanelPicture.Mac {
            var x = PanelPicture.Mac(id: m.id, title: title(m.id), symbol: Self.symbol(m), answer: a.title, level: Self.level(a), reason: reason.map { Text.safe($0.replacingOccurrences(of: "floor", with: "minimum"), max: 120) }, code: m.modelCode, short: PanelWords.join([short, isLive && m.needsState != .live ? PanelWords.requestsUnknown : nil]), seen: seen, isMine: isMe(m) && fleet.macs.count > 1,
                                     space: down ? nil : !isLive ? .away : first?.what == "offline" ? .noNetwork : Self.space(a))
            x.why = down ? nil : why; return x
        }
        guard isLive else {
            let since = !down && m.takenAt.timeIntervalSince1970 > 0 && m.state != .unknown ? PanelWords.noReply(when(m.takenAt)) : PanelWords.neverReplied
            let asked = list?.lastKnown.count { $0.mac == m.id && $0.isDue(at: now) } ?? 0, all = since.prefix(1).uppercased() + since.dropFirst()
            return row(down ? nil : since, down ? PanelWords.unknown : PanelWords.join([asked > 0 ? PanelWords.requests(asked) : nil, all]), why: seen ?? PanelWords.neverReplied.prefix(1).uppercased() + PanelWords.neverReplied.dropFirst())
        }
        // The disk says how much there is and how much the owner keeps, which the row has no space for.
        let whole = first.map { r in r.what == "disk_space" ? Self.lowDisk(m).map { PanelWords.disk(Figures.bytes($0.freeBytes), Figures.bytes($0.keepFreeBytes)) } ?? r.words : r.words }
        if a == .yes {
            let quiet = m.agents.compactMap { $0.load?.waiting == true ? nil : $0.load?.quietSeconds }
            return row(quiet.max().map { PanelWords.quietAgents(quiet.count, PanelWords.span($0)) }, a.title, why: nil)
        }
        return row(whole, a.title, why: first?.short)
    }
    /// From the model alone, because a Mac called "Studio" may be a laptop. One that has not said what it is gets the general Mac.
    static func symbol(_ m: MacSnapshot) -> String {
        let s = m.model.lowercased()
        return s.contains("book") ? Symbols.laptop : s.contains("mini") ? Symbols.macMini : s.contains("studio") ? Symbols.macStudio : s.contains("mac pro") ? Symbols.macPro : symbol(code: m.modelCode)
    }
    /// From Apple's code for the model, when its name says nothing: the Mac Studios and Mac minis that have a code of the general "Mac" kind, and the older minis.
    static func symbol(code: String?) -> String {
        guard let c = code else { return Symbols.otherMac }
        if c.hasPrefix("Macmini") || ["Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11"].contains(c) { return Symbols.macMini }
        if c.hasPrefix("Mac13,") || ["Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9"].contains(c) { return Symbols.macStudio }
        return c.hasPrefix("MacBook") ? Symbols.laptop : Symbols.otherMac
    }

    // MARK: Lines and switches

    private var storage: PanelPicture.Line {
        let part = Part.storage; guard let m = me, live(m), let s = m.storage else { return .init(part: part, title: PanelWords.storage, word: PanelWords.unknown, level: .old) }
        if !Self.badStores(m).isEmpty { return .init(part: part, title: PanelWords.storage, word: PanelWords.reviewStorage, level: .fast) }
        if let c = s.stores.first(where: { $0.phase == .copying }) { return .init(part: part, title: PanelWords.storage, word: PanelWords.join([PanelWords.copying, c.progress.map { "\(Int($0 * 100))%" }])) }
        if s.stores.contains(where: { $0.phase == .verifying }) { return .init(part: part, title: PanelWords.storage, word: PanelWords.checkingCopies) }
        if s.stores.contains(where: { $0.phase == .away }) { return .init(part: part, title: PanelWords.storage, word: PanelWords.driveAway, level: .fast) }
        return .init(part: part, title: PanelWords.storage, word: PanelWords.folders(s.stores.count))
    }
    private var backups: PanelPicture.Line {
        let part = Part.backups; guard let m = me, live(m), let b = m.backup else { return .init(part: part, title: PanelWords.backup, word: PanelWords.unknown, level: .old) }
        if b.running { return .init(part: part, title: PanelWords.backup, word: PanelWords.backingUp) }
        if Self.badBackup(m) { return .init(part: part, title: PanelWords.backup, word: Self.notCopied(b) > 0 ? PanelWords.incomplete : PanelWords.failed, level: .fast) }
        return .init(part: part, title: PanelWords.backup, word: b.lastFinished.map { PanelWords.last(when($0)) } ?? (b.health == .problem ? PanelWords.unknown : PanelWords.noneYet), level: b.lastFinished == nil ? .old : .calm)
    }
    /// With the helper down nothing is current, so nothing is shown as on.
    private func control(_ state: String, _ part: Part, on: Bool = false, _ level: PanelPicture.Level = .calm, title: String = "", help: String) -> PanelPicture.Control {
        down ? .init(part: part == .sync ? part : .vpnOff, title: title) : .init(state: state, part: part, isOn: on, level: level, help: help, title: title)
    }
    /// One click adds a while awake, or ends it, and changes no rule. The eye is open only while macOS confirms that we hold this Mac awake.
    var awake: PanelPicture.Control {
        guard let a = me?.awake, let r = a.report, !down else { return .init(part: .awakeOff, title: PanelWords.keepAwake) }
        let title = r.mode != .auto ? PanelWords.keepAwake : r.preset != nil ? PanelWords.endTimer : PanelWords.keepAwake(for: PanelWords.span(r.settings.duration))
        let state = r.until.map { PanelWords.left(PanelWords.span($0.timeIntervalSince(now))) } ?? AwakeSaid.word(r.state, r.reasons, sent: r.word)
        let level: PanelPicture.Level = r.problem != nil || r.pause != nil ? .fast : r.state == .unknown ? .old : .calm
        let why = r.reasons.filter { $0.state == .active }.map { x in PanelWords.join([x.quoted ? PanelWords.quote(Text.safe(x.title, max: 40)) : AwakeSaid.title(x), x.until.map { PanelWords.until(when($0)) }]) }
        let help = [AwakeSaid.problem(r.problemSaid, sent: r.problem) ?? r.pause.map(AwakeSaid.clears) ?? AwakeSaid.note(r.noteSaid, sent: r.note)].compactMap(\.self) + (why.isEmpty && r.mode == .auto ? [PanelWords.automaticHelp] : why)
        return .init(state: state, part: r.mac ? .awake : .awakeOff, isOn: r.mac, level: level, help: help.joined(separator: "\n"), title: title, timer: r.until == nil ? nil : state)
    }
    /// Something keeps this Mac awake that somebody asked for: a timer, Always, a request or a rule. Or it could not be kept awake.
    var awakeHeld: Bool {
        guard !down, let r = me?.awake?.report else { return false }
        return r.mode == .on || r.preset != nil || r.problem != nil || r.pause != nil || r.reasons.contains { $0.state == .active && $0.kind != "automatic" }
    }
    var vpn: PanelPicture.Control {
        guard let p = me?.proxy, !down else { return .init(part: .vpnOff, title: PanelWords.vpn) }
        let r = Self.vpnRoute(p), about = p.provider.map { Text.safe($0, max: 40) }
        return control(r.word, Self.vpnPart(p), on: r.works, r.level, title: PanelWords.vpn, help: PanelWords.join([PanelWords.vpnScope, about]) + "\n" + vpnLines(p).joined(separator: "\n"))
    }
    /// What happens to the chosen traffic now, in the report's own words, and when the VPN last worked if it does not now. Blocked is only said by a report that knows.
    private func vpnLines(_ p: ProxyStatus) -> [String] {
        guard let v = p.vpn else { return [p.state != .failed ? PanelWords.vpnNoReport : p.blockIfDown ? PanelWords.vpnFailedDetail : PanelWords.vpnDirectDetail] }
        return [VPNSaid.traffic(v.traffic.now, ifDown: v.ifDown, checked: v.checkedAt.map(when)) ?? Text.safe(v.traffic.text, max: 120)] + (v.proven || !v.on ? [] : [v.checkedAt.map { PanelWords.lastWorked(when($0)) }, v.todo.map { Text.safe($0.what, max: 160) }].compactMap(\.self))
    }
    /// With a dot: in use and checked. "!": stopped or failed, so matching connections may not work. Without either: not in use, which is also so when traffic goes direct.
    static func vpnPart(_ p: ProxyStatus) -> Part { let r = vpnRoute(p); return r.works ? .vpn : r.state == .stopped || r.state == .failed ? .vpnProblem : .vpnOff }
    /// What the VPN is really doing. `works` earns the tick: the latest check left through the VPN. `on` is what the owner asked for, also after it has dropped.
    /// An older helper sends no report. That it failed can be believed, but not that it is on or off.
    static func vpnRoute(_ p: ProxyStatus) -> (state: VPNReport.State, works: Bool, on: Bool?, word: String, level: PanelPicture.Level) {
        guard let v = p.vpn else { return p.state == .failed ? (.failed, false, nil, VPNReport.State.failed.title, .critical) : (.unknown, false, nil, PanelWords.unknown, .old) }
        return switch v.state {   // the words are the report's own, so Settings and the panel say the same
        case .on: v.proven ? (.on, true, v.on, v.state.title, .calm) : (.unknown, false, v.on, PanelWords.unknown, .old)
        case .off, .connecting: (v.state, false, v.on, v.state.title, .calm)
        case .direct: (v.state, false, v.on, v.state.title, .fast)
        case .stopped, .failed: (v.state, false, v.on, v.state.title, .critical)
        case .notSetUp: (v.state, false, v.on, v.state.title, .old)
        case .unknown: (v.state, false, v.on, PanelWords.unknown, .old)      // under the heading VPN
        }
    }
    var sync: PanelPicture.Control {
        let part = Part.sync, t = PanelWords.sync
        guard let s = me?.sync else { return .init(part: part, title: t) }
        let clash = s.perPeer.reduce(0) { $0 + $1.conflicts }, failed = s.perPeer.contains { $0.reachable && $0.error != nil }, away = s.perPeer.contains { !$0.reachable }
        func line(_ p: SyncStatus.PeerSync) -> String {
            let last = p.lastSynced.map { PanelWords.lastSynced(age($0)) }
            guard p.reachable else { return PanelWords.join([PanelWords.notReached(title(p.id)), last]) }
            return PanelWords.join([title(p.id), p.error.map { Text.safe($0, max: 120) }, last ?? PanelWords.notSynced])
        }
        let help = ((clash > 0 ? [PanelWords.twoVersions(clash)] : []) + s.perPeer.map(line)).joined(separator: "\n")
        if s.running { return control(PanelWords.syncing, part, on: true, title: t, help: help) }
        if s.perPeer.isEmpty { return control(fleet.macs.count > 1 ? PanelWords.notSynced : PanelWords.notSetUp, part, .old, title: t, help: help) }
        if failed { return control(PanelWords.failed, part, .fast, title: t, help: help) }
        if clash > 0 { return control(PanelWords.conflicts(clash), part, .fast, title: t, help: help) }
        if away { return control(PanelWords.incomplete, part, title: t, help: help) }
        guard !s.perPeer.contains(where: { $0.lastSynced == nil }), let oldest = s.perPeer.compactMap(\.lastSynced).min() else { return control(PanelWords.notSynced, part, .fast, title: t, help: help) }
        return control(PanelWords.shortAge(max(0, now.timeIntervalSince(oldest))), part, title: t, help: help)
    }
}
extension PanelPicture.Meter {
    /// When its reset was due, once that time has passed. The old share is gone then, and nothing stands in its place until a new reading comes.
    var due: String? { used == nil && to == nil ? resets : nil }
}
