import Foundation
import HelperCore
import Testing
@testable import HelperServer

/// Thinning goes on from where the last pass ended, and leaves exactly what going through every reading again would leave.
@Suite struct ThinMarkTests {
    struct Dice { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(n)) } }
    static let day = 86400.0, start = 1_790_000_000.0

    /// The statement of 1.0.0, which went through every reading each time.
    static func everything(before old: Double, _ d: isolated Database) throws {
        try d.run("""
            DELETE FROM sample WHERE rowid IN (SELECT id FROM (SELECT rowid AS id, value IS NULL AS gap, lag(value IS NULL) OVER (PARTITION BY series ORDER BY at,rowid) AS before,
              row_number() OVER (PARTITION BY series, CAST(at/3600 AS INTEGER) ORDER BY at DESC,rowid DESC) AS n FROM sample WHERE at<?) WHERE gap=before AND n>1)
            """, [.real(old)])
    }
    /// Readings every few minutes in several series, with gaps, several in one second, and some an hour apart.
    static func rows(_ dice: inout Dice, from: Double, to: Double) -> [(String, Double?, Double)] {
        var out: [(String, Double?, Double)] = []
        for name in ["cpu/pro", "state/mini", "usage/claude/a/5h", "disk/pro/int"] {
            var t = from
            while t < to { let r = dice.next(20); out.append((name, r < 3 ? nil : Double(r % 4), t)); t += [0, 60, 240, 900, 3600][dice.next(5)] + (r == 0 ? 0 : 1) }
        }
        return out.sorted { $0.2 < $1.2 }
    }
    static func put(_ rows: [(String, Double?, Double)], _ dbs: [Database]) async throws {
        for db in dbs { try await db.transaction { d in for (s, v, t) in rows { try d.record(s, v, at: Date(timeIntervalSince1970: t)) } } }
    }
    static func left(_ db: Database) async throws -> [String] {
        try await db.run("SELECT series, at, value FROM sample ORDER BY series, at, rowid").map { "\($0["series"]?.string ?? "") \($0["at"]?.double ?? 0) \($0["value"]?.double.map { "\($0)" } ?? "gap")" }
    }
    static func mark(_ db: Database) async throws -> Double? { try await db.get("samples.thinned")?.split(separator: ";").first.flatMap { Double($0) } }

    @Test func goingOnFromTheMarkLeavesWhatAFullPassLeaves() async throws {
        var dice = Dice(s: 11)
        let whole = try Database(path: ":memory:"), marked = try Database(path: ":memory:")
        try await Self.put(Self.rows(&dice, from: Self.start, to: Self.start + 30 * Self.day), [whole, marked])
        let total = try await whole.run("SELECT count(*) n FROM sample").first?["n"]?.int ?? 0
        // The first pass has no mark, so it goes through everything.
        let first = Self.start + 10 * Self.day + 1234
        try await whole.transaction { try Self.everything(before: first, $0) }
        try await marked.transaction { try Hub.thinSamples(before: first, $0) }
        #expect(try await Self.left(marked) == Self.left(whole))
        #expect(try await Self.mark(marked) == first)
        let after = try await whole.run("SELECT count(*) n FROM sample").first?["n"]?.int ?? 0
        #expect(after < total, "something was thinned")

        // Twice is the same as once.
        let once = try await Self.left(marked)
        try await marked.transaction { try Hub.thinSamples(before: first, $0) }
        #expect(try await Self.left(marked) == once)

        // New readings: some behind the mark (put back, or read on another Mac), three in one hour after it, and new ones.
        var added: [(String, Double?, Double)] = [("cpu/pro", 3, first - 2 * Self.day + 5), ("cpu/pro", 3, first - 2 * Self.day + 6), ("state/mini", nil, first - 5 * Self.day)]
        let hour = (first / 3600).rounded(.up) * 3600 + 3 * 3600
        added += [("disk/pro/int", 7, hour + 10), ("disk/pro/int", 7, hour + 20), ("disk/pro/int", 7, hour + 30), ("net/pro", 1, hour + 40), ("net/pro", 1, hour + 50)]
        added += Self.rows(&dice, from: Self.start + 30 * Self.day, to: Self.start + 31 * Self.day)
        try await Self.put(added, [whole, marked])

        // The next pass, with its work counted.
        let second = first + 6 * 3600 + 77, visits = StatementVisits()
        try await whole.transaction { try Self.everything(before: second, $0) }
        await marked.watch(visits)
        try await marked.transaction { try Hub.thinSamples(before: second, $0) }
        await marked.watch(nil)
        #expect(try await Self.left(marked) == Self.left(whole))
        #expect(try await Self.mark(marked) == second, "the mark goes on")
        #expect(try await marked.run("SELECT count(*) n FROM sample WHERE series='disk/pro/int' AND at>=? AND at<?", [.real(hour), .real(hour + 3600)]).first?["n"]?.int == 1, "three alike in one hour after the mark become one")
        #expect(try await marked.run("SELECT count(*) n FROM sample WHERE series='cpu/pro' AND at>=? AND at<?", [.real(first - 2 * Self.day + 5), .real(first - 2 * Self.day + 7)]).first?["n"]?.int ?? 0 <= 1, "one put back behind the mark is thinned too")
        if visits.loops > 0 {
            // Each pass after the first reads what came in since and a few rows a series, not every reading that is kept.
            let read = visits.rows.filter { $0.key == "sample" || $0.key == "sample_i" }.values.reduce(0, +), kept = try await marked.run("SELECT count(*) n FROM sample").first?["n"]?.int ?? 0
            #expect(read < Int(kept) / 2, "read \(read) of \(kept)")
        }

        // Twice is still the same as once, and so is a full pass now.
        let now = try await Self.left(marked)
        try await marked.transaction { try Hub.thinSamples(before: second, $0) }
        try await whole.transaction { try Self.everything(before: second, $0) }
        #expect(try await Self.left(marked) == now)
        #expect(try await Self.left(whole) == now)
    }

    @Test func aMarkThatNoLongerFitsGoesThroughEverything() async throws {
        var dice = Dice(s: 5)
        let whole = try Database(path: ":memory:"), marked = try Database(path: ":memory:")
        try await Self.put(Self.rows(&dice, from: Self.start, to: Self.start + 20 * Self.day), [whole, marked])
        let first = Self.start + 4 * Self.day
        try await marked.transaction { try Hub.thinSamples(before: first, $0) }
        try await whole.transaction { try Self.everything(before: first, $0) }
        // As if the file had been put back from a copy: its newest row is not the one the mark names.
        try await marked.run("UPDATE kv SET v='\(first);999999999;1.0;0;cpu/pro' WHERE k='samples.thinned'")
        let older = Self.rows(&dice, from: Self.start, to: Self.start + 2 * Self.day)
        try await Self.put(older, [whole, marked])
        let second = Self.start + 12 * Self.day
        try await marked.transaction { try Hub.thinSamples(before: second, $0) }
        try await whole.transaction { try Self.everything(before: second, $0) }
        #expect(try await Self.left(marked) == Self.left(whole))
        #expect(try await Self.mark(marked) == second)
    }
}
