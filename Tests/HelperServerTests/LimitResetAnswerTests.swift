import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// A new period and what was just used, as the panel and the window get them. All figures are made up.
@Suite struct LimitResetAnswerTests {
    private func account(_ id: String, _ used: Double, _ at: Date, resets: Date, on mac: String, source: String = "claude get_usage") -> AccountUsage {
        AccountUsage(id: id, provider: .claude, email: "sam@example.com", organisation: "Studio", displayName: "Sam", signedInOn: [mac], limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: resets, durationSeconds: 18_000)], state: .live, at: at, source: source))
    }
    private func pace(_ r: Rig) async throws -> LimitPace? {
        let a = await r.ask("snapshot", ["scope": "fleet", "pace": true]); return try Wire.decode(FleetSnapshot.self, from: #require(a.data)).accounts.first?.paces?.first
    }

    @Test func bothComeWithThePace() async throws {
        let r = try await Rig(); defer { r.done() }; let now = Date(), end = now.addingTimeInterval(-1200), next = now.addingTimeInterval(16_800)
        r.w.accounts = [account("claude/a", 30, now, resets: next, on: "pro")]; await r.fill()
        try await r.ctx.db.transaction { d in
            try d.run("CREATE TABLE IF NOT EXISTS usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try d.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',0,NULL)")
            for (s, used, reset) in [(-2000.0, 88.0, end), (-1100, 2, next), (-600, 12, next), (-300, 21, next), (0, 30, next)] { let at = now.addingTimeInterval(s)
                try d.record("usage/claude/a/5h", used, at: at, src: "x"); try LimitLog.note("claude/a", [LimitWindow(id: "5h", title: "", usedPercent: used, resetsAt: reset, durationSeconds: 18_000)], at: at, own: true, d) }
        }
        let p = try #require(try await pace(r)), reset = try #require(p.reset), burn = try #require(p.burn)
        #expect(reset.account == "claude/a" && reset.window == "5h" && reset.usedBefore == 88 && reset.used == 2 && abs(reset.observedAt.timeIntervalSince(now) + 1100) < 1, "\(reset)")
        #expect(burn.readings.map(\.used) == [2, 12, 21, 30] && burn.points == 28 && burn.why == nil && burn.fullEarliest.map { $0 > now } == true, "\(burn)")
        let plain = await r.ask("snapshot", ["scope": "fleet"]); #expect(try Wire.decode(FleetSnapshot.self, from: #require(plain.data)).accounts.first?.paces == nil, "only for somebody who looks")
    }
    /// The panel of a Mac that never asked itself learns of it too, once.
    @Test func whatAnotherMacReadCounts() async throws {
        let r = try await Rig(); defer { r.done() }; let now = Date()
        func say(_ used: Double, _ ago: Double, _ resets: Double, saved: Bool = true) async { r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [account("claude/a", used, now.addingTimeInterval(-ago), resets: now.addingTimeInterval(resets), on: "mini")])]; await r.hub.refreshPeers(); if saved { await r.hub.record() } }
        await r.fill(); await say(90, 1500, -1200); #expect(try await pace(r)?.reset == nil)
        await say(1, 1000, 16_800, saved: false); let soon = try #require(try await pace(r)?.reset, "before it is written down")
        let rows = try await r.ctx.db.run("SELECT 1 x FROM limit_reset"); #expect(rows.isEmpty)
        await say(1, 1000, 16_800); let first = try #require(try await pace(r)?.reset); #expect(first.usedBefore == 90 && first.used == 1 && soon == first)
        await say(6, 10, 16_802); #expect(try await pace(r)?.reset == first); #expect(try await pace(r)?.burn?.points == 5)
    }
}
