import Foundation
import HelperCore

actor WindowCache {
    typealias Result = (facts: WindowFacts, complete: Bool)
    private var task: Task<Result, Error>?, until = ContinuousClock.now
    func read(_ router: Router, _ h: any WindowReading, _ prices: any PriceBook, _ now: Date) async throws -> Result {
        if let task, until > .now { return try await task.value }
        let next = Task<Result, Error> {
            let far = try await router.otherStops(await router.ctx.config.value.peers, now)
            let facts = try await within(8, on: Lanes.work) { try await h.windowFacts(others: far.stops, prices: prices, now: now) }
            return (facts, far.complete)
        }
        task = next; until = .now + .seconds(60)
        do { return try await next.value } catch { task = nil; throw error }
    }
}

/// What the provider itself said of an account, and when. `used` and `weekLeft` beside it are an estimate: they hold what was counted since as well.
struct CapacityRead: Codable, Sendable, Equatable { var readUsed: Double?, readAt: Date?, weekReadLeft: Double? }
/// `Capacity` as it goes out: the row of each account has both.
private struct CapacitySaid: Encodable {
    struct Row: Encodable { var account: Capacity.Account, read: CapacityRead?; func encode(to e: any Encoder) throws { try account.encode(to: e); try read?.encode(to: e) } }
    enum Key: CodingKey { case accounts }
    var c: Capacity, read: [String: CapacityRead]
    func encode(to e: any Encoder) throws { try c.encode(to: e); var k = e.container(keyedBy: Key.self); try k.encode(c.accounts.map { Row(account: $0, read: read[$0.account]) }, forKey: .accounts) }
}

extension Router {
    fileprivate func otherStops(_ peers: [PeerSpec], _ now: Date) async throws -> (stops: [String: [WindowStop]], complete: Bool) {
        guard !peers.isEmpty else { return ([:], true) }
        let db = ctx.db, t = now.timeIntervalSince1970
        var known = try await db.atomically { d in
            try d.run("CREATE TABLE IF NOT EXISTS window_far(mac TEXT PRIMARY KEY, at REAL, body TEXT) WITHOUT ROWID")
            var pages: [String: (Double, WindowStopsPage)] = [:]
            for r in try d.run("SELECT mac,at,body FROM window_far") {
                if let m = r["mac"]?.string, let at = r["at"]?.double, let b = r["body"]?.string, let p = try? Wire.decoder().decode(WindowStopsPage.self, from: Data(b.utf8)) { pages[m] = (at, p) }
            }
            return pages
        }
        let due = peers.filter { known[$0.id].map { !(0...900).contains(t - $0.0) } ?? true }
        let new = await withTaskGroup(of: (String, WindowStopsPage?).self) { g in
            for p in due { g.addTask { [s] in (p.id, try? await within(5) {
                let a = try await s.sync.call(peer: p.id, verb: "capacity", args: ["local": true], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 5)
                guard a.error == nil, let d = a.data else { throw Failure(.failed, "capacity") }
                var page = try Wire.decode(WindowStopsPage.self, from: d)
                guard page.stops.allSatisfy({ !$0.chat.isEmpty && !$0.chat.contains("@") && Text.safe($0.chat, max: 160) == $0.chat && !$0.kind.contains("@") && Text.safe($0.kind, max: 60) == $0.kind }) else { throw Failure(.failed, "stops") }
                page.complete = page.complete && a.outcome == .complete; return page
            }) } }
            return await g.reduce(into: [String: WindowStopsPage]()) { if let p = $1.1 { $0[$1.0] = p } }
        }
        if !new.isEmpty { try await db.transaction { d in
            for (m, p) in new { try d.run("INSERT OR REPLACE INTO window_far VALUES(?,?,?)", [.text(m), .real(t), .text(String(decoding: Wire.encoder().encode(p), as: UTF8.self))]) }
        } }
        for (m, p) in new { known[m] = (t, p) }
        var stops: [String: [WindowStop]] = [:]
        for p in peers { stops[p.id] = known[p.id]?.1.stops }
        return (stops, new.count == due.count && peers.allSatisfy { known[$0.id]?.1.complete == true })
    }

    func capacity(_ args: Args, _ who: Who?) async throws -> Answer {
        guard let h = s.history as? any WindowReading else { throw Failure(.failed, "noReading") }
        let local = try args.flag("local")
        if who?.viaPeer != nil || local == true {
            let page = try await within(4) { try await h.stops() }
            return Answer(req: "", text: "window_stops", raw: Wire.bytes(page))
        }
        let now = Date(), kind = try args.text("kind") ?? "chat", model = try args.text("model"), effort = try args.text("effort"), speed = try args.text("speed"), jobs = try args.num("jobs")
        guard let provider = Provider(rawValue: try args.text("provider") ?? "claude") else { throw Failure(.usage, CapacityWords.wrong("provider")) }
        guard ["chat", "agent"].contains(kind) else { throw Failure(.usage, CapacityWords.wrong("kind")) }
        if let speed, !["standard", "fast"].contains(speed) { throw Failure(.usage, CapacityWords.wrong("speed")) }
        if let effort, !["low", "medium", "high", "xhigh", "max"].contains(effort) { throw Failure(.usage, CapacityWords.wrong("effort")) }
        if let jobs, !(1...10000).contains(jobs) || jobs.rounded() != jobs { throw Failure(.usage, CapacityWords.wrong("jobs")) }
        if model?.contains("@") == true { throw Failure(.usage, CapacityWords.wrong("model")) }
        let fleet = await hub.fleet(), prices: any PriceBook = CataloguePrices(await catalogue.value)
        var accounts = fleet.accounts.filter { $0.provider == provider }
        if let on = try Self.macName(args, "on") { let id = try await resolveMac(on); accounts.removeAll { !$0.signedInOn.contains(id) } }
        if let name = try args.text("account") {
            do { accounts = [try Self.account(name, in: accounts)] } catch let f as Failure { throw Failure(f.code, CapacityWords.wrong("account")) }
        }
        // A reset makes Accounts.merge date the whole reading. Keep its other limits live only if the source still says so.
        for i in accounts.indices where accounts[i].limits.state == .lastKnown {
            let a = accounts[i]
            guard a.limits.value?.contains(where: { $0.resetPassed(at: now) }) == true else { continue }
            if fleet.macs.contains(where: { m in
                (m.id == fleet.me || m.state == .live) && m.accounts.contains {
                    $0.id == Accounts.id(of: a, on: m.id) && $0.limits.state == .live && $0.limits.at == a.limits.at && $0.limits.value == a.limits.value
                }
            }) { accounts[i].limits.state = .live }
        }
        let (facts, complete) = try await windowCache.read(self, h, prices, now)
        // Only Claude supplies anonymous stops. Never lend a window to another provider.
        let samples = provider == .claude ? facts.samples.filter { $0.account?.hasPrefix("claude/") ?? true } : []
        var c = Capacity(at: now, provider: provider, model: model, effort: effort, kind: kind), slots: [WindowMath.Slot] = [], read: [String: CapacityRead] = [:]
        c.speed = speed; c.jobs = jobs.map { Int($0) }
        let groups = facts.jobs.filter { $0.provider == provider && $0.kind == kind && !$0.model.contains("@") && $0.effort?.contains("@") != true }.sorted { $0.count > $1.count }
        let matches = groups.filter { j in
            guard effort == nil || j.effort == effort, speed == nil || j.speed == speed else { return false }
            guard let model else { return true }
            return j.model == model || j.model.replacing(#/-\d{4}-?\d{2}-?\d{2}$/#, with: "") == model
        }
        c.job = matches.first { $0.effort != nil } ?? matches.first
        if c.job == nil { c.why = .notEnoughRead; c.unknown.append("job") }
        else {
            if c.job?.hour == nil { c.unknown.append("job.hour") }
            if model == nil { c.chosen.append("model") }
            if effort == nil { c.chosen.append("effort") }
            if speed == nil { c.chosen.append("speed") }
        }
        for a in await withPaces(accounts, agents: fleet.macs) {
            let rate = (prices as? any RateBook)?.offer(provider, plan: a.plan, at: now)
            let x = try await capacityAccount(a, samples, c.job, rate?.included ?? 1, now)
            c.accounts.append(x); read[a.id] = Self.read(a, now)
            for (key, missing) in [("size", x.size == nil), ("used", x.used == nil), ("left", x.left == nil), ("resetsAt", x.resetsAt == nil), ("weekLeft", x.weekLeft == nil), ("weekResetsAt", x.weekResetsAt == nil), ("weekPerWindow", x.weekPerWindow == nil), ("jobsFull", x.jobsFull == nil), ("jobsLeft", x.jobsLeft == nil)] where missing { c.unknown.append("\(a.id).\(key)") }
            guard jobs != nil else { continue }
            guard let size = x.size, let used = x.used, x.offer > 0 else { c.unknown.append(a.id); continue }
            var slot = WindowMath.Slot(account: a.id, size: size, offer: x.offer, left: 1 - used, resetsAt: x.resetsAt, length: 18000, weekLeft: x.weekLeft, weekPerWindow: x.weekPerWindow?.middle, weekResetsAt: x.weekResetsAt, offerEnds: rate?.until)
            if let model = c.job.map({ Text.slug($0.model) }), let limits = a.limits.value,
               let short = limits.first(where: { $0.isShared && $0.durationSeconds == 18000 }) {
                for w in limits where w.durationSeconds == 604800 && w.extra != true {
                    guard let scope = LimitWindow.only(w.id) else { continue }
                    let name = scope.hasSuffix("-on-cli") ? String(scope.dropLast(7)) : scope
                    guard !name.isEmpty, model.contains(name),
                          let used = Self.used(w, a, now) else { continue }
                    let per = try await ctx.db.atomically { try Self.weekRate(a.id, short.id, w.id, now, $0) }
                    slot.modelWeeks.append(.init(left: 100 - used, perWindow: per?.middle, resetsAt: w.resetsAt))
                }
            }
            slots.append(slot)
        }
        let first = c.accounts.first { $0.size != nil }
        func windows(_ job: JobSize) -> Capacity.Range? {
            guard let first, let size = first.size else { return nil }
            return WindowMath.takes(jobs: c.jobs ?? 1, job: job, size: size, offer: first.offer)
        }
        c.takes = c.job.flatMap(windows)
        c.others = groups.filter { $0 != c.job }.prefix(12).map { other in
            let times: Double? = c.job.flatMap { $0.mean > 0 ? other.mean / $0.mean : nil }
            return .init(job: other, windows: windows(other), times: times)
        }
        if let jobs = c.jobs {
            if let job = c.job { c.plan = WindowMath.split(jobs: jobs, accounts: slots, job: job, now: now) }
            else { c.unknown.append("plan") }
        }
        return Answer(req: "", outcome: complete ? .complete : .partial, text: Say.capacity(c, read), raw: Wire.bytes(CapacitySaid(c: c, read: read)))
    }

    private static func used(_ w: LimitWindow, _ a: AccountUsage, _ now: Date) -> Double? {
        if w.resetPassed(at: now) { return 0 }
        guard a.limits.state == .live, w.readAt == nil else { return nil }
        return (a.paces?.first { $0.windowID == w.id }?.usedNow ?? w.usedPercent).map { min(100, max(0, $0)) }
    }

    /// Only for a figure that `used` goes by: a live reading of a window that has not begun again since.
    static func read(_ a: AccountUsage, _ now: Date) -> CapacityRead? {
        guard a.limits.state == .live, let at = a.limits.at, let limits = a.limits.value else { return nil }
        func given(_ seconds: Double) -> Double? { limits.first { $0.durationSeconds == seconds && $0.isShared }.flatMap { $0.isCurrent(at: now) ? $0.usedPercent : nil }.map { min(100, max(0, $0)) } }
        let short = a.provider == .claude ? given(18000) : nil, week = given(604800)
        return short == nil && week == nil ? nil : .init(readUsed: short.map { $0 / 100 }, readAt: at, weekReadLeft: week.map { 100 - $0 })
    }

    private func capacityAccount(_ a: AccountUsage, _ samples: [WindowSample], _ job: JobSize?, _ offer: Double, _ now: Date) async throws -> Capacity.Account {
        var x = Capacity.Account(account: a.id, name: a.displayName.contains("@") ? nil : Text.safe(a.displayName, max: 60), offer: offer)
        x.size = WindowMath.size(samples, account: a.id)
        if let size = x.size, let job, offer > 0 { x.jobsFull = WindowMath.fit(full: size, share: 1, offer: offer, job: job) }
        else { x.why = offer > 0 ? .notEnoughRead : .noPrice }
        guard let limits = a.limits.value else { x.why = a.provider == .claude ? .noReading : .noWindow; return x }
        func window(_ seconds: Double) -> LimitWindow? { limits.first { $0.durationSeconds == seconds && $0.isShared } }
        let short = a.provider == .claude ? window(18000) : nil
        if let week = window(604800) {
            if let u = Self.used(week, a, now) { x.weekLeft = 100 - u; x.weekResetsAt = week.resetPassed(at: now) ? nil : week.resetsAt }
            if let short { x.weekPerWindow = try await ctx.db.atomically { try Self.weekRate(a.id, short.id, week.id, now, $0) } }
        }
        guard let short else { x.why = .noWindow; return x }
        guard let u = Self.used(short, a, now) else { x.why = a.limits.state == .lastKnown || short.readAt != nil ? .oldReading : .noReading; return x }
        let share = 1 - u / 100
        x.used = u / 100; x.resetsAt = short.resetPassed(at: now) ? nil : short.resetsAt
        if let size = x.size, offer > 0 {
            x.left = .init(middle: size.work * share / offer, low: size.low * share / offer, high: size.high * share / offer)
            if let job { x.jobsLeft = WindowMath.fit(full: size, share: share, offer: offer, job: job) }
        }
        return x
    }

    private static func weekRate(_ id: String, _ short: String, _ week: String, _ now: Date, _ db: isolated Database) throws -> Capacity.Range? {
        let from = now.addingTimeInterval(-14 * 86400)
        let weeks = Dictionary(try db.points("usage/\(id)/\(week)", from: from, to: now).map { ($0.at, $0.value) }, uniquingKeysWith: { _, b in b })
        var last: (Double, Double)?, shortRise = 0.0, weekRise = 0.0, rises = 0.0
        for p in try db.points("usage/\(id)/\(short)", from: from, to: now) {
            guard let s = p.value, let w = weeks[p.at] ?? nil else { last = nil; continue }
            if let (a, b) = last, s > a, w >= b { shortRise += s - a; weekRise += w - b; rises += 1 }
            last = (s, w)
        }
        guard shortRise >= 20 else { return nil }
        let middle = 100 * weekRise / shortRise, margin = max(middle * 0.1, 100 * 0.1 * rises / shortRise)
        return .init(middle: middle, low: max(0, middle - margin), high: middle + margin)
    }
}

extension Say {
    /// Sentences for a reader. Every figure and every missing one is in `data`. What is used is the provider's own figure with its age, how many fit goes by the estimate.
    static func capacity(_ c: Capacity, _ given: [String: CapacityRead] = [:]) -> String {
        func num(_ x: Double) -> String { !x.isFinite ? "?" : x < 10 && x != x.rounded() ? String(format: "%.1f", x) : "\(Int(min(max(x, -1e9), 1e9).rounded()))" }
        func about(_ r: Capacity.Range, _ unit: String = "") -> String { let (m, l, h) = (num(r.middle), num(r.low), num(r.high)); return "about \(m)\(unit)" + (l == m && h == m ? "" : " (\(l) to \(h)\(unit))") }
        func called(_ id: String) -> String { quote(c.accounts.first { $0.account == id }?.name ?? "\(c.provider.title) \((id.split(separator: "/").last ?? "").suffix(4))", max: 60) }
        func reason(_ w: Capacity.Why?) -> String {
            switch w { case .noWindow: "it has no 5-hour limit"; case .noReading: "its limits were not read yet"; case .oldReading, .readingPast: "its last reading is old"; case .noPrice: "a price is missing"; case .notEnoughRead, nil: "too few full windows were read so far" }
        }
        func job(_ j: JobSize) -> String { [quote(j.model, max: 60), j.effort.map { "effort \($0)" }, j.speed == "standard" ? nil : j.speed].compactMap { $0 }.joined(separator: ", ") }
        func share(_ r: Capacity.Range) -> String { r.high < 1 ? about(.init(middle: r.middle * 100, low: r.low * 100, high: r.high * 100), "%") + " of a 5-hour window" : about(r) + " 5-hour windows" }
        let one = c.kind == "agent" ? "sub-agent" : "chat"
        var out = [c.job.map { "\(c.provider.title), a typical \(one): \(job($0)), from \($0.count) \($0.count == 1 ? "run" : "runs")." } ?? "\(c.provider.title): too few \(one)s were read so far to know a typical one."]
        if let r = c.takes { out[0] += " \(c.jobs.map { n($0, one) } ?? "One") \((c.jobs ?? 1) == 1 ? "uses" : "use") \(share(r))." }
        for x in c.accounts {
            let g = given[x.account], when = read(g?.readAt ?? c.at, c.at)
            var t = called(x.account) + ": " + (x.used.map { "5 hours \(pct((g?.readUsed ?? $0) * 100))" + (g?.readUsed == nil ? "" : when) + (x.resetsAt.map { ", resets \(clock($0, now: c.at))" } ?? "") + ". " } ?? "")
            if let l = x.jobsLeft { t += "Room for \(about(l)) more in it" + (x.jobsFull.map { ", \(about($0)) in a full one" } ?? "") + "." } else { t += "How many fit is not known: \(reason(x.why ?? c.why))." }
            if let w = x.weekLeft { t += " Week \(Int((g?.weekReadLeft ?? w).rounded()))% left" + (g?.weekReadLeft == nil ? "" : when) + (x.weekResetsAt.map { ", resets \(clock($0, now: c.at))" } ?? "") + "." }
            out.append(t)
        }
        if c.accounts.isEmpty { out.append("No account of \(c.provider.title) is known.") }
        if let p = c.plan {
            for x in p.parts { out.append("\(n(x.jobs, one)) on \(called(x.account)), \(clock(x.from, now: c.at)) to \(clock(x.until, now: c.at)).") }
            out.append((p.notPlaced > 0 ? "\(p.notPlaced) of \(p.jobs) do not fit." : "All \(p.jobs) fit.") + (p.doneBy.map { " Done by \(clock($0, now: c.at))." } ?? ""))
        } else if let j = c.jobs { out.append("How to share \(j) is not known: \(reason(c.why)).") }
        for o in c.others.prefix(4) { guard let w = o.windows else { continue }; out.append("Also \(job(o.job)): \(share(w)) for \(c.jobs.map { n($0, one) } ?? "one").") }
        return fit(out, tokens: 400, more: "Use --json.")
    }
}
