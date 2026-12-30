import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct WindowReadsTests {
    private struct Prices: PriceBook {
        let sizeSteps: [Int] = [], version = "1"
        func changes(from: Date, to: Date) -> [Date] { [] }
        func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? { model == "m" ? 1_000_000 : nil }
    }
    private struct Rates: PriceBook, RateBook {
        let sizeSteps: [Int] = [], version = "1", factor: Double?
        var rateMark: String { String(describing: factor) }
        func changes(from: Date, to: Date) -> [Date] { [] }
        func rateChanges(from: Date, to: Date) -> [Date] { [] }
        func offer(_ provider: Provider, plan: String?, at: Date) -> UseRate? { nil }
        func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? { 1_000_000 }
        func rate(_ speed: UseRate.Speed, model: String, provider: Provider, plan: String?, at: Date) -> UseRate? {
            guard speed == .fast, model == "m", provider == .codex, plan == nil else { return nil }
            return .init(provider, model, included: factor, credits: nil, source: "test", checked: Day(at))
        }
    }
    private let f: Fixture
    private var db: Database { f.context.db }
    init() async throws {
        f = try Fixture(); try await f.engine.prepare()
        try await db.run("INSERT INTO usage_name(id,text) VALUES(101,'claude'),(102,'m'),(103,'a'),(104,'b'),(105,'c'),(106,'here'),(107,'there'),(108,'d'),(109,'e'),(110,'owner')")
    }
    private func facts(_ others: [String: [WindowStop]] = [:]) async throws -> WindowFacts {
        try await f.engine.windowFacts(others: others, prices: Prices(), now: f.date, weights: [.claude: .init(read: 0.25, write: 2, output: 3, models: ["m": 2])])
    }
    private func request(_ chat: Int64, _ seconds: Double, _ n: Int64, mac: Int64 = 106, run: Int64? = nil, model: Int64 = 102) async throws {
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,?,0,?,?,110,?,0,0,?,0,0,0,0,0)",
                         [.real(f.date.timeIntervalSince1970 - seconds), .int(model), .int(chat), .int(run ?? chat), .int(mac), .int(n)])
    }
    /// As the counting saves a file: it says which one first, and its row is in the same transaction.
    private func register(_ bytes: Int) async throws {
        let store = await f.engine.usageCounter().store, path = f.file.path
        try await store.change { db in try store.saveTally(nil, of: path, db); try db.run("INSERT OR REPLACE INTO usage_file VALUES(?,?,?,NULL)", [.text(path), .int(Int64(bytes)), .real(Date().timeIntervalSince1970 + Double(bytes))]) }
    }

    @Test func completeLinesOnly() async throws {
        let stamp = Date().addingTimeInterval(-60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let first = #"{"sessionId":"a","timestamp":"\#(stamp)","isApiErrorMessage":true,"quotaLimits":{"resetsAt":123,"rateLimitType":"five_hour"}}"#
        let second = #"{"sessionId":"b","timestamp":"\#(stamp)","isApiErrorMessage":true,"apiErrorParams":{"rate_limit_info":{"resetsAt":456,"rateLimitType":"seven_day"}}}"#
        let prefix = String(repeating: "x", count: 2999950) + "\n" + first + "\n"
        try f.write(prefix + String(second.prefix(50))); try await register(prefix.utf8.count + 50)
        // A half line waits for its end and does not hold up the answer: a chat that broke off never gets one.
        #expect(await f.engine.readStops(deadline: 10))
        let page = try await f.engine.stops()
        #expect(page.complete && page.stops.map(\.chat) == ["a"])
        #expect(try await db.run("SELECT size FROM window_file").first?["size"]?.int == Int64(prefix.utf8.count))
        try await db.run("DELETE FROM window_stop")
        try f.append(String(second.dropFirst(50)) + "\n"); try await register(prefix.utf8.count + second.utf8.count + 1)
        #expect(await f.engine.readStops(deadline: 10))
        #expect(await f.engine.readStops(deadline: 10))
        let after = try await f.engine.stops()
        #expect(after.complete && after.stops.map(\.kind) == ["seven_day"])
        #expect(after.stops.first?.resetsAt == Date(timeIntervalSince1970: 456))
        try f.write(first + "\n"); try await register(first.utf8.count + 1)
        #expect(await f.engine.readStops(deadline: 10))
        #expect(try await f.engine.stops().stops.count == 2)
    }

    /// A file that is one line without an end is neither held in memory nor read again from its start each time it grows.
    @Test func aLineWithoutAnEndIsLetGo() async throws {
        let stamp = Date().addingTimeInterval(-60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), n = 20_000_000
        let stop = #"{"sessionId":"a","timestamp":"\#(stamp)","isApiErrorMessage":true,"quotaLimits":{"resetsAt":123,"rateLimitType":"five_hour"}}"# + "\n"
        try f.write(String(repeating: "x", count: n)); try await register(n); #expect(await f.engine.readStops(deadline: 30))
        #expect(try await db.run("SELECT size FROM window_file").first?["size"]?.int ?? 0 > 15_000_000)
        try f.append("\n" + stop); try await register(n + 1 + stop.utf8.count); #expect(await f.engine.readStops(deadline: 30)); #expect(try await f.engine.stops().stops.map(\.chat) == ["a"])
    }

    /// A first look goes through thousands of chats, nearly all without a stop. They are saved many at a time, and one save that fails leaves its own to the next look.
    @Test func chatsWithoutAStopAreSavedTogether() async throws {
        let stamp = Date().addingTimeInterval(-60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), n = 150
        let stop = #"{"sessionId":"a","timestamp":"\#(stamp)","isApiErrorMessage":true,"quotaLimits":{"resetsAt":123,"rateLimitType":"five_hour"}}"# + "\n"
        for i in 0..<n { try f.write(i == 70 ? stop : #"{"n":\#(i)}"# + "\n", to: f.directory.appending(path: "c\(i).jsonl")) }
        let store = await f.engine.usageCounter().store, folder = f.directory, now = Date().timeIntervalSince1970
        try await store.change { db in
            for i in 0..<n { let path = folder.appending(path: "c\(i).jsonl").path; try store.saveTally(nil, of: path, db)
                try db.run("INSERT OR REPLACE INTO usage_file VALUES(?,?,?,NULL)", [.text(path), .int(Int64(try FileManager.default.attributesOfItem(atPath: path)[.size] as! Int)), .real(now - Double(i))]) }
        }
        _ = try await f.engine.stops(); #expect(try await f.engine.pendingStops().count == n)
        // The first group cannot be saved: nothing of it is there, and all others are.
        try await db.run("CREATE TRIGGER no BEFORE INSERT ON window_file WHEN NEW.path GLOB '*/c10.jsonl' BEGIN SELECT RAISE(ABORT,'no'); END")
        #expect(await !f.engine.readStops(deadline: 30)); let left = try await f.engine.pendingStops().count; #expect(left == 64)
        try await db.run("DROP TRIGGER no"); try await db.run("DELETE FROM window_file"); try await db.run("DELETE FROM window_stop"); try await db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        #expect(await f.engine.readStops(deadline: 30))
        let page = try await f.engine.stops(), rows = try await db.run("SELECT f.size,f.modified,u.size whole,u.modified made FROM usage_file u JOIN window_file f ON f.path=u.path")
        #expect(page.complete && page.stops.map(\.chat) == ["a"] && rows.count == n && rows.allSatisfy { $0["size"]?.int == $0["whole"]?.int && $0["modified"]?.double == $0["made"]?.double })
        // Each save marks its last page in the log.
        let log = try Data(contentsOf: f.directory.appending(path: "db.sqlite-wal")), saves = stride(from: 32, to: log.count - 23, by: 4120).filter { i in log[(i + 4)..<(i + 8)].contains { $0 != 0 } }.count
        #expect(saves > 0 && saves <= 8, "\(saves) saves for \(n) chats")
    }

    @Test func joinedStopsAndChangedBounds() async throws {
        let reset = f.date - 600, hit = f.date - 1800
        _ = try await facts()
        try await db.run("INSERT INTO window_stop VALUES('a',?,?,'five_hour')", [.real(hit.timeIntervalSince1970), .real(reset.timeIntervalSince1970)])
        try await request(103, 4000, 100); try await request(103, 3000, 5)
        try await request(104, 1800, 6, mac: 107)
        try await request(105, 1750, 99); try await request(105, 1600, 99)
        try await request(108, 2100, 3, mac: 107); try await request(109, 2000, 88, mac: 999)
        let week = WindowStop(chat: "a", at: f.date - 3500, resetsAt: f.date + 1000, kind: "seven_day")
        let fable = WindowStop(chat: "a", at: f.date - 2500, resetsAt: f.date + 2000, kind: "seven_day_overage_included")
        let other = WindowStop(chat: "b", at: hit + 60, resetsAt: reset + 0.25, kind: "five_hour")
        let first = try await facts(["there": [week,fable]])
        #expect(first.samples.first?.low == 10 && first.samples.first?.high == 10)
        let remote = ["there": [week,fable,other]]
        let result = try await facts(remote)
        #expect(result.samples == [.init(resetsAt: reset, hitAt: hit, low: 22, high: 28, offer: 1, account: "owner")])
        try await request(103, 2000, 1, model: 999)
        #expect(try await facts(remote).samples == result.samples)
        #expect(try await facts(["there": [other]]).samples.isEmpty)
    }

    @Test func weightedKinds() async throws {
        let stop = WindowStop(chat: "a", at: f.date - 900, resetsAt: f.date - 600, kind: "five_hour")
        try await request(103, 1000, 1)
        try await db.run("UPDATE usage_request SET cache_read=8,write_5m=3,write_1h=4,output=5,thinking=2 WHERE chat=103")
        let result = try await facts(["there": [stop]])
        #expect(result.samples.first?.low == 64)
        #expect(result.samples.first?.high == 64)
    }

    @Test func speedByWork() async throws {
        try await db.run("INSERT INTO usage_name(id,text) VALUES(111,'codex')")
        for chat in 200..<240 {
            for t in [300.0,200,100] { try await request(Int64(chat), t, 1) }
        }
        try await db.run("""
            UPDATE usage_request SET provider=111,cache_read=2,write_5m=1,write_1h=2,output=4,
              fast=CASE WHEN chat>=220 AND at<? THEN 1 ELSE 0 END
            """, [.real(f.date.timeIntervalSince1970 - 250)])
        func jobs(_ factor: Double?) async throws -> [JobSize] {
            try await f.engine.windowFacts(others: [:], prices: Rates(factor: factor), now: f.date).jobs
        }
        let both = try await jobs(3)
        #expect(both.count == 2)
        let fast = try #require(both.first { $0.speed == "fast" })
        #expect(fast.count == 20 && fast.mean == 50 && fast.effort == nil && fast.provider == .codex)
        #expect(fast.tokens == .init(newInput: 3, cacheRead: 6, cacheWrite: 9, output: 12))
        #expect(fast.tokens.cachedShare == 1.0 / 3)
        let standard = try #require(both.first { $0.speed == "standard" })
        #expect(standard.count == 20 && standard.mean == 30)
        #expect(try await jobs(3) == both)
        #expect(try await jobs(nil) == [standard])
        #expect(try await jobs(0) == [standard])
    }

    @Test func effortAndActiveHours() async throws {
        for i in 0..<39 {
            let chat = Int64(200+i), run = chat + 100
            try await db.run("INSERT INTO usage_run(run,at,effort) VALUES(?,0,'main'),(?,0,?)", [.int(chat), .int(run), .text(i < 20 ? "high" : "low")])
            for t in [2000.0, 1500, 1200] { try await request(chat, t, 2, run: run) }
            try await request(chat, 1100, 1)
        }
        let jobs = try await facts().jobs
        #expect(jobs.count == 2)
        let agent = try #require(jobs.first { $0.kind == "agent" })
        #expect(agent.count == 20 && agent.effort == "high" && agent.mean == 12 && agent.hour == 72 && agent.spread == 0)
        let chat = try #require(jobs.first { $0.kind == "chat" })
        #expect(chat.count == 39 && chat.effort == "main" && chat.mean == 14)
        try await db.run("DELETE FROM usage_request")
        #expect(try await facts().jobs == jobs)
    }
}

/// Which files still have to be looked through for stops: only what changed is asked about, and the answer is that of asking about every file.
@Suite struct PendingStopTests {
    /// The question as it was, about all of them.
    private func all(_ m: UsageMac) async throws -> [String] {
        try await m.context.db.run("""
            SELECT u.path,u.size,u.modified,w.size saved FROM usage_file u LEFT JOIN window_file w USING(path)
            WHERE u.path GLOB '*.jsonl' AND u.modified>=? AND u.modified IS NOT w.modified ORDER BY u.modified DESC,u.path
            """, [.real(Date().timeIntervalSince1970 - 120 * 86400)]).map(Self.line).filter { $0.hasPrefix(m.chats.path + "/") }
    }
    private struct Dice { var seed: UInt64; mutating func next() -> UInt64 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return seed >> 33 } }
    private static func line(_ r: WindowRow) -> String { "\(r["path"]!.string!) \(r["size"]!.int!) \(r["modified"]!.double!) \(r["saved"]?.int ?? -1)" }
    @Test(arguments: 1...8) func itSaysWhatLookingAtEveryFileSays(_ seed: UInt64) async throws {
        let m = try await UsageMac(); try await m.engine.prepare(); try await m.context.db.run("CREATE TABLE IF NOT EXISTS window_file(path TEXT PRIMARY KEY, size INTEGER, modified REAL) WITHOUT ROWID"); let store = await m.engine.usageCounter().store, db = m.context.db, start = Date().timeIntervalSince1970; var r = Dice(seed: seed)
        try await store.change { db in for i in 0..<300 { try db.run("INSERT INTO usage_file VALUES(?,10,?,NULL)", [.text("\(m.chats.path)/old\(i).jsonl"), .real(start - Double(i) * 50_000)]) } }
        for step in 0..<120 {
            let what = r.next() % 12, i = Int(r.next() % 40), at = start + Double(step), name = (i % 7 == 6 ? "/elsewhere/\(i).jsonl" : i % 7 == 5 ? "\(m.chats.path)/\(i).db" : "\(m.chats.path)/\(i % 9 == 0 ? "old\(i)" : "new\(i)").jsonl")
            switch what {
            case 0...3: try await store.change { db in try store.saveTally(nil, of: name, db); try db.run("INSERT OR REPLACE INTO usage_file VALUES(?,?,?,NULL)", [.text(name), .int(what == 0 ? -1 : 10), .real(at)]) }
            // A great batch: its files are named in the first of its transactions and get their time in the last, with a look in between.
            case 4: try await store.change { db in try store.saveTally(nil, of: name, db); try db.run("INSERT OR IGNORE INTO usage_file VALUES(?,-1,?,NULL)", [.text(name), .real(at)]) }
                _ = try await m.engine.pendingStops(); try await db.run("INSERT OR REPLACE INTO usage_file VALUES(?,10,?,NULL)", [.text(name), .real(at)])
            case 5, 6, 7: for row in try await m.engine.pendingStops().prefix(Int(r.next() % 60)) { try await db.run("INSERT OR REPLACE INTO window_file VALUES(?,?,?)", [row["path"]!, .int(10), r.next() % 5 == 0 ? .null : row["modified"]!]) }
            case 8: try await db.run("UPDATE usage_file SET size=-1,mark=NULL WHERE path=?", [.text(name)])
            case 9 where step % 3 == 0: try await db.run("DELETE FROM window_file")        // cleared limits are put back
            default: break
            }
            let got = try await m.engine.pendingStops().map(Self.line).sorted(), want = try await all(m).sorted(); #expect(got == want, "step \(step), \(what)")
        }
    }
    /// A look at all files that was cut off has looked at none. The next one takes all of them again, after a start and after the folders changed.
    @Test func aLookThatWasCutOffIsDoneAgain() {
        let l = WindowLooks(); func due(_ roots: [String], _ up: Double) -> [String]? { l.due(roots, up) { _ in true } }
        #expect(due(["a/"], 100) == nil); #expect(due(["a/"], 1900) == nil); l.found([], all: true, 1900, witness: nil); #expect(due(["a/"], 3700) == []); l.found([], all: false, 3700, witness: nil)
        #expect(due(["a/", "b/"], 5500) == nil); #expect(due(["a/", "b/"], 7300) == nil); l.found([], all: true, 7300, witness: nil); #expect(due(["a/", "b/"], 9100) == [])
    }
    /// 20,000 chat files with a place of 3 kB each, of which ten changed: what the question costs, in seconds of processor.
    @Test func onlyWhatChangedIsAsked() async throws {
        let m = try await UsageMac(); try await m.engine.prepare(); try await m.context.db.run("CREATE TABLE IF NOT EXISTS window_file(path TEXT PRIMARY KEY, size INTEGER, modified REAL) WITHOUT ROWID"); let store = await m.engine.usageCounter().store, now = Date().timeIntervalSince1970
        try await store.change { db in
            try db.run("WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<20000) INSERT INTO usage_file SELECT ?1||'/'||n||'.jsonl',10,?2-n*100,randomblob(3000) FROM c", [.text(m.chats.path), .real(now - 100)])
            try db.run("INSERT INTO window_file SELECT path,size,modified FROM usage_file")
        }
        func cpu(_ f: () async throws -> Void) async throws -> (Double, UInt64) { let a = clock(), i = TwoMacs.used(); try await f(); return (Double(clock() - a) / Double(CLOCKS_PER_SEC), TwoMacs.used() - i) }
        let whole = try await cpu { let l = try await m.engine.pendingStops(); #expect(l.isEmpty) }
        try await store.change { db in for i in 1...10 { try store.saveTally(nil, of: "\(m.chats.path)/\(i).jsonl", db); try db.run("UPDATE usage_file SET modified=? WHERE path=?", [.real(now + Double(i)), .text("\(m.chats.path)/\(i).jsonl")]) } }
        let some = try await cpu { let l = try await m.engine.pendingStops(); #expect(l.count == 10) }
        print("PEER stops to read: all files \(whole.0) s, \(whole.1 / 1_000_000) M instructions; what changed \(some.0) s, \(some.1 / 1_000_000) M")
    }
}
