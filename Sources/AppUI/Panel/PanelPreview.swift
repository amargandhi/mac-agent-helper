import Foundation
import HelperCore

/// Made-up data for pictures and previews of the panel. Never used by the running app.
@MainActor enum PanelPreview: String, CaseIterable {
    case quiet, busy, needsYou = "needs-you", request, oneAccount = "one-account", left, compact, everything, limits, macs, waiting
    case helperDown = "helper-down", approval = "helper-approval", unreadable, checking, firstRun = "first-run", trouble, vpn, storage, backup, copies, disk, limit, short, gap, awake, snoozed
    case byAccount = "by-account", macOpen = "mac-open", underMac = "account-under-mac", oneMac = "one-mac", offline, longNames = "long-names", longByAccount = "long-names-by-account", notSaved = "not-saved", extras, narrow, wide
    case nine, nineByMac = "nine-by-mac", usedUp = "used-up", openAccount = "open-account", renaming, badSave = "bad-save", rowPointed = "row-pointed", macPointed = "mac-pointed", openShort = "open-one-limit", usedUpByMac = "used-up-by-mac", eyeShut = "eye-shut"
    case graph, graphHours = "graph-hours", graphLeft = "graph-left", graphNine = "graph-nine", graphOne = "graph-one", graphByMac = "graph-by-mac", graphAway = "graph-away", graphHere = "graph-here", graphNarrow = "graph-narrow", graphPointed = "graph-pointed", graphAimed = "graph-aimed"
    case graphWeekly = "graph-weekly", graphWeeklyMacs = "graph-weekly-macs"
    case graphYear = "graph-year"
    case resetWound = "reset-wound", resetUp = "reset-up", resetUsed = "reset-used", resetLeft = "reset-left"
    case graphSet = "graph-set", graphBars = "graph-bars", graphLines = "graph-lines", graphStacked = "graph-stacked"
    case graphRings = "graph-rings", graphJapanese = "graph-japanese", graphCPU = "graph-cpu", graphDefault = "graph-default"
    case graphTokens = "graph-tokens", graphTotal = "graph-total", graphCost = "graph-cost", graphToday = "graph-today", graphProjects = "graph-projects", graphAccounts = "graph-accounts", graphNew = "graph-new", graphEmpty = "graph-empty", graphLate = "graph-late", graphMonth = "graph-month"
    case limitDue = "limit-due", limitDueByMac = "limit-due-by-mac", limitKept = "limit-kept", limitBehind = "limit-behind", limitBehindByMac = "limit-behind-by-mac", antigravity
    /// All eight providers, the five newer ones as Antigravity's figures were at first. Then with Codex, Grok Build and GitHub Copilot hidden.
    case everyProvider = "every-provider", providersHidden = "providers-hidden"
    static var links = PanelLinks.none
    private var chart: PanelChart? {
        switch self {
        case .graph, .graphLeft, .graphNine, .graphOne, .graphByMac, .graphAway, .graphNarrow, .graphPointed: .init(.week)
        case .graphHours: .init(.hours)
        case .graphHere: .init(.week, macs: .this)
        case .graphJapanese: .init(.tokens, by: .project, style: .lines)
        case .graphSet, .graphLines: .init(.tokens, style: .lines)
        case .graphYear: .init(.tokens, by: .total, style: .year)
        case .graphDefault: .init()
        case .graphCPU: .init(.cpu)
        case .graphWeekly, .graphWeeklyMacs: .init(.week, style: .lines)
        case .graphRings: .init(.week, style: .rings)
        case .graphStacked: .init(.tokens, style: .stacked)
        case .graphBars: .init(.tokens, style: .bars)
        case .graphTokens, .graphLate, .graphAimed: .init(.tokens)
        case .graphNew, .graphEmpty: .init(.tokens, .today)
        case .graphTotal: .init(.tokens, by: .total)
        case .graphMonth: .init(.tokens, .days30)
        case .graphCost: .init(.cost, .days30, by: .total)
        case .graphToday: .init(.tokens, .today)
        case .graphProjects: .init(.cost, .days30, by: .project)
        case .graphAccounts: .init(.tokens, by: .account, macs: .this)
        default: nil
        }
    }
    private var isNine: Bool { [.nine, .nineByMac, .graphNine].contains(self) }

    var store: PanelStore {
        let now = Date(), m = AppModel(previewFleet: fleet(now), series: self == .firstRun ? [:] : Self.series(now, gap: self == .gap)); if self != .firstRun { m.today = Self.today(now) }
        switch self {
        case .helperDown, .approval: m.connection = .down("Can’t reach the helper."); m.readAt = now.addingTimeInterval(-41 * 60); m.needsApproval = self == .approval
        case .unreadable: m.connection = .down("The reply could not be read."); m.readAt = now.addingTimeInterval(-6 * 60); m.isUnreadable = true
        case .checking: m.fleet = nil; m.connection = .connecting
        case .left, .graphLeft, .resetLeft: m.panel.limits = .left
        case .compact: m.panel.size = .compact; m.panel.group = .account
        case .limit: m.panel.hidden = ["usage": ["claude/b"]]
        case .everything: m.panel = .init(sections: CataloguePanel.Section.allCases, rows: ["agents": 3], group: .account)
        case .limits, .macs, .waiting: m.panel = .init(CataloguePanel.Preset(rawValue: rawValue)!)
        case .byAccount, .longByAccount, .gap, .nine, .usedUp, .openAccount, .openShort, .rowPointed, .renaming, .badSave, .narrow, .wide, .graph, .graphLeft, .graphNine, .graphAway, .graphNarrow, .graphHours, .graphHere, .limitDue, .limitKept, .limitBehind, .antigravity, .everyProvider, .providersHidden: m.panel.group = .account
        default: break
        }
        if self == .providersHidden { m.previewHides([.codex, .grok, .copilot]) }
        // Non-graph fixtures keep their original, explicitly graph-free layout.
        if chart == nil { m.panel.charts = [] }
        // `graph-default` is the whole panel as a new or restored one has it.
        if [.graphYear, .graphLines, .graphBars, .graphStacked, .graphRings, .graphCPU, .graphJapanese].contains(self) {
            m.panel.sections = [.needs]
        }
        if self == .graphWeekly || self == .graphWeeklyMacs { m.panel.group = self == .graphWeekly ? .account : .mac }
        if let c = chart {
            if self != .graphDefault { m.panel.chart = c }
            if let ask = c.yearAsk { m.years.keep(ActivitySheet.sample(weeks: ask.weeks, first: 0, now: now), for: ask) }
            if let q = c.query(zone: TimeZone.current.identifier) {
                var report = PreviewUse.report(c, now, self == .graphNew ? .short : self == .graphEmpty ? .none : self == .graphLate ? .late : .whole)
                if self == .graphJapanese {
                    let projects = ["動画編集", "旅行の記録", "音声の整理", "写真の検索", "家計簿"]
                    for (i, name) in zip(report.rows.indices, projects) { report.rows[i].title = name }
                }
                m.graph = .init(query: q, report: report, at: now)
            }
        }
        if self == .graphSet {
            m.panel.charts = [.init(.tokens, style: .lines), .init(.week, style: .rings, only: ["claude/a", "codex/a", "claude/b"]), .init(.cost, style: .stacked)]
            m.panel.beside = "highest"; m.panel.rows["usage"] = 2
        }
        let s = PanelStore(model: m, links: Self.links, width: self == .narrow || self == .graphNarrow || self == .graphSet ? 320 : self == .wide ? 400 : PanelStore.width)
        if self == .graphWeekly || self == .graphWeeklyMacs || self == .graphRings { Self.weeklyHistory(in: s, now: now) }
        if self == .graphJapanese, var graph = s.picture.graph, var total = graph.total {
            let ja = Language("ja", locale: Locale(identifier: "ja-JP"))
            graph.title = PanelWords.join([ja.text("Dash.tokens", []) ?? DashWords.tokens, ja.text("Dash.range.days7", []) ?? GraphWords.period(.days7)])
            total.ticks = GraphWords.slots(total.starts, hourly: false, locale: ja.locale)
            graph.total = total; s.showPreview(graph: graph)
        }
        if self == .graphPointed { s.graphBar = "claude/b" }; if self == .graphAimed { s.graphCursor.preview = 0.62 }
        if [.openAccount, .limitDue, .limitKept].contains(self) { s.toggle(account: "claude/b") }; if self == .antigravity { s.toggle(account: "antigravity/a") }
        if self == .openShort { s.toggle(account: "claude/c") }; if self == .rowPointed { s.aimed = .account("claude/a") }; if self == .macPointed { s.aimed = .mac("mini") }
        if self == .eyeShut { s.shutsEye(change: "ch_1", isTimer: false) }
        if self == .macOpen { s.toggle(mac: "pro") }
        if self == .underMac { s.show(account: "claude/a", under: "mini") }
        if self == .oneAccount || self == .left { s.show(account: "claude/b") }
        if self == .gap { s.show(account: "codex/a") }
        if self == .request { s.toggleItems() }
        if self == .snoozed { s.activate(.snoozed); s.actions.showPreview(undo: .init(words: s.picture.snoozed[0].until!, request: "r_1", mac: nil)) }
        if self == .short { s.settle(room: 420) }
        if let at: Double = [.resetWound: 0.6, .resetUp: 0.88, .resetUsed: SecondWind.seconds, .resetLeft: SecondWind.seconds][self] { s.showPreview(reset: ResetPlay.sample(isLeft: self == .resetLeft), at: at) }
        return s
    }
    /// Exercise the actual compact chart with a reset, an unread account and a gap.
    private static func weeklyHistory(in store: PanelStore, now: Date) {
        guard var graph = store.picture.graph else { return }
        let end = now.addingTimeInterval(-180), step = WeekTrace.span / 84
        for i in graph.bars.indices {
            var bar = graph.bars[i]
            guard let name = bar.seriesName, let share = bar.share else { continue }
            let turn = 54 + i * 3
            let points = (0...84).map { n -> SeriesPoint in
                let at = end.addingTimeInterval(Double(n - 84) * step)
                let before = n < turn
                let fraction = before ? Double(n) / Double(turn) : Double(n - turn) / Double(84 - turn)
                let scaled = (fraction * Double(11 + i)).rounded(.down) / Double(11 + i)
                let value = before ? 20 + scaled * Double(72 - 4 * i) : scaled * share * 100
                return SeriesPoint(at: at, value: i == 1 && (18...24).contains(n) ? nil : value)
            }
            bar.periodStart = points[turn].at
            if i == 0 {
                bar.weeklyReset = LimitReset(account: bar.id, window: "week", observedAt: points[turn].at,
                    expectedAt: end, resetsAt: points[turn].at.addingTimeInterval(WeekTrace.span),
                    used: 0, usedBefore: 92, readBefore: points[turn - 1].at)
            }
            store.model.series[name] = Series(id: name, title: "", unit: "%", points: points)
            graph.bars[i] = bar
            for j in graph.places.indices {
                if let k = graph.places[j].bars.firstIndex(where: { $0.id == bar.id }) { graph.places[j].bars[k] = bar }
            }
        }
        store.showPreview(graph: graph)
    }
    private var isWorking: Bool { ![.quiet, .firstRun, .gap, .awake, .oneMac, .notSaved, .eyeShut].contains(self) }
    private func fleet(_ now: Date) -> FleetSnapshot {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        let read = self == .helperDown || self == .approval ? ago(0.72) : ago(0.05)
        func window(_ id: String, _ used: Double, gone: Double) -> LimitWindow {
            let d: Double = id == "5h" ? 18000 : 604800
            return LimitWindow(id: id, title: id == "5h" ? "5 hours" : "Week", usedPercent: used, resetsAt: now.addingTimeInterval(d * (1 - gone / 100)), durationSeconds: d)
        }
        func account(_ id: String, _ p: Provider, _ name: String, on: [String], _ w: [LimitWindow]?, plan: String? = "Max", rates: [String: Double] = [:], old: Bool = false) -> AccountUsage {
            var a = AccountUsage(id: id, provider: p, email: nil, plan: plan, displayName: name, signedInOn: on, limits: Reading(w, state: w == nil ? .unknown : old ? .lastKnown : .live, at: w == nil ? nil : old ? ago(9) : read, source: "preview", why: w == nil ? "Open Antigravity to check usage." : nil)); a.paces = old ? nil : PreviewData.paces(w, rates); return a
        }
        func run(_ id: String, _ tool: String, _ host: String, _ project: String, _ hours: Double) -> AgentRun {
            var r = AgentRun(id: id, pid: 4242, tool: tool, host: host, project: project, startedAt: ago(hours), cpuPercent: 20, busy: true)
            r.load = AgentLoad(mostly: id == "a" ? "swift-frontend" : id == "d" ? "ffmpeg" : nil, waiting: self == .waiting && id == "b", quietSeconds: id == "c" ? 1320 : nil); r.product = tool == "claude" ? "Claude Code" : host == "ChatGPT" ? "Codex app" : "Codex CLI"; return r
        }
        func disk(_ free: Double, _ total: Double) -> DriveInfo { DriveInfo(id: "d", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: Int64(total * 1e9), freeBytes: Int64(free * 1e9), keepFreeBytes: 15_000_000_000) }
        func stats(_ a: Room.Answer, _ why: String? = nil) -> HostStats {
            var h = HostStats(cpuPercent: 30, load1: 3, cores: 12, memoryUsedPercent: 60, memoryPressure: "normal", onBattery: false, batteryPercent: 100, ownerIdleSeconds: 10)
            h.readings = MacReadings(room: Room(answer: a, reasons: why.map { [.init(what: "swap", text: $0, said: Said("room.swap", .bytes(45_000_000)))] } ?? [], since: now)); return h
        }
        let host = stats(.yes), tight = stats(.tight, "swapping 45 MB a second")
        func sync(_ error: String? = nil, _ clash: Int = 0) -> SyncStatus { SyncStatus(running: false, lastStarted: ago(0.06), lastFinished: ago(0.05), lastForced: nil, perPeer: [.init(id: "mini", reachable: true, route: "mini", lastSynced: ago(0.05), filesMoved: 3, bytesMoved: 0, conflicts: clash, error: error), .init(id: "air", reachable: true, route: "air", lastSynced: ago(0.05), filesMoved: 0, bytesMoved: 0, conflicts: 0, error: nil)], message: "") }
        func proxy(_ s: ProxyStatus.State) -> ProxyStatus { var p = ProxyStatus(state: s, provider: "Surfshark", domains: [], exitIP: s == .on ? "203.0.113.24" : nil, checkedAt: s == .on ? now : nil, blockIfDown: true, covers: [], message: ""); p.vpn = report(s); return p }
        func report(_ s: ProxyStatus.State) -> VPNReport {
            let isOn = s == .on || s == .failed, state: VPNReport.State = s == .on ? .on : s == .failed ? .failed : .notSetUp
            return VPNReport(on: isOn, proven: s == .on, checkedAt: isOn ? ago(s == .on ? 0.1 : 1.4) : nil, traffic: s == .on ? .init("vpn", "Proxy checked") : s == .failed ? .init("blocked", "VPN unavailable · selected sites blocked") : .init("off", "VPN off"), listening: isOn, returned: nil, state: state, note: nil, todo: nil, by: "helper", ifDown: "stop",
                             apps: [], vendors: [], exit: nil, checks: [], desktop: nil, engine: .init("off"), outage: nil)
        }
        func backup(_ missed: Int) -> BackupStatus { BackupStatus(running: false, destination: "UNAS", lastFinished: ago(4.2), sources: [BackupSource(id: "claude", title: "Claude chats", found: 4812, saved: 4812 - missed, skipped: 0, oldestUnprotected: nil, verifiedTo: ago(4.2), error: nil)], health: missed > 0 ? .problem : .ok, message: "") }
        var chats = PreviewData.storage(home: "/Users/me")
        if self == .storage || self == .trouble { chats.stores[0].phase = .needsAttention; chats.stores[0].message = "2 files differ from the copy. The originals are kept." }
        let timer = self == .awake || self == .extras, asked = self == .busy, held = isWorking || timer
        let why = AwakeReason(id: timer ? "s_1" : "h_1", kind: timer ? "session" : asked ? "request" : "automatic", title: timer ? "Timer" : asked ? "iOS build" : "3 agents working", quoted: asked, by: timer ? "owner" : "claude", proof: timer ? "owner" : "process", startedAt: ago(0.3), until: ago(-0.7), display: false, state: .active, can: ["end"])
        var awake = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: held, note: nil)
        awake.report = AwakeReport(at: now, state: held ? .active : .idle, word: asked && held ? "“iOS build”" : "Automatic", until: timer ? ago(-0.7) : nil, mac: held, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: held ? [why] : [], others: [], rules: [], settings: AwakeSettings(), preset: timer ? "s_1" : nil, hasBattery: true)
        var pro = MacSnapshot(id: "pro", title: "Pro", model: "MacBook Pro", host: isWorking ? tight : host, agents: isWorking ? [run("a", "claude", "T3 Code", "Agent Helper", 1.2), run("b", "codex", "ChatGPT", "Film Cutter", 0.4), run("c", "claude", "Terminal", "Website", 3.1)] : [], drives: [disk(212, 994)],
                              awake: awake, storage: chats, backup: backup(self == .backup || self == .trouble ? 210 : 0), proxy: proxy(self == .vpn || self == .trouble ? .failed : [.extras, .everything].contains(self) ? .on : .notConfigured), sync: sync())
        if self == .firstRun { pro.proxy = proxy(.notConfigured); pro.sync = SyncStatus(running: false, lastStarted: nil, lastFinished: nil, lastForced: nil, perPeer: [], message: ""); pro.storage = nil; pro.backup = BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .unknown, message: BackupStatus.stoppedWords); return FleetSnapshot(me: "pro", macs: [pro], accounts: [], needs: [], events: []) }
        var mini = MacSnapshot(id: "mini", title: "mini", model: "Mac mini", host: host, agents: isWorking ? [run("d", "claude", "SSH", "Renders", 5.2), run("e", "codex", "SSH", "Renders", 0.1)] : [], drives: [disk(self == .trouble ? 14.6 : self == .disk ? 3 : 80, 494)])
        mini.backup = backup(0); if self == .notSaved || self == .oneMac { pro.backup = BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .unknown, message: BackupStatus.stoppedWords); mini.backup = pro.backup }
        if self == .longNames || self == .longByAccount { pro.title = "Alexandra’s work MacBook Pro 16-inch"; mini.title = "Studio render machine in the cupboard" }
        if self == .copies { mini.sync = sync(nil, 1) }
        let away = [.trouble, .short, .offline, .graphAway].contains(self)
        var air = away ? MacSnapshot(id: "air", title: "Air", model: "MacBook Air", takenAt: ago(9), state: .lastKnown) : MacSnapshot(id: "air", title: "Air", model: "MacBook Air", host: host, drives: [disk(120, 494)])
        var accounts = [
            account("claude/a", .claude, "Studio", on: ["pro", "mini"], [window("5h", 9, gone: 40), window("week", 38, gone: 41)], rates: ["5h": 6, "week": 0.35]),
            account("claude/b", .claude, "sam.taylor.longname@example.com", on: ["pro"], [window("5h", 61, gone: 44), window("week", 48, gone: 36)], rates: ["5h": self == .limit ? 40 : 21, "week": 0.5]),
            account("claude/c", .claude, "sam.taylor@example.com", on: ["air"], [window("week", 20, gone: 78)], plan: "Pro", old: away),
            account("codex/a", .codex, "sam.taylor@example.com", on: ["pro", "mini"], [window("week", 28, gone: 12)], plan: "Plus", rates: ["week": 0.5]),
            account("codex/b", .codex, "Team", on: ["mini"], [window("week", 64, gone: 70)], plan: "Team", rates: ["week": 0.72]),
            account("antigravity/a", .antigravity, "sam@example.com", on: ["pro"], nil, plan: nil),
        ]
        if self == .oneMac || self == .graphOne { return FleetSnapshot(me: "pro", macs: [PreviewData.exact(pro)], accounts: [account("claude/a", .claude, "Studio", on: ["pro"], [window("5h", 9, gone: 40), window("week", 38, gone: 41)])], needs: [], events: []) }
        (pro, mini, air) = (PreviewData.exact(pro), PreviewData.exact(mini), PreviewData.exact(air))
        if self == .quiet || self == .awake { accounts[1] = account("claude/b", .claude, "sam.taylor.longname@example.com", on: ["pro"], [window("5h", 12, gone: 44), window("week", 48, gone: 36)]) }
        if self == .longNames || self == .longByAccount { accounts[0].displayName = "Winter campaign and everything for the studio"; accounts[2].displayName = "sam.taylor.longhome@example.com"; accounts[3].displayName = "sam.taylor.longname@studio.example.com" }
        if self == .trouble { accounts[0].signInAgainOn = ["air"]; accounts[3] = account("codex/a", .codex, "sam.taylor@example.com", on: ["pro", "mini"], [window("week", 100, gone: 62)], plan: "Plus") }
        if self == .usedUp || self == .usedUpByMac { accounts[1] = account("claude/b", .claude, "sam.taylor.longname@example.com", on: ["pro"], [window("5h", 92, gone: 44), window("week", 48, gone: 36)]); accounts[0] = account("claude/a", .claude, "Studio", on: ["pro", "mini"], [window("5h", 100, gone: 40), window("week", 71, gone: 41)], rates: ["week": 0.35]) }
        if self == .badSave { pro.backup = backup(210) }
        // Limits whose reset has passed, with and without another one that still runs, and no reading since.
        if self == .limitDue || self == .limitDueByMac {
            accounts[0] = account("claude/a", .claude, "Studio", on: ["pro", "mini"], [window("5h", 84, gone: 104), window("week", 38, gone: 41)], rates: ["week": 0.35])
            accounts[1] = account("claude/b", .claude, "sam.taylor.longname@example.com", on: ["pro"], [window("5h", 61, gone: 44), window("week", 92, gone: 100.2)], rates: ["5h": 21])
            accounts[3] = account("codex/a", .codex, "sam.taylor@example.com", on: ["pro", "mini"], [window("week", 97, gone: 100.3)], plan: "Plus")
        }
        // The last answer left the week out, so that limit is from before.
        if self == .limitKept { accounts[1].limits.value?[1].readAt = ago(3) }
        // Readings of 18 minutes ago: two accounts were used since, and one was not. One of them has nearly used its five hours as well.
        if self == .limitBehind || self == .limitBehindByMac { accounts[0] = account("claude/a", .claude, "Studio", on: ["pro", "mini"], [window("5h", 92, gone: 40), window("week", 38, gone: 41)], rates: ["5h": 6, "week": 0.35]); for i in [0, 2, 3] { accounts[i].limits.at = ago(0.3); if i != 2, let used = accounts[i].paces?.first?.usedNow { accounts[i].paces?[0].usedNow = used + 4 } } }
        // Antigravity with its limits: the models of its own, and a second group that has no reset until it is used. In the state of its own the five hours of that group are nearly gone.
        if self == .antigravity || self == .graphDefault {
            var other = [LimitWindow(id: "5h-claude", title: "5 hours, Claude and GPT", usedPercent: self == .antigravity ? 92 : 0, resetsAt: self == .antigravity ? ago(-2.2) : nil, durationSeconds: 18000), LimitWindow(id: "week-claude", title: "Week, Claude and GPT", usedPercent: 0, resetsAt: nil, durationSeconds: 604800)]
            for i in other.indices { other[i].extra = true }
            accounts[5] = account("antigravity/a", .antigravity, "sam@example.com", on: ["pro"], [window("5h", 0, gone: 10), window("week", 0, gone: 30)] + other, plan: nil)
        }
        if self == .everyProvider || self == .providersHidden {
            accounts += PreviewData.newerProviders()
            // Grok Build's own reading as well: it is in its account now, so it is not drawn a second time.
            pro.allowances = [.init(product: "grok", source: "cli", plan: "Super", checkedAt: now, windows: [LimitWindow(id: "weekly", title: "weekly", usedPercent: 64, resetsAt: now.addingTimeInterval(39 * 3600), durationSeconds: nil)])]
        }
        var macs = [pro, mini, air]
        if isNine {
            macs += [("studio", "Studio", "Mac Studio", stats(.no, "swapping 45 MB a second")), ("loft", "Loft", "Mac mini", host)].map { m in var x = MacSnapshot(id: m.0, title: m.1, model: m.2, host: m.3, agents: [run("f" + m.0, "claude", "SSH", "Trailer", 2)], drives: [disk(200, 994)]); x.backup = backup(0); x.modelCode = m.0 == "studio" ? "Mac15,14" : "Mac14,3"; return x }
            accounts[0].signedInOn = macs.map(\.id).filter { $0 != "loft" }      // on Loft there is nothing left to work with
            accounts += [account("claude/d", .claude, "Agency", on: ["studio", "loft"], [window("5h", 100, gone: 52), window("week", 71, gone: 40)], rates: ["week": 0.3]), account("codex/c", .codex, "sam.home@example.com", on: ["loft"], [window("week", 100, gone: 80)], plan: "Pro"), account("claude/e", .claude, "Archive", on: ["air", "studio"], [window("week", 3, gone: 20)], plan: "Pro", rates: ["week": 0.02])]
        }
        let asks = [NeedItem(id: "n", mac: "pro", text: "Which build should I test on the Air: the current release or the latest local build? The release has the new sync, and the local build has the panel as well but its tests have not finished.", by: "codex", ref: nil, createdAt: ago(0.2)),
                    NeedItem(id: "o", mac: "mini", text: "Can I delete the old renders?", by: "claude", ref: nil, createdAt: ago(0.1)), NeedItem(id: "p", mac: "pro", text: "Which font should the title use?", by: "claude", ref: nil, createdAt: ago(0.05))]
        if self == .snoozed { var later = asks[1]; later.snoozedUntil = ago(-1); return FleetSnapshot(me: "pro", macs: [pro, mini, air], accounts: accounts, needs: [later], events: []) }
        return BrandPreview.mix(FleetSnapshot(me: "pro", macs: macs, accounts: accounts, needs: self == .needsYou ? asks : self == .request ? [asks[0]] : [], events: []))
    }
    private static func series(_ now: Date, gap: Bool) -> [String: Series] {
        func make(_ id: String, hours: Double, step: Double, _ f: (Double) -> Double?) -> (String, Series) { (id, Series(id: id, title: id, unit: "%", points: stride(from: hours, through: 0, by: -step).map { h in SeriesPoint(at: now.addingTimeInterval(-h * 3600), value: f(h)) })) }
        return Dictionary(uniqueKeysWithValues: [
            make("usage/claude/b/5h", hours: 2.2, step: 0.05) { h in (61 * pow(1 - h / 2.25, 1.35)).rounded() },
            make("usage/codex/a/week", hours: 20, step: 0.25) { h in gap && h > 11 && h < 14 ? nil : (28 * (1 - h / 20.2)).rounded() },
        ])
    }
    static func today(_ now: Date) -> UsageReport {
        let n = 42_000_000
        return UsageReport(query: .init(.today, compare: false), from: Calendar.current.startOfDay(for: now), to: now, zone: TimeZone.current.identifier, hourly: true, total: UsageFigures(tokens: UsageTokens(cacheRead: n), cost: UsageCost(usd: 31, priced: n), chats: 18),
                           coverage: .init(["pro", "mini", "air"].map { .init(id: $0, title: $0, complete: true, to: now, state: .live) }))
    }
}
