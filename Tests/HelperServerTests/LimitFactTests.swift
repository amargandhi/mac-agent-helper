import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct LimitFactTests {
    private let t0 = Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 - 20 * 3600) / 3600).rounded(.down) * 3600)
    private func stop(_ run: String, _ s: Double, account: String? = "claude/a", on: Double? = nil, resets: Double? = nil, window: String? = "5h") -> LimitStop {
        var x = LimitStop(mac: "pro", run: run, at: t0.addingTimeInterval(s), seenAt: t0, account: account); x.window = window; x.resetsAt = resets.map { t0.addingTimeInterval($0) }; x.accountWentOnAt = on.map { t0.addingTimeInterval($0) }; return x
    }
    @Test func chatsStoppedTogetherAreOnePause() {
        let p = LimitFacts.pauses([stop("a", 0, on: 7200, resets: 7000), stop("b", 60, on: 7200, resets: 7010), stop("c", 9000, resets: 25_000), stop("d", 30, account: nil, window: nil)])
        #expect(p.map(\.chats) == [1, 1, 2] && p[2].from == t0 && p[2].lastStopAt == t0.addingTimeInterval(60) && p[2].wentOnAt == t0.addingTimeInterval(7200) && p[0].wentOnAt == nil && p[1].account == nil, "\(p)")
    }
    @Test func whatExpiredIsOnlySaidOfAWholePeriod() {
        func period(_ most: Double, _ whole: Bool, end: Double = 18_000) -> LimitPeriod { var p = LimitPeriod(account: "claude/a", window: "5h", from: t0, resetsAt: t0.addingTimeInterval(end), complete: whole); p.most = most; p.lastAt = t0.addingTimeInterval(end - 600); return p }
        let now = t0.addingTimeInterval(20_000), e = LimitFacts.ends([period(60, true), period(60, false), period(100, false), period(5, true, end: 90_000)], now: now)
        #expect(e.map(\.unused) == [40, nil, 0] && e.map(\.unusedAtMost) == [40, 40, 0] && e.map(\.coverage) == [.whole, .part, .part] && e.allSatisfy { $0.unreadSeconds == 600 && $0.source == "provider_reading" }, "one that goes on is not in it")
    }
    @Test func resetsThatExpireAreKept() async throws {
        let r = try await Rig(); defer { r.done() }
        func credit(_ id: String, _ days: Double) -> LimitCredit { LimitCredit(id: id, account: "codex/a", grantedAt: t0, expiresAt: t0.addingTimeInterval(days * 86400), state: "available", firstSeenAt: t0, lastSeenAt: t0, source: "x") }
        try await r.ctx.db.transaction { d in try LimitFacts.credits("codex/a", available: 3, listed: [credit("a", 0.1), credit("b", 9), credit("c", 9)], at: t0, d); try LimitFacts.credits("codex/a", available: 1, listed: [credit("c", 9)], at: t0.addingTimeInterval(0.2 * 86400), d) }
        let c = try await r.ctx.db.atomically { try LimitFacts.credits(from: .distantPast, now: Date(), $0) }; #expect(Dictionary(uniqueKeysWithValues: c.all.map { ($0.id, $0.state) }) == ["a": "expired", "b": "gone", "c": "available"] && c.counts.map(\.available) == [1])
        // Only a number: which one went is not known, so nothing is said of it.
        try await r.ctx.db.transaction { d in try LimitFacts.credits("codex/a", available: 0, listed: nil, at: Date(), d) }; #expect(try await r.ctx.db.atomically { try LimitFacts.credits(from: .distantPast, now: Date(), $0) }.all.first { $0.id == "c" }?.state == "available")
    }
    private func mac(_ a: Room.Answer, _ why: [String] = [], free: Double = 40) -> FleetSnapshot {
        var m = MacSnapshot(id: "pro", title: "Pro"); m.state = .live; m.drives = [World.drive("int", "Macintosh HD", .internal, free: free)]
        var h = HostStats(cpuPercent: 10, load1: 1, cores: 10, memoryUsedPercent: 40, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: 1); h.readings = MacReadings(at: t0, room: Room(answer: a, reasons: why.map { .init(what: $0, text: "x") }, since: t0)); m.host = h
        return FleetSnapshot(me: "pro", macs: [m], accounts: [], needs: [], events: [])
    }
    @Test func whyThereWasNoRoomIsKeptAsSpans() async throws {
        let r = try await Rig(); defer { r.done() }
        func look(_ f: FleetSnapshot, _ s: Double) async { await r.hub.noteRoom(f, t0.addingTimeInterval(s)) }
        await look(mac(.yes), 0); for s in stride(from: 60.0, through: 600, by: 60) { await look(mac(.no, ["memory", "swap"]), s) }; await look(mac(.no, ["swap", "memory"]), 660); await look(mac(.no, ["heat"]), 720); await look(mac(.yes), 780)
        await look(mac(.yes), 5000); await look(mac(.yes, free: 3), 5060)          // nobody looked for more than an hour; then the disk is under its minimum
        let s = try await r.ctx.db.atomically { try LimitFacts.room(from: .distantPast, mac: "pro", $0) }.spans.reversed().map { ($0.from.timeIntervalSince(t0), $0.until.timeIntervalSince(t0), $0.answer.rawValue + $0.why.map { " " + $0 }.joined()) }
        #expect(s.map(\.0) == [0, 60, 720, 780, 5000, 5060] && s.map(\.1) == [60, 720, 780, 780, 5060, 5060] && s.map(\.2) == ["yes", "no memory swap", "no heat", "yes", "yes", "no disk_space"], "\(s)")
    }
    @Test func everyMacTellsAndAnAccountHasOneName() async throws {
        let r = try await Rig(); defer { r.done() }
        func account(_ id: String, _ name: String) -> AccountUsage { AccountUsage(id: id, provider: .claude, email: "sam@example.com", organisation: "Studio", displayName: name, limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: 3, resetsAt: Date().addingTimeInterval(9000), durationSeconds: 18_000)], state: .live, at: Date(), source: "x")) }
        r.w.accounts = [account("claude/here", "Work")]; r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [account("claude/there", "Work")])]; await r.fill(); #expect(await r.hub.mergedAccounts().map(\.id) == ["claude/here"])
        var far = LimitFactsPage(), s = stop("chat", 0, account: "claude/there", on: 7200); s.mac = "liar"
        s.others = [LimitLeft(account: "claude/there", window: "week", left: 50, readAt: t0, ageSeconds: 0, state: .reading), LimitLeft(account: "codex/x", window: "week", left: 60, readAt: t0.addingTimeInterval(-432_000), ageSeconds: 432_000, state: .reading), LimitLeft(account: "sam@example.com", window: "week", left: 60, readAt: t0, ageSeconds: 0, state: .reading)]
        far.stops = [s]; far.room = [RoomSpan(mac: "liar", from: t0, until: t0.addingTimeInterval(60), answer: .no, why: ["memory", "a sentence"])]; far.names = ["claude/there": "secret"]; let sent = far
        r.w.link = { q in Answer(req: q.id, text: "", raw: q.verb == "limit-facts" && q.args["local"]?.bool == true ? Wire.bytes(sent) : q.verb == "limit-periods" ? Wire.bytes(LimitPeriodsPage()) : Data("null".utf8)) }
        try await r.ctx.db.transaction { d in for (m, used) in [(10.0, 5.0), (80, 20), (150, 60), (220, 65), (290, 70)] { try LimitLog.note("claude/here", [LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: t0.addingTimeInterval(18_000), durationSeconds: 18_000)], at: t0.addingTimeInterval(m * 60), d) } }
        let a = await r.ask("limit-facts", ["weeks": 1, "account": "Work"]), p = try Wire.decode(LimitFactsPage.self, from: #require(a.data))
        #expect(p.stops.map(\.mac) == ["mini"] && p.stops.first?.account == "claude/here" && p.stops.first?.others.map(\.account) == ["codex/x"] && p.stops.first?.others.first?.ageSeconds == 432_000, "\(p.stops)"); #expect(p.pauses.count == 1 && p.pauses[0].wentOnAt == t0.addingTimeInterval(7200))
        #expect(p.ends.map(\.unused) == [30] && p.ends.first?.coverage == .whole && p.names == ["claude/here": "Work"]); let room = p.room.filter { $0.mac == "mini" }; #expect(room.map(\.why) == [["memory"]] && !p.room.contains { $0.mac == "liar" }); #expect(p.macs.map(\.complete) == [true, true] && a.outcome == .complete)
        #expect(a.text.contains("reading_age_s=432000") && !a.text.contains("@"))
        // It goes away, or is older: what it said is still there, and the answer says when nothing was said.
        let b = await r.ask("limit-facts", ["local": true]), q = try Wire.decode(LimitFactsPage.self, from: #require(b.data)); #expect(q.stops.isEmpty && q.names == nil && q.macs.count == 1)
        r.w.link = { Answer(req: $0.id, error: Failure(.usage, "no such command")) }; let wide = await r.ask("limit-facts", ["weeks": 9]); #expect(wide.outcome == .partial && wide.error == nil)
    }
}
