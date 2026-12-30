import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Readings that depend only on the time asked for, so two ways of asking can be compared.
struct TimedReadings: RunReadings {
    func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit] { [RunLimit(account: account, window: "week", before: from.timeIntervalSince1970.truncatingRemainder(dividingBy: 90), beforeAt: from, after: to.timeIntervalSince1970.truncatingRemainder(dividingBy: 90), afterAt: to)] }
    func macDuring(from: Date, to: Date) async -> RunMac? { var m = RunMac(); m.covered = 1; m.cpuAverage = (to.timeIntervalSince(from) / 60).truncatingRemainder(dividingBy: 100); return m }
}
/// Made-up requests written straight into the counts, without chat files.
struct MadeUse {
    let m: UsageMac, store: UsageStore
    init(_ m: UsageMac) async throws { self.m = m; try await m.engine.prepare(); store = await m.engine.usageCounter().store }
    /// `mac` nil: nobody knows which Mac it ran on. A copy that is not this Mac's has no number to tell others.
    func add(_ key: Int64, _ at: Double, run: String, chat: String? = nil, folder: String = "Park", model: String = "amber", account: String = "", mac: String? = "one", tool: String = "claude", tokens: Int64 = 100, ran: Int64 = 2, copied: Bool = true, _ db: isolated Database) throws {
        let w = store.words, i = try w.id(run, db), me = try w.id("one", db)
        try db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,0,0,?10,1,2,3,?10,0)",
                   [.int(key), .real(at), .int(try w.id(tool, db)), .int(try w.id(model, db)), .int(try w.id(folder, db)), .int(try w.id(chat ?? run, db)), .int(i), .int(try w.id(account, db)), .int(try w.id(mac, db)), .int(tokens)])
        if copied { try db.run("INSERT INTO usage_copy(key,mac,ran,folder,account,rev,own) VALUES(?,?,?,?,?,?,0)", [.int(key), .int(me), .int(ran), .int(try w.id("claude:default", db)), .int(try w.id(account, db)), .int(try w.nextRev(db, counted: false))]) }
        try db.run("INSERT INTO usage_run(run,at) VALUES(?,?) ON CONFLICT(run) DO UPDATE SET at=max(at,excluded.at)", [.int(i), .real(at)])
    }
}

@Suite struct JoinRuleTests {
    private let q = 1_777_629_600.0          // a quarter of an hour begins
    private func requests(_ m: UsageMac, _ run: String) async throws -> Int? { try await m.context.db.run("SELECT requests n FROM run_fact WHERE run=(SELECT id FROM usage_name WHERE text=?)", [.text(run)]).first?["n"]?.int.map(Int.init) }

    @Test func aChatAtWorkIsJoinedOnceInAQuarterAndSoonAfterItIsQuiet() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m); var key = Int64(0)
        func work(_ at: Double, _ run: String = "busy") async throws { key += 1; let k = key; try await made.store.change { db in try made.add(k, q + at, run: run, db) } }
        func pass(_ at: Double) async { #expect(await !m.engine.joinRuns(nil, deadline: 20, rest: 0, at: q + at), "none is said to be left") }
        try await work(60); await pass(100); #expect(try await requests(m, "busy") == 1, "one that was never joined does not wait")
        for (i, t) in [350.0, 650].enumerated() {
            try await work(t); await pass(t + 50); #expect(try await requests(m, "busy") == 1, "pass \(i)")
            #expect(await m.engine.backlog()?.toJoin == 0); #expect(try await m.engine.runNotes(after: 0, book: nil, limit: 10).complete, "another Mac is not told that something is missing")
        }
        try await work(660, "new"); await pass(700); #expect(try await requests(m, "new") == 1); #expect(try await requests(m, "busy") == 1)
        try await work(890); try await work(980); await pass(1000); #expect(try await requests(m, "busy") == 5, "a quarter of an hour has ended")
        try await work(1100); await pass(1150); #expect(try await requests(m, "busy") == 5)
        await pass(1300); #expect(try await requests(m, "busy") == 6, "quiet for more than two minutes"); #expect(try await m.context.db.run("SELECT 1 x FROM run_dirty").isEmpty)
        // One line from the quarter that is over comes late: it is not kept back until the next one.
        try await work(1850); await pass(1870); #expect(try await requests(m, "busy") == 7, "the first pass of a quarter"); try await work(1790); await pass(1890); #expect(try await requests(m, "busy") == 8)
        try await work(1880); await pass(1900); #expect(try await requests(m, "busy") == 8)
        // The passes that come by again soon find it quiet too.
        #expect(await !m.engine.joinRuns(nil, deadline: 20, rest: 0, calm: true, at: q + 2050)); #expect(try await requests(m, "busy") == 9)
    }
    private func tally(_ made: MadeUse, _ run: String, _ body: String, at: Double) async throws { try await made.store.change { db in
        let i = try made.store.words.id(run, db); try db.run("INSERT OR REPLACE INTO run_tally VALUES(?,1,1,?,?)", [.int(i), .real(at), .text(body)]); try db.run("INSERT INTO run_dirty VALUES(?,1) ON CONFLICT(run) DO UPDATE SET n=n+1", [.int(i)]) } }

    /// 0.6 s: one reading is longer than a question waits. 0.05 s: a few runs fill half of that time, and the rest goes without readings.
    @Test(arguments: [0.6, 0.05]) func anAnswerNeverCallsOldFiguresComplete(_ slow: Double) async throws {
        struct Slow: RunReadings { let time: Double
            func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit] { [] }
            func macDuring(from: Date, to: Date) async -> RunMac? { try? await Task.sleep(for: .seconds(time)); return nil } }
        let m = try await UsageMac(), made = try await MadeUse(m); try await m.count()
        let left = 900 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 900); if left < 20 { try await Task.sleep(for: .seconds(left + 1)) }        // all in one quarter
        func work(_ from: Int64) async throws { let now = Date().timeIntervalSince1970; try await made.store.change { db in for i in 0..<40 { try made.add(from + Int64(i), now - 1, run: "chat\(i)", db) } } }
        try await work(100); #expect(await !m.engine.joinRuns(nil, deadline: 20, rest: 0))
        try await work(200); #expect(await !m.engine.joinRuns(Slow(time: slow), deadline: 20, rest: 0)); #expect(try await m.context.db.run("SELECT 1 x FROM run_dirty").count == 40, "all of them wait")
        #expect(try await m.engine.runNotes(after: 0, book: nil, limit: 1).complete)
        var ask = RunQuery(from: Date().addingTimeInterval(-3600), to: Date().addingTimeInterval(3600)); ask.limit = 100
        let p = try await m.engine.runFacts(ask, .init()), n = p.runs.reduce(0) { $0 + ($1.requests ?? 0) }, isWhole = p.coverage.macs.first?.complete == true
        #expect(p.runs.count == 40); #expect(isWhole == (n == 80), "\(n) of 80 requests")
        if slow > 0.5 { #expect(n < 80) } else { #expect(n > 50, "chats at work are taken in without waiting for readings") }
        ask.limit = 10; let s = try await m.engine.runFactSummary(ask, .init()), left2 = try await m.context.db.run("SELECT 1 x FROM run_dirty").count
        #expect((s.coverage.macs.first?.complete == true) == (left2 == 0))
    }
    @Test func oneThatWaitsIsNotMissingWhileCountsComeEveryTenMinutes() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), up = ProcessInfo.processInfo.systemUptime
        for (i, t) in [60.0, 160].enumerated() { try await made.store.change { db in try made.add(Int64(i + 1), q + t, run: "busy", db) }; #expect(await !m.engine.joinRuns(nil, deadline: 20, rest: 0, at: q + t + 10)) }
        #expect(try await m.context.db.run("SELECT 1 x FROM run_dirty").count == 1)
        for t in [361.0, 510, 600, 900] { await m.engine.trimJoined(at: up + t); #expect(await m.engine.backlog()?.toJoin == 0, "\(t) s"); #expect(try await m.engine.runNotes(after: 0, book: nil, limit: 10).complete, "\(t) s") }
        await m.engine.trimJoined(at: up + 1500); #expect(await m.engine.backlog()?.toJoin == 1, "when no pass comes any more it is said")
    }
    @Test func aStopThatIsOverBeforeTheNextCountIsWrittenDownAtOnce() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m)
        func stops() async throws -> [Double?] { try await m.context.db.run("SELECT went_on FROM limit_stop WHERE run='busy' ORDER BY at").map { $0["went_on"]?.double } }
        try await made.store.change { db in try made.add(1, q + 5, run: "busy", db) }; try await tally(made, "busy", "{\"stop\":\"open\"}", at: q + 5); _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: q + 10); #expect(try await stops().isEmpty)
        try await made.store.change { db in try made.add(2, q + 300, run: "busy", db) }; try await tally(made, "busy", "{\"stop\":\"open\",\"stops\":[[\(q + 100),\(q + 200)]]}", at: q + 300)
        _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: q + 310); #expect(try await stops() == [q + 200])
        try await made.store.change { db in try made.add(3, q + 400, run: "busy", db) }; _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: q + 410); #expect(try await requests(m, "busy") == 2, "a stop that is written down does not keep it from waiting")
    }
    @Test func aQuarterThatHasEndedTakesInWhatIsCorrected() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), db = m.context.db
        func add(_ key: Int64, _ at: Double) async throws { try await made.store.change { db in try made.add(key, q + at, run: "busy", db) } }
        func first() async throws -> Int64? { try await db.run("SELECT sum(output) o FROM run_part WHERE q=?", [.int(Int64(q))]).first?["o"]?.int }
        func pass(_ at: Double) async { #expect(await !m.engine.joinRuns(nil, deadline: 20, rest: 0, at: q + at)) }
        try await add(1, 890); await pass(895); #expect(try await first() == 100)
        try await add(2, 1190); try await db.run("UPDATE usage_request SET output=5000 WHERE key=1"); await pass(1195); #expect(try await first() == 5000, "the first pass of the next quarter")
        try await add(3, 1290); await pass(1295); #expect(try await requests(m, "busy") == 2, "nothing changed in what has ended")
        try await add(4, 1490); try await db.run("UPDATE usage_request SET output=7000 WHERE key=1"); await pass(1495); #expect(try await first() == 7000, "and also after that")
    }
    @Test func aRunWhoseRequestsNameAnotherChatIsNotForgotten() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m)
        for i in 0..<17 { let at = q + Double(i) * 300; try await made.store.change { db in try made.add(Int64(i + 1), at, run: "busy", chat: i == 0 ? "x" : "y", db) }; _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: at + 10) }
        #expect(try await requests(m, "busy") ?? 0 >= 16)
    }
    @Test func aPersonNeverWaitsAndALimitIsSeenAtOnce() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), now = Date().timeIntervalSince1970
        try await m.count()
        try await made.store.change { db in try made.add(1, now - 3, run: "busy", db) }; #expect(await !m.engine.joinRuns(nil, deadline: 20))
        try await made.store.change { db in try made.add(2, now - 2, run: "busy", db) }
        var ask = RunQuery(from: Date(timeIntervalSince1970: now - 3600), to: Date(timeIntervalSince1970: now + 3600)); ask.runs = ["busy"]
        let p = try await m.engine.runFacts(ask, .init()); #expect(p.runs.first?.requests == 2 && p.coverage.macs.first?.complete == true)
        // A stop by a limit, and going on after it, do not wait either.
        let t = q + 10; func tally(_ stop: String) async throws { try await made.store.change { db in
            let run = try made.store.words.id("stopped", db); try db.run("INSERT OR REPLACE INTO run_tally VALUES(?,1,1,?,?)", [.int(run), .real(t), .text("{\"stop\":\"\(stop)\",\"stopAt\":\(t)}")]); try db.run("INSERT INTO run_dirty VALUES(?,1) ON CONFLICT(run) DO UPDATE SET n=n+1", [.int(run)]) } }
        func said() async throws -> String? { try await m.context.db.run("SELECT stop FROM run_fact WHERE run=(SELECT id FROM usage_name WHERE text='stopped')").first?["stop"]?.string }
        try await made.store.change { db in try made.add(9, t, run: "stopped", db) }; try await tally("open"); _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: t + 10); #expect(try await said() == "open")
        try await tally("finished"); _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: t + 20); #expect(try await said() == "open", "how it went is said with the next joining")
        try await tally("limit"); _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: t + 30); #expect(try await said() == "limit")
        try await tally("open"); _ = await m.engine.joinRuns(nil, deadline: 20, rest: 0, at: t + 40); #expect(try await said() == "open")
    }

    /// The same tables as when everything is joined every time and all of it is written anew, whatever came in and in which order.
    @Test(arguments: 1...6) func itSaysWhatJoiningEveryTimeSays(_ seed: UInt64) async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), store = made.store, db = m.context.db; var r = Dice(seed: seed), key = Int64(0), t = q
        let runs = (0..<9).map { "run\($0)" }, accounts = ["", "claude/a", "claude/b"]
        try await store.change { db in
            for (i, run) in runs.enumerated() {
                try db.run("INSERT INTO history_runs(id,path,tool,started,last_seen,project) VALUES(?1,?1,?2,?3,?3,'Lake')", [.text(run), .text(i % 4 == 3 ? "codex" : "claude"), .real(q - 100)])
                if i % 2 == 0 { try db.run("INSERT INTO usage_told VALUES(?,?,'w','o','line')", [.text(run), .real(q + 500)]) }; if i % 3 == 0 { try db.run("INSERT INTO usage_told VALUES(?,?,'','x','line')", [.text(run), .real(q + 2500)]) }
                if i % 3 == 1 { try db.run("INSERT INTO usage_told VALUES(?,?,'w','o','record')", [.text(run), .real(q)]); try db.run("INSERT INTO usage_session VALUES(?,?,'claude/b',NULL)", [.text(run), .real(q + 1500)]) }
            }
            try db.run("INSERT INTO usage_link VALUES('w','o','run0','claude/a')")
        }
        for step in 0..<14 {
            t += Double(r.next() % 700); let now = t
            var new: [(Int64, Double, Int, Int, Int, Int)] = []; for _ in 0..<(r.next() % 25) { key += 1; new.append((key, now - Double(r.next() % 800) / 3, Int(r.next() % 9), Int(r.next() % 3), Int(r.next() % 8), Int(r.next() % 3))) }
            let odd = r.next() % 5, one = Int64(r.next() % UInt64(max(1, key))) + 1, some = new
            try await store.change { db in
                for (k, at, run, a, mac, model) in some {
                    // Run 7 worked on two Macs, run 8 only on another one, and of run 6 nobody knows it for all.
                    let where_: String? = run == 7 ? (mac % 2 == 0 ? "one" : "two") : run == 8 ? "two" : run == 6 && mac % 3 == 0 ? nil : "one"
                    try made.add(k, at, run: runs[run], chat: run == 5 ? "run4" : nil, folder: mac == 0 ? "Lake" : "Park", model: "m\(model)", account: accounts[a], mac: where_, tool: run % 4 == 3 ? "codex" : "claude", tokens: Int64(k % 7) * 50, ran: Int64(mac % 3), copied: run != 8, db)
                    if k % 6 == 0 { try store.words.saveMiss(UsageMiss(key: k, reason: "other", tokens: Int(k)), db) }
                    if k % 4 == 0 { try db.run("INSERT INTO history_messages(run,mid,kind,author,at) VALUES(?,?,'prompt',?,?)", [.text(runs[run]), .text("\(k)"), .text(run == 2 ? "unsure" : k % 8 == 0 ? "owner" : "agent"), .real(at)]) }
                }
                switch odd {
                case 0: try store.words.retire(one, db)
                case 1: try db.run("UPDATE usage_request SET account=(SELECT id FROM usage_name WHERE text='claude/b'),mac=(SELECT id FROM usage_name WHERE text='one') WHERE key=?", [.int(one)])
                case 2: try db.run("UPDATE usage_request SET at=at-1000,output=output+5 WHERE key=?", [.int(one)])
                default: break
                }
            }
            _ = await m.engine.joinRuns(TimedReadings(), deadline: 20, rest: 0, at: now); if step % 5 == 4 { _ = await m.engine.joinRuns(TimedReadings(), deadline: 20, rest: 0, calm: true, at: now) }
        }
        #expect(await !m.engine.joinRuns(TimedReadings(), deadline: 20, rest: 0, at: t + 4000)); #expect(try await db.run("SELECT 1 x FROM run_dirty").isEmpty)
        func all() async throws -> [[String]] {
            func rows(_ sql: String) async throws -> [String] { try await db.run(sql).map { r in r.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") } }
            return [try await rows("SELECT run,mac,chat,parent,provider,app,project,first,last,requests,answered,active,stop,note FROM run_fact ORDER BY run,mac"),
                    try await rows("SELECT f.run,f.mac whose,p.q,p.mac,p.model,p.account,p.project,p.fast,p.band,p.provider,p.requests,p.new_input,p.cache_read,p.write_5m,p.write_1h,p.output,p.thinking FROM run_part p JOIN run_fact f ON f.id=p.fact ORDER BY 1,2,3,4,5,6,7,8,9"),
                    try await rows("SELECT run,mac,body FROM run_note ORDER BY run,mac")]
        }
        let new = try await all(); #expect(new[0].count >= 8 && new[1].count > 20 && new[2].count >= 7)
        try await db.run("DELETE FROM run_part"); try await db.run("DELETE FROM run_fact"); try await db.run("DELETE FROM run_note"); try await db.run("INSERT INTO run_dirty SELECT DISTINCT id,1 FROM usage_name WHERE text LIKE 'run%'")
        _ = try await store.oldPass(TimedReadings(), me: "one", now: t + 4000); let old = try await all()
        for i in new.indices { #expect(new[i] == old[i], "table \(i)") }
    }
    /// A short run is added up without SQLite's own tables. It comes to the very same, to the last digit of the time at work.
    @Test(arguments: 1...4) func aShortRunAddsUpToTheSame(_ seed: UInt64) async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), store = made.store; var r = Dice(seed: seed), key = Int64(0), some: [(Int64, Double, Int, [Int])] = []
        let sizes = [0, 1, 2, 3, 7, 20, UsageStore.shortest, UsageStore.shortest + 1, 90]
        for (run, n) in sizes.enumerated() { for _ in 0..<n { key += 1; some.append((key &* 6364136223846793005, q + Double(r.next() % 90_000) / 7, run, (0..<6).map { _ in Int(r.next() % 3) })) } }
        let all = some
        let same = try await store.change { db in
            for (k, at, run, x) in all { try made.add(k, x[5] == 0 ? q + 1000 : at, run: "run\(run)", chat: x[0] == 0 ? "chat" : nil, folder: "f\(x[1])", model: "m\(x[2])", account: ["", "a", "b"][x[3]], mac: [nil, "one", "two"][x[4]], tool: x[1] == 0 ? "codex" : "claude", tokens: k % 1000, ran: Int64(x[2]), copied: x[0] != 1, db) }
            let me = try store.words.id("one", db)
            return try sizes.indices.map { i in
                let run = try store.words.id("run\(i)", db), a = try store.sums(run, me: me, db), b = try store.sums(run, me: me, isShort: false, db)
                func said(_ s: UsageStore.Sums) -> [String] { s.groups.map { g in g.filter { if case .null = $0.value { false } else { true } }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") } + ["\(s.chat) \(s.active) \(String(describing: s.mine)) \(s.ran) \(String(describing: s.spent))"] }
                func plain(_ s: UsageStore.Sums) -> [String] { said(s).map { $0.replacingOccurrences(of: "chat=int(0) ", with: "").replacingOccurrences(of: "own=int(0) ", with: "") } }       // SQLite names two more columns there, always 0
                let x = plain(a), y = plain(b); return x == y ? "" : "run \(i): \(x) and not \(y)"
            }
        }
        #expect(same.allSatisfy { $0.isEmpty }, "\(same.filter { !$0.isEmpty })"); #expect(all.count > 200)
    }
    struct Dice { var seed: UInt64; mutating func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 } }

    // MARK: Projects
    private func isSettled(_ s: UsageStore) async throws -> Bool { try await !s.change { db in try ProjectTables.settle(s.words, db) } }
    private func place(_ m: UsageMac, _ chat: String, _ folder: String) async throws -> String? { try await m.context.db.run("SELECT (SELECT text FROM usage_name WHERE id=p) t FROM project_place WHERE c=(SELECT id FROM usage_name WHERE text=?) AND w=(SELECT id FROM usage_name WHERE text=?)", [.text(chat), .text(folder)]).first?["t"]?.string }

    @Test func aNewChatIsInItsProjectAfterTheNextCount() async throws {
        let m = try await UsageMac(), by = Chosen(by: .person, who: "", at: Date()), store = await m.engine.usageCounter().store
        try m.write([reply("1", "2026-05-01T10:00:00Z", session: "a", cwd: "\(m.home)/Park")]); try await m.count()
        let id = try #require(try await m.engine.organise(.make(ProjectSpec(name: "Pond"), folders: ["Park"], chats: ["a"]), by: by, isDry: false).project), pond = id.hasPrefix("project/") ? id : "project/" + id
        _ = try await m.engine.organise(.rule(.folder, "Lake", into: id), by: by, isDry: false)
        for (n, chat, folder) in [(2, "b", "Park"), (3, "c", "Lake"), (4, "a", "Else"), (5, "a", "Lake")] {
            try m.write([reply("\(n)", "2026-05-01T1\(n):00:00Z", session: chat, cwd: "\(m.home)/\(folder)")], "\(n).jsonl"); try await m.count()
            #expect(try await place(m, chat, folder) == pond, "\(chat) in \(folder)"); #expect(try await isSettled(store))
        }
        try m.write([reply("6", "2026-05-01T17:00:00Z", session: "d", cwd: "\(m.home)/Else")], "6.jsonl"); try await m.count(); #expect(try await place(m, "d", "Else") == nil); #expect(try await isSettled(store))
        // A chat whose folder gets another name, and one whose only request goes.
        try await store.change { db in try db.run("UPDATE usage_request SET project=? WHERE chat=?", [.int(try store.words.id("Else", db)), .int(try store.words.id("b", db))]) }; try await store.sumHours(me: "one")
        #expect(try await place(m, "b", "Park") == nil); #expect(try await place(m, "b", "Else") == nil); #expect(try await isSettled(store))
        try await store.change { db in for r in try db.run("SELECT key FROM usage_request WHERE chat=?", [.int(try store.words.id("c", db))]) { try store.words.retire(r["key"]?.int ?? 0, db) } }; try await store.sumHours(me: "one")
        #expect(try await place(m, "c", "Lake") == nil); #expect(try await isSettled(store))
    }
    @Test(arguments: 1...4) func afterEachCountEveryChatIsWhereAWholePassPutsIt(_ seed: UInt64) async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), store = made.store, by = Chosen(by: .person, who: "", at: Date()); var r = Dice(seed: seed &+ 40), key = Int64(0)
        try await store.change { db in for c in 0..<3 { try made.add(Int64(1_000_000 + c), q, run: "c\(c)", folder: "f8", db) } }; try await store.sumHours(me: "one")
        for p in 0..<3 { _ = try await m.engine.organise(.make(ProjectSpec(name: "P\(p)"), folders: ["f\(p)", "f\(p + 4)"], chats: ["c\(p)"]), by: by, isDry: false) }
        for step in 0..<50 {
            var new: [(Int64, Double, String, String)] = []; for _ in 0..<(r.next() % 6) { key += 1; new.append((key, q + Double(r.next() % 60) * 3000, "c\(r.next() % 20)", "f\(r.next() % 9)")) }
            let some = new, one = Int64(r.next() % UInt64(max(1, key))) + 1, odd = r.next() % 4, folder = "f\(r.next() % 9)"
            try await store.change { db in
                for (k, at, chat, folder) in some { try made.add(k, at, run: chat, folder: folder, db) }
                if odd == 0 { try store.words.retire(one, db) } else if odd == 1 { try db.run("UPDATE usage_request SET project=? WHERE key=?", [.int(try store.words.id(folder, db)), .int(one)]) }
            }
            // Records that were cleared or brought back are looked through whole.
            if step == 30 { try await m.context.db.run("DELETE FROM project_place"); try await m.context.db.set("records.change", "x") }
            try await store.sumHours(me: "one"); #expect(try await isSettled(store), "step \(step)")
        }
    }
}

/// Off unless asked for, like CountCostTests: JOIN_COST=1 in the same file. What one count costs in the database when ten chats of a year are at work:
/// 11,000 runs, 400,000 requests, 120 choices of projects; three chats have 3,000 requests and seven have 300. Six counts five minutes apart, the old way and the new.
/// Without the Mac's own readings of limits and load: those are asked as often as a run is joined.
@Suite(.serialized) struct JoinCostTests {
    private static let isAsked = CountCostTests.env["JOIN_COST"] == "1"
    private static let start = 1_777_629_600.0 + 120

    private func made() async throws -> (UsageMac, MadeUse) {
        let m = try await UsageMac(), u = try await MadeUse(m), db = m.context.db, s = Self.start
        try await u.store.change { db in
            let me = try u.store.words.id("one", db)
            try db.run("WITH RECURSIVE c(n) AS (SELECT 100 UNION ALL SELECT n+1 FROM c WHERE n<11999) INSERT INTO usage_name(id,text) SELECT n,CASE WHEN n<120 THEN 'model'||n WHEN n<130 THEN 'claude/'||n WHEN n<400 THEN 'place'||n WHEN n<1000 THEN 'x'||n ELSE 'run'||n END FROM c")
            let claude = try u.store.words.id("claude", db), folder = try u.store.words.id("claude:default", db)
            // Runs 1000 to 1009 are the ten at work. Every third run is a sub-agent of the one before.
            try db.run("""
                WITH RECURSIVE runs(run,many,last) AS (SELECT 1000,3000,?1 UNION ALL SELECT run+1,CASE WHEN run<1002 THEN 3000 WHEN run<1009 THEN 300 ELSE 36 END,CASE WHEN run<1009 THEN ?1 ELSE ?1-(run-1000)*2860.0 END FROM runs WHERE run<11999),
                  c(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM c WHERE n<2999)
                INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking)
                SELECT (run*4000+n)*2654435761%4611686018427387904,last-(many-n)*25.0,?2,100+n%3,130+run%120,run-(run>1009 AND run%3=0),run,120+(n>many/2),?3,0,0,10,1000,50,0,40,5 FROM runs JOIN c ON n<many
                """, [.real(s - 310), .int(claude), .int(me)])
            try db.run("INSERT INTO usage_copy(key,mac,ran,folder,account,rev,own) SELECT key,?,2,?,account,row_number() OVER (ORDER BY at),0 FROM usage_request", [.int(me), .int(folder)])
            try db.run("INSERT INTO usage_run(run,at) SELECT run,max(at) FROM usage_request GROUP BY run")
            try db.run("INSERT INTO history_runs(id,path,tool,started,last_seen) SELECT n.text,n.text,'claude',min(r.at),max(r.at) FROM usage_request r JOIN usage_name n ON n.id=r.run GROUP BY r.run")
            try db.run("INSERT INTO history_messages(run,mid,kind,author,at) SELECT n.text,r.key,iif(r.key%5=0,'prompt','reply'),'owner',r.at FROM usage_request r JOIN usage_name n ON n.id=r.run WHERE r.key%2=0 OR r.run<1010")
            try db.run("INSERT INTO usage_told SELECT DISTINCT n.text,(SELECT min(at) FROM usage_request WHERE chat=n.id)-1,'w'||n.id%3,'o','line' FROM usage_name n WHERE n.id>=1000 AND n.id<12000 AND EXISTS (SELECT 1 FROM usage_request WHERE chat=n.id)")
            try db.run("INSERT INTO usage_link SELECT 'w'||column1,'o','run1000','claude/12'||column1 FROM (VALUES (0),(1),(2))")
        }
        let by = Chosen(by: .person, who: "", at: Date())
        try await u.store.sumHours(me: "one")
        for p in 0..<30 { _ = try await m.engine.organise(.make(ProjectSpec(name: "P\(p)"), folders: ["place\(130 + p * 2)", "place\(131 + p * 2)"], chats: ["run\(2000 + p)"]), by: by, isDry: false) }
        while await m.engine.joinRuns(nil, deadline: 600, rest: 0, at: s - 300) {}
        let n = try await db.run("SELECT (SELECT count(*) FROM usage_request) r,(SELECT count(*) FROM run_fact) f,(SELECT count(*) FROM project_entry) e,(SELECT count(*) FROM usage_work) w").first
        print("JOIN made \(n?["r"]?.int ?? 0) requests, \(n?["f"]?.int ?? 0) runs, \(n?["e"]?.int ?? 0) choices, \(n?["w"]?.int ?? 0) hours of chats"); return (m, u)
    }
    private func grow(_ u: MadeUse, _ i: Int) async throws {
        let to = Self.start + Double(i) * 300 - 5
        try await u.store.change { db in for run in 1000..<1010 { let n = run < 1003 ? 30 : 6; for k in 0..<n { try u.add(Int64(run * 1000 + i * 50 + k), to - Double(k) * 290 / Double(n), run: "run\(run)", folder: "place\(130 + run % 120)", model: "model\(100 + k % 3)", account: "claude/121", db) } } }
    }

    @Test(.enabled(if: isAsked)) func sixCountsWithTenChatsAtWork() async throws {
        for way in ["old", "new"] {
            let (m, u) = try await made(), db = m.context.db; var sum: [String: (cpu: Double, pages: Int)] = [:]
            func part(_ name: String, _ f: () async throws -> Void) async throws {
                try await db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let a = CountCostTests.used(); try await f(); let b = CountCostTests.used()
                let size = (try? FileManager.default.attributesOfItem(atPath: m.folder.appending(path: "db.sqlite-wal").path)[.size] as? Int) ?? 0, pages = size / 4120
                print(String(format: "JOIN %@, %@: %.4f s processor, %d pages", way, name, b.cpu - a.cpu, pages)); sum[String(name.split(separator: ",")[0]), default: (0, 0)].cpu += b.cpu - a.cpu; sum[String(name.split(separator: ",")[0])]!.pages += pages
            }
            for i in 0..<6 {
                try await grow(u, i); let now = Self.start + Double(i) * 300
                try await part("hours, count \(i + 1)") { try await u.store.sumHours(me: "one") }
                if way == "old" { try await part("projects, count \(i + 1)") { _ = try await u.store.change { db in try ProjectTables.settle(u.store.words, db) } } }
                try await part("joining, count \(i + 1)") { if way == "old" { _ = try await u.store.oldPass(nil, me: "one", now: now) } else { _ = await m.engine.joinRuns(nil, deadline: 100, rest: 0, at: now) } }
            }
            for (k, v) in sum.sorted(by: { $0.key < $1.key }) { print(String(format: "JOIN %@, all six of %@: %.4f s processor, %d pages", way, k, v.cpu, v.pages)) }
            // One joining of all ten by itself, a few times.
            for i in 0..<3 {
                try await db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE id BETWEEN 1000 AND 1009 ON CONFLICT(run) DO UPDATE SET n=n+1")
                try await part("ten runs joined once with nothing new, time \(i + 1)") { if way == "old" { _ = try await u.store.oldPass(nil, me: "one", now: Self.start + 9000) } else { _ = await m.engine.joinRuns(nil, deadline: 100, rest: 0, at: Self.start + 9000) } }
            }
        }
    }
}
