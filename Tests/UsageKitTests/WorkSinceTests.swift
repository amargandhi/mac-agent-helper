import Foundation
import Testing
@testable import HelperCore
@testable import UsageKit

/// What was counted since a reading is a reason to look again, and never more than that. All figures are made up.
extension EngineTests {
    private func five(_ used: Double, resetIn: TimeInterval = 9000) -> LimitWindow { .init(id: "5h", title: "5 hours", usedPercent: used, resetsAt: clock.now + resetIn, durationSeconds: 18_000) }
    /// The counter's tables with what each request cost.
    private func tables(_ db: Database, _ account: String) async throws {
        try await db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT NOT NULL UNIQUE)"); try await db.run("INSERT INTO usage_name VALUES(0,''),(1,'claude'),(2,?),(3,'claude/other')", [.text(account)])
        try await db.run("CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL NOT NULL,provider INTEGER NOT NULL,chat INTEGER NOT NULL,account INTEGER NOT NULL,new_input INTEGER NOT NULL,cache_read INTEGER NOT NULL,write_5m INTEGER NOT NULL,write_1h INTEGER NOT NULL,output INTEGER NOT NULL)")
        try await db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
    }
    /// One request, counted at this moment.
    private func use(_ db: Database, _ size: Int64, account: Int64 = 2, ago: TimeInterval = 1) async throws {
        try await db.run("INSERT INTO usage_request(at,provider,chat,account,new_input,cache_read,write_5m,write_1h,output) VALUES(?,1,1,?,?,0,0,0,0)", [.real(clock.now.timeIntervalSince1970 - ago), .int(account), .int(size)]); try await cover(db)
    }
    /// The counter looked just now.
    private func cover(_ db: Database) async throws {
        try await db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, to: clock.now)), as: UTF8.self))
    }

    @Test func enoughWorkIsAReasonToLookBeforeTheTime() {
        let now = clock.now, read = now - 301
        func row(_ change: (inout AccountRow) -> Void = { _ in }) -> AccountRow { var a = AccountRow(id: "claude/x", provider: .claude, windows: [five(20)], source: "s", readAt: read, askedAt: read); change(&a); return a }
        func work(_ points: Double, size: Double? = 1, ago: TimeInterval = 20, asked: Int = 30) -> WorkSince { WorkSince(read: read, last: now - ago, weight: points, counted: now, size: size, asked: asked) }
        #expect(Schedule.isBehind(row(), work(2.5), every: 15, now: now)); #expect(!Schedule.isBehind(row(), work(2.4), every: 15, now: now), "less than the step")
        #expect(!Schedule.isBehind(row(), work(9), every: 15, now: now - 2), "not within five minutes")
        // One point is enough while somebody looks, three minutes apart.
        #expect(Schedule.isBehind(row(), work(1), every: 15, now: read + 180, looked: true)); #expect(!Schedule.isBehind(row(), work(9), every: 15, now: read + 179, looked: true)); #expect(!Schedule.isBehind(row(), work(0.9), every: 15, now: now, looked: true))
        #expect(!Schedule.isBehind(row(), work(9, size: nil), every: 15, now: now), "nobody knows what a point takes"); #expect(!Schedule.isBehind(row(), work(9, ago: 700), every: 15, now: now), "the work has ended")
        // What is spent is spent, and then the ordinary interval holds. A person's slower one holds always.
        #expect(Schedule.isBehind(row(), work(9, asked: 71), every: 15, now: now)); #expect(!Schedule.isBehind(row(), work(9, asked: 72), every: 15, now: now)); #expect(Schedule.isBehind(row(), work(0, asked: 200), every: 15, now: read + 900))
        #expect(!Schedule.isBehind(row(), work(9), every: 30, now: read + 1700)); #expect(Schedule.isBehind(row(), work(9), every: 30, now: read + 1800))
        // A refusal, a failure and a full limit have their own waits.
        #expect(!Schedule.isBehind(row { $0.refusals = 1; $0.notBefore = now + 60 }, work(9), every: 15, now: read + 900)); #expect(!Schedule.isBehind(row { $0.failures = 1 }, work(9), every: 15, now: read + 900)); #expect(!Schedule.isBehind(row { $0.windows = [five(100)] }, work(9), every: 15, now: read + 900))
        // Where the name would be asked for, the limits are, after ten minutes.
        #expect(Schedule.isBehind(row(), work(0.1, asked: 99), every: 15, now: read + 570, named: true)); #expect(!Schedule.isBehind(row(), work(0.1), every: 15, now: read + 569, named: true)); #expect(!Schedule.isBehind(row(), work(0.1), every: 15, now: read + 899))
        // Nothing used since: nothing to look for, however long ago.
        #expect(!Schedule.isBehind(row(), WorkSince(read: read, last: read - 5, weight: 0, counted: now, size: 1), every: 15, now: read + 4000, named: true))
        // A chat was told that the limit is reached: once, as the next reading is newer than that.
        #expect(Schedule.isBehind(row(), WorkSince(read: read, last: nil, counted: now, stopped: now - 5), every: 15, now: now))
        // That is a look like the others, and paid like them.
        #expect(Schedule.isBehind(row(), WorkSince(read: read, last: nil, counted: now, asked: 71, stopped: now - 5), every: 15, now: now)); #expect(!Schedule.isBehind(row(), WorkSince(read: read, last: nil, counted: now, asked: 72, stopped: now - 5), every: 15, now: now)); #expect(Schedule.isBehind(row(), WorkSince(read: read, last: nil, counted: now, asked: 72, stopped: now - 5), every: 15, now: read + 900))
    }

    @Test func whatAPointTakesComesFromTheLastReadings() async throws {
        let (_, c) = try engine([]), start = clock.now, id = who.id; try await tables(c.db, id)
        // Three points in each quarter of an hour, a request of 1,000 in each minute.
        for m in 0...35 {
            if m > 0 { clock.pass(60); try await use(c.db, 1000) }
            if m % 15 == 0 { try await c.db.record(UsageStore.series(id, "5h"), 10 + Double(m) / 5, at: clock.now, src: "claude get_usage") }
        }
        let read = start + 1800, a = AccountRow(id: id, provider: .claude, windows: [five(16)], source: "claude get_usage", readAt: read, askedAt: read), now = clock.now, t = try await WorkSince.tables(c.db)
        #expect(t.requests && t.tokens && !t.stops)
        func since(at now: Date, unnamed: Bool = true) async throws -> WorkSince { try await c.db.reading { try WorkSince.of(a, read: read, unnamed: unnamed, t, now: now, $0) } }
        var w = try await since(at: now); #expect(abs(w.size! - 5000) < 400 && w.weight == 5000 && w.asked == 3, "\(w)"); #expect(abs(w.points(now)! - 1) < 0.1)
        // What is not counted yet goes on as before, for ten minutes at most.
        #expect(abs(w.points(now + 300)! - 2) < 0.2 && w.points(now + 600) == w.points(now + 6000))
        // Work of nobody could be this account's and is a reason too. Another account's is not.
        try await use(c.db, 4000, account: 3); w = try await since(at: now); #expect(w.weight == 5000); try await use(c.db, 4000, account: 0); w = try await since(at: now); #expect(w.weight == 9000); #expect(try await since(at: now, unnamed: false).weight == 5000)
        // Figures of Codex's own chats cost no program and are not counted as questions, tries that gave nothing are.
        try await c.db.record(UsageStore.series(id, "5h"), 16, at: now - 1, src: SeenLimits.source); try await c.db.record(UsageStore.series(id, "5h"), nil, at: now - 1, src: "failed"); #expect(try await since(at: now).asked == 4)
        // Work that moved nothing says that a point takes more.
        try await c.db.run("DELETE FROM sample"); for m in [0, 15, 30] { try await c.db.record(UsageStore.series(id, "5h"), 10, at: start + Double(m) * 60, src: "claude get_usage") }
        #expect(try await since(at: now).points(now)! < 0.3)
    }

    /// New lines are counted at once, and only every five minutes the counter says up to when it has looked at everything. The minutes between are there once, not a second time.
    @Test func whatIsCountedAtOnceIsTakenOnce() async throws {
        let (_, c) = try engine([]), start = clock.now, id = who.id; try await tables(c.db, id)
        for m in 0...35 {
            if m > 0 { clock.pass(60); try await use(c.db, 1000) }
            if m % 15 == 0 { try await c.db.record(UsageStore.series(id, "5h"), 10 + Double(m) / 5, at: clock.now, src: "claude get_usage") }
        }
        let read = start + 1800, a = AccountRow(id: id, provider: .claude, windows: [five(16)], source: "claude get_usage", readAt: read, askedAt: read), now = clock.now, t = try await WorkSince.tables(c.db)
        func points(looked: Date, _ at: Date) async throws -> Double {
            try await c.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, to: looked)), as: UTF8.self))
            return try #require(try await c.db.reading { try WorkSince.of(a, read: read, unnamed: true, t, now: now, $0) }.points(at))
        }
        // Five requests of 1,000 since the reading, at five thousand a point.
        for ago in [0.0, 60, 299, 510] { let p = try await points(looked: now - ago, now); #expect(abs(p - 1) < 0.1, "the last whole round was \(ago) s ago: \(p)") }
        // What nobody has counted yet still goes on as before.
        #expect(try await points(looked: now - 299, now + 300) > 1.8)
    }

    /// An answer that cannot be saved, on a full drive say, leaves the old time of the last question. So nothing but the ordinary round asks, as before.
    @Test func whatCannotBeSavedIsNotAskedForBetweenTwoRounds() async throws {
        func hour(_ between: Bool) async throws -> (asked: Int, more: Bool) {
            let p = FakeProbe(who, read(10, resetIn: 17_000)), (_, c) = try engine([]), clock = clock, e = UsageEngine(c, probes: { _ in [p] }, clock: { clock.now }, between: between)
            try await tables(c.db, who.id); await round(e); clock.pass(60); try await use(c.db, 1000); await round(e); #expect(p.asked == 1)
            try await c.db.run("CREATE TRIGGER stop BEFORE INSERT ON sample BEGIN SELECT RAISE(ABORT,'full'); END")
            for _ in 0..<60 { await round(e, 60) }; let n = p.asked; clock.pass(200); return (n, await e.askUsed() || p.asked > n)
        }
        let old = try await hour(false), new = try await hour(true); #expect(new.asked <= old.asked && old.asked > 2, "\(new.asked) questions in an hour, \(old.asked) before"); #expect(!new.more, "asked again for figures that cannot be kept")
    }

    /// The same with a screen open, and after a refusal: when it was asked and how long to wait is then known in memory only.
    @Test func onAFullDriveAnOpenScreenAndARefusalAskNoMoreOften() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e); #expect(p.asked == 1)
        try await c.db.run("CREATE TRIGGER stop BEFORE INSERT ON sample BEGIN SELECT RAISE(ABORT,'full'); END")
        await e.watch(until: clock.now + 4 * 3600); for _ in 0..<60 { await round(e, 60) }; let hour = p.asked; #expect((2...6).contains(hour), "\(hour) questions in an hour with a screen open")
        p.set(.refused("Asked too often.")); for _ in 0..<20 where p.asked == hour { await round(e, 60) }; #expect(p.asked == hour + 1)
        for _ in 0..<28 { await round(e, 60) }; #expect(p.asked == hour + 1, "asked again within the half hour of a refusal"); _ = await e.accounts(fresh: true); await settle(e); #expect(p.asked == hour + 1, "also by hand")
        // As soon as it can be saved again, the saved time counts.
        try await c.db.run("DROP TRIGGER stop"); p.set(read(20, resetIn: 9000)); for _ in 0..<40 where p.asked == hour + 1 { await round(e, 60) }; #expect(p.asked == hour + 2)
        #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 20); await e.watch(until: .distantPast)
    }

    /// The drive was full, or somebody held the database, just when an answer came. The next round saves it as what it was then, and nobody is asked again for it.
    @Test func anAnswerThatCouldNotBeSavedIsSavedAtTheNextRound() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e); #expect(p.asked == 1)
        try await c.db.run("CREATE TRIGGER stop BEFORE INSERT ON sample BEGIN SELECT RAISE(ABORT,'full'); END"); p.set(read(30, resetIn: 9000))
        for _ in 0..<80 where p.asked == 1 { await round(e, 60) }; #expect(p.asked == 2); #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 10); let at = clock.now
        #expect(c.db.saving.failures == [.accountLimits])
        try await c.db.run("DROP TRIGGER stop"); for _ in 0..<6 { await round(e, 60) }
        #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 30); #expect(p.asked == 2)
        #expect(c.db.saving.failures.isEmpty)
        let saved = try await c.db.run("SELECT asked_at,read_at FROM usage_account WHERE id=?", [.text(who.id)]).first; #expect(saved?["read_at"]?.double == at.timeIntervalSince1970 && saved?["asked_at"]?.double == at.timeIntervalSince1970)
    }
    /// Refusals that could not be saved are refusals all the same: each wait is twice the one before, on the full drive and after it. And a sign-in that is new on a full drive is not asked every round.
    @Test func refusalsOnAFullDriveAddUp() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e); #expect(p.asked == 1); p.set(.refused("Asked too often."))
        for _ in 0..<80 where p.asked == 1 { await round(e, 60) }; #expect(p.asked == 2); try await c.db.run("CREATE TRIGGER stop BEFORE INSERT ON sample BEGIN SELECT RAISE(ABORT,'full'); END")
        var at = clock.now; for wait in [30.0, 60, 120] { let n = p.asked; for _ in 0..<300 where p.asked == n { await round(e, 60) }; #expect(p.asked == n + 1 && clock.now.timeIntervalSince(at) >= wait * 60, "\(clock.now.timeIntervalSince(at) / 60) minutes"); at = clock.now }
        try await c.db.run("DROP TRIGGER stop"); for _ in 0..<6 { await round(e, 60) }; #expect(try await c.db.run("SELECT refusals FROM usage_account WHERE id=?", [.text(who.id)]).first?["refusals"]?.int == 4)
        let new = FakeProbe(Identity(provider: .claude, email: "kim@example.com", organisationID: "o7", organisation: "Barn", plan: "pro"), read(5, resetIn: 17_000)), (f, d) = try engine([]); await round(f)
        try await d.db.run("CREATE TRIGGER stop BEFORE INSERT ON usage_account BEGIN SELECT RAISE(ABORT,'full'); END"); let clock = clock, g = UsageEngine(d, probes: { _ in [new] }, clock: { clock.now }); for _ in 0..<12 { await round(g, 300) }
        #expect((1...5).contains(new.asked), "\(new.asked) questions in an hour")
    }

    /// Whoever asks for figures of now gets no more in 24 hours than the setting stands for.
    @Test func theDayHasAnEndForWhoeverAsks() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e); #expect(p.asked == 1)
        for i in 1...95 { try await c.db.record(UsageStore.series(who.id, "5h"), nil, at: clock.now - Double(i) * 800, src: "failed") }
        clock.pass(200); try await use(c.db, 10); #expect(await !e.askUsed() && p.asked == 1, "96 in 24 hours: \(p.asked)")
        try await c.db.run("DELETE FROM sample WHERE src='failed' AND at<?", [.real(clock.now.timeIntervalSince1970 - 70_000)]); clock.pass(1); try await use(c.db, 10); #expect(await e.askUsed() && p.asked == 2)
    }

    /// The beat of a quiet account takes one step in each index, whatever was counted before. Four hundred thousand requests are about two months of heavy work.
    @Test func aQuietBeatReadsOneRequest() async throws {
        let (_, c) = try engine([]), id = who.id, now = clock.now; try await tables(c.db, id)
        try await c.db.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<400000) INSERT INTO usage_request(at,provider,chat,account,new_input,cache_read,write_5m,write_1h,output) SELECT ?1-i*13.0,1,i%900,i%4,900,90000,4000,0,700 FROM n", [.real(now.timeIntervalSince1970)])
        for i in 0..<12 { try await c.db.record(UsageStore.series(id, "5h"), 40 - Double(i), at: now - 300 - Double(i) * 900, src: "claude get_usage") }
        try await c.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, to: now)), as: UTF8.self))
        let t = try await WorkSince.tables(c.db), a = AccountRow(id: id, provider: .claude, windows: [five(40)], source: "claude get_usage", readAt: now - 300, askedAt: now - 300)
        func visits(_ f: @Sendable (isolated Database) throws -> Void) async throws -> Int {
            let v = StatementVisits(); await c.db.watch(v); do { try await c.db.reading(f) } catch { await c.db.watch(nil); throw error }; await c.db.watch(nil)
            try #require(v.loops > 0, "This SQLite does not say what it reads."); return v.rows.values.reduce(0, +)
        }
        let quiet = try await visits { _ = try WorkSince.newest(t, now: now, $0) }, look = try await visits { _ = try WorkSince.of(a, read: now - 300, unnamed: true, t, now: now, $0) }
        #expect(quiet <= 2, "\(quiet) rows"); #expect(look < 4000, "\(look) rows: the last three hours, not the table")
        let began = ContinuousClock.now; for _ in 0..<1000 { _ = try await WorkSince.newest(t, now: now, c.db) }; let one = (ContinuousClock.now - began) / 1000
        let again = ContinuousClock.now; for _ in 0..<20 { _ = try await c.db.reading { try WorkSince.of(a, read: now - 300, unnamed: true, t, now: now, $0) } }; print("COST 400,000 requests: a quiet beat \(one), \(quiet) rows. A look after something new \((ContinuousClock.now - again) / 20), \(look) rows.")
    }

    /// The engine asks again after enough work, on the beat and not at the next round, and only the account it is about.
    @Test func workBringsTheNextLookForward() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e)
        func minutes(_ n: Int, _ size: Int64) async throws { for i in 1...n { clock.pass(60); if i % 5 == 1 { try await use(c.db, size * 5) }; await round(e) } }
        p.set(read(13, resetIn: 16_000)); try await minutes(15, 1000); #expect(p.asked == 2, "one reading says nothing of what a point takes: \(p.asked)")
        p.set(read(16, resetIn: 15_000)); try await minutes(15, 1000); #expect(p.asked == 3, "three points in a quarter of an hour: once in it, \(p.asked)")
        // Four times as fast, about a point a minute: at once, and then five minutes apart.
        p.set(read(22, resetIn: 14_000)); try await minutes(8, 4000); #expect(p.asked == 5, "\(p.asked)")
        // Nobody has used it since: the figure holds, and is looked at once in an hour.
        for _ in 0..<13 { try await cover(c.db); await round(e, 60) }; #expect(p.asked == 5, "\(p.asked)"); for _ in 0..<12 { try await cover(c.db); await round(e, 300) }; #expect(p.asked == 6, "\(p.asked)")
    }

    /// While an account is in use its name comes with the limits. So another sign-in is seen within ten minutes, and nothing of the new account is given to the old one.
    @Test func anotherSignInWhileInUseIsSeenWithTheNextLook() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), other = Identity(provider: .claude, email: "kim@example.com", organisationID: "o7", organisation: "Barn", plan: "pro"); p.mark("0")
        let (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e); var seen: Int?, before = 0
        for i in 1...20 {
            clock.pass(60); if i % 5 == 1 { try await use(c.db, 1000) }; p.mark("\(i)")          // Claude Code writes its file while it works
            if i == 6 { p.set(.account(other)); p.set(read(70, resetIn: 9000)) }
            let all = await round(e); if seen == nil, all.first(where: { $0.id == other.id })?.signedInOn.isEmpty == false { seen = i; before = p.looked }
            #expect(all.first { $0.id == who.id }?.limits.value?.first?.usedPercent == 10)
        }
        #expect(seen == 10 && before == 2, "seen after \(seen ?? 0) minutes, with \(before) programs")
    }

    /// Whoever asks for figures of now gets them read once, and only where something was used since.
    @Test func askingForNowAsksOnce() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); try await tables(c.db, who.id); await round(e); #expect(p.asked == 1)
        await round(e, 400); #expect(await !e.askUsed() && p.asked == 1, "nobody used it since: the figure holds")
        try await use(c.db, 10); clock.pass(1); p.set(read(12, resetIn: 16_000)); async let a = e.askUsed(), b = e.askUsed(); let both = await [a, b]; #expect(both.contains(true) && p.asked == 2, "two who ask share one check: \(p.asked)")
        #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 12)
        // Within three minutes it is not asked again, also not after more work.
        clock.pass(100); try await use(c.db, 10); #expect(await !e.askUsed() && p.asked == 2); clock.pass(80); #expect(await e.askUsed() && p.asked == 3)
        // The newest use is known, for whoever wants to say that a figure is behind.
        clock.pass(60); try await use(c.db, 10); #expect(await e.lastUse()[who.id] == clock.now - 1)
        // A refusal is respected.
        p.set(.refused("Claude refused the check: asked too often.")); clock.pass(200); try await use(c.db, 10); _ = await e.askUsed(); #expect(p.asked == 4); clock.pass(400); try await use(c.db, 10); #expect(await !e.askUsed() && p.asked == 4)
    }
}
