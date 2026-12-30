import Foundation
import HelperCore
import HelperIntelligence

/// Puts together what Watch shows of this Mac: the programs of the last look, the chats that were counted, and what waits for a person.
/// It works only while somebody watches, once for each reading of the live feed, and forgets everything when the last one stops. Nothing is written down and no program is started.
actor WatchDesk {
    /// What each look needs from outside. The parts that rarely change have a stamp and are asked for only when it is another one.
    struct Sources: Sendable {
        var runs: [AgentRun]?                                   // nil: the programs could not be looked at
        var agentsStamp: UInt64 = 0, needsStamp: UInt64 = 0
        var chats: @Sendable () async -> [String: String] = { [:] }
        var needs: @Sendable () async -> [NeedItem]? = { nil }
        var prices: @Sendable () async -> (any PriceBook)? = { nil }
        /// Names of chats, for those who may read them. Asked once for each new chat.
        var titles: (@Sendable ([String]) async -> [String: String])?
        /// What this list calls an account that the counts know by the id it has on this Mac.
        var account: @Sendable (String) async -> String = { $0 }
        /// Somebody watches, so new lines of the chats are counted soon after they are written.
        var hurry: @Sendable () async -> Void = {}
        /// Until when somebody surely watches, so that the limits are looked at more often. A time that is over ends it.
        var limits: (@Sendable (Date) async -> Void)?
    }
    /// How long an agent has to be quiet before it is called finished. One that starts its next step a moment later has not ended.
    static let settle = 8.0, pricesFor = 300.0, titlesAgain = 30.0, hurryEvery = 60.0, linksFor = 15.0, limitsFor = 12.0
    /// How long a sub-agent that writes nothing is still taken for one in a long step, while whoever started it works.
    static let longStep = 3600.0
    private let db: Database?, mac: String
    private var tokens: WatchTokens?, counted: WatchTokens.Picture?, countedAt = 0.0, isFirst = true
    private var links: [String: String] = [:], linksAt: UInt64?, linksReadAt = -Double.infinity, left: [String: Double] = [:], needs: [NeedItem]?, needsAt: UInt64?, prices: (any PriceBook)?, pricesAt = -Double.infinity, hurriedAt = -Double.infinity
    private var accounts: [String: String] = [:], titles: [String: String] = [:], askedTitles: [String: Double] = [:], naming: Task<Void, Never>?
    private var limits: (@Sendable (Date) async -> Void)?, limitsUntil = -Double.infinity, limiting: Task<Void, Never>?
    private var rows: [String: WatchAgent] = [:], homes: [String: String] = [:], quietSince: [String: Double] = [:], events: [WatchEvent] = []
    /// For tests and measuring.
    private(set) var looks = 0, linkReads = 0, needReads = 0
    init(db: Database?, mac: String) { self.db = db; self.mac = mac }
    var isOpen: Bool { get async { await tokens?.isOpen ?? false } }
    var reads: (looks: Int, loads: Int, rows: Int) { get async { guard let t = tokens else { return (0, 0, 0) }; return (await t.looks, await t.loads, await t.rows) } }

    func look(_ s: Sources, now: Double = Date().timeIntervalSince1970) async -> WatchPart {
        looks += 1; var unread: [String] = []
        if now - hurriedAt >= Self.hurryEvery || now < hurriedAt { hurriedAt = now; Task(priority: .utility) { await s.hurry() } }
        watchLimits(s.limits, now)
        if now - pricesAt >= Self.pricesFor || now < pricesAt { pricesAt = now; accounts = [:]; prices = await s.prices() }
        // A program can go on to another chat while nothing else about it changes.
        if linksAt != s.agentsStamp || now - linksReadAt >= Self.linksFor || now < linksReadAt { linksAt = s.agentsStamp; linksReadAt = now; linkReads += 1; let new = await s.chats(); for (id, c) in links where new[id].map({ $0 != c }) ?? false { left[c] = now }; links = new }
        if needsAt != s.needsStamp { needsAt = s.needsStamp; needReads += 1; needs = await s.needs() }
        if let db {
            let t = tokens ?? WatchTokens(db: db, mac: mac), book = prices; tokens = t
            // While the count writes much, one look can wait for it. The readings do not: this one goes on with what is known.
            do {
                switch try await within(3, on: Lanes.look, ends: true, { try await t.poll(prices: book, now: now) }) {
                case .current(let picture):
                    if let picture { counted = picture }
                    countedAt = now
                case .pending:
                    unread.append("tokens")
                }
            } catch { unread.append("tokens"); await t.startOver() }
        } else { unread.append("tokens") }
        for id in Set((counted?.runs ?? [:]).values.compactMap(\.account)) where accounts[id] == nil { accounts[id] = await s.account(id) }
        if s.runs == nil { unread.append("agents") }; if needs == nil { unread.append("needs") }
        var out = WatchPart(mark: "", at: now); let all = compose(s.runs, now, &out)
        if let ask = s.titles { name(all.compactMap(\.run), ask, now) }
        // Bars have their own timestamp. Chat totals have none and could include a request since withdrawn.
        if unread.contains("tokens") {
            for i in out.agents.indices { out.agents[i].own = nil; out.agents[i].branch = nil }
        }
        out.burn = counted.map { WatchBurn(at: countedAt, bars: $0.bars) }; out.unread = unread.isEmpty ? nil : unread
        return out
    }
    /// The last who watched has gone.
    func end() async {
        leaveLimits(); naming?.cancel(); naming = nil; let t = tokens; tokens = nil; counted = nil; isFirst = true; links = [:]; linksAt = nil; linksReadAt = -.infinity; left = [:]; needs = nil; needsAt = nil; prices = nil; pricesAt = -.infinity; hurriedAt = -.infinity
        accounts = [:]; titles = [:]; askedTitles = [:]; rows = [:]; homes = [:]; quietSince = [:]; events = []; await t?.close()
    }

    /// Said again before the time runs out, and never waited for.
    private func watchLimits(_ f: (@Sendable (Date) async -> Void)?, _ now: Double) {
        guard let f, limitsUntil - now < Self.limitsFor - 4 || limitsUntil - now > Self.limitsFor else { return }
        limits = f; limitsUntil = now + Self.limitsFor; let until = Date(timeIntervalSince1970: limitsUntil), before = limiting
        limiting = Task { await before?.value; await f(until) }
    }
    private func leaveLimits() { guard let f = limits else { return }; limits = nil; limitsUntil = -.infinity; let before = limiting; limiting = nil; Task { await before?.value; await f(.distantPast) } }

    private func name(_ runs: [String], _ ask: @escaping @Sendable ([String]) async -> [String: String], _ now: Double) {
        let new = runs.filter { titles[$0] == nil && now - (askedTitles[$0] ?? -.infinity) >= Self.titlesAgain }; guard naming == nil, !new.isEmpty else { return }
        for r in new { askedTitles[r] = now }
        naming = Task(priority: .utility) { [weak self] in let got = await ask(new); await self?.named(got) }
    }
    private func named(_ got: [String: String]) { naming = nil; guard !Task.isCancelled, tokens != nil || db == nil else { return }; for (k, v) in got { titles[k] = Text.safe(v, max: 160) } }

    // MARK: Rows
    private func compose(_ runs: [AgentRun]?, _ now: Double, _ out: inout WatchPart) -> [WatchAgent] {
        let chats = counted?.runs ?? [:]; var next: [String: WatchAgent] = [:], rowOf: [String: String] = [:], loose: Set<String> = []
        // The programs first. One that is open and does nothing has a row only while it is remembered for what it just did.
        if let runs {
            var there: Set<String> = []
            for a in runs {
                let id = Text.shortHash(a.id), waits = a.busy && a.load?.waiting == true || a.load?.waiting == true, chat = links[a.id].flatMap { c in chats.keys.contains(c) ? c : nil } ?? links[a.id]; there.insert(id)
                if chat == nil, a.isWorking || a.needsTheMac { loose.insert(a.tool) }
                var state: WatchAgent.State = waits ? .waiting : a.isWorking ? .working : a.needsTheMac ? .quiet : .ended
                let was = rows[id]
                if state == .ended {
                    guard let was else {
                        // It had finished before anybody looked. Its chat says when.
                        if let c = chat, let x = chats[c], x.last >= now - WatchPart.seconds { rowOf[c] = id; next[id] = row(id, a, c, .ended, now, ended: x.stopAt ?? x.last) }
                        continue
                    }
                    if was.state != .ended, now - (quietSince[id] ?? now) < Self.settle { quietSince[id] = quietSince[id] ?? now; state = was.state } else if was.state == .ended, now - (was.ended ?? now) > WatchPart.kept { continue }
                } else { quietSince[id] = nil }
                if let c = chat { rowOf[c] = id }
                next[id] = row(id, a, chat, state, now, ended: state == .ended ? was?.ended ?? quietSince[id] ?? now : nil)
            }
            for (id, was) in rows where was.chatOnly != true && !there.contains(id) {
                // The program has gone. The row stays for a while, with what it came to.
                var x = was; if x.state != .ended { x.state = .ended; x.ended = now; x.cpu = nil; x.memory = nil; x.program = nil }
                guard now - (x.ended ?? now) <= WatchPart.kept else { continue }
                if let c = x.run { rowOf[c] = rowOf[c] ?? id; fill(&x, chats[c]) }; next[id] = x
            }
        } else { for (id, x) in rows where x.chatOnly != true { next[id] = x; if let c = x.run { rowOf[c] = id } } }
        // Then what is only seen in the chats: sub-agents, and those whose program is on no list.
        // Those who were started come after the others, because what they are depends on them.
        for isInner in [false, true] { for (run, x) in chats where x.isInner == isInner && rowOf[run] == nil {
            if isInner { homes[run] = x.chat }
            // Which chat a working program has is not known here, so this chat may well be that one. It is not shown as another agent, and its tokens count for the Mac.
            if !x.isInner, loose.contains(x.provider) { continue }
            // Its program went on to another chat, and nothing was written in this one since.
            if let t = left[run], x.last <= t { continue }
            let id = "c" + Text.shortHash(run), over = x.stop.map { ["finished", "limit", "error", "interrupted"].contains($0) } ?? false && (x.stopAt ?? x.last) >= x.last - 1
            let home = rowOf[x.chat].flatMap { next[$0] }, gone = home.map { $0.state == .ended && x.last <= $0.ended ?? now } ?? false          // one that wrote later goes on by itself
            let state: WatchAgent.State = over || gone ? .ended : now - x.last > 600 ? .quiet : x.isInner || now - x.last < 180 ? .working : .unknown
            let ended = state == .ended ? rows[id]?.ended ?? min(now, over ? x.stopAt ?? x.last : home?.ended ?? x.last) : nil
            guard ended.map({ now - $0 <= WatchPart.kept }) ?? true else { continue }
            var a = WatchAgent(id: id, tool: x.provider, state: state); a.chatOnly = true; a.run = run; a.ended = ended; fill(&a, x); rowOf[run] = id; next[id] = a
        } }
        // A sub-agent of which nothing was heard for ten minutes. While the program that started it works, it can be in one long step.
        for (id, was) in rows where was.chatOnly == true && next[id] == nil {
            guard let run = was.run, chats[run] == nil, rowOf[run] == nil, let chat = homes[run] else { continue }
            let home = rowOf[chat].flatMap { next[$0] }, last = was.last ?? 0; var x = was; x.bars = nil
            if x.state != .ended {
                if let home, home.state == .ended, let end = home.ended, last <= end { x.state = .ended; x.ended = end }
                else { x.state = home.map { $0.chatOnly != true && $0.state != .ended } ?? false && now - last <= Self.longStep ? .quiet : .unknown }
            }
            quietSince[id] = x.state == .unknown ? quietSince[id] ?? now : nil
            guard x.state == .quiet || now - (x.ended ?? quietSince[id] ?? now) <= WatchPart.kept else { continue }
            rowOf[run] = id; next[id] = x
        }
        for id in next.keys {
            guard let run = next[id]!.run, let x = chats[run], let up = x.parent else { if let p = next[id]!.parent, next[p] == nil { next[id]!.parent = nil }; continue }
            next[id]!.parentRun = up; next[id]!.parent = rowOf[up] ?? (up == x.chat ? nil : rowOf[x.chat])
        }
        for (id, a) in next { if let r = a.run, let t = titles[r] { next[id]!.title = t } }
        note(next, now); rows = next; quietSince = quietSince.filter { next[$0.key] != nil }; let listed = Set(next.values.compactMap(\.run)); homes = homes.filter { listed.contains($0.key) }; isFirst = false
        let list = next.values.sorted { ($0.began ?? .infinity, $0.id) < ($1.began ?? .infinity, $1.id) }
        // When there are too many, those that ended go first, the oldest of them before the others.
        let shown = list.count <= WatchPart.most ? list : Array(list.sorted { ($0.state == .ended ? 1 : 0, -($0.last ?? $0.began ?? 0)) < ($1.state == .ended ? 1 : 0, -($1.last ?? $1.began ?? 0)) }.prefix(WatchPart.most))
        out.agents = shown; out.events = events.isEmpty ? nil : events
        var c = WatchCounts(listed: list.count); let own = list.filter { $0.chatOnly != true }
        if let runs { c.working = runs.count(where: \.isWorking); c.waiting = own.count { $0.state == .waiting }; c.quiet = own.count { $0.state == .quiet } }
        c.subagents = counted == nil ? nil : list.count { $0.chatOnly == true && $0.parentRun != nil && $0.state == .working }
        if let needs { let due = needs.filter { $0.clearedAt == nil }.sorted { $0.createdAt < $1.createdAt }; c.needs = due.count
            out.needs = due.prefix(WatchPart.mostNeeds).map { n in WatchNeed(id: Text.safe(n.id, max: 160), agent: n.agentRun.map(Text.shortHash), at: n.createdAt.timeIntervalSince1970, text: Text.safe(n.text, max: 160)) } }
        out.counts = c; return list
    }
    private func row(_ id: String, _ a: AgentRun, _ chat: String?, _ state: WatchAgent.State, _ now: Double, ended: Double?) -> WatchAgent {
        var x = WatchAgent(id: id, tool: Text.safe(a.tool, max: 32), state: state)
        x.product = a.product.map { Text.safe($0, max: 40) }; x.app = a.host == "unknown" ? nil : Text.safe(a.host, max: 40); x.project = a.project.map { Text.safe($0, max: 80) }
        x.began = a.startedAt?.timeIntervalSince1970; x.run = chat.map { Text.safe($0, max: 160) }; x.ended = ended
        // In steps, so that a row is not news each time a program breathes.
        if state != .ended { x.program = a.load?.mostly.map { Text.safe($0, max: 32) }; x.cpu = a.load == nil ? nil : Int((a.cpuPercent / 5).rounded()) * 5; x.memory = a.load?.memoryBytes.map { max(0, $0) / 100_000_000 * 100_000_000 } }
        if let c = chat {
            // Nothing in the last ten minutes: what it had used before stays known.
            if let was = rows[id], was.run == c { x.model = was.model; x.account = was.account; x.last = was.last; x.own = was.own; x.branch = was.branch; x.children = was.children }
            fill(&x, counted?.runs[c])
        }
        return x
    }
    private func fill(_ a: inout WatchAgent, _ x: WatchTokens.Run?) {
        guard let x else { a.bars = nil; return }          // nothing in the last ten minutes. What it had used stays
        a.model = x.model.map { Text.safe($0, max: 80) }; a.account = x.account.map { Text.safe(accounts[$0] ?? $0, max: 160) }; a.project = a.project ?? x.project.map { Text.safe($0, max: 80) }
        a.last = x.last; if a.chatOnly == true { a.began = x.first }; a.own = x.own; a.branch = x.branch; a.children = x.children == 0 ? nil : x.children; a.bars = x.bars.isEmpty ? nil : x.bars
    }
    /// What began and ended since the last look.
    private func note(_ next: [String: WatchAgent], _ now: Double) {
        guard !isFirst else { return }
        var new: [WatchEvent] = []
        for (id, a) in next {
            let was = rows[id]?.state
            if was == nil || was == .ended, a.state != .ended {
                // A row that is only new because its chat became known is no beginning.
                let at = was == nil ? a.began ?? now : now; if was != nil || now - at < 120 { new.append(WatchEvent(at: min(at, now), .began, a)) }
            }
            if let was, was != .ended, a.state == .ended { new.append(WatchEvent(at: a.ended ?? now, .ended, a)) }
            if a.state == .waiting, was != .waiting { new.append(WatchEvent(at: now, .asks, a)) } else if was == .waiting, a.state != .waiting, a.state != .ended { new.append(WatchEvent(at: now, .answered, a)) }
        }
        events = Array((events + new.sorted { ($0.at, $0.id) < ($1.at, $1.id) }).filter { now - $0.at < 3600 }.suffix(WatchPart.mostEvents))
    }
}
