import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HistoryKit

/// What a save of new lines puts into the log of the database, counted in pages and not timed: a page is written whole, however little of it is new.
@Suite(.serialized) struct WritesCostPagesTests {
    private static let env: [String: String] = {
        let words = (try? String(contentsOfFile: NSHomeDirectory() + "/AgentHelperBuild/writes-cost", encoding: .utf8)) ?? ""
        let said = words.split(whereSeparator: \.isWhitespace).map { $0.split(separator: "=", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }
        return ProcessInfo.processInfo.environment.merging(said) { a, _ in a }
    }()
    private static func size(_ k: String, _ n: Int) -> Int { env[k].flatMap(Int.init) ?? n }
    private static let old = "CREATE INDEX usage_request_run ON usage_request(run)"      // as 95a9afa0 makes it

    /// The page of every frame, in the order they were written since the log was last emptied.
    private func frames(_ m: UsageMac) throws -> [Int] {
        let d = try Data(contentsOf: m.folder.appending(path: "db.sqlite-wal"), options: .alwaysMapped); guard d.count > 32 else { return [] }
        return stride(from: 32, through: d.count - 4120, by: 4120).map { i in (0..<4).reduce(0) { $0 << 8 | Int(d[i + $1]) } }
    }
    private func empty(_ db: Database) async throws { try await db.run("PRAGMA wal_checkpoint(TRUNCATE)") }
    /// The same frames by table and index.
    private func tables(_ frames: [Int], _ db: Database) async throws -> [(name: String, frames: Int, pages: Int)] {
        var of: [Int: String] = [:]; for r in try await db.run("SELECT name,pageno FROM dbstat") { if let p = r["pageno"]?.int { of[Int(p)] = r["name"]?.string } }
        return Dictionary(grouping: frames) { of[$0] ?? "free" }.map { ($0.key, $0.value.count, Set($0.value).count) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
    }
    private func say(_ t: [(name: String, frames: Int, pages: Int)], _ most: Int = 16) -> String { t.prefix(most).map { "\($0.name) \($0.frames)/\($0.pages)" }.joined(separator: ", ") }
    private func stamp(_ s: Int) -> String { at("2026-05-01T10:00:00Z").addingTimeInterval(Double(s)).ISO8601Format() }

    /// One new reply of a chat at work changes one page of each table and index it stands in, and its file keeps its row.
    @Test func oneNewReply() async throws {
        let m = try await UsageMac(), db = m.context.db, counter = await m.engine.usageCounter(), roots = await m.engine.countedRoots()
        for c in 0..<5 { try m.write((0..<40).map { reply("c\(c)-\($0)", stamp($0 * 5 + c), session: "s\(c)") }, "s\(c).jsonl") }
        try await m.count(); let path = m.chats.appending(path: "s0.jsonl").path
        func row() async throws -> Int64? { try await db.run("SELECT rowid n FROM usage_file WHERE path=?", [.text(path)]).first?["n"]?.int }
        func grow(_ i: Int) async throws { try m.append(reply("n\(i)", stamp(300 + i), session: "s0") + "\n", "s0.jsonl"); try await counter.changed([#require(UsageFiles.one(path, roots))]) }
        try await grow(0); let before = try await row(); try await empty(db); try await grow(1)
        let one = try frames(m), all = try await tables(one, db); print("COST one reply: \(one.count) pages, \(say(all, 20))")
        #expect(try await row() == before); #expect(Set(one).count == one.count); #expect(one.count <= 13); #expect(!all.contains { $0.name.hasPrefix("sqlite_autoindex_usage_file") })
        #expect(try await m.report().total.requests == 202)
    }

    /// A database of an older version gets the index in which the requests of a chat stand one behind the other, says the same as before, and can go back to that version.
    @Test func theRunIndexIsMadeAnew() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write((0..<30).map { reply("a\($0)", stamp($0), session: "s1") }); try await m.count(); let was = try await m.report().total
        try await db.run("DROP INDEX usage_request_run"); try await db.run(Self.old)
        let next = UsageCounter(db: db, me: m.id, title: m.id, home: m.home); try await next.prepare()
        func made() async throws -> String? { try await db.run("SELECT sql FROM sqlite_master WHERE name='usage_request_run'").first?["sql"]?.string }
        #expect(try await made()?.hasSuffix("usage_request(run,at)") == true); #expect(try await m.report().total == was)
        try await db.run(Self.old.replacingOccurrences(of: "INDEX ", with: "INDEX IF NOT EXISTS ")); #expect(try await made()?.hasSuffix("(run,at)") == true)
        #expect(try await db.run("SELECT count(*) n FROM usage_request INDEXED BY usage_request_run WHERE run=(SELECT id FROM usage_name WHERE text='s1')").first?["n"]?.int == 30)
    }

    /// Pages a question reads that are not in a cache of the helper's size.
    private func pagesRead(_ m: UsageMac, _ sql: String) throws -> Int {
        var p: OpaquePointer?, now: Int32 = 0, most: Int32 = 0; defer { sqlite3_close(p) }
        guard sqlite3_open_v2(m.folder.appending(path: "db.sqlite").path, &p, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, sqlite3_exec(p, "PRAGMA cache_size=-2000; SELECT count(*) FROM sqlite_master", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        sqlite3_db_status(p, SQLITE_DBSTATUS_CACHE_MISS, &now, &most, 1); try #require(sqlite3_exec(p, sql, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(p)))")
        sqlite3_db_status(p, SQLITE_DBSTATUS_CACHE_MISS, &now, &most, 1); return Int(now)
    }
    /// The requests of a chat that goes on for months lie all over the table. While it waits to be joined, usage by app reads each page of them once, of a day only that day, and says the same as when it is joined.
    @Test func aLongChatThatWaitsIsReadOnce() async throws {
        let m = try await UsageMac(), db = m.context.db, store = await m.engine.usageCounter().store, me = m.id, n = 60_000, first = at("2026-01-01T00:00:00Z"), from = first.timeIntervalSince1970, day = 86400.0, step = 119 * day / Double(n)
        for c in ["long", "other"] { try m.write([reply(c, "2026-01-01T00:00:00Z", session: c)], c + ".jsonl") }; try await m.count()
        try await store.change { [store] db in
            let w = store.words, mac = try w.id(me, db), provider = try w.id("claude", db), model = try w.id("amber", db), project = try w.id("Park", db), folder = try w.id("claude:default", db), long = try w.id("long", db), other = try w.id("other", db)
            for (i, key) in (0..<n).map({ ($0, WritesCostPagesTests.key($0)) }).sorted(by: { $0.1 < $1.1 }) {
                let run = i % 6 == 0 ? long : other, time = from + Double(i) * step, out = Int64(i % 900)
                try db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) VALUES(?,?,?,?,?,?,?,0,?,0,0,10,20000,300,0,?,20)", [.int(key), .real(time), .int(provider), .int(model), .int(project), .int(run), .int(run), .int(mac), .int(out)])
                try db.run("INSERT INTO usage_copy(key,mac,ran,folder,account,rev,own) VALUES(?,?,1,?,0,?,0)", [.int(key), .int(mac), .int(folder), .int(try w.nextRev(db))])
            }
        }
        try await store.sumHours(me: me); #expect(await !m.engine.joinRuns(nil, deadline: 120))
        let whole = UsageQuery(.custom, from: first, by: .app, zone: "UTC"), one = UsageQuery(.custom, from: first.addingTimeInterval(40 * day), to: first.addingTimeInterval(41 * day), by: .app, zone: "UTC")
        func said(_ q: UsageQuery) async throws -> UsageReport { try await store.report(q, me: me, prices: nil, now: at("2026-12-01T00:00:00Z")) { _ in UsageCoverage([]) } }      // whoever asks the engine has what waits joined first
        let was = [try await said(whole), try await said(one)]; #expect(was[0].total.requests == n + 2)
        try await db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text='long'")
        let now = [try await said(whole), try await said(one)]; #expect(try await db.run("SELECT 1 x FROM run_dirty").count == 1, "it still waits")
        #expect(now.map(\.total) == was.map(\.total)); #expect(now.map { $0.rows.map(\.figures) } == was.map { $0.rows.map(\.figures) })
        func size(_ name: String) async throws -> Int { Int(try await db.run("SELECT count(*) n FROM dbstat WHERE name=?", [.text(name)]).first?["n"]?.int ?? 0) }
        let count = "SELECT count(*),sum(output) FROM ", table = try await size("usage_request"), index = try await size("usage_request_run")
        let all = try pagesRead(m, count + UsageStore.waiting(from: from, to: from + 120 * day)), short = try pagesRead(m, count + UsageStore.waiting(from: from + 40 * day, to: from + 41 * day))
        let byTime = try pagesRead(m, count + "run_dirty d CROSS JOIN usage_request r INDEXED BY usage_request_run ON r.run=d.run")
        print("COST a chat of \(n / 6) that waits: \(all) pages read, one day \(short), by time \(byTime); the table has \(table), the index \(index)")
        #expect(all <= table + index); #expect(short <= 100); #expect(byTime > 2 * all, "the two ways can be told apart here")
    }

    /// An end that comes without a new request has its chat joined again: saving the chat's row marks it. Whoever changes how that row is saved keeps the mark.
    @Test func anEndAloneIsJoined() async throws {
        let m = try await UsageMac(folderName: "codex:default"), db = m.context.db
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), total("2026-05-01T10:01:00Z", [100, 0, 0, 10, 0])], "c1.jsonl")
        try await m.count(); _ = await m.engine.index(deadline: 20); #expect(await !m.engine.joinRuns(nil, deadline: 20))
        func waits() async throws -> Bool { try await !db.run("SELECT 1 x FROM run_dirty d JOIN usage_name n ON n.id=d.run WHERE n.text='c1'").isEmpty }
        func ended() async throws -> Date? { try await m.facts().runs.first { $0.run == "c1" }?.ended }
        #expect(try await !waits()); #expect(try await ended() == nil)
        try m.append(#"{"timestamp":"2026-05-01T10:02:00Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"done"}}"# + "\n", "c1.jsonl")
        _ = await m.engine.index(deadline: 20, rest: 0, count: false); #expect(try await waits())      // read for finding alone, nothing is counted
        #expect(await !m.engine.joinRuns(nil, deadline: 20)); #expect(try await ended() == at("2026-05-01T10:02:00Z"))
    }

    private static func asks(_ what: String) -> Bool { env["WRITES_COST"]?.split(separator: ",").contains { $0 == what } ?? false }
    private static func key(_ i: Int) -> Int64 { var z = UInt64(bitPattern: Int64(i)) &* 0x9E3779B97F4A7C15 &+ 0x1234567; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return Int64(bitPattern: z ^ (z >> 31)) }
    /// Five chats at work in a database of the owner's size: `n` requests, of these about 3,000 in each of the five, and 14,000 other chats that were read to their end.
    private final class Home {
        let m: UsageMac, db: Database, counter: UsageCounter, store: UsageStore, roots: [UsageRoot]; var replies = 0, waits: [Double] = []
        init(_ m: UsageMac) async throws { self.m = m; db = m.context.db; counter = await m.engine.usageCounter(); store = await counter.store; roots = await m.engine.countedRoots() }
        func fill(_ n: Int, _ first: [String]) async throws {
            for c in 0..<5 { try m.write((0..<40).map { reply("c\(c)-\($0)", first[$0 * 5 + c], session: "s\(c)") }, "s\(c).jsonl") }
            try await m.count(); await m.engine.indexRecent(rest: 0); try await db.run("PRAGMA cache_size=-200000"); let me = m.id
            let keys = (0..<n).map { ($0, WritesCostPagesTests.key($0)) }.sorted { $0.1 < $1.1 }, base = at("2026-01-01T00:00:00Z").timeIntervalSince1970, step = 119.0 * 86400 / Double(n)
            for from in stride(from: 0, to: n, by: 100_000) {
                try await store.change { [store] db in
                    let w = store.words, mac = try w.id(me, db), provider = try w.id("claude", db), model = try w.id("amber", db), project = try w.id("Park", db), folder = try w.id("claude:default", db)
                    for (i, key) in keys[from..<min(from + 100_000, n)] {
                        let chat = try w.id(i % 27 == 0 ? "s\(i / 27 % 5)" : "old\(i / 200)", db), time = base + Double(i) * step
                        try db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) VALUES(?,?,?,?,?,?,?,0,?,0,0,10,20000,300,0,500,20)", [.int(key), .real(time), .int(provider), .int(model), .int(project), .int(chat), .int(chat), .int(mac)])
                        try db.run("INSERT INTO usage_proof(key,seen,bits) VALUES(?,?,2)", [.int(key), .int(Int64(time * 1000))])
                        try db.run("INSERT INTO usage_copy(key,mac,ran,folder,account,rev,own) VALUES(?,?,1,?,0,?,0)", [.int(key), .int(mac), .int(folder), .int(try w.nextRev(db))])
                    }
                }
            }
            try await db.transaction { db in for i in 0..<14_000 { try db.run("INSERT INTO usage_file VALUES(?,?,?,?)", [.text("/made-up/projects/-Users-somebody-Developer-Project-\(i % 40)/\(WritesCostPagesTests.key(i + 90_000_000)).jsonl"), .int(90_000), .real(base + Double(i)), .blob(Data(repeating: 97, count: 1200 + i % 900))]) } }
            try await store.sumHours(me: m.id); try await db.run("DELETE FROM run_dirty")
            try await db.run("PRAGMA cache_size=-2000"); try await db.run("PRAGMA shrink_memory")
        }
        /// So many new replies, spread over the five, are read and saved together.
        func save(_ each: Int, _ stamp: (Int) -> String) async throws {
            var files: [(file: TranscriptFile, folder: String)] = []; let before = replies
            for c in 0..<5 {
                let count = each / 5 + ((c + before) % 5 < each % 5 ? 1 : 0); guard count > 0 else { continue }
                var lines = ""; for _ in 0..<count { replies += 1; lines += reply("n\(replies)", stamp(replies), session: "s\(c)") + "\n" }
                try m.append(lines, "s\(c).jsonl"); files.append(try #require(UsageFiles.one(m.chats.appending(path: "s\(c).jsonl").path, roots)))
            }
            let a = ProcessInfo.processInfo.systemUptime; try await counter.changed(files); waits.append(ProcessInfo.processInfo.systemUptime - a)
        }
    }
    /// What goes back into the database when the log is taken over every `limit` pages.
    private func back(_ all: [Int], _ limit: Int) -> (rounds: Int, pages: Int) { stride(from: 0, to: all.count - limit + 1, by: limit).reduce(into: (0, 0)) { $0.0 += 1; $0.1 += Set(all[$1..<$1 + limit]).count } }

    /// Off unless asked for with WRITES_COST=pages. Says pages for each save and request, what other limits of the log would write, and the longest save.
    @Test(.enabled(if: asks("pages"))) func atTheOwnersSize() async throws {
        let saves = Self.size("WRITES_SAVES", 600), each = Self.size("WRITES_EACH", 12)
        for old in [true, false] {
            let m = try await UsageMac(), h = try await Home(m), db = m.context.db, way = old ? "index on run" : "index on run and time"
            try await h.fill(Self.size("WRITES_BEFORE", 400_000), (0..<200).map(stamp)); try await empty(db); let t = ProcessInfo.processInfo.systemUptime
            try await db.run("DROP INDEX usage_request_run"); try await db.run(old ? Self.old : "CREATE INDEX usage_request_run ON usage_request(run,at)")
            print(String(format: "COST %@: made in %.2f s, %d pages in the log for it", way, ProcessInfo.processInfo.systemUptime - t, try frames(m).count))
            func save() async throws { try await h.save(each) { stamp(300 + $0 * 2) } }
            try await save(); try await db.run("PRAGMA wal_autocheckpoint=0"); try await empty(db); for _ in 0..<saves { try await save() }
            let all = try frames(m), many = saves * each
            print(String(format: "COST %@: %d saves of %d requests, %d pages into the log, %.1f a save, %.2f a request, %d different; %@", way, saves, each, all.count, Double(all.count) / Double(saves), Double(all.count) / Double(many), Set(all).count, say(try await tables(all, db), 20)))
            for limit in [2000, 4000, 8000, 16_000, 32_000] where all.count > limit {
                let b = back(all, limit), f = Double(b.rounds * limit), share = f / Double(all.count) * Double(many)
                print(String(format: "COST %@: limit %d: %d different pages at each take-over, %.1f KB a request, of these %.1f KB the log", way, limit, b.pages / b.rounds, (f * 4120 + Double(b.pages) * 4096) / share / 1000, f * 4120 / share / 1000))
            }
            for limit in [2000, 8000, 16_000] {
                try await empty(db); try await db.run("PRAGMA wal_autocheckpoint=\(limit)"); h.waits = []; var last = 0
                while h.waits.count < 4000 { try await save(); let now = try m.folder.appending(path: "db.sqlite-wal").resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0; if now == last, now >= limit * 4120 { break }; last = now }
                let s = h.waits.sorted(); print(String(format: "COST %@: with a limit of %d the longest save took %.1f ms, the second %.1f, the middle one %.1f, of %d", way, limit, s.last! * 1000, s.dropLast().last! * 1000, s[s.count / 2] * 1000, s.count))
            }
        }
    }

    /// Off unless asked for with WRITES_COST=hour. Five agents that answer every ten seconds, for some hours each time: saved every 3, 15, 30 or 60 seconds, read for finding every minute.
    @Test(.enabled(if: asks("hour"))) func anHourAtWork() async throws {
        let m = try await UsageMac(), h = try await Home(m), db = m.context.db; try await h.fill(Self.size("WRITES_BEFORE", 400_000), (0..<200).map(stamp)); try await db.run("PRAGMA wal_autocheckpoint=0")
        func save(_ n: Int) async throws { try await h.save(n) { stamp(300 + $0 * 2) } }
        try await save(5)
        for gap in [3, 15, 30, 60] {
            try await empty(db); var said = 0, all: [Int] = [], hours = 0
            while all.count < 32_000, hours < 6 {       // two rounds of the largest limit
                for t in stride(from: gap, through: 3600, by: gap) { let due = hours * 1800 + t / 2; try await save(due - said); said = due; if t % 60 == 0 { await m.engine.indexRecent(rest: 0) } }
                hours += 1; all = try frames(m)
            }
            let log = Double(all.count) * 4120 / 1e6 / Double(hours)
            let ways = [8000, 16_000].map { limit in
                let b = back(all, limit), each = Double(b.pages) / Double(max(b.rounds, 1)), more = each * Double(all.count) / Double(limit) / Double(hours) * 4096 / 1e6
                return String(format: "taken over every %d: %.0f different pages each time, %.1f MB back into the database, %.1f MB together", limit, each, more, log + more)
            }
            print(String(format: "COST an hour, saved every %d s: %d requests in %d hours, %d pages into the log = %.1f MB an hour; %@; %@", gap, said, hours, all.count, log, ways.joined(separator: "; "), say(try await tables(all, db), 26)))
        }
    }
}
