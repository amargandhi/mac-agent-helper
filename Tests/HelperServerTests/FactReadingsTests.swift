import HelperIntelligence
import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct FactReadingsTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func made() throws -> (FactReadings, Database) { let db = try Database(path: ":memory:"); return (FactReadings(db: db), db) }

    @Test func theNearestReadingsWithinTwentyMinutesAreUsed() async throws {
        let (f, db) = try made(), id = "claude/a1"
        for (m, v) in [(-40.0, 10.0), (-15, 42), (30, 47), (70, 51), (90, 60)] { try await db.record("usage/\(id)/week", v, at: start + m * 60) }
        try await db.record("usage/\(id)/5h", 3, at: start - 21 * 60); try await db.record("usage/claude/a10/week", 99, at: start)
        let l = try await f.limitsAround(account: id, from: start, to: start + 3600)
        #expect(l.count == 1 && l[0].window == "week" && l[0].before == 42 && l[0].after == 51 && l[0].reset == false && l[0].others == nil, "\(l)")
        #expect(l[0].beforeAt == start - 900 && l[0].afterAt == start + 4200)
        #expect(try await f.limitsAround(account: "", from: start, to: start + 60).isEmpty)
    }
    @Test func oneReadingIsNeverAChangeAndAGapIsNotZero() async throws {
        let (f, db) = try made(), id = "codex/b"
        try await db.record("usage/\(id)/5h", 20, at: start + 60); try await db.record("usage/\(id)/5h", nil, at: start + 100)
        let l = try await f.limitsAround(account: id, from: start, to: start + 180); #expect(l.count == 1 && l[0].before == 20 && l[0].after == nil && l[0].reset == nil, "\(l)")
        #expect(try await f.limitsAround(account: id, from: start + 7200, to: start + 7300).isEmpty)
    }
    @Test func aResetDuringTheRunIsSaid() async throws {
        let (f, db) = try made(), id = "codex/b", reset = start + 1800
        for (m, v, r) in [(-5.0, 90.0, reset), (65, 4, reset + 18_000)] { try await db.record("usage/\(id)/5h", v, at: start + m * 60); try await db.record("resets/\(id)/5h", r.timeIntervalSince1970, at: start + m * 60) }
        // The week went on: its reset is days away.
        for (m, v) in [(-5.0, 30.0), (65, 31)] { try await db.record("usage/\(id)/week", v, at: start + m * 60) }; try await db.record("resets/\(id)/week", (start + 86400).timeIntervalSince1970, at: start - 86400)
        let l = try await f.limitsAround(account: id, from: start, to: start + 3600), five = l.first { $0.window == "5h" }, week = l.first { $0.window == "week" }
        #expect(five?.reset == true && five?.resetsAt == reset + 18_000); #expect(week?.reset == false && week?.resetsAt == start + 86400)
    }
    @Test func theMacDuringARun() async throws {
        let (f, db) = try made()
        // Read for the first half hour of an hour, 10 % and then 50 %, and not after that.
        for m in 0..<30 { try await db.record("cpu/pro", m < 15 ? 10 : 50, at: start + Double(m) * 60); try await db.record("agents/pro", m == 7 ? 4 : 1, at: start + Double(m) * 60) }
        try await db.record("cpu/pro", nil, at: start + 1800); try await db.record("room/pro", 2, at: start + 300); try await db.record("room/pro", 0, at: start + 420)
        try await db.record("heat/pro", 3, at: start + 300); try await db.record("swap/pro", 12, at: start + 300)
        try await db.record("power/pro", 0, at: start - 90_000); try await db.record("power/pro", 1, at: start + 600); try await db.record("net/pro", 1, at: start - 90_000); try await db.record("net/pro", 0, at: start + 600); try await db.record("net/pro", 1, at: start + 630)
        let m = try await f.macDuring(mac: "pro", from: start, to: start + 3600)
        #expect(m.covered == 0.5 && m.cpuAverage == 30 && m.cpuMost == 50 && m.agentsMost == 4 && m.noRoomSeconds == 120 && m.heatMost == 3 && m.swapMostBytes == 12e6 && m.pressureMost == nil, "\(m)")
        #expect(m.power == "both" && m.network == "Wi-Fi")
        #expect(try await f.macDuring(mac: "attic", from: start, to: start + 60) == RunMac())
        let short = try await f.macDuring(mac: "pro", from: start + 61, to: start + 64); #expect(short.covered == 1 && short.cpuAverage == 10 && short.power == "mains")
    }
    @Test func powerAndNetworkAreWrittenOnlyWhenTheyChange() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.refreshNetwork()
        for _ in 0..<3 { await r.hub.record() }
        let db = r.ctx.db; #expect(try await db.points("power/pro", from: .distantPast).map(\.value) == [0]); #expect(try await db.points("net/pro", from: .distantPast).map(\.value) == [1])
        #expect(try await db.points("power/mini", from: .distantPast).isEmpty, "never read is no row")
    }
}
