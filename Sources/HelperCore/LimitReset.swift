import Foundation

/// "This limit of this account began a new period, seen at that moment." Written once for each period, from two readings: one of the period that ended and
/// one that shows it is over. Never from the time of the reset alone.
public struct LimitReset: Codable, Sendable, Hashable, Identifiable {
    /// The same for as long as it is the same change, also after a restart. A new period has another one.
    public var id: String { "\(account)/\(window)/\(Int(expectedAt.timeIntervalSince1970))" }
    public var account: String, window: String
    public var observedAt: Date                      // the reading that showed the new period
    public var expectedAt: Date                      // when the old period was to end, as the provider said before
    public var resetsAt: Date?                       // when the new one ends. nil: nothing was used of it yet, so the provider has not begun to count
    public var used: Double                          // by the reading at `observedAt`
    public var usedBefore: Double, readBefore: Date  // the last reading of the old period
    /// The provider gave it before its time.
    public var isEarly: Bool { observedAt < expectedAt }
    public init(account: String, window: String, observedAt: Date, expectedAt: Date, resetsAt: Date?, used: Double, usedBefore: Double, readBefore: Date) { self.account = account; self.window = window; self.observedAt = observedAt; self.expectedAt = expectedAt; self.resetsAt = resetsAt; self.used = used; self.usedBefore = usedBefore; self.readBefore = readBefore }
}

extension LimitReset {
    /// How long a limit that only other Macs read may go unread and still count as followed. They read a quiet account once an hour.
    static let followed = 2 * 3600.0
    static let schema = "CREATE TABLE IF NOT EXISTS limit_reset(account TEXT NOT NULL, window TEXT NOT NULL, expected REAL NOT NULL, observed REAL NOT NULL, resets REAL, used REAL NOT NULL, before REAL NOT NULL, read REAL NOT NULL, PRIMARY KEY(account,window)) WITHOUT ROWID"

    /// Every one of them. The table above has only the newest of each limit, because that is what is told.
    static let logged = "CREATE TABLE IF NOT EXISTS limit_reset_log(account TEXT NOT NULL, window TEXT NOT NULL, expected REAL NOT NULL, observed REAL NOT NULL, resets REAL, used REAL NOT NULL, before REAL NOT NULL, read REAL NOT NULL, PRIMARY KEY(account,window,expected)) WITHOUT ROWID"
    static func prepareLog(_ db: isolated Database) throws {
        guard try db.run("SELECT 1 x FROM sqlite_master WHERE name='limit_reset_log'").isEmpty else { return }
        try db.run(logged); guard try SavedPart.resets.isOn(db) else { return }
        try db.run("INSERT OR IGNORE INTO limit_reset_log SELECT account,window,expected,observed,resets,used,before,read FROM limit_reset")
    }

    /// Five hours and a week. Codex can say 299 and 10079 minutes for them.
    private static func standardLength(_ length: Double) -> Double? {
        if abs(length - 18_000) <= LimitLog.startTolerance { return 18_000 }
        if abs(length - 604_800) <= LimitLog.startTolerance { return 604_800 }
        return nil
    }

    /// Whether this reading shows that the period of `old` is over and another one took its place.
    static func isNew(_ r: LimitLog.Reading, after old: LimitLog.Row) -> Bool {
        // A period nobody used moves along with the clock. A reading from before the last one is a replay.
        guard old.most > 0, old.most <= 100, let end = old.resets, r.at > old.lastAt,
              let length = r.length ?? old.length, let standard = standardLength(length),
              r.plausible(fallbackLength: length) else { return false }
        // Rows saved by an older helper may themselves describe an impossible or different period.
        let before = old.length ?? length
        guard standardLength(before) == standard,
              LimitLog.Reading(at: old.lastAt, used: old.last, resets: end, length: before).plausible() else { return false }
        if r.isIdle { return r.at >= end }                               // over, and the next one begins with its first use
        guard let resets = r.resets, resets > end + LimitLog.jitter else { return false }
        let start = resets - length
        // Put off for a while is still the old one. One that is said to have begun before the old one ended is a correction.
        if r.at >= end { return start >= end - LimitLog.jitter }
        return start > old.lastAt - 60 && old.last - r.used >= 5 && r.used <= old.last * 0.7
    }

    /// Writes it down when it is one, and not yet known. `own`: read with this Mac's own sign-in, which then must have been the same one ever since the
    /// last reading: who comes back to an account has not seen its reset.
    static func note(_ account: String, _ window: String, _ r: LimitLog.Reading, after old: LimitLog.Row, own: Bool, _ db: isolated Database) throws {
        guard isNew(r, after: old), let end = old.resets else { return }
        let key: [Database.Value] = [.text(account), .text(window)], resets: Database.Value = r.resets.map { .real($0) } ?? .null
        if let known = try db.run("SELECT expected FROM limit_reset WHERE account=? AND window=?", key).first?["expected"]?.double, abs(known - end) <= LimitLog.jitter {
            // Seen before its first use. Now it has an end.
            if r.resets != nil {
                try db.run("UPDATE limit_reset SET resets=? WHERE account=? AND window=? AND resets IS NULL", [resets] + key)
                try db.run("UPDATE limit_reset_log SET resets=? WHERE account=? AND window=? AND expected=? AND resets IS NULL", [resets] + key + [.real(known)])
            }
            return
        }
        if own { guard try stayed(account, since: old.lastAt, db) else { return } } else { guard r.at - old.lastAt <= followed else { return } }
        if try SavedPart.resets.isOn(db) {
            try db.run("INSERT OR IGNORE INTO limit_reset_log(account,window,expected,observed,resets,used,before,read) VALUES(?,?,?,?,?,?,?,?)", key + [.real(end), .real(r.at), resets, .real(r.used), .real(old.last), .real(old.lastAt)])
        }
        try db.run("INSERT OR REPLACE INTO limit_reset(account,window,expected,observed,resets,used,before,read) VALUES(?,?,?,?,?,?,?,?)", key + [.real(end), .real(r.at), resets, .real(r.used), .real(old.last), .real(old.lastAt)])
    }
    private static func stayed(_ account: String, since t: Double, _ db: isolated Database) throws -> Bool {
        guard try !db.run("SELECT 1 x FROM sqlite_master WHERE name='usage_signin'").isEmpty else { return false }
        return try !db.run("SELECT 1 x FROM usage_signin WHERE account=? AND until IS NULL AND since<=? LIMIT 1", [.text(account), .real(t)]).isEmpty
    }

    /// One that this reading of another Mac shows and that is not written down yet: that happens on a later beat, up to two minutes on. Writes nothing, and has the id it is written with.
    public static func unwritten(_ accounts: some Collection<String>, _ w: LimitWindow, at: Date, known: [LimitReset], _ db: isolated Database) throws -> LimitReset? {
        guard !accounts.isEmpty, let r = LimitLog.reading(w, at.timeIntervalSince1970), try !db.run("SELECT 1 x FROM sqlite_master WHERE name='limit_period'").isEmpty,
              let found = try db.run("SELECT * FROM limit_period WHERE window=? AND account IN (\(accounts.map { _ in "?" }.joined(separator: ","))) ORDER BY last_at DESC LIMIT 1", [.text(w.id)] + accounts.map { .text($0) }).first,
              let account = found["account"]?.string else { return nil }
        let old = LimitLog.row(found)
        guard isNew(r, after: old), let end = old.resets, r.at - old.lastAt <= followed, !known.contains(where: { $0.window == w.id && abs($0.expectedAt.timeIntervalSince1970 - end) <= LimitLog.jitter }) else { return nil }
        func date(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
        return LimitReset(account: account, window: w.id, observedAt: date(r.at), expectedAt: date(end), resetsAt: w.resetsAt, used: r.used, usedBefore: old.last, readBefore: date(old.lastAt))
    }

    /// All of a time, newest first.
    public static func all(from: Date, to: Date, _ db: isolated Database) throws -> [LimitReset] {
        guard try !db.run("SELECT 1 x FROM sqlite_master WHERE name='limit_reset_log'").isEmpty else { return [] }
        return try db.run("SELECT * FROM limit_reset_log WHERE observed>=? AND observed<=? ORDER BY observed DESC,account,window", [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)]).compactMap(read)
    }
    /// The newest one of each limit of these accounts. One whose periods were cleared by the owner is not told any more.
    public static func latest(_ accounts: some Collection<String>, _ db: isolated Database) throws -> [LimitReset] {
        guard !accounts.isEmpty, try !db.run("SELECT 1 x FROM sqlite_master WHERE name='limit_reset'").isEmpty else { return [] }
        return try db.run("SELECT r.* FROM limit_reset r WHERE r.account IN (\(accounts.map { _ in "?" }.joined(separator: ","))) AND EXISTS(SELECT 1 FROM limit_period p WHERE p.account=r.account AND p.window=r.window) ORDER BY r.observed DESC", accounts.map { .text($0) }).compactMap(read)
    }
    private static func read(_ r: [String: Database.Value]) -> LimitReset? {
        guard let account = r["account"]?.string, let window = r["window"]?.string, let observed = r["observed"]?.double, let expected = r["expected"]?.double, let used = r["used"]?.double, let before = r["before"]?.double, let read = r["read"]?.double else { return nil }
        guard LimitLog.validTime(read), LimitLog.validTime(expected), LimitLog.validTime(observed), read < observed, read < expected else { return nil }
        if let end = r["resets"]?.double, !LimitLog.validTime(end) || end <= observed { return nil }
        func date(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
        return LimitReset(account: account, window: window, observedAt: date(observed), expectedAt: date(expected), resetsAt: r["resets"]?.double.map(date), used: used, usedBefore: before, readBefore: date(read))
    }
}
