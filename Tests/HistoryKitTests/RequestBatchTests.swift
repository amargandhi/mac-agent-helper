import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct RequestBatchTests {
    private let small = BatchLimits(requests: 60, bytes: 1 << 20, files: 20, run: 7, hold: 0.5)
    private let time = "2026-05-01T10:00:00Z", later = "2026-05-01T11:00:00Z"
    private let owner = #"{"type":"session-owner","sessionId":"s1","accountUuid":"11111111-aaaa-4aaa-8aaa-111111111111","organizationUuid":"22222222-bbbb-4bbb-8bbb-222222222222"}"#
    private let context = #"{"type":"attachment","sessionId":"s1","attachment":{"type":"session_context","context":{"userEmail":"test@example.com"}}}"#
    private let folder = "claude:default"
    private var correction: Int64 { UsageItem.key("codex|c1|\(at(time).timeIntervalSince1970)|[100, 0, 0, 10, 0]") }
    private enum Crash: Error { case stopped }

    private func chats(_ m: UsageMac, reverse: Bool = false) throws {
        let copy = reply("0", time, session: "fork").replacingOccurrences(of: #""parentUuid":null"#, with: #""forkedFrom":{"sessionId":"s1"}"#)
        let cost = #"{"type":"cost-state","sessionId":"s1","startTime":\#(Int(at(time).timeIntervalSince1970 * 1000)),"modelUsage":{"amber":{"inputTokens":500,"outputTokens":250,"costUSD":1.25}}}"#
        let gravity = #"{"type":"PLANNER_RESPONSE","step_index":4,"created_at":"2026-05-01T10:00:00Z","model":"sky","input_tokens":8,"cache_read_tokens":900,"output_tokens":3}"#
        let files: [(String, [String])] = [
            ("s1.jsonl", [owner, context, said("First")] + (0..<25).map { reply(String($0), time) } + [cost]),
            ("again.jsonl", [reply("1", later, out: 19), reply("2", later, out: 12)]),
            ("fork.jsonl", [copy, reply("new", later, session: "fork")]),
            ("s1/subagents/agent-a7.jsonl", [reply("sub", time, agent: "a7")]),
            ("s2.jsonl", [reply("other", later, session: "s2")]),
            ("codex.jsonl", [meta("c1", time), turn(time), total(time, [100,0,0,10,0], last: [20,0,0,2,0]), record("resp", later, [12,0,0,4,0])]),
            ("brain/pond/.system_generated/logs/transcript_full.jsonl", [gravity])
        ]
        for (i, f) in files.enumerated() {
            try m.write(f.1, f.0); try m.date(f.0, at(later) + Double(reverse ? -i : i))
        }
    }

    private func counter(_ m: UsageMac, _ name: String, _ limits: BatchLimits, seed: Bool = false) async throws -> UsageCounter {
        let db = try Database(path: m.folder.appending(path: name).path)
        let c = UsageCounter(db: db, me: m.id, title: "One", home: m.folder.path)
        await c.gather(limits); try await c.prepare()
        guard seed else { return c }
        let store = await c.store, w = store.words, t = at(time).timeIntervalSince1970, me = m.id
        let path = m.chats.appending(path: "codex.jsonl").path, origin = m.chats.appending(path: "s1.jsonl").path
        try await store.change { db in
            try db.run("CREATE TABLE usage_signin(folder TEXT,account TEXT,since REAL,until REAL)")
            try db.run("INSERT INTO usage_signin VALUES(?1,'claude/one',0,?2),(?1,'claude/two',?2,NULL)", [.text(folder), .real(t + 60)])
            try db.run("INSERT INTO usage_session VALUES('s2',?,'claude/two',NULL)", [.real(t + 3600)])
            // The older reader counted the inherited prefix as part of this request.
            let old = UsageItem(key: correction, at: t, provider: .codex, model: "mint", project: "Brook", chat: "c1", run: "c1", tokens: .init(newInput: 100, output: 10))
            let mac = try w.id(me, db)
            try w.put(old, mac: mac, own: true, folder: try w.id(folder, db), account: 0, db)
            try db.run("INSERT INTO usage_file VALUES(?,-2,0,NULL)", [.text(path)])
            let sample = UsageItem(key: 17, at: t - 1, provider: .claude, model: "amber", project: nil, chat: "s1", run: "s1", tokens: .init(output: 3), t3: true, t3File: UsageItem.key(origin))
            let learned = try w.learn(sample, mac: mac, own: true, db)
            #expect(learned)
        }
        return c
    }

    private func count(_ c: UsageCounter, _ m: UsageMac) async throws {
        _ = try await c.count([UsageRoot(url: m.chats, folder: folder)], until: .infinity, rest: 0, past: false)
    }

    private func rows(_ db: Database, _ table: String, _ words: Set<String>) async throws -> [String] {
        let names = Dictionary(uniqueKeysWithValues: try await db.run("SELECT * FROM usage_name").map { ($0["id"]!.int!, $0["text"]!.string!) })
        return try await db.run("SELECT * FROM " + table).map { row in
            row.keys.sorted().compactMap { k -> String? in
                if table == "usage_copy", k == "rev" { return nil }
                let v = row[k]!
                return k + "=" + (words.contains(k) ? names[v.int!]! : String(reflecting: v))
            }.joined(separator: "|")
        }.sorted()
    }

    private func report(_ c: UsageCounter) async throws -> Data {
        let q = UsageQuery(.custom, from: at(time) - 3600, to: at(later) + 3600, by: .account, zone: "UTC")
        var cover = try await c.coverage()
        #expect(cover.complete && cover.to != nil && cover.filesLeft == 0)
        cover.to = at(later) + 7200  // The two counts started at different times.
        let coverage = UsageCoverage([cover])
        let r = try await c.store.report(q, me: "one", prices: nil, now: at(later) + 7200) { _ in coverage }
        return try Wire.encoder().encode(r)
    }

    private func compare(_ actual: UsageCounter, _ expected: UsageCounter) async throws {
        let tables: [String: Set<String>] = [
            "usage_request": ["provider","model","project","chat","run","account","mac"],
            "usage_copy": ["mac","folder","account"], "usage_proof": [], "usage_run": ["run"],
            "usage_told": [], "usage_link": [], "run_tally": ["run"], "usage_total": ["chat","model","mac"]
        ]
        for (table, words) in tables {
            let wanted = try await rows(expected.store.db, table, words)
            #expect(!wanted.isEmpty, "\(table)")
            #expect(try await rows(actual.store.db, table, words) == wanted, "\(table)")
        }
        let wanted = try await report(expected)
        #expect(try await report(actual) == wanted)
    }

    private func revisions(_ db: Database) async throws -> [Int64: [Int64]] {
        let rows = try await db.run("SELECT c.key,c.rev,p.seen,p.bits FROM usage_copy c JOIN usage_proof p ON p.key=c.key WHERE c.rev>0")
        let own = try await db.run("SELECT count(*) n,count(DISTINCT rev) distinct_revs FROM usage_copy WHERE rev>0").first
        #expect(own?["n"]?.int == Int64(rows.count) && own?["distinct_revs"]?.int == Int64(rows.count))
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["key"]!.int!, [$0["rev"]!.int!, $0["seen"]!.int!, $0["bits"]!.int!]) })
    }

    @Test(arguments: [false, true]) func matchesToday(reverse: Bool) async throws {
        let m = try await UsageMac()
        try chats(m, reverse: reverse)
        let old = try await counter(m, "old", .today, seed: true), new = try await counter(m, "new", small, seed: true)
        try await count(old, m); try await count(new, m)
        try await compare(new, old)
        let db = await new.store.db, watch = await new.store.batches
        #expect(watch.batches == 1 && watch.commits > 3 && watch.requests > 25 && watch.longest > 0)
        #expect(try await db.run("SELECT * FROM usage_t3").isEmpty)
        #expect(try await db.run("SELECT output FROM usage_request WHERE key=?", [.int(correction)]).first?["output"]?.int == 2)
        #expect(try await db.run("SELECT 1 FROM usage_withdrawn WHERE key=?", [.int(correction)]).count == 1)
        #expect(try await db.run("SELECT 1 FROM usage_name WHERE text='claude/two'").count == 1)
        let before = try await revisions(db)
        try await db.run("UPDATE usage_file SET size=-2,mark=NULL")
        let again = try await counter(m, "new", small)
        try await count(again, m)
        #expect(await again.bytesRead > 0)
        #expect(try await revisions(db) == before)
    }

    @Test func restartAfterEveryCommit() async throws {
        let m = try await UsageMac()
        try chats(m)
        let reference = try await counter(m, "all", small, seed: true)
        try await count(reference, m)
        let commits = await reference.store.batches.commits
        try #require(commits > 3)
        for stop in 1...commits {
            let name = "stop-\(stop)", c = try await counter(m, name, small, seed: true)
            let store = await c.store
            store.batches.afterCommit = { if $0 == stop { throw Crash.stopped } }
            await #expect(throws: Crash.self) { try await count(c, m) }
            let marks = try await store.db.run("SELECT 1 FROM usage_file WHERE size>=0")
            #expect(marks.count == (stop == commits ? 7 : 0))
            var saved = try await revisions(store.db)
            // The recovered request remains visible until the real chat is committed.
            let recovered = try await store.db.run("SELECT output FROM usage_request JOIN usage_t3 ON k=key WHERE key=17")
            if stop < commits {
                #expect(recovered.count == 1 && recovered.first?["output"]?.int == 3)
                let prior = saved.removeValue(forKey: 17)
                #expect(prior != nil)
                saved[correction] = nil // Still awaiting its correction.
            } else {
                #expect(recovered.isEmpty && saved[17] == nil)
            }
            let next = try await counter(m, name, small)
            try await count(next, m)
            try await compare(next, reference)
            let after = try await revisions(next.store.db)
            #expect(after[17] == nil)
            #expect(try await next.store.db.run("SELECT 1 FROM usage_withdrawn WHERE key=17").count == 1)
            #expect(saved.allSatisfy { after[$0.key] == $0.value })
        }
    }

    private func settings(_ db: Database) async throws -> [Int64] {
        let cache = try await db.run("PRAGMA cache_size").first?.values.first?.int
        let pages = try await db.run("PRAGMA wal_autocheckpoint").first?.values.first?.int
        return [cache, pages].compactMap { $0 }
    }

    private func items() -> [UsageStore.Read] {
        let t = at(time).timeIntervalSince1970
        let items = (-10...10).reversed().map { key in
            UsageItem(key: Int64(key), at: t, provider: .claude, model: "amber", project: nil, chat: "s1", run: "s1", tokens: .init(output: 2))
        }
        return [.init(items: items, folder: folder)]
    }

    @Test(arguments: ["success", "error", "cancel", "generation"])
    func restoresSettings(_ end: String) async throws {
        let m = try await UsageMac(), c = try await counter(m, "settings", small)
        let store = await c.store, db = store.db
        try await db.run("PRAGMA cache_size=1234")
        try await db.run("PRAGMA wal_autocheckpoint=2345")
        if end == "error" {
            try await db.run("CREATE TEMP TRIGGER fail_run BEFORE INSERT ON usage_request WHEN new.key=0 BEGIN SELECT raise(ABORT,'interrupted'); END")
        }
        let file = TranscriptFile(url: m.chats.appending(path: "a.jsonl"), size: 9, modified: 1)
        let done = UsageStore.Done(file: file, mark: UsageMark(), finished: true)
        let work = Task {
            try await store.saveSorted(items(), [done], me: "one", signIns: .init(), generation: nil, limits: small) {
                #expect(try await settings(db) == [-16000, 32000])
                if store.batches.commits == 2, end == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
                if store.batches.commits == 4, end == "generation" { try await db.set("records.change", "new") }
            }
        }
        switch end {
        // Stopping the count only leaves out the rests: what was read goes in.
        case "success", "cancel": try await work.value
        case "error": await #expect(throws: Database.SQLError.self) { try await work.value }
        default: await #expect(throws: CancellationError.self) { try await work.value }
        }
        #expect(try await settings(db) == [1234, 2345])
        let files = try await db.run("SELECT path,size,mark IS NULL AS unread FROM usage_file")
        let finished = end == "success" || end == "cancel"
        #expect(files.count == 1 && files.first?["path"]?.string == file.url.path)
        #expect(files.first?["size"]?.int == (finished ? file.size : -1))
        #expect(files.first?["unread"]?.int == (finished ? 0 : 1))
        let keys = try await db.run("SELECT key FROM usage_request ORDER BY key").compactMap { $0["key"]?.int }
        #expect(keys == (end == "error" ? Array(Int64(-10)...(-4)) : Array(Int64(-10)...10)))
    }

    /// Pages of another Mac take more room for themselves at any moment and give it back. Whoever ends last, the usual room is left.
    @Test(arguments: [(2, 4), (1, 3), (2, 9), (0, 2), (0, 9)])
    func leavesTheRoomOfOthers(took: Int, gave: Int) async throws {
        let m = try await UsageMac(), c = try await counter(m, "room", small)
        let store = await c.store, db = store.db
        func take() async throws { try await db.run("PRAGMA cache_size=-32000") }
        func give() async throws { try await db.run("PRAGMA cache_size=-2000") }
        if took == 0 { try await take() }
        var pauses = 0
        try await store.saveSorted(items(), [], me: m.id, signIns: .init(), generation: nil, limits: small) {
            pauses += 1
            if pauses == took { try await take() }
            if pauses == gave { try await give() }
        }
        #expect(pauses == 4)
        if gave > pauses { #expect(try await settings(db) == [-32000, 8000]); try await give() }
        #expect(try await settings(db) == [-2000, 8000])
    }

    @Test func liveOwnerBetweenRuns() async throws {
        let m = try await UsageMac(), c = try await counter(m, "live", small)
        let store = await c.store, db = store.db, watch = store.batches
        var reads = items()
        var copy = reads[0].items[0]; copy.copiedIn = "fork"
        reads.append(.init(items: [copy], folder: folder))
        var pauses = 0
        try await store.saveSorted(reads, [], me: m.id, signIns: .init(), generation: nil, limits: small) {
            pauses += 1
            if pauses == 2 {
                let first = try await db.run("SELECT key FROM usage_request ORDER BY key").compactMap { $0["key"]?.int }
                #expect(first == Array(Int64(-10)...(-4)))
                let start = ProcessInfo.processInfo.systemUptime
                try m.write([owner, context, reply("live", later)], "live.jsonl")
                try await c.changed(UsageFiles.list(.init(url: m.chats, folder: folder)).files)
                #expect(try await db.run("SELECT 1 FROM usage_request WHERE key=?", [.int(UsageItem.key("claude|mlive|rlive"))]).count == 1)
                #expect(ProcessInfo.processInfo.systemUptime - start < 5)
            } else if pauses > 2 {
                #expect(try await db.run("SELECT 1 FROM usage_request WHERE key BETWEEN -3 AND 9 AND account=0").isEmpty)
                #expect(try await db.run("SELECT 1 FROM usage_request WHERE key=10").isEmpty)
            }
        }
        #expect(pauses == 4 && watch.commits == 6)
        let other = try await counter(m, "ordered", .today), ordered = await other.store
        let files = UsageFiles.list(.init(url: m.chats, folder: folder)).files
        try await other.changed(files)
        try await ordered.save(reads, [], me: m.id, signIns: .init())
        let account = try #require(try await ordered.db.run("SELECT n.text FROM usage_request r JOIN usage_name n ON r.account=n.id WHERE r.key=10").first?["text"]?.string)
        #expect(!account.isEmpty)
        let assigned = try await db.run("SELECT n.text FROM usage_request r JOIN usage_name n ON r.account=n.id WHERE r.key BETWEEN -3 AND 10")
        #expect(assigned.count == 14 && assigned.allSatisfy { $0["text"]?.string == account })
    }

    @Test func overlappingTalliesKeepTheSameSourceInEitherOrder() async throws {
        let m = try await UsageMac(), c = try await counter(m, "tallies", small)
        let store = await c.store
        try await store.change { db in
            let a = "first.jsonl", b = "second.jsonl"
            for paths in [[a, b], [b, a]] {
                try db.run("DELETE FROM run_tally")
                var t = RunTally()
                t.run = "s1"; t.whole = true; t.last = 1
                for path in paths { try store.saveTally(t, of: path, db) }
                let row = try db.run("SELECT file FROM run_tally").first
                #expect(row?["file"]?.int == max(UsageItem.key(a), UsageItem.key(b)))
                t.last = 2
                try store.saveTally(t, of: paths[0], db)
                let advanced = try db.run("SELECT file,at FROM run_tally").first
                #expect(advanced?["file"]?.int == UsageItem.key(paths[0]))
                #expect(advanced?["at"]?.double == 2)
            }
        }
    }

    /// A chat that waits to be saved goes on meanwhile. The new line is counted at once, and the next look at the chats leaves it as if it had been read in one go.
    @Test func aChatGoesOnWhileItIsSaved() async throws {
        let m = try await UsageMac(); try chats(m)
        let c = try await counter(m, "goes-on", small), store = await c.store, lines = 30, root = UsageRoot(url: m.chats, folder: folder)
        store.batches.afterCommit = { n in
            guard n == 2 else { return }
            for i in 0..<lines { try m.append(reply("more\(i)", later) + "\n", "s1.jsonl") }
            Task { try await c.changed(UsageFiles.list(root).files.filter { $0.file.url.lastPathComponent == "s1.jsonl" }) }
        }
        try await count(c, m); store.batches.afterCommit = nil
        try await count(c, m)
        #expect(try await store.db.run("SELECT 1 FROM usage_request WHERE at=?", [.real(at(later).timeIntervalSince1970)]).count >= lines)
        let fresh = try await counter(m, "fresh", .today); try await count(fresh, m)
        try await compare(c, fresh)
        #expect(try await c.coverage().complete)
    }

    @Test func earlierChatIsQueuedBeforeAndAfterTheRuns() async throws {
        let m = try await UsageMac(), c = try await counter(m, "earlier", small)
        let store = await c.store, db = store.db, change = at(time).timeIntervalSince1970 + 60
        var signIns = UsageStore.SignIns()
        signIns.rows[folder] = [.init(account: "one", since: 0, until: change), .init(account: "two", since: change, until: nil)]
        var reads = items(), recent = reads[0].items[0]
        recent.key = 101; recent.at = change + 60
        try await store.save([.init(items: [recent], folder: folder)], [], me: m.id, signIns: signIns)
        reads[0].items[0].at = recent.at
        try await store.saveSorted(reads, [], me: m.id, signIns: signIns, generation: nil, limits: small) {
            if store.batches.commits == 2 {
                #expect(try await db.run("SELECT 1 FROM usage_heard WHERE session='s1'").count == 1)
                try await db.run("DELETE FROM usage_heard")
            }
        }
        #expect(try await db.run("SELECT 1 FROM usage_heard WHERE session='s1'").count == 1)
    }

    @Test(arguments: ["requests", "files", "bytes"])
    func gatheringStopsAtEachLimit(_ which: String) async throws {
        let m = try await UsageMac()
        for n in 0..<5 { try m.write([reply(String(n), time)], "\(n).jsonl") }
        var limits = small
        switch which {
        case "requests": limits.requests = 2
        case "files": limits.files = 2
        default: limits.bytes = 8192
        }
        let c = try await counter(m, "limits", limits), watch = await c.store.batches
        watch.afterCommit = { _ in throw Crash.stopped }
        try await count(c, m)
        #expect(watch.requests == 5 && watch.batches == 3 && watch.commits == 3)
    }

    @Test func longFileKeepsOneMark() async throws {
        let m = try await UsageMac()
        let lines = (0..<6200).map { reply(String($0), time).replacingOccurrences(of: #""type":"text""#, with: #""type":"tool_use","name":"Read""#) }
        try m.write([owner, context] + lines)
        var limits = BatchLimits.catchUp; limits.run = 1000
        let old = try await counter(m, "old", .today), new = try await counter(m, "new", limits)
        try await count(old, m); try await count(new, m)
        let db = await new.store.db, watch = await new.store.batches
        #expect(await old.store.batches.batches >= 3)
        #expect(watch.batches == 1 && watch.requests == lines.count && watch.commits == 9)
        let marks = try await db.run("SELECT size,json_extract(CAST(mark AS TEXT),'$.offset') n FROM usage_file")
        #expect(marks.count == 1 && marks.first?["size"]?.int == marks.first?["n"]?.int)
        #expect(try await new.coverage().complete)
        let tally = try await rows(old.store.db, "run_tally", ["run"])
        #expect(tally.count == 1)
        #expect(try await rows(db, "run_tally", ["run"]) == tally)
        #expect(try await db.run("SELECT 1 FROM usage_link").count == 1)
    }
}
