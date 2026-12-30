import Foundation

// How high each limit of each account went, one row for each period of it. Written as readings arrive, so that a peak or a reset is kept
// when the readings themselves are thinned. A row is about 150 bytes, and an account makes a few a day.

/// One plan of an account, from the day it was first seen to the day another one was.
public struct PlanSpan: Codable, Sendable, Hashable { public var account: String, plan: String, from: Date, until: Date?
    public init(account: String, plan: String, from: Date, until: Date? = nil) { self.account = account; self.plan = plan; self.from = from; self.until = until } }
/// The answer to `MacAgentHelper limits --periods`: the periods of every Mac, each one once.
public struct LimitPeriodsPage: Codable, Sendable {
    public var periods: [LimitPeriod]            // newest first
    public var old: [LimitPeriod]?
    public var plans: [PlanSpan]
    public var macs: [FactCoverage.MacPart]      // whose readings are in it, and how new they are. `complete` false: that Mac has not said, or runs an older version
    public var since: Date?                      // the first reading there is. Nothing is known from before it
    /// Account ID: the owner's name for it. Never sent between Macs.
    public var names: [String: String]?
    public init(periods: [LimitPeriod] = [], plans: [PlanSpan] = [], macs: [FactCoverage.MacPart] = [], since: Date? = nil, names: [String: String]? = nil, old: [LimitPeriod]? = nil) { self.old = old; self.periods = periods; self.plans = plans; self.macs = macs; self.since = since; self.names = names }
}

public enum LimitLog {
    /// Codex figures found in chats from before anybody looked who was signed in. Two accounts can be in here, told apart only by their resets.
    public static let nobody = "codex/unknown"
    /// Providers work out a reset afresh each time, so the same one moves by moments.
    static let jitter = 600.0
    /// How far from its start and its end a period may be read and still count as read all the way through.
    static func near(_ length: Double) -> Double { min(6 * 3600, max(1800, length / 20)) }

    // Allow for rounded provider minutes, independently of how far the same end can move.
    static let startTolerance = 120.0
    static func validTime(_ t: Double) -> Bool { (0..<Date.distantFuture.timeIntervalSince1970).contains(t) }

    struct Reading { var at: Double, used: Double, resets: Double?, length: Double?, plan: String? = nil
        var start: Double? { if let resets, let length { resets - length } else { nil } }
        var isIdle: Bool { used == 0 && resets == nil }           // not started: a period begins with the first use

        /// An impossible end must not become the baseline for the next reading, even on first sight.
        func plausible(fallbackLength: Double? = nil) -> Bool {
            guard validTime(at), (0...100).contains(used) else { return false }
            let span = length ?? fallbackLength
            if let span, !(span > 0 && validTime(span)) { return false }
            guard let resets else { return true }
            guard validTime(resets), resets > at else { return false }
            return span.map { resets - $0 <= at + startTolerance } ?? true
        }
    }
    struct Row: Equatable {
        var began: Double, resets: Double?, length: Double?, first: Double, lastAt: Double, most: Double, last: Double
        var at80: Double?, at95: Double?, at100: Double?, full = 0.0, gap = 0.0, low: Double?, lowAt: Double?, plan: String?
        var end: Double? { resets ?? length.map { began + $0 } }
        init(_ r: Reading, began: Double?) {
            let b = min(r.at, began ?? r.start ?? r.at)
            self.began = b; resets = r.resets; length = r.length; first = r.at; lastAt = r.at; most = r.used; last = r.used; plan = r.plan
            // Found already high long after it began: when it passed the line is not known.
            if r.at - b <= near(r.length ?? 0), r.resets != nil || began != nil { cross(r, from: 0) }
        }
        /// A line is passed when it was seen below it before. `was`: the highest until then.
        mutating func cross(_ r: Reading, from was: Double) { func pass(_ line: Double, _ t: inout Double?) { if was < line, r.used >= line { t = t ?? r.at } }; pass(80, &at80); pass(95, &at95); pass(100, &at100) }
        mutating func adopt(_ r: Reading) {
            length = r.length ?? length; plan = r.plan ?? plan
            guard let x = r.resets else { return }
            if resets == nil, let s = r.start, s <= first + jitter { began = min(s, first) }; resets = x
        }
        mutating func add(_ r: Reading) {
            // Unused until now: it begins with the first use, however little its reset moved each time.
            if most <= 0, let s = r.start, abs(s - began) > 60 { began = min(s, r.at); first = r.at; lastAt = r.at; gap = 0 }
            gap = max(gap, r.at - lastAt); if last >= 100 { full += r.at - lastAt }
            cross(r, from: most); most = max(most, r.used); last = r.used; lastAt = r.at; low = nil; lowAt = nil; adopt(r)
        }
        /// One from earlier, which may have come from another Mac or an old chat. The longest gap stays: the readings around it are not here to
        /// compare with, and a period called incomplete by mistake says less than it could, never something wrong.
        mutating func addEarlier(_ r: Reading) {
            if r.at > lastAt { add(r); return }
            let soon = r.at - began <= near(length ?? 0) && resets != nil, first = first, most = most
            func pull(_ t: inout Double?, _ line: Double) {
                // The one that was first until now was above the line already, and this one is below it.
                guard r.used >= line else { if t == nil, most >= line, r.at < first { t = first }; return }
                if r.at <= first { t = soon ? r.at : nil } else if let x = t { t = min(x, r.at) } else if most < line { t = r.at }
            }
            if r.at < first { gap = max(gap, first - r.at) }          // nobody read it in between, as far as is known
            pull(&at80, 80); pull(&at95, 95); let was = at100; pull(&at100, 100); if let was, let now = at100 { full += max(0, was - now) }; self.most = max(most, r.used); self.first = min(first, r.at); if resets == nil { adopt(r) }
        }
        func matches(_ r: Reading) -> Bool { if let x = resets, let y = r.resets { abs(x - y) <= jitter } else { true } }
        func isComplete(_ now: Double) -> Bool {
            guard let resets, resets <= now, let length else { return false }
            return first - began <= near(length) && (resets - lastAt <= near(length) || last >= 100) && gap <= length / 4
        }
    }
    enum Step: Equatable { case nothing, keep(Row), next(closed: Row?, new: Row?), earlier }

    /// What one more reading makes of the newest period.
    static func step(_ old: Row?, _ r: Reading) -> Step {
        guard var p = old else { return r.isIdle ? .nothing : .next(closed: nil, new: Row(r, began: nil)) }
        if r.at <= p.lastAt { return .earlier }
        if let end = p.end, r.at >= end {
            // The provider still gives the period that has just ended.
            if let x = r.resets, abs(x - end) <= jitter {
                // Unless it was put off a little, and more is used of it.
                guard x > r.at, r.used >= p.last else { return .nothing }; p.add(r); return .keep(p)
            }
            return r.isIdle ? .nothing : .next(closed: nil, new: Row(r, began: r.start.map { max($0, end) }))
        }
        // It had no reset time, and what is read now began after it was read last.
        if p.resets == nil, let s = r.start, s > p.lastAt + 60, p.most > 0 { return .next(closed: nil, new: Row(r, began: nil)) }
        let fell = p.last - r.used >= 5 && (r.used <= p.last * 0.7 || p.plan != nil && r.plan != nil && p.plan != r.plan)
        if !p.matches(r) {
            // Nothing was used yet, so it has not begun, and its reset moves along with the clock.
            if p.most <= 0 { return .next(closed: p, new: Row(r, began: nil)) }
            // It was reset early: less is used, or the new period began after the last look.
            if fell || (r.start ?? 0) > p.lastAt { let at = min(r.at, max(p.lastAt, r.start ?? r.at)); p.resets = at; p.low = nil; p.lowAt = nil; return .next(closed: p, new: Row(r, began: at)) }
            p.add(r); return .keep(p)          // the same period, with another end
        }
        guard fell else { p.add(r); return .keep(p) }
        // Less is used and the reset is the same. One such reading can be a mistake, or old figures from another Mac. A second one, or another plan, makes it a reset.
        let changed = p.plan != nil && r.plan != nil && p.plan != r.plan
        if let low = p.lowAt, r.at < low + 60 { return .nothing }          // the same odd reading, from another Mac
        guard let at = p.lowAt ?? (changed ? r.at : nil) else { p.low = r.used; p.lowAt = r.at; return .keep(p) }
        let was = p.low ?? r.used; p.resets = at; p.low = nil; p.lowAt = nil
        if r.isIdle { return .next(closed: p, new: nil) }
        var new = Row(Reading(at: at, used: min(was, r.used), resets: r.resets, length: r.length, plan: r.plan), began: at); if r.at > at { new.add(r) }
        return .next(closed: p, new: new)
    }

    // MARK: Saving
    private static let schema = [
        // `mac` is empty for what this Mac put together from every reading that reached it. The others are what another Mac says of its own.
        "CREATE TABLE IF NOT EXISTS limit_period(account TEXT NOT NULL, window TEXT NOT NULL, began REAL NOT NULL, resets REAL, length REAL, first_at REAL NOT NULL, last_at REAL NOT NULL, most REAL NOT NULL, last REAL NOT NULL, at80 REAL, at95 REAL, at100 REAL, full REAL NOT NULL, gap REAL NOT NULL, low REAL, low_at REAL, plan TEXT)",
        "CREATE INDEX IF NOT EXISTS limit_period_i ON limit_period(account,window,began)",
        "CREATE TABLE IF NOT EXISTS limit_plan(account TEXT NOT NULL, plan TEXT NOT NULL, since REAL NOT NULL, PRIMARY KEY(account,since)) WITHOUT ROWID",
        // What other Macs said of theirs, so one that is away is still in the answer.
        "CREATE TABLE IF NOT EXISTS limit_far(mac TEXT PRIMARY KEY, at REAL NOT NULL, weeks REAL NOT NULL, body TEXT NOT NULL) WITHOUT ROWID",
        // Codex's own figures after a turn, when they differ from the ones before. `done`: 0 not looked at, 1 proved to be an account's, 2 nobody can say whose.
        "CREATE TABLE IF NOT EXISTS limit_codex(folder TEXT NOT NULL, name TEXT NOT NULL, at REAL NOT NULL, used1 REAL, minutes1 INTEGER, resets1 INTEGER, used2 REAL, minutes2 INTEGER, resets2 INTEGER, title TEXT, done INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(folder,name,at)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS limit_codex_new ON limit_codex(at) WHERE done=0",
        LimitReset.schema,
        // What each Mac was, from one change to the next.
        "CREATE TABLE IF NOT EXISTS limit_mac(mac TEXT NOT NULL, since REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(mac,since)) WITHOUT ROWID",
    ]
    /// The first time, periods are made from the readings there are. They have no reset times, so none of those counts as read all the way through.
    public static func prepare(_ db: isolated Database) throws {
        for s in schema { try db.run(s) }; try LimitFacts.prepare(db); try LimitReset.prepareLog(db); try fillOnce(db); try checkGapsOnce(db)
    }
    /// Periods saved until 27 December 2026 could leave out the gap after a reading that was filled in later. Every reading is a sample too, so the
    /// samples say how long nobody looked. Where they do not show that a period was read all the way through, it no longer counts as that.
    private static func checkGapsOnce(_ db: isolated Database) throws {
        guard try db.get("limits.gaps") == nil else { return }
        for f in try db.run("SELECT rowid id,* FROM limit_period WHERE length IS NOT NULL") {
            guard let id = f["id"], let account = f["account"]?.string, let window = f["window"]?.string, let length = f["length"]?.double else { continue }
            var p = row(f), last = p.first, gap = 0.0; let read = try db.points("usage/\(account)/\(window)", from: Date(timeIntervalSince1970: p.first), to: Date(timeIntervalSince1970: p.lastAt)).filter { $0.value != nil }
            for t in read.map(\.at.timeIntervalSince1970) + [p.lastAt] { gap = max(gap, t - last); last = t }
            if gap > length / 4 { gap = max(gap, p.gap) }; if gap != p.gap { p.gap = gap; try update(p, id, db) }
        }
        // What other Macs said has the same fault. They say it again when they are asked next.
        for (mac, f) in try far(db) { var page = f.page
            for i in page.periods.indices where page.periods[i].complete { page.periods[i].complete = false; if page.periods[i].most ?? 0 < 100 { page.periods[i].hoursFull = nil } }
            try keep(far: mac, page, weeks: f.weeks, at: f.at, db) }
        try db.set("limits.gaps", "1")
    }
    private static func fillOnce(_ db: isolated Database) throws {
        guard try db.get("limits.filled") == nil else { return }
        for name in try db.seriesNames(prefix: "usage/") {
            let p = name.split(separator: "/", omittingEmptySubsequences: false); guard p.count >= 4 else { continue }
            let account = "\(p[1])/\(p[2])", window = p[3...].joined(separator: "/"); var row: Row?, closed: [Row] = []
            for x in try db.points(name, from: .distantPast) { guard let v = x.value, (0...100).contains(v), validTime(x.at.timeIntervalSince1970) else { continue }
                switch step(row, Reading(at: x.at.timeIntervalSince1970, used: v, resets: nil, length: length(of: window))) {
                case .keep(let r): row = r
                case .next(let c, nil): row = c ?? row
                case .next(let c, let n): if let old = c ?? row, old.most > 0 { closed.append(old) }; row = n
                case .nothing, .earlier: break
                } }
            for r in closed + (row.map { [$0] } ?? []) { try insert(r, account, window, db) }
        }
        try db.set("limits.filled", "1")
    }
    /// The length a window's own name gives it.
    static func length(of window: String) -> Double? {
        let first = window.prefix { $0 != "-" }
        if first == "5h" { return 18_000 }
        if first == "week" { return 604_800 }
        guard let unit = ["m": 60.0, "h": 3600, "d": 86400][first.suffix(1)], let n = Double(first.dropLast()), n > 0 else { return nil }; return n * unit
    }
    private static func value(_ x: Double?) -> Database.Value { x.map { .real($0) } ?? .null }
    private static func values(_ r: Row) -> [Database.Value] { [.real(r.began), value(r.resets), value(r.length), .real(r.first), .real(r.lastAt), .real(r.most), .real(r.last), value(r.at80), value(r.at95), value(r.at100), .real(r.full), .real(r.gap), value(r.low), value(r.lowAt), r.plan.map { .text($0) } ?? .null] }
    private static func insert(_ r: Row, _ account: String, _ window: String, _ db: isolated Database) throws {
        try db.run("INSERT INTO limit_period(began,resets,length,first_at,last_at,most,last,at80,at95,at100,full,gap,low,low_at,plan,account,window) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", values(r) + [.text(account), .text(window)])
    }
    private static func update(_ r: Row, _ id: Database.Value, _ db: isolated Database) throws {
        try db.run("UPDATE limit_period SET began=?,resets=?,length=?,first_at=?,last_at=?,most=?,last=?,at80=?,at95=?,at100=?,full=?,gap=?,low=?,low_at=?,plan=? WHERE rowid=?", values(r) + [id])
    }
    static func row(_ r: [String: Database.Value]) -> Row {
        func d(_ k: String) -> Double? { r[k]?.double }
        var x = Row(Reading(at: d("first_at") ?? 0, used: 0, resets: d("resets"), length: d("length")), began: d("began"))
        x.began = d("began") ?? 0; x.lastAt = d("last_at") ?? 0; x.most = d("most") ?? 0; x.last = d("last") ?? 0; x.at80 = d("at80"); x.at95 = d("at95"); x.at100 = d("at100"); x.full = d("full") ?? 0; x.gap = d("gap") ?? 0; x.low = d("low"); x.lowAt = d("low_at"); x.plan = r["plan"]?.string; return x
    }

    /// One answer about an account's limits. Give only what was really read at `at`. The same answer again, or from a second Mac, changes nothing.
    /// `own`: read on this Mac, with its own sign-in. Otherwise another Mac read it.
    public static func note(_ account: String, _ windows: [LimitWindow], at: Date, plan: String? = nil, own: Bool = false, _ db: isolated Database) throws {
        let plan = plan.flatMap { $0.isEmpty || $0.contains("@") ? nil : Text.safe($0, max: 40) }, t = at.timeIntervalSince1970
        guard validTime(t) else { return }
        if let plan, let last = try db.run("SELECT plan,since FROM limit_plan WHERE account=? ORDER BY since DESC LIMIT 1", [.text(account)]).first {
            if last["plan"]?.string != plan, last["since"]?.double ?? 0 < t { try db.run("INSERT OR REPLACE INTO limit_plan VALUES(?,?,?)", [.text(account), .text(plan), .real(t)]) }
        } else if let plan { try db.run("INSERT INTO limit_plan VALUES(?,?,?)", [.text(account), .text(plan), .real(t)]) }
        for w in windows {
            guard let r = reading(w, t, plan) else { continue }
            let found = try db.run("SELECT rowid id,* FROM limit_period WHERE account=? AND window=? ORDER BY began DESC LIMIT 1", [.text(account), .text(w.id)]).first
            let old = found.map(row)
            if r.length == nil, let old, !r.plausible(fallbackLength: old.length) { continue }
            if let old { try LimitReset.note(account, w.id, r, after: old, own: own, db) }
            switch step(old, r) {
            case .nothing: break
            case .keep(let p): try update(p, found!["id"]!, db)
            case .next(let closed, let new):
                if let closed, let id = found?["id"] { if closed.most <= 0, new != nil { try db.run("DELETE FROM limit_period WHERE rowid=?", [id]) } else { try update(closed, id, db) } }
                if let new { try insert(new, account, w.id, db) }
            case .earlier: try earlier(account, w.id, r, db)
            }
            // The reset that goes with the readings, written when it moves. Before the first use it moves with the clock and says nothing.
            if let x = r.resets, r.used > 0 {
                let s = "resets/\(account)/\(w.id)", last = try db.run("SELECT at,value FROM sample WHERE series=? ORDER BY at DESC,rowid DESC LIMIT 1", [.text(s)]).first
                if last?["at"]?.double ?? 0 < r.at, last?["value"]?.double.map({ abs($0 - x) > 60 }) ?? true { try db.record(s, x, at: w.readAt ?? at, src: "limits") }
            }
        }
    }
    static func reading(_ w: LimitWindow, _ t: Double, _ plan: String? = nil) -> Reading? {
        guard let used = w.usedPercent, validTime(t) else { return nil }
        let at = w.readAt?.timeIntervalSince1970 ?? t, named = length(of: w.id)
        guard at <= t else { return nil }
        if let named, let given = w.durationSeconds, abs(named - given) > startTolerance { return nil }
        let r = Reading(at: at, used: used, resets: w.resetsAt?.timeIntervalSince1970, length: w.durationSeconds ?? named, plan: plan)
        return r.plausible() ? r : nil
    }
    /// Figures from the past, proved to be this account's, or `nobody`'s.
    public static func fill(_ account: String, _ windows: [LimitWindow], at: Date, _ db: isolated Database) throws {
        for w in windows { if let r = reading(w, at.timeIntervalSince1970) { try earlier(account, w.id, r, db) } }
    }
    private static func earlier(_ account: String, _ window: String, _ r: Reading, _ db: isolated Database) throws {
        let who: [Database.Value] = [.text(account), .text(window)]
        let near = account == nobody
            ? try db.run("SELECT rowid id,* FROM limit_period WHERE account=? AND window=? AND abs(resets-?)<=120 LIMIT 1", who + [value(r.resets)])
            : try db.run("SELECT rowid id,* FROM limit_period WHERE account=? AND window=? AND began<=? ORDER BY began DESC LIMIT 3", who + [.real(r.at + jitter)])
        // The one that ends when the reading says, which need not be the newest: another Mac's last word on a period can come after its reset.
        let its = near.first { f in if let x = r.resets, let y = f["resets"]?.double { abs(x - y) <= jitter } else { false } }
        if let f = its ?? near.first, let id = f["id"] {
            let old = row(f)
            if r.length == nil, !r.plausible(fallbackLength: old.length) { return }
            if old.matches(r), r.at <= (old.resets ?? old.lastAt) { var p = old; p.addEarlier(r); if p != old { try update(p, id, db) }; return }
        }
        guard let resets = r.resets, let start = r.start, r.used > 0, start <= r.at, r.at < resets else { return }
        // Only where nothing is known yet, so one stretch of time never has two periods.
        guard try account == nobody || db.run("SELECT 1 x FROM limit_period WHERE account=? AND window=? AND began<? AND coalesce(resets,last_at)>? LIMIT 1", who + [.real(resets - jitter), .real(start + jitter)]).isEmpty else { return }
        try insert(Row(r, began: nil), account, window, db)
    }

    // MARK: Codex's own figures
    public struct Figure: Sendable { public var used: Double?, minutes: Int?, resets: Int?; public init(used: Double?, minutes: Int?, resets: Int?) { self.used = used; self.minutes = minutes; self.resets = resets } }
    /// Kept only when it differs from the one before it in the same settings folder. Percentages, lengths and resets only.
    public static func codex(folder: String, name: String, at: Double, title: String?, _ a: Figure?, _ b: Figure?, _ db: isolated Database) throws {
        func n(_ i: Int?) -> Database.Value { i.map { .int(Int64($0)) } ?? .null }
        let new: [Database.Value] = [value(a?.used), n(a?.minutes), n(a?.resets), value(b?.used), n(b?.minutes), n(b?.resets)], keys = ["used1", "minutes1", "resets1", "used2", "minutes2", "resets2"]
        if let last = try db.run("SELECT * FROM limit_codex WHERE folder=? AND name=? AND at<=? ORDER BY at DESC LIMIT 1", [.text(folder), .text(name), .real(at)]).first,
           zip(keys, new).allSatisfy({ k, v in let x = last[k]?.double, y = v.double; return x == y || k.hasPrefix("resets") && x != nil && y != nil && abs(x! - y!) <= 60 }) { return }
        try db.run("INSERT INTO limit_codex(folder,name,at,used1,minutes1,resets1,used2,minutes2,resets2,title) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT DO NOTHING", [.text(folder), .text(name), .real(at)] + new + [title.map { .text($0) } ?? .null])
    }

    // MARK: Reading
    /// The periods that ended after `from` or go on now, as this Mac put them together.
    public static func periods(from: Date, now: Date = Date(), _ db: isolated Database) throws -> [LimitPeriod] {
        try db.run("SELECT * FROM limit_period WHERE coalesce(resets,last_at)>=? AND most>=0 ORDER BY began DESC", [.real(from.timeIntervalSince1970)]).compactMap { r in
            guard let account = r["account"]?.string, let window = r["window"]?.string else { return nil }
            return period(row(r), account, window, now)
        }
    }

    static func period(_ p: Row, _ account: String, _ window: String, _ now: Date, source: String? = nil) -> LimitPeriod {
        let t = now.timeIntervalSince1970, whole = (source != nil || account != nobody) && p.isComplete(t)
        func date(_ x: Double?) -> Date? { x.map { Date(timeIntervalSince1970: $0) } }
        var out = LimitPeriod(account: account, window: window, from: date(p.began)!, resetsAt: date(p.resets), complete: whole)
        out.most = p.most; out.last = p.last; out.lastAt = date(p.lastAt); out.first80 = date(p.at80); out.first95 = date(p.at95); out.first100 = date(p.at100)
        // Once full it stays so until the reset.
        let rest = p.last >= 100 ? p.resets.map { $0 <= t ? max(0, $0 - p.lastAt) : 0 } ?? 0 : 0
        out.hoursFull = p.most >= 100 ? (p.full + rest) / 3600 : whole ? 0 : nil; out.source = source; return out
    }
    /// Whether a new period of this limit began in this time, after one that was used.
    public static func restarted(_ account: String, _ window: String, after: Date, to: Date, _ db: isolated Database) throws -> Bool {
        guard try !db.run("SELECT 1 x FROM sqlite_master WHERE name='limit_period'").isEmpty else { return false }
        return try !db.run("SELECT 1 x FROM limit_period p WHERE account=?1 AND window=?2 AND began>?3 AND began<=?4 AND EXISTS(SELECT 1 FROM limit_period o WHERE o.account=?1 AND o.window=?2 AND o.began<p.began AND o.most>0 AND o.last_at>=?3) LIMIT 1", [.text(account), .text(window), .real(after.timeIntervalSince1970), .real(to.timeIntervalSince1970)]).isEmpty
    }
    public static func plans(_ db: isolated Database) throws -> [PlanSpan] {
        var out: [PlanSpan] = []
        for r in try db.run("SELECT * FROM limit_plan ORDER BY account,since") { guard let a = r["account"]?.string, let p = r["plan"]?.string, let t = r["since"]?.double else { continue }
            let at = Date(timeIntervalSince1970: t); if let l = out.last, l.account == a { out[out.count - 1].until = at }; out.append(PlanSpan(account: a, plan: p, from: at)) }
        return out
    }
    /// One account read by several Macs has one allowance. The same period from each is made one: the highest figure, the first time a line was passed, never a sum.
    public static func merged(_ all: [LimitPeriod]) -> [LimitPeriod] {
        var out: [LimitPeriod] = []
        for (_, list) in Dictionary(grouping: all.filter { $0.source == nil }, by: { $0.account + "/" + $0.window }) {
            var rows: [LimitPeriod] = []; let account = list[0].account
            for p in list.sorted(by: { $0.from < $1.from }) {
                if let i = rows.lastIndex(where: { same($0, p) }) { rows[i] = join(rows[i], p); continue }
                // Another Mac saw the next one begin before this one was to end, so it was reset early and nobody read it until then.
                if account != nobody, let i = rows.indices.last, let end = rows[i].resetsAt, p.from.addingTimeInterval(jitter) < end, p.from >= rows[i].lastAt ?? rows[i].from { rows[i].resetsAt = p.from; rows[i].complete = false }
                rows.append(p)
            }
            out += rows
        }
        return out.sorted { ($0.from, $1.id) > ($1.from, $0.id) }
    }
    private static func same(_ a: LimitPeriod, _ b: LimitPeriod) -> Bool {
        if a.account == nobody, let x = a.resetsAt, let y = b.resetsAt { return abs(x.timeIntervalSince(y)) <= 120 }
        if let x = a.resetsAt, let y = b.resetsAt, abs(x.timeIntervalSince(y)) <= jitter { return abs(a.from.timeIntervalSince(b.from)) <= max(jitter, y.timeIntervalSince(b.from) / 2) }
        if let x = a.resetsAt, let y = b.resetsAt, abs(x.timeIntervalSince(y)) > jitter, let last = (a.from <= b.from ? a : b).lastAt, last < max(a.from, b.from) { return false }
        // One Mac saw only a part of it, or no reset time.
        let ea = a.resetsAt ?? a.lastAt ?? a.from, eb = b.resetsAt ?? b.lastAt ?? b.from, both = min(ea, eb).timeIntervalSince(max(a.from, b.from)), short = min(ea.timeIntervalSince(a.from), eb.timeIntervalSince(b.from))
        return both > 0 && both >= short / 2 || short <= 0 && both >= 0
    }
    private static func join(_ a: LimitPeriod, _ b: LimitPeriod) -> LimitPeriod {
        // The one that was read all the way through knows best where it began and ended, then the one read last.
        let lead = (a.complete ? 1 : 0, a.resetsAt == nil ? 0 : 1, a.lastAt ?? a.from) >= (b.complete ? 1 : 0, b.resetsAt == nil ? 0 : 1, b.lastAt ?? b.from) ? a : b, late = (a.lastAt ?? .distantPast) >= (b.lastAt ?? .distantPast) ? a : b
        func first(_ k: KeyPath<LimitPeriod, Date?>) -> Date? { [a[keyPath: k], b[keyPath: k]].compactMap { $0 }.min() }
        func most(_ k: KeyPath<LimitPeriod, Double?>) -> Double? { [a[keyPath: k], b[keyPath: k]].compactMap { $0 }.max() }
        var m = lead; m.most = most(\.most); m.last = late.last; m.lastAt = late.lastAt; m.first80 = first(\.first80); m.first95 = first(\.first95); m.first100 = first(\.first100); m.hoursFull = most(\.hoursFull); return m
    }
    public static func keep(far mac: String, _ page: LimitPeriodsPage, weeks: Double, at: Date, _ db: isolated Database) throws {
        try db.run("INSERT OR REPLACE INTO limit_far VALUES(?,?,?,?)", [.text(mac), .real(at.timeIntervalSince1970), .real(weeks), .text(String(decoding: Wire.encoder().encode(page), as: UTF8.self))])
    }
    public static func far(_ db: isolated Database) throws -> [String: (at: Date, weeks: Double, page: LimitPeriodsPage)] {
        var out: [String: (Date, Double, LimitPeriodsPage)] = [:]
        for r in try db.run("SELECT * FROM limit_far") { if let m = r["mac"]?.string, let t = r["at"]?.double, let b = r["body"]?.string, let p = try? Wire.decoder().decode(LimitPeriodsPage.self, from: Data(b.utf8)) { out[m] = (Date(timeIntervalSince1970: t), r["weeks"]?.double ?? 0, p) } }
        return out
    }

    // MARK: What a Mac was
    /// A row only when something changed. `from` in the given one is not used.
    public static func note(_ spec: MacSpec, at: Date, _ db: isolated Database) throws {
        guard spec.modelCode != nil || spec.chip != nil || spec.os != nil else { return }
        let last = try specs(spec.mac, db).last; var new = spec; new.from = last?.from ?? at; new.until = nil
        // What was not read this time has not changed.
        if let l = last { new.modelCode = new.modelCode ?? l.modelCode; new.chip = new.chip ?? l.chip; new.cores = new.cores ?? l.cores; new.memoryBytes = new.memoryBytes ?? l.memoryBytes; new.os = new.os ?? l.os; if new == l { return } }
        // The first time something could be read at all is no change of the Mac.
        let grew = last.map { l in (l.modelCode == nil || l.modelCode == new.modelCode) && (l.chip == nil || l.chip == new.chip) && (l.cores == nil || l.cores == new.cores) && (l.memoryBytes == nil || l.memoryBytes == new.memoryBytes) && (l.os == nil || l.os == new.os) } ?? false
        if !grew { new.from = at }
        try db.run("INSERT OR REPLACE INTO limit_mac VALUES(?,?,?)", [.text(new.mac), .real(new.from.timeIntervalSince1970), .text(String(decoding: Wire.encoder().encode(new), as: UTF8.self))])
    }
    /// Oldest first, each until the next.
    public static func specs(_ mac: String? = nil, _ db: isolated Database) throws -> [MacSpec] {
        var out: [MacSpec] = []
        for r in try db.run("SELECT * FROM limit_mac \(mac == nil ? "" : "WHERE mac=?") ORDER BY mac,since", mac.map { [.text($0)] } ?? []) {
            guard let b = r["body"]?.string, let t = r["since"]?.double, var s = try? Wire.decoder().decode(MacSpec.self, from: Data(b.utf8)) else { continue }
            s.from = Date(timeIntervalSince1970: t); if let l = out.last, l.mac == s.mac { out[out.count - 1].until = s.from }; out.append(s)
        }
        return out
    }
}
