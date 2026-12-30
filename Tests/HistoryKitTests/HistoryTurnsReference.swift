import CryptoKit
import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

enum TurnsCorpus {
    private enum Kind { case prompt, answer, output }
    private static func line(_ chat: String, _ n: Int, _ kind: Kind, _ text: String, agent: String? = nil) -> String {
        let id = "\(agent ?? chat)-\(n)", role = kind == .answer ? "assistant" : "user"
        let time = String(format: "2026-05-01T10:%02d:%02d.%03dZ", n / 60000 % 60, n / 1000 % 60, n % 1000)
        let side = agent.map { #""agentId":"\#($0)","isSidechain":true,"# } ?? ""
        let content: String
        switch kind {
        case .prompt: content = #""content":"\#(text)""#
        case .output: content = #""content":[{"type":"tool_result","content":"\#(text)"}]"#
        case .answer: content = #""id":"m-\#(id)","model":"amber","stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":5},"content":[{"type":"text","text":"\#(text)"}]"#
        }
        return #"{"type":"\#(role)","uuid":"\#(id)","sessionId":"\#(chat)",\#(side)"entrypoint":"cli","timestamp":"\#(time)","cwd":"/work/Park","message":{"role":"\#(role)",\#(content)}}"#
    }

    private static func large(_ chat: String, blocks: Int, extra: Int = 0) -> String {
        let target = blocks * 65536, output = String(repeating: "Tree height and position. ", count: 72)
        let answer = String(repeating: "The apple trees are by the gate. ", count: 16)
        var text = "", n = 0, left = extra
        func add(_ kind: Kind, _ words: String) { text += line(chat, n, kind, words) + "\n"; n += 1 }
        repeat {
            add(.prompt, "Check orchard row \(n) in \(chat)")
            add(.output, output)
            add(.answer, answer + (n < 10 ? "The example was token = example-value-123 in row \(n)." : "Row \(n) agrees."))
            if left > 0, text.utf8.count >= (target - left) / 2 {
                add(.prompt, "Map the long row " + String(repeating: "orchard ", count: left / 8))
                add(.answer, "The next row starts here.")
                left = 0
            }
        } while text.utf8.count < target
        return text
    }

    static func make(_ m: UsageMac, long: Int = 40, short: Int = 100) throws {
        var date = at("2026-06-01T12:00:00Z")
        func stamp(_ name: String) throws { try m.date(name, date); date.addTimeInterval(-1) }
        func write(_ name: String, _ lines: [String], end: String = "\n") throws { try m.write(lines, name, end: end); try stamp(name) }
        func pack(_ name: String, _ text: String) throws { try PackedChatTests.frame(text).write(to: m.chats.appending(path: name)); try stamp(name) }
        try pack("long.jsonl.zst", large("long", blocks: long, extra: long >= 200 ? (5 << 20) + 1024 : 200 * 1024))
        try pack("second.jsonl.zst", large("second", blocks: 6))
        try write("wide.jsonl", [large("wide", blocks: long / 2)], end: "")
        for i in 0..<short {
            let number = String(format: "%03d", i), chat = "s" + number, name = "s/\(number).jsonl"
            if (i + 1).isMultiple(of: 10) {
                let prompt = #"{"timestamp":"2026-05-01T10:00:02Z","type":"response_item","payload":{"type":"message","id":"\#(chat)-2","role":"user","content":[{"type":"input_text","text":"Find café \#(number)"}]}}"#
                try write(name, [meta(chat, "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), prompt])
            } else {
                let lines = (0..<(2 + i % 4)).map { n in line(chat, n, n.isMultiple(of: 2) ? .prompt : .answer, "Orchard \(number) row \(n)") }
                try write(name, lines)
            }
        }
        try write("half.jsonl", [line("half", 0, .prompt, "Wait for the rest"), String(line("half", 1, .answer, "Still writing").dropLast(8))], end: "")
        try write("bad.jsonl", [line("bad", 0, .prompt, "Check the path"), "{broken}", line("bad", 1, .answer, "The path is clear.")])
        try write("empty.jsonl", [], end: "")
        try write("CHAT.jsonl", [line("CHAT", 1, .prompt, "Draw the new orchard map")])
        try write("older.jsonl", [line("CHAT", 0, .prompt, "Discard the old orchard map")])
        for agent in ["h1", "h2"] {
            let path = "CHAT/subagents/agent-" + agent
            try write(path + ".jsonl", [line("CHAT", 0, .prompt, "Count the trees", agent: agent), line("CHAT", 1, .answer, "Six trees", agent: agent)])
            try write(path + ".meta.json", [agent == "h1" ? #"{"description":"Map the trees"}"# : #"{"description":"Count the pears","parentAgentId":"h1"}"#])
        }
    }
}

func turnsState(_ m: UsageMac) async throws -> [String: String] {
    let root = m.chats.path, current = await m.engine.backlog(), backlog = try #require(current)
    return try await m.context.db.reading { db in
        func lines(_ rows: [String]) -> String { rows.map { $0.replacingOccurrences(of: root, with: "~") }.sorted().joined(separator: "\n") }
        func table(_ rows: [[String: Database.Value]]) throws -> String {
            try lines(rows.map { row in
                var fields: [String: Any] = [:]
                for (key, value) in row {
                    switch value {
                    case .null: fields[key] = NSNull()
                    case .int(let n): fields[key] = n
                    case .real(let n): fields[key] = n
                    case .text(let s): fields[key] = s
                    case .blob(let data):
                        guard var state = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                        // The inode changes in a fresh folder. Packed tails also include file times.
                        state["identity"] = nil
                        if row["path"]?.string?.hasSuffix(".zst") == true { state["tail"] = nil }
                        fields[key] = state
                    }
                }
                return String(decoding: try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
            })
        }
        // seq and the word index row ids follow insertion order. Keep messages even when their text is absent.
        let messages = try db.run("SELECT m.run,m.mid,m.kind,m.author,m.at,f.body FROM history_messages m LEFT JOIN history_fts f ON f.rowid=m.seq")
        let runs = try db.run("SELECT * FROM history_runs"), ids = runs.compactMap { $0["id"]?.string }
        let shown = try RunTitles.find(ids, db)
        var marks: [String] = []
        for key in [HistoryStore.readOnce, HistoryStore.gaps, HistoryStore.left] { marks.append("\(key) = \(try db.get(key) ?? "nil")") }
        // The modification date sets the walk order and is fixed by the fixture.
        let files = try db.run("SELECT path,size,complete,state FROM history_files")
        let words = try db.run("SELECT (SELECT count(*) FROM history_words_due) due,(SELECT count(*) FROM history_words_docsize) docsize")
        return [
            "messages": try table(messages), "runs": try table(runs), "titles": try table(db.run("SELECT * FROM run_title")),
            "shown": lines(ids.map { "\($0) = \(shown[$0] ?? "nil")" }), "files": try table(files), "marks": lines(marks),
            "backlog": lines(["files = \(backlog.files)", "counted = \(backlog.counted)", "searchable = \(backlog.searchable)", "toJoin = \(backlog.toJoin)", "isLeft = \(backlog.isLeft)"]),
            "words": try table(words)
        ]
    }
}

func turnsDigest(_ s: [String: String]) -> [String: String] {
    s.mapValues { SHA256.hash(data: Data($0.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }
}

@Suite struct HistoryTurnsReference {
    // Recorded from 30eda116, after nameRuns assigns IDs to the ten Codex chats
    // without usage. Job cards now give those chats the same IDs during indexing.
    private let frozen = [
        "backlog": "22fb59b08429fb51",
        "files": "50e48151d367febf",
        "marks": "7f0004f1dd84fe2c",
        "messages": "3f9940de6d718e76",
        "runs": "c32cf463faf67ea1",
        "shown": "f56b7d7b0a3e865c",
        "titles": "8423d0445ec14248",
        "words": "1f6a69789cb795a8"
    ]

    private static func record() async throws -> [String: String] {
        let m = try await UsageMac()
        try TurnsCorpus.make(m)
        for _ in 0..<2 {
            _ = await m.engine.index(deadline: 600)
            #expect(await m.engine.indexFailures == 0)
        }
        let before = try await turnsState(m)
        let store = await m.engine.usageCounter().store
        try await store.nameRuns()
        let after = try await turnsState(m)
        let ids = try await m.context.db.run("SELECT n.text name FROM run_dirty d JOIN usage_name n ON n.id=d.run ORDER BY n.text").compactMap { $0["name"]?.string }
        let expected = ["CHAT", "bad", "h1", "h2", "half", "long"] +
            (0..<100).map { String(format: "s%03d", $0) } + ["second", "wide"]
        #expect(ids == expected)
        #expect(before == after)
        return turnsDigest(after)
    }

    @Test func reference() async throws {
        let actual = try await Self.record()
        #expect(actual == frozen)
    }
}

@Suite(.serialized) struct HistoryTurnsCost {
    private static func id(_ i: Int) -> String { String(format: "6f1c2a90-0000-4000-8000-%012d", i) }

    static func fill(_ m: UsageMac, files: Int = 11_528, waiting: Int = 4_000) async throws {
        try await m.engine.prepare()
        let root = m.chats.path, now = Date().timeIntervalSince1970, left = min(900, files)
        let cover = UsageCoverage.Mac(id: m.id, title: m.id, filesLeft: left)
        try await m.context.db.atomically { db in
            let encoder = JSONEncoder()
            let summaries = (0..<30).map { (String(format: "%022d==", $0), "Check the orchard map for tree number \($0)") }
            for i in 0..<files {
                let run = id(i), inside = i < 2500, tool = i < 8000 ? "claude" : "codex", title = "Orchard map \(i)"
                let path = Database.Value.text(root + "/P\(i % 80)/" + (inside ? "subagents/agent-" : "") + run + ".jsonl")
                let last = now - Double(i % 200) * 86400 - Double(i), modified = Database.Value.real(last), size = Int64(120_000 + 100 * i)
                var state = Checkpoint()
                state.id = run; state.tool = tool; state.offset = i < 1364 ? size / 2 : size
                state.started = last - 600; state.last = last; state.title = title; state.model = "amber"; state.author = "owner"
                state.waiting = Dictionary(uniqueKeysWithValues: summaries.prefix(20 + i % 10))
                var mark = UsageMark()
                mark.offset = size; mark.size = size; mark.modified = last
                mark.state.tool = tool == "claude" ? .claude : .codex
                mark.state.chat = run; mark.state.run = run; mark.state.model = "amber"; mark.state.cwd = "/work/Park"
                mark.state.tally = RunTally(run: run, whole: true, last: last)
                mark.state.routes = (0..<(4 + i % 3)).map { j in
                    RunRoute(at: last - 600 + Double(j * 60), app: "cli", how: "said", engine: tool, asked: "amber", effort: j.isMultiple(of: 2) ? "high" : "low", effortHow: "said")
                }
                try db.run("INSERT INTO history_files(path,size,modified,complete,state) VALUES(?,?,?,?,?)", [path, .int(size), modified, .int(i < 1364 ? 0 : 1), .blob(try encoder.encode(state))])
                try db.run("INSERT INTO usage_file(path,size,modified,mark) VALUES(?,?,?,?)", [path, .int(i >= files - left ? -2 : size), modified, .blob(try encoder.encode(mark))])
                try db.run("INSERT INTO history_runs(id,path,tool,started,last_seen,title) VALUES(?,?,?,?,?,?)", [.text(run), path, .text(tool), .real(last - 600), modified, .text(title)])
                if inside { try db.run("INSERT INTO run_title(run,title) VALUES(?,?)", [.text(run), .text(title)]) }
                if i < 300 { try db.run("INSERT INTO run_again VALUES(?,?)", [path, modified]) }
                if i < 50 { try db.run("INSERT INTO past_end VALUES(?,?)", [path, modified]) }
                if i.isMultiple(of: 10) { try db.run("INSERT INTO history_messages(run,mid,kind,author,at) VALUES(?,?,'prompt','owner',?)", [.text(run), .text("p\(i)"), modified]) }
            }
            // Add names last so the run_read trigger does not put every run on the waiting list.
            try db.run("INSERT INTO usage_name(text) SELECT id FROM history_runs")
            try db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE id>0 ORDER BY id LIMIT ?", [.int(Int64(waiting))])
            try db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
            try db.set(HistoryStore.readOnce, "1")
        }
    }

    // What 30eda116 asked.
    private static let oldBacklog = """
        SELECT (SELECT count(*) FROM usage_file) known,
          (SELECT count(*) FROM usage_file WHERE size<0)+(SELECT count(*) FROM run_again a WHERE EXISTS (SELECT 1 FROM usage_file u WHERE u.path=a.path AND u.size>=0)) uncounted,
          EXISTS (SELECT 1 FROM run_again) again,
          (SELECT count(*) FROM history_files)-(SELECT count(*) FROM history_files WHERE complete IS NOT 1) searchable,
          (SELECT count(*) FROM (SELECT 1 FROM history_words_due LIMIT 501)) words,
          (SELECT count(*) FROM run_dirty WHERE run NOT IN (SELECT value FROM json_each(?))) dirty
        """
    private static let oldProgress = """
        SELECT (SELECT count(*) FROM run_dirty) a,(SELECT count(*) FROM run_again) b,(SELECT count(*) FROM history_files WHERE complete=1) c,(SELECT max(seq) FROM history_messages) d,(SELECT count(*) FROM history_words_due) e,
          (SELECT count(*) FROM past_end) f,(SELECT CAST(v AS INTEGER) FROM kv WHERE k='usage_whole') g,
          (SELECT CAST(v AS INTEGER) FROM kv WHERE k='usage_ends_pass') h
        """

    private static let repeats = 200
    private static func instructions() -> Double {
        var r = rusage_info_v4()
        let failed = withUnsafeMutablePointer(to: &r) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        return failed == 0 ? Double(r.ri_instructions) : .nan
    }
    private static func processor() -> Double {
        var r = rusage(); getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1000 + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1000
    }
    private static func report(_ name: String, _ start: Double) {
        print("COST \(name) " + String(format: "%.6f", (processor() - start) / Double(repeats)))
    }
    private static func measure(_ name: String, _ work: @Sendable () async throws -> Void) async throws {
        let start = processor()
        for _ in 0..<repeats { try await work() }
        report(name, start)
    }
    private static func plan(_ db: isolated Database, _ name: String, _ sql: String, _ values: [Database.Value] = []) throws {
        for row in try db.run("EXPLAIN QUERY PLAN " + sql, values) {
            if let detail = row["detail"]?.string { print("PLAN \(name) \(detail)") }
        }
    }

    // Stay on the database actor for the small parts, as backlog does.
    private static func parts(_ db: isolated Database, _ me: String, _ title: String, _ roots: String, _ since: Double) throws {
        let queries: [(String, String, [Database.Value])] = [
            ("backlog.known", "SELECT count(*) FROM usage_file", []),
            ("backlog.negative", "SELECT count(*) FROM usage_file WHERE size<0", []),
            ("backlog.recount", "SELECT count(*) FROM run_again a WHERE EXISTS (SELECT 1 FROM usage_file u WHERE u.path=a.path AND u.size>=0)", []),
            ("backlog.again", "SELECT EXISTS (SELECT 1 FROM run_again)", []),
            ("backlog.all", "SELECT count(*) FROM history_files", []),
            ("backlog.left", "SELECT count(*) FROM history_files WHERE complete IS NOT 1", []),
            ("backlog.words", "SELECT count(*) FROM (SELECT 1 FROM history_words_due LIMIT 501)", []),
            ("backlog.dirty", "SELECT count(*) FROM run_dirty WHERE run NOT IN (SELECT value FROM json_each(?))", [.text("[]")]),
            ("backlog.readOnce", "SELECT v FROM kv WHERE k=?", [.text(HistoryStore.readOnce)]),
            ("past.pending", "SELECT 1 FROM past_end LIMIT 1", []),
            ("past.ends", "SELECT v FROM kv WHERE k=?", [.text("usage_ends_pass")]),
            ("past.whole", "SELECT v FROM kv WHERE k=?", [.text("usage_whole")]),
            ("past.past", "SELECT v FROM kv WHERE k=?", [.text("usage_past")]),
            ("past.heard", "SELECT 1 FROM usage_heard LIMIT 1 OFFSET 200", []),
            ("past.end", """
                SELECT 1 FROM past_end WHERE path NOT IN (SELECT value FROM json_each(?3)) AND (?1 OR EXISTS
                  (SELECT 1 FROM json_each(?2) WHERE instr(past_end.path,value)=1)) LIMIT 1
                """, [.int(0), .text(roots), .text("[]")]),
            ("progress.dirty", "SELECT count(*) FROM run_dirty", []),
            ("progress.again", "SELECT count(*) FROM run_again", []),
            ("progress.complete", "SELECT count(*) FROM history_files WHERE complete=1", []),
            ("progress.difference", "SELECT (SELECT count(*) FROM history_files)-(SELECT count(*) FROM history_files WHERE complete IS NOT 1)", []),
            ("progress.messages", "SELECT max(seq) FROM history_messages", []),
            ("progress.words", "SELECT count(*) FROM history_words_due", []),
            ("progress.past", "SELECT count(*) FROM past_end", []),
            ("progress.whole", "SELECT CAST(v AS INTEGER) FROM kv WHERE k='usage_whole'", []),
            ("progress.ends", "SELECT CAST(v AS INTEGER) FROM kv WHERE k='usage_ends_pass'", [])
        ]
        for (name, sql, values) in queries {
            try plan(db, name, sql, values)
            let start = processor()
            for _ in 0..<repeats { try db.run(sql, values) }
            report(name, start)
        }
        try plan(db, "backlog", Self.oldBacklog, [.text("[]")])
        try plan(db, "progress", Self.oldProgress)
        try plan(db, "UsageCounter.saved", "SELECT v FROM kv WHERE k=?", [.text("usage_coverage")])
        let saved = processor()
        for _ in 0..<repeats { _ = try UsageCounter.saved(db, me, title) }
        report("UsageCounter.saved", saved)
        try plan(db, "UsageStore.newCreators", "SELECT v FROM kv WHERE k=?", [.text("usage_natives")])
        try plan(db, "UsageStore.newCreators", "SELECT name FROM sqlite_master WHERE name IN ('usage_account','usage_terms')")
        let creators = processor()
        for _ in 0..<repeats { _ = try UsageStore.newCreators(db) }
        report("UsageStore.newCreators", creators)
        let inside = "SELECT h.id,h.path FROM history_runs h LEFT JOIN run_title t ON t.run=h.id WHERE t.run IS NULL AND h.id IS NOT NULL AND h.tool='claude' AND h.path LIKE '%/subagents/%'"
        let order = " ORDER BY h.last_seen DESC LIMIT ?1"
        try plan(db, "RunTitles.inside", inside + order, [.int(500)])
        try plan(db, "RunTitles.inside.since", inside + " AND h.last_seen>=?2" + order, [.int(500), .real(since)])
        try plan(db, "HistoryIndexer.names", "SELECT id,title FROM history_runs WHERE tool='codex'")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TURNS_COST"] != nil))
    func bookkeeping() async throws {
        let m = try await UsageMac(), db = m.context.db, engine = m.engine
        defer { withExtendedLifetime(m) {} }
        try await Self.fill(m)
        try await db.run("PRAGMA cache_size=-2000")
        let since = Date().timeIntervalSince1970 - 86400, me = m.id, title = m.id.capitalized
        let roots = String(decoding: try JSONEncoder().encode([m.chats.path + "/"]), as: UTF8.self)
        try await Self.measure("backlog") {
            guard await engine.backlog() != nil else { throw Database.SQLError(description: "Could not read the backlog.") }
        }
        try await Self.measure("progress") { _ = await engine.progress() }
        // The two as a round of catch-up asks for them, and the statements and folders 30eda116 asked for, in turns.
        // The best counts, because other programs share the processor caches.
        var best = ["now": Double.infinity, "before": .infinity], fewest = best
        for _ in 0..<5 {
            for name in ["now", "before"] {
                let start = Self.processor(), count = Self.instructions()
                for _ in 0..<Self.repeats {
                    if name == "now" { _ = await engine.backlog(); _ = await engine.progress(); continue }
                    _ = try await db.run("SELECT 1 FROM past_end LIMIT 1"); _ = await engine.countedRoots()
                    try await db.reading { d in
                        _ = try UsageCounter.saved(d, me, title)
                        try d.run(Self.oldBacklog, [.text("[]")])
                    }
                    try await db.run(Self.oldProgress)
                }
                let used = (Self.processor() - start) / Double(Self.repeats), work = (Self.instructions() - count) / Double(Self.repeats) / 1e6
                print("COST round, \(name) " + String(format: "%.3f ms, %.2f million instructions", used, work))
                best[name] = min(best[name]!, used); fewest[name] = min(fewest[name]!, work)
            }
        }
        for name in ["now", "before"] { print("COST together, \(name) " + String(format: "%.3f ms, %.2f million instructions", best[name]!, fewest[name]!)) }
        let home = m.folder.appending(path: "home")
        for i in 0..<20 { try FileManager.default.createDirectory(at: home.appending(path: ".claude-made-up-\(i)/projects"), withIntermediateDirectories: true) }
        let real = HistoryEngine(m.context, home: home, rest: 0)
        try await Self.measure("countedRoots") { _ = await real.countedRoots() }
        try await db.reading { d in try Self.parts(d, me, title, roots, since) }
        try await Self.measure("RunTitles.inside") { _ = try await RunTitles.inside(db) }
        try await Self.measure("RunTitles.inside.since") { _ = try await RunTitles.inside(db, since: since) }
        let codex = m.folder.appending(path: "codex"), indexer = HistoryIndexer(db: db)
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        let lines = (8000..<10500).map { #"{"id":"\#(Self.id($0))","thread_name":"Orchard map \#($0)"}"# }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: codex.appending(path: "session_index.jsonl"))
        try await Self.measure("HistoryIndexer.names") { _ = await indexer.names([codex]) }
    }

    /// A plain chat of 96 MB, newer than 100 short ones: how far it gets before they have their turn.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TURNS_COST"] != nil))
    func shortChatsBehindALargeOne() async throws {
        for (name, limit) in [("one after another", TurnLimit.none), ("in turns", TurnLimit())] {
            let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
            try await m.engine.prepare()
            try await db.run("CREATE TABLE turn_time(n INTEGER PRIMARY KEY, path TEXT, offset INTEGER, complete INTEGER)")
            try await db.run("CREATE TRIGGER turn_timed AFTER INSERT ON history_files BEGIN INSERT INTO turn_time(path,offset,complete) VALUES(new.path,json_extract(CAST(new.state AS TEXT),'$.offset'),new.complete); END")
            let words = String(repeating: "The path to the gate by the orchard is dry. ", count: 72)
            try m.write((0..<28_000).map { said("Row \($0). " + words).replacingOccurrences(of: "s1", with: "large") }, "large.jsonl"); try m.date("large.jsonl", at("2026-06-01T12:00:00Z"))
            for i in 0..<100 { try m.write([said("Short \(i)").replacingOccurrences(of: "s1", with: "n\(i)")], "n\(i).jsonl"); try m.date("n\(i).jsonl", at("2026-05-01T12:00:00Z").addingTimeInterval(Double(i))) }
            await indexer.turns(limit)
            let used = Self.processor(), r = await indexer.scan([m.chats], until: .infinity, rest: 0), used2 = Self.processor() - used
            #expect(r.done && r.changed == 101)
            let t = try await db.run("SELECT count(*) saves,(SELECT max(offset) FROM turn_time WHERE path LIKE '%large%' AND n<(SELECT min(n) FROM turn_time WHERE path LIKE '%/n%.jsonl')) before,max(offset) size FROM turn_time").first
            print("COST large, \(name): " + String(format: "%.1f of %.1f MiB read before the short ones, %.2f s of processor, ", (t?["before"]?.double ?? 0) / 1_048_576, (t?["size"]?.double ?? 0) / 1_048_576, used2 / 1000), "\(t?["saves"]?.int ?? 0) saves, \(await indexer.yields) yields")
        }
    }

    /// One packed chat that is slow to mask, newer than 100 short ones. How long until the last short one can be found?
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TURNS_COST"] != nil))
    func shortChatsBehindASlowOne() async throws {
        for (name, limit) in [("one after another", TurnLimit.none), ("in turns", TurnLimit())] {
            let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
            try await m.engine.prepare()
            try await db.run("CREATE TABLE turn_time(path TEXT, at REAL, complete INTEGER)")
            try await db.run("CREATE TRIGGER turn_timed AFTER INSERT ON history_files BEGIN INSERT INTO turn_time VALUES(new.path,unixepoch('subsec'),new.complete); END")
            let words = String(repeating: "The path to the token: see the gate by the orchard. ", count: 64)
            let text = (0..<5000).map { said("Row \($0). " + words).replacingOccurrences(of: "s1", with: "slow") }.joined(separator: "\n") + "\n"
            try PackedChatTests.frame(text).write(to: m.chats.appending(path: "slow.jsonl.zst")); try m.date("slow.jsonl.zst", at("2026-06-01T12:00:00Z"))
            for i in 0..<100 { try m.write([said("Short \(i)").replacingOccurrences(of: "s1", with: "n\(i)")], "n\(i).jsonl"); try m.date("n\(i).jsonl", at("2026-05-01T12:00:00Z").addingTimeInterval(Double(i))) }
            await indexer.turns(limit)
            let began = Date().timeIntervalSince1970, used = Self.processor()
            let r = await indexer.scan([m.chats], until: .infinity, rest: 0)
            #expect(r.done && r.changed == 101)
            let used2 = Self.processor() - used
            let t = try await db.run("SELECT max(CASE WHEN path LIKE '%/n%.jsonl' THEN at END) short,max(CASE WHEN path LIKE '%slow%' THEN at END) long,count(*) saves FROM turn_time").first
            print("COST slow, \(name): " + String(format: "short ones after %.2f s, all after %.2f s, %.2f s of processor, ", (t?["short"]?.double ?? 0) - began, (t?["long"]?.double ?? 0) - began, used2 / 1000), "\(t?["saves"]?.int ?? 0) saves, \(await indexer.yields) yields, \(text.utf8.count / 1_000_000) MB, \(await indexer.packedReplayBytes) bytes unpacked again")
        }
    }
}
