import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private actor WhileJoining: RunReadings {
    let engine: HistoryEngine, file: URL
    private(set) var visits = 0
    init(_ m: UsageMac) { engine = m.engine; file = m.chats.appending(path: "new.jsonl") }
    func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit] { [] }
    func macDuring(from: Date, to: Date) async -> RunMac? {
        visits += 1
        guard visits == 1 else { return nil }
        #expect(await engine.joinRuns(nil, deadline: 1))
        do {
            try await engine.claim(run: "s1", outcome: "done", text: "Finished the first batch")
            try Data((reply("next", "2026-05-02T10:00:00Z", session: "next") + "\n").utf8).write(to: file)
        } catch { Issue.record(error) }
        return nil
    }
}

/// Notes what the database is set to while runs are joined.
private actor Settings: RunReadings {
    let db: Database; private(set) var seen: [[Int64]] = []
    init(_ db: Database) { self.db = db }
    static func now(_ db: Database) async throws -> [Int64] { [try await db.run("PRAGMA cache_size").first?.values.first?.int, try await db.run("PRAGMA wal_autocheckpoint").first?.values.first?.int].compactMap { $0 } }
    func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit] { [] }
    func macDuring(from: Date, to: Date) async -> RunMac? { if let n = try? await Self.now(db) { seen.append(n) }; return nil }
}

@Suite struct CatchUpTests {
    @Test func thresholds() async throws {
        let m = try await UsageMac(), db = m.context.db, counter = await m.engine.usageCounter()
        #expect(await m.engine.backlog()?.isLeft == true)
        #expect(try await counter.coverage().files == nil)
        try await db.set(HistoryStore.readOnce, "1")
        try await db.transaction { db in for i in 1...200 { try db.run("INSERT INTO run_dirty VALUES(?,1)", [.int(Int64(i))]) } }
        for left in [50, 51] {
            let cover = UsageCoverage.Mac(id: m.id, title: m.id, filesLeft: left)
            try await db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
            #expect(await m.engine.backlog()?.isLeft == (left > 50))
        }
        try await m.count()
        #expect(try await counter.coverage().files == 0)
        #expect(await m.engine.backlog()?.isLeft == false)
        try await db.run("INSERT INTO run_dirty VALUES(201,1)")
        #expect(await m.engine.backlog()?.isLeft == true)
    }

    /// Agents that never stop writing leave a round no time. The look over all requests still gets on, and ends.
    @Test func aLookGetsOnWhileThereAreAlwaysNewLines() async throws {
        let m = try await UsageMac(), db = m.context.db, counter = await m.engine.usageCounter(); try await counter.prepare()
        let items = (0..<8000).map { UsageItem(key: Int64($0 + 1), at: 1_777_600_000 + Double($0), provider: .claude, model: "amber", project: nil, chat: "old", run: "old", ran: 1, tokens: .init(newInput: 1, output: 1)) }
        try await counter.store.save([.init(items: items, folder: "claude:default")], [], me: m.id, signIns: .init()); try await db.set("usage_whole", String(Int64.min))
        var places: [String] = []
        for round in 1...4 {
            // Its time is over before the first new chat is read.
            try m.write([reply("n\(round)", "2026-05-02T10:00:0\(round)Z", session: "n\(round)")], "new\(round).jsonl")
            let more = try await counter.count(m.engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime, rest: 0, past: true); #expect(more)
            guard let place = try await db.get("usage_whole") else { break }; places.append(place)
        }
        #expect(places.first == "3001" && Set(places).count == places.count)
        #expect(try await db.get("usage_whole") == nil)
        // Where only new lines are counted it stands still.
        try await db.set("usage_whole", String(Int64.min)); try await counter.count(m.engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime, rest: 0, past: false)
        #expect(try await db.get("usage_whole") == String(Int64.min))
    }

    /// Nobody can save anything, as on a full drive. A round then reads the same lines again and gets nowhere, so the next one does not follow at once.
    @Test func aRoundThatCanSaveNothingIsNotFollowedAtOnce() async throws {
        let m = try await UsageMac(), db = m.context.db; try await m.count(); try m.write((0..<300).map { reply("\($0)", "2026-05-01T10:00:00Z", session: "s1") }); #expect(await m.engine.backlog()?.isLeft == true)
        try await db.run("PRAGMA busy_timeout=20"); let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        for _ in 0..<2 { #expect(await !m.engine.catchUp(nil, share: 1, slice: 4)) }
        // As soon as it can be written to, the next round goes on and nothing is missing.
        try await other.run("COMMIT"); var rounds = 0; while await m.engine.backlog()?.isLeft == true, rounds < 20 { rounds += 1; _ = await m.engine.catchUp(nil, share: 1, slice: 10) }
        #expect(await m.engine.backlog()?.isLeft == false); #expect(try await m.report().total.tokens.output == 1500)
    }
    @Test func missingFilesAndAbsentDrives() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.prepare()
        try await db.set(HistoryStore.readOnce, "1")
        try await db.run("INSERT INTO past_end VALUES('away/a.jsonl',2)")
        #expect(await m.engine.backlog()?.isLeft == false)
        try await db.run("INSERT INTO past_end VALUES(?,1)", [.text(m.chats.appending(path: "gone.jsonl").path)])
        #expect(await m.engine.backlog()?.isLeft == true)
        try await m.count()
        #expect(try await db.run("SELECT path FROM past_end").compactMap { $0["path"]?.string } == ["away/a.jsonl"])
        #expect(await m.engine.backlog()?.isLeft == false)
        try await db.set("usage_whole", String(Int64.min))
        #expect(await m.engine.backlog()?.isLeft == true)
        await m.engine.countUsage(deadline: 60)
        #expect(try await db.get("usage_whole") == String(Int64.min))
        try await m.count()
        #expect(await m.engine.backlog()?.isLeft == false)
    }

    @Test func lastRequestThenLastSeen() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.prepare()
        try await db.run("INSERT INTO usage_name(text) VALUES('new'),('old'),('bare'),('unknown')")
        try m.write([reply("a", "2026-05-01T10:00:00Z", session: "new"), reply("b", "2026-05-04T10:00:00Z", session: "new")])
        try m.write([reply("c", "2026-05-02T10:00:00Z", session: "old")], "old.jsonl")
        try await m.count()
        try await db.run("INSERT INTO history_runs(id,tool,last_seen) VALUES('bare','claude',?),('old','claude',?)", [.real(at("2026-05-03T10:00:00Z").timeIntervalSince1970), .real(at("2026-05-05T10:00:00Z").timeIntervalSince1970)])
        try await db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text='unknown'")
        let order = try await m.engine.usageCounter().store.dirtyRuns(4).map(\.run)
        #expect(order == [1, 3, 2, 4])
        #expect(await !m.engine.joinRuns(nil, deadline: 20))
        #expect(try await db.run("SELECT text FROM run_fact f JOIN usage_name n ON n.id=f.run ORDER BY f.id").compactMap { $0["text"]?.string } == ["new", "bare", "old"])
    }

    @Test func oldRunsWaitForTheirFiles() async throws {
        let m = try await UsageMac(), db = m.context.db, runs = ["bare", "old", "recent"]
        for run in runs {
            let time = run == "recent" ? Date().addingTimeInterval(-3600).ISO8601Format() : "2026-05-02T10:00:00Z"
            try m.write([reply(run, time, session: run)], "\(run).jsonl")
        }
        try await m.count(); _ = await m.engine.index(deadline: 20)
        let paths = runs.map { m.chats.appending(path: "\($0).jsonl").path }
        #expect(try await db.run("SELECT path FROM history_runs ORDER BY id").compactMap { $0["path"]?.string } == paths)
        #expect(await !m.engine.joinRuns(nil, deadline: 20))
        let bare = "SELECT id FROM usage_name WHERE text='bare'"
        try await db.run("DELETE FROM run_part WHERE fact IN (SELECT id FROM run_fact WHERE run=(\(bare)))")
        try await db.run("DELETE FROM run_fact WHERE run=(\(bare))")
        try await db.run("INSERT OR IGNORE INTO run_dirty SELECT id,1 FROM usage_name WHERE text IN ('recent','old','bare')")
        try await db.run("INSERT OR IGNORE INTO run_again SELECT path,modified FROM usage_file")
        await m.engine.holdOld(true)
        #expect(await m.engine.joinRuns(nil, deadline: 20))
        #expect(try await db.run("SELECT text FROM run_dirty d JOIN usage_name n ON n.id=d.run").compactMap { $0["text"]?.string } == ["old"])
        #expect(try await !db.run("SELECT 1 FROM run_fact WHERE run=(\(bare))").isEmpty)
        try await db.run("DELETE FROM run_again")
        #expect(await !m.engine.joinRuns(nil, deadline: 20))
        #expect(try await db.run("SELECT 1 FROM run_dirty").isEmpty)
        try await db.run("INSERT OR IGNORE INTO run_dirty SELECT id,1 FROM usage_name WHERE text='old'")
        try await db.run("INSERT OR IGNORE INTO run_again SELECT path,modified FROM usage_file WHERE path=(SELECT path FROM history_runs WHERE id='old')")
        await m.engine.holdOld(false)
        #expect(await !m.engine.joinRuns(nil, deadline: 20))
        #expect(try await db.run("SELECT 1 FROM run_dirty").isEmpty)
    }

    @Test func changingWhileJoining() async throws {
        let m = try await UsageMac(), readings = WhileJoining(m)
        try m.write([reply("a", "2026-05-01T10:00:00Z")]); try await m.count()
        #expect(await !m.engine.catchUp(readings, share: 0.5, slice: 20))
        #expect(await readings.visits == 2)
        #expect(try await m.report().total.requests == 2)
        #expect(try await !m.context.db.run("SELECT 1 x FROM run_dirty d JOIN usage_name u ON d.run=u.id WHERE u.text='s1'").isEmpty)
        for i in 1...3 {
            try m.append(reply("more\(i)", "2026-05-01T11:0\(i):00Z") + "\n"); try await m.count()
            #expect(await !m.engine.joinRuns(nil, deadline: 20, rest: 0, calm: true))
        }
        #expect(await readings.visits == 2)
        #expect(await m.engine.backlog()?.toJoin == 0)
        let run = try #require(try await m.facts().runs.first { $0.run == "s1" })
        #expect(run.requests == 4 && run.claim == "done" && run.verdict == nil)
        #expect(try await m.context.db.run("SELECT 1 x FROM run_dirty").isEmpty)
    }

    @Test func titlesPastAnEmptyBatch() async throws {
        let m = try await UsageMac(), db = m.context.db, folder = m.chats.appending(path: "s1/subagents")
        try await m.engine.prepare(); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<1200 { try Data(#"{"description":"Orchard"}"#.utf8).write(to: folder.appending(path: "agent-\(i).meta.json")) }
        try await db.transaction { db in
            for i in 0..<1700 { try db.run("INSERT INTO history_runs(id,path,tool,last_seen) VALUES(?,?,'claude',?)", [.text("a\(i)"), .text(folder.appending(path: "agent-\(i).jsonl").path), .int(Int64(i))]) }
        }
        _ = await m.engine.catchUp(nil, share: 0.1, slice: 20)
        #expect(try await db.run("SELECT count(title) n FROM run_title").first?["n"]?.int == 1200)
        #expect(try await db.run("SELECT count(*) n FROM run_title").first?["n"]?.int == 1700)
    }

    @Test func sameRowsAfterRecount() async throws {
        let fast = try await UsageMac(), slow = try await UsageMac()
        for m in [fast, slow] {
            try m.write([said("Orchard"), reply("top", "2026-05-01T10:00:00Z")])
            try m.write([reply("sub", "2026-05-01T11:00:00Z", agent: "helper")], "s1/subagents/agent-helper.jsonl")
            try m.write([#"{"description":"Map"}"#], "s1/subagents/agent-helper.meta.json")
            try m.date("a.jsonl", at("2026-05-01T12:00:00Z"))
            _ = await m.engine.index(deadline: 20)
            try await m.context.db.run("INSERT INTO run_again SELECT path,modified FROM usage_file")
            try await m.context.db.run("DELETE FROM run_title")
        }
        #expect(await fast.engine.backlog()?.counted == 0)
        #expect(await !fast.engine.catchUp(nil, share: 0.5, slice: 20))
        #expect(await fast.engine.backlog() == Backlog(files: 2, counted: 2, searchable: 2, toJoin: 0, isLeft: false))
        for _ in 0..<3 { try await slow.count(); _ = await slow.engine.index(deadline: 20); await slow.engine.joinRuns(nil, deadline: 20) }
        func rows(_ m: UsageMac, _ table: String) async throws -> [[String: String]] {
            try await m.context.db.run("SELECT * FROM \(table) ORDER BY 1,2").map { $0.mapValues { String(describing: $0) } }
        }
        for table in ["run_fact", "run_part", "run_title"] {
            let expected = try await rows(slow, table)
            #expect(!expected.isEmpty)
            #expect(try await rows(fast, table) == expected)
        }
    }

    @Test func queuedFileGrows() async throws {
        let m = try await UsageMac(), indexer = HistoryIndexer(db: m.context.db), end = ProcessInfo.processInfo.systemUptime + 30
        try await m.engine.prepare()
        try m.write([said("First")]); try m.date("a.jsonl", at("2026-05-01T10:00:00Z"))
        try m.write([reply("b", "2026-05-02T10:00:00Z", session: "b")], "b.jsonl")
        let first = await indexer.scan([m.chats], until: end, rest: 0, atMost: 1)
        #expect(first.changed == 1 && !first.done)
        try m.append(said("Orchards", "2026-05-01T11:00:00Z") + "\n")
        try m.write([reply("c", "2026-05-03T10:00:00Z", session: "c")], "c.jsonl")
        let second = await indexer.scan([m.chats], until: end, rest: 0, atMost: 1)
        #expect(second.done && second.changed == 1)
        #expect(try await m.engine.search("Orchards", limit: 1).map { $0.run != nil } == [true], "with the chat it is in")
        #expect(try await m.context.db.run("SELECT id FROM history_runs WHERE id='c'").isEmpty)
        #expect(await indexer.scan([m.chats], until: end, rest: 0).changed == 1)
    }

    /// The list of a walk loses one chat after the other. What takes that back stays in memory, from the first walk on, and still takes it back.
    @Test func theListOfAWalkIsUndoneFromMemory() async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = HistoryIndexer(db: db), end = ProcessInfo.processInfo.systemUptime + 30; try await m.engine.prepare()
        for i in 0..<3 { try m.write([reply("r\(i)", "2026-05-0\(i + 1)T10:00:00Z", session: "s\(i)")], "c\(i).jsonl") }
        #expect(await indexer.scan([m.chats], until: end, rest: 0, atMost: 1).changed == 1)
        #expect(try await db.run("PRAGMA temp.journal_mode").first?.values.first?.string == "memory")
        #expect(try await db.run("PRAGMA main.journal_mode").first?.values.first?.string == "wal")
        struct Stop: Error {}
        await #expect(throws: Stop.self) { try await db.transaction { db in try db.run("DELETE FROM history_queue"); throw Stop() } }
        #expect(try await db.run("SELECT 1 FROM history_queue").count == 2)
        #expect(await indexer.scan([m.chats], until: end, rest: 0).done); #expect(try await db.run("SELECT 1 FROM history_files WHERE complete=1").count == 3)
    }

    /// Old chats get more room, and it is given back however the round ends.
    @Test(arguments: [false, true]) func moreRoomOnlyWhileCatchingUp(_ stops: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db, readings = Settings(db); try await db.run("PRAGMA cache_size=1234"); try await db.run("PRAGMA wal_autocheckpoint=2345")
        try m.write([reply("a", "2026-05-01T10:00:00Z")]); try await m.count()
        let work = Task { await m.engine.catchUp(readings, share: 0.5, slice: 20) }; if stops { work.cancel() }; _ = await work.value
        let seen = await readings.seen; if !stops { #expect(!seen.isEmpty && seen.allSatisfy { $0 == [1234, 32000] }, "\(seen)") }
        #expect(try await Settings.now(db) == [1234, 2345])
    }
    /// On a nearly full drive the log stays as short as ever: a long one would fill the drive, and nothing more could be saved.
    @Test func noMoreRoomOnANearlyFullDrive() async throws {
        let m = try await UsageMac(); try await m.engine.prepare(); let store = await m.engine.usageCounter().store, db = store.db; try await db.run("PRAGMA cache_size=1234"); try await db.run("PRAGMA wal_autocheckpoint=2345")
        await #expect(throws: Database.SQLError.self) { try await store.takeRoom(free: 200 << 20) }
        #expect(try await Settings.now(db) == [1234, 2345])
        // Nobody holds the room after that, so the next one takes it and puts back what was there.
        try await store.takeRoom(free: 2 << 30); #expect(try await Settings.now(db) == [1234, 32000]); await store.giveRoom(); #expect(try await Settings.now(db) == [1234, 2345])
    }
    /// A slow count and a round of old chats overlap. Whoever ends last puts back what was there before the first.
    @Test(arguments: [false, true]) func theLastOneGivesTheRoomBack(_ batchFirst: Bool) async throws {
        let m = try await UsageMac(); try await m.engine.prepare(); let store = await m.engine.usageCounter().store, db = store.db; try await db.run("PRAGMA cache_size=1234"); try await db.run("PRAGMA wal_autocheckpoint=2345")
        let items = (0..<21).map { UsageItem(key: Int64($0), at: at("2026-05-01T10:00:00Z").timeIntervalSince1970, provider: .claude, model: "amber", project: nil, chat: "s1", run: "s1", tokens: .init(output: 2)) }
        if !batchFirst { try await store.takeRoom() }; var pauses = 0
        try await store.saveSorted([.init(items: items, folder: "/w")], [], me: "one", signIns: .init(), generation: nil, limits: .init(requests: 60, bytes: 1 << 20, files: 20, run: 7, hold: 0.5)) { pauses += 1; if batchFirst, pauses == 2 { try await store.takeRoom() } }
        #expect(pauses > 2); #expect(try await Settings.now(db) == [1234, 32000])
        await store.giveRoom(); #expect(try await Settings.now(db) == [1234, 2345])
    }
    /// The time a group held the database says how large the next one is.
    @Test func groupsOfOldChatsAreBoundByTime() {
        var n = 1, all: [Int] = []; for held in [0.01, 0.01, 0.01, 0.03, 0.2, 0.2, 0.2] { n = GroupLimit.times(n, held: held, upTo: GroupLimit.old.upTo); all.append(n) }
        #expect(all == [2, 4, 4, 4, 2, 1, 1]); #expect(GroupLimit.times(1, held: 0, upTo: GroupLimit().upTo) == 1, "others stay as they are")
    }
}
