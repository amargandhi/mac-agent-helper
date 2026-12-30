import Foundation
import HelperCore

/// What was counted for an account after it was last read, as a reason to look again. How far it would have moved the limit is only ever compared with a step:
/// it is never shown, never saved and never called used.
struct WorkSince: Sendable, Equatable {
    var read: Date                  // the newest reading, of this Mac or another one
    var last: Date?                 // the newest request that is or could be this account's
    var weight = 0.0                // what was counted since the reading
    var rate = 0.0                  // the same for each second, over the ten minutes before the counter last looked
    var counted: Date               // up to here everything is counted: the newest request here, or the last whole round of the counter when that was later
    var size: Double?               // how much takes one point, by the last readings. nil: nobody knows yet
    var asked = 0                   // readings and tries in the last 24 hours, of every Mac that is heard
    var stopped: Date?              // a chat was told that the limit is reached

    static let still: TimeInterval = 600
    /// Work not counted yet goes on as before, for ten minutes at most.
    func points(_ now: Date) -> Double? {
        guard let size, size > 0 else { return nil }
        return (weight + rate * min(Self.still, max(0, now.timeIntervalSince(max(counted, read))))) / size
    }

    /// What the tables of the counter look like here. They come with HistoryKit, and an older one kept less.
    struct Tables: Sendable { var requests = false, tokens = false, stops = false }
    static func tables(_ db: isolated Database) throws -> Tables {
        let names = Set(try db.run("SELECT name FROM sqlite_master WHERE name IN ('usage_request','usage_name','usage_request_at','limit_stop')").compactMap { $0["name"]?.string })
        guard names.isSuperset(of: ["usage_request", "usage_name", "usage_request_at"]) else { return Tables(stops: names.contains("limit_stop")) }
        return Tables(requests: true, tokens: try !db.run("SELECT 1 x FROM pragma_table_info('usage_request') WHERE name='write_1h'").isEmpty, stops: names.contains("limit_stop"))
    }
    /// The newest request and the newest stop of all. Each is one step in an index, and while they stay the same nothing else is asked: this is what a quiet account costs on each beat.
    static func newest(_ t: Tables, now: Date, _ db: isolated Database) throws -> [Double?] {
        let to: [Database.Value] = [.real(now.timeIntervalSince1970)]
        return [try db.run("SELECT at FROM usage_request INDEXED BY usage_request_at WHERE at<=? ORDER BY at DESC LIMIT 1", to).first?["at"]?.double,
                t.stops ? try db.run("SELECT at FROM limit_stop INDEXED BY limit_stop_at WHERE at<=? ORDER BY at DESC LIMIT 1", to).first?["at"]?.double : nil]
    }

    /// Count one series per account, even when the answer contained several windows.
    private static func meter(_ a: AccountRow) -> LimitWindow? {
        a.windows.filter { $0.isShared && $0.usedPercent != nil }.min { ($0.durationSeconds ?? .infinity) < ($1.durationSeconds ?? .infinity) }
    }

    /// Refresh needs only the rolling allowance. It can change without a request or a new reading,
    /// including while the Mac sleeps. Stop at the last allowed sample, without reading chat history.
    static func atAllowance(_ rows: [AccountRow], every minutes: Int, now: Date, _ db: isolated Database) throws -> Set<String> {
        let offset = max(0, Schedule.whole(every: minutes) - 1)
        var full = Set<String>()
        for a in rows {
            guard let w = meter(a) else { continue }
            let found = try db.run("SELECT 1 hit FROM sample WHERE series=? AND at>? AND at<=? AND src<>? LIMIT 1 OFFSET ?",
                                   [.text(UsageStore.series(a.id, w.id)), .real(now.timeIntervalSince1970 - 86400), .real(now.timeIntervalSince1970), .text(SeenLimits.source), .int(Int64(offset))])
            if !found.isEmpty { full.insert(a.id) }
        }
        return full
    }

    /// Requests weigh what they cost: five times as much for what was written as for what was new, a tenth for what was read again. With an older table each counts the same.
    private static let weights = "new_input+5.0*output+1.25*write_5m+2.0*write_1h+0.1*cache_read"
    /// How far back the readings go that say how much takes one point. Of two stretches the older one counts half, so slower work is soon seen as slower.
    private static let back: TimeInterval = 3 * 3600, most = 12
    /// `unnamed`: requests whose account is not known count too, as they could be this one's. `read`: when any Mac read it last. Nothing is taken from this for anybody's total.
    static func of(_ a: AccountRow, read: Date, unnamed: Bool, _ t: Tables, now: Date, _ db: isolated Database) throws -> WorkSince {
        var out = WorkSince(read: read, counted: now)
        if let saved = try db.get("usage_coverage"), let to = (try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(saved.utf8)))?.to { out.counted = min(now, to) }
        var names = [a.id]; if let said = a.said { names.append(said) }; if let native = a.native { names.append("\(a.provider.rawValue)/\(native)") }
        // The limit that moves first says most: the five hours before the week.
        let w = meter(a), from = read - back
        let readings = try w.map { try db.points(UsageStore.series(a.id, $0.id), from: from, to: read + 1) }?.filter { $0.value != nil } ?? []
        // In minutes from the reading, so that none lies on both sides of it.
        let minutes = try db.run("""
            SELECT CAST((r.at-?1)/60.0+1000 AS INTEGER)-1000 m, sum(\(t.tokens ? weights : "1.0")) w, max(r.at) last FROM usage_request r INDEXED BY usage_request_at
            WHERE r.at>?2 AND r.at<=?3 AND r.provider=(SELECT id FROM usage_name WHERE text=?4) AND r.account IN (SELECT id FROM usage_name WHERE text IN (?5,?6,?7)\(unnamed ? " UNION ALL SELECT 0" : "")) GROUP BY m
            """, [.real(read.timeIntervalSince1970), .real(min(readings.first?.at ?? read, read - still).timeIntervalSince1970), .real(now.timeIntervalSince1970), .text(a.provider.rawValue), .text(names[0]), .text(names.count > 1 ? names[1] : names[0]), .text(names.last!)])
            .compactMap { r -> (at: Date, since: Bool, weight: Double, last: Double)? in guard let m = r["m"]?.int, let x = r["w"]?.double, let last = r["last"]?.double else { return nil }; return (read + Double(m) * 60 + 30, m >= 0, x, last) }
        out.last = minutes.map(\.last).max().map { Date(timeIntervalSince1970: $0) }
        // New lines are counted within a minute, and only the whole round every five minutes says up to when it looked. So all up to the newest request is counted, and no minute is taken twice.
        if let last = out.last { out.counted = min(now, max(out.counted, last)) }
        for m in minutes {
            if m.since { out.weight += m.weight }
            if m.at > out.counted - still { out.rate += m.weight / still }
        }
        var work = 0.0, points = 0.0, share = 1.0, taken = 0
        for (x, y) in zip(readings.dropLast().reversed(), readings.dropFirst().reversed()) where taken < most && y.at <= out.counted + 60 && y.value! >= x.value! - 1.5 {
            let done = minutes.reduce(0.0) { $1.at > x.at && $1.at <= y.at ? $0 + $1.weight : $0 }
            guard done > 0 else { continue }
            work += share * done; points += share * max(0, y.value! - x.value!); share /= 2; taken += 1
        }
        // Work that moved nothing says that a point takes much more than that.
        if work > 0 { out.size = work / max(points, 0.25) }
        if let w { out.asked = Int(try db.run("SELECT count(*) n FROM sample WHERE series=? AND at>? AND at<=? AND src<>?", [.text(UsageStore.series(a.id, w.id)), .real(now.timeIntervalSince1970 - 86400), .real(now.timeIntervalSince1970), .text(SeenLimits.source)]).first?["n"]?.int ?? 0) }
        if t.stops {
            out.stopped = try db.run("SELECT max(at) at FROM limit_stop WHERE at>? AND at<=? AND account IN (?,?,?)", [.real(read.timeIntervalSince1970), .real(now.timeIntervalSince1970), .text(names[0]), .text(names.count > 1 ? names[1] : names[0]), .text(names.last!)]).first?["at"]?.double.map { Date(timeIntervalSince1970: $0) }
        }
        return out
    }
}

extension Schedule {
    /// Between two ordinary checks an account is asked again once what was counted would have moved its limit by this many points, and by one while somebody looks.
    static let step = 2.5, stepLooked = 1.0
    /// Those checks are paid for by the ones that quiet hours do not need. After three quarters of what the setting stands for in 24 hours, the rest is left for the ordinary ones.
    static func most(every minutes: Int) -> Int { 1080 / max(1, minutes) }
    /// All the setting stands for in 24 hours. Whoever asks for figures of now gets no more than that.
    static func whole(every minutes: Int) -> Int { 1440 / max(1, minutes) }
    /// While an account is in use, its limits are asked for where only the name would have been, which costs one program instead of two. A little under ten minutes, as the beat can be a moment early.
    static let named: TimeInterval = 570

    /// Whether an account that was used since its reading is asked before the next round. `named`: the sign-in would have to be asked for now anyway. `looked`: somebody looks at it.
    /// A person's slower setting, a refusal and a failure keep their own waits.
    static func isBehind(_ a: AccountRow, _ w: WorkSince, every minutes: Int, now: Date, named isNamed: Bool = false, looked: Bool = false) -> Bool {
        guard let asked = a.askedAt, isFree(a, now: now), isUsed(a, w, now: now) else { return false }
        let since = now.timeIntervalSince(max(asked, w.read))
        if since >= gap(a, every: minutes) { return true }
        guard minutes <= 15, since >= (looked ? watched(a.provider) : active) else { return false }
        if w.stopped != nil, w.asked < most(every: minutes) { return true }
        guard isWorking(a, w, every: minutes, now: now) else { return false }
        if isNamed, since >= named { return true }
        guard w.asked < most(every: minutes), let points = w.points(now) else { return false }
        return points >= (looked ? stepLooked : step)
    }
    /// No refusal and no failure stands in the way.
    private static func isFree(_ a: AccountRow, now: Date) -> Bool { a.failures == 0 && a.refusals == 0 && a.damaged == nil && a.notBefore.map { now >= $0 } ?? true }
    /// Work goes on, so another look comes within ten minutes at most.
    static func isWorking(_ a: AccountRow, _ w: WorkSince, every minutes: Int, now: Date) -> Bool {
        minutes <= 15 && isFree(a, now: now) && isOpen(a, now: now) && w.last.map { now.timeIntervalSince($0) <= WorkSince.still } == true
    }
    static func isUsed(_ a: AccountRow, _ w: WorkSince, now: Date) -> Bool { (w.last.map { $0 > w.read } == true || w.stopped != nil) && isOpen(a, now: now) }
    /// There is something left to see: a full limit stays full until its reset.
    private static func isOpen(_ a: AccountRow, now: Date) -> Bool {
        let shared = a.windows.filter { $0.isShared && $0.isCurrent(at: now) }
        return shared.contains { $0.usedPercent != nil } && !shared.contains { ($0.usedPercent ?? 0) >= 100 }
    }
}
