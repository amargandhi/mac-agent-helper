import Darwin
import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// What the helper does while agents are open but quiet, counted.
struct RestTests {
    // MARK: Keep awake in one look
    private struct OneLook: PowerService, AwakeBeating {
        let p: FakePower, beats = Counter(), ticks = Counter(), looks = Counter()
        func beat(agentsBusy: Bool) async -> (ended: [Hold], status: AwakeStatus) { beats.add(); return (await p.tick(agentsBusy: agentsBusy), await p.status()) }
        func status() async -> AwakeStatus { looks.add(); return await p.status() }
        func tick(agentsBusy: Bool) async -> [Hold] { ticks.add(); return await p.tick(agentsBusy: agentsBusy) }
        func setMode(_ m: AwakeMode, until: Date?) async throws { try await p.setMode(m, until: until) }
        func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold { try await p.hold(id: id, reason: reason, by: by, who: who, proof: proof, pid: pid, until: until, agent: agent) }
        func holdOwner(_ id: String) async -> String? { await p.holdOwner(id) }
        func release(_ id: String) async throws -> Hold { try await p.release(id) }
    }
    @Test func aBeatReadsTheHoldsAndTheStatusOnce() async throws {
        let w = World(), power = OneLook(p: FakePower(w: w)), r = try await Rig(power: power); defer { r.done() }; let hub = r.hub, now = Date()
        w.ended = [Hold(id: "h_1", reason: "render", by: "claude", proof: "process", pid: nil, startedAt: now - 60, until: now)]; w.mode = .off
        await hub.refreshAwake(tick: true)
        #expect(power.beats.count == 1 && power.ticks.count == 0 && power.looks.count == 0); #expect(await hub.awake.value?.mode == .off)
        await hub.refreshAwake(tick: true); #expect(power.beats.count == 2)
        #expect(await hub.pictureOfBeat().events.count { $0.text.contains("h_1") } == 1, "each end is told once")
        // Outside a beat nothing is ended, so only the status is read.
        await hub.refreshAwake(); #expect(power.looks.count == 1 && power.beats.count == 2 && power.ticks.count == 0)
        // The last beat's question is still open: the status is asked for by itself, and the tick is not made a second time.
        let open = await hub.inflight.begin("power-tick", after: 8); #expect(open != nil); w.mode = .auto; await hub.refreshAwake(tick: true)
        #expect(power.beats.count == 2 && power.ticks.count == 0 && power.looks.count == 2); #expect(await hub.awake.value?.mode == .auto)
    }

    // MARK: How far the tokens are counted
    private struct Counts: HistoryService, UsageCounting {
        func countUsage(deadline: TimeInterval) async -> Bool { true }
        func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport { throw Failure(.failed, "not here") }
        func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "not here") }
        func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
        func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}
        func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
        func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
        func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
        func week(ending: Date) async throws -> WeekReview { throw Failure(.failed, "not here") }
    }
    /// facts.json, the look and the icon share one picture, so what stands still is noted before it is drawn.
    @Test func theFactsOfABeatSayHowFarTheTokensAreCountedInThatBeat() async throws {
        let r = try await Rig(history: Counts()); defer { r.done() }; await r.fill(); let hub = r.hub, file = r.folder.appending(path: "facts-rest.json"), to = Date(timeIntervalSince1970: 1_790_000_000)
        let s = Scheduler(hub: hub, router: r.server.router, services: r.services, facts: file, starts: nil); defer { s.stop() }
        try await r.ctx.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "pro", title: "Pro", complete: true, to: to)), as: UTF8.self))
        func still() throws -> [StandsStill] { try Wire.decoder().decode(FleetSnapshot.self, from: Data(contentsOf: file)).macs[0].still ?? [] }
        // In an ordinary beat nobody says how far, so nobody asks.
        hub.standing.ended("usage", .well, left: 0); #expect(!hub.standing.needsCoverage()); await s.recordFacts(); #expect(try !still().contains { $0.part == "tokens" })
        hub.standing.ended("usage", .well, left: 0, now: .now - .seconds(UsageCoverage.Mac.delay + 60)); #expect(hub.standing.needsCoverage())
        // The next beat: a picture is shared for a second at most.
        try FileManager.default.removeItem(at: file); try await Task.sleep(for: .seconds(1.1)); await s.recordFacts()
        #expect(try still().first { $0.part == "tokens" }?.upTo == to, "in the file of this beat, not of the next one")
    }
    /// It is asked for a little before it counts, and at once when the count is left alone.
    @Test func theCountIsAskedForBeforeItStandsStill() {
        let start = SuspendingClock.now, s = Standing(InFlight(), now: start); s.watch(nil, counts: true); let late = UsageCoverage.Mac.delay
        #expect(!s.needsCoverage(start + .seconds(late - 200))); #expect(s.needsCoverage(start + .seconds(late - 60))); #expect(s.standing(start + .seconds(late - 60)).isEmpty)
        s.ended("usage", .well, left: 0, now: start + .seconds(late)); #expect(!s.needsCoverage(start + .seconds(late + 60)))
        s.ended("usage", .timeout, left: 1, now: start + .seconds(late + 60)); #expect(s.needsCoverage(start + .seconds(late + 61)))
        // How far it was the last time says nothing about the next: a count that went well ends that, and until a beat has asked again it is not known.
        s.counted(to: Date(timeIntervalSince1970: 1)); s.ended("usage", .well, left: 0, now: start + .seconds(late + 120)); s.ended("usage", .timeout, left: 1, now: start + .seconds(late + 720))
        let stands = s.standing(start + .seconds(late + 721)); #expect(stands.map(\.part) == ["tokens"] && stands.first?.upTo == nil, "\(stands)")
        let none = Standing(InFlight(), now: start); none.watch(nil, counts: false); #expect(!none.needsCoverage(start + .seconds(late * 9)), "a helper that counts nothing asks nothing")
    }

    // MARK: One picture for a beat
    @Test func thePictureIsDrawnAgainWhenItIsOld() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let hub = r.hub
        // Nothing is written meanwhile. A second is enough, whatever the readings say.
        func drawn(after s: Double) async throws -> Int { _ = await hub.pictureOfBeat(); let n = await hub.drawings; if s > 0 { try await Task.sleep(for: .seconds(s)) }; _ = await hub.pictureOfBeat(); return await hub.drawings - n }
        var once = false; for _ in 0..<20 where !once { once = try await drawn(after: 0) == 0 }      // something may still be written after the start
        #expect(once); #expect(try await drawn(after: 1.1) >= 1)
        // A limit runs out: what was drawn before that moment is not shown after it.
        var a = AccountUsage(id: "claude/a", provider: .claude, email: nil, organisation: nil, plan: "Max", displayName: "a", signedInOn: ["pro"], limits: Reading([LimitWindow(id: "week", title: "Week", usedPercent: 50, resetsAt: Date() + 0.4, durationSeconds: 604_800)], state: .live, at: Date(), source: "test"))
        a.ordinaryUsageAllowed = true; r.w.accounts = [a]; await hub.refreshAccounts()
        #expect(try await drawn(after: 0.5) >= 1)
    }

    // MARK: The icon
    /// A beat says when it is over, so nobody waits for the time to be up: that would wake the Mac once more in every beat.
    @Test func theIconIsWorkedOutWhenTheBeatIsOver() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let hub = r.hub, w = IconSignalWriter(hub: hub, file: Paths.iconSignal(in: r.folder), together: 60); w.start(); defer { w.stop() }
        let s = Scheduler(hub: hub, router: r.server.router, services: r.services, facts: r.folder.appending(path: "facts-rest.json"), starts: nil); defer { s.stop() }
        #expect(try await soon { w.looks == 1 }); try await Task.sleep(for: .milliseconds(500)); let before = (looks: w.looks, late: w.late)
        for _ in 0..<4 {
            await hub.refreshHost(); await hub.refreshAgents(); #expect(try await soon { hub.beatEnd.isAwaited }); let n = w.looks
            await hub.refreshDrives(); await s.recordFacts(); #expect(try await soon { w.looks == n + 1 })
        }
        #expect(w.looks == before.looks + 4); #expect(w.late == before.late, "the time was waited out \(w.late - before.late) times")
        // A change outside a beat is still shown, after its moment.
        w.stop(); let v = IconSignalWriter(hub: hub, file: Paths.iconSignal(in: r.folder)); v.start(); defer { v.stop() }; #expect(try await soon { v.looks == 1 })
        await hub.refreshHost(); #expect(try await soon { v.late >= 1 && v.looks >= 2 })
    }
    @Test func theEndOfABeatIsWaitedForOnce() async throws {
        let b = BeatEnd(); #expect(await b.wait(0.02) == false); b.say(); #expect(await b.wait(0.02) == false, "an end from before is not the next one")
        async let one = b.wait(60); #expect(try await soon { b.isAwaited }); b.say(); #expect(await one); #expect(!b.isAwaited)
        let t = Task { await b.wait(60) }; #expect(try await soon { b.isAwaited }); t.cancel(); #expect(await t.value == false)
    }

    // MARK: Drives and Xcode
    private func mount(_ place: String, _ flags: Int32, _ type: String = "apfs", free: UInt64 = 1_000) -> statfs {
        var m = statfs(); m.f_flags = UInt32(bitPattern: flags); m.f_bsize = 1_000_000; m.f_bavail = free
        withUnsafeMutableBytes(of: &m.f_mntonname) { $0.copyBytes(from: Array(place.utf8)) }; withUnsafeMutableBytes(of: &m.f_fstypename) { $0.copyBytes(from: Array(type.utf8)) }; return m
    }
    /// This Mac's own drives need no program of their own. A network drive does: only trying it shows whether it answers, and that can hang.
    @Test func ownDrivesAreReadFromTheKernelsList() async throws {
        let root = mount("/", MNT_LOCAL | MNT_ROOTFS), hidden = mount("/System/Volumes/Data", MNT_LOCAL | MNT_DONTBROWSE), auto = mount("/net", 0, "autofs"), nas = mount("/Volumes/UNAS", 0, "smbfs")
        #expect(CanWatch.ownDrives([root, hidden, nas]) == nil)
        #expect(CanWatch.ownDrives([root, hidden, auto])?.map(\.isNone) == [true])
        let now = Date(), v = try #require(CanWatch.ownDrives([root, mount("/Volumes/My \"SSD\"", MNT_LOCAL, free: 61_000), mount("/Volumes/Disc", MNT_LOCAL | MNT_RDONLY, "cd9660", free: 0)], now: now))
        #expect(v.map(\.place) == ["/Volumes/My \"SSD\"", "/Volumes/Disc"]); #expect(v.allSatisfy { $0.answer == .yes && $0.at == now && $0.from == "helper" && $0.topic == "drives" })
        #expect(v[0].title == "Drive \"My \\\"SSD\\\"\"" && v[0].why == "61 GB free, on this Mac." && v[1].why.hasSuffix("free, on this Mac, read only."), "\(v.map(\.title)) \(v.map(\.why))")
        #expect(!CanWatch.mounts().isEmpty)
        // The program is started for the network drive only.
        let started = Counter(); func ask(_ mounts: [statfs]) async -> Int? { let own = CanWatch.ownDrives(mounts); return await CanWatch.drivesProbe(own: { own }, worker: { started.add(); return [] })()?.count }
        #expect(await ask([root, mount("/Volumes/SSD", MNT_LOCAL)]) == 1); #expect(started.count == 0); #expect(await ask([root, nas]) == 0); #expect(started.count == 1)
    }
    /// Foundation says /tmp for a home below /private/tmp. That link belongs to macOS, so the mark can be read there too.
    @Test func aHomeBelowPrivateHasAMark() {
        #expect(XcodeMark.home("/tmp/x/home") == "/private/tmp/x/home" && XcodeMark.home("/var/root") == "/private/var/root"); #expect(XcodeMark.home("/Users/a") == "/Users/a" && XcodeMark.home("/tmpx/a") == "/tmpx/a")
        #expect(XcodeMark.runtimeFolders("/tmp/x") == ["/Library/Developer/CoreSimulator/Profiles/Runtimes", "/private/tmp/x/Library/Developer/CoreSimulator/Profiles/Runtimes"])
    }

    // MARK: First use
    private struct Chats: RunPaging {
        let all: [RunRecord]; init(_ r: [RunRecord]) { all = r }
        static func run(_ i: Int, _ model: String, _ version: String, _ at: Date) -> RunRecord { RunRecord(id: "r\(i)", tool: "claude", project: nil, title: "x", startedAt: at, endedAt: at, model: model, effort: nil, inputTokens: 1, outputTokens: 1, promptBy: "owner", claim: nil, verdict: nil, path: "", toolVersion: version) }
        func runPage(from: Date, after: String?, limit: Int) async throws -> RunPage { RunPage(runs: all.filter { ($0.endedAt ?? from) >= from }, total: all.count, inputTokens: 0, outputTokens: 0, next: nil) }
    }
    /// The newest chats are read first. Looked at too early, the first use of a model or version was that of last week, and stood there for a day.
    @Test func theFirstUseWaitsUntilTheChatsAreRead() async throws {
        let r = try await Rig(); defer { r.done() }; let db = r.ctx.db, now = Date(), w = ToolWatch(places: SetupPlaces(home: r.folder.path, apps: r.folder.path + "/apps", bins: []), db: db)
        func days(_ n: Double) -> RunRecord { Chats.run(Int(n), "claude-opus-5-6", "2.1.2", now.addingTimeInterval(-n * 86_400)) }
        func first() async throws -> [Int] { try await w.log(mac: "a", title: "A", from: .distantPast).used.map { Int((now.timeIntervalSince($0.at) / 86_400).rounded()) } }
        try await db.run("CREATE TABLE IF NOT EXISTS usage_file(path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, mark BLOB)"); try await db.run("INSERT INTO usage_file VALUES('/new',10,2,NULL),('/old',-1,1,NULL)")
        try await w.look(); try await w.noteUse(Chats([days(2)]), now: now); #expect(try await first().isEmpty, "one chat is still to be read")
        try await db.run("UPDATE usage_file SET size=10"); try await w.noteUse(Chats([days(2), days(20)]), now: now.addingTimeInterval(60)); #expect(try await first() == [20, 20])
    }
    @Test func aFileThatIsNeverReadHoldsTheFirstUseUpForAnHour() async throws {
        let r = try await Rig(); defer { r.done() }; let db = r.ctx.db, now = Date(), w = ToolWatch(places: SetupPlaces(home: r.folder.path, apps: r.folder.path + "/apps", bins: []), db: db), runs = Chats([Chats.run(1, "claude-opus-5-6", "2.1.2", now.addingTimeInterval(-600))])
        try await db.run("CREATE TABLE IF NOT EXISTS usage_file(path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, mark BLOB)"); try await db.run("INSERT INTO usage_file VALUES('/broken',-1,1,NULL)"); try await w.look()
        for (minutes, uses) in [(0.0, 0), (30, 0), (61, 2)] { try await w.noteUse(runs, now: now.addingTimeInterval(minutes * 60)); #expect(try await w.log(mac: "a", title: "A", from: .distantPast).used.count == uses, "\(minutes) min") }
    }
}
