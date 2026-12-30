import Foundation
import Testing
import HelperCore
@testable import UsageKit

@Suite struct ScheduleTests {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    var busy: Schedule.Work { .init(lastAt: t, isWorking: true) }
    var quiet: Schedule.Work { .init(lastAt: t.addingTimeInterval(-120), isWorking: false) }
    func row(_ reset: TimeInterval = 3600, _ used: Double? = 50) -> AccountRow {
        let w = LimitWindow(id: "5h", title: "5h", usedPercent: used, resetsAt: t.addingTimeInterval(reset), durationSeconds: 18000)
        return AccountRow(id: "codex/a", provider: .codex, windows: [w], readAt: t, askedAt: t, firstSeen: t)
    }
    func due(_ a: AccountRow?, _ seconds: TimeInterval, _ work: Schedule.Work?, every: Int = 15, fresh: Bool = false) -> Bool {
        Schedule.due(a, fresh: fresh, every: every, now: t.addingTimeInterval(seconds), work: work)
    }

    @Test func soon() {
        #expect(!due(row(), 299, busy))
        #expect(due(row(3900), 300, busy))
        #expect(!due(row(3901), 300, busy))
        #expect(!due(row(300), 300, busy))
        #expect(!due(row(900, 100), 300, busy))
        #expect(!due(row(900, nil), 300, busy))
        #expect(!due(row(), 300, quiet))
        #expect(due(row(), 180, busy, every: 3))
        var a = row(900, 100); a.windows += row().windows
        #expect(due(a, 300, busy))
        a.notBefore = t.addingTimeInterval(901)
        #expect(!due(a, 900, busy))
        #expect(!due(a, 900, busy, fresh: true))
        a.notBefore = nil; a.failures = 1
        #expect(!due(a, 300, busy))
        #expect(due(a, 900, quiet))
        a.failures = 0; a.source = SeenLimits.source; a.readAt = t.addingTimeInterval(601)
        #expect(!due(a, 900, busy))
        #expect(due(a, 901, busy))
    }

    @Test func nearLimitChecksNeedActiveWorkAndCurrentEvidence() {
        var high = row(7200, 85)
        #expect(!due(high, 299, busy))
        #expect(due(high, 300, busy))
        #expect(!due(row(7200, 79.9), 300, busy))
        #expect(!due(high, 300, quiet))
        #expect(!due(high, 300, nil))
        #expect(!due(high, 300, busy, every: 30))
        #expect(!due(row(7200, 100), 300, busy))
        #expect(!Schedule.due(high, fresh: false, every: 15, now: t + 300, work: busy, heard: t + 280))
        high.windows[0].extra = true
        #expect(!due(high, 300, busy))
        high.windows[0].extra = nil
        high.windows[0].readAt = t - 250
        #expect(!due(high, 300, busy))
        high.windows[0].readAt = nil
        high.notBefore = t + 600
        #expect(!due(high, 300, busy))
    }

    @Test func restAndUsual() {
        let a = row(7200)
        #expect(!due(a, 3599, quiet))
        #expect(due(a, 3600, quiet))
        #expect(!due(a, 3600, quiet, every: 90))
        #expect(due(a, 900, .init(lastAt: t.addingTimeInterval(-119), isWorking: false)))
        #expect(due(a, 900, .init(lastAt: t.addingTimeInterval(1), isWorking: false)))
        #expect(due(a, 900, .init(lastAt: nil, isWorking: false)))
        #expect(due(a, 900, busy))
        #expect(!due(row(901), 900, quiet))
        #expect(due(row(900), 900, quiet))
        #expect(!due(row(), 899, nil))
        #expect(due(a, 900, nil))
        #expect(!due(a, 59, quiet, fresh: true))
        #expect(due(a, 60, quiet, fresh: true))
        #expect(due(a, -1, quiet))
        #expect(due(nil, 0, quiet))
    }

    @Test(arguments: [false, true]) func day(allDay: Bool) {
        func count(_ adaptive: Bool) -> Int {
            var a: AccountRow?, last = t.addingTimeInterval(-3600), checks = 0
            for m in 0..<1440 {
                let now = t.addingTimeInterval(Double(m * 60))
                if allDay || (540..<780).contains(m) || (840..<1080).contains(m) { last = now }
                let work = Schedule.Work(lastAt: last, isWorking: now.timeIntervalSince(last) <= 600)
                if Schedule.due(a, fresh: false, every: 15, now: now, work: adaptive ? work : nil) {
                    // First reset at 04:00, then every five hours, including midnight.
                    a = row(Double((240 + (m + 60) / 300 * 300) * 60))
                    a?.askedAt = now; a?.readAt = now; checks += 1
                }
            }
            return checks
        }
        let before = count(false), now = count(true)
        print("allDay=\(allDay) before=\(before) now=\(now)")
        #expect(before == 96)
        if allDay { #expect(now == before + 5 * (12 - 4)) }
        else { #expect(now < before) }
    }
}

extension EngineTests {
    @Test func resetUsesTheNextEligibleBeatWithoutPollingOtherProviders() async throws {
        let google = FakeProbe(Identity(provider: .antigravity, email: "test@example.com"), read(100, resetIn: 60), slot: "google")
        let other = FakeProbe(who, read(27), slot: "claude")
        let (e, _) = try engine([google, other])
        func beat(_ seconds: TimeInterval) async throws {
            clock.pass(seconds)
            _ = await e.accounts(fresh: false)
            for _ in 0..<400 { if await !e.isChecking { return }; try await Task.sleep(for: .milliseconds(2)) }
            Testing.Issue.record("Check timed out")
        }
        try await beat(0)
        google.set(read(3, resetIn: 18060))
        try await beat(119)
        #expect(google.asked == 1)
        try await beat(1)
        #expect(google.asked == 2 && other.looked == 1)
        let new = await e.accounts(fresh: false).first { $0.provider == .antigravity }
        #expect(new?.limits.value?.first?.usedPercent == 3)
        try await beat(60)
        #expect(google.asked == 2 && other.looked == 1)
        try await beat(120)
        #expect(other.looked == 2, "The regular pass was not postponed")
    }

    @Test func staleReplyDuringResetGraceGetsOneMoreChance() async throws {
        let p = FakeProbe(who, read(100, resetIn: 80))
        let (e, _) = try engine([p])
        _ = await e.accounts(fresh: true)
        clock.pass(90)
        _ = await e.accounts(fresh: true)
        #expect(p.asked == 2)
        for delay in [59.0, 1, 60, 120, 120] {
            clock.pass(delay)
            _ = await e.accounts(fresh: false)
            for _ in 0..<400 { if await !e.isChecking { break }; try await Task.sleep(for: .milliseconds(2)) }
            #expect(p.asked == (delay == 59 ? 2 : 3))
        }
    }

    @Test func workWithUnchangedSignIn() async throws {
        let p = FakeProbe(who, read(10, resetIn: 3600)); p.mark("a")
        let (e, c) = try engine([p]), db = c.db
        _ = await e.accounts(fresh: true)
        let readAt = clock.now
        try await db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)")
        try await db.run("INSERT INTO usage_name VALUES(0,''),(1,'claude'),(2,?),(3,'codex'),(4,'claude/b')", [.text(who.id)])
        try await db.run("CREATE TABLE usage_request(at REAL,chat INTEGER,provider INTEGER,account INTEGER)")
        try await db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
        func check() async throws {
            _ = await e.accounts(fresh: false)
            for _ in 0..<400 { if await !e.isChecking { return }; try await Task.sleep(for: .milliseconds(2)) }
            Testing.Issue.record()
        }
        clock.pass(900)
        var cover = UsageCoverage.Mac(id: "m", title: "m", complete: true, to: clock.now)
        try await db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
        try await db.run("INSERT INTO usage_request VALUES(?1,1,3,0),(?1,2,1,4)", [.real(clock.now.timeIntervalSince1970)])
        try await check(); #expect(p.looked == 1 && p.asked == 1)
        clock.pass(300)
        try await db.run("INSERT INTO usage_request VALUES(?,1,1,2)", [.real(clock.now.timeIntervalSince1970)])
        try await check(); #expect(p.asked == 2)
        clock.pass(300)
        try await db.run("INSERT INTO usage_request VALUES(?,1,1,2)", [.real(clock.now.timeIntervalSince1970)])
        try await check(); #expect(p.asked == 3)
        var a = AccountRow(id: "claude/c", provider: .claude, readAt: readAt, said: who.id)
        let work = try await Schedule.work([a], provider: .claude, now: clock.now, db)
        #expect(work[a.id]?.lastAt == clock.now)
        #expect(work[a.id]?.isWorking == true)
        clock.pass(601)
        let stale = try await Schedule.work([a], provider: .claude, now: clock.now, db)
        #expect(stale.isEmpty)
        cover.to = clock.now
        try await db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
        let stopped = try await Schedule.work([a], provider: .claude, now: clock.now, db)
        #expect(stopped[a.id]?.isWorking == false)
        a.readAt = clock.now
        try await db.run("INSERT INTO usage_request VALUES(?,1,1,0)", [.real(clock.now.timeIntervalSince1970 + 1)])
        clock.pass(1)
        let unknown = try await Schedule.work([a], provider: .claude, now: clock.now, db)
        #expect(unknown.isEmpty)
    }
}
