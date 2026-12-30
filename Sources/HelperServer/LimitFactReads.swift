import Foundation
import HelperCore

/// The span of the answer to "is there room for one more agent" that goes on now.
struct RoomNow: Sendable, Equatable { var began: Double, seen: Double, saved: Double, answer: Room.Answer, why: [String] }

extension Hub {
    /// Written when the answer or its reason changes, and every five minutes while neither does. This Mac's own only: each Mac tells its own.
    func noteRoom(_ f: FleetSnapshot, _ now: Date) async {
        guard let m = f.macs.first(where: { $0.id == macID }) else { return }
        let (answer, why) = Say.roomCodes(m), t = now.timeIntervalSince1970, old = roomNow, joined = old.map { (0...LimitFacts.gap).contains(t - $0.seen) } ?? false
        if var o = old, joined, o.answer == answer, Set(o.why) == Set(why) {
            o.seen = t; if t - o.saved >= 300 { let began = o.began; guard await saveRoom((began, t), nil) else { return }; o.saved = t }; roomNow = o; return
        }
        // Nobody looked in between, so the one before ends where it was last seen.
        let next = RoomSpan(mac: macID, from: now, until: now, answer: answer, why: why)
        guard await saveRoom(old.map { ($0.began, joined ? t : $0.seen) }, next) else { return }
        roomNow = RoomNow(began: t, seen: t, saved: t, answer: answer, why: why)
    }
    private func saveRoom(_ last: (began: Double, seen: Double)?, _ next: RoomSpan?) async -> Bool {
        do { try await ctx.db.transaction { try LimitFacts.room(ended: last, next: next, $0) }; return true }
        catch { FileHandle.standardError.write(Data("Could not save the room for agents: \(error)\n".utf8)); return false }
    }
}

extension Say {
    /// The same answer as `verdict`, with codes instead of words.
    static func roomCodes(_ m: MacSnapshot) -> (answer: Room.Answer, why: [String]) {
        let v = verdict(m); guard m.state == .live, let h = m.host else { return (v.answer, ["no_reading"]) }
        var why: [String] = []; let d = m.drives.startupDisk.flatMap { $0.spaceKnown == false ? nil : $0 }
        if v.answer == .no { if let d, short(d, 0) { why.append("disk_space") }; if m.network?.online == false { why.append("offline") } }
        if let r = h.readings?.room { if r.answer == v.answer { why += r.reasons.map(\.what).filter { ["memory", "swap", "heat", "processor", "simulator", "battery", "power", "disk", "limits"].contains($0) } } }
        else if v.answer != .yes, h.readings == nil { if !["normal", "unknown"].contains(h.memoryPressure) { why.append("memory") }; if ["overloaded", "busy"].contains(h.busyWord) { why.append("processor") } }
        if v.answer == .unknown, d == nil, !why.contains("no_reading"), why.isEmpty { why = ["no_reading"] }
        return (v.answer, why)
    }
}

/// `MacAgentHelper limits --facts`: stops at a limit, what expired unused, resets that expire and why there was no room, from every Mac.
extension Router {
    func limitFacts(_ args: Args, _ who: Who?) async throws -> Answer {
        let now = Date(), weeks = min(Self.mostWeeks, max(0.1, try args.num("weeks") ?? 8)), from = now.addingTimeInterval(-weeks * 604_800), c = await ctx.config.value
        let mine = try await within(4, ends: true) { [db = ctx.db] in try await db.reading { d in
            var p = LimitFactsPage(); p.stops = try LimitFacts.stops(from: from, mac: c.macID, d); (p.credits, p.creditCounts) = try LimitFacts.credits(from: from, now: now, d)
            let r = try LimitFacts.room(from: from, mac: c.macID, d); p.room = r.spans; p.roomSince[c.macID] = r.since; p.macs = [.init(mac: c.macID, title: c.macTitle, to: now, complete: true)]; return p } }
        if who?.viaPeer != nil || args["local"]?.bool == true { return Answer(req: "", text: "limit_facts", raw: Wire.bytes(mine)) }

        // Periods are put together, and an account is found by its name, in the one place that does both.
        var asked: Args = ["weeks": .number(weeks)]; asked["account"] = args["account"]
        let limits = try await limitPeriods(asked, who); guard let d = limits.data else { throw Failure(.failed, "") }; let periods = try Wire.decode(LimitPeriodsPage.self, from: d)
        let accounts = await hub.mergedAccounts(), aliases = Accounts.aliases(accounts) ?? [], far = try await otherFacts(weeks, c.peers, now); var page = mine, stops: [LimitStop] = [], credits: [LimitCredit] = [], counts: [LimitCredits] = []; page.ends = LimitFacts.ends(periods.periods, now: now)
        func add(_ p: LimitFactsPage, _ mac: String) {
            let ids = Dictionary(aliases.filter { $0.mac == mac }.map { ($0.id, $0.account) }, uniquingKeysWith: { a, _ in a })
            stops += p.stops.map { LimitFacts.settle($0, ids) }; credits += p.credits.map { var x = $0; x.account = ids[x.account] ?? x.account; return x }; counts += p.creditCounts.map { var x = $0; x.account = ids[x.account] ?? x.account; return x }
        }
        add(mine, c.macID); let said = Dictionary(periods.macs.map { ($0.mac, $0.complete) }, uniquingKeysWith: { $0 && $1 })
        for p in c.peers {
            guard let got = far[p.id] else { page.macs.append(.init(mac: p.id, title: p.title, to: nil, complete: false)); continue }
            add(got.page, p.id); page.room += got.page.room; page.roomSince[p.id] = got.page.roomSince[p.id]
            page.macs.append(.init(mac: p.id, title: p.title, to: got.at, complete: got.weeks >= weeks && said[p.id] ?? false))
        }
        // The same reset, or the same count, from two Macs is one: what was read last stands.
        page.credits = Dictionary(grouping: credits, by: { $0.account + "/" + $0.id }).values.map { l in var x = l.max { $0.lastSeenAt < $1.lastSeenAt }!; x.firstSeenAt = l.map(\.firstSeenAt).min()!; return x }.sorted { ($0.expiresAt ?? $0.lastSeenAt, $1.id) > ($1.expiresAt ?? $1.lastSeenAt, $0.id) }
        page.creditCounts = Dictionary(grouping: counts, by: \.account).values.map { $0.max { $0.readAt < $1.readAt }! }.sorted { $0.account < $1.account }
        page.stops = stops.filter { $0.at >= from }.sorted { ($0.at, $1.id) > ($1.at, $0.id) }; page.room = page.room.filter { $0.until >= from }.sorted { ($0.from, $1.id) > ($1.from, $0.id) }
        if let a = try args.text("account") {
            let id = a == LimitLog.nobody || page.ends.contains { $0.account == a } || page.stops.contains { $0.account == a } ? a : try Self.account(a, in: accounts).id
            page.stops.removeAll { $0.account != id }; page.credits.removeAll { $0.account != id }; page.creditCounts.removeAll { $0.account != id }
        }
        page.pauses = LimitFacts.pauses(page.stops)
        let used = Set(page.stops.flatMap { [$0.account].compactMap { $0 } + $0.others.map(\.account) } + page.ends.map(\.account) + page.creditCounts.map(\.account))
        page.names = Dictionary(accounts.filter { used.contains($0.id) && !$0.displayName.contains("@") }.map { ($0.id, Text.safe($0.displayName, max: 60)) }, uniquingKeysWith: { a, _ in a })
        return Answer(req: "", outcome: page.macs.allSatisfy(\.complete) ? .complete : .partial, text: Say.limitFacts(page), raw: Wire.bytes(page))
    }
    /// What the others say, asked when it is more than five minutes old. A Mac that is away keeps what it said last.
    private func otherFacts(_ weeks: Double, _ peers: [PeerSpec], _ now: Date) async throws -> [String: (at: Date, weeks: Double, page: LimitFactsPage)] {
        guard !peers.isEmpty else { return [:] }
        let db = ctx.db; var known = try await db.reading { try LimitFacts.far($0) }
        let due = peers.filter { p in known[p.id].map { $0.weeks < weeks || !(0..<300).contains(now.timeIntervalSince($0.at)) } ?? true }
        let new = await withTaskGroup(of: (String, LimitFactsPage?).self) { g in
            for p in due { g.addTask { [s] in (p.id, try? await within(5) {
                let a = try await s.sync.call(peer: p.id, verb: "limit-facts", args: ["local": true, "weeks": .number(weeks)], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 5)
                guard a.error == nil, let d = a.data else { throw Failure(.failed, "") }; return try Wire.decode(LimitFactsPage.self, from: d).checked(p.id, now)
            }) } }
            return await g.reduce(into: [String: LimitFactsPage]()) { if let p = $1.1 { $0[$1.0] = p } }
        }
        if !new.isEmpty { try await db.transaction { d in for (m, p) in new { try LimitFacts.keep(far: m, p, weeks: weeks, at: now, d) } } }
        for (m, p) in new { known[m] = (now, weeks, p) }; return known
    }
}
extension LimitFactsPage {
    /// It came from another Mac, so nothing in it is taken as it is, and it speaks for itself only.
    func checked(_ mac: String, _ now: Date) -> Self {
        func fine(_ s: String, _ n: Int) -> Bool { !s.isEmpty && s.utf8.count <= n && Text.safe(s, max: n) == s && !s.contains("@") && !s.hasPrefix("/") && !s.contains("://") }
        func percent(_ x: Double?) -> Bool { x.map { $0.isFinite && (0...1000).contains($0) } ?? true }
        let soon = now.addingTimeInterval(86400), codes: Set = ["memory", "swap", "heat", "processor", "simulator", "battery", "power", "disk", "limits", "disk_space", "offline", "no_reading"]; var p = Self()
        p.stops = stops.prefix(5000).filter { fine($0.run, 160) && $0.at <= soon && $0.account.map { fine($0, 80) } ?? true && $0.window.map { fine($0, 60) } ?? true && percent($0.used) && fine($0.source, 24) }.map { s in
            var s = s; s.mac = mac; s.others = s.others.prefix(200).filter { fine($0.account, 80) && fine($0.window, 60) && percent($0.left) && $0.ageSeconds.isFinite && $0.ageSeconds >= 0 }; return s }
        p.credits = credits.prefix(2000).filter { fine($0.id, 40) && fine($0.account, 80) && fine($0.state, 24) && fine($0.source, 40) }
        p.creditCounts = creditCounts.prefix(200).filter { fine($0.account, 80) && (0...10_000).contains($0.available) }
        p.room = room.prefix(20_000).filter { $0.until >= $0.from && $0.until <= soon }.map { var r = $0; r.mac = mac; r.why = Array(r.why.filter(codes.contains).prefix(4)); return r }
        p.roomSince[mac] = roomSince[mac]; return p
    }
}

extension Say {
    /// Codes and values, for agents. The words for people come from elsewhere.
    static func limitFacts(_ p: LimitFactsPage) -> String {
        func t(_ d: Date?) -> String { d.map { $0.formatted(.iso8601) } ?? "unknown" }
        func v(_ x: Double?) -> String { x.map { "\(($0 * 10).rounded() / 10)" } ?? "unknown" }
        var out: [String] = []
        for x in p.pauses.prefix(10) {
            out.append("stop account=\(id(x.account ?? "unknown")) limit=\(id(x.window ?? "unknown")) at=\(t(x.from)) went_on=\(t(x.wentOnAt)) resets=\(t(x.resetsAt)) chats=\(x.chats)")
            for o in x.others.prefix(8) { out.append("  other account=\(id(o.account)) limit=\(id(o.window)) left=\(v(o.left)) reading_age_s=\(Int(o.ageSeconds)) state=\(o.state.rawValue)") }
        }
        for e in p.ends.prefix(20) { out.append("ended account=\(id(e.account)) limit=\(id(e.window)) at=\(t(e.endedAt)) used=\(v(e.used)) expired_unused=\(v(e.unused)) at_most=\(v(e.unusedAtMost)) coverage=\(e.coverage.rawValue)") }
        for c in p.creditCounts { out.append("resets_available account=\(id(c.account)) count=\(c.available) read=\(t(c.readAt))") }
        for c in p.credits.prefix(10) { out.append("reset account=\(id(c.account)) state=\(id(c.state)) expires=\(t(c.expiresAt))") }
        for r in p.room.filter({ $0.answer == .no }).prefix(20) { out.append("no_room mac=\(id(r.mac)) from=\(t(r.from)) to=\(t(r.until)) why=\(r.why.isEmpty ? "unknown" : r.why.joined(separator: ","))") }
        for m in p.macs where !m.complete { out.append("mac=\(id(m.mac)) state=\(m.to == nil ? "not_said" : "part")") }
        return fit(out.isEmpty ? ["stops=0 ended=0 no_room=0"] : out, tokens: 900, more: "--json")
    }
}
