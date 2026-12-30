import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private func soon(_ seconds: Double, _ yes: () async throws -> Bool) async rethrows -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end { if try await yes() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
    return false
}

/// What is left behind when something goes wrong for a while: it comes right by itself, once, and soon.
@Suite(.serialized) struct RecoveryTests {
    /// Another program holds the database while the last lines of the day are written, for longer than two tries. Once it is free they are counted within seconds:
    /// nobody has to write again for it, and it does not wait for the regular count.
    @Test func linesWrittenWhileTheDatabaseIsHeldAreCountedOnceItIsFree() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        #expect(await soon(8) { await m.engine.watch != nil })
        try await m.context.db.run("PRAGMA busy_timeout=50")        // each try gives up at once, as after its five seconds
        let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n"); try await Task.sleep(for: .seconds(11)); try await other.run("COMMIT")
        #expect(try await soon(20) { try await m.report().total.requests == 2 }, "They wait for the next line of anybody, or for the regular count.")
        // Whatever comes after that is counted too, and nothing twice.
        try m.append(reply("3", "2026-05-01T10:03:00Z") + "\n"); #expect(try await soon(8) { try await m.report().total.requests == 3 })
        #expect(try await m.report().total.tokens.output == 15)
    }

    /// The tries to count fail, because the database is held or the drive is full, while agents go on. The figures are then the last known ones and not all up to now,
    /// from the first try that failed until one that went well.
    @Test func figuresThatCannotBeBroughtUpToDateAreTheLastKnownOnes() async throws {
        let m = try await UsageMac(), day = UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), zone: "UTC"); try m.write([reply("1", "2026-05-01T10:00:00Z")]); #expect(await !m.engine.countUsage(deadline: 30))
        let whole = try await m.report(day, now: Date()).coverage; #expect(whole.covers(day.from ?? .distantPast, Date(), now: Date()))
        try await m.context.db.run("PRAGMA busy_timeout=50"); let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n"); _ = await m.engine.countUsage(deadline: 5)
        let behind = try await m.report(day, now: Date()); #expect(behind.total.requests == 1); #expect(!behind.coverage.covers(day.from ?? .distantPast, Date(), now: Date()), "One of two requests is there, and it says that it is all.")
        try await other.run("COMMIT"); _ = await m.engine.countUsage(deadline: 30)
        let again = try await m.report(day, now: Date()); #expect(again.total.requests == 2 && again.coverage.covers(day.from ?? .distantPast, Date(), now: Date()))
    }

    /// The same, and somebody asks: an answer after the database is free holds the lines that were written before.
    @Test func anAnswerAfterTheDatabaseWasHeldHoldsWhatWasWrittenMeanwhile() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        #expect(await soon(8) { await m.engine.watch != nil })
        let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n"); try await Task.sleep(for: .seconds(9)); try await other.run("COMMIT")
        await m.engine.readWaiting(isOnShow: true); #expect(try await m.report().total.requests == 2)
    }

    /// Agents write while no helper runs. The first count comes half a minute after a start: whoever asks before that hears that the figures are the last known ones.
    @Test func theFirstAnswerAfterAStartSaysThatItIsBehind() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n")
        let next = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "claude:default")], home: m.home, rest: 0)        // as after a start
        let q = UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), zone: "UTC")
        let first = try await next.usage(q, prices: nil, macs: [:], now: Date()); #expect(first.total.requests == 1 && first.coverage.macs.first?.state == .lastKnown)
        #expect(try await next.usagePage(after: 0, book: nil, limit: 100).coverage.filesLeft == 1)        // the other Macs hear it too
        await next.countUsage(deadline: 20); #expect(try await next.usagePage(after: 0, book: nil, limit: 100).coverage.filesLeft == 0)
        let then = try await next.usage(q, prices: nil, macs: [:], now: Date()); #expect(then.total.requests == 2 && then.coverage.macs.first?.state == .live)
    }

    /// The helper ends in the middle of a first reading, again and again. Each start goes on where the last one stopped, and at the end every request is there once.
    @Test func aCountThatIsCutOffAgainAndAgainEndsRight() async throws {
        let m = try await UsageMac(), chats = 12, each = 40
        for c in 0..<chats { try m.write((0..<each).map { reply("\(c)-\($0)", "2026-05-01T1\($0 / 60):\(String(format: "%02d", $0 % 60)):00Z", new: 7, session: "s\(c)") }, "c\(c).jsonl") }
        for _ in 0..<6 {        // each engine is new, as after a start, and is stopped at a different place
            let e = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "claude:default")], home: m.home, rest: 0), c = await e.usageCounter(), roots = await e.countedRoots()
            let t = Task { _ = try? await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0) }; try await Task.sleep(for: .milliseconds(3)); t.cancel(); await t.value
        }
        try await m.count(); let all = try await m.report().total
        #expect(all.requests == chats * each); #expect(all.tokens.output == chats * each * 5)
    }

    /// Half of a pictogram, as a program leaves it when it cuts a text to length, and bytes that are no text at all, as a damaged drive leaves them:
    /// the requests of such a chat count, and its other messages are found.
    @Test func aCutCharacterLosesNeitherTheRequestNorTheWords() async throws {
        let m = try await UsageMac(), half = #"Mend the gutter \ud83d and the roof"#
        try m.write([said(half), reply("1", "2026-05-01T10:00:00Z"), said("Then paint the shutter", "2026-05-01T10:01:00.000Z")])
        var odd = Data(said("Sweep the chimney", "2026-05-01T10:02:00.000Z").utf8); odd.replaceSubrange(odd.range(of: Data("Sweep".utf8))!, with: [0xff, 0xfe, 0x80, 0x20])
        odd.append(Data(("\n" + reply("2", "2026-05-01T10:03:00Z") + "\n" + said("At last the lantern", "2026-05-01T10:04:00.000Z") + "\n").utf8))
        let h = try FileHandle(forWritingTo: m.chats.appending(path: "a.jsonl")); try h.seekToEnd(); try h.write(contentsOf: odd); try h.close()
        try await m.count(); #expect(try await m.report().total.requests == 2)
        _ = await m.engine.index(deadline: 60)
        for word in ["gutter", "shutter", "lantern"] { #expect(try await m.engine.search(word, limit: 5).count == 1, "\(word)") }
    }

    // MARK: The first question after the trouble
    /// A program holds the database a moment longer than one try takes. Whoever asks first when it is free has the lines, however short ago the last try failed, and nothing
    /// else brings them: the regular tries come much later here. While it is held, asking costs next to nothing and nobody who only reads is held up by it.
    @Test(arguments: [0.0, 0.7, 2.5]) func theFirstQuestionAfterAHeldDatabaseHasTheLines(later: Double) async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); await m.engine.countAgain(after: 600)
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; #expect(await soon(8) { await m.engine.watch != nil })
        try await db.run("PRAGMA busy_timeout=50"); let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n"); #expect(await soon(8) { db.saving.failures.contains(.recentUsage) }); try await db.run("PRAGMA busy_timeout=5000")
        let read = await m.engine.usageCounter().bytesRead, began = ProcessInfo.processInfo.systemUptime; var n = 0
        while ProcessInfo.processInfo.systemUptime - began < 2 { await m.engine.readWaiting(isOnShow: false); n += 1; #expect(try await m.report().total.requests == 1) }
        #expect(n >= 3, "a question waited for the database"); #expect(await m.engine.usageCounter().bytesRead == read, "the chat was read although nothing could be saved")
        try await Task.sleep(for: .seconds(later)); try await other.run("COMMIT")
        await m.engine.readWaiting(isOnShow: false); #expect(try await m.report().total.requests == 2); #expect(db.saving.failures.isEmpty)
        try m.append(reply("3", "2026-05-01T10:03:00Z") + "\n"); #expect(try await soon(8) { try await m.report().total.requests == 3 }); #expect(try await m.report().total.tokens.output == 15)
    }
    /// The same on a full drive, where only a try can say whether there is room. Asking without a rest makes a few tries a second and no more.
    @Test func theFirstQuestionAfterAFullDriveHasTheLines() async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); await m.engine.countAgain(after: 600)
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; #expect(await soon(8) { await m.engine.watch != nil })
        let pages = try #require(try await db.run("PRAGMA page_count").first?.values.first?.int); try await db.run("PRAGMA max_page_count=\(pages)")
        let lines = (0..<900).map { reply("n\($0)", "2026-05-01T11:\(String(format: "%02d", $0 / 60)):\(String(format: "%02d", $0 % 60))Z", session: "s\($0 % 9)") }.joined(separator: "\n") + "\n"
        try m.append(lines); #expect(await soon(8) { db.saving.failures.contains(.recentUsage) })
        let c = await m.engine.usageCounter(), read = await c.bytesRead, began = ProcessInfo.processInfo.systemUptime
        let e = m.engine; await withTaskGroup(of: Void.self) { g in for _ in 0..<8 { g.addTask { while ProcessInfo.processInfo.systemUptime - began < 3 { await e.readWaiting(isOnShow: false) } } } }
        let tries = Double(await c.bytesRead - read) / Double(lines.utf8.count); #expect(tries > 1 && tries < 18, "\(tries) tries in three seconds"); #expect(try await m.report().total.requests == 1)
        try await db.run("PRAGMA max_page_count=1000000"); await m.engine.readWaiting(isOnShow: false)
        #expect(try await m.report().total.requests == 901); #expect(try await m.report().total.tokens.output == 901 * 5); #expect(db.saving.failures.isEmpty)
    }
    /// And for finding: the first search after it finds the words.
    @Test(arguments: [true, false]) func theFirstSearchAfterTheTroubleFindsTheWords(isFull: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([said("Count the lantern")]); while await m.engine.index(deadline: 60) > 0 {}
        await m.engine.countAgain(after: 600); await m.engine.recent(every: 3600)
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; #expect(await soon(8) { await m.engine.watch != nil })
        let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await db.run("PRAGMA busy_timeout=50")
        if isFull { let pages = try #require(try await db.run("PRAGMA page_count").first?.values.first?.int); try await db.run("PRAGMA max_page_count=\(pages)") } else { try await other.run("BEGIN IMMEDIATE") }
        try m.append((0..<60).map { said("Mend the violet net number \($0) " + String(repeating: "and the oar \($0) ", count: 60), "2026-05-01T09:\(10 + $0 / 60):\(String(format: "%02d", $0 % 60)).000Z") }.joined(separator: "\n") + "\n")
        #expect(try await soon(8) { _ = try? await m.engine.search("violet", limit: 5); return await m.engine.cannotRead })
        for _ in 0..<3 { #expect(try await m.engine.search("violet", limit: 5).isEmpty); #expect(try await !m.engine.pastRead(), "nothing found is called the whole answer") }
        if isFull { try await db.run("PRAGMA max_page_count=1000000") } else { try await other.run("COMMIT") }
        #expect(try await m.engine.search("violet", limit: 100).count == 60); #expect(await !m.engine.cannotRead); #expect(db.saving.failures.isEmpty)
    }
    /// An agent and the app ask at the same moment, just after it: both find the words, not only the one that came first.
    @Test(arguments: [true, false]) func allWhoSearchTogetherAfterTheTroubleFindTheWords(isFull: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([said("Count the lantern")]); while await m.engine.index(deadline: 60) > 0 {}
        await m.engine.countAgain(after: 600); await m.engine.recent(every: 3600)
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; #expect(await soon(8) { await m.engine.watch != nil })
        let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await db.run("PRAGMA busy_timeout=50")
        if isFull { let pages = try #require(try await db.run("PRAGMA page_count").first?.values.first?.int); try await db.run("PRAGMA max_page_count=\(pages)") } else { try await other.run("BEGIN IMMEDIATE") }
        try m.append((0..<60).map { said("Mend the violet net number \($0) " + String(repeating: "and the oar \($0) ", count: 60), "2026-05-01T09:\(10 + $0 / 60):\(String(format: "%02d", $0 % 60)).000Z") }.joined(separator: "\n") + "\n")
        #expect(try await soon(8) { _ = try? await m.engine.search("violet", limit: 5); return await m.engine.cannotRead })
        if isFull { try await db.run("PRAGMA max_page_count=1000000") } else { try await other.run("COMMIT") }
        let e = m.engine, found = try await withThrowingTaskGroup(of: Int.self) { g in for _ in 0..<6 { g.addTask { try await e.search("violet", limit: 100).count } }; return try await g.reduce(into: [Int]()) { $0.append($1) } }
        #expect(found == Array(repeating: 60, count: 6)); #expect(db.saving.failures.isEmpty)
    }

    // MARK: Nothing is taken for saved that is not
    /// The first lines after a start come while the database is held, so not even the tables can be made ready. They wait like any others.
    @Test func linesHeardBeforeTheTablesAreReadyAreNotLost() async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n")
        let next = UsageCounter(db: db, me: "one", title: "One", home: m.home), file = try #require(UsageFiles.one(m.chats.appending(path: "a.jsonl").path, [UsageRoot(url: m.chats, folder: "claude:default")]))
        try await db.run("PRAGMA busy_timeout=50"); let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        await #expect(throws: Database.SQLError.self) { try await next.changed([file]) }; #expect(await next.cannotSave); #expect(db.saving.failures.contains(.recentUsage))
        await #expect(throws: Database.SQLError.self) { try await next.count([UsageRoot(url: m.chats, folder: "claude:default")], until: ProcessInfo.processInfo.systemUptime + 10, rest: 0) }
        #expect(await next.hasFailed); #expect(await next.isBehind); #expect(db.saving.failures.contains(.usageCount), "a count that could not even begin is a failure too")
        try await other.run("COMMIT"); try await next.changed([]); #expect(try await m.report().total.requests == 2, "the lines were forgotten"); #expect(await !next.cannotSave)
        #expect(db.saving.failures == [.usageCount]); while try await next.count([UsageRoot(url: m.chats, folder: "claude:default")], until: ProcessInfo.processInfo.systemUptime + 60, rest: 0) {}
        #expect(db.saving.failures.isEmpty); #expect(try await m.report().total.requests == 2)
    }
    /// The count that reads new lines in between is stopped at any moment. The next reading has them, without another look at everything.
    @Test func aLineOfAStoppedReadingIsStillRead() async throws {
        let m = try await UsageMac(); try m.write([reply("0", "2026-05-01T10:00:00Z")]); try await m.count(); let c = await m.engine.usageCounter(), roots = [UsageRoot(url: m.chats, folder: "claude:default")]; var lost: [Int] = []
        for i in 1...150 {
            try m.append(reply("\(i)", "2026-05-01T10:\(String(format: "%02d", i / 60)):\(String(format: "%02d", i % 60))Z") + "\n"); let file = try #require(UsageFiles.one(m.chats.appending(path: "a.jsonl").path, roots))
            let t = Task { try await c.changed([file]) }; try await Task.sleep(for: .microseconds(i * 13)); t.cancel(); _ = await t.result
            try await c.changed([]); if try await m.report().total.requests != i + 1 { lost.append(i); try await m.count() }
        }
        #expect(lost.isEmpty, "stopped \(lost.count) times of 150 and lost")
    }
    /// The same, but stopped in each single piece of its work in turn, so that no moment is left to chance.
    @Test func aReadingStoppedInAnyPieceOfItsWorkIsReadAgain() async throws {
        final class Stop: @unchecked Sendable {
            private let lock = NSLock(); private var calls = 0, at = 0, stop: (@Sendable () -> Void)?
            var asked: Int { lock.withLock { calls } }
            func set(_ n: Int, _ f: (@Sendable () -> Void)?) { lock.withLock { calls = 0; at = n; stop = f } }
            func ask() { lock.withLock { calls += 1; return calls == at ? stop : nil }?() }
        }
        let m = try await UsageMac(), stop = Stop(); try m.write([reply("0", "2026-05-01T10:00:00Z")]); try await m.count(); let roots = [UsageRoot(url: m.chats, folder: "claude:default")]
        let c = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home, steady: Steady(limit: 60) { stop.ask() }); var wanted = 1, pieces = 0
        func write() throws -> (file: TranscriptFile, folder: String) {
            try m.append(reply("\(wanted)", "2026-05-01T10:01:\(String(format: "%02d", wanted))Z") + "\n"); wanted += 1; return try #require(UsageFiles.one(m.chats.appending(path: "a.jsonl").path, roots))
        }
        let first = try write(); stop.set(0, nil); try await c.changed([first]); pieces = stop.asked; #expect(pieces >= 2); #expect(try await m.report().total.requests == wanted)
        for n in 1...pieces {
            let file = try write(), (go, begin) = AsyncStream.makeStream(of: Void.self), t = Task { for await _ in go { break }; try await c.changed([file]) }
            stop.set(n) { t.cancel() }; begin.yield(); _ = await t.result; #expect(t.isCancelled && stop.asked >= n, "the reading was not stopped in piece \(n)"); stop.set(0, nil)
            try await c.changed([]); let found = try await m.report().total.requests; #expect(found == wanted, "stopped in piece \(n) of \(pieces), \(wanted - found) not read")
            if found != wanted { try await m.count() }
        }
    }
    /// A chat with thousands of messages is saved in parts, and the drive is full. That is not the chat's fault, and the look that met it says that it could not save.
    /// It says so until something is really saved: a look that was stopped, or that had no time, saves nothing.
    @Test func aLongChatOnAFullDriveCouldNotBeSaved() async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([said("Count the lantern")]); while await m.engine.index(deadline: 60) > 0 {}; #expect(db.saving.failures.isEmpty)
        try m.write((0..<1200).map { said("Mend the violet net number \($0) " + String(repeating: "and the oar \($0) ", count: 20), "2026-05-01T1\($0 / 600):\(String(format: "%02d", $0 / 10 % 60)):\(String(format: "%02d", $0 % 10)).000Z").replacingOccurrences(of: "\"s1\"", with: "\"s2\"") }, "long.jsonl"); try await m.count()
        let pages = try #require(try await db.run("PRAGMA page_count").first?.values.first?.int); try await db.run("PRAGMA max_page_count=\(pages + 8)")
        _ = await m.engine.index(deadline: 60); #expect(await m.engine.couldNotSave); #expect(db.saving.failures.contains(.history))
        let stopped = Task { await m.engine.index(deadline: 60) }; stopped.cancel(); _ = await stopped.value; #expect(db.saving.failures.contains(.history), "a look that was stopped has saved nothing")
        _ = await m.engine.index(deadline: 0.000_01); #expect(db.saving.failures.contains(.history), "nor has one without time")
        try await db.run("PRAGMA max_page_count=1000000"); while await m.engine.index(deadline: 60) > 0 {}
        #expect(await !m.engine.couldNotSave); #expect(!db.saving.failures.contains(.history)); #expect(try await db.run("SELECT count(*) n FROM history_messages").first?["n"]?.int == 1201)
        #expect(try await m.engine.search("violet", limit: 5000).count == 1200)
    }
    /// Two files hold one chat, and the newer one is what is found. Then a backup is put back over it, with its old date: now the other is the newer one, and its words are found.
    @Test func aCopyIsFoundAgainWhenTheNewerOneIsPutBackToAnOlderDate() async throws {
        let m = try await UsageMac(), e = m.engine, now = Date(); func all() async throws -> [Int] { while await e.index(deadline: 60) > 0 {}; var n: [Int] = []; for w in ["violet", "amber", "copper"] { n.append(try await e.search(w, limit: 5).count) }; return n }
        try m.write([said("Mend the violet net"), said("Mend the amber oar", "2026-05-01T09:01:00.000Z")], "copy.jsonl"); try m.date("copy.jsonl", now - 600)
        try m.write([said("Mend the violet net"), said("Mend the amber oar", "2026-05-01T09:01:00.000Z"), said("Mend the copper bell", "2026-05-01T09:02:00.000Z")]); try m.date("a.jsonl", now - 300); #expect(try await all() == [1, 1, 1])
        try m.write([said("Mend the violet net")]); try m.date("a.jsonl", now - 900); #expect(try await all() == [1, 1, 0], "the newer of the two files that are there")
        // And one that goes on from there is the newest again.
        try m.append(said("Mend the copper bell", "2026-05-01T09:03:00.000Z") + "\n"); #expect(try await all() == [1, 0, 1])
        // Cut short, and then put back whole with its old date: it only seems to have grown.
        try m.write([said("Mend the violet net")]); try m.date("a.jsonl", now); #expect(try await all() == [1, 0, 0])
        try m.write([said("Mend the violet net"), said("Mend the copper bell", "2026-05-01T09:03:00.000Z")]); try m.date("a.jsonl", now - 1200); #expect(try await all() == [1, 1, 0])
    }
    /// The drive takes nothing more, for a reason that is neither a full drive nor another program: it has become one that can only be read. That is a failed save too.
    @Test func aDatabaseThatCanOnlyBeReadCouldNotSave() async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([said("Count the lantern")]); while await m.engine.index(deadline: 60) > 0 {}; #expect(db.saving.failures.isEmpty)
        try m.write([said("Mend the violet net").replacingOccurrences(of: "\"s1\"", with: "\"s2\"")], "b.jsonl"); try await db.run("PRAGMA query_only=1")
        _ = await m.engine.index(deadline: 60); #expect(await m.engine.couldNotSave); #expect(db.saving.failures.contains(.history))
        try await db.run("PRAGMA query_only=0"); while await m.engine.index(deadline: 60) > 0 {}; #expect(await !m.engine.couldNotSave); #expect(!db.saving.failures.contains(.history))
        #expect(try await m.engine.search("violet", limit: 5).count == 1)
    }
    /// The other way round: a look that is only stopped, on a Mac where nothing is wrong, is no failure.
    @Test func aLookThatIsStoppedIsNoFailure() async throws {
        let m = try await UsageMac(), db = m.context.db; for i in 0..<40 { try m.write((0..<40).map { said("Paint the wall \(i) \($0)", "2026-05-01T10:00:\(10 + $0).000Z").replacingOccurrences(of: "\"s1\"", with: "\"s\(i)\"") }, "c\(i).jsonl") }
        for ms in stride(from: 0, to: 60, by: 3) {
            let t = Task { await m.engine.index(deadline: 60) }; try await Task.sleep(for: .milliseconds(ms)); t.cancel(); _ = await t.value; #expect(db.saving.failures.isEmpty, "stopped after \(ms) ms")
        }
        while await m.engine.index(deadline: 60) > 0 {}; #expect(try await db.run("SELECT count(*) n FROM history_messages").first?["n"]?.int == 1600)
    }
}
