import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HistoryKit

/// Antigravity's own files in their true form, with made-up content: a transcript without a model, and the database beside it.
private enum Proto {
    static func number(_ v: Int) -> [UInt8] { var v = UInt64(v), out: [UInt8] = []; repeat { out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7 } while v > 0; return out }
    static func n(_ field: Int, _ v: Int) -> [UInt8] { number(field << 3) + number(v) }
    static func b(_ field: Int, _ v: [UInt8]) -> [UInt8] { number(field << 3 | 2) + number(v.count) + v }
    static func s(_ field: Int, _ v: String) -> [UInt8] { b(field, Array(v.utf8)) }
    /// One answer: the prompt and other things of no use here come first, as they do there.
    static func answer(_ steps: [Int], id: String?, label: String?, input: Int, read: Int, output: Int, thinking: Int) -> [UInt8] {
        let use = n(1, 1532) + n(2, input) + n(3, output) + (read > 0 ? n(5, read) : []) + n(6, 24) + s(7, "r") + n(9, thinking) + n(10, output - thinking)
        return b(1, s(1, "a made-up prompt") + b(2, s(1, "more")) + n(3, 1532) + b(4, use) + b(20, s(1, "k") + s(2, "MODEL_PLACEHOLDER_M9")) + (id.map { s(19, $0) } ?? []) + (label.map { s(21, $0) } ?? [])) + b(2, steps.flatMap(number)) + [UInt8(9 << 3 | 1), 0, 0, 0, 0, 0, 0, 0, 0]
    }
}
private extension UsageMac {
    func gravity(_ chat: String, folders: [String], parent: String? = nil, _ answers: [[UInt8]], from: Int = 0, open: Bool = false) throws {
        let f = chats.appending(path: "conversations"); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        var p: OpaquePointer?; #expect(sqlite3_open(f.appending(path: chat + ".db").path, &p) == SQLITE_OK)
        // Antigravity leaves only the one file behind when a chat is closed. While it is open, the newest lines are in the file beside it.
        defer { if !open { sqlite3_exec(p, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) }; sqlite3_close(p); if !open { for e in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: f.path + "/" + chat + ".db" + e) } } }
        for q in ["PRAGMA journal_mode=WAL", "CREATE TABLE IF NOT EXISTS gen_metadata(idx integer,data blob,size integer NOT NULL DEFAULT 0,PRIMARY KEY(idx))", "CREATE TABLE IF NOT EXISTS trajectory_metadata_blob(id text DEFAULT 'main',data blob,PRIMARY KEY(id))"] { #expect(sqlite3_exec(p, q, nil, nil, nil) == SQLITE_OK) }
        func put(_ sql: String, _ d: [UInt8]) { var s: OpaquePointer?; sqlite3_prepare_v2(p, sql, -1, &s, nil); _ = d.withUnsafeBytes { sqlite3_bind_blob(s, 1, $0.baseAddress, Int32(d.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }; #expect(sqlite3_step(s) == SQLITE_DONE); sqlite3_finalize(s) }
        put("INSERT OR REPLACE INTO trajectory_metadata_blob VALUES('main',?)", folders.flatMap { Proto.b(1, Proto.s(1, "file://" + $0)) } + (parent.map { Proto.s(5, $0) + Proto.s(6, $0) } ?? []))
        for (i, a) in answers.enumerated() { put("INSERT INTO gen_metadata(idx,data) VALUES(\(from + i),?)", a) }
    }
}
private func step(_ n: Int, _ time: String, _ input: Int, _ read: Int, _ out: Int, model: String? = nil) -> String {
    #"{"step_index":\#(n),"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(time)","content":"fine",\#(model.map { "\"model\":\"\($0)\"," } ?? "")"input_tokens":\#(input),"cache_read_tokens":\#(read),"output_tokens":\#(out)}"#
}
private let asked = #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-05-01T09:59:00Z","content":"<USER_REQUEST>\ncount the made-up ducks\n</USER_REQUEST>"}"#

struct GravityChatTests {
    private func mac() async throws -> UsageMac {
        let base = FileManager.default.temporaryDirectory.appending(path: "gravity-" + UUID().uuidString); return try await UsageMac(folderName: "antigravity:default", in: base)
    }
    /// As the tools lay it out, inside the fixture's chats folder.
    private func name(_ chat: String) -> String { "brain/\(chat)/.system_generated/logs/transcript_full.jsonl" }

    @Test func theDatabaseNamesTheModelTheThinkingAndTheProject() async throws {
        let m = try await mac(); let lines = [asked, step(2, "2026-05-01T10:00:00Z", 100, 0, 20), step(5, "2026-05-01T10:01:00Z", 10, 900, 30), step(7, "2026-05-01T10:02:00Z", 5, 950, 8)]
        try m.write(lines, name("c1"))
        try await gravity(m, "c1", ["/work/Pond", "/work/Other"], [Proto.answer([2], id: "gemini-4-neon", label: "Gemini 4 Neon (XHigh)", input: 100, read: 0, output: 20, thinking: 15),
            Proto.answer([5], id: "gemini-4-hydrogen-tiered-high", label: "Gemini 4 Hydrogen (High)", input: 10, read: 900, output: 30, thinking: 4)])
        #expect(try await m.total() == UsageTokens(newInput: 115, cacheRead: 1850, output: 58, thinking: 19))
        let q = { (g: UsageGroup) in UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), by: g, zone: "UTC") }
        let models = Dictionary(try await m.report(q(.model)).rows.map { ($0.id, $0.figures.requests) }, uniquingKeysWith: +); #expect(models == ["gemini-4-neon": 1, "gemini-4-hydrogen": 2], "a step the database does not have goes with the answer before it")
        #expect(try await m.report(q(.project)).rows.map(\.id) == ["Pond"], "the folder it was started in, not one that was added")
    }
    /// The folder of an account in T3 Code has a name of 64 digits. It was taken for a key, and none of those chats was ever read.
    @Test func theChatsThatT3CodeRunsAreRead() async throws {
        let sum = String(repeating: "0a1b2c3d", count: 8), top = FileManager.default.temporaryDirectory.appending(path: "gravity-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: top) }
        let m = try await UsageMac(folderName: "antigravity:made-up", in: top.appending(path: ".t3/userdata/providers/antigravity/\(sum)/antigravity-acp"))
        try m.write([asked, step(2, "2026-05-01T10:00:00Z", 100, 0, 20)], name("c1")); #expect(try await m.total().newInput == 100); while await m.engine.index(deadline: 60) > 0 {}; #expect(try await m.engine.runs(from: .distantPast, limit: 5).count == 1)
        let there = "/made-up/.t3/userdata/providers/antigravity/"
        for good in [there + sum, there + sum + "/antigravity-acp/brain/c1"] { #expect(Clean.canRead(URL(fileURLWithPath: good)), "\(good)") }
        // Only that name, only there, and never what holds a login.
        for bad in [there + sum + "0/brain", there + String(sum.dropLast()) + "/brain", there + sum.uppercased() + "/brain", "/made-up/.t3/userdata/providers/" + sum, "/made-up/" + sum + "/brain", there + sum + "/antigravity-acp/acp_token.json", there + sum + "/antigravity-acp/antigravity-oauth-token", there + sum + "/brain/" + sum, there + sum + "/secrets/x"] { #expect(!Clean.canRead(URL(fileURLWithPath: bad)), "\(bad)") }
    }
    @Test func aDeploymentIsNotTheModelBeforeIt() async throws {
        let m = try await mac(), unknown = "vertex/claude-example-9@20261120", base = "claude-fable-5-2"
        let ids = ["gemini-4-neon", unknown, "us.anthropic.claude-example-9-v1:0", "/bad/path", base + "-high", base + "-fast"]
        try m.write(ids.indices.map { step($0 + 1, "2026-11-20T10:0\($0):00Z", 10, 0, 5, model: $0 == 5 ? ids[$0] : nil) }, name("c1"))
        try await gravity(m, "c1", [], ids.enumerated().map { i, id in
            Proto.answer([i + 1], id: id, label: i == 4 ? "Claude Fable 5.2 (Fast)" : i == 5 ? "Claude Fable 5.2 (High)" : nil, input: 10, read: 0, output: 5, thinking: 0)
        })
        try await m.count()
        let r = try await m.report(.init(.days30, by: .model), prices: CataloguePrices(.builtIn))
        #expect(Set(r.rows.map(\.id)) == Set(["", unknown, ids[2], ids[0], base]))
        #expect(r.total.cost.unpriced == 45 && r.total.cost.fast == 30)
        let parts = try #require(r.rows.first { $0.id == base }?.variants)
        #expect(parts.count == 1 && parts.first?.fast == true && parts.first?.effort == "high")
    }

    @Test func threeSpellingsGiveOneRowAndOneLine() async throws {
        let m = try await mac(), ids = ["gemini-4-neon", "gemini-4-neon-high", "GEMINI-4-NEON-XHIGH"]
        try m.write(ids.enumerated().map { i, id in
            step(i + 1, "2026-11-20T10:0\(i):00Z", 100, 0, 20, model: id)
        }, name("c1"))
        try await m.count()
        let prices = CataloguePrices(.builtIn)
        var q = UsageQuery(.days30, by: .model, compare: false, zone: "UTC"); q.lines = true
        for filter in [nil, "gemini-4-neon", "gemini-4-neon-xhigh"] as [String?] {
            q.model = filter
            let r = try await m.report(q, prices: prices)
            #expect(r.rows.map(\.id) == ["gemini-4-neon"] && r.lines?.map(\.id) == ["gemini-4-neon"])
            let row = try #require(r.rows.first), variants = try #require(row.variants)
            #expect(variants.map(\.effort) == [nil, "high", "xhigh"] && variants.allSatisfy { $0.fast == nil })
            #expect(variants.flatMap(\.ids).sorted() == ids.sorted())
            #expect(variants.reduce(0) { $0 + $1.figures.tokens.total } == 360 && r.total.tokens.total == 360)
            #expect(r.total.requests == 3 && r.total.chats == 1 && row.share == 1 && row.figures.cost == r.total.cost)
            #expect(r.lines?.first?.new.reduce(0, +) == 360)
            #expect(abs((r.total.cost.usd ?? 0) - 0.0018) < 1e-10)
            #expect(try Wire.decoder().decode(UsageReport.self, from: Wire.bytes(r)).rows == r.rows)
        }
    }
    @Test func databaseOnlyCallsAndRetriesShareTheTranscriptsStep() async throws {
        let m = try await mac(), run = UUID().uuidString.lowercased(), time = "2026-05-01T10:00:00Z"
        let clock = Proto.n(1, Int(at(time).timeIntervalSince1970))
        let main = Proto.n(2, 10) + Proto.n(3, 5) + Proto.n(4, 6) + Proto.n(5, 100) + Proto.s(11, "answer")
        let retry = Proto.n(2, 4) + Proto.n(9, 2) + Proto.n(10, 1) + Proto.s(11, "again")
        let info = Proto.b(4, main) + Proto.b(9, Proto.b(4, clock)) + Proto.b(17, Proto.b(2, retry))
        let generation = Proto.b(1, info + Proto.s(19, "claude-fable-5-2-fast"))
        try await gravity(m, run, ["/work/Pond"], [generation])
        let folder = m.chats.appending(path: "conversations")
        let root = UsageRoot(url: folder, folder: "antigravity:default"), c = await m.engine.usageCounter()
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await m.report().total.requests == 2)
        let peer = try await UsageMac("peer")
        try await m.send(to: peer, limit: 1)
        #expect(try await peer.report().total.requests == 2)
        let prices = FakePrices(models: ["claude-fable-5-2": [(at(time), [1, 1, 1, 1, 1])]], step: nil)
        let priced = try await m.report(prices: prices)
        #expect(priced.total.cost.fast == 122 && priced.total.cost.unpriced == 6)
        var db: OpaquePointer?
        try #require(sqlite3_open(folder.appending(path: run + ".db").path, &db) == SQLITE_OK)
        let blob = (Proto.b(8, clock) + Proto.b(9, main)).map { String(format: "%02x", $0) }.joined()
        let linked = (generation + Proto.b(2, [3])).map { String(format: "%02x", $0) }.joined()
        let result = sqlite3_exec(db, "CREATE TABLE steps(idx INTEGER,metadata BLOB); INSERT INTO steps VALUES(3,X'\(blob)'); UPDATE gen_metadata SET data=X'\(linked)'", nil, nil, nil)
        sqlite3_close(db); try #require(result == SQLITE_OK)
        _ = try await c.count([root], until: .infinity, rest: 0)
        let expected = UsageTokens(newInput: 14, cacheRead: 100, cacheWrite5m: 6, output: 8, thinking: 2)
        #expect(try await m.report().total.tokens == expected)
        try await m.send(to: peer, limit: 1)
        #expect(try await peer.report().total.tokens == expected)
        let read = await c.bytesRead
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(await c.bytesRead == read)
        try m.write([step(3, "2026-05-01T10:00:00.500Z", 10, 100, 5)], name(run))
        let answer = try await m.total()
        #expect(answer == expected)
        #expect(try await m.report().total.requests == 2)
    }

    /// Two generations of 15 tokens and no name of their answer, so that only the step can say they are the same request.
    private func link(_ m: UsageMac, _ run: String, _ generation: [UInt8], _ use: [UInt8], _ clock: [UInt8]) throws {
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
        var db: OpaquePointer?; try #require(sqlite3_open(m.chats.appending(path: "conversations/\(run).db").path, &db) == SQLITE_OK); defer { sqlite3_close(db) }
        let sql = "CREATE TABLE steps(idx INTEGER,metadata BLOB); INSERT INTO steps VALUES(3,X'\(hex(Proto.b(8, clock) + Proto.b(9, use)))'); UPDATE gen_metadata SET data=X'\(hex(generation + Proto.b(2, [3])))' WHERE idx=0"
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    @Test func anEarlierGenerationThatGetsItsStepLaterCountsOnce() async throws {
        let m = try await mac(), run = UUID().uuidString.lowercased(), clock = Proto.n(1, Int(at("2026-05-01T10:00:00Z").timeIntervalSince1970))
        let use = Proto.n(2, 10) + Proto.n(3, 5), generation = Proto.b(1, Proto.b(4, use) + Proto.b(9, Proto.b(4, clock)))
        try await gravity(m, run, [], [generation, generation])
        let root = UsageRoot(url: m.chats.appending(path: "conversations"), folder: "antigravity:default"), c = await m.engine.usageCounter()
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await m.report().total.tokens.total == 30)
        try link(m, run, generation, use, clock)
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await m.report().total.tokens.total == 30)
        #expect(try await m.report().total.requests == 2)
    }
    @Test func aRequestAnotherMacSentFirstIsKnownAgainByItsGeneration() async throws {
        let m = try await mac(), peer = try await UsageMac("peer"), run = UUID().uuidString.lowercased(), clock = Proto.n(1, Int(at("2026-05-01T10:00:00Z").timeIntervalSince1970))
        let use = Proto.n(2, 10) + Proto.n(3, 5), generation = Proto.b(1, Proto.b(4, use) + Proto.b(9, Proto.b(4, clock)))
        for x in [peer, m] { try await gravity(x, run, [], [generation]) }
        func count(_ x: UsageMac) async throws { _ = try await x.engine.usageCounter().count([UsageRoot(url: x.chats.appending(path: "conversations"), folder: "antigravity:default")], until: .infinity, rest: 0) }
        try await count(peer); try await peer.send(to: m)
        #expect(try await m.report().total.tokens.total == 15)
        try link(m, run, generation, use, clock); try await count(m)
        #expect(try await m.report().total.tokens.total == 15)
        // The other Mac finds the step too.
        try link(peer, run, generation, use, clock); try await count(peer); try await peer.send(to: m)
        #expect(try await m.report().total.tokens.total == 15)
        #expect(try await m.report().total.requests == 1)
    }

    private func generation(_ i: Int, dated: Bool = true) -> [UInt8] {
        let clock = Proto.n(1, Int(at("2026-05-01T10:00:00Z").timeIntervalSince1970))
        let use = Proto.b(4, Proto.n(2, 10) + Proto.n(3, 1) + Proto.s(11, "row-\(i)"))
        return Proto.b(1, use + (dated ? Proto.b(9, Proto.b(4, clock)) : [])) + Proto.b(2, Proto.number(i))
    }
    @Test func appendResumesAtTheDatabaseTail() async throws {
        let m = try await mac(), run = UUID().uuidString.lowercased(), n = 3 * GravityUsage.batch
        try await gravity(m, run, [], (0..<n).map { generation($0) })
        let root = UsageRoot(url: m.chats.appending(path: "conversations"), folder: "antigravity:default")
        let file = try #require(UsageFiles.list(root).files.first?.file)
        let first = try GravityUsage.read(file, UsagePlaces(home: m.home), after: nil, previous: nil, until: .infinity)
        #expect(!first.finished && first.rows == GravityUsage.batch)
        let c = await m.engine.usageCounter()
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await m.report().total.requests == n)
        let initial = await c.bytesRead
        try await gravity(m, run, [], [generation(n)], from: n)
        try m.date("conversations/\(run).db", Date().addingTimeInterval(2))
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await m.report().total.requests == n + 1)
        #expect(await c.bytesRead - initial < initial / 4)
    }
    @Test func unsupportedSchemaAndUndatedCallsLeaveGaps() async throws {
        let m = try await mac(), c = await m.engine.usageCounter()
        let root = UsageRoot(url: m.chats.appending(path: "conversations"), folder: "antigravity:default")
        try await gravity(m, UUID().uuidString, [], [])
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await c.coverage().complete)
        try await gravity(m, UUID().uuidString, [], [generation(1), generation(2, dated: false)])
        var db: OpaquePointer?
        try #require(sqlite3_open(root.url.appending(path: UUID().uuidString + ".db").path, &db) == SQLITE_OK)
        sqlite3_close(db)
        _ = try await c.count([root], until: .infinity, rest: 0)
        let r = try await m.report()
        #expect(r.total.requests == 1 && r.coverage.macs.first?.failed == 2 && r.total.cost.isFloor)
    }
    @Test func lateDatabaseRespectsOnlyItsOwnClearOrItsTranscriptsClear() async throws {
        let m = try await mac(), c = await m.engine.usageCounter(), old = UUID().uuidString.lowercased()
        let root = UsageRoot(url: m.chats.appending(path: "conversations"), folder: "antigravity:default")
        try m.write([asked], name(old))
        try await m.count()
        let cutoff = at("2026-06-01T00:00:00Z").timeIntervalSince1970
        try await Cleared.set("tokens", [cutoff], m.context.db)
        try await gravity(m, old, [], [generation(1)])
        try await gravity(m, UUID().uuidString, [], [generation(2)])
        _ = try await c.count([root], until: .infinity, rest: 0)
        #expect(try await m.report().total.requests == 1)
        let marks = try await m.context.db.run("SELECT json_extract(CAST(mark AS TEXT),'$.gone') gone FROM usage_file WHERE path LIKE '%.db'")
        #expect(marks.compactMap { $0["gone"]?.double } == [cutoff])
    }

    @Test func aChatThatGoesOnReadsOnlyWhatIsNew() async throws {
        let m = try await mac(); try m.write([step(1, "2026-05-01T10:00:00Z", 1, 0, 1)], name("c1"))
        #expect(try await m.total().newInput == 1); #expect(try await models(m) == [""], "no database yet")
        try await gravity(m, "c1", ["/work/Pond"], [Proto.answer([1], id: nil, label: "Claude Opus 5.5 (High)", input: 1, read: 0, output: 1, thinking: 0)])
        try m.append(step(3, "2026-05-01T10:01:00Z", 2, 0, 1) + "\n", name("c1")); try await m.count()
        try await gravity(m, "c1", ["/work/Pond"], [Proto.answer([3], id: "gemini-4-neon", label: "Gemini Neon (Low)", input: 2, read: 0, output: 1, thinking: 0)], from: 1, open: true)
        try m.append(step(4, "2026-05-01T10:02:00Z", 3, 0, 1, model: "gemini-4-carbon-low") + "\n", name("c1")); try await m.count(); try await m.count()
        #expect(try await models(m).sorted() == ["claude-opus-5-5-high", "gemini-4-carbon-low", "gemini-4-neon-low"], "the first lines get their model once it is known, and the transcript's own word stays")
        let t = try await m.report().total; #expect(t.tokens.newInput == 6 && t.requests == 3)
    }
    /// A chat an older version counted without its model gets it, once, and other Macs hear of it.
    @Test func oldCountsAreMendedAndSentOn() async throws {
        let m = try await mac(), other = try await UsageMac("two"); try m.write([asked, step(2, "2026-05-01T10:00:00Z", 100, 7, 20)], name("c1")); try await m.count(); try await m.send(to: other)
        #expect(try await models(other) == [""])
        try await gravity(m, "c1", ["/work/Pond"], [Proto.answer([2], id: "gemini-4-neon", label: "Gemini 4 Neon (High)", input: 100, read: 7, output: 20, thinking: 9)])
        try await m.context.db.run("DELETE FROM kv WHERE k='usage_gravity'"); let c = UsageCounter(db: m.context.db, me: m.id, title: "One", home: m.home)
        _ = try await c.count(m.engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime + 60, rest: 0); try await m.send(to: other)
        for x in [m, other] { #expect(try await models(x) == ["gemini-4-neon-high"]); let t = try await x.report().total; #expect(t.requests == 1 && t.tokens == UsageTokens(newInput: 100, cacheRead: 7, output: 20, thinking: 9)) }
    }
    @Test func aSubagentGoesWithTheChatThatStartedIt() async throws {
        let m = try await mac(), one = Proto.answer([1], id: "gemini-4-neon", label: nil, input: 1, read: 0, output: 1, thinking: 0)
        for (c, p) in [("c1", nil), ("c2", "c1"), ("c3", "c2")] as [(String, String?)] { try m.write([step(1, "2026-05-01T10:00:00Z", 1, 0, 1)], name(c)); try await gravity(m, c, ["/work/Pond"], parent: p, [one]) }
        try await m.count(); let t = try await m.report().total; #expect(t.chats == 1 && t.requests == 3)
    }
    @Test func theRunSaysHowItEndedAndWhatItUsed() async throws {
        let call = #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-05-01T10:00:00Z","input_tokens":1,"output_tokens":1,"tool_calls":[{"name":"edit_file","args":{"Path":"/work/Pond/a.txt","Target":"x","Replacement":"y"}},{"name":"run_command","args":{}}]}"#
        let bad = #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"ERROR","error":"no such duck","created_at":"2026-05-01T10:00:10Z"}"#, good = #"{"step_index":3,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-05-01T10:00:20Z","content":"\"status\":\"ERROR\""}"#
        func wrong(_ s: String) -> String { #"{"step_index":4,"source":"SYSTEM","type":"ERROR_MESSAGE","status":"DONE","error":"\#(s)","created_at":"2026-05-01T10:01:00Z"}"# }
        let cases: [([String], RunStop)] = [([asked, call, bad, good], .open), ([asked, call, bad, step(5, "2026-05-01T10:02:00Z", 1, 0, 1)], .finished), ([asked, call, bad, wrong("API error: No capacity available for model")], .error), ([asked, call, bad, wrong("You have used up your quota on this model.")], .limit)]
        for (lines, stop) in cases {
            let m = try await mac(); try m.write(lines, name("c1")); try await m.count()
            let body = try #require(try await m.context.db.run("SELECT body FROM run_tally").first?["body"]?.string), o = try JSONDecoder().decode(RunTally.Outcome.self, from: Data(body.utf8))
            #expect(o.stop == stop && o.tools?.used == 2 && o.tools?.failed == 1 && o.tools?.filesChanged == 1, "\(stop)")
        }
    }
    @Test func everySignInHasItsOwnFolders() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "homes-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: home) }
        for f in [".gemini/antigravity/brain", ".gemini/antigravity-cli/brain", ".t3/userdata/providers/antigravity/abc/antigravity-acp/brain", ".gemini/other/brain"] { try FileManager.default.createDirectory(at: home.appending(path: f), withIntermediateDirectories: true) }
        let found = HistoryEngine.gravity(home.path).filter { FileManager.default.fileExists(atPath: $0) }.map { String($0.dropFirst(home.path.count)) }
        #expect(found.sorted() == ["/.gemini/antigravity-cli/brain", "/.gemini/antigravity/brain", "/.t3/userdata/providers/antigravity/abc/antigravity-acp/brain"])
    }
    @Test func aModelHasOneName() {
        for (id, label, name) in [("gemini-4-neon", "Gemini 4 Neon (XHigh)", "gemini-4-neon-xhigh"), ("gemini-4-neon-high", "Gemini Neon (High)", "gemini-4-neon-high"), ("gemini-4-hydrogen-tiered-high", "Gemini 4 Hydrogen (High)", "gemini-4-hydrogen-high"),
                                  ("", "Gemini 4 Carbon (High)", "gemini-4-carbon-high"), ("gemini-3.5-flash-lite", "Gemini 3.5 Flash Lite", "gemini-3.5-flash-lite"), ("", "Claude Opus 4.6 (Thinking)", "claude-opus-4-6-thinking"), ("", "someone@example.com", nil), ("", "", nil), ("a b/c", "", nil)] as [(String, String, String?)] {
            #expect(GravityChat.name(id: id.isEmpty ? nil : id, label: label.isEmpty ? nil : label) == name)
        }
    }
    @Test func damageIsPassedOver() {
        let whole = Proto.answer([1, 300], id: "gemini-4-neon", label: nil, input: 1, read: 2, output: 3, thinking: 0)
        for n in 0...whole.count { whole[..<n].withUnsafeBufferPointer { b in var k = 0; if let p = b.baseAddress { ProtoBytes(p, n).each { _, _, v in k += 1; v?.each { _, _, w in _ = w?.text(80); _ = w?.numbers(most: 9) } } }; #expect(k <= 3) } }
        #expect(GravityChat.database(of: "/x/brain/c1/.system_generated/logs/t.jsonl") == "/x/conversations/c1.db" && GravityChat.database(of: "/x/brain/../.system_generated/logs/t.jsonl") == nil && GravityChat.database(of: "/x/c1/.system_generated/logs/t.jsonl") == nil)
    }
    private func gravity(_ m: UsageMac, _ chat: String, _ folders: [String], parent: String? = nil, _ answers: [[UInt8]], from: Int = 0, open: Bool = false) async throws { try m.gravity(chat, folders: folders, parent: parent, answers, from: from, open: open) }
    private func models(_ m: UsageMac) async throws -> [String] { try await m.context.db.run("SELECT DISTINCT coalesce(n.text,'') t FROM usage_request r LEFT JOIN usage_name n ON n.id=r.model").compactMap { $0["t"]?.string } }
}
