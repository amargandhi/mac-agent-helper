import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// The readable folders. Made-up homes and dummy keys only.
@Suite struct OriginalsTests {
    let result = CopyRig.said("ran it", user: false) + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"line one\n\"password\": \"hunter2-dummy-pass\"\nlast line"}]}}"# + "\n"
    func rig(_ level: String) async throws -> CopyRig { let r = try await CopyRig(); try await r.on(["history.level": .string(level)]); return r }
    func tree(_ r: CopyRig, _ level: String) -> URL { r.place.appending(path: level == "all" ? "originals/pro" : "core/pro") }
    func bytes(_ u: URL) -> Data? { try? Data(contentsOf: u) }
    func names(_ u: URL) -> [String] { (FileManager.default.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).filter { n in var i = stat(); return !n.hasPrefix(".") && !n.contains("/.") && lstat(u.path + "/" + n, &i) == 0 && i.st_mode & S_IFMT == S_IFREG }.sorted() }

    @Test func allIsByteForByteInTheToolsOwnFolders() async throws {
        let r = try await rig("all"), long = String(repeating: "x", count: 3_000_000)
        try r.write(r.chat, result); try r.write(".claude/projects/-work-film/s1/tool-results/a.txt", "out " + long); try r.write(".claude/projects/-work-film/s1/subagents/w/agent-a1.jsonl", result)
        try r.write(".claude/file-history/s1/abc@v1", "let a = 1\n"); try r.write(".claude/history.jsonl", "{\"display\":\"hi\"}\n"); try r.write(".codex/sessions/2026/12/20/rollout-x.jsonl", CopyRig.codex("c1", "hello"))
        try r.write(".codex/auth.json", "{\"tokens\":1}"); try r.write(".claude/.credentials.json", "{}"); try r.write(".claude/projects/-work-film/.env", "KEY=dummy"); try r.write(".claude/settings.json", "{\"env\":{\"A\":\"b\"}}"); try r.write(".claude/file-history/s1/env@v1", "API_KEY=dummy-value\nB=c\n")
        let st = await r.engine().run("asked"), t = tree(r, "all")
        #expect(quiet(st)); #expect(st.originals?.waitingFor == nil)
        for (a, b) in [(r.chat, "claude/projects/-work-film/s1.jsonl"), (".claude/projects/-work-film/s1/tool-results/a.txt", "claude/projects/-work-film/s1/tool-results/a.txt"), (".claude/projects/-work-film/s1/subagents/w/agent-a1.jsonl", "claude/projects/-work-film/s1/subagents/w/agent-a1.jsonl"), (".claude/file-history/s1/abc@v1", "claude/file-history/s1/abc@v1"), (".claude/history.jsonl", "claude/history.jsonl"), (".codex/sessions/2026/12/20/rollout-x.jsonl", "codex/sessions/2026/12/20/rollout-x.jsonl")] {
            #expect(bytes(r.home.appending(path: a)) == bytes(t.appending(path: b)), "\(b)") }
        let all = names(t); #expect(!all.contains { $0.contains("auth.json") || $0.contains("credentials") || $0.contains(".env") || $0.contains("settings") || $0.contains("env@v1") })
        var i = stat(), k = stat(); #expect(lstat(t.appending(path: "claude/projects/-work-film/s1.jsonl").path, &i) == 0 && i.st_mode & 0o777 == 0o600); #expect(lstat(r.home.appending(path: r.chat).path, &k) == 0 && k.st_mtimespec.tv_sec == i.st_mtimespec.tv_sec); #expect(lstat(t.appending(path: "claude/projects").path, &i) == 0 && i.st_mode & 0o777 == 0o700)
        let list = String(decoding: try Data(contentsOf: t.appending(path: "files.jsonl")), as: UTF8.self); #expect(list.split(separator: "\n").count == 6); #expect(list.contains(digest(try #require(bytes(r.home.appending(path: r.chat))))))
        #expect(st.originals?.tools.first { $0.id == "claude" }?.saved == 5); #expect(st.originals?.tools.first { $0.id == "claude" }?.left["private"] == 2)
    }
    @Test func coreKeepsToolOutputAndMasksKeys() async throws {
        let r = try await rig("core"); try r.write(r.chat, result + "{\"broken \(CopyRig.secrets[0])\n"); try r.write(".claude/projects/-work-film/s1/tool-results/a.txt", "fine\npassword: hunter2-dummy-pass\nend\n"); try r.write(".claude/projects/-work-film/s1/images/a.png", "png"); try r.write(".claude/history.jsonl", "{}\n")
        let st = await r.engine().run("asked"), t = tree(r, "core"); #expect(quiet(st))
        let s = String(decoding: try #require(bytes(t.appending(path: "claude/projects/-work-film/s1.jsonl"))), as: UTF8.self); #expect(s.contains("line one") && s.contains("last line") && !s.contains("hunter2") && !s.contains(CopyRig.secrets[0])); #expect(s.split(separator: "\n").count == 3)
        for l in s.split(separator: "\n").prefix(2) { #expect((try? JSONSerialization.jsonObject(with: Data(l.utf8))) != nil) }
        #expect(String(decoding: try #require(bytes(t.appending(path: "claude/projects/-work-film/s1/tool-results/a.txt"))), as: UTF8.self) == "fine\npassword: [removed]\nend\n"); #expect(names(t).filter { $0.hasPrefix("claude") && ($0.hasSuffix(".png") || $0.hasSuffix("history.jsonl")) }.isEmpty)
    }
    /// Many at once, because each needs two other programs and the end of one must never be missed.
    @Test(.enabled(if: MaskedZstd.tool != nil), .timeLimit(.minutes(2))) func packedChatsAreMaskedAndPackedAgain() async throws {
        let r = try await rig("core"), tool = try #require(MaskedZstd.tool)
        func zstd(_ args: [String]) throws { let p = Process(), end = DispatchSemaphore(value: 0); p.executableURL = URL(fileURLWithPath: tool); p.arguments = ["-q"] + args; p.terminationHandler = { _ in end.signal() }; try p.run(); #expect(end.wait(timeout: .now() + 20) == .success && p.terminationStatus == 0) }
        for n in 0..<40 { let f = ".codex/sessions/2026/12/20/rollout-\(n).jsonl"; try r.write(f, CopyRig.codex("c\(n)", "hello") + result); try zstd(["--rm", r.home.appending(path: f).path]) }
        let st = await r.engine().run("asked"), t = tree(r, "core").appending(path: "codex/sessions/2026/12/20"); #expect(quiet(st)); #expect(names(t).count == 40 && names(t).allSatisfy { $0.hasSuffix(".jsonl.zst") })
        let out = r.top.appending(path: "one.jsonl"); try zstd(["-d", t.appending(path: "rollout-7.jsonl.zst").path, "-o", out.path]); let s = String(decoding: try Data(contentsOf: out), as: UTF8.self); #expect(s.contains("hello") && s.contains("last line") && !s.contains("hunter2"))
    }
    @Test(arguments: ["all", "core"]) func aChatThatGrewGetsOnlyItsNewBytes(_ level: String) async throws {
        let r = try await rig(level); try r.write(r.chat, String(repeating: result, count: 4000)); let e = r.engine(); _ = await e.run("asked"); let u = tree(r, level).appending(path: "claude/projects/-work-film/s1.jsonl"); var a = stat(), b = stat(); #expect(lstat(u.path, &a) == 0)
        try r.append(r.chat, CopyRig.said("more")); r.clock += 60; _ = await e.run("asked"); #expect(lstat(u.path, &b) == 0); #expect(level == "all" || a.st_ino == b.st_ino); #expect(b.st_size > a.st_size)          // on one disk All is a new clone of the original
        let s = String(decoding: try #require(bytes(u)), as: UTF8.self); #expect(s.hasSuffix(CopyRig.said("more"))); if level == "all" { #expect(bytes(u) == bytes(r.home.appending(path: r.chat))) }
        #expect(names(tree(r, level)).filter { $0.contains(".before-") }.isEmpty)
        let list = String(decoding: try Data(contentsOf: tree(r, level).appending(path: "files.jsonl")), as: UTF8.self); #expect(list.contains(digest(try #require(bytes(u)))))
    }
    @Test func aChatThatWasRewrittenKeepsBothAndOneThatWentStays() async throws {
        let r = try await rig("all"); try r.write(r.chat, result + result); try r.write(".claude/projects/-work-film/s2.jsonl", result); let e = r.engine(); _ = await e.run("asked"); let t = tree(r, "all").appending(path: "claude/projects/-work-film")
        let old = bytes(r.home.appending(path: r.chat)); try r.write(r.chat, CopyRig.said("short")); try FileManager.default.removeItem(at: r.home.appending(path: ".claude/projects/-work-film/s2.jsonl")); r.clock += 60; let st = await e.run("asked")
        let l = names(t); #expect(l.count == 3); let before = try #require(l.first { $0.contains(".before-") }); #expect(bytes(t.appending(path: before)) == old); #expect(bytes(t.appending(path: "s1.jsonl")) == Data(CopyRig.said("short").utf8)); #expect(l.contains("s2.jsonl")); #expect(st.originals?.versions == 1)
        // Changed in the middle at the same length and longer.
        try r.write(r.chat, CopyRig.said("SHORT") + CopyRig.said("and more")); r.clock += 60; _ = await e.run("asked"); #expect(names(t).filter { $0.contains(".before-") }.count == 2); #expect(bytes(t.appending(path: "s1.jsonl")) == bytes(r.home.appending(path: r.chat)))
    }
    @Test(arguments: [false, true]) func aCutAfterMovingTheOlderCopyKeepsItOnTheList(_ landed: Bool) async throws {
        let r = try await rig("all"), e = r.engine(), t = tree(r, "all"), path = "claude/projects/-work-film/s1.jsonl", name = path + ".before-20260101T000000Z"
        let ledger = OriginalsLedger(db: r.db, place: "ssd", mac: "pro", level: .all), u = t.appending(path: path), before = t.appending(path: name)
        let old = Data((result + result).utf8), new = Data(CopyRig.said("short").utf8); try r.write(r.chat, old); _ = await e.run("asked")
        try r.write(r.chat, new); try FileManager.default.moveItem(at: u, to: before); if landed { try new.write(to: u) }
        for _ in 0..<2 {
            r.clock += 60; let st = await e.run("asked"), sides = try await ledger.asides()
            #expect(bytes(before) == old); #expect(bytes(u) == new); #expect(names(t).filter { $0.contains(".before-") } == [name])
            #expect(sides.map(\.name) == [name]); #expect(sides.first?.path == path); #expect(sides.first?.bytes == Int64(old.count)); #expect(sides.first?.sum == digest(old))
            let list = try String(contentsOf: t.appending(path: "files.jsonl"), encoding: .utf8); #expect(list.contains(name)); #expect(st.originals?.versions == 1); #expect(st.originals?.bytes == Int64(old.count + new.count))
        }
    }
    @Test(arguments: [false, true]) func aLongerRewriteAfterACutKeepsTheOlderCopy(_ grew: Bool) async throws {
        let r = try await rig("all"), e = r.engine(), t = tree(r, "all"), path = "claude/projects/-work-film/s1.jsonl", name = path + ".before-20260101T000000Z"
        let ledger = OriginalsLedger(db: r.db, place: "ssd", mac: "pro", level: .all), u = t.appending(path: path), before = t.appending(path: name)
        let old = Data((result + result).utf8), new = Data((CopyRig.said("rewritten") + result + result).utf8); try r.write(r.chat, old); _ = await e.run("asked")
        let original = try r.write(r.chat, new); try FileManager.default.moveItem(at: u, to: before); try new.write(to: u); if grew { try r.append(r.chat, CopyRig.said("more")) }
        let current = try Data(contentsOf: original)
        for _ in 0..<2 {
            r.clock += 60; let st = await e.run("asked"), sides = try await ledger.asides()
            #expect(bytes(before) == old); #expect(bytes(u) == current); #expect(names(t).filter { $0.contains(".before-") } == [name])
            #expect(sides.map(\.name) == [name]); #expect(sides.first?.bytes == Int64(old.count)); #expect(sides.first?.sum == digest(old))
            let list = try String(contentsOf: t.appending(path: "files.jsonl"), encoding: .utf8); #expect(list.contains(name)); #expect(st.originals?.versions == 1); #expect(st.originals?.bytes == Int64(old.count + current.count))
        }
    }
    @Test func aChatRewrittenAgainAfterACutKeepsBothEarlierCopies() async throws {
        let r = try await rig("all"), e = r.engine(), t = tree(r, "all"), path = "claude/projects/-work-film/s1.jsonl", name = path + ".before-20260101T000000Z"
        let ledger = OriginalsLedger(db: r.db, place: "ssd", mac: "pro", level: .all), u = t.appending(path: path), before = t.appending(path: name)
        let old = Data((result + result).utf8), new = Data(CopyRig.said("short").utf8), current = Data(CopyRig.said("third version").utf8); try r.write(r.chat, old); _ = await e.run("asked")
        let noted = try await ledger.files(), time = Date(timeIntervalSince1970: 1_760_000_000)
        try r.write(r.chat, new); try FileManager.default.moveItem(at: u, to: before); try new.write(to: u); try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: u.path); try r.write(r.chat, current)
        var second: String?
        for _ in 0..<2 {
            r.clock += 60; let st = await e.run("asked"), sides = try await ledger.asides(), files = names(t).filter { $0.contains(".before-") }
            let other = try #require(files.first { $0 != name }); if second == nil { second = other }
            #expect(files.count == 2); #expect(other == second); #expect(bytes(before) == old); #expect(bytes(t.appending(path: other)) == new); #expect(bytes(u) == current)
            #expect(sides.map(\.name) == [name, other]); #expect(sides.map(\.bytes) == [Int64(old.count), Int64(new.count)]); #expect(sides.map(\.sum) == [digest(old), digest(new)])
            #expect(sides.first?.modified == noted[path]?.modified); #expect(sides.last?.modified == time.timeIntervalSince1970)
            #expect(st.originals?.versions == 2); #expect(st.originals?.bytes == Int64(old.count + new.count + current.count))
        }
    }
    @Test func whatACutOffRunLeftIsNeverLost() async throws {
        let r = try await rig("all"); try r.write(r.chat, result); let e = r.engine(); _ = await e.run("asked"); let u = tree(r, "all").appending(path: "claude/projects/-work-film/s1.jsonl")
        let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: Data(result.utf8.prefix(100))); try h.close(); try r.append(r.chat, result); r.clock += 60; _ = await e.run("asked")       // written, and not noted down any more
        #expect(bytes(u) == bytes(r.home.appending(path: r.chat))); #expect(names(tree(r, "all")).filter { $0.contains(".before-") }.isEmpty)
        let sides = try await OriginalsLedger(db: r.db, place: "ssd", mac: "pro", level: .all).asides(); #expect(sides.isEmpty)
        // Somebody else changed the copy: it stays, beside a good one.
        let g = try FileHandle(forWritingTo: u); try g.seekToEnd(); let n = try g.offset(); try g.seek(toOffset: n - 9); try g.write(contentsOf: Data("XXX".utf8)); try g.close(); try r.append(r.chat, result); r.clock += 60; _ = await e.run("asked"); #expect(bytes(u) == bytes(r.home.appending(path: r.chat))); #expect(names(tree(r, "all")).filter { $0.contains(".before-") }.count == 1)
    }
    /// A tool's own database, made up, with the sign-ins that lie beside its chats.
    func tables(_ r: CopyRig, _ file: String, _ sql: [String]) async throws -> Database {
        let u = r.home.appending(path: file); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); let d = try Database(path: u.path); for s in sql { try await d.run(s) }; return d
    }
    func read(_ r: CopyRig, _ u: URL, _ q: String) async throws -> [String] { let d = try Database(path: r.top.appending(path: UUID().uuidString).path); try await d.run("ATTACH DATABASE '\(u.path)' AS a"); return try await d.run(q).compactMap { $0["x"]?.string } }
    @Test func databasesHoldNoSignInsAtAnyLevel() async throws {
        let r = try await rig("all"), file = ".local/share/opencode/opencode.db"
        let live = try await tables(r, file, ["CREATE TABLE message(id TEXT PRIMARY KEY, data TEXT)", "CREATE TABLE account(id TEXT, access_token TEXT NOT NULL)", "CREATE TABLE credential(id TEXT, value TEXT)", "CREATE TABLE item(key TEXT, value TEXT)", "CREATE TABLE usage(input_tokens INTEGER)",
            "INSERT INTO message VALUES('m1','words and password: hunter2-dummy-pass')", "INSERT INTO account VALUES('a','dummy-access-1')", "INSERT INTO credential VALUES('c','dummy-access-2')", "INSERT INTO item VALUES('cursorAuth/x','dummy-access-3'),('chat','kept')", "INSERT INTO usage VALUES(5)"])
        let cursor = "Library/Application Support/Cursor/User/globalStorage/state.vscdb", other = try await tables(r, cursor, ["CREATE TABLE ItemTable(key TEXT UNIQUE, value BLOB)", "CREATE TABLE cursorDiskKV(key TEXT UNIQUE, value BLOB)", "INSERT INTO ItemTable VALUES('cursorAuth/accessToken','dummy-access-4')", "INSERT INTO cursorDiskKV VALUES('composerData:1','a chat'),('other:1','dummy-access-5')"]); _ = other
        let e = r.engine(), st = await e.run("asked"), t = tree(r, "all"), u = t.appending(path: "opencode/opencode.db"), v = t.appending(path: "cursor/User/globalStorage/state.vscdb"); #expect(quiet(st)); let d = try #require(bytes(u)), k = try #require(bytes(v))
        for n in 1...4 { #expect(d.range(of: Data("dummy-access-\(n)".utf8)) == nil && k.range(of: Data("dummy-access-\(n)".utf8)) == nil) }
        #expect(try await read(r, u, "SELECT data AS x FROM a.message") == ["words and password: hunter2-dummy-pass"]); #expect(try await read(r, u, "SELECT value AS x FROM a.item") == ["kept"]); #expect(try await read(r, u, "SELECT CAST(input_tokens AS TEXT) AS x FROM a.usage") == ["5"])
        // At most once a day, and then the older one stays beside it.
        try await live.run("INSERT INTO message VALUES('m2','new')"); r.clock += 3600; _ = await e.run("asked"); #expect(bytes(u) == d); r.clock += 86400; _ = await e.run("asked"); #expect(bytes(u) != d); #expect(names(u.deletingLastPathComponent()).count == 2)
        // Core takes only the tables of the chats, and masks them.
        try await r.choose(["history.level": "core"]); _ = await e.run("asked"); let c = tree(r, "core"), o = c.appending(path: "opencode/opencode.db"), w = c.appending(path: "cursor/User/globalStorage/state.vscdb")
        #expect(try await read(r, o, "SELECT data AS x FROM a.message ORDER BY id") == ["words and password: [removed]", "new"]); #expect(try await read(r, o, "SELECT name AS x FROM a.sqlite_schema WHERE type='table'") == ["message"]); #expect(try await read(r, w, "SELECT CAST(key AS TEXT) AS x FROM a.cursorDiskKV") == ["composerData:1"]); #expect(try #require(bytes(w)).range(of: Data("dummy-access".utf8)) == nil); #expect(bytes(u) != nil)
    }
    /// More than one sign-in in one column. A count of tokens is a number and stays.
    @Test(arguments: ["access_tokens", "refreshTokens", "oauth_tokens", "secret_tokens", "session_tokens", "auth_token"]) func severalSignInsInOneColumnGoToo(_ column: String) async throws {
        let r = try await rig("all"), file = ".local/share/opencode/opencode.db"; _ = try await tables(r, file, ["CREATE TABLE message(id TEXT PRIMARY KEY, data TEXT, tokens_input INTEGER)", "CREATE TABLE account(id TEXT, \(column) TEXT, n INTEGER)", "INSERT INTO message VALUES('m1','words',5)", "INSERT INTO account VALUES('a','[\"dummy-access-9\"]',7)"])
        #expect(quiet(await r.engine().run("asked"))); let u = tree(r, "all").appending(path: "opencode/opencode.db"); #expect(try #require(bytes(u)).range(of: Data("dummy-access-9".utf8)) == nil); #expect(try await read(r, u, "SELECT CAST(tokens_input AS TEXT) AS x FROM a.message") == ["5"]); #expect(try await read(r, u, "SELECT CAST(n AS TEXT) AS x FROM a.account") == ["7"])
    }
    /// The power went while a database was being copied: what was copied so far still holds the sign-ins.
    @Test(arguments: ["all", "core"]) func aHalfMadeCopyOfADatabaseDoesNotStay(_ level: String) async throws {
        let r = try await rig(level), d = r.base.appending(path: "originals-temp"), left = UUID().uuidString; try r.write(r.chat, result); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        for e in ["", "-journal", "-wal", "-shm"] { try Data("dummy-access-9".utf8).write(to: d.appending(path: left + e)) }; try Data("mine".utf8).write(to: d.appending(path: "notes.txt"))
        #expect(quiet(await r.engine().run("asked"))); #expect(try FileManager.default.contentsOfDirectory(atPath: d.path) == ["notes.txt"])
    }
    static let keys = [".audit-key", ".claude.json", ".claude.json.backup.1790000000", ".Claude.json.backup", "mcp-needs-auth-cache.json", "keys.enc", "store.ENC"]
    @Test(arguments: ["light", "core", "all"]) func filesWithKeysAreNeverSavedByName(_ level: String) async throws {
        for n in Self.keys { #expect(CopyScan.isPrivate(n) && OriginalsScan.isPrivate(n) && Source.mayHoldLogin("a/" + n), "\(n)") }; for n in ["encoder.jsonl", "claude.json.md", "notes.encoded.txt"] { #expect(!CopyScan.isPrivate(n) && !Source.mayHoldLogin(n), "\(n)") }
        let r = try await rig(level); try r.write(r.chat, result)
        for n in Self.keys { for d in [".claude/projects/-work-film/", ".claude/projects/-work-film/s1/tool-results/", ".claude/file-history/s1/", ".codex/sessions/2026/12/20/", ".gemini/antigravity/knowledge/"] { try r.write(d + n, "dummy-key-in-a-file") } }
        _ = await r.engine().run("asked"); #expect(!(try await r.everything()).contains("dummy-key-in-a-file"))
        for f in names(r.place) { let u = r.place.appending(path: f); #expect(!Self.keys.contains(u.lastPathComponent), "\(f)"); if let d = bytes(u) { #expect(d.range(of: Data("dummy-key-in-a-file".utf8)) == nil, "\(f)") } }
    }
    @Test func pastedPicturesLeaveCoreAndStayInAll() async throws {
        let shot = String(repeating: "iVBORw0KGgoAAAA+/", count: 200), line = #"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(shot)"}},{"type":"text","text":"look at this"}]}}"# + "\n" + #"{"payload":{"image_url":"data:image/png;base64,\#(shot)","n":1}}"# + "\n"
        let s = String(decoding: line.split(separator: "\n").reduce(Data()) { $0 + MaskedLine.mask(Data($1.utf8)) + [10] }, as: UTF8.self); #expect(!s.contains("iVBOR") && s.contains("look at this") && s.components(separatedBy: "[image removed]").count == 3)
        for l in s.split(separator: "\n") { #expect((try? JSONSerialization.jsonObject(with: Data(l.utf8))) != nil) }
        let r = try await rig("all"); try r.write(r.chat, line); _ = await r.engine().run("asked"); #expect(bytes(tree(r, "all").appending(path: "claude/projects/-work-film/s1.jsonl")) == Data(line.utf8))
    }
    @Test func aFullDriveAndAStopWaitAndGoOnLater() async throws {
        let r = try await rig("all"); for i in 0..<5 { try r.write(".claude/projects/-work-film/f\(i).jsonl", String(repeating: result, count: 100)) }
        let full = await r.engine(free: { u in u.path.contains("/originals") ? 10 : 1 << 50 }).run("asked"); #expect(full.originals?.waitingFor == "full"); #expect(full.failed); #expect(names(tree(r, "all")).filter { $0.hasSuffix(".jsonl") && $0 != "files.jsonl" }.isEmpty)
        let st = await r.engine().run("asked"); #expect(st.originals?.waitingFor == nil); #expect(st.originals?.tools.first { $0.id == "claude" }?.saved == 5)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: tree(r, "all").appending(path: ".partial").path)) ?? []).isEmpty)
    }
    @Test func lightMakesNoReadableFolderAndGoingDownDeletesNothing() async throws {
        let r = try await rig("light"); try r.write(r.chat, result); let e = r.engine(); let a = await e.run("asked"); #expect(a.originals == nil); #expect(!FileManager.default.fileExists(atPath: r.place.appending(path: "originals").path) && !FileManager.default.fileExists(atPath: r.place.appending(path: "core").path))
        try await r.choose(["history.level": "all"]); _ = await e.run("asked"); let u = tree(r, "all").appending(path: "claude/projects/-work-film/s1.jsonl"); #expect(bytes(u) != nil); try await r.choose(["history.level": "light"]); _ = await e.run("asked"); #expect(bytes(u) != nil)
        let p = await e.places(); #expect(p.folders == [OriginalsFolder(mac: "pro", tool: "claude", level: .all, path: tree(r, "all").appending(path: "claude").path, mine: true)])
    }
    /// What is noted here is looked for on the drive too.
    @Test(arguments: ["all", "core"]) func aCopyThatWentFromTheDriveIsSavedAgain(_ level: String) async throws {
        let r = try await rig(level), two = ".claude/projects/-work-film/s2.jsonl", three = ".claude/projects/-work-film/s3.jsonl", fm = FileManager.default; try r.write(r.chat, result); try r.write(two, result); try r.write(three, result)
        let e = r.engine(); _ = await e.run("asked"); let t = tree(r, level), dir = t.appending(path: "claude/projects/-work-film"), good = bytes(dir.appending(path: "s1.jsonl"))
        // One went, one was cut short, and one went on both sides.
        try fm.removeItem(at: dir.appending(path: "s1.jsonl")); let h = try FileHandle(forWritingTo: dir.appending(path: "s2.jsonl")); try h.truncate(atOffset: 10); try h.close(); try fm.removeItem(at: dir.appending(path: "s3.jsonl")); try fm.removeItem(at: r.home.appending(path: three))
        r.clock += 60; var st = await e.run("asked"); #expect(bytes(dir.appending(path: "s1.jsonl")) == good && bytes(dir.appending(path: "s2.jsonl")) == good); #expect(st.originals?.tools.first { $0.id == "claude" }?.saved == 2)
        let list = String(decoding: try Data(contentsOf: t.appending(path: "files.jsonl")), as: UTF8.self); #expect(list.contains("s1.jsonl") && !list.contains("s3.jsonl"))
        // The whole folder went. By itself it is noticed at once, because the list is not there either.
        try fm.removeItem(at: t); r.clock += 60; st = await e.run("schedule"); #expect(bytes(dir.appending(path: "s1.jsonl")) == good); #expect(names(t).count == 3 && st.originals?.waitingFor == nil)
    }
    /// All, and then a smaller level while the run goes on.
    @Test(arguments: ["light", "core"]) func aSmallerLevelHoldsForTheRunThatIsGoing(_ level: String) async throws {
        let r = try await rig("all"); for i in 0..<6 { try r.write(".claude/projects/-work-film/f\(i).jsonl", result) }
        let e = r.engine(), once = CopyFlag(); let st = await e.run("asked") { step in
            guard step.hasPrefix("Checking"), !once.isSet, FileManager.default.fileExists(atPath: r.place.appending(path: "originals").path) else { return }; once.isSet = true
            let done = DispatchSemaphore(value: 0); Task.detached { r.clock += 60; try? await r.choose(["history.level": .string(level)]); await e.choicesChanged(); done.signal() }; _ = done.wait(timeout: .now() + 20)
        }
        #expect(once.isSet); #expect(names(tree(r, "all")).filter { $0.hasSuffix(".jsonl") && $0 != "files.jsonl" }.isEmpty, "nothing exact after that")
        #expect(names(tree(r, "core")).filter { $0.contains("/f") }.count == (level == "core" ? 6 : 0)); #expect(st.originals?.level == (level == "core" ? .core : nil))
    }
    @Test func whatWasLeftOutAfterTheLevelStaysOutOfTheReadableFolders() async throws {
        func scan(_ r: CopyRig, _ level: HistoryLevel, _ v: [String: JSONValue]) -> [String] { var p = HistoryPlan(v.merging(["history.level": .string(level.rawValue)]) { a, _ in a }); p.narrows = true; return OriginalsScan(home: r.home, claude: [], plan: p).items.map(\.path).sorted() }
        let r = try await rig("core"), kid = #"{"timestamp":"2026-12-20T10:00:00Z","type":"session_meta","payload":{"id":"c2","forked_from_id":"c1","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"c1","depth":1}}},"cwd":"/work"}}"# + "\n"
        try r.write(".codex/sessions/2026/12/20/rollout-a.jsonl", CopyRig.codex("c1", "hello")); try r.write(".codex/sessions/2026/12/20/rollout-b.jsonl", kid)
        let a = "codex/sessions/2026/12/20/rollout-a.jsonl", b = "codex/sessions/2026/12/20/rollout-b.jsonl"
        #expect(scan(r, .core, ["history.data": .array(["chats"])]) == [a]); #expect(scan(r, .core, ["history.data": .array(["subagents"])]) == [b]); #expect(scan(r, .core, ["history.data": .array(["chats", "subagents"])]) == [a, b])
        // Tools that are none of the providers go by what holds for all, and are out when only some providers were chosen.
        try r.write(".gemini/tmp/p/chats/x.json", "{}"); let g = "gemini/tmp/p/chats/x.json"; #expect(scan(r, .core, ["history.providers": .array(["claude"])]).isEmpty); #expect(scan(r, .core, ["history.data_codex": "none"]) == [g]); #expect(scan(r, .core, ["history.data": .array(["plans"])]).isEmpty)
        // One database holds the chats of every provider.
        try r.write(".t3/userdata/statev2.sqlite", "x"); let t = "t3/userdata/statev2.sqlite"; #expect(!scan(r, .all, ["history.data_claude": "none"]).contains(t)); #expect(scan(r, .all, ["history.data_claude": .array(["t3"])]).contains(t))
        try r.write(".gemini/antigravity/brain/i1/implementation_plan.md", "plan"); try r.write(".gemini/antigravity/brain/i1/notes.md", "note"); let p = "antigravity/brain/i1/implementation_plan.md", n = "antigravity/brain/i1/notes.md"
        let chats = scan(r, .all, ["history.data": .array(["chats"])]), plans = scan(r, .all, ["history.data": .array(["plans"])]); #expect(!chats.contains(p) && chats.contains(n)); #expect(plans.contains(p) && !plans.contains(n))
    }
    /// Grok Build keeps its chats where it did as Cursor. Grok Bot has a folder for each agent, with what its tools returned.
    @Test func whereTheTwoGroksKeepTheirs() async throws {
        let r = try await rig("core"), bot = ".grok/agent-host-daemon/cursor_agent_stores/u1/"; try r.write(".grok/build-desktop/x", "x"); try r.write(bot + "files/grok-bot/agents/a1/assets/01M.txt", "what a tool said"); try r.write(bot + "files/grok-bot/agents/a1/assets/p.png", "p"); try r.write(bot + "files/skills/s.txt", "x"); try r.write(bot + ".sync/tmp/k/grok-bot/agents/a1/assets/01M.txt", "again")
        func scan(_ level: String) -> OriginalsScan { OriginalsScan(home: r.home, claude: [], plan: HistoryPlan(["history.level": .string(level)])) }
        var s = scan("core"); #expect(s.items.filter { $0.tool == "grok-bot" }.map(\.path) == ["grok-bot/agent-host-daemon/cursor_agent_stores/u1/files/grok-bot/agents/a1/assets/01M.txt"], "\(s.items.map(\.path))"); #expect(s.tools.first { $0.id == "grok-build" }?.state == "unsupported")
        try r.write(".cursor/projects/p/agent-transcripts/c1/c1.jsonl", "{}"); s = scan("core"); #expect(!s.tools.contains { $0.id == "grok-build" } && s.tools.first { $0.id == "cursor" }?.found == 1); #expect(scan("all").items.filter { $0.tool == "grok-bot" }.count == 3)
    }
    @Test func anotherMacsFolderIsLeftAlone() async throws {
        let r = try await rig("all"); try r.write(r.chat, result); let t = tree(r, "all"); try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true); try Data("someone".utf8).write(to: t.appending(path: ".owner"))
        let st = await r.engine().run("asked"); #expect(st.originals?.waitingFor == "taken"); #expect(names(t).isEmpty)
    }
}
