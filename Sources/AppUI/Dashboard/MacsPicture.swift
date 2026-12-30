import Foundation
import HelperCore
import HelperFacts

extension SeriesRules.MacMeasure {
    var title: String { switch self { case .cpu: DashWords.processor; case .pcores: DashWords.fastCores; case .gpu: DashWords.graphics; case .pressure: DashWords.memory; case .swap: DashWords.swapping; case .heat: W.t("mac.heat") } }
    var help: String { switch self { case .cpu: DashWords.processorHelp; case .pcores: DashWords.fastCoresHelp; case .gpu: DashWords.graphicsHelp; case .pressure: DashWords.memoryHelp; case .swap: DashWords.swappingHelp; case .heat: title } }
}

struct MacsPicture: Equatable {
    typealias Measure = SeriesRules.MacMeasure
    struct Gauge: Equatable, Identifiable { var id: Measure, value: String, known: Bool }
    /// One Mac against the others: can the next job go there, and with which accounts?
    struct Line: Equatable, Identifiable {
        var id: String, title: String, code: String?, symbol: String, model: String, room: String, level: PanelPicture.Level, reason: String, working: String
        var accounts: [Account], accountsNote: String?, free: String, freeNote: String, freeLevel: PanelPicture.Level, connection: String, connectionLevel = PanelPicture.Level.calm, connectionSymbol: String?
    }
    /// One account signed in on a Mac, with the limit that stops it first.
    /// `whose` tells it from another one of the same provider: its name, or its address where it has none of its own.
    struct Account: Equatable, Identifiable { var id: String, provider: Provider, name: String, whose: String?, meter: PanelPicture.Meter?, line: String, isOld: Bool }
    struct Use: Equatable, Identifiable { var id: String, brands: ChatBrands?, name: String, detail: String, cpu: String, memory: String, gpu: String, isWorking = true, quiet: String? = nil, short: String? = nil }
    /// One Mac in the summary: the same three bars for each, all from 0 to full, so that the Macs can be compared.
    struct Sum: Equatable, Identifiable {
        /// `under`: what stands small behind the figure, where there is room, and `short`: the same without its word. The figure is always the one the bar shows.
        struct Bar: Equatable, Identifiable { var id: String, name: String, value: String, share: Double?, under: String? = nil, short: String? = nil
            var spoken: String { PanelWords.join(["\(name) \(value)", under]) } }
        /// Agents on one project are one name with their icons before it.
        struct Group: Equatable, Identifiable { var id: String, name: String, all: [Use]
            var isWorking: Bool { all.contains(where: \.isWorking) }
            var quiet: Use? { isWorking ? nil : all.first { $0.quiet != nil } } }
        var groups: [Group] { agents.reduce(into: []) { out, a in if let i = out.firstIndex(where: { $0.name == a.name }) { out[i].all.append(a) } else { out.append(.init(id: a.id, name: a.name, all: [a])) } } }
        struct Fit: Equatable { var answer: Room.Answer, words: String, reason: String }
        var now: MacNow, bars: [Bar] = [], agents: [Use] = [], fit: Fit?
        /// The Mac's own colour, the same on its card, its row and its line.
        var ink = Hue.mac.solid
        var id: String { now.id }
        var spoken: String { PanelWords.join([fit?.words, now.spoken] + bars.map(\.spoken) + agents.map { PanelWords.join([$0.name, $0.isWorking ? nil : $0.detail]) }) }
    }
    struct Tab: Equatable, Identifiable { var id: String, title: String }
    struct Fact: Equatable, Identifiable { var id: String, value: String, detail: String? = nil, level = PanelPicture.Level.calm }
    struct Check: Equatable, Identifiable { var id: String, title: String, answer: CanCheck.Answer, why: String, next: String? }
    var phase = OverviewPicture.Phase.reading
    /// The Macs in the owner's order, which stays while their work changes, and what is said of all of them.
    var tabs: [Tab] = [], sums: [Sum] = [], sumLines: [DayLine] = [], answer: String?
    var lines: [Line] = [], chosen: PanelPicture.Mac?, isLive = false, about = ""
    var fitFor: Double?, fitProblem: String?
    var gauges: [Gauge] = [], measure = Measure.pcores, day = MacDay(), dayRows: [DayRows.Row] = []
    /// The Macs as rows, most room first, and the one that is shown.
    var macs: [MacNow] = [], look: MacNow?, fit: Sum.Fit?, line = DayLine(), isBusy = false
    /// Which chart is open. nil: the agents at work, which is what the day is about.
    var picked: Measure?
    var reasons: [String] = [], suspect: String?, facts: [Fact] = []
    var agents: [Use] = [], others: [Use] = [], left: [Use] = [], leftMemory: String?, leftRequest = ""
    var fails: [Check] = [], passes: [Check] = [], checkedAt: String?       // what works here for agents
    var accounts: [Account] = [], signInAgain: String?, github: [GitHubPicture] = [], storage = StoragePicture(), tools = ToolsPicture()
    var awake: Awake?                                   // only while something keeps it awake
    var connection: ConnectionPicture?
    var problem: String?, isGone = false, isPartial = false
    struct Awake: Equatable { struct Row: Equatable, Identifiable { var id: String, title: String, detail: String, canEnd = false }; var isAwake: Bool, rows: [Row], note: String? }

    init() {}
    @MainActor init(_ f: DashFacts?, chosen id: String?, measure picked: Measure?, drive: String? = nil, span: MacSpan, reads: DashReads, now: Date) {
        guard let f else { return }
        phase = .ready; tabs = f.panel.fleet.macs.map { .init(id: $0.id, title: f.panel.title($0.id)) }; macs = MacNow.all(f); self.picked = picked; fitFor = reads.fit?.gigabytes; fitProblem = reads.fit?.problem
        lines = f.panel.fleet.macs.map { Self.line($0, f, reads.fit) }
        // In the owner's order. One Mac's page has only its own.
        github = f.panel.fleet.macs.compactMap { m in id == nil || id == m.id ? reads.github?.value?.macs.first { $0.id == m.id }.flatMap { GitHubPicture($0, title: f.panel.title(m.id), now: now) } : nil }
        guard let id, let m = f.panel.fleet.macs.first(where: { $0.id == id }) else { all(f, span: span, reads: reads, now: now); return }
        look = macs.first { $0.id == id }; fit = Self.fit(id, reads.fit)
        let p = f.panel, h = p.live(m) ? m.host : nil, r = h?.readings, mac = p.mac(m)
        chosen = mac; isLive = p.live(m)
        accounts = Self.accounts(m, f)
        // The tool has a sign-in here that stopped working. Which account it was is not known, so no account is blamed.
        let again = Provider.allCases.filter { v in p.fleet.accounts.contains { $0.provider == v && $0.signInAgainOn?.contains(id) == true } }; signInAgain = again.isEmpty ? nil : PanelWords.signInAgain(PanelWords.list(again.map(\.title)), PanelWords.quote(p.title(id)))
        storage = StoragePicture(p, mac: m, chosen: drive, span: span, reads: reads, now: now); tools = ToolsPicture(p, m)
        about = PanelWords.join([m.model.isEmpty ? nil : Text.safe(m.model, max: 40), DashWords.readAt(PanelWords.when(m.takenAt, now: now))]); if m.takenAt.timeIntervalSince1970 <= 0 { about = PanelWords.neverReplied.prefix(1).uppercased() + PanelWords.neverReplied.dropFirst() }
        let roomReasons = SeriesRules.reasons(r?.room)
        measure = picked ?? .init(reason: roomReasons?.first?.what)
        if isLive {
            gauges = Measure.allCases.map { k in
                let reading = k.gauge(m)
                return .init(id: k, value: reading.value.map { k == .swap ? DashWords.rate($0) : k == .heat ? W.t("mac.heat.\(Int($0))") : DashWords.percent($0) } ?? DashWords.unknown, known: reading.known)
            }
        }
        let from = now.addingTimeInterval(-span.seconds)
        func points(_ name: String, at: Date?, value: Double?) -> [SeriesPoint] {
            var points = reads.track("\(name)/\(id)")?.window(from, now) ?? []
            SeriesRules.append(&points, at: at, value: value, now: now)
            return points
        }
        let room = points("room", at: r?.at, value: SeriesRules.roomValue(r?.room))
        let busy = points("agents", at: nil, value: nil)
        let live = isLive
        func row(_ k: Measure) -> MacDay.Measure {
            let sample = k.sample(m, live: live)
            let history = points(k.rawValue, at: sample.at, value: sample.value)
            return .init(id: k.id, points: history, tight: k.limits.tight, full: k.limits.full,
                         kind: k == .swap ? .rate : k == .heat ? .heat : .share)
        }
        let rows = Measure.rows.map(row)
        day = MacDay(mac: mac.title, from: from, to: now, agents: busy, measures: rows, picked: measure.id, room: room, showsAllMeasures: true)
        // The whole-CPU and graphics gauges can still open a detail without becoming room reasons.
        let selected = rows.first { $0.id == measure.id } ?? row(measure)
        let now1 = isLive ? busy + [SeriesPoint(at: now, value: Double(look?.working ?? 0))] : busy
        line = picked == nil ? DayLine(id: "agents", points: now1, from: from, to: now, isCount: true) : DayLine(id: selected.id, points: selected.points, from: from, to: now, kind: selected.kind, hold: selected.id == "cpu" ? 200 : 360)
        let ink = MacInk.colour(tabs.firstIndex { $0.id == id } ?? 0); line.ink = ink
        problem = reads.trackProblem
        let free = DayLine(id: "room", points: SeriesRules.freeRoom(room), from: from, to: now, isCount: true, steps: [W.t("mac.key.none"), W.t("mac.key.little"), W.t("mac.key.room")])
        dayRows = ([(W.t("mac.row.room"), free), (W.t("mac.row.agents"), DayLine(id: "agents", points: now1, from: from, to: now, isCount: true))]
            + zip(Measure.rows, rows).map { k, r in (k.title, DayLine(id: r.id, points: r.points, from: from, to: now, kind: r.kind)) }).filter { $0.1.isEnough }.map { name, l in var l = l; l.ink = ink; return .init(id: l.id, name: name, value: l.now.map(l.words) ?? "\u{2013}", line: l) }
        isPartial = Self.names(measure, id).contains { reads.track($0)?.isPartial == true }
        reasons = isLive && m.readiness.answer != .yes ? m.readiness.reasons.map(\.words) : []
        uses(m, r, f); facts(m, h, now); if isLive { connection = ConnectionPicture(m, others: p.fleet.macs, now: now); awake = m.awake.map { Self.awake($0, now) }.flatMap { $0.isAwake || !$0.rows.isEmpty ? $0 : nil } }
        if let c = m.can {
            let all = c.map { Check(id: $0.id, title: Text.safe($0.title), answer: $0.answer, why: Text.safe($0.why, max: 240), next: $0.next.map { Text.safe($0, max: 240) }) }
            fails = all.filter { $0.answer == .no } + all.filter { $0.answer == .unknown }; passes = all.filter { $0.answer == .yes }; checkedAt = c.map(\.at).min().map { PanelWords.when($0, now: now) }
        }
    }

    /// Every Mac at once: the same few things of each, and one chart with a line for each.
    @MainActor private mutating func all(_ f: DashFacts, span: MacSpan, reads: DashReads, now: Date) {
        let p = f.panel, from = now.addingTimeInterval(-span.seconds); day = MacDay(from: from, to: now); problem = reads.trackProblem
        sums = macs.compactMap { n in p.fleet.macs.first { $0.id == n.id }.map { m in
            var s = Sum(now: n, fit: Self.fit(n.id, reads.fit)); if let i = p.fleet.macs.firstIndex(where: { $0.id == n.id }) { s.ink = MacInk.colour(i) }; guard n.isLive else { return s }
            let d = m.drives.startupDisk, load = [Measure.cpu, .pressure].map { k in (k, k.live(m)) }
            s.bars = load.map { k, v in .init(id: k.rawValue, name: k == .pressure ? DashWords.memoryColumn : k.title, value: v.map(DashWords.percent) ?? "\u{2013}", share: v.map { $0 / 100 }) }
            let used = SeriesRules.usedShare(d)
            s.bars.append(.init(id: "space", name: say("Dash.drive"), value: used.map { DashWords.percent($0 * 100) } ?? "\u{2013}", share: used, under: d?.knownFree.map { MacsWords.freeOf(Figures.bytes($0)) }, short: d?.knownFree.map { Figures.bytes($0) }))
            s.agents = Self.agents(m, f).filter { $0.detail != DashWords.idle }; return s
        } }
        // In the order of the cards over it. Each Mac has its own colour here too, so a row, a line and a card of one Mac are known for the same.
        sumLines = macs.compactMap { n in guard let i = p.fleet.macs.firstIndex(where: { $0.id == n.id }) else { return nil }; let m = p.fleet.macs[i]
            let live = p.live(m); var points = reads.track(Self.name(picked, m.id))?.window(from, now) ?? []
            if live, let v = picked.map({ $0.live(m) }) ?? Double(p.workingRuns([m]).count) { points.append(.init(at: now, value: v)) }
            var l = DayLine(id: m.id, points: points, from: from, to: now, kind: picked == .swap ? .rate : picked == .heat ? .heat : .share, isCount: picked == nil); l.name = p.title(m.id); l.ink = MacInk.colour(i); l.isDashed = picked != nil && MacInk.isDashed(i); return l.isEnough ? l : nil
        }
        isPartial = p.fleet.macs.contains { reads.track(Self.name(picked, $0.id))?.isPartial == true }
        if let g = fitFor, fitProblem == nil {
            let size = DashWords.gigabytes(g), fit = SeriesRules.bestFit(sums.lazy.map { $0.fit?.answer })
            answer = fit.first.map { say("Macs.fitsOne", sums[$0].now.title, size) } ?? (fit.known ? say("Macs.fitsNone", size) : nil)
        }
        answer = answer ?? MacNow.answer(macs) ?? MacsWords.allMacs
    }
    static func name(_ m: Measure?, _ mac: String) -> String { SeriesRules.name(m, mac) }
    private static func fit(_ id: String, _ f: DashReads.Fit?) -> Sum.Fit? {
        guard let f, f.problem == nil else { return nil }
        let a = SeriesRules.fitAnswer(f.answers[id]), size = DashWords.gigabytes(f.gigabytes)
        return .init(answer: a, words: a == .no ? say("Macs.fitsNot", size) : a == .unknown ? say("Macs.fitsUnknown", size) : say("Macs.fits", size), reason: a == .yes ? "" : (f.reasons[id] ?? []).prefix(2).map { sentence(words($0)) }.joined(separator: ". "))
    }
    static func names(_ m: Measure, _ mac: String) -> [String] { SeriesRules.names(m, mac) }
    private static func line(_ m: MacSnapshot, _ f: DashFacts, _ fit: DashReads.Fit?) -> Line {
        let p = f.panel, row = p.mac(m), live = p.live(m), d = m.drives.startupDisk.map { DriveSpace($0) }, all = accounts(m, f), net = connection(m, live)
        var l = Line(id: m.id, title: row.title, code: m.modelCode, symbol: row.symbol, model: Text.safe(m.model, max: 40), room: row.answer, level: row.level, reason: row.reason.map(sentence) ?? "", working: live ? p.workingRuns([m]).count.formatted() : DashWords.unknown,
                     accounts: all, accountsNote: all.isEmpty ? (live ? MacsWords.noneSignedIn : DashWords.unknown) : nil, free: live ? d?.free ?? DashWords.unknown : DashWords.unknown, freeNote: live ? d?.note ?? "" : "", freeLevel: live ? d?.level ?? .old : .old, connection: net.word, connectionLevel: net.level, connectionSymbol: live ? m.network?.connection.map { ConnectionPicture.symbol($0.kind) } : nil)
        // Asked about a particular job, the helper's own answer takes the place of the general one.
        if let fit, let a = fit.answers[m.id] {
            let a = SeriesRules.fitAnswer(a); l.room = a.title; l.level = PanelFacts.level(a); l.reason = (fit.reasons[m.id] ?? []).prefix(2).map { sentence(words($0)) }.joined(separator: ". ")
        }
        return l
    }
    private struct DriveSpace { var free: String, note: String, level: PanelPicture.Level
        init(_ d: DriveInfo) { free = d.knownFree.map(DashWords.size) ?? DashWords.unknown; note = d.knownSpare.map { $0 < 0 ? DashWords.below(DashWords.size(-$0)) : DashWords.above(DashWords.size($0)) } ?? ""; level = d.knownSpare.map { $0 < 0 ? .critical : .calm } ?? .old } }
    static func connection(_ m: MacSnapshot, _ live: Bool) -> (word: String, level: PanelPicture.Level) {
        switch SeriesRules.connection(m, live) {
        case .unknown: (DashWords.unknown, .old)
        case .connected(let kind): (kind.words, .calm)
        case .online(let name): (name.isEmpty ? DashWords.networkUp : Text.safe(name, max: 30), .calm)
        case .offline: (DashWords.networkDown, .critical)
        }
    }
    private static func accounts(_ m: MacSnapshot, _ f: DashFacts) -> [Account] {
        let p = f.panel, here = Set(p.fleet.accounts.filter { $0.signedInOn.contains(m.id) }.map(\.id))
        let all = p.accounts.filter { here.contains($0.id) }, order = Provider.allCases
        return all.sorted { a, b in a.provider != b.provider ? order.firstIndex(of: a.provider)! < order.firstIndex(of: b.provider)! : a.name.localizedStandardCompare(b.name) == .orderedAscending }.map { a in
            // The same limit as on the Accounts page: the week, where there is one.
            let t = AccountsPicture.Row.main(a)
            return .init(id: a.id, provider: a.provider, name: a.name, whose: a.name != a.provider.title ? a.name : a.address.isEmpty ? nil : a.address, meter: t, line: t.map { PanelWords.join([$0.title, a.isOld ? a.readAt ?? a.foot : $0.resets]) } ?? a.line, isOld: a.isOld)
        }
    }
    static func words(_ s: String) -> String { Text.safe(s.replacingOccurrences(of: "floor", with: "minimum"), max: 120) }
    static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    static func vpn(_ p: ProxyStatus?) -> String {
        guard let p else { return DashWords.unknown }
        return switch p.state { case .on: PanelWords.on; case .starting: PanelWords.connecting; case .failed: DashWords.failed; case .off: PanelWords.off; case .notConfigured: PanelWords.notSetUp }
    }

    /// Those at work first, then the busiest. One that is quiet says so, so the list and the count agree.
    private static func agents(_ m: MacSnapshot, _ f: DashFacts) -> [Use] {
        let said = Dictionary((f.agents + f.idle).filter { $0.macID == m.id }.map { ($0.id, $0) }) { a, _ in a }
        return m.agents.map { a -> (AgentRun, DashAgent?) in (a, said["\(m.id)/\(a.id)"]) }.sorted { a, b in
            let x = a.1?.state == .working, y = b.1?.state == .working; return x != y ? x : (a.0.cpuPercent, a.0.load?.memoryBytes ?? 0) > (b.0.cpuPercent, b.0.load?.memoryBytes ?? 0)
        }.map { a, d in
            let isWorking = d?.state == .working, share = { (v: Double?) in v.map(DashWords.percent) ?? DashWords.unknown }
            return .init(id: a.id, brands: .init(tool: a.tool, host: a.host), name: a.project.map { Text.safe($0, max: 60) } ?? DashFacts.tool(a.tool), detail: d?.state == .idle ? DashWords.idle : PanelWords.join([DashFacts.route(a), isWorking ? a.load?.mostly.map { PanelWords.running(Text.safe($0, max: 30)) } : d?.doing]),
                         cpu: a.load == nil ? DashWords.unknown : share(a.cpuPercent), memory: a.load?.memoryBytes.map(DashWords.memory) ?? DashWords.unknown, gpu: share(a.load?.gpuPercent), isWorking: isWorking, quiet: isWorking ? nil : d?.doing, short: d?.state == .quiet ? DashWords.maybeStuck : nil)
        }
    }
    private mutating func uses(_ m: MacSnapshot, _ r: MacReadings?, _ f: DashFacts) {
        guard isLive else { return }
        let now = f.now
        func size(_ b: Int64?) -> String { b.map(DashWords.memory) ?? DashWords.unknown }
        func share(_ d: Double?) -> String { d.map(DashWords.percent) ?? DashWords.unknown }
        agents = Self.agents(m, f)
        others = (r?.others ?? []).enumerated().map { i, o in .init(id: "\(i)\(o.name)", brands: nil, name: Text.safe(o.name, max: 40), detail: "", cpu: share(o.cpuPercent), memory: size(o.memoryBytes), gpu: share(o.gpuPercent)) }
        let gone = (r?.leftBehind ?? []).sorted { ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0) }
        left = gone.map { l in
            .init(id: l.id, brands: l.tool.isEmpty ? nil : .init(tool: l.tool, host: ""), name: Text.safe(l.name, max: 40), detail: PanelWords.join([DashWords.leftBy(DashFacts.tool(l.tool), l.project.map { Text.safe($0, max: 30) }, PanelWords.when(l.agentEndedAt, now: now)), l.ports.isEmpty ? nil : DashWords.ports(l.ports)]), cpu: share(l.cpuPercent), memory: size(l.memoryBytes), gpu: "") }
        let known = gone.compactMap(\.memoryBytes); leftMemory = known.isEmpty ? nil : DashWords.memory(known.reduce(0, +))
        leftRequest = DashWords.leftRequest(PanelWords.quote(chosen?.title ?? ""), gone.map { l in PanelWords.join([say("MacsPicture.process", PanelWords.quote(Text.safe(l.name, max: 40)), l.pid), l.ports.isEmpty ? nil : DashWords.ports(l.ports), l.memoryBytes.map(DashWords.memory)]) })
        guard !reasons.isEmpty, let why = r?.room?.reasons.first?.what else { return }
        let all: [(String, Double, Int64)] = m.agents.map { ($0.project.map { Text.safe($0, max: 40) } ?? DashFacts.route($0), $0.cpuPercent, $0.load?.memoryBytes ?? 0) } + (r?.others ?? []).map { (Text.safe($0.name, max: 30), $0.cpuPercent, $0.memoryBytes ?? 0) } + gone.map { (Text.safe($0.name, max: 30), $0.cpuPercent ?? 0, $0.memoryBytes ?? 0) }
        switch SeriesRules.suspect(all, why: why) {
        case let .memory(name, bytes): suspect = DashWords.usesMost(PanelWords.quote(name), DashWords.memory(bytes))
        case let .processor(name, cpu): suspect = DashWords.usesMost(PanelWords.quote(name), DashWords.ofOneCore(cpu))
        case nil: break
        }
    }
    private mutating func facts(_ m: MacSnapshot, _ h: HostStats?, _ now: Date) {
        guard isLive else { return }
        let r = h?.readings
        if !tools.isKnown, !m.osVersion.isEmpty { facts.append(.init(id: MacsWords.system, value: Text.safe(m.osVersion, max: 40).replacingOccurrences(of: "macOS ", with: ""))) }
        if m.network?.connection == nil { let net = Self.connection(m, true); facts.append(.init(id: MacsWords.connection, value: net.word, level: net.level)) }      // the tile beside this one says more
        facts.append(.init(id: DashWords.heat, value: r?.heat.map { h in ["normal", "warm", "hot", "critical"].firstIndex(of: h).map { W.t("mac.heat.\($0)") } ?? h.capitalized } ?? DashWords.unknown, level: r?.heat == "critical" ? .critical : r?.heat == "hot" ? .fast : r?.heat == nil ? .old : .calm))
        if let h, h.onBattery, let b = h.batteryPercent { facts.append(.init(id: DashWords.battery, value: DashWords.percentOnBattery(b), level: b <= 10 ? .critical : b <= 20 ? .fast : .calm)) }
        if r?.lowPower == true { facts.append(.init(id: DashWords.lowPower, value: PanelWords.on, level: .fast)) }
        if let n = r?.simulators, n > 0 { facts.append(.init(id: DashWords.simulators, value: DashWords.running(n))) }
        if let c = m.condition { facts += Self.condition(c, now) }
        // An extra, so it is named only while it is on or should be.
        if let v = m.proxy, v.state != .off, v.state != .notConfigured { facts.append(.init(id: DashWords.vpnFor, value: Self.vpn(v), detail: PanelWords.join([PanelWords.list(v.covers.prefix(3).map { Text.safe($0, max: 24) }), v.checkedAt.map { DashWords.checked(PanelWords.when($0, now: now)) }]), level: v.state == .failed ? (v.blockIfDown ? .critical : .fast) : .calm)) }
    }

    private static func awake(_ a: AwakeStatus, _ now: Date) -> Awake {
        var rows = a.holds.map { h in Awake.Row(id: h.id, title: PanelWords.quote(Text.safe(h.reason, max: 80)), detail: PanelWords.join([h.by == "owner" ? nil : DashFacts.tool(h.by), PanelWords.until(PanelWords.when(h.until, now: now))]), canEnd: true) }
        if a.mode == .on || a.mode == .timed { rows.insert(.init(id: "owner", title: DashWords.ownerAwake, detail: a.modeUntil.map { PanelWords.until(PanelWords.when($0, now: now)) } ?? PanelWords.on), at: 0) }
        rows += a.otherHolders.enumerated().map { i, n in .init(id: "other\(i)", title: Text.safe(n, max: 60), detail: DashWords.otherAwake) }
        return .init(isAwake: a.awake, rows: rows, note: a.note.map { Text.safe($0, max: 200) })
    }
}

extension DashReads.Track {
    func window(_ start: Date, _ end: Date) -> [SeriesPoint] {
        SeriesRules.window(points, start, end)
    }
}
