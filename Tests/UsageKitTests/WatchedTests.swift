import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// While somebody watches, and the one wait for a reset. All figures are made up.
extension EngineTests {
    private func patient(_ p: FakeProbe, _ pause: @escaping @Sendable (TimeInterval) async -> Void) throws -> (UsageEngine, HelperContext) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: dir.appending(path: "t.sqlite").path)), clock = clock
        return (UsageEngine(c, probes: { _ in [p] }, clock: { clock.now }, pause: pause), c)
    }
    @Test func aResetIsLookedAtWithoutWaitingForTheBeat() async throws {
        let clock = clock, p = FakeProbe(who, read(90, resetIn: 100)), waits = Heard(), (e, _) = try patient(p, { s in waits.add(s); try? await Task.sleep(for: .milliseconds(30)); clock.pass(s) })
        let start = clock.now; await round(e); p.set(read(1, resetIn: 18_000)); for _ in 0..<200 where p.asked < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(p.asked == 2 && waits.all == [160.5], "\(waits.all)"); #expect(clock.now.timeIntervalSince(start) == 160.5); await settle(e)
        _ = await e.accounts(fresh: false); _ = await e.accounts(fresh: false); #expect(waits.all.count == 1, "the next one is hours away")
    }
    @Test func aFarResetSetsNoAlarm() async throws { let p = FakeProbe(who, read(90, resetIn: 1000)), waits = Heard(), (e, _) = try patient(p, { waits.add($0) }); await round(e); #expect(waits.all.isEmpty) }

    @Test func heavyUseIsAskedMoreOftenOnlyWhileWatched() {
        let t = Date(timeIntervalSince1970: 1_800_000_000); func row(_ p: Provider, _ used: Double) -> AccountRow { AccountRow(id: "x/a", provider: p, windows: [.init(id: "5h", title: "", usedPercent: used, resetsAt: t + 9000, durationSeconds: 18_000)], readAt: t, askedAt: t, firstSeen: t) }
        let work = Schedule.Work(lastAt: t, isWorking: true)
        func due(_ a: AccountRow, _ s: Double, watched: Bool, fast: Bool = true, every: Int = 15, work w: Schedule.Work? = nil) -> Bool { Schedule.due(a, fresh: false, every: every, now: t + s, work: w ?? work, fast: fast, watched: watched) }
        #expect(!due(row(.claude, 40), 179, watched: true) && due(row(.claude, 40), 180, watched: true)); #expect(!due(row(.claude, 40), 299, watched: false) && due(row(.claude, 40), 300, watched: false))
        #expect(!due(row(.codex, 40), 299, watched: true) && due(row(.codex, 40), 300, watched: true)); #expect(!due(row(.claude, 40), 299, watched: true, fast: false) && due(row(.claude, 40), 300, watched: true, fast: false))
        #expect(!due(row(.claude, 40), 800, watched: true, every: 30), "the owner chose a slower one"); #expect(!due(row(.claude, 100), 800, watched: true), "used up")
        #expect(!due(row(.claude, 40), 800, watched: true, work: .init(lastAt: t - 700, isWorking: false)), "nobody works")
        var refused = row(.claude, 40); refused.notBefore = t + 1800; #expect(!due(refused, 1700, watched: true))
    }
    @Test func codexFiguresFromChatsComeAtOnceWhileWatched() async throws {
        let sam = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro"), week = clock.now + 300_000, five = clock.now + 9000
        let p = FakeProbe(sam, .read([.init(id: "5h", title: "5 hours", usedPercent: 10, resetsAt: five, durationSeconds: 18_000), .init(id: "week", title: "Week", usedPercent: 30, resetsAt: week, durationSeconds: 604_800)], source: "codex app-server"), slot: "codex:default"); p.mark("a")
        let looks = Heard(), told = Heard(), (e, c) = try patient(p, { s in looks.add(s); try? await Task.sleep(for: .milliseconds(5)) }); await round(e)
        await e.whenChecked { told.add(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent ?? -1) }
        clock.pass(20); try await c.db.run("CREATE TABLE usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID")
        let body = #"{"primary":{"usedPercent":14,"windowDurationMins":300,"resetsAt":\#(Int(five.timeIntervalSince1970))},"secondary":{"usedPercent":31,"windowDurationMins":10080,"resetsAt":\#(Int(week.timeIntervalSince1970))}}"#
        try await c.db.run("INSERT INTO usage_seen_limit VALUES('codex:default','codex',1,?,?)", [.real(clock.now.timeIntervalSince1970), .text(body)])
        try await Task.sleep(for: .milliseconds(60)); #expect(looks.all.isEmpty && told.all.isEmpty, "nobody watches")
        await e.watch(until: clock.now + 30); for _ in 0..<200 where told.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(told.all == [14] && p.asked == 1 && looks.all.first == UsageEngine.watchEvery, "\(told.all) \(p.asked)")
        clock.pass(31); try await Task.sleep(for: .milliseconds(60)); let ended = looks.all.count; try await Task.sleep(for: .milliseconds(60)); #expect(looks.all.count == ended, "the time is over and nothing goes on")
        await e.watch(until: clock.now + 30); try await Task.sleep(for: .milliseconds(30)); await e.watch(until: .distantPast); try await Task.sleep(for: .milliseconds(30)); let stopped = looks.all.count; try await Task.sleep(for: .milliseconds(60)); #expect(looks.all.count == stopped, "stopped at once")
    }
    @Test func codexResetSeenInAChatNotifiesWithoutAnotherProbe() async throws {
        let clock = clock, start = clock.now, week = start + 300_000
        let sam = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro")
        let p = FakeProbe(sam, .read([
            .init(id: "5h", title: "5 hours", usedPercent: 96, resetsAt: start + 100, durationSeconds: 18_000),
            .init(id: "week", title: "Week", usedPercent: 30, resetsAt: week, durationSeconds: 604_800)
        ], source: "codex app-server"), slot: "codex:default")
        p.mark("a")
        let gate = AsyncStream<Void>.makeStream(), told = Heard(), waits = Heard()
        defer { gate.continuation.finish() }
        let (e, c) = try patient(p) { seconds in
            waits.add(seconds)
            for await _ in gate.stream { break }
        }
        await round(e)
        await e.whenChecked { told.add(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent ?? -1) }
        try await c.db.run("CREATE TABLE usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID")
        let body = #"{"primary":{"usedPercent":1,"windowDurationMins":300,"resetsAt":\#(Int(start.timeIntervalSince1970) + 18120)},"secondary":{"usedPercent":31,"windowDurationMins":10080,"resetsAt":\#(Int(week.timeIntervalSince1970))}}"#
        try await c.db.run("INSERT INTO usage_seen_limit VALUES('codex:default','codex',1,?,?)", [.real(start.timeIntervalSince1970 + 120), .text(body)])
        clock.pass(160.5); gate.continuation.finish()
        for _ in 0..<400 where told.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await settle(e)
        #expect(waits.all == [160.5])
        #expect(told.all == [1])
        #expect(p.asked == 1)
    }
}
