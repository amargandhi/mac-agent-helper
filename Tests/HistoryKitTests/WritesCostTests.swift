import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: WRITES_COST=insert,short,first,live and WRITES_TURNS=3, as variables or as words in the file ~/AgentHelperBuild/writes-cost.
/// Everything is made up, in a folder of its own. Prints counts, times and sizes. Today's way and the new one take turns, each with a database of its own.
@Suite(.serialized) struct WritesCostTests {
    private static let env: [String: String] = {
        let words = (try? String(contentsOfFile: NSHomeDirectory() + "/AgentHelperBuild/writes-cost", encoding: .utf8)) ?? ""
        let said = words.split(whereSeparator: \.isWhitespace).map { $0.split(separator: "=", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }
        return ProcessInfo.processInfo.environment.merging(said) { a, _ in a }
    }()
    private static func asks(_ what: String) -> Bool { env["WRITES_COST"]?.split(separator: ",").contains { $0 == what } ?? false }
    /// Only one way with WRITES_WAY=old or new, for what a whole process uses at most.
    private static let turns: [Bool] = { let way = env["WRITES_WAY"]; return (0..<size("WRITES_TURNS", 1)).flatMap { _ in [true, false] }.filter { way == nil || $0 == (way == "old") } }()
    private static func size(_ k: String, _ n: Int) -> Int { env[k].flatMap(Int.init) ?? n }
    @TaskLocal private static var old = false
    private func p(_ s: String) { print("COST \(Self.old ? "old" : "new") " + s) }
    private func inTurns(_ f: () async throws -> Void) async throws { for old in Self.turns { try await Self.$old.withValue(old) { try await f() } } }
    struct Used { var cpu: Double, written: Double, at: Double, most: Double }
    private func used() -> Used {
        var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        var own = rusage(); getrusage(RUSAGE_SELF, &own); func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return Used(cpu: s(own.ru_utime) + s(own.ru_stime), written: Double(r.ri_diskio_byteswritten), at: ProcessInfo.processInfo.systemUptime, most: Double(r.ri_lifetime_max_phys_footprint))
    }
    private func empty(_ db: Database) async throws { try await db.run("PRAGMA wal_checkpoint(TRUNCATE)") }
    private func say(_ name: String, _ a: Used, _ b: Used, _ n: Int, _ unit: String) {
        p(String(format: "%@: %.1f MB written, %.3f KB for each of %d %@, %.2f s processor, %.1f s, %.0f MB of memory at most so far", name, (b.written - a.written) / 1e6, (b.written - a.written) / 1000 / Double(max(1, n)), n, unit, b.cpu - a.cpu, b.at - a.at, b.most / 1e6))
    }
    private static func mix(_ i: Int) -> Int64 {
        var z = UInt64(bitPattern: Int64(i)) &* 0x9E3779B97F4A7C15 &+ 0x1234567; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return Int64(bitPattern: z ^ (z >> 31))
    }
    private func set(_ m: UsageMac) async { if Self.old { await m.engine.usageCounter().gather(.today); await m.engine.indexer.group(.none) } }

    /// `n` requests that are there already, in the order of their keys.
    private func fill(_ store: UsageStore, _ me: String, _ n: Int) async throws {
        let base = at("2026-01-01T00:00:00Z").timeIntervalSince1970, keys = (0..<n).map { ($0, Self.mix($0)) }.sorted { $0.1 < $1.1 }
        try await store.db.run("PRAGMA cache_size=-200000")
        for from in stride(from: 0, to: n, by: 100_000) {
            try await store.change { db in
                let w = store.words, mac = try w.id(me, db), provider = try w.id("claude", db), model = try w.id("amber", db), project = try w.id("Park", db), folder = try w.id("claude:default", db)
                for (i, key) in keys[from..<min(from + 100_000, n)] {
                    let chat = try w.id("old\(i / 200)", db), time = base + Double(i) * 10
                    try db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) VALUES(?,?,?,?,?,?,?,0,?,0,0,10,20000,300,0,500,20)", [.int(key), .real(time), .int(provider), .int(model), .int(project), .int(chat), .int(chat), .int(mac)])
                    try db.run("INSERT INTO usage_proof(key,seen,bits) VALUES(?,?,2)", [.int(key), .int(Int64(time * 1000))])
                    try db.run("INSERT INTO usage_copy(key,mac,ran,folder,account,rev,own) VALUES(?,?,1,?,0,?,0)", [.int(key), .int(mac), .int(folder), .int(Int64(i + 1))])
                }
            }
        }
        try await store.sumHours(me: me); try await store.db.run("DELETE FROM run_dirty"); try await store.db.run("PRAGMA cache_size=-2000"); try await store.db.run("PRAGMA shrink_memory"); try await empty(store.db)
    }

    /// The gate: 200,000 requests of made-up chats, in random order of their keys, go into 800,000.
    @Test(.enabled(if: asks("insert"))) func insert() async throws { try await inTurns { try await insertOnce() } }
    private func insertOnce() async throws {
        let m = try await UsageMac(), counter = await m.engine.usageCounter(), store = await counter.store; try await counter.prepare(); let before = Self.size("WRITES_BEFORE", 800_000), n = Self.size("WRITES_NEW", 200_000)
        try await fill(store, m.id, before)
        let time = at("2026-06-01T00:00:00Z").timeIntervalSince1970, together = Self.old ? 4000 : BatchLimits.catchUp.requests
        let a = used(); var longest = 0.0, inside = 0.0
        for from in stride(from: 0, to: n, by: together) {
            var reads: [UsageStore.Read] = [], done: [UsageStore.Done] = []
            for c in stride(from: from, to: min(from + together, n), by: 200) {
                reads.append(.init(items: (c..<c + 200).map { i in
                    var t = UsageTokens(); t.newInput = 12; t.cacheRead = 30_000 + i % 1000; t.output = 400
                    return UsageItem(key: Self.mix(i + 50_000_000), at: time + Double(i) * 10, provider: .claude, model: "amber", project: "Brook", chat: "new\(c)", run: "new\(c)", tokens: t)
                }, folder: "claude:default"))
                done.append(.init(file: TranscriptFile(url: URL(filePath: "/made-up/new\(c).jsonl"), size: 90_000, modified: time), mark: UsageMark(), finished: true))
            }
            let x = ProcessInfo.processInfo.systemUptime
            if Self.old { try await store.save(reads, done, me: m.id, signIns: .init()) } else { try await store.saveSorted(reads, done, me: m.id, signIns: .init(), generation: nil, limits: .catchUp, pause: {}) }
            let took = ProcessInfo.processInfo.systemUptime - x; longest = max(longest, took); inside += took
        }
        let b = used(); try await empty(store.db); let c = used()
        #expect(try await store.db.run("SELECT count(*) n FROM usage_request").first?["n"]?.int == Int64(before + n))
        say("insert, before the last checkpoint", a, b, n, "requests"); say("insert, with it", a, c, n, "requests")
        p(String(format: "longest call %.2f s, longest hold %.2f s, %d commits", longest, store.batches.longest, store.batches.commits))
        let set = try await store.db.run("PRAGMA cache_size").first?.values.first?.int, check = try await store.db.run("PRAGMA wal_autocheckpoint").first?.values.first?.int
        #expect(set == -2000 && check == 8000)
        // One ordinary new request with the mark of its chat, twenty times, each put away by itself.
        let d = used()
        for i in 0..<20 {
            let item = UsageItem(key: Self.mix(i + 90_000_000), at: time + Double(i), provider: .claude, model: "amber", project: "Brook", chat: "new0", run: "new0", tokens: UsageTokens(newInput: 1, output: 2))
            try await store.save([.init(items: [item], folder: "claude:default")], [.init(file: TranscriptFile(url: URL(filePath: "/made-up/new0.jsonl"), size: 90_000 + Int64(i), modified: time), mark: UsageMark(), finished: true)], me: m.id, signIns: .init())
        }
        try await empty(store.db); say("one new request at a time", d, used(), 20, "requests")
    }

    private static let words: [String] = (0..<20_000).map { i in let s = "bdfglmnprstvkzh".map(String.init), v = "aeiou".map(String.init); var x = i + 300, out = ""; while x > 0 { out += s[x % 15] + v[(x / 15) % 5]; x /= 75 }; return out }
    /// Mostly a few common words, as people write, and some rare ones.
    private static func text(_ seed: Int, _ n: Int) -> String {
        (0..<n).map { k in let r = UInt64(bitPattern: mix(seed &* 4099 &+ k)), rare = r % 5 == 0; return words[Int(rare ? (r >> 8) % 20_000 : (r >> 8) % 400)] }.joined(separator: " ")
    }
    /// Mostly short chats, some long ones. A prompt, seven replies that use tools, and one that says something.
    private func chats(_ m: UsageMac, _ count: Int) throws -> (requests: Int, words: Int, bytes: Int) {
        let base = at("2026-03-01T00:00:00Z"); var requests = 0, words = 0, bytes = 0, id = 0
        for c in 0..<count {
            let rounds = c % 40 == 0 ? 220 : c % 8 == 0 ? 40 : 4 + c % 5, session = "chat-\(c)"; var lines: [String] = [], time = base.addingTimeInterval(Double(c) * 4000)
            func stamp() -> String { time.addTimeInterval(9); return time.ISO8601Format() }
            for r in 0..<rounds {
                let said = Self.text(id, 60); words += said.utf8.count
                lines.append(#"{"type":"user","uuid":"u\#(c)-\#(r)","sessionId":"\#(session)","turnOrigin":"human","cwd":"/work/Park","timestamp":"\#(stamp())","message":{"role":"user","content":"\#(said)"}}"#)
                for k in 0..<8 {
                    id += 1; let last = k == 7, body = last ? Self.text(id, 180) : ""; if last { words += body.utf8.count }
                    let block = last ? #"{"type":"text","text":"\#(body)"}"# : #"{"type":"tool_use","id":"t\#(id)","name":"Read","input":{"path":"\#(String(repeating: "x", count: 200))"}}"#
                    lines.append(#"{"type":"assistant","uuid":"a\#(id)","sessionId":"\#(session)","requestId":"r\#(id)","cwd":"/work/Park","timestamp":"\#(stamp())","message":{"id":"m\#(id)","model":"amber","role":"assistant","stop_reason":"\#(last ? "end_turn" : "tool_use")","usage":{"input_tokens":12,"cache_read_input_tokens":\#(id % 90_000),"cache_creation_input_tokens":300,"output_tokens":\#(100 + id % 700)},"content":[\#(block)]}}"#)
                    requests += 1
                }
            }
            try m.write(lines, "\(session).jsonl"); try m.date("\(session).jsonl", time); bytes += lines.reduce(0) { $0 + $1.utf8.count + 1 }
        }
        return (requests, words, bytes)
    }
    /// Only the search, over many short chats: a prompt and an answer, seven times in each.
    @Test(.enabled(if: asks("short"))) func short() async throws { try await inTurns { try await shortOnce() } }
    private func shortOnce() async throws {
        let m = try await UsageMac(), db = m.context.db, count = Self.size("WRITES_SHORT", 3600); await set(m); var words = 0; let base = at("2026-03-01T00:00:00Z")
        for c in 0..<count {
            var lines: [String] = [], time = base.addingTimeInterval(Double(c) * 4000)
            for r in 0..<14 {
                let body = Self.text(c * 14 + r, r % 2 == 0 ? 60 : 420); words += body.utf8.count; time.addTimeInterval(9); let who = r % 2 == 0 ? "user" : "assistant"
                lines.append(#"{"type":"\#(who)","uuid":"u\#(r)","sessionId":"short-\#(c)","turnOrigin":"human","cwd":"/work/Park","timestamp":"\#(time.ISO8601Format())","message":{"id":"m\#(c)-\#(r)","role":"\#(who)","content":[{"type":"text","text":"\#(body)"}]}}"#)
            }
            try m.write(lines, "short-\(c).jsonl"); try m.date("short-\(c).jsonl", time)
        }
        try await m.engine.prepare(); try await empty(db); let a = used()
        while await m.engine.index(deadline: 600, rest: 0, count: false) > 0 {}
        try await empty(db); say("first reading of \(count) short chats for the search", a, used(), words / 1000, "KB of words")
        let have = try await db.run("SELECT count(*) n FROM history_messages").first?["n"]?.int; #expect(have == Int64(count * 14))
        try await db.run("CREATE TEMP TABLE writes(what TEXT)")
        for table in ["history_messages", "history_words_due"] { for op in ["INSERT", "UPDATE", "DELETE"] { try await db.run("CREATE TEMP TRIGGER watch_\(table)_\(op) AFTER \(op) ON \(table) BEGIN INSERT INTO writes VALUES('\(table) \(op)'); END") } }
        // Beside a message that was cleared and put back, every other message of the chat is put in anew, as all of them were before.
        if Self.old { try await db.set("records.chats", "1"); try await db.run("INSERT INTO history_messages(run,mid,kind,author,at) SELECT id,'back','user','human',0 FROM history_runs"); try await db.run("DELETE FROM history_words_due"); try await db.run("DELETE FROM writes") }
        func index() async throws -> String { try await db.run("SELECT count(*) n,sum(id) i,sum(length(block)) b FROM history_fts_data").first!.sorted { $0.key < $1.key }.map { "\($0.value)" }.joined(separator: " ") }
        let before = try await index()
        try await db.run("UPDATE history_files SET complete=0,state=NULL"); try await empty(db); let b = used()
        while await m.engine.index(deadline: 600, rest: 0, count: false) > 0 {}
        try await empty(db); say("the same chats read again", b, used(), words / 1000, "KB of words")
        let changed = try await db.run("SELECT count(*) n FROM writes").first?["n"]?.int, same = try await index() == before
        p("rows changed by it: \(changed ?? -1), the index is \(same ? "the same" : "another")"); #expect(Self.old || changed == 0 && same)
    }

    private func all(_ m: UsageMac, share: Double = 1) async throws -> Int {
        var rounds = 0; repeat { rounds += 1 } while await m.engine.catchUp(nil, share: share, slice: 60) && rounds < 200; return rounds
    }
    private func shape(_ db: Database) async throws -> String {
        var out: [String] = []
        for q in ["SELECT count(*) n,sum(key%100003) k,sum(at) a,sum(output) o FROM usage_request", "SELECT count(*) n,count(DISTINCT rev) r FROM usage_copy", "SELECT count(*) n,sum(seen%100003) s FROM usage_proof", "SELECT count(*) n FROM history_runs",
                  "SELECT count(*) n,sum(length(body)) b FROM history_messages JOIN history_fts ON history_fts.rowid=seq", "SELECT count(*) n FROM usage_file WHERE size>0", "SELECT count(*) n FROM history_files WHERE complete=1"] {
            out.append(try await db.run(q).first!.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))
        }
        return out.joined(separator: " | ")
    }

    /// The whole first catch-up, as the helper does it, and then the same chats read once more.
    @Test(.enabled(if: asks("first"))) func first() async throws { try await inTurns { try await firstOnce() } }
    private func firstOnce() async throws {
        let m = try await UsageMac(), db = m.context.db; await set(m); let made = try chats(m, Self.size("WRITES_CHATS", 1200)), counter = await m.engine.usageCounter(), store = await counter.store
        p("\(made.requests) requests, \(made.words / 1_000_000) MB of words, \(made.bytes / 1_000_000) MB of chats")
        try await m.engine.prepare(); try await empty(db); let a = used(), rounds = try await all(m); try await empty(db); let b = used()
        say("first catch-up in \(rounds) rounds", a, b, made.requests, "requests"); p("holds: longest \(store.batches.longest) s, \(store.batches.commits) commits, \(store.batches.batches) batches")
        p(try await shape(db))
        try await db.run("UPDATE history_files SET complete=0,state=NULL"); try await empty(db); let c = used(); while await m.engine.index(deadline: 600, rest: 0, count: false) > 0 {}
        try await empty(db); say("search read again", c, used(), made.words / 1000, "KB of words")
        try await db.run("UPDATE usage_file SET size=-2,mark=NULL"); try await empty(db); let again = UsageCounter(db: db, me: m.id, title: m.id, home: m.home); if Self.old { await again.gather(.today) }
        let d = used(); while try await again.count(m.engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime + 600, rest: 0) {}
        try await empty(db); say("tokens read again", d, used(), made.requests, "requests"); p(try await shape(db))
    }

    /// Lines come in while old chats are counted at a quarter of a core into a large database, as the helper does it.
    @Test(.enabled(if: asks("live"))) func live() async throws { try await inTurns { try await liveOnce() } }
    private func liveOnce() async throws {
        let m = try await UsageMac(), db = m.context.db; await set(m); let made = try chats(m, Self.size("WRITES_CHATS", 1200)), counter = await m.engine.usageCounter(), store = await counter.store; try await counter.prepare()
        try await fill(store, m.id, Self.size("WRITES_BEFORE", 800_000)); let rest = Double(Self.size("WRITES_REST", 3))
        try m.write([reply("live0", "2026-12-01T00:00:00Z", session: "live")], "live.jsonl")
        let work = Task { var n = 0; while try await counter.count(m.engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime + 60, rest: rest, past: false), n < 100 { n += 1 }; return n + 1 }
        let end = Task { _ = try await work.value; return true }; var waits: [Double] = [], i = 0, done = false; let watch = Task { _ = try? await end.value }
        while !done, i < 400 {
            i += 1; try m.append(reply("live\(i)", "2026-12-01T00:\(String(format: "%02d", i / 60)):\(String(format: "%02d", i % 60))Z", session: "live") + "\n", "live.jsonl")
            var s = stat(); let path = m.chats.appending(path: "live.jsonl").path; lstat(path, &s); let from = ProcessInfo.processInfo.systemUptime
            try await counter.changed([(TranscriptFile(path, s), "claude:default")])
            while try await db.run("SELECT count(*) n FROM usage_request WHERE chat=(SELECT id FROM usage_name WHERE text='live')").first?["n"]?.int ?? 0 < Int64(i + 1), ProcessInfo.processInfo.systemUptime - from < 60 { try await Task.sleep(for: .milliseconds(20)) }
            waits.append(ProcessInfo.processInfo.systemUptime - from); try await Task.sleep(for: .milliseconds(700))
            done = try await db.run("SELECT count(*) n FROM usage_file WHERE size>0").first?["n"]?.int ?? 0 >= Int64(Self.size("WRITES_CHATS", 1200))
        }
        await watch.value; let slices = try await work.value, some = waits.sorted()
        p(String(format: "live: %d lines, counted after %.2f s in the middle, %.2f s at most; %d requests of old chats in %d slices", some.count, some[some.count / 2], some.last!, made.requests, slices))
        p(String(format: "batches %d, %.0f requests each, longest hold %.2f s", store.batches.batches, Double(store.batches.requests) / Double(max(1, store.batches.batches)), store.batches.longest))
    }
}
