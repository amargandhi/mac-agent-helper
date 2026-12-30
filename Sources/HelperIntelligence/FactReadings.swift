import Foundation
import HelperCore

/// What was recorded around one run: the limits of its account and the state of its Mac. Everything comes from saved readings, and nothing is asked anew.
/// Ask soon after a run ends. After 14 days only the last reading of each hour is left, so a short run then finds nothing near it.
package struct FactReadings: Sendable {
    package init(db: Database) { self.db = db }
    private let db: Database
    /// How far a limit reading may be from the start or the end of a run and still speak for it.
    static let near: TimeInterval = 20 * 60
    /// How long a reading of this Mac holds when none follows it. One that stays the same is written again after three minutes.
    package static let holds: TimeInterval = 200

    /// Each limit of `account` around a run, by the id this Mac gives the account. `others` is left empty: only whoever knows the runs can count them.
    /// A side with no reading within 20 minutes is nil. One reading alone is `before`, so it is never taken for a change.
    package func limitsAround(account: String, from: Date, to: Date) async throws -> [RunLimit] { try await db.reading { try Self.limitsAround(account: account, from: from, to: to, $0) } }
    /// The whole Mac during a run, other work included. An unknown Mac or time gives a RunMac with nothing in it.
    package func macDuring(mac: String, from: Date, to: Date) async throws -> RunMac { try await db.reading { try Self.macDuring(mac: mac, from: from, to: to, $0) } }

    /// What a Mac was, oldest first, each until the next change. The last one says what it is now.
    package func specs(of mac: String) async throws -> [MacSpec] { try await db.reading { try LimitLog.specs(mac, $0) } }

    // The same inside a transaction of the caller, for many runs at once.
    static func limitsAround(account: String, from: Date, to: Date, _ db: isolated Database) throws -> [RunLimit] {
        guard !account.isEmpty, from <= to else { return [] }
        let names = try db.seriesNames(prefix: "usage/\(account)/"), a = from.timeIntervalSince1970, b = to.timeIntervalSince1970; var out: [RunLimit] = []
        for name in names {
            let window = String(name.dropFirst("usage/\(account)/".count))
            func one(_ low: Double, _ high: Double, last: Bool) throws -> (at: Double, used: Double)? {
                guard low <= high, let r = try db.run("SELECT at,value FROM sample WHERE series=? AND at BETWEEN ? AND ? AND value IS NOT NULL ORDER BY at \(last ? "DESC" : "ASC") LIMIT 1", [.text(name), .real(low), .real(high)]).first, let at = r["at"]?.double, let used = r["value"]?.double else { return nil }
                return (at, used)
            }
            // The last one before it began and the first one after it ended. Without those, the ones nearest to them inside it.
            let before = try one(a - near, a, last: true) ?? one(a, min(b, a + near), last: false), after = try one(b, b + near, last: false) ?? one(max(a, b - near), b, last: true)
            guard before != nil || after != nil else { continue }
            var l = RunLimit(account: account, window: window)
            if let x = before { l.before = x.used; l.beforeAt = Date(timeIntervalSince1970: x.at) }
            if let y = after, before.map({ $0.at < y.at }) ?? true { l.after = y.used; l.afterAt = Date(timeIntervalSince1970: y.at) }
            let first = l.beforeAt ?? from, last = l.afterAt ?? to, was = try reset(account, window, at: first, db)
            l.resetsAt = try reset(account, window, at: last, db) ?? was
            if let x = l.before, let y = l.after { l.reset = try y < x - 5 || was.map { $0 > first && $0 <= last } == true || LimitLog.restarted(account, window, after: first, to: last, db) }
            out.append(l)
        }
        return out
    }
    /// The reset that was announced for this limit at that moment.
    private static func reset(_ account: String, _ window: String, at: Date, _ db: isolated Database) throws -> Date? {
        try db.run("SELECT value FROM sample WHERE series=? AND at<=? ORDER BY at DESC,rowid DESC LIMIT 1", [.text("resets/\(account)/\(window)"), .real(at.timeIntervalSince1970 + 1)]).first?["value"]?.double.map { Date(timeIntervalSince1970: $0) }
    }

    static func macDuring(mac: String, from: Date, to: Date, _ db: isolated Database) throws -> RunMac {
        var m = RunMac(); let a = from.timeIntervalSince1970, b = max(to.timeIntervalSince1970, a), whole = max(1, b - a)
        /// Each value with how long it held inside the run. `hold`: the longest a value speaks for without a new one. nil: until the next, for what is only written when it changes.
        func spans(_ name: String, hold: Double?) throws -> [(value: Double, seconds: Double)] {
            var rows: [(at: Double, value: Double?)] = []
            if let r = try db.run("SELECT at,value FROM sample WHERE series=? AND at<? ORDER BY at DESC,rowid DESC LIMIT 1", [.text("\(name)/\(mac)"), .real(a)]).first, let t = r["at"]?.double { rows.append((t, r["value"]?.double)) }
            rows += try db.points("\(name)/\(mac)", from: from, to: Date(timeIntervalSince1970: b)).map { ($0.at.timeIntervalSince1970, $0.value) }
            return rows.indices.compactMap { i in
                guard let v = rows[i].value else { return nil }
                let end = min(b, i + 1 < rows.count ? rows[i + 1].at : .infinity, hold.map { rows[i].at + $0 } ?? .infinity), held = end - max(a, rows[i].at)
                return held > 0 || held == 0 && a == b ? (v, max(held, 0)) : nil
            }
        }
        let cpu = try spans("cpu", hold: holds), known = cpu.reduce(0) { $0 + $1.seconds }
        if !cpu.isEmpty { m.covered = a == b ? 1 : min(1, known / whole); m.cpuAverage = known > 0 ? cpu.reduce(0) { $0 + $1.value * $1.seconds } / known : cpu[0].value; m.cpuMost = cpu.map(\.value).max() }
        // Written when they move or every five minutes, so one holds a little longer than that.
        m.pressureMost = try spans("pressure", hold: 360).map(\.value).max(); m.heatMost = try spans("heat", hold: 360).map(\.value).max()
        m.swapMostBytes = try spans("swap", hold: 360).map(\.value).max().map { $0 * 1e6 }          // the most moved to and from the disk in one second
        m.agentsMost = try spans("agents", hold: holds).map(\.value).max().map { Int($0) }
        let room = try spans("room", hold: 360); if !room.isEmpty { m.noRoomSeconds = room.reduce(0) { $0 + ($1.value >= 2 ? $1.seconds : 0) } }
        let power = Set(try spans("power", hold: nil).map(\.value)); if !power.isEmpty { m.power = power.count > 1 ? "both" : power.first == 0 ? "mains" : "battery" }
        // The one it was on longest. Being off line for a moment is not a kind of network.
        let net = try spans("net", hold: nil); let on = Dictionary(net.map { ($0.value, $0.seconds) }, uniquingKeysWith: +).filter { net.count == 1 || $0.key != 0 }
        m.network = on.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { NetSeries.word($0.key) }
        return m
    }
}
