import Foundation
import HelperCore

/// One agent at work, with each thing known about it kept apart.
struct DashAgent: Equatable, Identifiable {
    enum State: Equatable { case waiting, quiet, working, idle }
    var id: String, provider: Provider?, name: String
    var state: State, doing: String      // "Working", "May be stuck · Quiet for 22 min · Running ffmpeg": a program is only named where it may be what hangs
    var route: String                    // "Codex CLI in T3 Code"
    var mac: String, macID: String, time: String, started: Date
    var project: String?, tool: String, task: String?      // task: the program that works most, such as ffmpeg
    var pid: Int32?, host: String        // pid only when its app is on this Mac
    var isStuck: Bool { state == .waiting || state == .quiet }
    var brands: ChatBrands
    var facts: [RunDetail.Fact] = []     // what is recorded about its process
}

/// The panel's facts, and the few more the window needs. No drawing here, so it can be tested.
struct DashFacts {
    let panel: PanelFacts
    init(_ p: PanelFacts) { panel = p }
    /// `folders`: what the project of a folder is called now.
    @MainActor init?(_ m: AppModel, folders: [String: String] = [:], now: Date) {
        guard var f = m.fleet else { return nil }
        if !folders.isEmpty { for i in f.macs.indices { for k in f.macs[i].agents.indices { if let p = f.macs[i].agents[k].project, let n = folders[p], n != p { f.macs[i].agents[k].project = n } } } }
        let down = if case .down = m.connection { true } else { false }
        panel = PanelFacts(f, down: down, readAt: m.readAt, panel: m.panel, now: now)
    }
    var now: Date { panel.now }
    /// The panel shows this Mac's question first. Here the oldest is first.
    /// A disk under its minimum is a good day's work and stands as one quiet line with the Macs. Only one that is nearly full needs the person.
    var alerts: [PanelPicture.Alert] { panel.alerts.filter { $0.issue != .space || $0.level == .critical }.map { alert in var a = panel.routed(alert); if !a.items.isEmpty { a.items = panel.needs.map(panel.item) }; return a } }

    /// The one rule for what needs the person: the problems and requests, and the chats that ended with a question nobody has answered. The card on top, the number in the sidebar and the list below all come from this.
    /// `lines`: the newest chats. A request and the chat it was asked in are one matter.
    func needs(_ lines: [ChatLine]) -> [OverviewPicture.Need] {
        guard !panel.down else { return [] }
        var asking = lines.filter(\.isAsking).sorted { $0.date > $1.date }
        func chat(_ n: NeedItem) -> String? {
            let mine = lines.filter { $0.provider.rawValue == n.by && $0.macID == n.mac && [.open, .asks].contains($0.mark) }, project = panel.asker(n)?.project
            if let project { return mine.first { $0.project == project }?.id }; return mine.count == 1 ? mine[0].id : nil
        }
        let all = panel.needs, chats = Dictionary(all.map { (panel.item($0).row, chat($0)) }) { a, _ in a }
        // What is lost comes first, then what an agent waits for: an answer sets it to work again. Then the chats, and the rest.
        func rank(_ a: PanelPicture.Alert) -> Int { a.level == .critical ? 0 : a.issue == .request || a.issue == .waiting ? 1 : 3 }
        let some: [OverviewPicture.Need] = alerts.flatMap { a in a.items.isEmpty ? [.init(id: a.id, rank: rank(a), alert: a)] : a.items.map { i in var i = i; i.chat = chats[i.row] ?? nil; return .init(id: i.row, rank: rank(a), alert: a, item: i) } }
        let said = Set(some.compactMap { $0.item?.chat }); asking.removeAll { said.contains($0.id) }
        return (some + asking.map { .init(id: "chat/" + $0.id, rank: 2, chat: $0) }).enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
    }

    /// Waiting ones first, then the quiet, then the newest. The idle have a chat open and nothing running.
    var agents: [DashAgent] { all.filter { $0.state != .idle } }
    var idle: [DashAgent] { all.filter { $0.state == .idle } }
    private final class Kept { var all: [DashAgent]? }
    private let kept = Kept()
    private var all: [DashAgent] { if let a = kept.all { return a }; let a = made; kept.all = a; return a }
    private var made: [DashAgent] {
        func rank(_ s: DashAgent.State) -> Int { switch s { case .waiting: 0; case .quiet: 1; case .working: 2; case .idle: 3 } }
        return panel.fleet.macs.filter(panel.live).flatMap { m in m.agents.map { agent($0, m) } }.sorted { rank($0.state) != rank($1.state) ? rank($0.state) < rank($1.state) : $0.started > $1.started }
    }
    private func agent(_ r: AgentRun, _ m: MacSnapshot) -> DashAgent {
        let tool = Self.tool(r.tool), l = r.load
        let state: DashAgent.State = l?.waiting == true ? .waiting : l?.quietSeconds != nil && r.busy ? .quiet : r.busy ? .working : .idle
        let doing = switch state { case .waiting: PanelWords.waitsForYou; case .quiet: PanelWords.join([DashWords.maybeStuck, PanelWords.quiet(PanelWords.span(l!.quietSeconds!)), l?.mostly.map { PanelWords.running(Text.safe($0, max: 28)) }]); case .idle: DashWords.idle; case .working: DashWords.working }
        let here = m.id == panel.fleet.me && PanelFacts.isApp(r.host), whole = l.map { $0.processes > 1 } ?? false
        func f(_ n: String, _ v: String?) -> RunDetail.Fact { .init(id: n, value: v ?? DashWords.unknown) }
        return .init(id: "\(m.id)/\(r.id)", provider: Provider(rawValue: r.tool), name: r.project.map { Text.safe($0, max: 60) } ?? tool, state: state, doing: doing, route: Self.route(r), mac: panel.short(m.id), macID: m.id,
                     time: r.startedAt.map { PanelWords.span(now.timeIntervalSince($0)) } ?? "", started: r.startedAt ?? .distantPast, project: r.project, tool: r.tool, task: l?.mostly.map { Text.safe($0, max: 28) }, pid: here ? r.pid : nil, host: Text.safe(r.host, max: 24), brands: .init(tool: r.tool, host: r.host),
                     facts: [f(DashWords.processStarted, r.startedAt.map { PanelWords.when($0, now: now) }), f(DashWords.processNumber, String(r.pid)), f(whole ? DashWords.wholeProcessor : DashWords.processor, l == nil ? nil : DashWords.ofOneCore(r.cpuPercent)), f(DashWords.memoryColumn, l?.memoryBytes.map(DashWords.memory)), f(DashWords.graphics, l?.gpuPercent.map(DashWords.percent)), f(DashWords.busiest, l?.mostly.map { Text.safe($0, max: 40) })])
    }
    static func tool(_ s: String) -> String { Provider(rawValue: s)?.title ?? Text.safe(s, max: 24) }
    /// How it is being run. An older helper does not name the product, so the tool and the app are given.
    static func route(_ r: AgentRun) -> String {
        PanelWords.route(r.product.map { Text.safe($0, max: 24) } ?? tool(r.tool), host: r.host.isEmpty || r.host == "unknown" ? nil : Text.safe(r.host, max: 24))
    }
}

/// What the agents did today and this week, what needs the person, and where work can go now.
struct OverviewPicture: Equatable {
    enum Phase: Equatable { case reading, down, ready }
    /// An account that can take the next job. `share` is what has been used, whichever way the figure is said.
    struct Limit: Equatable, Identifiable { var id: String, provider: Provider, name: String, meter: PanelPicture.Meter?, share: Double?, figure: String, line: String, isOld: Bool }
    /// The figures say what is left, so the bars are that long too.
    var isLeft = false
    /// One thing that needs the person: a request, a problem, or a chat that asked.
    struct Need: Equatable, Identifiable { var id: String, rank: Int, alert: PanelPicture.Alert? = nil, item: PanelPicture.Item? = nil, chat: ChatLine? = nil }
    var phase = Phase.reading, needs: [Need] = []
    var alerts: [PanelPicture.Alert] = [], snoozed: [PanelPicture.Item] = [], unread = ""
    var work = WorkPicture()
    var macs: [MacNow] = [], macsAnswer: String?, low: [MacNow] = []
    var agents: [DashAgent] = [], idle: [DashAgent] = [], knowsAgents = false, chats: [ChatLine] = [], hasReadChats = false
    var limitRows: [PanelPicture.Account] = []
    var limits: [Limit] = [], accounts = PanelPicture.Phase.reading, limitsAnswer: String?, column: String?
    /// Only when saving is on and something is in its way.
    var saving: SavingLine?

    init() {}
    @MainActor init(_ m: AppModel, _ f: DashFacts?, reads: DashReads, chats store: ChatStore, span: WorkPicture.Span?, measure: WorkPicture.Measure, now: Date) {
        guard let f else { if case .down = m.connection { phase = .down }; return }
        let p = f.panel, all = p.fleet.macs, quiet = all.filter { p.live($0) && $0.needsState != .live }
        phase = .ready; alerts = p.down ? [] : f.alerts; snoozed = p.snoozed.map(p.item); agents = f.agents; idle = f.idle; knowsAgents = all.contains(where: p.live)
        // Requests that could not be read are said, or an empty page would mean that nothing waits.
        unread = p.down || quiet.isEmpty ? "" : DashWords.requestsUnread(PanelWords.list(quiet.map { PanelWords.quote(p.title($0.id)) }))
        macs = MacNow.all(f); low = macs.filter { $0.low != nil }; macsAnswer = MacNow.answer(macs)
        let newest = store.newest(); hasReadChats = newest != nil
        needs = f.needs(newest?.lines ?? [])
        // A chat that is open now stands as its agent already.
        // An agent stands for one chat at most: the newest open one of its own tool, project and Mac.
        var lines = newest?.lines ?? [], open = newest?.open ?? [], alone: [WorkPicture.Alone] = []; let last = Dictionary((newest?.starts ?? []).map { ($0.id, $0.last) }) { a, _ in a }
        for k in agents.indices {
            let a = agents[k]
            // It is called what its chat is called, as every other row. Without one it is the tool and what it runs. The project is in the line under it.
            agents[k].name = a.task.map { say("Home.task", DashFacts.tool(a.tool), $0) } ?? DashFacts.tool(a.tool)
            guard let i = open.firstIndex(where: { $0.project == a.project.map { Text.safe($0, max: 60) } && $0.provider == a.provider && $0.macID == a.macID }) else { alone.append(.init(provider: a.provider, began: a.started, last: nil)); continue }
            let l = open.remove(at: i); lines.removeAll { $0.id == l.id }; if !l.isUntitled { agents[k].name = l.title }
            // Its chat may have had its last request before today, and it is at work now.
            alone.append(.init(provider: a.provider, began: a.started, last: last[l.id]))
        }
        for k in idle.indices { idle[k].name = DashFacts.tool(idle[k].tool) }
        work = WorkPicture(reads: reads, chats: newest, agents: alone, span: span, measure: measure, now: now)
        // What the card on top asks about is said there. Answered or put off, it comes back in its place here.
        let above = Set(needs.compactMap { $0.chat?.id ?? $0.item?.chat })
        chats = lines.filter { !above.contains($0.id) }.prefix(max(3, 8 - agents.count)).sorted { $0.date > $1.date }
        let setupLeft = !m.isPreview && SetupGuide.isLeft(done: m.me?.setup?.done)
        if let l = reads.copies.map({ SavingLine($0.value, problem: $0.problem, now: now, setupLeft: setupLeft) }), l.level == .fast, l.act == .save || l.act == .setup { saving = l }
        limitRows = OverviewLimits.ordered(p.accounts)
        // In the order of the Accounts page, from the same source.
        let ranked = AllowanceFacts.ordered(p.accounts); accounts = p.phase(ranked); isLeft = p.panel.limits == .left; column = isLeft ? PanelWords.leftColumn : PanelWords.usedColumn
        limits = ranked.prefix(4).map { a in
            // The same limit, figure and answer as on the Accounts page. Another limit is only named while it stops the account.
            let row = AccountsPicture.Row(account: a, line: nil), t = row.meter; return .init(id: a.id, provider: a.provider, name: a.name, meter: t, share: t?.used.map { $0 / 100 }, figure: t?.used == nil ? "\u{2013}" : t!.figure, line: a.isOld ? a.readAt ?? a.foot : (row.stop ?? t).map { PanelWords.join([$0.title, row.stop?.figure, $0.resets]) } ?? a.line, isOld: a.isOld || t?.current == nil)
        }
        // Nothing is said before the recorded readings are here: it would be another answer than that of the Accounts page.
        let said = AccountsPicture.isWaiting(ranked, reads) ? " " : AccountsPicture.answer(ranked, now: now) { AccountsPicture.line($0, reads) }.text; limitsAnswer = ranked.isEmpty || said.isEmpty || said == PanelWords.noReading ? nil : said
    }
}
