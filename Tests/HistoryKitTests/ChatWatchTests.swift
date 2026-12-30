import CoreServices
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// A drive that does not answer until it is let go. It counts how often it was asked.
private final class StuckDrive: @unchecked Sendable {
    private let lock = NSLock(), gate = DispatchSemaphore(value: 0); private var n = 0
    let path: String; init(_ p: String) { path = p }
    var asked: Int { lock.withLock { n } }
    func exists(_ p: String) -> Bool { guard p == path else { return FileManager.default.fileExists(atPath: p) }; lock.withLock { n += 1 }; gate.wait(); return true }
    func letGo() { for _ in 0..<50 { gate.signal() } }
}
private func soon(_ seconds: Double = 8, _ yes: () async throws -> Bool) async rethrows -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end { if try await yes() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return false
}

@Suite(.serialized) struct ChatWatchTests {
    @Test func aStuckFolderIsAskedOnceAndCostsOnlyItsOwnChats() async throws {
        let stuck = StuckDrive("/made-up/stuck"), work = FolderWork(exists: stuck.exists); defer { stuck.letGo() }
        #expect(await work.ask(stuck.path, within: 0.02) { stuck.exists(stuck.path) } == nil); #expect(await soon(60) { stuck.asked == 1 })        // on a busy Mac the question itself starts late
        for _ in 0..<10 { #expect(await work.ask(stuck.path, within: 0.02) { stuck.exists(stuck.path) } == nil) }
        #expect(stuck.asked == 1)
        #expect(await work.ask("/made-up/other", within: 60) { 7 } == 7)
        stuck.letGo(); #expect(await soon(60) { await work.ask(stuck.path, within: 5) { true } == true })
    }

    @Test func aFolderThatDoesNotAnswerIsAGapAndNotEmpty() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); let c = await m.engine.usageCounter()
        try await c.count([UsageRoot(url: m.chats, folder: "claude:default"), UsageRoot(url: URL(fileURLWithPath: "/made-up/stuck"), folder: "claude:default", stuck: true)], until: .infinity, rest: 0)
        #expect(try await m.report().total.requests == 1); #expect(try await c.coverage().notRead > 0)
    }

    @Test func aLinkedFolderReachedTwiceIsCountedOnce() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); let second = m.folder.appending(path: "again"); try FileManager.default.createSymbolicLink(at: second, withDestinationURL: m.chats)
        let c = await m.engine.usageCounter(); try await c.count([UsageRoot(url: m.chats, folder: "claude:default"), UsageRoot(url: second, folder: "claude:default")], until: .infinity, rest: 0)
        #expect(try await m.report().total.requests == 1); #expect(try await m.context.db.run("SELECT path FROM usage_file").count == 1)
    }

    @Test func aNewLineIsCountedWithinAMoment() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        #expect(await soon { await m.engine.watch != nil })
        // One chat stays open, as Codex keeps its own.
        let open = try FileHandle(forWritingTo: m.chats.appending(path: "a.jsonl")); defer { try? open.close() }; try open.seekToEnd()
        for i in 2...4 {
            let t = ProcessInfo.processInfo.systemUptime; try open.write(contentsOf: Data((reply("\(i)", "2026-05-01T10:0\(i):00Z") + "\n").utf8))
            #expect(try await soon { try await m.report().total.requests == i }); print("new line counted after", ProcessInfo.processInfo.systemUptime - t)
        }
        // A new chat is found too, and one inside a new folder.
        try m.write([reply("9", "2026-05-01T11:00:00Z", session: "s2")], "deep/er/b.jsonl")
        #expect(try await soon { try await m.report().total.requests == 5 })
    }

    /// While nobody asks, lines are gathered for longer. An answer still holds every line that was written before it was asked for.
    @Test func whatWaitsIsCountedBeforeAnAnswer() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); await m.engine.unseen(gap: 600)
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        #expect(await soon { await m.engine.watch != nil })
        try m.append(reply("2", "2026-05-01T10:02:00Z") + "\n"); #expect(await soon { await m.engine.gap != nil })       // something was read, and now it rests for long
        try m.append(reply("3", "2026-05-01T10:03:00Z") + "\n"); try await Task.sleep(for: .seconds(5)); #expect(try await m.report().total.requests < 3)
        await m.engine.readWaiting(isOnShow: false); #expect(try await m.report().total.requests == 3)
        // Somebody looks: from then on a line is counted within a few seconds again.
        try m.append(reply("4", "2026-05-01T10:04:00Z") + "\n"); try await Task.sleep(for: .seconds(4)); await m.engine.readWaiting(isOnShow: true); #expect(try await m.report().total.requests == 4)
        try m.append(reply("5", "2026-05-01T10:05:00Z") + "\n"); #expect(try await soon { try await m.report().total.requests == 5 })
    }

    /// More chats than are kept open once pushed each other out for ever: each one that was opened again was taken for written to.
    @Test func quietChatsWakeNobodyHoweverManyThereAre() async throws {
        let m = try await UsageMac(); for i in 0..<300 { try m.write([reply("\(i)", "2026-05-01T10:00:00Z", session: "s\(i)")], "c\(i).jsonl") }; try await m.count()
        let roots = await m.engine.countedRoots(), w = try #require(await ChatWatch.start(roots, FolderWork(), since: FSEventsGetCurrentEventId())); defer { _ = w.stop() }
        let files = (0..<300).compactMap { UsageFiles.one(m.chats.appending(path: "c\($0).jsonl").path, roots)?.file }; #expect(files.count == 300)
        for some in [65, 300, 300, 300] { w.follow(Array(files.prefix(some))); #expect(w.followed.count == ChatWatch.mostOpen); #expect(w.take().names.isEmpty) }
        // One that has grown since it was looked at is news. It is not told twice.
        let name = m.chats.appending(path: "c7.jsonl").path; try m.date("c7.jsonl", Date().addingTimeInterval(9)); let before = try #require(UsageFiles.one(name, roots)).file
        try m.append(reply("a", "2026-05-01T10:01:00Z") + "\n", "c7.jsonl"); try m.date("c7.jsonl", Date().addingTimeInterval(9)); w.follow([before])
        #expect(await soon { w.take().names.contains(name) }); let now = try #require(UsageFiles.one(name, roots)).file; w.follow([now]); try await Task.sleep(for: .seconds(ChatWatch.gathers + 1)); _ = w.take()
        w.follow([now] + files); #expect(w.take().names.isEmpty); #expect(w.followed.count == ChatWatch.mostOpen)
    }
    /// A chat that is kept open wakes the helper once, however much is written before its name is taken. Whoever asks gets it without waiting for macOS.
    @Test func manyLinesOfAnOpenChatAreOneWake() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); let roots = await m.engine.countedRoots(), name = m.chats.appending(path: "a.jsonl").path
        let w = try #require(await ChatWatch.start(roots, FolderWork(), since: FSEventsGetCurrentEventId())); defer { _ = w.stop() }
        final class Count: @unchecked Sendable { let lock = NSLock(); var n = 0 }; let wakes = Count(), heard = Task { for await _ in w.wakes { wakes.lock.withLock { wakes.n += 1 } } }; defer { heard.cancel() }
        w.follow([try #require(UsageFiles.one(name, roots)).file]); _ = w.take(); try await Task.sleep(for: .seconds(ChatWatch.gathers + 0.5)); _ = w.take(); wakes.lock.withLock { wakes.n = 0 }
        let open = try FileHandle(forWritingTo: URL(filePath: name)); defer { try? open.close() }; try open.seekToEnd()
        for i in 0..<100 { try open.write(contentsOf: Data((reply("x\(i)", "2026-05-01T10:01:00Z") + "\n").utf8)); try await Task.sleep(for: .milliseconds(5)) }
        #expect(wakes.lock.withLock { wakes.n } == 1); #expect(w.take().names == [name])
        // From then on it is heard again.
        try open.write(contentsOf: Data("\n".utf8)); #expect(await soon { w.take().names == [name] })
        try open.write(contentsOf: Data("\n".utf8)); #expect(await w.takeNow(FolderWork()).names == [name])
    }

    @Test func aHalfWrittenLineIsCountedOnceItIsWhole() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        #expect(await soon { await m.engine.watch != nil })
        let line = Array((reply("2", "2026-05-01T10:01:00Z") + "\n").utf8), open = try FileHandle(forWritingTo: m.chats.appending(path: "a.jsonl")); defer { try? open.close() }; try open.seekToEnd()
        try open.write(contentsOf: Data(line[..<200])); try await Task.sleep(for: .milliseconds(1500)); #expect(try await m.report().total.requests == 1)
        try open.write(contentsOf: Data(line[200...])); #expect(try await soon { try await m.report().total.requests == 2 })
    }

    @Test func watchingAndCountingTogetherGiveTheSameTotal() async throws {
        let m = try await UsageMac(); let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        for i in 0..<60 { try m.write([], "c\(i % 6).jsonl", end: "") }
        #expect(await soon { await m.engine.watch != nil })
        for i in 0..<60 { try m.append(reply("\(i)", "2026-05-01T10:00:\(String(format: "%02d", i))Z", session: "s\(i % 6)") + "\n", "c\(i % 6).jsonl"); if i % 15 == 0 { try await m.count() } }
        try await m.count(); let t = try await m.report().total
        #expect(t.requests == 60 && t.tokens.output == 300)
    }

    @Test func aLineThatComesWhileACountEndsIsNotLeft() async throws {
        let m = try await UsageMac(), c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(); try m.write([], end: "")
        for i in 1...60 {
            try m.append(reply("\(i)", "2026-05-01T10:00:\(String(format: "%02d", i - 1))Z") + "\n"); let file = try #require(UsageFiles.one(m.chats.appending(path: "a.jsonl").path, roots))
            async let whole = c.count(roots, until: .infinity, rest: 0); try await c.changed([file]); _ = try await whole
            #expect(try await m.context.db.run("SELECT count(*) n FROM usage_request").first?["n"]?.int == Int64(i))
        }
    }

    @Test func everyLineOfManyOpenChatsIsCounted() async throws {
        let m = try await UsageMac(); for i in 0..<20 { try m.write([], "old\(i).jsonl", end: "") }; try await m.count()
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        #expect(await soon { await m.engine.watch != nil })
        // Each chat stays open, half of them start while this runs, and nothing but the watch counts them.
        var open: [FileHandle] = []; defer { for h in open { try? h.close() } }
        for i in 0..<20 { open.append(try FileHandle(forWritingTo: m.chats.appending(path: "old\(i).jsonl"))) }
        for n in 0..<400 {
            if n % 20 == 0 { let name = "day\(n / 100)/new\(n).jsonl"; try m.write([], name, end: ""); open.append(try FileHandle(forWritingTo: m.chats.appending(path: name))) }
            let i = (n * 7) % open.count; try open[i].write(contentsOf: Data((reply("\(n)", "2026-05-01T10:00:00Z", session: "s\(i)") + "\n").utf8)); try await Task.sleep(for: .milliseconds(10))
        }
        #expect(open.count == 40); _ = try await soon(20) { try await m.report().total.requests == 400 }; #expect(try await m.report().total.requests == 400)
    }

    @Test func aChatIsFoundSoonAfterItChanges() async throws {
        let m = try await UsageMac(); try m.write([said("Harbour lights", "2026-05-01T09:59:00.000Z"), reply("1", "2026-05-01T10:00:00Z")]); while await m.engine.index(deadline: 60) > 0 {}
        await m.engine.recent(every: 0.5); let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; #expect(await soon { await m.engine.watch != nil })
        try m.append(said("Fix the zebra crossing", "2026-05-01T10:01:00.000Z") + "\n"); #expect(try await soon { try await m.engine.past("zebra crossing", project: nil, skip: nil, limit: 3).map(\.run) == ["s1"] })
        try m.write([said("Paint the violet door", "2026-05-01T10:02:00.000Z").replacingOccurrences(of: "\"s1\"", with: "\"s2\"")], "deep/new.jsonl"); #expect(try await soon { try await !m.engine.search("violet door", limit: 3).isEmpty })
    }
    /// One on a drive in another Mac is not watched. The count finds it, and what is counted is read next.
    @Test func whatWasCountedAndNotReadIsReadNextAndSaidUntilThen() async throws {
        let m = try await UsageMac(); try m.write([said("Harbour lights", "2026-05-01T09:59:00.000Z"), reply("1", "2026-05-01T10:00:00Z")]); while await m.engine.index(deadline: 60) > 0 {}; #expect(try await m.engine.pastRead())
        try m.write([said("Fix the zebra crossing", "2026-05-01T10:01:00.000Z").replacingOccurrences(of: "\"s1\"", with: "\"s2\"")], "b.jsonl"); try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: m.chats.appending(path: "b.jsonl").path)
        try await m.count(); #expect(try await m.engine.pastRead() == false, "a chat of ten minutes ago is not in what can be found")
        await m.engine.indexRecent(); #expect(try await m.engine.pastRead()); #expect(try await m.engine.past("zebra crossing", project: nil, skip: nil, limit: 3).map(\.run) == ["s2"])
    }
    /// 0 would mean that nothing is left to do, so the look at everything waits for a short one and is never skipped for it.
    @Test func aLookAtEverythingIsNotSkippedForTheNewestOnes() async throws {
        let m = try await UsageMac(); for i in 0..<40 { try m.write([said("Harbour lights", "2026-05-01T09:59:00.000Z").replacingOccurrences(of: "\"s1\"", with: "\"s\(i)\"")], "\(i).jsonl") }; try await m.count()
        async let short: Void = m.engine.indexRecent(); try await Task.sleep(for: .milliseconds(1)); _ = await m.engine.index(deadline: 60); #expect(await m.engine.passDone()); await short
    }
    /// Whether every chat was looked at does not depend on one that never stops growing.
    @Test func aPassIsDoneAlsoWhileAChatGrows() async throws {
        let m = try await UsageMac(); #expect(await m.engine.passDone() == false); try m.write([reply("1", "2026-05-01T10:00:00Z")]); #expect(await m.engine.index(deadline: 60) > 0); #expect(await m.engine.passDone())
    }
    /// A name that could hold a login or an address is not opened, whichever way it is found.
    @Test func aChatInAFolderNamedLikeAnAddressIsNotReadForFinding() async throws {
        let m = try await UsageMac(); for (i, n) in ["sam@example.com/a.jsonl", "tokens/b.jsonl", "fine/c.jsonl"].enumerated() { try m.write([said("Fix the zebra crossing", "2026-05-01T10:01:00.000Z").replacingOccurrences(of: "\"s1\"", with: "\"s\(i)\"")], n) }
        while await m.engine.index(deadline: 60) > 0 {}; await m.engine.indexRecent(); #expect(try await m.engine.past("zebra crossing", project: nil, skip: nil, limit: 9).map(\.run) == ["s2"]); #expect(try await m.engine.pastRead(), "what is never read is not said to be waiting")
    }

    @Test func onlyChatsAreReadWhenAFileChanges() async throws {
        let m = try await UsageMac(), roots = [UsageRoot(url: m.chats, folder: "claude:default")]; func one(_ n: String) -> Bool { UsageFiles.one(m.chats.appending(path: n).path, roots) != nil }
        for n in ["a.jsonl", "auth.json", "my-token.jsonl", "secrets/a.jsonl", "chunks/a.jsonl", "notes.txt"] { try m.write(["{}"], n) }
        try FileManager.default.createSymbolicLink(at: m.chats.appending(path: "link.jsonl"), withDestinationURL: m.chats.appending(path: "a.jsonl"))
        #expect(one("a.jsonl")); for n in ["auth.json", "my-token.jsonl", "secrets/a.jsonl", "chunks/a.jsonl", "notes.txt", "link.jsonl", "gone.jsonl"] { #expect(!one(n), "\(n)") }
        #expect(UsageFiles.one("/elsewhere/a.jsonl", roots) == nil)
    }

    @Test func theAnswerDoesNotWaitForADriveThatHangs() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        let stuck = StuckDrive(m.chats.path), work = FolderWork(exists: stuck.exists); defer { stuck.letGo() }
        let c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(); let holding = Task { await work.ask(m.chats.path, within: 30) { stuck.exists(stuck.path) } }
        #expect(await soon { stuck.asked == 1 })
        let counting = Task { try await c.count(roots, until: .infinity, rest: 0, folders: work) }
        let t = ProcessInfo.processInfo.systemUptime; #expect(try await m.report().total.requests == 1); #expect(try await !m.engine.usagePage(after: 0, book: "", limit: 10).rows.isEmpty)
        #expect(ProcessInfo.processInfo.systemUptime - t < 5); stuck.letGo(); _ = try await counting.value; _ = await holding.value
        #expect(try await m.report().total.requests == 1)
    }
}
