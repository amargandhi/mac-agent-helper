import Foundation

// Facts that cannot be worked out later: when work stopped at a limit and when it went on, what the other accounts had left at that moment
// and how old each of those readings was, resets the provider gave that expire, and why a Mac had no room for one more agent.
// Codes and values only. nil always means "not known", never zero.

/// What one limit of one account had left at a moment, by the last reading before it. An old reading is never proof of room: its age goes with it.
public struct LimitLeft: Codable, Sendable, Hashable {
    /// `reading`: `left` is what the last reading said. `reset_since`: the limit was reset after that reading, so what was left is not known.
    public enum State: String, Codable, Sendable { case reading, resetSince = "reset_since", unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var account: String, window: String, left: Double?, readAt: Date, ageSeconds: Double, state: State
    public init(account: String, window: String, left: Double?, readAt: Date, ageSeconds: Double, state: State) { self.account = account; self.window = window; self.left = left; self.readAt = readAt; self.ageSeconds = ageSeconds; self.state = state }
}
/// One chat that a limit stopped, as its own record says.
public struct LimitStop: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(mac)/\(run)/\(Int(at.timeIntervalSince1970))" }
    public var mac: String, run: String, at: Date
    public var source: String                           // `chat_record`: the tool's own line in the chat
    public var seenAt: Date                             // when this app found it. Long after `at` for a chat from before
    public var account: String?                         // nil: whose limit it was is not known
    public var window: String?, used: Double?, usedAt: Date?, resetsAt: Date?   // the limit that readings within 30 minutes show as full. nil: they show none
    public var wentOnAt: Date?                          // the first answer in this chat after it
    public var accountWentOnAt: Date?                   // the first answer on this account more than 5 minutes after it. One sooner may have been asked for before
    public var others: [LimitLeft]                      // every other account that was read in the 14 days before
    public init(mac: String, run: String, at: Date, seenAt: Date, source: String = "chat_record", account: String? = nil, others: [LimitLeft] = []) { self.mac = mac; self.run = run; self.at = at; self.seenAt = seenAt; self.source = source; self.account = account; self.others = others }
}
/// The stops of one account that belong together: its work stopped at the first, and went on at `wentOnAt`.
public struct LimitPause: Codable, Sendable, Hashable, Identifiable {
    public var id: String { stops.first ?? "" }
    public var account: String?, window: String?, from: Date, lastStopAt: Date, wentOnAt: Date?, resetsAt: Date?
    public var chats: Int, stops: [String], others: [LimitLeft]    // ids of `LimitStop`; what the others had left at the first one
}
/// A period of a limit that is over: what was used, and what expired unused. Used up is the good end.
public struct LimitEnd: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(account)/\(window)/\(Int(endedAt.timeIntervalSince1970))" }
    public var account: String, window: String, from: Date, endedAt: Date
    public var used: Double?                            // the highest reading. With `coverage` part it is the least that was used
    public var unused: Double?                          // what expired. nil unless it was read all the way through, or was used up
    public var unusedAtMost: Double?
    public enum Coverage: String, Codable, Sendable { case whole, part, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var coverage: Coverage, usedUpAt: Date?
    public var lastReadAt: Date?, unreadSeconds: Double?           // from the last reading to the end
    public var source: String                           // `provider_reading`, or `chat_reading` for Codex figures in chats of an account that is not known
}
/// A reset the provider gave that can be used once, until it expires.
public struct LimitCredit: Codable, Sendable, Hashable, Identifiable {
    public var id: String, account: String, grantedAt: Date?, expiresAt: Date?
    /// `available`, `redeeming` and `redeemed` are the provider's words. `expired`: it was still available when last seen, and its time has passed.
    /// `gone`: no longer listed before its time, so it was used or taken back. `unknown`: the provider said something else.
    public var state: String, firstSeenAt: Date, lastSeenAt: Date, source: String
    public init(id: String, account: String, grantedAt: Date?, expiresAt: Date?, state: String, firstSeenAt: Date, lastSeenAt: Date, source: String) { self.id = id; self.account = account; self.grantedAt = grantedAt; self.expiresAt = expiresAt; self.state = state; self.firstSeenAt = firstSeenAt; self.lastSeenAt = lastSeenAt; self.source = source }
}
/// How many such resets an account has, as last said. An account that is not here never said: unknown, not none.
public struct LimitCredits: Codable, Sendable, Hashable { public var account: String, available: Int, readAt: Date
    public init(account: String, available: Int, readAt: Date) { self.account = account; self.available = available; self.readAt = readAt } }
/// What a Mac answered to "is there room for one more agent", from one change to the next. Time between two spans was not looked at.
public struct RoomSpan: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(mac)/\(Int(from.timeIntervalSince1970))" }
    public var mac: String, from: Date, until: Date, answer: Room.Answer
    public var why: [String]                            // worst first: memory, swap, heat, processor, simulator, battery, power, disk, limits, disk_space, offline, no_reading
    public init(mac: String, from: Date, until: Date, answer: Room.Answer, why: [String]) { self.mac = mac; self.from = from; self.until = until; self.answer = answer; self.why = why }
}
/// The answer to `MacAgentHelper limits --facts`. Newest first in every list.
public struct LimitFactsPage: Codable, Sendable {
    public var pauses: [LimitPause] = [], stops: [LimitStop] = [], ends: [LimitEnd] = [], credits: [LimitCredit] = [], creditCounts: [LimitCredits] = [], room: [RoomSpan] = []
    public var macs: [FactCoverage.MacPart] = []        // `complete` false: that Mac has not said, or runs an older version
    public var roomSince: [String: Date] = [:]          // Mac: the first room span it has. Nothing is known from before it
    public var names: [String: String]?                 // account ID: the owner's name for it. Never sent between Macs
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); func list<T: Decodable>(_ k: CodingKeys) throws -> [T] { try c.decodeIfPresent([T].self, forKey: k) ?? [] }
        pauses = try list(.pauses); stops = try list(.stops); ends = try list(.ends); credits = try list(.credits); creditCounts = try list(.creditCounts); room = try list(.room); macs = try list(.macs)
        roomSince = try c.decodeIfPresent([String: Date].self, forKey: .roomSince) ?? [:]; names = try c.decodeIfPresent([String: String].self, forKey: .names)
    }
}

public enum LimitFacts {
    static let around = 1800.0, old = 14 * 86400.0, same = 600.0
    /// An answer up to this long after a stop had been asked for before it, and does not say that the account went on.
    public static let asked = 300.0
    /// A look at the room more than this after the one before it does not join them: nobody knows what was in between.
    public static let gap = 180.0
    private static let schema = [
        // `account`, `window` and the rest are filled in when they become known. `readings`: every account's last reading at that moment, taken once and never changed.
        "CREATE TABLE IF NOT EXISTS limit_stop(run TEXT NOT NULL, at REAL NOT NULL, seen REAL NOT NULL, source TEXT NOT NULL, account TEXT, window TEXT, used REAL, used_at REAL, resets REAL, went_on REAL, account_on REAL, readings TEXT NOT NULL, PRIMARY KEY(run,at)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS limit_stop_at ON limit_stop(at)", "CREATE INDEX IF NOT EXISTS limit_stop_open ON limit_stop(account) WHERE account_on IS NULL",
        "CREATE TABLE IF NOT EXISTS limit_credit(account TEXT NOT NULL, id TEXT NOT NULL, granted REAL, expires REAL, state TEXT NOT NULL, first REAL NOT NULL, last REAL NOT NULL, source TEXT NOT NULL, PRIMARY KEY(account,id)) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS limit_credits(account TEXT PRIMARY KEY, available INTEGER NOT NULL, at REAL NOT NULL) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS room_span(began REAL PRIMARY KEY, last REAL NOT NULL, answer TEXT NOT NULL, why TEXT NOT NULL)",
        // What other Macs said of theirs, so one that is away is still in the answer.
        "CREATE TABLE IF NOT EXISTS limit_fact_far(mac TEXT PRIMARY KEY, at REAL NOT NULL, weeks REAL NOT NULL, body TEXT NOT NULL) WITHOUT ROWID",
    ]
    public static func prepare(_ db: isolated Database) throws { for s in schema { try db.run(s) } }

    private static func date(_ x: Double?) -> Date? { x.map { Date(timeIntervalSince1970: $0) } }
    private static func value(_ x: Double?) -> Database.Value { x.map { .real($0) } ?? .null }
    private static func value(_ s: String?) -> Database.Value { s.map { .text($0) } ?? .null }

    // MARK: Stops
    /// One stop of a run of this Mac. Told again, only what was not known before is added. `wentOn`: the first answer in the chat after it.
    public static func stop(run: String, at: Double, wentOn: Double?, account: String?, now: Double, _ db: isolated Database) throws {
        let key: [Database.Value] = [.text(run), .real(at)], had = try db.run("SELECT * FROM limit_stop WHERE run=? AND at=?", key).first
        if had == nil {
            let body = String(decoding: try Wire.encoder().encode(try readings(at: at, db)), as: UTF8.self)
            try db.run("INSERT INTO limit_stop(run,at,seen,source,account,went_on,readings) VALUES(?,?,?,?,?,?,?)", key + [.real(now), .text("chat_record"), value(account), value(wentOn), .text(body)])
        } else {
            if had?["went_on"]?.double == nil, let wentOn { try db.run("UPDATE limit_stop SET went_on=? WHERE run=? AND at=?", [.real(wentOn)] + key) }
            // Whose chat it was can be found out later, or turn out to be another's.
            if let account, had?["account"]?.string != account { try db.run("UPDATE limit_stop SET account=?,window=NULL,used=NULL,used_at=NULL,resets=NULL,account_on=NULL WHERE run=? AND at=?", [.text(account)] + key) }
        }
        guard let account = account ?? had?["account"]?.string, try db.run("SELECT window FROM limit_stop WHERE run=? AND at=?", key).first?["window"]?.string == nil, let w = try full(account, at: at, db) else { return }
        try db.run("UPDATE limit_stop SET window=?,used=?,used_at=?,resets=? WHERE run=? AND at=?", [.text(w.window), .real(w.used), .real(w.at), value(w.resets)] + key)
    }
    /// When the account's work went on, for its stops that have none yet. `first`: the first answer on it after a time, given the stop and that time. The latest stop comes first.
    public static func wentOn(_ account: String, _ db: isolated Database, first: (Double, Double, isolated Database) throws -> Double?) throws {
        for r in try db.run("SELECT DISTINCT at FROM limit_stop WHERE account=? AND account_on IS NULL ORDER BY at DESC", [.text(account)]) {
            if let at = r["at"]?.double, let on = try first(at, at + asked, db) { try db.run("UPDATE limit_stop SET account_on=? WHERE account=? AND at=? AND account_on IS NULL", [.real(on), .text(account), .real(at)]) }
        }
    }
    public static func hasOpenStop(_ account: String, _ db: isolated Database) throws -> Bool { try !db.run("SELECT 1 x FROM limit_stop WHERE account=? AND account_on IS NULL LIMIT 1", [.text(account)]).isEmpty }

    /// The limit that was full around then. With two, work waits for the one that is reset last.
    private static func full(_ account: String, at: Double, _ db: isolated Database) throws -> (window: String, used: Double, at: Double, resets: Double?)? {
        var best: (window: String, used: Double, at: Double, resets: Double?)?
        for p in try db.run("SELECT window,began,resets FROM limit_period WHERE account=? AND began<=? AND most>=95 AND coalesce(resets,last_at+?)>?", [.text(account), .real(at + 60), .real(around), .real(at)]) {
            guard let w = p["window"]?.string, let began = p["began"]?.double else { continue }; let resets = p["resets"]?.double
            guard let s = try db.run("SELECT at,value FROM sample WHERE series=? AND at BETWEEN ? AND ? AND value>=95 ORDER BY abs(at-?) LIMIT 1", [.text("usage/\(account)/\(w)"), .real(max(began, at - around)), .real(min(resets ?? .infinity, at + around)), .real(at)]).first, let t = s["at"]?.double, let v = s["value"]?.double else { continue }
            if best == nil || (resets ?? 0) > (best!.resets ?? 0) { best = (w, v, t, resets) }
        }
        return best
    }
    /// The last reading of every limit of every account before a moment. A reading that failed is no reading: the one before it counts, with its age.
    static func readings(at: Double, _ db: isolated Database) throws -> [LimitLeft] {
        var out: [LimitLeft] = []
        for name in try db.seriesNames(prefix: "usage/") {
            let p = name.split(separator: "/", omittingEmptySubsequences: false); guard p.count >= 4 else { continue }; let account = "\(p[1])/\(p[2])", window = p[3...].joined(separator: "/")
            guard let r = try db.run("SELECT at,value FROM sample WHERE series=? AND at<=? AND at>=? AND value IS NOT NULL ORDER BY at DESC,rowid DESC LIMIT 1", [.text(name), .real(at), .real(at - old)]).first, let t = r["at"]?.double, let v = r["value"]?.double, v.isFinite else { continue }
            let reset = try !db.run("SELECT 1 x FROM limit_period WHERE account=? AND window=? AND (resets>? AND resets<=? OR began>? AND began<=?) LIMIT 1", [.text(account), .text(window), .real(t), .real(at), .real(t), .real(at)]).isEmpty
                || length(window).map { at - t >= $0 } == true
            out.append(.init(account: account, window: window, left: reset ? nil : max(0, 100 - v), readAt: Date(timeIntervalSince1970: t), ageSeconds: at - t, state: reset ? .resetSince : .reading))
        }
        return out
    }
    private static func length(_ window: String) -> Double? { LimitLog.length(of: window) }
    /// `mac`: this one. `others` still has the account itself, by every name of it: see `settle`.
    public static func stops(from: Date, mac: String, _ db: isolated Database) throws -> [LimitStop] {
        try db.run("SELECT * FROM limit_stop WHERE at>=? ORDER BY at DESC,run LIMIT 5000", [.real(from.timeIntervalSince1970)]).compactMap { r in
            guard let run = r["run"]?.string, let at = r["at"]?.double, let seen = r["seen"]?.double else { return nil }
            var s = LimitStop(mac: mac, run: run, at: Date(timeIntervalSince1970: at), seenAt: Date(timeIntervalSince1970: seen), source: r["source"]?.string ?? "unknown", account: r["account"]?.string)
            s.window = r["window"]?.string; s.used = r["used"]?.double; s.usedAt = date(r["used_at"]?.double); s.resetsAt = date(r["resets"]?.double); s.wentOnAt = date(r["went_on"]?.double); s.accountWentOnAt = date(r["account_on"]?.double)
            s.others = r["readings"]?.string.flatMap { try? Wire.decoder().decode([LimitLeft].self, from: Data($0.utf8)) } ?? []; return s
        }
    }
    /// Under the names of the list everybody sees: the account itself is not one of the others, and one read by two Macs is there once, by its newest reading.
    public static func settle(_ s: LimitStop, _ ids: [String: String]) -> LimitStop {
        var s = s, best: [String: LimitLeft] = [:]; s.account = s.account.map { ids[$0] ?? $0 }
        for var o in s.others { o.account = ids[o.account] ?? o.account; let k = o.account + "/" + o.window; if o.account != s.account, best[k].map({ $0.readAt < o.readAt }) ?? true { best[k] = o } }
        s.others = best.values.sorted { ($0.account, $0.window) < ($1.account, $1.window) }; return s
    }
    /// Stops of one account belong together until its work goes on, or the limit is another one. A stop whose account is not known stands alone.
    public static func pauses(_ all: [LimitStop]) -> [LimitPause] {
        var out: [LimitPause] = []
        for (account, list) in Dictionary(grouping: all, by: \.account) {
            var open: [LimitStop] = []
            func close() {
                guard let a = open.first, let z = open.last else { return }; let known = open.first { $0.window != nil }
                let on = account == nil ? a.wentOnAt : open.compactMap(\.accountWentOnAt).filter { $0 > z.at }.min()
                out.append(LimitPause(account: account, window: known?.window, from: a.at, lastStopAt: z.at, wentOnAt: on, resetsAt: known?.resetsAt, chats: Set(open.map { $0.mac + "/" + $0.run }).count, stops: open.map(\.id), others: a.others)); open = []
            }
            for s in list.sorted(by: { ($0.at, $0.id) < ($1.at, $1.id) }) {
                let known = open.first { $0.window != nil }, on = open.compactMap(\.accountWentOnAt).min()
                let another = known != nil && s.window != nil && (known!.window != s.window || known!.resetsAt.flatMap { x in s.resetsAt.map { abs($0.timeIntervalSince(x)) > same } } ?? false)
                if account == nil || another || on.map({ $0 <= s.at }) == true || known?.resetsAt.map({ $0 <= s.at }) == true { close() }
                open.append(s)
            }
            close()
        }
        return out.sorted { ($0.from, $1.id) > ($1.from, $0.id) }
    }

    // MARK: What expired
    /// The finished ones of these periods, as they were put together from every Mac.
    public static func ends(_ periods: [LimitPeriod], now: Date) -> [LimitEnd] {
        periods.compactMap { p in
            guard let end = p.resetsAt, end <= now, p.most != nil || p.lastAt != nil else { return nil }
            let full = (p.most ?? 0) >= 100, left = p.most.map { max(0, 100 - $0) }
            return LimitEnd(account: p.account, window: p.window, from: p.from, endedAt: end, used: p.most, unused: full ? 0 : p.complete ? left : nil, unusedAtMost: left, coverage: p.complete ? .whole : .part, usedUpAt: p.first100,
                            lastReadAt: p.lastAt, unreadSeconds: p.lastAt.map { max(0, end.timeIntervalSince($0)) }, source: p.account == LimitLog.nobody ? "chat_reading" : "provider_reading")
        }
    }
    /// What the provider said of the resets it gave. `listed` nil: it said only how many.
    public static func credits(_ account: String, available: Int, listed: [LimitCredit]?, at: Date, _ db: isolated Database) throws {
        let t = at.timeIntervalSince1970; if let had = try db.run("SELECT at FROM limit_credits WHERE account=?", [.text(account)]).first?["at"]?.double, had >= t { return }
        try db.run("INSERT OR REPLACE INTO limit_credits VALUES(?,?,?)", [.text(account), .int(Int64(available)), .real(t)])
        guard let listed else { return }
        for c in listed { try db.run("INSERT INTO limit_credit VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(account,id) DO UPDATE SET granted=coalesce(excluded.granted,granted),expires=coalesce(excluded.expires,expires),state=excluded.state,last=excluded.last", [.text(account), .text(c.id), value(c.grantedAt?.timeIntervalSince1970), value(c.expiresAt?.timeIntervalSince1970), .text(c.state), .real(t), .real(t), .text(c.source)]) }
        // Only a whole list says that one is no longer in it. Past its time it expired: nothing says that it was used.
        guard listed.filter({ $0.state == "available" }).count >= available else { return }
        try db.run("UPDATE limit_credit SET state='gone' WHERE account=? AND state IN ('available','redeeming') AND last<? AND (expires IS NULL OR expires>?)", [.text(account), .real(t), .real(t)])
    }
    public static func credits(from: Date, now: Date, _ db: isolated Database) throws -> (all: [LimitCredit], counts: [LimitCredits]) {
        let all = try db.run("SELECT * FROM limit_credit WHERE max(last,coalesce(expires,last))>=? ORDER BY coalesce(expires,last) DESC,id LIMIT 2000", [.real(from.timeIntervalSince1970)]).compactMap { r -> LimitCredit? in
            guard let id = r["id"]?.string, let a = r["account"]?.string, let first = date(r["first"]?.double), let last = date(r["last"]?.double), let state = r["state"]?.string else { return nil }; let ends = date(r["expires"]?.double)
            return LimitCredit(id: id, account: a, grantedAt: date(r["granted"]?.double), expiresAt: ends, state: state == "available" && ends.map { $0 <= now } == true ? "expired" : state, firstSeenAt: first, lastSeenAt: last, source: r["source"]?.string ?? "unknown")
        }
        return (all, try db.run("SELECT * FROM limit_credits ORDER BY account").compactMap { r in r["account"]?.string.flatMap { a in date(r["at"]?.double).map { LimitCredits(account: a, available: Int(r["available"]?.int ?? 0), readAt: $0) } } })
    }

    // MARK: Room
    /// `last`: the span that was open until now and when it was last seen to be so. `next`: the one that begins.
    public static func room(ended last: (began: Double, seen: Double)?, next: RoomSpan?, _ db: isolated Database) throws {
        if let last { try db.run("UPDATE room_span SET last=max(last,?) WHERE began=?", [.real(last.seen), .real(last.began)]) }
        if let n = next { try db.run("INSERT OR REPLACE INTO room_span VALUES(?,?,?,?)", [.real(n.from.timeIntervalSince1970), .real(n.until.timeIntervalSince1970), .text(n.answer.rawValue), .text(n.why.joined(separator: ","))]) }
    }
    public static func room(from: Date, mac: String, _ db: isolated Database) throws -> (spans: [RoomSpan], since: Date?) {
        (try db.run("SELECT * FROM room_span WHERE last>=? ORDER BY began DESC LIMIT 20000", [.real(from.timeIntervalSince1970)]).compactMap { r in
            guard let a = date(r["began"]?.double), let z = date(r["last"]?.double) else { return nil }
            return RoomSpan(mac: mac, from: a, until: z, answer: r["answer"]?.string.flatMap(Room.Answer.init(rawValue:)) ?? .unknown, why: (r["why"]?.string ?? "").split(separator: ",").map(String.init))
        }, date(try db.run("SELECT min(began) t FROM room_span").first?["t"]?.double))
    }

    // MARK: Other Macs
    public static func keep(far mac: String, _ page: LimitFactsPage, weeks: Double, at: Date, _ db: isolated Database) throws {
        try db.run("INSERT OR REPLACE INTO limit_fact_far VALUES(?,?,?,?)", [.text(mac), .real(at.timeIntervalSince1970), .real(weeks), .text(String(decoding: Wire.encoder().encode(page), as: UTF8.self))])
    }
    public static func far(_ db: isolated Database) throws -> [String: (at: Date, weeks: Double, page: LimitFactsPage)] {
        var out: [String: (Date, Double, LimitFactsPage)] = [:]
        for r in try db.run("SELECT * FROM limit_fact_far") { if let m = r["mac"]?.string, let t = r["at"]?.double, let b = r["body"]?.string, let p = try? Wire.decoder().decode(LimitFactsPage.self, from: Data(b.utf8)) { out[m] = (Date(timeIntervalSince1970: t), r["weeks"]?.double ?? 0, p) } }
        return out
    }
}
