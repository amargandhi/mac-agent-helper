import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// The same numbers for the same seed.
private struct Dice { var s: UInt64; mutating func next(_ n: Int) -> Int { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return Int((z ^ (z >> 31)) % UInt64(n)) } }

/// The walk as it was when every folder was opened each time. What it finds has to be found.
private struct WalkBefore {
    private(set) var files: [TranscriptFile] = [], failures = 0
    var found: [String] { files.map(Self.line).sorted() }
    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
    static func line(_ f: TranscriptFile) -> String { "\(f.url.path) \(f.size) \(Int64((f.modified * 1000).rounded())) \(f.packedID ?? "-")" }
    init(_ roots: [UsageRoot]) {
        final class Fails: @unchecked Sendable { var n = 0 }; var seen: Set<URL> = []; let fails = Fails()
        for (root, real) in roots.filter({ Clean.canRead($0.url) }).map({ ($0, $0.url.resolvingSymlinksInPath()) }).filter({ seen.insert($0.1).inserted }) {
            guard Clean.canRead(real), FileManager.default.fileExists(atPath: real.path) else { continue }
            guard let cursor = FileManager.default.enumerator(at: real, includingPropertiesForKeys: Array(Self.keys), errorHandler: { _, _ in fails.n += 1; return true }) else { fails.n += 1; continue }
            while let url = cursor.nextObject() as? URL {
                guard let v = try? url.resourceValues(forKeys: Self.keys) else { fails.n += 1; continue }; let name = url.lastPathComponent
                if UsageRoot.isAudit(name) { continue }
                if root.cowork, !root.allows(url.pathComponents.suffix(cursor.level).joined(separator: "/"), directory: v.isDirectory == true) { if v.isDirectory == true { cursor.skipDescendants() }; continue }
                if v.isDirectory == true { if v.isSymbolicLink == true || name == "chunks" || !Clean.mayOpen(name) { cursor.skipDescendants() }; continue }
                guard v.isRegularFile == true, v.isSymbolicLink != true, name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"), let size = v.fileSize, let date = v.contentModificationDate else { continue }
                if name == "transcript.jsonl", TranscriptDiscovery.hasFull(url.deletingLastPathComponent().path) { continue }
                let named = URL(fileURLWithPath: ([root.url.path] + url.pathComponents.suffix(cursor.level)).joined(separator: "/"))
                if name.hasSuffix(".zst") { var s = stat(); guard lstat(url.path, &s) == 0 else { fails.n += 1; continue }; files.append(TranscriptFile(named.path, s)) }
                else { files.append(.init(url: named, size: Int64(size), modified: date.timeIntervalSince1970)) }
            }
        }
        failures = fails.n
    }
}

/// The hourly pass over all chats: it finds what the walk before found, and asks the database only about what may have changed.
@Suite(.serialized) struct HistoryTurnsWalkTests {
    private func walked(_ roots: [UsageRoot], _ work: FolderWork) async -> (found: [String], failures: Int, opened: Int) {
        let d = TranscriptDiscovery(roots, work); var none = SettledChats(), out: [String] = []
        while !d.done { out += await d.next(&none, until: .infinity).map { WalkBefore.line($0.file) } }
        return (out.sorted(), d.failures, d.opened)
    }
    /// What the count does before the pass, as if the folders had been still for ten seconds.
    private func counted(_ roots: [UsageRoot], _ work: FolderWork) async { for r in roots { let l: ChatLook? = await work.ask(r.url.path, within: 30) { ChatWalk.look(r, now: Date().timeIntervalSince1970 + 10) }; _ = l } }

    @Test(arguments: 1...24) func theLookFindsWhatTheWalkBeforeFound(seed: Int) async throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.appending(path: "walk-" + UUID().uuidString); var d = Dice(s: UInt64(seed)), closed: [String] = []
        defer { for c in closed { chmod(c, 0o700) }; try? fm.removeItem(at: base) }
        let claude = base.appending(path: ".claude/projects"), codex = base.appending(path: ".codex/sessions"), cowork = URL(fileURLWithPath: base.path + UsageRoot.coworkPath), second = base.appending(path: "second"), links = seed % 3 == 0, unread = seed % 4 == 0
        let dirs = ["park", "chunks", "my-token-app", "2026", "caf\u{e9}", "\u{304c}", ".hidden", "logs", "deep", "agent"], files = ["a.jsonl", "b.jsonl.zst", "notes.txt", "audit.jsonl", "token.jsonl", "\u{e9}.jsonl", ".h.jsonl", "transcript.jsonl", "transcript_full.jsonl", "c.jsonl"]
        var all: [URL] = []
        func fill(_ at: URL, _ depth: Int) throws {
            try fm.createDirectory(at: at, withIntermediateDirectories: true); all.append(at)
            for f in files where d.next(3) == 0 { let u = at.appending(path: f); try Data(repeating: 97, count: f == "transcript_full.jsonl" && d.next(2) == 0 ? 0 : 1 + d.next(50)).write(to: u); try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_780_000_000 + Double(d.next(1_000_000)) / 7)], ofItemAtPath: u.path) }
            if depth < 4 { for n in dirs where d.next(4) == 0 { try fill(at.appending(path: n), depth + 1) } }
        }
        for r in [claude, codex] { try fill(r, 0) }; try fill(cowork.appending(path: "11111111-1111-4111-8111-111111111111/22222222-2222-4222-8222-222222222222/local_1/.claude/projects/p"), 2); try fill(cowork.appending(path: "x"), 3)
        try fm.createSymbolicLink(at: second, withDestinationURL: claude)
        if links { for i in 0..<3 { try? fm.createSymbolicLink(at: all[d.next(all.count)].appending(path: "to\(i)"), withDestinationURL: all[d.next(all.count)]) }; try? fm.createSymbolicLink(at: claude.appending(path: "l.jsonl"), withDestinationURL: codex.appending(path: "a.jsonl")) }
        if unread { let c = codex.appending(path: "shut"); try fill(c, 3); chmod(c.path, 0); closed.append(c.path) }
        let roots = [UsageRoot(url: claude, folder: "claude:default"), UsageRoot(url: codex, folder: "codex:default"), UsageRoot(url: cowork, folder: ""), UsageRoot(url: second, folder: "claude:two"), UsageRoot(url: base.appending(path: "away"), folder: "claude:away")]
        #expect(roots[2].cowork); let work = FolderWork()
        func isSame(_ a: (found: [String], failures: Int, opened: Int), _ b: WalkBefore, _ when: String) {
            let more = Set(a.found).subtracting(b.found).sorted().prefix(3), less = Set(b.found).subtracting(a.found).sorted().prefix(3); if a.found != b.found || a.failures != b.failures { print("WALK seed \(seed) \(when): more \(more), less \(less), failures \(a.failures) and \(b.failures)") }
            #expect(a.found == b.found); #expect(a.failures == b.failures)
        }
        var before = WalkBefore(roots), now = await walked(roots, work); isSame(now, before, "at first"); #expect(unread == (before.failures > 0))
        await counted(roots, work); now = await walked(roots, work); isSame(now, before, "after a count"); if !unread { #expect(now.opened == 0, "every folder is as it was") }
        // Some things change after the count.
        for _ in 0..<6 {
            let at = all[d.next(all.count)]; guard fm.isWritableFile(atPath: at.path) else { continue }
            switch d.next(5) {
            case 0: try Data(repeating: 98, count: 70).write(to: at.appending(path: "new\(d.next(9)).jsonl"))
            case 1: if let f = try fm.contentsOfDirectory(atPath: at.path).filter({ $0.hasSuffix(".jsonl") }).sorted().first { try fm.removeItem(at: at.appending(path: f)) }
            case 2: if let f = try fm.contentsOfDirectory(atPath: at.path).filter({ $0.hasSuffix("sonl") }).sorted().last, let h = try? FileHandle(forWritingTo: at.appending(path: f)) { try h.seekToEnd(); try h.write(contentsOf: Data("more".utf8)); try h.close() }
            case 3: try fill(at.appending(path: "came\(d.next(9))"), 3)
            default: if at != claude, at != codex, !at.path.contains("local-agent") { try? fm.moveItem(at: at, to: at.deletingLastPathComponent().appending(path: "moved\(d.next(1000))")) }
            }
        }
        before = WalkBefore(roots); now = await walked(roots, work); isSame(now, before, "after changes")
    }

    private func say(_ word: String, _ chat: String) -> String { #"{"type":"user","uuid":"u-\#(word)","sessionId":"\#(chat)","turnOrigin":"human","timestamp":"2026-05-01T10:00:00Z","message":{"role":"user","content":"Count the \#(word) lantern"}}"# + "\n" }
    /// The rows of all chats are as their files are, and nothing waits. The two ways to ask for a time differ in the last bit, so times are not compared as rounded numbers.
    private func isRead(_ m: UsageMac, _ roots: [UsageRoot]) async throws -> Bool {
        let rows = Dictionary(uniqueKeysWithValues: try await m.context.db.run("SELECT path,size,modified FROM history_files WHERE complete=1 AND state IS NOT NULL").map { ($0["path"]!.string!, (size: $0["size"]!.int!, at: $0["modified"]!.double!)) })
        return WalkBefore(roots).files.allSatisfy { f in rows[f.url.path].map { $0.size == f.size && abs($0.at - f.modified) < 0.001 } ?? false }
    }
    @Test func onlyWhatMayHaveChangedIsAskedFor() async throws {
        let m = try await UsageMac(), db = m.context.db, work = FolderWork(), one = HistoryIndexer(db: db, folders: work), roots = [UsageRoot(url: m.chats, folder: "claude:default")], old = Date(timeIntervalSince1970: 1_780_000_000)
        try await m.engine.prepare(); for i in 0..<300 { try m.write([say("first\(i)q", "c\(i)").trimmingCharacters(in: .newlines)], "f\(i % 20)/c\(i).jsonl"); try m.date("f\(i % 20)/c\(i).jsonl", old) }
        func pass(_ i: HistoryIndexer) async throws -> Int { await counted(roots, work); #expect(await i.scan(roots, until: .infinity, rest: 0).done); #expect(try await isRead(m, roots)); let w = await i.walk; #expect(w.opened == 0); return w.compared }
        func has(_ word: String) async throws -> Bool { try await !db.run("SELECT 1 x FROM history_fts WHERE history_fts MATCH ?", [.text(word)]).isEmpty }
        #expect(try await pass(one) == 300); #expect(try await pass(one) == 300, "just read"); #expect(try await pass(one) == 0); #expect(try await pass(one) == 0)
        try m.append(say("zebra", "c7"), "f7/c7.jsonl"); #expect(try await pass(one) == 1); #expect(try await has("zebra")); #expect(try await pass(one) == 1); #expect(try await pass(one) == 0)
        // A rule for reading was raised, or a chat was set back for another reason.
        try await db.run("UPDATE history_files SET complete=0,state=NULL WHERE path LIKE '%/c9.jsonl'"); #expect(try await pass(one) == 1); #expect(try await pass(one) == 1); #expect(try await pass(one) == 0)
        // The one for new lines reads a chat that is then put back as it was, with its date.
        let f = m.chats.appending(path: "f3/c3.jsonl"), was = try Data(contentsOf: f), quick = HistoryIndexer(db: db); try m.append(say("violet", "c3"), "f3/c3.jsonl"); var s = stat(); _ = lstat(f.path, &s)
        _ = await quick.read([TranscriptFile(f.path, s)], until: .infinity, rest: 0); #expect(try await has("violet")); try was.write(to: f); try m.date("f3/c3.jsonl", old)
        #expect(try await pass(one) >= 1); #expect(try await !has("violet"), "it is not in the chat any more"); _ = try await pass(one); #expect(try await pass(one) == 0)
        // Something was cleared or brought back.
        try await db.set("records.change", "again"); #expect(try await pass(one) == 300); #expect(try await pass(one) == 0)
        // One goes and comes back while its row was taken away.
        let kept = try Data(contentsOf: f); try FileManager.default.removeItem(at: f); try await db.run("DELETE FROM history_files WHERE path=?", [.text(f.path)]); try kept.write(to: f); try m.date("f3/c3.jsonl", old); #expect(try await pass(one) >= 1)
        // The helper was off while a chat went on and another one came.
        try m.append(say("copper", "c11"), "f11/c11.jsonl"); try m.write([say("amber", "n1").trimmingCharacters(in: .newlines)], "f2/n1.jsonl")
        let two = HistoryIndexer(db: db, folders: FolderWork()); #expect(await two.scan(roots, until: .infinity, rest: 0).done); #expect(try await has("copper")); #expect(try await has("amber")); #expect(try await isRead(m, roots))
    }
    /// An hour in which nothing was written, with 3,000 chats in 500 folders: the pass as it is, and the same steps as they were before, one after the other in one database.
    @Test func whatAPassWithNothingNewCosts() async throws {
        let m = try await UsageMac(), db = m.context.db, work = FolderWork(), one = HistoryIndexer(db: db, folders: work), roots = [UsageRoot(url: m.chats, folder: "claude:default")]
        try await m.engine.prepare(); for i in 0..<3000 { try m.write([say("first\(i)q", "c\(i)").trimmingCharacters(in: .newlines)], "p\(i % 50)/f\(i % 500)/c\(i).jsonl") }
        for _ in 0..<2 { await counted(roots, work); #expect(await one.scan(roots, until: .infinity, rest: 0).done) }
        var before: [Double] = [], now: [Double] = []
        for _ in 0..<5 {
            var a = ProcessInfo.processInfo.systemUptime; await counted(roots, work); let look = ProcessInfo.processInfo.systemUptime - a
            a = ProcessInfo.processInfo.systemUptime; #expect(await one.scan(roots, until: .infinity, rest: 0).done); now.append(ProcessInfo.processInfo.systemUptime - a); #expect(look > 0)
            let w = await one.walk; #expect(w.opened == 0 && w.compared == 0)
            a = ProcessInfo.processInfo.systemUptime; try await HistoryStore.prepare(db); try await TranscriptDiscovery.start(db); let files = WalkBefore(roots).files
            for s in stride(from: 0, to: files.count, by: 128) { try await TranscriptDiscovery.enqueue(Array(files[s..<min(s + 128, files.count)]), long: 32 << 20, last: s + 128 >= files.count, in: db) }
            _ = try await db.run("SELECT count(*) n FROM history_files WHERE CAST(state AS TEXT) LIKE '%\"deep\":%' OR CAST(state AS TEXT) LIKE '%\"long\":%'")
            _ = try await db.run("SELECT count(*) n FROM history_files f JOIN history_runs r ON r.path=f.path WHERE f.complete=1 AND f.state IS NULL AND EXISTS (SELECT 1 FROM history_messages m WHERE m.run=r.id AND NOT EXISTS (SELECT 1 FROM history_fts_docsize z WHERE z.id=m.seq))")
            before.append(ProcessInfo.processInfo.systemUptime - a); #expect(files.count == 3000)
        }
        before.sort(); now.sort(); print(String(format: "PASS of 3000 chats in 500 folders, nothing new, 5 runs: before least %.3f s, middle %.3f s; now least %.3f s, middle %.3f s", before[0], before[2], now[0], now[2]))
        #expect(now[0] * 3 < before[0])
    }

    /// Whoever stops the pass in the middle loses no chat: the next one goes on.
    @Test func aPassThatIsStoppedGoesOn() async throws {
        let m = try await UsageMac(), roots = [UsageRoot(url: m.chats, folder: "claude:default")], one = HistoryIndexer(db: m.context.db)
        try await m.engine.prepare(); for i in 0..<400 { try m.write([say("first\(i)q", "c\(i)").trimmingCharacters(in: .newlines)], "f\(i % 20)/c\(i).jsonl") }
        var d = Dice(s: 5), done = false, n = 0
        while !done, n < 400 { n += 1; let t = Task { await one.scan(roots, until: .infinity, rest: 0).done }; try? await Task.sleep(for: .microseconds(200 + d.next(30_000))); if n < 60 { t.cancel() }; done = await t.value }
        #expect(done); #expect(try await isRead(m, roots)); #expect(try await m.context.db.run("SELECT count(*) n FROM history_runs").first?["n"]?.int == 400)
    }

    /// What a pass leaves behind is said by three numbers. They are the same as when every row is gone through.
    @Test func whatWasLeftOutIsCountedAsBefore() async throws {
        let m = try await UsageMac(), db = m.context.db; try await HistoryStore.prepare(db); var rows = LeftOut(), d = Dice(s: 11)
        let states = [#"{"deep":2}"#, #"{"long":1}"#, #"{"deep":2,"long":3}"#, #"{"id":"x"}"#, nil]
        for step in 0..<80 {
            for _ in 0..<1 + d.next(6) {
                let i = d.next(40), path = "/made-up/c\(i).jsonl", state = states[d.next(5)]
                switch d.next(5) {
                case 0: try await db.run("UPDATE history_files SET complete=0,state=NULL WHERE path=?", [.text(path)])       // the walk gives up on it: there is no such file
                case 1: try await db.run("INSERT OR IGNORE INTO history_messages(run,mid,kind,at) VALUES(?,?,'answer',1)", [.text("r\(i)"), .text("m\(d.next(4))")])
                default:
                    try await db.run("INSERT OR REPLACE INTO history_files(path,size,modified,complete,state) VALUES(?,1,1,1,?)", [.text(path), state.map { Database.Value.blob(Data($0.utf8)) } ?? Database.Value.null])
                    try await db.run("INSERT OR IGNORE INTO history_runs(id,path) VALUES(?,?)", [.text("r\(i)"), .text(path)])
                }
            }
            try await HistoryStore.finish(db, files: step % 3, roots: [], &rows)
            let parts = try await db.run("SELECT count(*) n FROM history_files WHERE CAST(state AS TEXT) LIKE '%\"deep\":%' OR CAST(state AS TEXT) LIKE '%\"long\":%'").first!["n"]!.int!
            let gone = try await db.run("SELECT count(*) n FROM history_files f JOIN history_runs r ON r.path=f.path WHERE f.complete=1 AND f.state IS NULL AND EXISTS (SELECT 1 FROM history_messages m WHERE m.run=r.id AND NOT EXISTS (SELECT 1 FROM history_fts_docsize z WHERE z.id=m.seq))").first!["n"]!.int!
            #expect(try await db.get(HistoryStore.left) == "\(step % 3) \(parts) \(gone)")
        }
    }
}
