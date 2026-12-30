import Foundation
import HelperCore

/// `MacAgentHelper limits --periods`: how high each limit went, period by period, from every Mac and each period once.
extension Router {
    static let mostWeeks = 520.0
    func limitPeriods(_ args: Args, _ who: Who?, includeOld: Bool = false) async throws -> Answer {
        let now = Date(), weeks = min(Self.mostWeeks, max(0.1, try args.num("weeks") ?? 8)), from = now.addingTimeInterval(-weeks * 604_800), c = await ctx.config.value
        let mine = try await within(4, ends: true) { [db = ctx.db] in try await db.reading { d in
            var p = LimitPeriodsPage(periods: try LimitLog.periods(from: from, now: now, d), plans: try LimitLog.plans(d))
            let read = try d.run("SELECT min(first_at) a,max(last_at) z FROM limit_period").first; p.since = read?["a"]?.double.map { Date(timeIntervalSince1970: $0) }
            p.macs = [.init(mac: c.macID, title: c.macTitle, to: read?["z"]?.double.map { Date(timeIntervalSince1970: $0) }, complete: true)]; return p } }
        // For another of the owner's Macs: what is known here, under the ids of here. No names.
        if who?.viaPeer != nil || args["local"]?.bool == true { return Answer(req: "", text: "The limit periods this Mac knows.", raw: Wire.bytes(mine)) }

        let accounts = await hub.mergedAccounts(), aliases = Accounts.aliases(accounts) ?? []; let far = try await otherPeriods(weeks, c.peers, now)
        // Each Mac's own name for an account, this one's too, becomes the name on the list everybody sees.
        var all: [LimitPeriod] = [], plans: [PlanSpan] = [], page = mine
        func add(_ p: LimitPeriodsPage, _ mac: String) {
            let ids = Dictionary(aliases.filter { $0.mac == mac }.map { ($0.id, $0.account) }, uniquingKeysWith: { a, _ in a })
            for var x in p.periods { x.account = ids[x.account] ?? x.account; all.append(x) }; for var x in p.plans { x.account = ids[x.account] ?? x.account; plans.append(x) }
        }
        add(mine, c.macID)
        for p in c.peers {
            guard let got = far[p.id] else { page.macs.append(.init(mac: p.id, title: p.title, to: nil, complete: false)); continue }
            add(got.page, p.id)
            page.macs.append(.init(mac: p.id, title: p.title, to: got.at, complete: got.weeks >= weeks)); page.since = [page.since, got.page.since].compactMap { $0 }.min()
        }
        page.periods = LimitLog.merged(all).filter { ($0.resetsAt ?? $0.lastAt ?? $0.from) >= from }; page.plans = Self.joined(plans)
        if includeOld, who?.isHere == true {
            let db = try await ctx.db.reader() ?? ctx.db
            page.old = try await db.reading { try LimitLog.periods(old: from, now: now, $0) }
        }
        if let a = try args.text("account") {
            let id = a == LimitLog.nobody || a == "claude/unknown" || page.periods.contains { $0.account == a } ? a : try Self.account(a, in: accounts).id; page.periods = page.periods.filter { $0.account == id }; page.plans = page.plans.filter { $0.account == id }
            page.old = page.old?.filter { $0.account == id }
        }
        let used = Set(page.periods.map(\.account) + page.plans.map(\.account))
        page.names = Dictionary(accounts.filter { used.contains($0.id) && !$0.displayName.contains("@") }.map { ($0.id, Text.safe($0.displayName, max: 60)) }, uniquingKeysWith: { a, _ in a })
        let titles = Dictionary(accounts.flatMap { $0.limits.value ?? [] }.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }), names = Dictionary(accounts.map { ($0.id, "\($0.provider.title) \(Say.quote($0.displayName, max: 40))") }, uniquingKeysWith: { a, _ in a })
        return Answer(req: "", outcome: page.macs.allSatisfy(\.complete) ? .complete : .partial, text: Say.periods(page, weeks: weeks, names: names, titles: titles, now: now), raw: Wire.bytes(page))
    }
    /// What the others say, asked when it is more than five minutes old. A Mac that is away keeps what it said last.
    private func otherPeriods(_ weeks: Double, _ peers: [PeerSpec], _ now: Date) async throws -> [String: (at: Date, weeks: Double, page: LimitPeriodsPage)] {
        guard !peers.isEmpty else { return [:] }
        let db = ctx.db; var known = try await db.reading { try LimitLog.far($0) }
        let due = peers.filter { p in known[p.id].map { $0.weeks < weeks || !(0..<300).contains(now.timeIntervalSince($0.at)) } ?? true }
        let got = await withTaskGroup(of: (String, LimitPeriodsPage?).self) { g in
            for p in due { g.addTask { [s] in (p.id, try? await within(5) {
                let a = try await s.sync.call(peer: p.id, verb: "limit-periods", args: ["local": true, "weeks": .number(weeks)], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 5)
                guard a.error == nil, let d = a.data else { throw Failure(.failed, "") }; return try Wire.decode(LimitPeriodsPage.self, from: d).checked()
            }) } }
            return await g.reduce(into: [String: LimitPeriodsPage]()) { if let p = $1.1 { $0[$1.0] = p } }
        }
        let new = got; if !new.isEmpty { try await db.transaction { d in for (m, p) in new { try LimitLog.keep(far: m, p, weeks: weeks, at: now, d) } } }
        for (m, p) in new { known[m] = (now, weeks, p) }; return known
    }
    /// The same plan seen by two Macs is one stretch, from when either saw it first.
    private static func joined(_ all: [PlanSpan]) -> [PlanSpan] {
        var out: [PlanSpan] = []
        for p in all.sorted(by: { ($0.account, $0.from) < ($1.account, $1.from) }) {
            if let l = out.last, l.account == p.account { if l.plan == p.plan { continue }; out[out.count - 1].until = p.from }
            var p = p; p.until = nil; out.append(p)
        }
        return out
    }
}
private extension LimitPeriodsPage {
    /// It came from another Mac, so nothing in it is taken as it is.
    func checked() -> Self {
        var p = self; p.old = nil; p.names = nil; p.macs = []
        func fine(_ s: String, _ n: Int) -> Bool { !s.isEmpty && s.utf8.count <= n && Text.safe(s) == s && !s.contains("@") }
        func percent(_ x: Double?) -> Bool { x.map { $0.isFinite && (0...1000).contains($0) } ?? true }
        p.periods = periods.prefix(20_000).filter { $0.source == nil && fine($0.account, 80) && fine($0.window, 60) && percent($0.most) && percent($0.last) && $0.hoursFull.map { $0.isFinite && $0 >= 0 } ?? true && ($0.resetsAt ?? $0.from) >= $0.from }
        p.plans = plans.prefix(2000).filter { fine($0.account, 80) && fine($0.plan, 40) }; return p
    }
}

extension Say {
    static func window(_ id: String, _ titles: [String: String]) -> String {
        if let t = titles[id] { return name(t, max: 40) }
        let p = id.split(separator: "-", maxSplits: 1), more = p.count > 1 ? ", " + name(String(p[1]), max: 30) : ""; guard let f = p.first else { return "Limit" }
        if f == "week" { return "Week" + more }; if let u = ["h": "hour", "d": "day", "m": "minute"][f.suffix(1)], let k = Int(f.dropLast()) { return n(k, u) + more }; return name(id, max: 40)
    }
    /// Long limits line by line. Short ones come by the dozen, so they are one line together. JSON has them all.
    static func periods(_ p: LimitPeriodsPage, weeks: Double, names: [String: String], titles: [String: String], now: Date) -> String {
        let span = weeks == weeks.rounded() ? n(Int(weeks), "week") : "\(weeks) weeks"
        var lines = [p.periods.isEmpty && (p.old ?? []).isEmpty ? "No limit readings are saved for the last \(span)." : "Limits in the last \(span), all Macs together:"]
        func pad(_ s: String, _ w: Int) -> String { s.count < w ? s + String(repeating: " ", count: w - s.count) : s }
        func hours(_ h: Double) -> String { h < 1 ? "\(Int((h * 60).rounded())) min" : "\(String(format: h < 10 ? "%.1f" : "%.0f", h)) h" }
        for (account, list) in Dictionary(grouping: p.periods, by: \.account).sorted(by: { (names[$0.key] ?? "~" + $0.key) < (names[$1.key] ?? "~" + $1.key) }) {
            lines.append(account == LimitLog.nobody ? "Codex, account not known (from older chats)" : names[account] ?? "\(tool(String(account.prefix { $0 != "/" }))), an account no longer listed")
            for (window, rows) in Dictionary(grouping: list, by: \.window).sorted(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) }) {
                let long = rows.contains { ($0.resetsAt ?? $0.lastAt ?? $0.from).timeIntervalSince($0.from) > 86400 }, title = Self.window(window, titles)
                guard long || rows.count <= 3 else {
                    let full = rows.filter { ($0.most ?? 0) >= 100 }, part = rows.filter { !$0.complete && ($0.resetsAt ?? .distantPast) <= now }.count
                    lines.append("  \(title): \(n(rows.count, "period")), \(full.count) used in full, \(rows.filter { ($0.most ?? 0) >= 80 }.count) over 80%, highest \(pct(rows.compactMap(\.most).max()))" + (full.isEmpty ? "" : ", full for \(hours(full.compactMap(\.hoursFull).reduce(0, +))) in all") + (part > 0 ? ", \(part) not read all the way through." : ".")); continue
                }
                lines.append("  " + pad(title, 24) + pad("highest", 11) + pad("80% at", 14) + pad("95% at", 14) + pad("100% at", 14) + "full for")
                for r in rows {
                    let ends = r.resetsAt.map { ($0 > now ? "resets " : "to ") + clock($0, now: now) } ?? "until " + (r.lastAt.map { clock($0, now: now) } ?? "?") + ", reset not known", open = r.resetsAt.map { $0 > now } ?? false
                    func at(_ d: Date?, _ line: Double) -> String { d.map { clock($0, now: now) } ?? ((r.most ?? 0) >= line ? "not known" : "-") }
                    lines.append("  " + pad(ends, 24) + pad(r.most.map { "\(Int(min(100, $0 < 100 ? min(99, $0.rounded()) : $0)))%" } ?? "unknown", 11) + pad(at(r.first80, 80), 14) + pad(at(r.first95, 95), 14) + pad(at(r.first100, 100), 14) + (r.hoursFull.map { $0 > 0 ? hours($0) : "-" } ?? "-") + (r.complete || open ? "" : "  not all read, may have gone higher"))
                }
            }
            for x in p.plans where x.account == account && p.plans.contains(where: { $0.account == account && $0.plan != x.plan }) { lines.append("  Plan \(quote(x.plan, max: 30)) from \(clock(x.from, now: now))\(x.until.map { " to " + clock($0, now: now) } ?? "").") }
        }
        for m in p.macs where !m.complete || m.to.map({ now.timeIntervalSince($0) > 3600 }) ?? true {
            let t = Text.safe(m.title, max: 30); lines.append(m.to.map { "\(t): as of \(clock($0, now: now))." } ?? (m.complete ? "\(t) has no limit readings yet." : "\(t) has not said what it knows. It may be off, or need a newer version."))
        }
        let more = "Use --json, --account or --weeks."
        let live = fit(lines, tokens: 900, more: more)
        guard let old = p.old, !old.isEmpty else { return live }
        let imported = [OldReadingText.heading] + old.map { row in
            OldReadingText.period(row.source ?? "", Self.window(row.window, titles), clock(row.from, now: now), (row.resetsAt ?? row.lastAt).map { clock($0, now: now) } ?? "-", pct(row.most))
                + (row.mixed == true ? " (\(OldReadingText.mixed))" : "")
        }
        return live + "\n" + fit(imported, tokens: 900, more: more)
    }
}
