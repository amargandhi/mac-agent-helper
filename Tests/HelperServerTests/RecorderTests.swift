import Foundation
import SQLite3
import Testing
import HelperCore
@testable import HelperServer

/// Three clocks that a test moves by hand.
final class HandClock: @unchecked Sendable {
    private let lock = NSLock(); private var t = Moment(wall: Date(), all: 100_000, awake: 90_000)
    var now: Moment { lock.withLock { t } }
    func pass(_ s: Double, asleep: Double = 0, set: Double = 0) { lock.withLock { t.wall += s + asleep + set; t.all += s + asleep; t.awake += s } }
}
extension FakeMac: RateMeasuring { func measured() async -> (at: Date, over: TimeInterval)? { w.over.map { (Date(), $0) } } }

@Suite struct RecorderTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func values(_ r: Recorder, _ n: String) -> [Double?] { r.waiting.rows.filter { $0.series == n }.map(\.value) }
    private func count(_ r: Rig) async throws -> Int64 { try await r.ctx.db.run("SELECT COUNT(*) AS n FROM sample").first?["n"]?.int ?? -1 }

    // 1. Memory, then one save.
    @Test func aBeatWithAgentsSavesOnceAMinuteAndOneAtRestOnceInFive() {
        for (resting, step, most) in [(false, 15.0, 61), (true, 57.0, 13)] {
            var r = Recorder(), saves = 0, longest = 0.0, last = 0.0, t = 1000.0
            while t < 4600 { _ = r.begin(Moment(wall: t0 + t, all: t, awake: t), series: []); r.put("a/b", t, at: t0 + t, src: ""); if r.isSaveDue(t, resting: resting) { _ = r.take(); r.ended(nil, now: t); saves += 1; if last > 0 { longest = max(longest, t - last) }; last = t }; t += step }
            #expect(saves <= most && longest <= (resting ? 300 : 60), "\(saves) saves, \(longest) s")
        }
    }
    @Test func readingsWaitInMemoryAndAnAnswerHasThemAllTheSame() async throws {
        let r = try await Rig(); defer { r.done() }; let c = HandClock(); await r.hub.setClocks { c.now }; await r.fill()
        await r.hub.beat(); #expect(try await soon { try await self.count(r) > 0 })
        r.w.agents = [AgentRun(id: "a", pid: 1, tool: "claude", host: "Terminal", project: "Shop", startedAt: nil, cpuPercent: 1, busy: true)]; await r.hub.refreshAgents(); let was = try await count(r); c.pass(15); await r.hub.beat(); try await Task.sleep(for: .milliseconds(200))
        #expect(try await count(r) == was, "it waits for the next save"); #expect(await r.hub.recorder.holds("agents/pro"))
        let a = await r.ask("series", ["names": .array(["agents/pro"]), "to": Wire.value(Date() + 3600)]), s = try Wire.decode([Series].self, from: try #require(a.data)); #expect(s[0].points.last?.value == 1)
        #expect(try await count(r) == was, "an answer writes nothing"); await r.hub.settle(); #expect(try await count(r) > was); #expect(await r.hub.recorder.waiting.isEmpty)
    }
    @Test func whatIsBeingSavedStaysUntilTheDatabaseHasIt() {
        var r = Recorder(); _ = r.begin(Moment(wall: t0, all: 1, awake: 1), series: []); r.put("cpu/a", 1, at: t0, src: ""); #expect(r.take()?.rows.count == 1); #expect(r.take() == nil, "one at a time")
        r.put("cpu/a", 50, at: t0 + 15, src: ""); #expect(r.tail("cpu/a", from: t0, to: t0 + 60).map(\.value) == [1, 50])
        r.ended(.busy, now: 5); #expect(values(r, "cpu/a") == [1, 50]); #expect(!r.isSaveDue(14, resting: false) && r.isSaveDue(15, resting: false))
        _ = r.take(); r.ended(nil, now: 16); #expect(r.waiting.isEmpty && r.trouble == nil && r.failures == 0)
    }
    /// A database that is really full, by SQLite's own word.
    @Test func aFullDiskLosesNothingAndIsNotABusyOne() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let db = r.ctx.db
        let pages = try await db.run("PRAGMA page_count").first?.values.first?.int ?? 0; try await db.run("PRAGMA max_page_count=\(pages)")
        do { for i in 0..<5000 { try await db.record("fill/x", 1, at: Date(timeIntervalSince1970: Double(i))) }; Issue.record("never full") } catch {}
        await r.hub.record(); #expect(await r.hub.recorder.trouble == .full); #expect(await r.hub.recorder.holds("state/pro")); let kept = await r.hub.recorder.waiting.rows.count
        await r.hub.record(); #expect(await r.hub.recorder.waiting.rows.count == kept); #expect(await r.hub.recorder.failures == 2)
        try await db.run("PRAGMA max_page_count=1000000"); #expect(await r.hub.save()); #expect(try await db.points("state/pro", from: .distantPast).count == 1); #expect(await r.hub.recorder.trouble == nil)
    }
    @Test func aBusyFileIsTriedAgainSoon() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let other = try Database(path: r.folder.appending(path: "h.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        await r.hub.record(); #expect(await r.hub.recorder.trouble == .busy); try await other.run("ROLLBACK"); #expect(await r.hub.save()); #expect(try await r.ctx.db.points("state/pro", from: .distantPast).count == 1)
    }
    @Test func eachTroubleHasItsOwnWait() {
        func of(_ c: Int32) -> SaveTrouble { .of(Database.SQLError(description: "", code: c)) }
        #expect(of(SQLITE_FULL) == .full && of(SQLITE_BUSY) == .busy && of(SQLITE_IOERR | 3 << 8) == .io && of(SQLITE_CORRUPT) == .other && SaveTrouble.of(CancellationError()) == .other)
        #expect(SaveTrouble.busy.pause(9) < SaveTrouble.full.pause(1)); #expect(SaveTrouble.io.pause(1) < SaveTrouble.io.pause(4)); #expect(SaveTrouble.io.pause(1000) == 900)
    }
    @Test func theMemoryIsBoundedAndSaysWhatItLost() {
        var r = Recorder(); r.most = 100; _ = r.begin(Moment(wall: t0, all: 1, awake: 1), series: [])
        for i in 0..<400 { r.put("cpu/a", Double(i * 10), at: t0 + Double(i), src: "macos"); r.bound() }
        #expect(r.waiting.rows.count <= 101); #expect(r.waiting.gaps.contains { $0.why == "lost" }); #expect(r.waiting.rows.last?.value == 3990, "the newest stays"); #expect(r.waiting.rows.first?.value == nil, "unknown, not the last value from before")
    }

    // 2. One beat.
    @Test func aDayAtRestWakesOnceAMinuteAndNothingGrowsOlderThanAMinute() {
        for (resting, most, oldest) in [(true, 27.0 * 60, 60.0), (false, 24.0 * 60 * 4.7, 17)] {
            var b = Beat(), t = 5000.0, wakes = 0.0, last: [Int: Double] = [:], worst = 0.0; for (s, after) in [(15.0, 0.0), (15, 0), (30, 0), (15, 6), (60, 75), (300, 60), (900, 40)] { _ = b.add(s, first: t + after, isLook: s == 15) }
            let end = t + 86_400; while t < end {
                for i in b.due(t, heavy: false) { if i == 0, let l = last[0], t > 5400 { worst = max(worst, t - l) }; last[i] = t; b.ended(i) }
                let p = b.pause(t, resting: resting); wakes += 1; t += p.seconds + (Int(wakes) % 3 == 0 ? p.slack : 0) }
            #expect(wakes <= most && worst <= oldest, "\(wakes) wakes, \(worst) s"); #expect(last.count == 7)
        }
    }
    @Test func aJobThatHangsIsNotStartedAgainAndHoldsUpNobody() {
        var b = Beat(); _ = b.add(15, first: 0, isLook: true); _ = b.add(15, first: 0); #expect(b.due(0, heavy: false) == [0, 1]); b.ended(1); #expect(b.due(15, heavy: false) == [1]); b.ended(1); b.ended(0); #expect(b.due(16, heavy: false) == [0])
        b.ended(0); b.hurry(20); #expect(b.due(20, heavy: false) == [0], "news is looked at at once"); b.ended(0); #expect(b.due(35, heavy: true) == [0, 1]); b.ended(0); b.ended(1)
    }
    @Test func onlyAQuietMacWithNobodyAskingRests() async throws {
        let r = try await Rig(peer: Rig.app); defer { r.done() }; let c = HandClock(); await r.hub.setClocks { c.now }; #expect(await !r.hub.isResting(), "nothing is known yet"); await r.fill(); #expect(await r.hub.isResting())
        for _ in 0..<3 { c.pass(65); await r.hub.asked("snapshot", byApp: true); #expect(await r.hub.isResting(), "the app alone, with nothing open") }
        c.pass(3); await r.hub.asked("snapshot", byApp: true); #expect(await !r.hub.isResting(), "a window is open"); c.pass(121); #expect(await r.hub.isResting())
        let woken = Counter(); await r.hub.onWake { woken.add() }; await r.hub.asked("now", byApp: false); #expect(await !r.hub.isResting()); #expect(woken.count == 1); c.pass(121)
        r.w.agents = [AgentRun(id: "a", pid: 1, tool: "claude", host: "Terminal", project: nil, startedAt: nil, cpuPercent: 1, busy: true)]; await r.hub.refreshAgents(); #expect(await !r.hub.isResting())
        r.w.agents = []; await r.hub.refreshAgents(); #expect(await !r.hub.isResting(), "its chats still go out")
    }
    @Test func theRealBeatLooksAndWrites() async throws {
        let r = try await Rig(); defer { r.done() }; try r.server.start(); #expect(try await soon { try await r.ctx.db.points("state/pro", from: .distantPast).isEmpty == false }); #expect(try await soon { FileManager.default.fileExists(atPath: r.folder.appending(path: "facts.json").path) })
        r.server.stop(); await r.server.settle(); #expect(try await r.ctx.db.get("readings.seen") != nil)
    }

    // 3. Counters over the time really measured.
    @Test func aRateCountsFromWhereItWasMeasured() {
        var r = Recorder(); r.rate("cpu/a", 100, at: t0 + 15, over: 15, src: "", step: 2); r.rate("cpu/a", 100, at: t0 + 60, over: 45, src: "", step: 2); r.close()
        #expect(r.waiting.rows.map(\.at) == [t0] && r.waiting.rows[0].value == 100)
        r.rate("cpu/b", 0, at: t0 + 10, over: 10, src: "", step: 2); r.rate("cpu/b", 40, at: t0 + 40, over: 30, src: "", step: 2); r.close(); #expect(values(r, "cpu/b") == [30], "by time, not by looks")
    }
    @Test func theRecordTakesTheMeasuredTime() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.over = 40; await r.fill(); let t = Date(); await r.hub.record()
        let p = try await r.ctx.db.points("cpu/pro", from: .distantPast); #expect(p.count == 1 && p[0].value == 10 && abs(t.timeIntervalSince(p[0].at) - 40) < 5)
    }
    @Test func aFailedLookIsUnknownAndNeverZero() {
        var r = Recorder(); r.rate("cpu/a", 50, at: t0 + 15, over: 15, src: "", step: 2); r.rate("cpu/a", nil, at: t0 + 30, over: nil, src: "", step: 2); r.rate("cpu/a", nil, at: t0 + 45, over: nil, src: "", step: 2); r.rate("cpu/a", 52, at: t0 + 60, over: 15, src: "", step: 2); r.close()
        #expect(values(r, "cpu/a") == [50, nil, 52]); #expect(r.waiting.rows.map(\.at) == [t0, t0 + 30, t0 + 45])
    }

    // 4. Gaps and why.
    @Test func eachSilenceIsAGapWithItsReason() async throws {
        for (asleep, set, passed, why) in [(3600.0, 0.0, 15.0, "sleep"), (0, 7200, 15, "clock"), (0, -7200, 15, "clock"), (0, 0, 600, "late"), (30, 0, 15, "sleep")] {
            let r = try await Rig(); defer { r.done() }; let c = HandClock(); await r.hub.setClocks { c.now }; await r.fill(); await r.hub.record(); let before = c.now.wall
            c.pass(passed, asleep: asleep, set: set); await r.hub.refreshHost(); await r.hub.record(); let g = try await r.hub.gaps(from: .distantPast, to: .distantFuture); #expect(g.map(\.why) == [why], "\(g)")
            let rows = try await r.ctx.db.run("SELECT at,value FROM sample WHERE series='cpu/pro' ORDER BY rowid"); #expect(rows.count == 3 && rows[1]["value"]?.double == nil && abs((rows[1]["at"]?.double ?? 0) - before.timeIntervalSince1970) < 0.01, "\(why) \(rows)")
            #expect(g.allSatisfy { $0.from <= $0.to })
        }
    }
    @Test func nothingIsAGapWhileTheBeatGoesOn() { var r = Recorder(), t = 0.0; for _ in 0..<200 { _ = r.begin(Moment(wall: t0 + t, all: t, awake: t), series: ["cpu/a"]); t += 60 }; #expect(r.waiting.isEmpty) }
    @Test func aRestartIsAGapUpToTheNewHelper() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.record(); let ago = Date().timeIntervalSince1970 - 100; try await r.ctx.db.run("UPDATE sample SET at=?", [.real(ago - 5)]); try await r.ctx.db.set("readings.seen", "\(ago)")
        let again = try await HelperServer(r.ctx, services: r.services, socket: r.socket + "2", facts: r.folder.appending(path: "f2.json"), peers: FakePeers(info: Rig.agent)).hub; await again.refreshHost(); await again.record()
        let g = try await again.gaps(from: .distantPast, to: .distantFuture); #expect(g.map(\.why) == ["helper"] && abs(g[0].from.timeIntervalSince1970 - ago) < 0.01); #expect(try await r.ctx.db.points("state/pro", from: .distantPast).map { $0.value == nil } == [false, true, true])
        let a = await r.ask("series", ["names": .array(["cpu/pro"])]); #expect(try Wire.decode([Series].self, from: try #require(a.data))[0].gaps?.map(\.why) == ["helper"])
    }
    @Test func aLookThatFailedSaysWhichOne() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.record(); r.w.noList = true; await r.hub.refreshDrives(); await r.hub.record(); #expect(await r.hub.recorder.gaps.first?.part == "drives"); r.w.noList = false; await r.hub.refreshDrives(); await r.hub.record()
        let g = try await r.hub.gaps(from: .distantPast, to: .distantFuture); #expect(g.contains { $0.why == "failed" && $0.part == "drives" }); #expect(GapLog.about("disk/pro/int", mac: "pro", g).count == 1 && GapLog.about("disk/mini/x", mac: "pro", g).isEmpty && GapLog.about("cpu/pro", mac: "pro", g).isEmpty)
    }

    // 5. Only news, and every warning line.
    @Test func whatStaysTheSameIsNotWrittenAgainButAWarningLineAlwaysIs() {
        var r = Recorder(); for i in 0..<9 { r.put("gpu/a", 40 + Double(i % 3), at: t0 + Double(i) * 15, src: "", step: 5) }; #expect(values(r, "gpu/a") == [40])
        r.put("gpu/b", 89, at: t0, src: "", step: 5); r.put("gpu/b", 93, at: t0 + 15, src: "", step: 5); r.put("gpu/b", 89, at: t0 + 30, src: "", step: 5); #expect(values(r, "gpu/b") == [89, 93, 89])
        r.put("disk/a/b", 0.04, at: t0, src: "", step: 0.1); r.put("disk/a/b", -0.01, at: t0 + 60, src: "", step: 0.1); #expect(values(r, "disk/a/b") == [0.04, -0.01])
        for (i, v) in [60.0, 60, 97, 60].enumerated() { r.rate("cpu/c", v, at: t0 + Double(i + 1) * 15, over: 15, src: "", step: 2) }; r.close(); #expect(values(r, "cpu/c") == [60, 97, 60], "fifteen seconds over the line are not averaged away")
    }
    /// What draws a value for 200 seconds must not see a hole in one that stays.
    @Test func aValueThatStaysIsWrittenOftenEnoughToBeDrawn() {
        for step in [15.0, 54, 57, 60] { var r = Recorder(), t = 0.0; while t < 7200 { if r.begin(Moment(wall: t0 + t, all: t, awake: t), series: []) { r.put("cpu/a", 5, at: t0 + t, src: "") }; t += step }
            let at = r.waiting.rows.map(\.at); #expect(zip(at.dropFirst(), at).allSatisfy { $0.timeIntervalSince($1) < 200 }, "\(step)"); #expect(at.count < 50, "\(at.count) instead of 120") }
    }
    /// An older helper opens the file, finds what it knows and adds to it.
    @Test func anOlderHelperStillReadsAndWritesTheFile() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.record(); let db = try Database(path: r.folder.appending(path: "h.sqlite").path)
        #expect(try await db.run("PRAGMA table_info(sample)").compactMap { $0["name"]?.string } == ["at", "series", "value", "src"]); #expect(try await db.run("SELECT src FROM sample WHERE series='cpu/pro'").first?["src"]?.string == "macos"); try await db.run("INSERT INTO sample VALUES(?,?,?,?)", [.real(1), .text("cpu/pro"), .real(2), .text("macos")])
    }
}
extension Hub { func setClocks(_ f: @escaping @Sendable () -> Moment) { clocks = f } }
