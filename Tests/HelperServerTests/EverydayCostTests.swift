import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// What an ordinary quarter of a minute costs, counted: writes, reads of the database and questions to the token counter.
struct EverydayCostTests {
    private static func ssd(_ free: Double) -> DriveInfo { World.drive("ssd", "SSD", .external, free: free) }
    /// Every line of `server_drive` that is written from now on.
    private static func countDriveWrites(_ db: Database) async throws {
        try await db.run("CREATE TABLE written(id TEXT)")
        for e in ["INSERT", "UPDATE"] { try await db.run("CREATE TRIGGER t\(e) AFTER \(e) ON server_drive BEGIN INSERT INTO written VALUES(new.id); END") }
    }
    private static func written(_ db: Database) async throws -> [String] { try await db.run("SELECT id FROM written ORDER BY rowid").compactMap { $0["id"]?.string } }

    @Test func drivesThatStayAsTheyAreAreWrittenOnce() async throws {
        let r = try await Rig(), at = Mutable(Moment.now()); defer { r.done() }; let hub = r.hub, db = r.ctx.db
        await hub.setClocks { at.value }; try await Self.countDriveWrites(db)
        r.w.drives = [r.w.drives[0], Self.ssd(100)]; await hub.refreshDrives(); #expect(try await Set(Self.written(db)) == ["int", "ssd"])
        // Twenty beats, in which the free space moves as it does while somebody works.
        for i in 1...20 { r.w.drives[1] = Self.ssd(100 - Double(i)); at.value = at.value.later(15); await hub.refreshDrives() }
        #expect(try await Self.written(db).count == 2)
        // Who asks gets the last look all the same.
        let now = try await hub.seenDrives().first { $0.id == "ssd" }; let seen = try #require(now)
        #expect(abs(seen.spareGB - Double(Self.ssd(80).spareBytes) / 1e9) < 0.001 && abs(seen.seen.timeIntervalSinceNow) < 5)
        // Ten minutes after the last save it goes to the disk again.
        at.value = at.value.later(301); await hub.refreshDrives(); #expect(try await Self.written(db).count == 4)
    }
    @Test func aDriveThatGoesIsWrittenWithItsLastLook() async throws {
        let r = try await Rig(); defer { r.done() }; let hub = r.hub, db = r.ctx.db
        r.w.drives = [r.w.drives[0], Self.ssd(100)]; await hub.refreshDrives(); r.w.drives[1] = Self.ssd(70); await hub.refreshDrives()
        try await Self.countDriveWrites(db); let last = Date(); try await Task.sleep(for: .milliseconds(30))
        r.w.drives = [r.w.drives[0]]; await hub.refreshDrives(); await hub.refreshDrives()
        #expect(try await Self.written(db).filter { $0 == "ssd" }.count == 1)
        let row = try #require(try await db.run("SELECT seen,spare FROM server_drive WHERE id='ssd'").first)
        let seen = try #require(row["seen"]?.double), spare = try #require(row["spare"]?.double)
        #expect(seen <= last.timeIntervalSince1970 && abs(spare - Double(Self.ssd(70).spareBytes) / 1e9) < 0.001)
        // It comes back under another name: known at once.
        var back = Self.ssd(70); back.label = "Films"; r.w.drives.append(back); await hub.refreshDrives()
        #expect(try await db.run("SELECT label FROM server_drive WHERE id='ssd'").first?["label"]?.string == "Films")
    }
    /// A network drive is seen from two Macs, which look in turn.
    @Test func aDriveOfTwoMacsIsNotWrittenByEachInTurn() async throws {
        let r = try await Rig(); defer { r.done() }; let hub = r.hub, db = r.ctx.db, nas = World.drive("nas", "UNAS", .network, free: 900)
        r.w.drives.append(nas); var mini = MacSnapshot(id: "mini", title: "Mini", takenAt: Date(), state: .live); mini.drives = [nas]; r.w.peers = [mini]
        await hub.refreshDrives(); await hub.refreshPeers(); try await Self.countDriveWrites(db)
        for _ in 0..<5 { await hub.refreshDrives(); await hub.refreshPeers() }
        #expect(try await Self.written(db).isEmpty); #expect(try await hub.seenDrives().first { $0.id == "nas" }?.mac == "mini")
    }
    @Test func aStopSavesTheLastLookAtTheDrives() async throws {
        let r = try await Rig(); defer { r.done() }; let hub = r.hub
        await hub.refreshDrives(); r.w.drives[0] = World.drive("int", "Macintosh HD", .internal, free: 33); await hub.refreshDrives(); await hub.settle()
        let row = try await r.ctx.db.run("SELECT spare FROM server_drive WHERE id='int'").first, spare = try #require(row?["spare"]?.double)
        #expect(abs(spare - Double(r.w.drives[0].spareBytes) / 1e9) < 0.001)
    }
    @Test func theRequestsAreReadOnceForAllThatAskInOneBeat() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let hub = r.hub, before = await hub.needReads
        for _ in 0..<3 { await hub.refreshDrives(); await hub.refreshStorage(); await hub.refreshAccounts(); await hub.refreshPeers() }
        #expect(await hub.needReads == before); #expect(await hub.needDesk().state == .live)
        // One that is settled by a look goes at once.
        let n = try await hub.needs.raise(.init(text: "Attach the SSD", asker: .init(key: "s", isCertain: true, by: "claude", via: nil, claimed: false), condition: .init(kind: .drive, id: "ssd"))).item
        await hub.reloadNeeds(); #expect(await hub.needDesk().state == .live)
        r.w.drives.append(Self.ssd(100)); await hub.refreshDrives()
        #expect(try await hub.needs.open().contains { $0.item.id == n.id } == false); #expect(await hub.needReads == before + 2)
    }
    @Test func oneBeatWorksOutTheIconOnce() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let w = IconSignalWriter(hub: r.hub, file: Paths.iconSignal(in: r.folder)); w.start(); defer { w.stop() }
        #expect(try await soon { w.looks == 1 }); try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<5 { await r.hub.refreshHost(); await r.hub.refreshAgents(); await r.hub.refreshDrives(); await r.hub.refreshStorage() }
        try await Task.sleep(for: .seconds(1)); #expect((2...3).contains(w.looks), "\(w.looks)")
    }
    /// The look, facts.json and the icon of one beat are made from one picture. Whatever is written, and a reading that grows old, makes a new one.
    @Test func theJobsOfOneBeatShareOnePicture() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let hub = r.hub, before = await hub.drawings
        await hub.look(); let one = await hub.pictureOfBeat(); _ = await hub.icon(); #expect(await hub.drawings <= before + 2)      // the first look can save the room, which writes nothing in the picture
        let whole = await hub.facts(); #expect(Hub.forAnyReader(one).macs.map(\.id) == whole.macs.map(\.id) && Hub.forAnyReader(one).events == whole.events)
        let seen = await hub.drawings; await hub.log("agent", "An agent started."); #expect(await hub.pictureOfBeat().events.first?.text == "An agent started."); #expect(await hub.drawings == seen + 1)
        r.w.drives.append(Self.ssd(100)); await hub.refreshDrives(); #expect(await hub.pictureOfBeat().macs[0].drives.contains { $0.id == "ssd" })
    }
    /// The counter's whole record is hundreds of thousands of requests long.
    @Test func theCounterIsAskedForFirstUsesOnlyWhenAModelIsNew() async throws {
        final class Runs: RunPaging, ModelUses, @unchecked Sendable {
            let asked = Counter(), now: Date; var models: [String], from = Date.distantFuture
            init(_ now: Date) { self.now = now; models = ["claude-opus-5-6"] }
            func runPage(from: Date, after: String?, limit: Int) async throws -> RunPage { self.from = from; return RunPage(runs: [], total: 0, inputTokens: 0, outputTokens: 0, next: nil) }
            func firstUses() async throws -> [FirstUse] { asked.add(); return models.map { FirstUse(tool: .claude, model: $0, version: nil, at: now.addingTimeInterval(-900), reported: true) } }
        }
        let r = try await Rig(); defer { r.done() }; let db = r.ctx.db, now = Date(), uses = Runs(now), w = ToolWatch(places: SetupPlaces(home: r.folder.path, apps: r.folder.path + "/apps", bins: []), db: db)
        func note(_ minutes: Double) async throws { try await w.noteUse(uses, uses: uses, now: now.addingTimeInterval(minutes * 60)) }
        try await db.run("CREATE TABLE IF NOT EXISTS usage_request(key INTEGER PRIMARY KEY, at REAL NOT NULL, provider INTEGER NOT NULL, model INTEGER NOT NULL, mac INTEGER NOT NULL)")
        try await db.run("CREATE INDEX IF NOT EXISTS usage_request_at ON usage_request(at)")
        try await db.run("CREATE TABLE IF NOT EXISTS usage_hour(hour INTEGER NOT NULL, provider INTEGER NOT NULL, model INTEGER NOT NULL, mac INTEGER NOT NULL)"); try await db.run("CREATE TABLE IF NOT EXISTS usage_dirty(hour INTEGER PRIMARY KEY)")
        try await db.run("CREATE TRIGGER IF NOT EXISTS usage_new AFTER INSERT ON usage_request BEGIN INSERT INTO usage_dirty VALUES(CAST(new.at/3600 AS INTEGER)*3600) ON CONFLICT DO NOTHING; END")
        func addUp() async throws { try await db.run("DELETE FROM usage_hour WHERE hour IN (SELECT hour FROM usage_dirty)"); try await db.run("INSERT INTO usage_hour SELECT DISTINCT d.hour,provider,model,mac FROM usage_dirty d JOIN usage_request ON at>=d.hour AND at<d.hour+3600"); try await db.run("DELETE FROM usage_dirty") }
        func request(_ model: Int, _ minutes: Double) async throws { try await db.run("INSERT INTO usage_request(at,provider,model,mac) VALUES(?,1,?,1)", [.real(now.timeIntervalSince1970 + minutes * 60), .int(Int64(model))]) }
        try await request(1, -5); try await note(0); #expect(uses.asked.count == 1)
        for i in 1...10 { try await request(1, Double(i) * 31 - 1); if i % 2 == 0 { try await addUp() }; try await note(Double(i) * 31) }
        #expect(uses.asked.count == 1, "the same model again is nothing new")
        // Another one, perhaps in the middle of a chat, where the list of chats does not name it.
        uses.models.append("claude-sonnet-5-6"); try await request(2, 340); try await note(341); #expect(uses.asked.count == 2)
        #expect(try await w.log(mac: "a", title: "A", from: .distantPast).used.map(\.value).sorted() == ["claude-opus-5-6", "claude-sonnet-5-6"])
        try await request(2, 370); try await note(372); #expect(uses.asked.count == 2)
        // An old chat that is counted late, as on a new Mac: at the next look, whether its hours are added up yet or not.
        uses.models.append("claude-haiku-5"); try await request(3, -20 * 1440); try await note(403); #expect(uses.asked.count == 3); #expect(uses.from < now.addingTimeInterval(-29 * 86_400))
        #expect(try await w.log(mac: "a", title: "A", from: .distantPast).used.contains { $0.value == "claude-haiku-5" })
        try await request(4, -19 * 1440); try await addUp(); try await note(434); #expect(uses.asked.count == 4)
        // A model that is known, from before its first hour so far. After that, more of the same is nothing new.
        try await request(1, -21 * 1440); try await note(465); #expect(uses.asked.count == 5); #expect(uses.from < now.addingTimeInterval(-29 * 86_400), "versions too are looked for from the beginning again")
        try await request(1, -20 * 1440); try await addUp(); try await note(496); #expect(uses.asked.count == 5); #expect(uses.from > now)
        // Once a day the whole record all the same: an old chat can be read late.
        try await note(1500); #expect(uses.asked.count == 6)
        // A counter that cannot be read is asked, since nothing new was not seen.
        try await db.run("DROP TABLE usage_request"); try await note(1535); #expect(uses.asked.count == 7)
    }
    @Test func whatWasClearedIsLookedAtOnceAnHour() async throws {
        let r = try await Rig(), at = Mutable(Date()); defer { r.done() }; let s = RecordsStore(db: r.ctx.db, base: r.folder, clock: { at.value })
        for _ in 0..<30 { await s.purgeOld(); at.value += 60 }; #expect(await s.looks == 1)
        at.value += 3600; await s.purgeOld(); #expect(await s.looks == 2)
        at.value -= 86400; await s.purgeOld(); #expect(await s.looks == 3)      // the clock was set back
    }
    /// A report of thirty days took four seconds of the processor and 37 MB of temporary files, every ten minutes, for a list of names.
    @Test func theNamesOfModelsInUseNeedNoReport() async throws {
        let r = try await Rig(); defer { r.done() }; let db = r.ctx.db, now = Date().timeIntervalSince1970
        #expect(await ModelsInUse.names(in: db, since: .distantPast) == nil, "nothing is counted here, which is not the same as no models")
        try await db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY, text TEXT NOT NULL UNIQUE)"); try await db.run("CREATE TABLE usage_hour(hour INTEGER NOT NULL, model INTEGER NOT NULL)")
        for (i, n) in ["", "amber", "blue", "claude"].enumerated() { try await db.run("INSERT INTO usage_name VALUES(?,?)", [.int(Int64(i)), .text(n)]) }
        for (h, m) in [(1.0, 0), (1, 1), (2, 1), (40 * 24, 2)] { try await db.run("INSERT INTO usage_hour VALUES(?,?)", [.int(Int64(now - h * 3600)), .int(Int64(m))]) }
        let reports = Counter(), models = ModelsInUse(Asked(base: FakeHistory(w: r.w), n: reports), names: { await ModelsInUse.names(in: db, since: $0) })
        #expect(try await soon { await models.known() == ["amber"] }); #expect(reports.count == 0)
        // Before anything is counted the report is made, as for `catalogue check`.
        let empty = ModelsInUse(Asked(base: FakeHistory(w: r.w), n: reports)); #expect(try await soon { await empty.known() != nil }); #expect(reports.count == 1)
    }
    @Test func theNamesOfModelsAreReadAgainAfterTheClockWasPutBack() async throws {
        let r = try await Rig(); defer { r.done() }; let asked = Counter(), models = ModelsInUse(FakeHistory(w: r.w), names: { _ in asked.add(); return ["amber"] })
        #expect(try await soon { await models.known() == ["amber"] }); #expect(asked.count == 1)
        await models.age(by: -3600); _ = await models.known(); #expect(try await soon { asked.count == 2 })
    }
    /// The oldest that another Mac can find this one's count, at rest on both sides and slowed on either: on battery, warm or busy.
    @Test func aCountIsStillCurrentForEveryOtherMac() throws {
        var c = Config(macID: "a", macTitle: "A"); let beat = Beat.rest + 3, delay = UsageCoverage.Mac.delay
        for here in [false, true] { for there in [false, true] {
            let count = try #require(Scheduler.cadence("usage", c, slow: here)), ask = try #require(Scheduler.cadence("usage-peers", c, slow: there))
            #expect(count + beat + ask + beat < delay, "slowed here \(here), there \(there): \(count) and \(ask)")
            #expect(2 * (count + beat) < delay, "one count that fails is not yet tokens that stand still")
        } }
        #expect(Scheduler.cadence("usage", c, slow: false) == 300 && Scheduler.cadence("usage-peers", c, slow: false) == 300)
        c.choose(.chats, "120"); #expect(Scheduler.cadence("usage", c, slow: false) == 120 && Scheduler.cadence("usage", c, slow: true) == 360, "the owner's own choice")
        c.choose(.chats, "600"); #expect(Scheduler.cadence("usage", c, slow: false) == 600 && Scheduler.cadence("usage", c, slow: true) == 900)
    }
}
/// Counts how often the list of chats is asked for.
private struct Asked: HistoryService { let base: FakeHistory, n: Counter
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { n.add(); return [] }; func claim(run: String, outcome: String, text: String) async throws {}
    func week(ending: Date) async throws -> WeekReview { try await base.week(ending: ending) }
}
private final class Mutable<T: Sendable>: @unchecked Sendable { private let lock = NSLock(); private var v: T; init(_ v: T) { self.v = v }; var value: T { get { lock.withLock { v } } set { lock.withLock { v = newValue } } } }
private extension Moment { func later(_ s: Double) -> Moment { Moment(wall: wall.addingTimeInterval(s), all: all + s, awake: awake + s) } }
