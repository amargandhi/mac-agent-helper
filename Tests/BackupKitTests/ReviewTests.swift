import Darwin
import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// The second review's cases. Everything here is made up.
@Suite struct ReviewTests {
    private let fm = FileManager.default
    private func pieces(_ f: Fixture, _ s: String = "chats") throws -> [URL] {
        try fm.contentsOfDirectory(at: f.destination.appending(path: s), includingPropertiesForKeys: nil).filter { ["raw", "lzfse"].contains($0.pathExtension) }
    }
    private func lists(_ f: Fixture, _ s: String = "chats") throws -> [URL] {
        try fm.contentsOfDirectory(at: f.destination.appending(path: s), includingPropertiesForKeys: nil).filter { $0.pathExtension == "manifest" }.sorted { $0.path < $1.path }
    }
    private func fresh(_ f: Fixture, _ s: String = "chats", _ from: URL? = nil) -> BackupEngine {
        BackupEngine(sources: [s: from ?? f.source], destination: f.destination, manifest: f.base.appending(path: UUID().uuidString + ".sqlite"))
    }
    /// Changes the bytes and nothing else that a listing shows.
    private func spoil(_ u: URL, _ d: String) throws {
        let at = try fm.attributesOfItem(atPath: u.path)[.modificationDate]!; try Data(d.utf8).write(to: u); try fm.setAttributes([.modificationDate: at], ofItemAtPath: u.path)
    }

    // 1
    @Test func aDamagedPieceIsNeverUsedAgain() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine
        try f.write("abc"); _ = try await e.backup(); try spoil(#require(try pieces(f).first), "xyz")
        let was = try #require(try f.entries().first); try f.write("abcd")
        let input = try FileHandle(forReadingFrom: f.chat); var bad: [String] = []
        let next = try saveStream(input, old: was, folder: OpenFolder(f.destination.appending(path: "chats")), key: "k", path: "one.jsonl", stamp: Stamp(f.chat)) { bad.append($0) }
        #expect(next.parts.first?.name != was.parts.first?.name && bad == [was.parts[0].name])
        #expect(try await e.backup().health != .ok); #expect(try await f.restore(e) == "abcd"); #expect(try await f.restore(fresh(f)) == "abcd")
        #expect(try await e.backup().message.contains("1 earlier version is damaged"))
    }
    @Test func aChangedPieceIsNoticedInTheNextBackupHoweverManyThereAre() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine
        for i in 0..<620 { try f.write("chat \(i)", to: f.source.appending(path: "c\(i).jsonl")) }
        #expect(try await e.backup().health == .ok); #expect(try await e.backup().health == .ok)
        let all = try pieces(f).sorted { $0.lastPathComponent < $1.lastPathComponent }; try Data("rot".utf8).write(to: all[550])
        #expect(try await e.backup().sources.first?.error?.contains("damaged") == true); #expect(try await e.backup().health == .ok)
    }
    // 2
    @Test func aSpoiledListOnTheDriveIsNotHiddenByThisMac() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine
        try f.write("abc"); #expect(try await e.backup().health == .ok); try Data().write(to: lists(f)[0])
        #expect(await f.engine.status().health != .ok)
        #expect(try await e.backup().sources.first?.error?.contains("list") == true); #expect(try await f.restore(fresh(f)) == "abc")
        #expect(try await e.backup().health == .ok)
    }
    @Test func aGoodDriveCanBeRestoredThoughThisMacCannotSave() async throws {
        let f = try Fixture(); defer { f.clean() }; try f.write("abc"); _ = try await f.engine.backup()
        let u = f.base.appending(path: "stuck.sqlite"), db = try Database(path: u.path)
        try await db.run("CREATE TABLE backup_manifest(source TEXT NOT NULL, seq INTEGER NOT NULL, name TEXT NOT NULL, batch BLOB NOT NULL, PRIMARY KEY(source,seq))")
        try await db.run("CREATE TRIGGER no BEFORE INSERT ON backup_manifest BEGIN SELECT RAISE(ABORT,'no'); END")
        let e = BackupEngine(sources: ["chats": f.source], destination: f.destination, manifest: u)
        #expect(try await f.restore(e) == "abc"); #expect(try await f.restore(e, id: f.entries()[0].version.uuidString) == "abc")
    }
    // 3
    @Test(arguments: [true, false]) func aFileThatAppearedMeanwhileIsNeverReplaced(_ exclusive: Bool) throws {
        let f = try Fixture(); defer { f.clean() }; let dir = try OpenFolder(f.source)
        for direct in [true, false] {
            let name = "x\(direct).jsonl", u = f.source.appending(path: name)
            #expect(throws: ArchiveError.exists) { try publish(name, in: dir, exclusive: exclusive, direct: direct) { h in try Data("owner".utf8).write(to: u); try h.write(contentsOf: Data("copy".utf8)); return digest(Data("copy".utf8)) } }
            #expect(try String(contentsOf: u, encoding: .utf8) == "owner")
            try publish(Data("copy".utf8), to: "y\(direct)", in: dir, exclusive: exclusive, direct: direct); #expect(try String(contentsOf: f.source.appending(path: "y\(direct)"), encoding: .utf8) == "copy")
        }
        #expect(try fm.contentsOfDirectory(atPath: f.source.path).count == 4)
    }
    // 4
    @Test func loginsNeverEnterByNameCaseOrLink() async throws {
        let f = try Fixture(); defer { f.clean() }
        for p in ["access-token.jsonl", "Secrets/a.jsonl", "p/SECRETS/b.jsonl", "p/.Credentials.jsonl", "p/settings.json", "p/Client_Secret.txt", "p/shot.PNG", "-Users-me-token-site/chat.jsonl", "p/s/tool-results/long.txt"] {
            let u = f.source.appending(path: p); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try f.write("marker", to: u)
        }
        for s in ["claude-projects", "chats"] {
            let e = BackupEngine(sources: [s: f.source], destination: f.base.appending(path: "to-" + s), manifest: f.base.appending(path: s + ".sqlite")); _ = try await e.backup()
            let m = try await Manifest(folder: f.base.appending(path: "to-\(s)/\(s)"), db: Database(path: ":memory:"), create: false)
            #expect(Set(m.entries.map(\.path)) == (s == "chats" ? ["-Users-me-token-site/chat.jsonl"] : ["-Users-me-token-site/chat.jsonl", "p/s/tool-results/long.txt"]))
        }
        let hidden = f.base.appending(path: "Secrets"), link = f.base.appending(path: "projects"); try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
        try f.write("marker", to: hidden.appending(path: "a.jsonl")); try fm.createSymbolicLink(at: link, withDestinationURL: hidden)
        let e = fresh(f, "linked", link); #expect(try await e.backup().health != .ok); #expect(try pieces(f, "linked").isEmpty)
        #expect(await e.status().sources.first?.found == 0)
    }
    /// Swift sees a slash and an accent after it as one letter. The drive sees a slash.
    @Test func aSlashBeforeAnAccentIsStillASlash() {
        #expect(!component("a/\u{301}b") && component("caf\u{e9}") && component("cafe\u{301}"))
        #expect(Source.mayHoldLogin("secrets/\u{301}x.jsonl") && !Source.mayHoldLogin("caf\u{e9}/one.jsonl"))
    }

    /// Before the first backup there is no folder yet. Asking again must not read every chat again.
    @Test func askingBeforeTheFirstBackupReadsTheChatsOnce() async throws {
        let f = try Fixture(); defer { f.clean() }
        let config = try ConfigStore(url: f.base.appending(path: "config.json"))
        try await config.update { $0.libraryRootID = "library"; $0.roots = [StorageRoot(id: "library", title: "Test", kind: .local, driveID: nil, path: f.base.path)] }
        let engine = BackupEngine(HelperContext(config: config, db: try Database(path: ":memory:")), sourceHome: f.source)
        for _ in 0..<3 { #expect(await engine.status().lastFinished == nil) }; #expect(await engine.looked == 1)
        _ = try await engine.backup(); _ = await engine.status(); #expect(await engine.looked == 2)
    }

    @Test func aLinkedMessageDatabaseIsRefused() async throws {
        let f = try Fixture(); defer { f.clean() }; let real = f.base.appending(path: "other.sqlite"), u = f.source.appending(path: "statev2.sqlite")
        let db = try Database(path: real.path); try await db.run("CREATE TABLE messages(id TEXT, text TEXT)"); try await db.run("INSERT INTO messages VALUES('1','marker')")
        try fm.createSymbolicLink(at: u, withDestinationURL: real)
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); #expect(try await e.backup().health != .ok); #expect(try pieces(f, "t3").isEmpty)
    }
    // 5
    @Test func settingsAreNeverOpenedAndScriptsWithKeysStayHere() async throws {
        let f = try Fixture(); defer { f.clean() }; let s = f.source.appending(path: "skills/demo"); try fm.createDirectory(at: s, withIntermediateDirectories: true)
        try f.write(#"{"env":{"A":"marker"},"model":"sonnet"}"#, to: f.source.appending(path: "settings.json")); chmod(f.source.appending(path: "settings.json").path, 0)
        for (i, t) in ["export DB_PASSWD=marker", "PASSPHRASE: marker", "access_key = marker", "private-key=marker", "client key: marker"].enumerated() { try f.write(t, to: s.appending(path: "r\(i).sh")) }
        try f.write("guide", to: s.appending(path: "SKILL.md"))
        let e = BackupEngine(sources: ["setup": f.source], destination: f.destination), r = try await e.backup()
        #expect(r.sources.first?.found == 6 && r.sources.first?.saved == 1, "\(r)"); #expect(try f.entries("setup").map(\.path) == ["skills/demo/SKILL.md"])
    }
    // 6
    @Test func theNewestTextOfAMessageIsTheOneRestored() async throws {
        let f = try Fixture(); defer { f.clean() }; let u = f.source.appending(path: "statev2.sqlite"), db = try Database(path: u.path)
        try await db.run("CREATE TABLE messages(message_id TEXT, thread_id TEXT, text TEXT)"); try await db.run("INSERT INTO messages VALUES('a','x','draft')")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); _ = try await e.backup()
        try await db.run("UPDATE messages SET text='final'"); #expect(await BackupEngine(sources: ["t3": u], destination: f.destination).status().health != .ok); _ = try await e.backup()
        let out = try await e.restore("t3", to: f.base.appending(path: "out")); let now = try String(contentsOf: out, encoding: .utf8)
        #expect(now.contains("final") && !now.contains("draft")); #expect(try String(contentsOf: out.deletingLastPathComponent().appending(path: "earlier-versions.jsonl"), encoding: .utf8).contains("draft"))
        try await db.run("DELETE FROM messages"); try await db.run("INSERT INTO messages VALUES('b','y','other')"); _ = try await e.backup()
        #expect(try await f.restore(fresh(f, "t3", u), id: "t3/y").contains("other")); #expect(try await f.restore(e, id: "t3/x").contains("final"))
    }
    // 7
    @Test func anUnfinishedExportIsNotCalledARestore() async throws {
        let f = try Fixture(); defer { f.clean() }; let u = f.source.appending(path: "statev2.sqlite"), db = try Database(path: u.path)
        try await db.run("CREATE TABLE messages(id TEXT, text)"); for i in 1...256 { try await db.run("INSERT INTO messages VALUES('\(i)','line')") }; try await db.run("INSERT INTO messages VALUES('257',x'00')")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination), r = try await e.backup(); #expect(r.health != .ok && r.sources.first?.saved == 256 && r.sources.first?.found == 257, "\(r)")
        for x in [e, fresh(f, "t3", u)] {
            await #expect(throws: Failure.self) { _ = try await f.restore(x, id: "t3") }
            #expect(try await f.restore(x, id: "incomplete:t3").split(separator: "\n").count == 256)
        }
        try await db.run("UPDATE messages SET text='line' WHERE id='257'"); #expect(try await e.backup().health == .ok)
        #expect(try await f.restore(fresh(f, "t3", u), id: "t3").split(separator: "\n").count == 257)
    }
    @Test func aLostListIsNeverAnsweredWithAnOlderChat() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine
        try f.write("A"); _ = try await e.backup(); try f.write("AB"); _ = try await e.backup(); let first = try f.entries()[0].version.uuidString
        try fm.removeItem(at: lists(f)[1]); let other = fresh(f)
        await #expect(throws: Failure.self) { _ = try await f.restore(other) }; #expect(try await f.restore(other, id: first) == "A")
        #expect(try await other.backup().sources.first?.error?.contains("list") == true); #expect(try await f.restore(other) == "AB"); #expect(try await other.backup().health == .ok)
    }
    // 8
    @Test func messagesAreReadAsTheyWereAtOneMoment() async throws {
        let f = try Fixture(); defer { f.clean() }; let u = f.source.appending(path: "statev2.sqlite"), db = try Database(path: u.path)
        try await db.run("CREATE TABLE messages(id TEXT, text TEXT)"); try await db.run("WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<300) INSERT INTO messages SELECT n,'line' FROM s")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination), path = u.path
        let r = try await e.backup { p in if p.contains("256") { let d = try! Database(path: path); let g = DispatchSemaphore(value: 0); Task.detached { _ = try? await d.run("DELETE FROM messages WHERE rowid=280"); g.signal() }; g.wait() } }
        #expect(r.sources.first?.saved == 300 && r.sources.first?.found == 300); #expect(try await f.restore(e, id: "t3").split(separator: "\n").count == 300)
    }
    // 9
    @Test func aFailedRestoreOrALostPieceEndsVerified() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine; try f.write("abc"); _ = try await e.backup(); #expect(await e.status().health == .ok)
        try spoil(#require(try pieces(f).first), "xyz"); await #expect(throws: Failure.self) { _ = try await f.restore(e) }
        for x in [e, f.engine] { let s = await x.status(); #expect(s.health != .ok && s.sources.first?.saved == 0, "\(s)") }
        _ = try await e.backup(); #expect(try await e.backup().health == .ok); #expect(await e.status().health == .ok)
        for p in try pieces(f) { try fm.removeItem(at: p) }; let s = await f.engine.status(); #expect(s.health != .ok && s.sources.first?.saved == 0)
    }
    // 11
    @Test func aFolderSwappedMidwayGetsNothing() async throws {
        let f = try Fixture(); defer { f.clean() }; for i in 0..<150 { try f.write("chat \(i)", to: f.source.appending(path: "c\(i).jsonl")) }
        let at = f.destination.appending(path: "chats"), away = f.destination.appending(path: "away")
        let r = try await f.engine.backup { p in if p.contains("checked 100") { rename(at.path, away.path); mkdir(at.path, 0o700) } }
        #expect(r.health != .ok && r.sources.first?.verifiedTo == nil, "\(r)"); #expect(try fm.contentsOfDirectory(atPath: at.path).isEmpty)
    }
    // 12
    @Test func aBrokenConversationDatabaseIsNotVerified() async throws {
        let f = try Fixture(); defer { f.clean() }; let u = f.source.appending(path: "chat.db")
        do { let db = try Database(path: u.path); try await db.run("PRAGMA journal_mode=DELETE"); try await db.run("CREATE TABLE messages(id INTEGER, t TEXT)"); try await db.run("INSERT INTO messages VALUES(1,'hello')") }
        let e = BackupEngine(sources: ["antigravity": f.source], destination: f.destination); #expect(try await e.backup().health == .ok); let good = try f.entries("antigravity")[0].version.uuidString
        let page: Int = try await { let db = try Database(path: u.path); return Int(try await db.run("SELECT rootpage AS p FROM sqlite_schema WHERE name='messages'")[0]["p"]!.int!) }()
        let h = try FileHandle(forUpdating: u); let size = Int(try fm.attributesOfItem(atPath: u.path)[.size] as! Int64), pages = 4096; #expect(size >= page * pages); try h.seek(toOffset: UInt64((page - 1) * pages)); try h.write(contentsOf: Data([0])); try h.close()
        let r = try await e.backup(); #expect(r.health != .ok && r.sources.first?.saved == 0, "\(r)"); #expect(try f.entries("antigravity").count == 1); _ = try await e.restore(good, to: f.base.appending(path: "old"))
    }
    @Test func damagedPackedChatFailsBeforeItCanBeCopied() throws {
        let f = try Fixture(); defer { f.clean() }
        let url = f.base.appending(path: "broken.jsonl.zst")
        try Data([0x28,0xb5,0x2f,0xfd,0x20,5,0x29,0,0,65]).write(to: url)
        let source = try LineSource(url); defer { source.close() }
        #expect(!source.canResume)
        #expect(throws: LeftOut.self) { try source.next() }
    }
    // The space to keep free came from another Mac's label and was far too large to count in bytes.
    @Test func aSenselessMinimumIsRefusedNotFatal() throws {
        var c = Config(macID: "pro", macTitle: "Pro"); c.libraryRootID = "l"; c.roots = [.init(id: "l", title: "T", kind: .local, driveID: nil, path: "/tmp")]
        for (n, ok) in [(-1.0, false), (0, true), (100_000, true), (1e10, false), (.nan, false)] { c.defaultKeepFreeGB = n; let plan = try? BackupPlan(config: c, db: Database(path: ":memory:")); #expect((plan != nil) == ok) }
    }

    // tonight-copies.md
    private func messages(_ f: Fixture, _ make: String, _ rows: String...) async throws -> (URL, Database) {
        let u = f.source.appending(path: "statev2.sqlite"), db = try Database(path: u.path); try await db.run(make); for r in rows { try await db.run(r) }; return (u, db)
    }
    private let v2 = "CREATE TABLE orchestration_v2_projection_messages(message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, role TEXT, created_at TEXT, payload_json TEXT NOT NULL, search_text TEXT)"
    @Test func theTextOfTheNewerT3ComesFromInsideTheMessage() async throws {
        let f = try Fixture(); defer { f.clean() }
        let (u, db) = try await messages(f, v2, #"INSERT INTO orchestration_v2_projection_messages VALUES('a','x','user','2026-01-01T00:00:00Z','{"text":"hello","unrelated":"marker"}',NULL)"#,
                                         #"INSERT INTO orchestration_v2_projection_messages VALUES('b','x','assistant','2026-01-01T00:00:01Z','{"text":"see [1]","unrelated":"marker"}','see one')"#)
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); #expect(try await e.backup().health == .ok); var out = try await f.restore(e, id: "x"); #expect(out.contains("hello") && out.contains("see [1]") && !out.contains("marker") && !out.contains("see one"))
        try await db.run(#"UPDATE orchestration_v2_projection_messages SET payload_json='{"text":"revised"}' WHERE message_id='a'"#); #expect(try await e.backup().health == .ok); out = try await f.restore(e, id: "x"); #expect(out.contains("revised") && !out.contains("hello"))
        for bad in ["not json", #"{"other":1}"#, #"{"text":true}"#] {
            try await db.run("UPDATE orchestration_v2_projection_messages SET payload_json=? WHERE message_id='a'", [.text(bad)]); let r = try await e.backup()
            #expect(r.health != .ok && r.sources.first?.saved == 1 && r.sources.first?.found == 2, "\(r)"); await #expect(throws: Failure.self) { _ = try await f.restore(e, id: "x") }
        }
        #expect(try await f.restore(e, id: "incomplete:x").contains("see [1]"))
    }
    /// What an earlier version saved without its text is no proof of anything once T3 no longer has it.
    @Test func aMessageSavedWithoutItsTextIsNotWhole() async throws {
        let f = try Fixture(); defer { f.clean() }; try fm.createDirectory(at: f.destination.appending(path: "t3"), withIntermediateDirectories: true)
        let line = Data(#"{"backup_rowid":1,"message_id":"a","search_text":null,"table":"orchestration_v2_projection_messages","thread_id":"x"}"#.utf8 + [10]), db = try Database(path: ":memory:")
        var m = try await Manifest(folder: f.destination.appending(path: "t3"), db: db, create: true)
        try await m.add(Entry(version: UUID(), key: "messages", path: "messages.jsonl", stamp: nil, parts: [Part.save(line, in: m.folder)], bytes: Int64(line.count), hash: digest(line), bookmark: 1, count: 1, shrank: false)); _ = try await m.finish(complete: true)
        await #expect(throws: Failure.self) { _ = try await f.restore(fresh(f, "t3"), id: "x") }; #expect(try await f.restore(fresh(f, "t3"), id: "incomplete:x").contains("message_id"))
    }
    @Test func aMissingMiddleListIsNeverCalledWhole() async throws {
        let f = try Fixture(); defer { f.clean() }
        let (u, _) = try await messages(f, "CREATE TABLE messages(id TEXT, thread_id TEXT, text TEXT)", "WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<600) INSERT INTO messages SELECT n, CASE WHEN n BETWEEN 257 AND 512 THEN 'mid' ELSE 'x' END, 'line' FROM s")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); #expect(try await e.backup().sources.first?.saved == 600); #expect(try lists(f, "t3").count == 3); try fm.removeItem(at: lists(f, "t3")[1])
        for x in [e, fresh(f, "t3", u)] {
            await #expect(throws: Failure.self) { _ = try await f.restore(x, id: "t3") }
            // Its own list is gone. That is not the same as "there is no such thread".
            await #expect { _ = try await f.restore(x, id: "mid") } throws: { ($0 as? Failure)?.code == .failed }
        }
        #expect(try await f.restore(fresh(f, "t3", u), id: "incomplete:t3").split(separator: "\n").count == 344)
        _ = try await e.backup(); for x in [e, fresh(f, "t3", u)] { #expect(try await f.restore(x, id: "t3").split(separator: "\n").count == 600) }
        // A piece from the middle that cannot be read, found only while restoring.
        try spoil(#require(try pieces(f, "t3").first), "xyz"); await #expect(throws: Failure.self) { _ = try await f.restore(fresh(f, "t3", u), id: "t3") }
    }
    @Test func aLaterRunThatFailedEndsWhatTheEarlierOneSaid() async throws {
        let f = try Fixture(); defer { f.clean() }
        let (u, db) = try await messages(f, "CREATE TABLE messages(id TEXT, text)", "WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<256) INSERT INTO messages SELECT n,'line' FROM s")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); #expect(try await e.backup().health == .ok); try await db.run("INSERT INTO messages VALUES('257',x'00')"); #expect(try await e.backup().health != .ok)
        for x in [e, fresh(f, "t3", u)] { await #expect(throws: Failure.self) { _ = try await f.restore(x, id: "t3") }; #expect(try await f.restore(x, id: "incomplete:t3").split(separator: "\n").count == 256) }
        try await db.run("UPDATE messages SET text='line' WHERE id='257'"); #expect(try await e.backup().health == .ok); #expect(try await f.restore(fresh(f, "t3", u), id: "t3").split(separator: "\n").count == 257)
    }
    @Test func aThreadWhoseNameLooksLikeARequestIsItself() async throws {
        let f = try Fixture(); defer { f.clean() }; let (u, _) = try await messages(f, "CREATE TABLE messages(id TEXT, thread_id TEXT, text TEXT)", "INSERT INTO messages VALUES('1','x','short'),('2','x-incomplete','other')")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); _ = try await e.backup(); #expect(try await f.restore(e, id: "x-incomplete").contains("other")); #expect(try await !f.restore(e, id: "x").contains("other"))
    }
    /// The list on the drive is damaged with its length and date as they were. This Mac's own copy of it must not hide that.
    @Test func aDamagedListWithTheSameDateIsRepaired() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine; try f.write("abc"); _ = try await e.backup(); let u = try lists(f)[0]; var d = try Data(contentsOf: u); d[d.count / 2] ^= 1
        let at = try fm.attributesOfItem(atPath: u.path)[.modificationDate]!; try d.write(to: u); try fm.setAttributes([.modificationDate: at], ofItemAtPath: u.path)
        await #expect(throws: Failure.self) { _ = try await f.restore(fresh(f)) }; #expect(try await e.backup().health != .ok); #expect(try await f.restore(fresh(f)) == "abc"); #expect(try await e.backup().health == .ok)
    }
    /// "Verified" is when the piece that was read back longest ago was read, not when the last backup ran.
    @Test func theDateOfTheCheckIsThatOfTheOldestPiece() async throws {
        let f = try Fixture(); defer { f.clean() }; for i in 0..<5 { try f.write("\(i)", to: f.source.appending(path: "\(i).jsonl")) }; let db = try Database(path: ":memory:"), dir = f.destination.appending(path: "chats")
        _ = try await f.engine.backup(); var m = try await Manifest(folder: dir, db: db, create: true); #expect(m.provedTo == nil); try await m.recheck(); #expect(try #require(m.provedTo).timeIntervalSinceNow > -60)
        try await db.run("UPDATE backup_proved SET at=1000 WHERE name=(SELECT max(name) FROM backup_proved)"); m = try await Manifest(folder: dir, db: db, create: true); try await m.recheck(bytes: 0, count: 0); #expect(m.provedTo?.timeIntervalSince1970 == 1000)
        try await m.recheck(); #expect(try #require(m.provedTo).timeIntervalSinceNow > -60)
    }
    @Test func notesOfTheOwnersBesideTheListsAreLeftAlone() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine; try f.write("abc"); _ = try await e.backup(); let first = try f.entries()[0].version.uuidString, dir = f.destination.appending(path: "chats"), names = ["1-notes.manifest", "999999999999-bad.manifest", "notes.run"]
        for n in names { try f.write("mine", to: dir.appending(path: n)) }; try f.write("abcd"); #expect(try await e.backup().health == .ok)
        for n in names { #expect(try String(contentsOf: dir.appending(path: n), encoding: .utf8) == "mine") }; #expect(try await f.restore(fresh(f)) == "abcd")
        // Shaped just like ours and with a number near the end: no list of a trillion numbers is made.
        try f.write("mine", to: dir.appending(path: "999999999998-" + String(repeating: "a", count: 64) + ".manifest")); #expect(try await f.restore(fresh(f), id: first) == "abc")
    }
    @Test func gapsAreKeptAsRanges() throws {
        #expect(Manifest.gaps(in: [3, 1, 7], through: 9) == [2...2, 4...6, 8...9]); #expect(Manifest.gaps(in: [], through: 0).isEmpty); #expect(Manifest.gaps(in: [999_999_999_999], through: 999_999_999_999) == [1...999_999_999_998])
        #expect(throws: ArchiveError.self) { _ = try Manifest.name(1_000_000_000_000, "a", ".run") }; #expect(try Manifest.name(12, "a", ".run") == "000000000012-a.run")
    }
    private func plan(_ f: Fixture, _ mac: String, _ home: URL, writer: String = thisWriter) throws -> BackupPlan {
        var c = Config(macID: mac, macTitle: mac); c.libraryRootID = "l"; c.defaultKeepFreeGB = 0; c.roots = [.init(id: "l", title: "T", kind: .local, driveID: nil, path: f.base.path)]
        return try BackupPlan(config: c, db: Database(path: ":memory:"), sourceHome: home, writer: writer)
    }
    /// The folder is swapped for another Mac's between two sources.
    @Test func aFolderSwappedBetweenSourcesGetsNothing() async throws {
        let f = try Fixture(); defer { f.clean() }; for p in [".codex/sessions/a.jsonl", ".claude/projects/b.jsonl"] { let u = f.source.appending(path: p); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try f.write("mine", to: u) }
        let p = try plan(f, "pro", f.source), dir = p.destination, theirs = f.base.appending(path: "theirs"); try fm.createDirectory(at: theirs, withIntermediateDirectories: false); try f.write("another", to: theirs.appending(path: ".written-by"))
        let r = try? await p.run { s in if s.contains("archive verified") { try? FileManager.default.moveItem(at: dir, to: f.base.appending(path: "aside")); try? FileManager.default.moveItem(at: theirs, to: dir) } }
        #expect(r?.health != .ok); #expect(try fm.contentsOfDirectory(atPath: dir.path) == [".written-by"])
    }
    @Test func copiesNobodyHasMarkedAreLeftAlone() async throws {
        let f = try Fixture(); defer { f.clean() }; let old = f.destination.appending(path: "pro/claude-projects"); try fm.createDirectory(at: old, withIntermediateDirectories: true); try f.write("older", to: old.appending(path: "x"))
        let u = f.source.appending(path: ".claude/projects"); try fm.createDirectory(at: u, withIntermediateDirectories: true); try f.write("a", to: u.appending(path: "a.jsonl")); let p = try plan(f, "pro", f.source); #expect(p.destination.lastPathComponent != "pro")
        #expect(try await p.run { _ in }.health == .ok); #expect(try fm.contentsOfDirectory(atPath: old.path) == ["x"] && !fm.fileExists(atPath: f.destination.appending(path: "pro/.written-by").path))
        #expect(try plan(f, "pro", f.source).destination == p.destination); await #expect(throws: ArchiveError.self) { _ = try await BackupPlan(sources: p.sources, destination: f.base.appending(path: "n"), local: nil, writer: "").run { _ in } }
    }
    /// This Mac's own folder cannot be read just now. The shorter chat another Mac has under that name is not an answer.
    @Test func anotherMacsCopyNeverStandsInForOneThatCannotBeRead() async throws {
        let f = try Fixture(); defer { f.clean() }; for (mac, text) in [("pro", "AB"), ("air", "A"), ("mini", "C")] {
            let u = f.base.appending(path: "home-\(mac)/.claude/projects"); try fm.createDirectory(at: u, withIntermediateDirectories: true); try f.write(text, to: u.appending(path: "a.jsonl")); if mac != "pro" { try f.write(text, to: u.appending(path: "b.jsonl")) }
            _ = try await plan(f, mac, f.base.appending(path: "home-\(mac)"), writer: mac).run { _ in }
        }
        let p = try plan(f, "pro", f.base.appending(path: "home-pro"), writer: "pro"), own = p.destination; func get(_ id: String, _ mac: String? = nil) async throws -> String { try String(contentsOf: await p.restore(id, to: f.base.appending(path: UUID().uuidString), mac: mac), encoding: .utf8) }
        #expect(try await get("a") == "AB"); #expect(try await get("a", "air") == "A"); chmod(own.path, 0); await #expect(throws: (any Error).self) { _ = try await get("a") }; chmod(own.path, 0o700); #expect(try await get("a") == "AB")
        // What only other Macs have is not looked for, not even with the name of that Mac's folder in front.
        for id in ["b", "mini/b", "air/b"] { await #expect(throws: Failure.self, "\(id)") { _ = try await get(id) } }; #expect(try await get("b", "mini") == "C"); #expect(try await get("mini/b", "mini") == "C")
        for bad in ["../pro", "/", "", "..", "nobody"] { await #expect(throws: (any Error).self, "\(bad)") { _ = try await get("a", bad) } }
    }
    @Test func messagesKeepTheirOrderAndTheirOwnNames() async throws {
        let f = try Fixture(); defer { f.clean() }; let (u, db) = try await messages(f, "CREATE TABLE messages(message_id TEXT, thread_id TEXT, text TEXT)", "INSERT INTO messages VALUES('a','q','question'),('b','q','answer'),(NULL,'x','first'),(NULL,'y','second')")
        let e = BackupEngine(sources: ["t3": u], destination: f.destination); _ = try await e.backup(); try await db.run("UPDATE messages SET text='edited' WHERE message_id='a'"); _ = try await e.backup()
        let q = try await f.restore(e, id: "q").split(separator: "\n"); #expect(q.count == 2 && q[0].contains("edited") && q[1].contains("answer")); let all = try await f.restore(e, id: "t3"); #expect(all.contains("first") && all.contains("second") && all.split(separator: "\n").count == 4)
    }
    @Test func everyFolderWithChatsIsInTheBackup() async throws {
        let f = try Fixture(); defer { f.clean() }; let log = "brain/one/.system_generated/logs/transcript.jsonl"; var all: [String] = []
        for p in [".gemini/antigravity/" + log, ".gemini/antigravity-cli/" + log, ".gemini/antigravity-ide/" + log, ".codex/sessions/x.jsonl", ".codex/archived_sessions/x.jsonl", ".codex-work/sessions/x.jsonl", ".claude/projects/p/a.jsonl", ".claude-work/projects/p/a.jsonl"] {
            let u = f.source.appending(path: p); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try f.write(p, to: u); all.append(p)
        }
        try f.write("page", to: f.source.appending(path: ".gemini/antigravity/brain/one/page.html")); let p = try plan(f, "pro", f.source), r = try await p.run { _ in }; #expect(r.health == .ok && r.sources.reduce(0) { $0 + $1.found } == all.count, "\(r)")
        for (id, text) in [("antigravity-transcripts/antigravity-cli/one/.system_generated/logs/transcript.jsonl", all[1]), ("codex-sessions/x.jsonl", all[3]), ("codex-sessions/archived_sessions/x.jsonl", all[4])] { #expect(try String(contentsOf: await p.restore(id, to: f.base.appending(path: UUID().uuidString)), encoding: .utf8) == text) }
        // The installed version named an added folder by its path in small letters. That name stays with it, and no two folders share one.
        func added(_ e: [(path: String, names: FolderNames)]) -> [String] { Source.standard(home: f.source, extra: e).map(\.id).filter { $0.hasPrefix("claude-projects") } }
        let work = f.source.appending(path: ".claude-work").path, own = "claude-projects-" + Text.shortHash(work), two = added(Config(macID: "a", macTitle: "A").folders(as: ["/A/work", "/a/work"]))
        #expect(Set(two).count == two.count && two.contains("claude-projects-" + Text.shortHash("/A/work"))); #expect(added([]) == ["claude-projects", own] && added(Config(macID: "a", macTitle: "A").folders(as: [work])) == added([]))
    }
    @Test func theSpaceToKeepFreeIsAskedBeforeEveryPiece() async throws {
        let f = try Fixture(); defer { f.clean() }; try directory(f.destination, create: true); let home = try OpenFolder(f.destination), full = try OpenFolder("chats", in: home, create: true, floor: .max)
        #expect(throws: ArchiveError.full) { _ = try Part.save(Data("abc".utf8), in: full) }; #expect(try fm.contentsOfDirectory(atPath: full.url.path).isEmpty)
    }

    // tonight-upgrade.md 1
    /// Two Macs with one copied Mac ID, and an archive of an earlier version, which knows no marks. Whichever comes first, it is left alone.
    @Test(arguments: ["B first", "A first", "both"]) func aCopiedMacIDNeverClaimsAnOldArchive(_ order: String) async throws {
        let f = try Fixture(); defer { f.clean() }; try directory(f.destination, create: true); let old = f.destination.appending(path: "pro"); func at(_ w: String) -> URL { f.base.appending(path: "home-\(w)") }
        for (w, t) in [("aaaa", "A"), ("bbbb", "BB")] { let u = at(w).appending(path: ".codex/sessions"); try fm.createDirectory(at: u, withIntermediateDirectories: true); try f.write(t, to: u.appending(path: "one.jsonl")) }
        #expect(try await BackupPlan(sources: [.init(id: "codex-sessions", title: "Codex", kind: .codex, roots: [at("aaaa").appending(path: ".codex/sessions")])], destination: old, local: f.base.appending(path: "old.sqlite")).run { _ in }.health == .ok)
        try fm.removeItem(at: old.appending(path: ".written-by")); try f.write("AAA", to: at("aaaa").appending(path: ".codex/sessions/one.jsonl"))
        func all() throws -> [String: Data] { var o: [String: Data] = [:]; for case let u as URL in try #require(fm.enumerator(at: old, includingPropertiesForKeys: nil)) where !u.hasDirectoryPath { o[u.path] = try Data(contentsOf: u) }; return o }
        let before = try all(), a = try plan(f, "pro", at("aaaa"), writer: "aaaa"), b = try plan(f, "pro", at("bbbb"), writer: "bbbb"); #expect(Set([old, a.destination, b.destination]).count == 3)
        if order == "both" { async let x = a.run { _ in }, y = b.run { _ in }; let (p, q) = try await (x, y); #expect(p.health == .ok && q.health == .ok) } else { for p in order == "A first" ? [a, b] : [b, a] { let r = try await p.run { _ in }; #expect(r.health == .ok) } }
        #expect(try all() == before)
        func get(_ p: BackupPlan, _ id: String, _ mac: String? = nil) async throws -> String { try String(contentsOf: await p.restore(id, to: f.base.appending(path: UUID().uuidString), mac: mac), encoding: .utf8) }
        for p in [a, b] { #expect(try await get(p, "one", "pro-aaaa") == "AAA"); #expect(try await get(p, "one", "pro-bbbb") == "BB"); #expect(try await get(p, "one", "pro") == "A") }
        #expect(try await get(a, "one") == "AAA"); #expect(try await get(b, "one") == "BB")
        // What this Mac does not have is never answered with another Mac's words.
        try f.write("only B", to: at("bbbb").appending(path: ".codex/sessions/two.jsonl")); _ = try await b.run { _ in }
        await #expect { _ = try await get(a, "two") } throws: { ($0 as? Failure)?.code == .notFound }; #expect(try await get(a, "two", "pro-bbbb") == "only B")
    }
    /// An earlier version begins to write between the choice of the folder and the claim.
    @Test func aFolderSomebodyBeganToUseIsNotClaimed() async throws {
        let f = try Fixture(); defer { f.clean() }; let p = try plan(f, "pro", f.source); #expect(p.destination.lastPathComponent == "pro"); try fm.createDirectory(at: p.destination.appending(path: "chats"), withIntermediateDirectories: true)
        await #expect(throws: ArchiveError.taken) { _ = try await p.run { _ in } }; #expect(absent(p.destination.appending(path: ".written-by")))
    }
    // tonight-upgrade.md 10
    @Test(arguments: ["no notes", "empty notes", "cut", "changed"]) func onlyWhatWasReadCountsAsChecked(_ how: String) async throws {
        let f = try Fixture(); defer { f.clean() }; let db = try Database(path: ":memory:"); func now() throws -> BackupPlan { var c = Config(macID: "pro", macTitle: "Pro"); c.libraryRootID = "l"; c.defaultKeepFreeGB = 0; c.roots = [.init(id: "l", title: "T", kind: .local, driveID: nil, path: f.base.path)]; return try BackupPlan(config: c, db: db, sourceHome: f.source) }
        let u = f.source.appending(path: ".claude/projects/a.jsonl"); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try f.write("words", to: u); let p = try now(), was = try await p.run { _ in }; #expect(was.health == .ok)
        #expect(await p.inspect(was, db: db).sources.first { $0.id == "claude-projects" }?.saved == 1)
        let part = try #require(try fm.contentsOfDirectory(at: p.destination.appending(path: "claude-projects"), includingPropertiesForKeys: nil).first { ["raw", "lzfse"].contains($0.pathExtension) }), good = try Data(contentsOf: part)
        switch how { case "no notes": try await db.run("DROP TABLE backup_seen"); try Data().write(to: part)
            case "empty notes": try await db.run("DELETE FROM backup_seen"); try Data().write(to: part)
            case "cut": try Data().write(to: part)
            default: try Data(good.reversed()).write(to: part); try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-9000)], ofItemAtPath: part.path) }
        let s = await p.inspect(was, db: db); #expect(s.sources.first { $0.id == "claude-projects" }?.saved == 0 && s.health != .ok, "\(s)")
        _ = try await p.run { _ in }; let end = try await p.run { _ in }; #expect(end.health == .ok); #expect(await p.inspect(end, db: db).sources.first { $0.id == "claude-projects" }?.saved == 1)
        #expect(try String(contentsOf: await plan(f, "pro", f.source).restore("a", to: f.base.appending(path: "out")), encoding: .utf8) == "words")
    }
    // tonight-upgrade.md 13
    @Test func aListWithANumberFarAheadIsDamage() async throws {
        let f = try Fixture(); defer { f.clean() }; let e = f.engine; try f.write("abc"); _ = try await e.backup(); let u = try lists(f)[0], to = u.deletingLastPathComponent().appending(path: "9" + u.lastPathComponent.dropFirst()); try fm.moveItem(at: u, to: to)
        let version = try f.entries()[0].version.uuidString; #expect(try await f.restore(fresh(f), id: version) == "abc"); try f.write("abcd"); let r = try await fresh(f).backup(); #expect(r.health != .ok, "\(r)")
        let names = try lists(f).map(\.lastPathComponent); #expect(!names.isEmpty && names.allSatisfy { $0.hasPrefix("00000000000") }, "\(names)"); #expect(try await f.restore(fresh(f)) == "abcd")
    }
    // late-history.md 17
    @Test func aRestoreNeverLandsAmongTheWorkingChats() async throws {
        let f = try Fixture(); defer { f.clean() }; try f.write("abc"); let e = f.engine; _ = try await e.backup(); let to = f.source.appending(path: "Imported")
        await #expect(throws: Failure.self) { _ = try await e.restore("one", to: to) }; #expect(!fm.fileExists(atPath: to.path))
        try fm.createSymbolicLink(at: f.base.appending(path: "way in"), withDestinationURL: f.source); await #expect(throws: Failure.self) { _ = try await e.restore("one", to: f.base.appending(path: "way in/Imported")) }; #expect(!fm.fileExists(atPath: to.path))
    }
}
