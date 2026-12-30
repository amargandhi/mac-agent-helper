import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// A count must cost what is new and not what is there. These count the work of a look at the folders: names read, sizes asked. The same on every Mac.
/// And what it finds must be what the old walk found, which stays in CountCostTests as the judge.
extension CountCostTests {
    private final class Tree {
        let at: URL, root: UsageRoot
        init() throws { at = FileManager.default.temporaryDirectory.appending(path: "work-" + UUID().uuidString); root = UsageRoot(url: at.appending(path: "in/root"), folder: "claude:default"); try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true) }
        deinit { open(at.path); try? FileManager.default.removeItem(at: at) }
        /// Folders that were closed for a test are opened, so that all of it can go.
        private func open(_ p: String) { for n in (try? FileManager.default.contentsOfDirectory(atPath: p)) ?? [] { var s = stat(); if lstat(p + "/" + n, &s) == 0, s.st_mode & S_IFMT == S_IFDIR { chmod(p + "/" + n, 0o755); open(p + "/" + n) } } }
        func path(_ n: String) -> String { root.url.path + "/" + n }
        func folder(_ n: String) throws { try FileManager.default.createDirectory(atPath: path(n), withIntermediateDirectories: true) }
        func chat(_ n: String, _ text: String = "{}\n", at t: Int = 1_770_000_000) throws { try folder((n as NSString).deletingLastPathComponent); try Data(text.utf8).write(to: URL(filePath: path(n))); date(n, t) }
        func date(_ n: String, _ t: Int) { let v = timeval(tv_sec: t, tv_usec: 0); utimes(path(n), [v, v]) }
        func grow(_ n: String) throws { let h = try #require(FileHandle(forWritingAtPath: path(n))); try h.seekToEnd(); try h.write(contentsOf: Data("{\"more\":1}\n".utf8)); try h.close() }
        /// As if a minute had gone by since the last change.
        func look(_ last: ChatFolders = .init(), after: Double = 60) -> ChatLook { ChatWalk.look(root, last, now: Date().timeIntervalSince1970 + after) }
        func known(_ l: ChatLook) -> CountedChats { l.chats.map(l.file).reduce(into: CountedChats()) { $0.set($1.url.path, size: $1.size, modified: $1.modified, stamp: $1.packedID) } }
        func new(_ l: ChatLook, _ k: CountedChats) -> Set<String> { Set(ChatLooks([l]).waiting(k).map { String($0.file.url.path.dropFirst(root.url.path.count + 1)) }) }
        /// 20 projects with 3 chats, each with one agent in a folder of its own: 20 + 20 × 3 × 2 folders and the root, 120 chats.
        func fill() throws { for p in 0..<20 { for s in 0..<3 { try chat("p\(p)/s\(s).jsonl"); try chat("p\(p)/s\(s)/subagents/agent-a.jsonl") } } }
    }
    /// With exactly these bytes. FileManager and URL write a letter apart from its marks.
    private static func make(_ p: String, _ data: Data) { let fd = Darwin.open(p, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644); guard fd >= 0 else { return }; _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }; close(fd) }
    private static func rows(_ files: [TranscriptFile]) -> [String] { files.map { "\($0.url.path)|\($0.size)|\($0.modified)|\($0.packedID ?? "")" } }
    private func same(_ t: Tree, _ l: ChatLook, _ line: Int = #line) { #expect(Self.rows(l.chats.map(l.file)) == Self.rows(OldWalk.list(t.root).files.map(\.file)), "line \(line)") }

    @Test func nothingNewOpensNoFolderAndAsksEachOnce() throws {
        let t = try Tree(); try t.fill(); let first = t.look(), known = t.known(first)
        #expect(first.opened == 141); #expect(first.chats.count == 120); #expect(first.still == 141); same(t, first)
        let again = t.look(first.folders); #expect(again.opened == 0); #expect(again.asked == 140 + 120); #expect(t.new(again, known).isEmpty); same(t, again)
        // About 60 bytes for a folder or a chat on the owner's Mac, where names are longer.
        #expect(again.folders.size < 90 * (141 + 120) + 512, "\(again.folders.size)")
    }
    @Test func onlyWhatChangedIsReadAgain() throws {
        let t = try Tree(); try t.fill(); var l = t.look(), known = t.known(l)
        func next(_ what: String) -> ChatLook { l = t.look(l.folders); same(t, l); return l }
        for p in 0..<5 { try t.grow("p\(p)/s1.jsonl") }
        var n = next("grown"); #expect(n.opened == 0); #expect(t.new(n, known) == Set((0..<5).map { "p\($0)/s1.jsonl" })); known = t.known(n)
        try t.chat("p7/new/subagents/agent-b.jsonl"); n = next("a new folder"); #expect(n.opened == 3); #expect(t.new(n, known) == ["p7/new/subagents/agent-b.jsonl"]); known = t.known(n)
        try FileManager.default.removeItem(atPath: t.path("p8/s1")); n = next("a folder gone"); #expect(n.opened == 1); #expect(n.chats.count == 120); #expect(t.new(n, known).isEmpty)
        rename(t.path("p9"), t.path("q9")); n = next("another name"); #expect(n.opened == 1 + 7); #expect(t.new(n, known).count == 6); #expect(n.chats.count == 120); known = t.known(n)
        rename(t.path("p10/s0.jsonl"), t.path("p11/moved.jsonl")); n = next("moved"); #expect(n.opened == 2); #expect(t.new(n, known) == ["p11/moved.jsonl"]); known = t.known(n)
        // Another file in its place, as sync does it: with an older date and the same size, then with everything the same but its text.
        try t.chat("p12/.tmp", "[]\n", at: 1_500_000_000); rename(t.path("p12/.tmp"), t.path("p12/s0.jsonl")); n = next("older"); #expect(n.opened == 1); #expect(t.new(n, known) == ["p12/s0.jsonl"]); known = t.known(n)
        try Data("{".utf8).write(to: URL(filePath: t.path("p13/s0.jsonl"))); t.date("p13/s0.jsonl", 1_770_000_000); n = next("shorter"); #expect(t.new(n, known) == ["p13/s0.jsonl"])
    }
    @Test func aFolderThatChangedJustNowIsReadAgain() throws {
        let t = try Tree(); try t.fill(); let l = t.look(after: 0); #expect(l.still == 0)
        // The clock was set back: what the folders say is then later than now, and proves nothing.
        let back = t.look(l.folders, after: -86400); #expect(back.still == 0); try t.chat("p1/late.jsonl"); let next = t.look(back.folders, after: -86400); #expect(next.opened == 141); #expect(next.chats.count == 121)
    }
    @Test func onlyDrivesThatKeepTheTimeOfAChangeAreTrusted() { let l = ChatWalk.look(UsageRoot(url: URL(filePath: "/dev"), folder: "claude:default"), now: .infinity); #expect(l.opened > 0); #expect(l.still == 0) }
    @Test func aLinkIsFollowedAnewEachTime() throws {
        let t = try Tree(); try t.fill(); symlink(t.at.path + "/away", t.path("p3/link")); var l = t.look(); #expect(l.chats.count == 120); #expect(l.failed == 0)
        // The drive it leads to comes back. No folder here has changed.
        try FileManager.default.createDirectory(atPath: t.at.path + "/away/secrets", withIntermediateDirectories: true); try Data("{}\n".utf8).write(to: t.at.appending(path: "away/x.jsonl"))
        l = t.look(l.folders); #expect(l.opened == 1); #expect(l.chats.count == 121); #expect(l.notRead == 1); same(t, l)
        #expect(l.chats.map(l.path).contains(t.path("p3/link/x.jsonl")))
        // A second way to the same folder adds nothing, and one that leads to a place for logins is not opened.
        symlink(t.at.path + "/away", t.path("p5/link")); symlink(t.at.path + "/away/secrets", t.path("p6/good")); l = t.look(l.folders); #expect(l.chats.count == 121); #expect(l.notRead == 2); same(t, l)
    }
    /// From above, the way leads down to the root again. What is in it keeps its own path, whichever comes first.
    @Test func aLinkToAFolderAboveDoesNotEnterTheRootAgain() throws {
        for up in ["", "/in"] {
            let t = try Tree(); try t.fill(); for p in 0..<20 { symlink(t.at.path + up, t.path("p\(p)/home")) }
            try FileManager.default.createDirectory(atPath: t.at.path + "/in/beside", withIntermediateDirectories: true); try Data("{}\n".utf8).write(to: t.at.appending(path: "in/beside/x.jsonl"))
            var l = t.look(); let inRoot = l.chats.map(l.path).filter { !$0.contains("/home/") }; #expect(inRoot.count == 120); #expect(l.chats.count == 121); same(t, l)
            l = t.look(l.folders); #expect(l.opened == 0); #expect(l.chats.count == 121); same(t, l)
        }
    }
    @Test func aNameWithMarksHasTheNumberOfItsSavedPath() throws {
        let t = try Tree(), names = ["caf\u{e9}", "cafe\u{301}s", "\u{304c}\u{304e}", "\u{d55c}\u{ae00}", "中文", "plain"]
        for n in names { #expect(mkdir(t.path(n), 0o755) == 0); Self.make(t.path(n) + "/" + n + ".jsonl", Data("{}\n".utf8)) }
        let l = t.look(), known = t.known(l), numbers = ChatLooks([l]).numbers(); #expect(l.chats.count == names.count); same(t, l)
        // Or this would prove nothing: macOS gives some of them in other bytes than they are saved in.
        #expect(l.chats.count { !l.path($0).utf8.elementsEqual(l.file($0).url.path.utf8) } == 3)
        for c in l.chats { let p = l.file(c).url.path; #expect(numbers.contains(ChatPath.number(p)), "\(p)"); #expect(!known.isNew(c), "\(p)") }
    }
    /// The run ends of an old chat are read by its saved path, so its place in the list goes.
    @Test func theEndsOfAChatWithMarksInItsNameAreRead() async throws {
        let m = try await UsageMac(), names = ["caf\u{e9}", "\u{304c}\u{304e}", "\u{d55c}\u{ae00}", "plain"], db = m.context.db
        for (i, n) in names.enumerated() { let f = m.chats.path + "/" + n; #expect(mkdir(f, 0o755) == 0); Self.make(f + "/w\(i).jsonl", Data((reply("w\(i)", "2026-05-01T10:00:00Z", session: "w\(i)") + "\n").utf8)) }
        try await m.count(); #expect(try await m.report().total.requests == 4)
        try await db.run("INSERT OR IGNORE INTO past_end SELECT path,modified FROM usage_file"); #expect(try await db.run("SELECT 1 FROM past_end").count == 4)
        try await m.count(); #expect(try await db.run("SELECT path FROM past_end").isEmpty); #expect(await m.engine.usageCounter().failedEnds.isEmpty); #expect(try await m.report().total.requests == 4)
    }
    @Test func theFullTranscriptTakesThePlaceOfTheShortOne() throws {
        let t = try Tree(); try t.chat("r/logs/transcript.jsonl"); try t.chat("r/logs/transcript_full.jsonl", ""); var l = t.look(); #expect(l.chats.count == 2)
        try t.grow("r/logs/transcript_full.jsonl"); l = t.look(l.folders); #expect(l.opened == 0); #expect(l.chats.map(l.path) == [t.path("r/logs/transcript_full.jsonl")]); same(t, l)
    }
    @Test func aPackedChatIsKnownByItsStamp() throws {
        let t = try Tree(); try t.chat("a.jsonl.zst", "packed"); let l = t.look(), known = t.known(l), old = try #require(OldWalk.list(t.root).files.first?.file)
        #expect(l.file(try #require(l.chats.first)).packedID == old.packedID); #expect(old.packedID != nil); #expect(t.new(l, known).isEmpty)
        chmod(t.path("a.jsonl.zst"), 0o600); #expect(t.new(t.look(l.folders), known) == ["a.jsonl.zst"])
        var other = CountedChats(); let f = l.file(l.chats[0]); other.set(f.url.path, size: f.size, modified: f.modified, stamp: nil); #expect(t.new(l, other) == ["a.jsonl.zst"])
    }
    @Test func chatsOfTheLastDaysAreKnownByName() {
        let now = Date().timeIntervalSince1970, day = 86400.0; var k = CountedChats(now: now); k.set("/a", size: 1, modified: now - 100, stamp: nil); k.set("/b", size: 1, modified: now - 9 * day, stamp: nil)
        #expect(k.recent(since: now - day) == ["/a"]); #expect(k.recent(since: 0) == nil); #expect(k.has("/b"))
        k.set("/a", size: 1, modified: now - 9 * day, stamp: nil); #expect(k.recent(since: now - day) == []); k.set("/a", size: 2, modified: now, stamp: nil); k.forget("/a"); #expect(k.recent(since: now - day) == []); #expect(!k.has("/a"))
    }

    /// The counter itself: 2 seconds after the last change it opens no folder either, and a drive that was away in between costs nothing.
    @Test func theCounterKeepsTheNamesUntilTheNextCount() async throws {
        let m = try await UsageMac(); for i in 0..<30 { try m.write([reply("w\(i)", "2026-05-01T10:00:00Z", session: "w\(i)")], "p\(i % 6)/w\(i).jsonl") }
        try await Task.sleep(for: .seconds(ChatWalk.settles + 0.2)); let c = await m.engine.usageCounter(), roots = await m.engine.countedRoots()
        func count(_ r: [UsageRoot]) async throws { _ = try await c.count(r, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, past: false) }
        try await count(roots); #expect(await c.looked.opened == 7); #expect(try await m.report().total.requests == 30); #expect(await c.newest.count == 30)
        try await count(roots); #expect(await c.looked == (36, 0)); #expect(try await c.coverage().complete)
        var away = roots; away[0].stuck = true; try await count(away); #expect(await c.looked == (0, 0)); #expect(try await !c.coverage().complete)
        try m.append(reply("more", "2026-05-01T11:00:00Z", session: "w3") + "\n", "p3/w3.jsonl")
        try await count(roots); #expect(await c.looked == (36, 0)); #expect(try await m.report().total.requests == 31); let cover = try await c.coverage(); #expect(cover.complete); #expect(cover.files == 30)
        // The same folder under a second name is counted once, in the first of the two.
        let link = m.folder.appending(path: "second"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: m.chats)
        try await count(roots + [UsageRoot(url: link, folder: "claude:default")]); #expect(try await c.coverage().files == 30); #expect(try await m.report().total.requests == 31)
    }

    private struct Dice { var s: UInt64; mutating func n(_ k: Int) -> Int { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Int(s >> 11) % k } }
    /// Folders, chats, links, odd and forbidden names, closed folders, packed chats: made, moved, replaced and taken away at random. After each step both walks say the same, in the same order.
    @Test(arguments: 1...16) func bothWalksFindTheSame(_ seed: Int) throws {
        let t = try Tree(), isCowork = seed % 4 == 0, fm = FileManager.default; var d = Dice(s: UInt64(seed) &* 0x9E3779B97F4A7C15 | 1)
        let away = t.at.path + "/away", root = isCowork ? UsageRoot(url: URL(fileURLWithPath: t.at.path + UsageRoot.coworkPath), folder: "") : t.root, top = root.url.path; #expect(root.cowork == isCowork)
        for p in [top, away + "/x/secrets/deep", away + "/good/one"] { try fm.createDirectory(atPath: p, withIntermediateDirectories: true) }
        try Data("{}\n".utf8).write(to: URL(filePath: away + "/x/secrets/deep/a.jsonl")); try Data("{}\n".utf8).write(to: URL(filePath: away + "/good/one/b.jsonl"))
        let odd = ["plain", "with space", "e\u{301}tude", "caf\u{e9}", "\u{304c}\u{304e}", "\u{d55c}\u{ae00}", "名前", "50%20", "a?b#c", "chunks", "my-Token", "secrets", ".credentials-x", "auth.json", "new\nline", "local_1", "agent", ".claude", "projects", "p", "x.jsonl", "back\\slash"]
        let ends = [".jsonl", ".jsonl", ".jsonl", ".jsonl.zst", ".txt", "", ".jsonl.bak"], whole = ["transcript.jsonl", "transcript_full.jsonl", "audit.jsonl", "audit.jsonl.zst", ".jsonl", "token.jsonl"]
        func all(_ kind: mode_t) -> [String] { var out = kind == S_IFDIR ? [top] : []; guard let e = fm.enumerator(atPath: top) else { return out }
            while let r = e.nextObject() as? String { var s = stat(); if lstat(top + "/" + r, &s) == 0, s.st_mode & S_IFMT == kind { out.append(top + "/" + r) } }; return out }
        var kept = ChatFolders(), opened = 0, listed = 0
        for step in 0..<30 {
            for _ in 0...d.n(4) {
                let folders = all(S_IFDIR), files = all(S_IFREG), f = folders[d.n(folders.count)], any = files.isEmpty ? nil : files[d.n(files.count)], isPath = isCowork && d.n(2) == 0
                let name = d.n(5) == 0 ? whole[d.n(whole.count)] : odd[d.n(odd.count)] + "\(d.n(6))" + ends[d.n(ends.count)]
                switch d.n(19) {
                case 0...3: mkdir(f + "/" + (isPath ? ["u", "o", "agent", "local_1", ".claude", "projects", "p"][d.n(7)] : odd[d.n(odd.count)] + (d.n(2) == 0 ? "" : "\(d.n(9))")), 0o755)
                case 4...7: Self.make(f + "/" + name, Data(repeating: 32, count: d.n(3) * 7))
                case 8, 9: if let any, let h = FileHandle(forWritingAtPath: any) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data("more\n".utf8)); try? h.close() }
                case 10: if let any { let v = timeval(tv_sec: 1_500_000_000 + d.n(1000), tv_usec: 0); utimes(any, [v, v]) }
                case 11: if let any { fm.createFile(atPath: any + ".new", contents: Data(repeating: 33, count: 7)); rename(any + ".new", any) }
                case 12: if let any { unlink(any) }
                case 13: if folders.count > 3, f != top { chmod(f, 0o755); try? fm.removeItem(atPath: f) }
                case 14: if f != top { rename(f, folders[d.n(folders.count)] + "/" + odd[d.n(odd.count)] + "\(d.n(9))") }
                case 15: symlink([away + "/good", away + "/x/secrets/deep", away + "/x", away + "/nowhere", top, t.at.path, t.at.path + "/in", f, folders[d.n(folders.count)], any ?? top][d.n(10)], folders[d.n(folders.count)] + "/" + (d.n(3) == 0 ? "chunks" : "link\(d.n(5))"))
                case 16: if let any { link(any, f + "/hard\(d.n(9)).jsonl") }
                case 17: if f != top { chmod(f, [0o000, 0o444, 0o111, 0o755, 0o755, 0o755, 0o555][d.n(7)]) }
                default: rename(away + "/good", away + "/other"); if d.n(2) == 0 { rename(away + "/other", away + "/good") }
                }
            }
            let new = ChatWalk.look(root, kept, now: Date().timeIntervalSince1970 + 60), old = OldWalk.list(root); kept = new.folders; opened += new.opened; listed += new.folders.folders.count
            #expect(Self.rows(new.chats.map(new.file)) == Self.rows(old.files.map(\.file)), "step \(step)"); #expect(new.chats.map(\.id) == old.ids, "step \(step)")
            #expect(new.notRead == old.notRead, "step \(step)"); #expect(new.failed == old.failed, "step \(step)"); #expect(new.gap == old.gap, "step \(step)")
            #expect(new.chats.allSatisfy { $0.path == ChatPath.number(new.file($0).url.path) }, "step \(step)")
            // Of a file with two names one is left.
            let once = ChatLooks([new]); #expect(once.numbers() == Set(once.each[0].chats.map { ChatPath.number(new.file($0).url.path) }), "step \(step)")
        }
        #expect(opened * 2 < listed + 60)        // most came from memory, or this would prove nothing
    }
    @Test func databasesAreFoundAsBefore() throws {
        let t = try Tree(), root = UsageRoot(url: t.at.appending(path: "conversations"), folder: "antigravity:default"); try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true); #expect(root.gravityDatabases)
        let names = (0..<6).map { _ in UUID().uuidString.lowercased() }; for (i, n) in names.enumerated() { try Data(repeating: 1, count: 10 + i).write(to: root.url.appending(path: n + ".db")); if i % 2 == 0 { try Data(repeating: 1, count: 5).write(to: root.url.appending(path: n + ".db-wal")) } }
        try Data().write(to: root.url.appending(path: "other.db")); try FileManager.default.createDirectory(at: root.url.appending(path: UUID().uuidString + ".db"), withIntermediateDirectories: true); symlink("/nowhere", root.url.path + "/" + UUID().uuidString + ".db")
        func check(_ last: ChatFolders, opened: Int) -> ChatFolders { let l = ChatWalk.look(root, last, now: Date().timeIntervalSince1970 + 60), old = OldWalk.list(root)
            #expect(Set(Self.rows(l.chats.map(l.file))) == Set(Self.rows(old.files.map(\.file)))); #expect(l.chats.count == 6); #expect(l.notRead == old.notRead); #expect(l.failed == 2); #expect(l.opened == opened); return l.folders }
        var kept = check(.init(), opened: 1); let h = try FileHandle(forWritingTo: root.url.appending(path: names[0] + ".db-wal")); try h.seekToEnd(); try h.write(contentsOf: Data([1, 2, 3])); try h.close(); kept = check(kept, opened: 0)
        // The log beside it comes and goes: another name in the folder.
        try FileManager.default.removeItem(at: root.url.appending(path: names[0] + ".db-wal")); kept = check(kept, opened: 1); _ = check(kept, opened: 0)
    }

    // MARK: Chats that are written to now
    private static func files(_ m: UsageMac, _ names: [String]) throws -> [(file: TranscriptFile, folder: String)] {
        try names.map { n in var s = stat(); let p = m.chats.appending(path: n).path; try #require(lstat(p, &s) == 0); return (TranscriptFile(p, s), "claude:default") }
    }
    private static func said(_ k: Int) -> String { at("2026-05-01T10:00:00Z").addingTimeInterval(Double(k)).ISO8601Format() }

    /// Where reading stopped in a chat is read from the table once, and again only when something else may have changed it.
    @Test func aChatInUseIsNotLookedUpForEachLine() async throws {
        let m = try await UsageMac(), names = (0..<70).map { "p\($0 % 6)/w\($0).jsonl" }, few = Array(names.prefix(5)), c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(); var k = 0
        for (i, n) in names.enumerated() { try m.write([reply("w\(i)", Self.said(0), session: "w\(i)")], n) }
        func count() async throws { _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, past: false) }
        func grow(_ some: [String]) async throws { for n in some { k += 1; try m.append(reply("g\(k)", Self.said(k), session: (n as NSString).lastPathComponent) + "\n", n) }; try await c.changed(Self.files(m, some)) }
        func requests() async throws -> Int64? { try await m.context.db.run("SELECT count(*) n FROM usage_request").first?["n"]?.int }
        try await count(); #expect(await c.decoded == 0); #expect(await c.open.isEmpty)
        for _ in 0..<10 { try await grow(few) }; #expect(await c.decoded == 5); #expect(await c.open.count == 5); #expect(try await requests() == 120)
        // A count in between that finds one of them grown goes on from there too.
        k += 1; try m.append(reply("g\(k)", Self.said(k), session: "w0") + "\n", few[0]); try await count(); try await grow(few); #expect(await c.decoded == 5); #expect(try await requests() == 126)
        // The table says that one is to be read once more: from its start, and nothing is counted twice.
        let before = await c.bytesRead; try await m.context.db.run("UPDATE usage_file SET size=-1,mark=NULL WHERE path=?", [.text(m.chats.appending(path: few[1]).path)])
        try await grow([few[1]]); #expect(try await requests() == 127); #expect(await c.bytesRead - before == Int64(try Data(contentsOf: m.chats.appending(path: few[1])).count)); #expect(await c.decoded == 5)
        // Something was cleared: all are looked up anew.
        try await m.context.db.set("records.change", "another"); try await grow(few); #expect(await c.decoded == 10); #expect(try await requests() == 132)
        // A shorter file in its place is read from its start.
        try m.write([reply("new", Self.said(900), session: "w2")], few[2]); try await c.changed(Self.files(m, [few[2]])); #expect(try await requests() == 133)
        // 64 at most, and none that was not written to for a quarter of an hour.
        try await grow(names); #expect(await c.open.count == ChatWatch.mostOpen); let bytes = try await c.open.values.reduce(0) { try $0 + JSONEncoder().encode($1).count }; print("COUNT places kept for 64 chats in use: \(bytes) bytes as saved"); #expect(bytes < 64 * 4096)
        try await m.context.db.set("records.change", "a third"); try m.append(reply("old", Self.said(950), session: "w3") + "\n", few[3]); try m.date(few[3], Date(timeIntervalSinceNow: -1000)); try await c.changed(Self.files(m, [few[3]]))
        #expect(await c.open.count == 1); try await count(); #expect(await c.open.isEmpty); #expect(try await requests() == 204)
    }

    /// The judge looks up each chat for each line, as a counter does that was just made. Whatever happens to the chats, both save the same.
    @Test(arguments: 1...6) func aKeptPlaceSavesWhatALookedUpOneDoes(_ seed: Int) async throws {
        let m = try await UsageMac(), c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(), other = try Database(path: m.folder.appending(path: "judge.sqlite").path); var d = Dice(s: UInt64(seed) &* 0x9E3779B97F4A7C15 | 1), k = 0, looked = 0, sums = Array(repeating: 0, count: 8)
        func judge() -> UsageCounter { UsageCounter(db: other, me: m.id, title: "One", home: m.home) }
        func name(_ i: Int) -> String { "p\(i % 3)/w\(i).jsonl" }
        // The even ones are chats of Claude Code, the others of Codex.
        func line(_ i: Int) -> String {
            k += 1; if i % 2 == 0 { return reply("\(i)-\(d.n(3) == 0 ? max(0, k - 3) : k)", Self.said(k), new: k, out: d.n(50), session: "w\(i)", model: ["amber", "mint"][d.n(2)]) }
            sums[i] += 1 + d.n(9); let t = [sums[i] * 10, sums[i], 0, sums[i] * 2, 0]
            switch d.n(4) { case 0: return turn(Self.said(k), model: ["mint", "sage"][d.n(2)]); case 1: return record("r\(k)", Self.said(k), [10, 0, 0, 5, 0], thread: "w\(i)", session: "w\(i)"); default: return total(Self.said(k), t, last: [10, 1, 0, 2, 0]) }
        }
        func fresh(_ i: Int) throws { try m.write((i % 2 == 0 ? [] : [meta("w\(i)", Self.said(k)), turn(Self.said(k))]) + [line(i)], name(i)) }
        for i in 0..<8 { try fresh(i) }
        func whole(_ c: UsageCounter) async throws { _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, past: false) }
        func both(_ f: (Database) async throws -> Void) async throws { try await f(m.context.db); try await f(other) }
        func saved(_ db: Database) async throws -> [String: UsageMark] { try await db.run("SELECT path,mark FROM usage_file").reduce(into: [:]) { if let p = $1["path"]?.string, case .blob(let b)? = $1["mark"] { $0[p] = try JSONDecoder().decode(UsageMark.self, from: b) } } }
        try await whole(c); try await whole(judge())
        for step in 0..<40 {
            let some = Set((0...d.n(4)).map { _ in d.n(8) }).sorted()
            for i in some { switch d.n(12) {
                case 0: try fresh(i)                                                                       // another file in its place
                case 1: try m.append(String(line(i).prefix(40)), name(i))                                 // half a line
                case 2: let p = m.chats.appending(path: name(i)); try Data(contentsOf: p).dropLast(30).write(to: p)
                default: for _ in 0...d.n(3) { try m.append(line(i) + "\n", name(i)) } } }
            switch d.n(10) {
            case 0: try await whole(c); try await whole(judge())
            case 1: let p = m.chats.appending(path: name(some[0])).path; try await both { try await $0.run("UPDATE usage_file SET size=-1,mark=NULL WHERE path=?", [.text(p)]) }
            case 2: let t = at(Self.said(k)).timeIntervalSince1970 - 5; try await both { db in try await UsageStore(db: db).change { try Cleared.set("tokens", [t], $0); try $0.run("UPDATE usage_file SET size=-1,mark=NULL"); try $0.set("records.change", "\(step)") } }
            default: break }
            let j = judge(); try await c.changed(Self.files(m, some.map(name))); try await j.changed(Self.files(m, some.map(name))); looked += await j.decoded
            let a = try await saved(m.context.db), b = try await saved(other); #expect(Set(a.keys) == Set(b.keys))
            for (p, x) in a { guard let y = b[p] else { continue }; #expect(x.state == y.state, "step \(step)"); #expect(x.offset == y.offset && x.tail == y.tail && x.size == y.size && x.modified == y.modified && x.gone == y.gone && x.long == y.long && x.cleared == y.cleared, "step \(step)") }
            let sql = "SELECT count(*) n,sum(key%1000003) k,sum(new_input) i,sum(cache_read) c,sum(output) o FROM usage_request", one = try await m.context.db.run(sql).first, two = try await other.run(sql).first
            for f in ["n", "k", "i", "c", "o"] { #expect(one?[f]?.int == two?[f]?.int, "step \(step) \(f)") }
        }
        #expect(await c.decoded * 2 < looked)        // most came from memory, or this would prove nothing
    }
}
