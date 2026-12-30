import Foundation
import Testing

/// tools/check-mac.sh: it says what is wrong with a Mac, in no detail that is private, and changes nothing.
@Suite struct CheckTests {
    private let files = FileManager.default
    private static let good = #"{"schema":"agentbar/1","outcome":"complete","data":{"id":"test","state":"live","update":{"build":"BUILD"},"awake":{"holds":[]},"proxy":{"state":"off"},"sync":{"running":false},"backup":{"running":false},"drives":[{"name":"Secret drive","freeBytes":9,"keepFreeBytes":5}],"storage":{"stores":[{"phase":"original","health":"ok"},{"phase":"switched","health":"ok"}]}}}"#
    private static let now = good.replacingOccurrences(of: "BUILD", with: ((try? PropertyListSerialization.propertyList(from: Data(contentsOf: Mac.newApp.appending(path: "Contents/Info.plist")), format: nil)) as? [String: Any])?["CFBundleVersion"] as? String ?? "")
    private static let peer = #"{"schema":"agentbar/1","outcome":"complete","data":{"id":"secret-mini","state":"live"}}"#

    /// A Mac with an old and a new version, settings, a database that its helper has open, and copies of both from before.
    private final class Bench {
        let mac: Mac, saved: URL, helper = Process(), input = Pipe()
        var env = ["SNAPSHOT": CheckTests.now, "PEER": CheckTests.peer, "FACTS_MOVE": "1", "settleSeconds": "0", "factsSeconds": "20"]
        var database: URL { mac.data.appending(path: "helper.sqlite") }
        init() throws {
            mac = try Mac(); saved = mac.home.appending(path: "saved % it's"); let files = FileManager.default
            try mac.deploy(Mac.oldApp()); try mac.deploy(Mac.newApp); try files.createDirectory(at: saved, withIntermediateDirectories: true)
            try settings(#"{"macID":"test","macTitle":"Secret title","syncEnabled":false,"backupEnabled":false,"notify":true,"peers":[{"id":"secret-mini","hosts":["secret.local"]}]}"#)
            try files.copyItem(at: mac.data.appending(path: "config.json"), to: saved.appending(path: "config.json"))
            let facts = mac.data.appending(path: "facts.json"); try Data("{}".utf8).write(to: facts); try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: facts.path)
            try files.createDirectory(at: mac.data, withIntermediateDirectories: true); try Data().write(to: mac.data.appending(path: "helper.lock"))
            try sql("""
            PRAGMA journal_mode=wal; CREATE TABLE kv(k TEXT PRIMARY KEY, v TEXT NOT NULL); INSERT INTO kv VALUES('setup.start','today');
            CREATE TABLE history_runs(id TEXT PRIMARY KEY); INSERT INTO history_runs VALUES('a'),('b'); CREATE TABLE history_verdicts(run,value,relay); INSERT INTO history_verdicts VALUES('a','good',NULL);
            CREATE TABLE usage_copy(key,mac); INSERT INTO usage_copy VALUES(1,1); CREATE TABLE usage_peer(mac,book,cursor); INSERT INTO usage_peer VALUES('secret-mini','x',7);
            CREATE TABLE usage_request(at REAL,new_input,cache_read,write_5m,write_1h,output); INSERT INTO usage_request VALUES(100000,1000,0,0,0,0),(300000,5,0,0,0,0);
            CREATE TABLE usage_file(path TEXT PRIMARY KEY, modified REAL); CREATE TABLE history_files(path TEXT PRIMARY KEY, modified REAL); CREATE TABLE sample(at REAL, series TEXT, value REAL); INSERT INTO sample VALUES(strftime('%s','now'),'x',1);
            CREATE TABLE setup_choice(a); CREATE TABLE setup_mark(a); CREATE TABLE setup_history(a); CREATE TABLE power_session(a); CREATE TABLE power_change(a); CREATE TABLE sync_copy(a); CREATE TABLE usage_seen_limit(a);
            """)
            try sql(".backup \"\(saved.path)/helper.sqlite\""); try sql("PRAGMA journal_mode=delete", saved.appending(path: "helper.sqlite"))
            // The helper keeps the database open for as long as it runs.
            helper.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3"); helper.arguments = [database.path]; helper.standardInput = input; helper.standardOutput = FileHandle.nullDevice; try helper.run()
            try input.fileHandleForWriting.write(contentsOf: Data("SELECT count(*) FROM kv; BEGIN; INSERT INTO kv VALUES('open','1'); COMMIT;\n".utf8)); Thread.sleep(forTimeInterval: 0.5)
        }
        func settings(_ s: String) throws { try Data(s.utf8).write(to: mac.data.appending(path: "config.json")) }
        func sql(_ s: String, _ file: URL? = nil) throws {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3"); p.arguments = ["-bail", (file ?? database).path, s]; p.standardOutput = FileHandle.nullDevice
            try p.run(); p.waitUntilExit(); try #require(p.terminationStatus == 0, "\(s.prefix(60))")
        }
        func check(_ words: [String]) throws -> (status: Int32?, output: String) { try mac.run("tools/check-mac.sh", words, env: env) }
        /// Everything in this home but the pretend Mac's own notes: name, size, times and content.
        func all() throws -> [String: String] {
            var out: [String: String] = [:]; let base = mac.home.path + "/"
            for case let u as URL in FileManager.default.enumerator(at: mac.home, includingPropertiesForKeys: nil)! {
                let name = String(u.path.dropFirst(base.count)); if ["asked", "events", "called"].contains(name) || name.hasSuffix("facts.json") || name.hasSuffix("-shm") { continue }
                let a = try FileManager.default.attributesOfItem(atPath: u.path)
                out[name] = "\(a[.size]!) \(a[.modificationDate]!) \(a[.systemFileNumber]!) \((a[.type] as? FileAttributeType) == .typeRegular ? (try Data(contentsOf: u)).hashValue : 0)"
            }
            return out
        }
        func done() { try? input.fileHandleForWriting.close(); helper.waitUntilExit(); mac.clear() }
    }
    private func failed(_ output: String) -> [String] { output.split(separator: "\n").map(String.init).filter { $0.hasPrefix("FAIL") } }

    @Test func aGoodMacPassesAndNothingIsWritten() throws {
        let b = try Bench(); defer { b.done() }; let before = try b.all(), switches = { try b.mac.events().filter { $0.hasPrefix("boot") } }, was = try switches()
        for words in [["started", "--saved", b.saved.path, "--app", Mac.newApp.path], ["back", "--saved", b.saved.path], ["before", "--app", Mac.oldApp("202601010000").path], ["started", "--on", "test-mac", "--saved", b.saved.path, "--app", Mac.newApp.path]] {
            let (status, output) = try b.check(words)
            #expect(status == 0 && failed(output).isEmpty && output.contains("pass  The database is sound"), "\(words.first!): \(output)")
            #expect(!output.lowercased().contains("secret") && !output.contains(b.mac.home.path), "\(output)")
        }
        #expect(try b.all() == before)
        #expect(try switches() == was)
    }
    /// Each fault alone gives its own line and no other, and an exit code that stops whoever runs this.
    @Test(arguments: [
        ("drives", "One app"), ("link", "agentbar link"), ("named", "MacAgentHelper link"), ("job", "login job"), ("leftover", "unfinished"), ("held", "lets the helper start"), ("other", "copy that was meant"), ("previous", "version before"),
        ("stale", "live"), ("id", "ID in"), ("busy", "backup or move"), ("store", "Every store"), ("schedule", "Timed"), ("space", "spare space"), ("unknown", "spare space: 1"), ("tables", "new tables"),
        ("setting", "notify differ"), ("run", "Every run"), ("verdict", "verdict"), ("copy", "counted request"), ("tokens", "Tokens"), ("doubled", "Tokens"), ("cursor", "backwards"), ("access", "agents may do"), ("catalogue", "list of models"),
        ("peer", "Mac 1 of 1"), ("twin", "one that was meant"), ("facts", "recording"), ("raw", "finished copy"), ("hook", "agent sessions"), ("counting", "Tokens are counted up to the newest Claude"), ("reading", "history goes up to the newest Codex"), ("recording", "Readings were saved"), ("still", "stands still")
    ]) func eachFaultIsNamed(_ fault: String, _ line: String) throws {
        let b = try Bench(); defer { b.done() }; let m = b.mac; var app = Mac.newApp
        func say(_ a: String, _ to: String) { b.env["SNAPSHOT"] = Self.now.replacingOccurrences(of: a, with: to) }
        switch fault {
        case "drives": try files.createDirectory(at: m.home.appending(path: "Shared"), withIntermediateDirectories: true); try files.copyItem(at: Mac.oldApp(), to: m.home.appending(path: "Shared/Agent Helper.app")); try files.removeItem(at: m.home.appending(path: "Shared/Agent Helper.app/Contents/Info.plist"))
        case "link": try files.removeItem(at: m.link); try files.createSymbolicLink(atPath: m.link.path, withDestinationPath: "/usr/bin/true")
        case "named": try files.removeItem(at: m.named); try files.createSymbolicLink(atPath: m.named.path, withDestinationPath: "/usr/bin/true")
        case "job": var d = try String(contentsOf: m.job, encoding: .utf8); d = d.replacingOccurrences(of: "<key>KeepAlive</key>\n\t<true/>", with: "<key>KeepAlive</key>\n\t<false/>"); try Data(d.utf8).write(to: m.job)
        case "leftover": try files.createDirectory(at: m.apps.appending(path: ".agenthelper-new.abcdefgh"), withIntermediateDirectories: true)
        case "held": b.env["DISABLED"] = "disabled"
        case "other": app = Mac.oldApp()
        case "previous": try files.removeItem(at: m.previous)
        case "stale": say(#""state":"live""#, #""state":"stale""#)
        case "id": say(#""id":"test""#, #""id":"elsewhere""#)
        case "busy": say(#""backup":{"running":false}"#, #""backup":{"running":true}"#)
        case "store": say(#""phase":"switched","health":"ok""#, #""phase":"away","health":"warning""#)
        case "space": say(#""freeBytes":9"#, #""freeBytes":2"#)
        case "unknown": say(#""freeBytes":9,"#, "")
        case "schedule": try b.settings(String(contentsOf: m.data.appending(path: "config.json"), encoding: .utf8).replacingOccurrences(of: #""syncEnabled":false"#, with: #""syncEnabled":true"#))
        case "setting": try b.settings(String(contentsOf: m.data.appending(path: "config.json"), encoding: .utf8).replacingOccurrences(of: #""notify":true"#, with: #""notify":false"#))
        case "tables": try b.sql("DROP TABLE sync_copy")
        case "run": try b.sql("DELETE FROM history_runs WHERE id='b'")
        case "verdict": try b.sql("UPDATE history_verdicts SET value='bad'")
        case "copy": try b.sql("DELETE FROM usage_copy")
        case "tokens": try b.sql("UPDATE usage_request SET new_input=10 WHERE at=100000")
        case "doubled": try b.sql("UPDATE usage_request SET new_input=2000 WHERE at=100000")
        case "cursor": try b.sql("UPDATE usage_peer SET cursor=3")
        case "access": try b.sql("UPDATE kv SET v='tasks' WHERE k='setup.start'")
        case "catalogue": try Data().write(to: m.data.appending(path: "catalogue.json.bad-1")); try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: m.data.appending(path: "catalogue.json.bad-1").path)
        case "peer": b.env["PEER"] = #"{"outcome":"partial","data":{"id":"secret-mini","state":"stale"}}"#
        case "twin": b.env["PEER"] = Self.peer.replacingOccurrences(of: "secret-mini", with: "test")
        case "facts": b.env["FACTS_MOVE"] = nil; b.env["factsSeconds"] = "1"
        case "raw": try Data("x".utf8).write(to: b.saved.appending(path: "helper.sqlite-wal"))
        case "hook": let h = m.home.appending(path: ".local/share/agentbar/hook.sh"); try files.createDirectory(at: h.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("#!/bin/sh\nsleep 3\n".utf8).write(to: h); try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.path)
        case "counting", "reading":           // chats of now, and only the other half of the helper has read them
            let codex = fault == "reading", folder = m.home.appending(path: codex ? ".codex/sessions/2026" : ".claude/projects/x"); try files.createDirectory(at: folder, withIntermediateDirectories: true)
            for n in 1...3 { let u = folder.appending(path: "\(n).jsonl"); try Data("{}".utf8).write(to: u); try b.sql("INSERT INTO \(codex ? "usage_file" : "history_files") VALUES('\(u.path)',strftime('%s','now')); INSERT INTO \(codex ? "history_files" : "usage_file") VALUES('\(u.path)',1000)") }
        case "recording": try b.sql("UPDATE sample SET at=1000")
        case "still": say(#""awake":{"#, #""still":[{"part":"tokens","since":"2026-01-01T00:00:00Z"}],"awake":{"#)
        default: Issue.record("no such fault")
        }
        let (status, output) = try b.check(["started", "--saved", b.saved.path, "--app", app.path])
        #expect(status == 1 && failed(output).count == 1 && failed(output).first?.contains(line) == true, "\(output)")
        #expect(!output.lowercased().contains("secret"), "\(output)")
    }
    /// A Mac that cannot be reached, a stopped helper and wrong words are never a pass.
    @Test func nothingIsNeverAPass() throws {
        let b = try Bench(); defer { b.done() }
        let away = try b.check(["before", "--on", "nobody"]); #expect(away.status == 1 && away.output.contains("FAIL") && !away.output.contains("nobody"), "\(away.output)")
        try files.removeItem(at: b.mac.home.appending(path: "running")); b.env["SNAPSHOT"] = nil
        let down = try b.check(["before"]); #expect(down.status == 1 && failed(down.output).count >= 4, "\(down.output)")
        for words in [[], ["now"], ["before", "--on"], ["before", "--on", "-oProxyCommand=x"], ["before", "--saved", "here"], ["before", "--fix", "x"]] { #expect(try b.check(words).status == 2, "\(words)") }
        for held in [#""holds":[{"id":"x"}]"#] { b.env["SNAPSHOT"] = Self.now.replacingOccurrences(of: #""holds":[]"#, with: held); #expect(try b.check(["before"]).output.contains("FAIL  No job is keeping")) }
    }
    /// The app was replaced and the earlier helper went on: every reading is live, and it is still not the version that is installed.
    @Test func theEarlierHelperBesideANewAppIsNamed() throws {
        let b = try Bench(); defer { b.done() }; b.env["SNAPSHOT"] = Self.good.replacingOccurrences(of: "BUILD", with: "202602010000")
        let (status, output) = try b.check(["started", "--saved", b.saved.path, "--app", Mac.newApp.path]), bad = failed(output)
        #expect(status == 1 && bad.count == 2 && bad.first?.contains("The helper runs from the installed app") == true && bad.last?.contains("The same helper is still running") == true, "\(output)")
    }
    /// The installer would refuse it, so that is known before anything is switched off.
    @Test func aNewCopyFromSomebodyElseIsNamed() throws {
        let b = try Bench(); defer { b.done() }; b.env["SIGNERS"] = "real"
        for words in [["before", "--app", Mac.oldApp("202601010000").path], ["before", "--on", "test-mac", "--app", Mac.oldApp("202601010000").path]] {
            let (status, output) = try b.check(words)
            #expect(status == 1 && failed(output).count == 1 && failed(output).first?.contains("signed by the team") == true, "\(output)")
        }
    }
}
