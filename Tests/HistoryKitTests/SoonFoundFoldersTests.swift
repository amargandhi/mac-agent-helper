import CoreServices
import Foundation
import HelperCore
import os
import Testing
@testable import HistoryKit

private func soon(_ seconds: Double = 20, _ yes: () async throws -> Bool) async rethrows -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end { if try await yes() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return false
}
/// Holds whoever comes until it is opened, and says how many came.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock(), sign = DispatchSemaphore(value: 0); private var n = 0
    var came: Int { lock.withLock { n } }
    func wait() { lock.withLock { n += 1 }; sign.wait() }
    func open() { for _ in 0..<100 { sign.signal() } }
}
/// The same numbers for the same seed.
private struct Dice { var s: UInt64; mutating func next(_ n: Int) -> Int { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return Int((z ^ (z >> 31)) % UInt64(n)) } }

/// The helper finds its folders by itself, as on a real Mac: the other tests hand them over. Counts, the watch and searches ask about the same folders at the same time.
@Suite(.serialized) struct SoonFoundFoldersTests {
    /// A made-up home with the folders of three tools. Nothing in it holds tokens, so nothing outside it is looked at.
    private final class HomeMac {
        let home: URL, context: HelperContext, engine: HistoryEngine, folders: FolderWork
        init(folders: FolderWork = .init()) async throws {
            home = FileManager.default.temporaryDirectory.appending(path: "soon-" + UUID().uuidString); self.folders = folders
            for f in [".claude/projects/park", ".codex/sessions/2026/05/01", ".gemini/antigravity-cli/brain"] { try FileManager.default.createDirectory(at: home.appending(path: f), withIntermediateDirectories: true) }
            context = HelperContext(config: try ConfigStore(url: home.appending(path: "config.json")), db: try Database(path: home.appending(path: "db.sqlite").path))
            engine = HistoryEngine(context, home: home, rest: 0, folders: folders)
        }
        deinit { try? FileManager.default.removeItem(at: home) }
        func claude(_ i: Int) -> URL { home.appending(path: ".claude/projects/park/c\(i).jsonl") }
        func codex(_ i: Int) -> URL { home.appending(path: ".codex/sessions/2026/05/01/rollout-2026-05-01T10-00-00-x\(i).jsonl") }
        func say(_ word: String, claude i: Int) -> String { #"{"type":"user","uuid":"u-\#(word)","sessionId":"c\#(i)","turnOrigin":"human","timestamp":"\#(Date().ISO8601Format())","message":{"role":"user","content":"Count the \#(word) lantern"}}"# + "\n" }
        func say(_ word: String, codex i: Int) -> String { #"{"timestamp":"\#(Date().ISO8601Format())","type":"response_item","payload":{"type":"message","id":"m-\#(word)","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"Counted the \#(word) lantern"}]}}"# + "\n" }
        func begin(codex i: Int) -> String { #"{"timestamp":"\#(Date().ISO8601Format())","type":"session_meta","payload":{"id":"x\#(i)","cwd":"/work/Brook","source":"cli"}}"# + "\n" }
        /// Claude Code opens its chat for each line.
        func append(_ text: String, _ url: URL) throws { let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: Data(text.utf8)); try h.close() }
        /// The minute timer never comes, so only a question can have read it.
        func watched() async throws -> Task<Void, Never> {
            while await engine.index(deadline: 60) > 0 {}
            await engine.recent(every: 3600); let e = engine, t = Task { await e.watchChats() }; #expect(await soon { await e.watch != nil }); return t
        }
        func finds(_ word: String) async throws -> Bool { try await !engine.search(word, limit: 3).isEmpty }
    }

    /// Reading the names in a large folder takes a while. Whoever asks about the folder meanwhile was told that it does not answer, and the watch began anew without it.
    @Test func aFolderWhoseNamesAreBeingReadIsStillHeard() async throws {
        let m = try await HomeMac(); try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); try Data((m.begin(codex: 0) + m.say("early", codex: 0)).utf8).write(to: m.codex(0))
        let watching = try await m.watched(); defer { watching.cancel() }
        let gate = Gate(); defer { gate.open() }; let folders = m.folders
        let listing = await m.engine.countedRoots().map { r in Task { await folders.ask(r.url.path, within: 30) { gate.wait() } } }; #expect(await soon { gate.came == listing.count }); #expect(listing.count == 3)
        #expect(await m.engine.countedRoots().allSatisfy { !$0.stuck }, "they are there, only busy")
        await m.engine.countUsage(deadline: 5); try await Task.sleep(for: .milliseconds(300)); #expect(await soon { await m.engine.watch != nil })
        gate.open(); for t in listing { _ = await t.value }
        let open = try FileHandle(forWritingTo: m.codex(0)); defer { try? open.close() }; try open.seekToEnd()
        try m.append(m.say("zebra", claude: 0), m.claude(0)); #expect(try await soon(3) { try await m.finds("zebra") }, "a chat of Claude Code")
        try open.write(contentsOf: Data(m.say("violet", codex: 0).utf8)); #expect(try await soon(3) { try await m.finds("violet") }, "a chat that Codex keeps open")
    }

    /// Who asks about a folder while somebody else does waits for its own answer, but no longer than it said. Behind a question that was given up on nobody waits.
    @Test func whoComesSecondWaitsForItsTurn() async throws {
        let work = FolderWork(), gate = Gate(); defer { gate.open() }
        let first = Task { await work.ask("/park", within: 20) { gate.wait(); return 1 } }; #expect(await soon { gate.came == 1 })
        let began = ProcessInfo.processInfo.systemUptime; #expect(await work.ask("/park", within: 0.2) { 2 } == nil); #expect(ProcessInfo.processInfo.systemUptime - began >= 0.19)
        let others = (3...6).map { n in Task { await work.ask("/park", within: 20) { n } } }; try await Task.sleep(for: .milliseconds(100))
        #expect(await work.askQuickly("/park") { 7 } == 7, "what can be said at once is not kept waiting")
        gate.open(); #expect(await first.value == 1); for (n, t) in zip(3...6, others) { #expect(await t.value == n) }
        let stuck = Gate(); defer { stuck.open() }; #expect(await work.ask("/lake", within: 0.1) { stuck.wait(); return 1 } == nil)
        let then = ProcessInfo.processInfo.systemUptime; #expect(await work.ask("/lake", within: 20) { 2 } == nil); #expect(ProcessInfo.processInfo.systemUptime - then < 5)
        stuck.open(); #expect(await soon { await work.ask("/lake", within: 5) { 3 } == 3 }, "it answers again")
    }

    /// Hundreds of chats in one moment, as when many agents are started, and a chat that Codex keeps open. macOS says nothing of that one.
    @Test func hundredsOfOthersDoNotPushOutAChatThatIsKeptOpen() async throws {
        let m = try await HomeMac(), long = Date(timeIntervalSinceNow: -3600), fm = FileManager.default
        for i in 0..<2 { try Data(m.begin(codex: i).utf8).write(to: m.codex(i)); try fm.setAttributes([.modificationDate: long], ofItemAtPath: m.codex(i).path) }
        for i in 0..<150 { try Data(m.say("old\(i)q", claude: 100 + i).utf8).write(to: m.claude(100 + i)) }
        func seen(_ u: URL) throws -> TranscriptFile { var s = stat(); _ = lstat(u.path, &s); return TranscriptFile(u.path, s) }
        let w = try #require(await ChatWatch.start(await m.engine.countedRoots(), m.folders, since: FSEventsGetCurrentEventId())); defer { _ = w.stop() }
        w.follow([try seen(m.codex(0))]); w.follow(try (0..<150).map { try seen(m.claude(100 + $0)) }); var names = Set(w.followed.map(\.url.lastPathComponent))
        #expect(names.count == ChatWatch.mostOpen); #expect(names.contains(m.codex(0).lastPathComponent), "it was there before them")
        w.follow([try seen(m.codex(1))]); names = Set(w.followed.map(\.url.lastPathComponent)); #expect(names.count == ChatWatch.mostOpen); #expect(names.contains(m.codex(1).lastPathComponent), "it came after them")
        // Many of Codex leave some places for the others.
        for i in 2..<90 { try Data(m.begin(codex: i).utf8).write(to: m.codex(i)) }; w.follow(try (2..<90).map { try seen(m.codex($0)) })
        #expect(w.followed.filter { $0.url.path.contains("/.claude/") }.count == ChatWatch.leastTold); #expect(w.followed.count == ChatWatch.mostOpen)
    }
    @Test func aChatThatIsKeptOpenIsHeardBehindHundredsOfNewerOnes() async throws {
        let m = try await HomeMac(), long = Date(timeIntervalSinceNow: -3600)
        try Data(m.begin(codex: 0).utf8).write(to: m.codex(0)); try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: m.codex(0).path)
        for i in 0..<150 { try Data(m.say("old\(i)q", claude: 100 + i).utf8).write(to: m.claude(100 + i)) }
        let watching = try await m.watched(); defer { watching.cancel() }
        // What the helper does every five minutes.
        await m.engine.countUsage(deadline: 5); await m.engine.indexRecent()
        let open = try FileHandle(forWritingTo: m.codex(0)); defer { try? open.close() }; try open.seekToEnd()
        try open.write(contentsOf: Data(m.say("violet", codex: 0).utf8)); #expect(try await soon(3) { try await m.finds("violet") })
    }

    /// The same with a chat of three days ago that goes on, as when somebody comes back to it after a weekend.
    @Test func aChatOfDaysAgoThatGoesOnIsHeard() async throws {
        let m = try await HomeMac(), long = Date(timeIntervalSinceNow: -3 * 86400)
        try Data(m.begin(codex: 0).utf8).write(to: m.codex(0)); try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: m.codex(0).path)
        for i in 0..<150 { try Data(m.say("old\(i)q", claude: 100 + i).utf8).write(to: m.claude(100 + i)) }
        let watching = try await m.watched(); defer { watching.cancel() }
        await m.engine.countUsage(deadline: 5); await m.engine.indexRecent()
        let open = try FileHandle(forWritingTo: m.codex(0)); defer { try? open.close() }; try open.seekToEnd()
        try open.write(contentsOf: Data(m.say("violet", codex: 0).utf8)); #expect(try await soon(3) { try await m.finds("violet") })
    }

    /// Agents write while no helper runs. Nobody knows of that until every chat was looked at once since the start, so until then no answer is called complete.
    @Test func afterAStartNoAnswerIsCompleteBeforeEveryChatWasLookedAt() async throws {
        let m = try await HomeMac(); try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); while await m.engine.index(deadline: 60) > 0 {}
        #expect(try await m.engine.pastRead()); #expect(try await m.engine.pastGaps().isEmpty)
        try m.append(m.say("violet", claude: 0), m.claude(0)); let next = HistoryEngine(m.context, home: m.home, rest: 0)
        #expect(try await next.search("violet", limit: 3).isEmpty); #expect(try await !next.pastRead()); #expect(try await next.pastGaps() == [PastGap(.reading, 0)])
        _ = await next.index(deadline: 60); #expect(try await next.search("violet", limit: 3).count == 1); #expect(try await next.pastRead()); #expect(try await next.pastGaps().isEmpty)
    }

    /// The database cannot be written to while a line is written and asked for. Until it can, no answer is called complete. Then the next question has the line: no timer and no other agent is needed for that.
    @Test func aLineAskedForWhileTheDatabaseWasHeldIsFoundOnceItIsFree() async throws {
        let m = try await HomeMac(); try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); let watching = try await m.watched(); defer { watching.cancel() }
        #expect(try await m.engine.pastRead()); try await m.context.db.run("PRAGMA busy_timeout=50"); await m.engine.countAgain(after: 1)
        let other = try Database(path: m.home.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(m.say("violet", claude: 0), m.claude(0)); for _ in 0..<20 { _ = try? await m.finds("violet"); try await Task.sleep(for: .milliseconds(100)) }
        #expect(try await !m.engine.pastRead(), "a line waits, and nobody can save it"); #expect(try await m.engine.pastGaps() == [PastGap(.reading, 0)])
        try await other.run("COMMIT"); #expect(try await soon(5) { try await m.finds("violet") }, "the question took the chat off the list although nothing of it was saved")
        #expect(try await soon(10) { try await m.engine.pastRead() }, "and everything is there again")
    }
    /// The quick reading could not save a new chat. Then the look at everything did, and nothing waits any more, so nobody says that something does.
    @Test func afterTheLookAtEverythingNothingIsSaidToWait() async throws {
        let m = try await HomeMac(), db = m.context.db; try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); while await m.engine.index(deadline: 60) > 0 {}; #expect(try await m.engine.pastRead())
        try Data(m.say("violet", claude: 1).utf8).write(to: m.claude(1)); await m.engine.countUsage(deadline: 10)
        try await db.run("PRAGMA busy_timeout=50"); let other = try Database(path: m.home.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE"); await m.engine.indexRecent(); #expect(await m.engine.cannotRead)
        #expect(db.saving.failures.contains(.recentChats))
        try await other.run("COMMIT"); while await m.engine.index(deadline: 60) > 0 {}; await m.engine.indexRecent(); #expect(try await m.engine.pastRead()); #expect(try await m.finds("violet"))
        #expect(!db.saving.failures.contains(.recentChats))
    }
    /// The first who asks waits less than the database makes the reading wait, and hears that the reading goes on.
    @Test func anAnswerBeforeItsReadingHasEndedIsNotComplete() async throws {
        let m = try await HomeMac(); try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); let watching = try await m.watched(); defer { watching.cancel() }
        try await m.context.db.run("PRAGMA busy_timeout=2500"); let other = try Database(path: m.home.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(m.say("violet", claude: 0), m.claude(0)); #expect(try await soon(5) { _ = try await m.finds("violet"); return try await !m.engine.pastRead() })
        try await other.run("COMMIT"); #expect(try await soon(10) { try await m.finds("violet") }); #expect(try await soon(30) { try await m.engine.pastRead() })
    }
    /// A whole count runs into the held database too. Whoever asks for the lines meanwhile hears of no error, although they still wait.
    @Test func linesAreAskedForAgainAlsoWhenAWholeCountFailsMeanwhile() async throws {
        let m = try await HomeMac(), url = m.claude(0), db = m.context.db; try Data(m.say("first", claude: 0).utf8).write(to: url); let watching = try await m.watched(); defer { watching.cancel() }
        func isCounted() async throws -> Bool { let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1; return try await db.run("SELECT size FROM usage_file WHERE path=?", [.text(url.path)]).first?["size"]?.int == size }
        #expect(try await soon { try await isCounted() }); let counter = await m.engine.usageCounter(); await m.engine.countAgain(after: 0.4)
        try await db.run("PRAGMA busy_timeout=50"); let other = try Database(path: m.home.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(m.say("violet", claude: 0), url); #expect(await soon(5) { await counter.cannotSave }); try await db.run("PRAGMA busy_timeout=1500")
        #expect(db.saving.failures.contains(.recentUsage))
        await m.engine.countUsage(deadline: 10); try await db.run("PRAGMA busy_timeout=50"); try await Task.sleep(for: .seconds(1)); try await other.run("COMMIT")
        #expect(try await soon(5) { try await isCounted() }, "nobody asked for them again")
        #expect(await soon(5) { !db.saving.failures.contains(.recentUsage) })
    }

    /// A folder gives no answer when the watch begins, and answers later. No count comes: the watch asks again by itself.
    @Test func aFolderThatAnswersLaterIsHeardWithoutACount() async throws {
        let gate = Gate(), isShut = OSAllocatedUnfairLock(initialState: true); defer { gate.open() }
        let m = try await HomeMac(folders: FolderWork(exists: { p in if p.hasSuffix("/.claude/projects"), isShut.withLock({ $0 }) { gate.wait() }; return FileManager.default.fileExists(atPath: p) }))
        try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); await m.engine.recent(every: 3600); let e = m.engine, watching = Task { await e.watchChats() }; defer { watching.cancel() }
        #expect(await soon(10) { await e.watch?.roots.contains { $0.stuck } == true }); isShut.withLock { $0 = false }; gate.open()
        #expect(await soon(15) { await e.watch?.roots.contains { $0.stuck } == false }); try m.append(m.say("zebra", claude: 0), m.claude(0)); #expect(try await soon(5) { try await m.finds("zebra") })
    }

    /// Nobody asks. What has waited to be counted waits that much less to be read for finding, so a line can be found after one round and not after two.
    @Test func whatNobodyAsksForIsReadWithinOneRound() async throws {
        let m = try await HomeMac(), db = m.context.db; try Data(m.say("first", claude: 0).utf8).write(to: m.claude(0)); let watching = try await m.watched(); defer { watching.cancel() }
        await m.engine.recent(every: 4); await m.engine.unseen(gap: 4); var left: [(word: String, at: Double)] = [], took: [Double] = [], n = 0; let began = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - began < 40, n < 50 || !left.isEmpty {
            if n < 50 { let w = "mark\(n)z"; n += 1; try m.append(m.say(w, claude: 0), m.claude(0)); left.append((w, ProcessInfo.processInfo.systemUptime)) }
            var still: [(word: String, at: Double)] = []
            for l in left { if try await db.run("SELECT 1 x FROM history_fts WHERE history_fts MATCH ?", [.text(l.word)]).isEmpty { still.append(l) } else { took.append(ProcessInfo.processInfo.systemUptime - l.at) } }
            left = still; try await Task.sleep(for: .milliseconds(400))
        }
        took.sort(); #expect(took.count == 50); guard took.count == 50 else { return }
        print(String(format: "UNASKED rounds of 4 s: 50 of 50, p50 %.1f s, p95 %.1f s, most %.1f s", took[25], took[47], took[49])); #expect(took[49] < 7, "two rounds are 8 s")
    }

    /// JavaScript cuts a text to length in the middle of a pictogram, and a tool can write bytes that are no text. The rest of the message is found all the same.
    @Test func aMessageWithACutPictogramIsFound() async throws {
        let m = try await HomeMac(); func line(_ text: String, _ id: String) -> Data { Data(#"{"type":"user","uuid":"\#(id)","sessionId":"c0","turnOrigin":"human","timestamp":"\#(Date().ISO8601Format())","message":{"role":"user","content":"\#(text)"}}"#.utf8) + Data([10]) }
        var odd = line("A gutter of XX tin", "b"); let at = try #require(odd.range(of: Data("XX".utf8))); odd.replaceSubrange(at, with: [0xff, 0xfe])
        try (line(#"The harbour \ud83d wall"#, "a") + odd + line(#"A whole \ud83d\ude00 meadow"#, "c") + line(#"Back \\ud83d slash orchard"#, "d")).write(to: m.claude(0)); while await m.engine.index(deadline: 60) > 0 {}
        for w in ["harbour", "gutter", "meadow", "orchard"] { #expect(try await m.finds(w), "\(w)") }
        #expect(TranscriptParser.mended(line(#"A whole \ud83d\ude00 meadow"#, "c")) == nil); #expect(TranscriptParser.mended(line(#"Back \\ud83d slash"#, "d")) == nil)
        #expect(TranscriptParser.mended(Data(#"\ud83d\u0041\ude00"#.utf8)) == Data(#"\ufffd\u0041\ufffd"#.utf8))
    }

    /// Five agents write, three ask without a pause for what was just written, and counts begin at any time, also two at once.
    @Test(arguments: [UInt64(1), 2, 3]) func whatIsAskedForIsFoundWhileCountsGoOn(seed: UInt64) async throws {
        let m = try await HomeMac(); for i in 0..<400 { try Data(m.say("old\(i)q", claude: 100 + i).utf8).write(to: m.home.appending(path: ".claude/projects/park/c\(100 + i).jsonl")) }
        for i in 0..<3 { try Data(m.say("first\(i)q", claude: i).utf8).write(to: m.claude(i)) }; for i in 0..<2 { try Data((m.begin(codex: i) + m.say("early\(i)q", codex: i)).utf8).write(to: m.codex(i)) }
        let watching = try await m.watched(); defer { watching.cancel() }
        let open = try (0..<2).map { let h = try FileHandle(forWritingTo: m.codex($0)); try h.seekToEnd(); return h }; defer { for h in open { try? h.close() } }
        let sent = Sent(), e = m.engine
        let late: [(String, Double)] = try await withThrowingTaskGroup(of: [(String, Double)].self) { g in
            g.addTask {
                var d = Dice(s: seed)
                for n in 0..<120 {
                    let w = "mark\(n)q", c = n % 5
                    if c < 3 { try m.append(m.say(w, claude: c), m.claude(c)) } else { try open[c - 3].write(contentsOf: Data(m.say(w, codex: c - 3).utf8)) }
                    sent.add(w); try await Task.sleep(for: .milliseconds(20 + d.next(120)))
                }
                sent.end(); return []
            }
            let home = m.home
            g.addTask {
                var d = Dice(s: seed &+ 77), n = 0
                while !sent.isOver {
                    // Another tool folder comes: the watch ends and begins anew with it.
                    n += 1; if n % 6 == 0 { try FileManager.default.createDirectory(at: home.appending(path: ".codex-\(n)/sessions"), withIntermediateDirectories: true) }
                    await withTaskGroup(of: Void.self) { t in for _ in 0..<1 + d.next(2) { t.addTask { await e.countUsage(deadline: 5) } } }; try await Task.sleep(for: .milliseconds(d.next(700)))
                }
                return []
            }
            for _ in 0..<3 { g.addTask {
                var out = [(String, Double)]()
                while let (w, at) = await sent.next() {
                    while try await !m.finds(w), ProcessInfo.processInfo.systemUptime - at < 12 { try await Task.sleep(for: .milliseconds(60)) }
                    out.append((w, ProcessInfo.processInfo.systemUptime - at))
                }
                return out
            } }
            return try await g.reduce(into: []) { $0 += $1 }
        }
        let t = late.map(\.1).sorted(); print(String(format: "ASKED seed %d: %d of 120, p50 %.3f s, p95 %.3f s, most %.3f s, over 2 s: %d", Int(seed), t.count, t[t.count / 2], t[t.count * 95 / 100], t.last!, t.filter { $0 > 2 }.count))
        #expect(late.count == 120); #expect(late.filter { $0.1 > 5 }.map(\.0) == [], "asked for and not found for five seconds")
    }
    /// What was written, for whoever asks: each word once, the newest first.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock(); private var all: [(String, Double)] = [], over = false
        func add(_ w: String) { lock.withLock { all.append((w, ProcessInfo.processInfo.systemUptime)) } }
        func end() { lock.withLock { over = true } }
        var isOver: Bool { lock.withLock { over } }
        func next() async -> (String, Double)? {
            while true {
                let (w, stop) = lock.withLock { (all.popLast(), over) }; if let w { return w }; if stop { return nil }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }
}
