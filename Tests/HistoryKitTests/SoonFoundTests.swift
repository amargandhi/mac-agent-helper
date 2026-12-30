import CoreServices
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private func soon(_ seconds: Double = 20, _ yes: () async throws -> Bool) async rethrows -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end { if try await yes() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return false
}
/// What was just said in a chat is found by the search that asks for it, and nothing is lost or doubled whatever happens to the file meanwhile.
@Suite(.serialized) struct SoonFoundTests {
    private func line(_ text: String, _ id: String, _ session: String = "s1", minute: Int = 1) -> String {
        #"{"type":"user","uuid":"\#(id)","sessionId":"\#(session)","turnOrigin":"human","timestamp":"2026-05-01T10:\#(String(format: "%02d", minute)):00.000Z","message":{"role":"user","content":"\#(text)"}}"#
    }
    /// The minute timer never comes in these tests, so only a question can have read it.
    private func watched(_ m: UsageMac) async throws -> Task<Void, Never> {
        await m.engine.recent(every: 3600); let t = Task { await m.engine.watchChats() }; #expect(await soon { await m.engine.watch != nil }); return t
    }
    private func finds(_ m: UsageMac, _ words: String, _ run: String = "s1") async throws -> Bool { try await m.engine.past(words, project: nil, skip: nil, limit: 3).contains { $0.run == run } }
    private func bodies(_ m: UsageMac) async throws -> [String] {
        try await m.context.db.run("SELECT f.body b FROM history_messages h JOIN history_fts f ON f.rowid=h.seq ORDER BY h.seq").compactMap { $0["b"]?.string }
    }

    @Test func aMessageIsFoundByTheSearchThatAsksForIt() async throws {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); while await m.engine.index(deadline: 60) > 0 {}
        let watching = try await watched(m); defer { watching.cancel() }
        // Codex keeps its chat open, Claude Code opens it for each line.
        let open = try FileHandle(forWritingTo: m.chats.appending(path: "a.jsonl")); defer { try? open.close() }; try open.seekToEnd()
        var took = [Double]()
        for i in 0..<20 {
            let t = ProcessInfo.processInfo.systemUptime; try open.write(contentsOf: Data((line("Count the lantern number\(i)x", "o\(i)") + "\n").utf8))
            #expect(try await soon { try await finds(m, "number\(i)x") }); took.append(ProcessInfo.processInfo.systemUptime - t)
            let u = ProcessInfo.processInfo.systemUptime; try m.write([line("Paint the violet door\(i)x", "n\(i)", "n\(i)")], "deep/\(i).jsonl")
            #expect(try await soon { try await !m.engine.search("door\(i)x", limit: 3).isEmpty }); took.append(ProcessInfo.processInfo.systemUptime - u)
        }
        for (what, first) in [("line added", 0), ("new chat", 1)] { let t = stride(from: first, to: took.count, by: 2).map { took[$0] }.sorted(); print(String(format: "FOUND %@: p50 %.3f s, most %.3f s of %d", what, t[t.count / 2], t.last!, t.count), t.map { Int($0 * 1000) }) }
        took.sort(); print(String(format: "FOUND after p50 %.3f s, p95 %.3f s, most %.3f s of %d", took[took.count / 2], took[took.count * 95 / 100], took.last!, took.count)); #expect(try await bodies(m).count == 41); #expect(try await m.engine.pastRead())
    }
    /// Five agents write while somebody types: only the first letter waits for what is new, and what was written before it is in its answer.
    @Test func whoeverTypesWaitsOnce() async throws {
        let m = try await UsageMac(); for c in 0..<5 { try m.write((0..<2000).map { line("Harbour lights \($0) in the chat w\(c)", "\(c)-\($0)", "w\(c)") }, "w\(c).jsonl") }; while await m.engine.index(deadline: 60) > 0 {}
        let watching = try await watched(m); defer { watching.cancel() }
        let writers = Task { var i = 0; while !Task.isCancelled { for c in 0..<5 { try m.append(line("Lantern w\(c)n\(i)x", "g\(c)-\(i)", "w\(c)") + "\n", "w\(c).jsonl"); try await Task.sleep(for: .milliseconds(80)) }; i += 1 } }; defer { writers.cancel() }
        func ms(_ t: Double) -> Double { (ProcessInfo.processInfo.systemUptime - t) * 1000 }
        var times = [[Double]](repeating: [], count: 8), reads = [Int]()
        for r in 0..<12 {
            try await Task.sleep(for: .seconds(2.2)); let before = await m.engine.askedReads
            let said = line("The zebra crossing number\(r)z", "z\(r)", "w\(r % 5)"); try m.append(said + "\n", "w\(r % 5).jsonl")
            for k in 0..<8 {
                let t = ProcessInfo.processInfo.systemUptime, found = try await finds(m, "zebra number\(r)z", "w\(r % 5)"); times[k].append(ms(t)); #expect(found, "ask \(k + 1) of round \(r)")
                try await Task.sleep(for: .milliseconds(120))
            }
            reads.append(await m.engine.askedReads - before)
            #expect(try String(contentsOf: m.chats.appending(path: "w\(r % 5).jsonl"), encoding: .utf8).split(separator: "\n").contains { $0 == said }, "the chat itself has the line of round \(r)")
        }
        for (k, t) in times.enumerated() { let s = t.sorted(); print(String(format: "TYPING ask %d: p50 %.1f ms, most %.1f ms of %d", k + 1, s[s.count / 2], s.last!, s.count)) }
        let all = times.joined().sorted(); print(String(format: "TYPING all: p50 %.1f ms, p95 %.1f ms, most %.1f ms of %d, reads a round", all[all.count / 2], all[all.count * 95 / 100], all.last!, all.count), reads)
        #expect(reads.allSatisfy { (1...3).contains($0) }, "one, and another each half second at most")
    }
    /// Going through everything takes hours the first time. New messages do not wait for it.
    @Test func aMessageIsFoundWhileOldChatsAreStillBeingRead() async throws {
        let m = try await UsageMac(); for i in 0..<400 { try m.write([line("Harbour lights \(i)", "a", "old\(i)")], "old\(i).jsonl"); try m.date("old\(i).jsonl", at("2026-01-01T00:00:00Z").addingTimeInterval(Double(i))) }; try await m.count()
        let watching = try await watched(m); defer { watching.cancel() }
        let slow = Task { await m.engine.index(deadline: 60, rest: 2000, count: false) }; defer { slow.cancel() }
        #expect(try await soon { try await m.context.db.run("SELECT 1 FROM sqlite_temp_master WHERE name='history_queue'").count == 1 })
        for i in 0..<10 { try m.append(line("Count the lantern number\(i)x", "o\(i)", "old7") + "\n", "old7.jsonl"); #expect(try await soon { try await finds(m, "lantern number\(i)x", "old7") }) }
        slow.cancel(); _ = await slow.value; while await m.engine.index(deadline: 60, rest: 0, count: false) > 0 {}
        #expect(try await m.context.db.run("SELECT 1 FROM history_messages GROUP BY run,mid HAVING count(*)>1").isEmpty); #expect(try await bodies(m).count == 410)
    }
    /// The slow reading and the one for new lines were at the same chat. The one that saves last must not put the place back.
    @Test func onlyTheFirstOfTwoReadingsOfAChatIsSaved() async throws {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); while await m.engine.index(deadline: 60) > 0 {}; let db = m.context.db, path = m.chats.appending(path: "a.jsonl").path
        func row() async throws -> [String: Database.Value]? { try await db.run("SELECT size,state FROM history_files WHERE path=?", [.text(path)]).first }
        let before = HistoryStore.Found(try await row()); try m.append(line("Fix the zebra crossing", "b") + "\n"); await m.engine.quick.group(.none)
        let roots = await m.engine.countedRoots(), file = try #require(UsageFiles.one(path, roots)).file; #expect(await m.engine.quick.read([file], until: .infinity, rest: 0).changed == 1); let after = HistoryStore.Found(try await row()); #expect(after != before)
        var late = Checkpoint(); late.id = "s1"; late.tool = "claude"; late.offset = 1
        let one = SavedChat(file: file, state: late, batch: Batch(), reset: true, complete: true, generation: try await db.get("records.change"), found: before)
        #expect(try await HistoryStore.save(db, one).outcome == .overtaken); #expect(try await HistoryStore.save(db, group: [one]) == [.overtaken]); #expect(HistoryStore.Found(try await row()) == after); #expect(try await bodies(m).count == 2)
    }
    /// A long chat is saved in parts. When another reading saves it in between, the quick one says that the chat is not finished.
    @Test func aLongChatThatWasOvertakenIsReadAgain() async throws {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); while await m.engine.index(deadline: 60) > 0 {}; let db = m.context.db, path = m.chats.appending(path: "a.jsonl").path
        try m.append((0..<3000).map { line("Lantern number\($0)x on the shelf", "n\($0)") + "\n" }.joined() + line("The zebra crossing", "z") + "\n")
        let roots = await m.engine.countedRoots(), file = try #require(UsageFiles.one(path, roots)).file, quick = await m.engine.quick
        let reading = Task { await quick.read([file], until: ProcessInfo.processInfo.systemUptime + 60, rest: 20) }
        #expect(try await soon { try await bodies(m).count > 200 })
        #expect(try await soon {
            guard let row = try await db.run("SELECT size,state FROM history_files WHERE path=?", [.text(path)]).first, case .blob(let d)? = row["state"] else { return false }
            var here = try JSONDecoder().decode(Checkpoint.self, from: d); here.identity &+= 1
            return try await HistoryStore.save(db, group: [SavedChat(file: file, state: here, batch: Batch(), reset: false, complete: false, generation: try await db.get("records.change"), found: HistoryStore.Found(row))]) == [.saved]
        })
        let r = await reading.value; #expect(r.left.map(\.url.path) == [path]); #expect(r.failures == 0); #expect(try await bodies(m).count < 3002, "overtaken in the middle")
        #expect(await quick.read(r.left, until: .infinity, rest: 0).left.isEmpty); let all = try await bodies(m); #expect(all.count == 3002); #expect(Set(all).count == 3002); #expect(all.last == "The zebra crossing")
    }
    /// A packed chat has to be opened and checked as a whole before its first line can be read. That is for the minute timer, not for somebody who waits.
    @Test func aPackedChatIsNotOpenedWhileSomebodyWaits() async throws {
        let m = try await UsageMac(), url = m.chats.appending(path: "p.jsonl.zst"); try PackedChatTests.frame(line("The zebra crossing", "z", "p") + "\n").write(to: url)
        final class Count: @unchecked Sendable { let lock = NSLock(); var n = 0; func add() { lock.withLock { n += 1 } } }
        let opened = Count(), quick = await m.engine.quick, roots = await m.engine.countedRoots(), file = try #require(UsageFiles.one(url.path, roots)).file; try await m.engine.prepare(); try await HistoryStore.prepare(m.context.db); await quick.beforeVerify { _ in opened.add() }
        for _ in 0..<3 { #expect(await quick.read([file], until: ProcessInfo.processInfo.systemUptime + 5, rest: 0, atMost: 4 << 20).left.count == 1) }; #expect(opened.n == 0); #expect(try await bodies(m).isEmpty)
        #expect(await quick.read([file], until: .infinity, rest: 0).left.isEmpty); #expect(opened.n == 1); #expect(try await bodies(m) == ["The zebra crossing"])
    }
    /// The timer can come while a long chat is still being read. What was written meanwhile has its turn after that, though nobody asks and nothing more is written.
    @Test func aChatWrittenDuringALongReadingIsReadAfterIt() async throws {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); while await m.engine.index(deadline: 60) > 0 {}
        await m.engine.recent(every: 0.3); let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; #expect(await soon { await m.engine.watch != nil })
        try m.write((0..<5000).map { line("Lantern number\($0)x on the shelf", "l\($0)", "long") }, "long.jsonl"); try await m.count()
        let long = Task { await m.engine.indexRecent(rest: 300) }; #expect(try await soon { try await bodies(m).count > 1 })
        try m.write([line("The zebra crossing", "z", "new")], "new.jsonl"); #expect(await soon { await m.engine.unread.keys.contains { $0.hasSuffix("new.jsonl") } }); #expect(await soon { await m.engine.soon == nil })
        #expect(try await !bodies(m).contains("The zebra crossing"), "the long chat is still being read"); long.cancel(); await long.value
        #expect(try await soon { try await bodies(m).contains("The zebra crossing") }); #expect(try await soon { try await bodies(m).count == 5002 }); #expect(await soon { await m.engine.unread.isEmpty })
    }
    private static let killed = "SOON_KILLED"
    /// In a process of its own: reads on until so many messages are saved, and a moment later the process is killed, between two parts or in the middle of one.
    static func readUntilKilled() async throws -> Never {
        let v = (ProcessInfo.processInfo.environment[killed] ?? "").split(separator: "|").map(String.init); try #require(v.count == 3)
        let m = try await UsageMac(in: URL(filePath: v[0])), n = Int64(v[1])!, late = UInt32(v[2])!; let look = try #require(try await m.context.db.reader())
        let reading = Task.detached { while await m.engine.index(deadline: 60, rest: 0, count: false) > 0 {} }
        let end = ProcessInfo.processInfo.systemUptime + 60
        while ProcessInfo.processInfo.systemUptime < end, (try? await look.run("SELECT count(*) n FROM history_messages").first?["n"]?.int) ?? 0 < n { usleep(300) }
        usleep(late); kill(getpid(), SIGKILL); await reading.value; while true { pause() }
    }
    @Test func aKilledHelperLosesAndDoublesNothing() async throws {
        let m = try await UsageMac(), db = m.context.db; for c in 0..<3 { try m.write((0..<3000).map { line("Lantern w\(c)n\($0)x on the shelf", "\(c)-\($0)", "w\(c)") }, "w\(c).jsonl") }; try await m.engine.prepare(); try await HistoryStore.prepare(db)
        var was = 0, between = 0
        for (i, n) in [1, 400, 1100, 2400, 3500, 5000, 6500].enumerated() {
            setenv(Self.killed, "\(m.folder.path)|\(n)|\(i * 900)", 1)
            await #expect(processExitsWith: .signal(SIGKILL)) { try await SoonFoundTests.readUntilKilled() }
            let now = try await bodies(m).count; #expect(now >= was, "nothing saved goes away"); if now > was, now < 9000 { between += 1 }; was = now
            #expect(try await db.run("SELECT 1 FROM history_messages GROUP BY run,mid HAVING count(*)>1").isEmpty); #expect(try await db.run("PRAGMA integrity_check").first?["integrity_check"]?.string == "ok")
        }
        print("KILLED in the middle \(between) of 7 times, \(was) of 9000 messages there after the last"); #expect(between >= 4)
        while await m.engine.index(deadline: 60, rest: 0, count: false) > 0 {}
        let all = try await bodies(m); #expect(all.count == 9000); #expect(Set(all).count == 9000); for c in 0..<3 { #expect(try await !m.engine.search("w\(c)n2999x", limit: 3).isEmpty) }
    }
    @Test func nothingIsLostOrDoubledWhateverHappensToTheFile() async throws {
        let m = try await UsageMac(); try m.write([line("First words", "a")]); while await m.engine.index(deadline: 60) > 0 {}
        let watching = try await watched(m); defer { watching.cancel() }
        // Asked for by the one word that no other line has: a search is also content with a line that has only some of the words.
        // Half a line is not a message yet.
        let half = line("Second words", "b") + "\n", cut = half.index(half.startIndex, offsetBy: 90); try m.append(String(half[..<cut])); _ = try await finds(m, "second"); #expect(try await bodies(m) == ["First words"])
        try m.append(String(half[cut...])); #expect(try await soon { try await finds(m, "second") }); #expect(try await bodies(m) == ["First words", "Second words"])
        // The clock went back before the next line, and the file has an older date than before.
        try m.append(line("Third words", "c", minute: 0) + "\n"); try m.date("a.jsonl", at("2026-02-01T00:00:00Z")); try await m.count(); await m.engine.indexRecent(rest: 0)
        #expect(try await soon { try await finds(m, "third") }); #expect(try await bodies(m).count == 3)
        // Another file by the same name, as sync leaves it, and then a shorter one.
        try m.write([line("First words", "a"), line("Second words", "b"), line("Third words", "c"), line("Fourth words", "d")], "new"); _ = try FileManager.default.replaceItemAt(m.chats.appending(path: "a.jsonl"), withItemAt: m.chats.appending(path: "new"))
        #expect(try await soon { try await finds(m, "fourth") }); #expect(try await bodies(m) == ["First words", "Second words", "Third words", "Fourth words"])
        try m.write([line("First words", "a"), line("Fifth words", "e")]); #expect(try await soon { try await finds(m, "fifth") }); #expect(try await soon { try await bodies(m) == ["First words", "Fifth words"] })
    }
    /// Several agents write to their chats at the same time while somebody searches, and the reading is stopped again and again.
    @Test func linesOfManyWritersAreEachFoundOnce() async throws {
        let m = try await UsageMac(); for c in 0..<6 { try m.write([line("Harbour lights", "start", "w\(c)")], "w\(c).jsonl") }; while await m.engine.index(deadline: 60) > 0 {}
        var watching = try await watched(m)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for c in 0..<6 { g.addTask { for i in 0..<60 { try m.append(line("Lantern w\(c)n\(i)x", "\(c)-\(i)", "w\(c)") + "\n", "w\(c).jsonl"); try await Task.sleep(for: .milliseconds(15)) } } }
            g.addTask { for _ in 0..<40 { _ = try? await m.engine.past("lantern", project: nil, skip: nil, limit: 9); await m.engine.indexRecent(rest: 0) } }
            try await g.waitForAll()
        }
        watching.cancel(); await watching.value; watching = try await watched(m); defer { watching.cancel() }
        #expect(try await soon { _ = try await finds(m, "lantern", "w1"); return try await bodies(m).count == 366 }); let all = try await bodies(m); #expect(Set(all).count == 361, "six begin alike"); #expect(all.count == 366)
        // Stopped after any line, a new helper goes on from what was saved.
        for c in 0..<6 { try m.append(line("Afterwards w\(c)", "end", "w\(c)") + "\n", "w\(c).jsonl") }; let again = HistoryEngine(m.context, roots: [m.chats], rest: 0); while await again.index(deadline: 60) > 0 {}
        #expect(try await bodies(m).count == 372)
    }
}
