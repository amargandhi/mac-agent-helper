import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private func soon(_ seconds: Double = 20, _ yes: () async throws -> Bool) async rethrows -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end { if try await yes() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
    return false
}

/// While macOS tells of every change in a folder of chats, a count with nothing new asks only for the few that were written to last. What nobody told of is still found.
@Suite(.serialized) struct QuietCountTests {
    /// 100 chats of last month in ten folders. The newest 64 are asked for at every count.
    private static func made(_ folder: String = "claude:default") async throws -> UsageMac {
        let m = try await UsageMac(folderName: folder); let old = Date().addingTimeInterval(-30 * 86400)
        for i in 0..<100 { let n = name(i); try m.write([line("q\(i)", i)], n); try m.date(n, old.addingTimeInterval(Double(i) * 60)) }
        try await Task.sleep(for: .seconds(ChatWalk.settles + 0.2)); return m
    }
    private static func name(_ i: Int) -> String { "p\(i % 10)/q\(i).jsonl" }
    private static func line(_ id: String, _ session: Int) -> String { reply(id, "2026-11-20T10:00:00Z", session: "q\(session)") }
    private static let few = 1 + ChatWatch.mostOpen, all = 110
    private static func count(_ m: UsageMac, _ told: Bool = true) async throws {
        _ = try await m.engine.usageCounter().count(m.engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, past: false, news: told ? ChatNews(told: [m.chats.path]) : nil)
    }
    private static func requests(_ m: UsageMac) async throws -> Int { try await m.report().total.requests }

    @Test func aCountWithNothingNewDoesNotAskForEveryChat() async throws {
        let m = try await Self.made(), c = await m.engine.usageCounter()
        try await Self.count(m); #expect(await c.looked == (Self.all, 11)); #expect(try await Self.requests(m) == 100); let before = try await c.coverage(), newest = await c.newest.map(\.url.path)
        try await Task.sleep(for: .milliseconds(20))
        // What was read for the first time is asked for once more, and after that only the newest.
        try await Self.count(m); #expect(await c.looked == (101, 0)); try await Self.count(m); #expect(await c.looked == (Self.few, 0)); #expect(try await Self.requests(m) == 100)
        let after = try await c.coverage(); #expect(after.files == 100 && after.complete && after.notRead == before.notRead && after.from == before.from); #expect(await c.newest.map(\.url.path) == newest)
        // Nobody tells: every chat is asked for, as before.
        try await Self.count(m, false); #expect(await c.looked == (Self.all, 0)); try await Self.count(m); #expect(await c.looked == (Self.all, 0)); try await Self.count(m); #expect(await c.looked == (Self.few, 0))
    }
    @Test func whatNobodyToldOfIsFound() async throws {
        let m = try await Self.made(), c = await m.engine.usageCounter(); try await Self.count(m); try await Self.count(m)
        // One of the newest at the next count, an old one at the next look at all.
        try m.append(Self.line("new", 99) + "\n", Self.name(99)); try await Self.count(m); #expect(await c.looked.asked <= Self.few + 1); #expect(try await Self.requests(m) == 101)
        try m.append(Self.line("old", 0) + "\n", Self.name(0)); try await Self.count(m); #expect(try await Self.requests(m) == 101)
        await c.rests(for: 0); try await Self.count(m); #expect(await c.looked.asked == Self.all); #expect(try await Self.requests(m) == 102)
    }
    @Test func aChatThatWasToldOfAndNotReadIsAskedForAgain() async throws {
        let m = try await Self.made(), c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(), old = m.chats.appending(path: Self.name(3)).path; try await Self.count(m); try await Self.count(m)
        try m.append(Self.line("shut", 3) + "\n", Self.name(3)); let f = try #require(UsageFiles.one(old, roots)); chmod(old, 0); defer { chmod(old, 0o644) }
        try await c.changed([f]); #expect(try await Self.requests(m) == 100); try await Self.count(m); #expect(try await !c.coverage().complete)
        chmod(old, 0o644); try await Self.count(m); #expect(await c.looked.asked <= Self.few + 2); #expect(try await Self.requests(m) == 101); #expect(try await c.coverage().complete)
    }
    @Test func aNameThatComesOrGoesHasEverythingLookedAt() async throws {
        let m = try await Self.made(), c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(); for _ in 0..<3 { try await Self.count(m) }; #expect(await c.looked == (Self.few, 0))
        try m.write([Self.line("more", 200)], "p1/more.jsonl"); try await c.changed([#require(UsageFiles.one(m.chats.appending(path: "p1/more.jsonl").path, roots))])
        #expect(try await Self.requests(m) == 101); try await Self.count(m); #expect(await c.looked.asked == Self.all + 1); #expect(try await c.coverage().files == 101)
        // One that has gone is noticed at once when it is among the newest, and after that nobody looks for it.
        try await Task.sleep(for: .seconds(ChatWalk.settles + 0.2)); try await Self.count(m)
        let gone = m.chats.appending(path: "p1/more.jsonl"); try FileManager.default.removeItem(at: gone); try await Self.count(m); #expect(try await c.coverage().files == 100)
        try await Task.sleep(for: .seconds(ChatWalk.settles + 0.2)); try await Self.count(m); try await Self.count(m); #expect(await c.looked.asked <= Self.few + 1)
        // macOS lost something, or a folder was moved. The one that has gone is missed once more then.
        await c.unsettle(nil); try await Self.count(m); #expect(await c.looked.asked == Self.all); try await Self.count(m); try await Self.count(m); #expect(await c.looked.asked <= Self.few + 1)
        // What was read is to be read again.
        try await m.context.db.set("records.change", "made up"); try await Self.count(m); #expect(await c.looked.asked == Self.all)
    }
    @Test func aLinkIsFollowedAtEveryCount() async throws {
        let m = try await Self.made(), c = await m.engine.usageCounter(), away = m.folder.appending(path: "away"); try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: m.chats.appending(path: "link"), withDestinationURL: away); try await Self.count(m)
        try Data((Self.line("away", 300) + "\n").utf8).write(to: away.appending(path: "a.jsonl")); try await Self.count(m); #expect(await c.looked.asked > Self.all); #expect(try await Self.requests(m) == 101)
    }
    /// Asking for one by name costs about twice as much as in a look at all.
    @Test func withMostChatsOfTodayALookAtAllIsCheaper() async throws {
        let m = try await UsageMac(), now = Date(), old = now.addingTimeInterval(-30 * 86400); for i in 0..<200 { let n = Self.name(i); try m.write([Self.line("q\(i)", i)], n); try m.date(n, (i < 150 ? now.addingTimeInterval(-3600) : old).addingTimeInterval(Double(i))) }
        try await Task.sleep(for: .seconds(ChatWalk.settles + 0.2)); let c = await m.engine.usageCounter(); for _ in 0..<3 { try await Self.count(m) }; #expect(await c.looked.asked == 210)
        // Of a day before: only the newest again.
        for i in 0..<150 { try m.date(Self.name(i), old.addingTimeInterval(Double(i))) }; for _ in 0..<3 { try await Self.count(m) }; #expect(await c.looked.asked == Self.few); #expect(try await Self.requests(m) == 200)
    }
    @Test func aMacThatSleptLooksAtEverything() async throws {
        let m = try await Self.made(), root = try #require(await m.engine.countedRoots().first), l = ChatWalk.look(root)
        let r = try #require(ChatRest(l, files: 100, gone: [], up: 100, all: 500))
        #expect(r.holds(up: 1000, all: 1400)); #expect(!r.holds(up: 1000, all: 1410)); #expect(!r.holds(up: 100 + ChatRest.most, all: 500 + ChatRest.most))
        // Another folder in its place.
        let now = ChatRest(l, files: 100, gone: [])!; #expect(now.now([]).holds)
        try FileManager.default.moveItem(at: m.chats, to: m.folder.appending(path: "before")); try FileManager.default.createDirectory(at: m.chats, withIntermediateDirectories: true); #expect(!now.now([]).holds)
    }
    /// A count that ends after the look and before it has noted what waits, as when the helper is told to stop counting. What it found is asked for at the next one.
    @Test func whatAStoppedCountHadFoundIsAskedForAgain() async throws {
        let m = try await Self.made(), c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(), work = FolderWork(), path = m.chats.path; for _ in 0..<2 { try await Self.count(m) }
        try m.append(Self.line("late", 3) + "\n", Self.name(3)); await c.unsettle(nil)
        // The look waits behind another question for the same folder, and the count is stopped meanwhile.
        let hold = Task { await work.ask(path, within: 20) { Thread.sleep(forTimeInterval: 1.5) } }; try await Task.sleep(for: .milliseconds(200))
        let t = Task { try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, folders: work, past: false, news: ChatNews(told: [path])) }
        try await Task.sleep(for: .milliseconds(600)); t.cancel(); _ = await t.result; _ = await hold.value; #expect(await c.looked.asked == Self.all); #expect(try await Self.requests(m) == 100)
        try await Self.count(m); #expect(try await Self.requests(m) == 101)
    }

    // MARK: With macOS itself
    private static func watched(_ m: UsageMac, _ f: (UsageCounter) async throws -> Void) async throws {
        let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }
        while await m.engine.watch == nil { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(ChatWatch.gathers + 0.5)); await m.engine.countUsage(deadline: 60); await m.engine.countUsage(deadline: 60); try await f(m.engine.usageCounter())
    }
    @Test func theWatchTellsTheCountWhatItNeedNotAskFor() async throws {
        let m = try await Self.made(), fm = FileManager.default
        try await Self.watched(m) { c in
            await m.engine.countUsage(deadline: 60); #expect(await c.looked == (Self.few, 0)); #expect(try await Self.requests(m) == 100)
            // An old chat goes on: read, and no reason to ask for the others.
            try m.append(Self.line("on", 5) + "\n", Self.name(5)); #expect(await soon { await m.engine.countUsage(deadline: 60); return (try? await Self.requests(m)) == 101 }); #expect(await c.looked.asked <= Self.few + 1)
            // Taken away, moved here in a folder of its own, and made as a copy of a whole folder.
            try fm.removeItem(at: m.chats.appending(path: Self.name(7))); #expect(await soon { await m.engine.countUsage(deadline: 60); return (try? await c.coverage().files) == 99 })
            let away = m.folder.appending(path: "away"); try fm.createDirectory(at: away, withIntermediateDirectories: true); try Data((Self.line("moved", 400) + "\n").utf8).write(to: away.appending(path: "m.jsonl"))
            try fm.moveItem(at: away, to: m.chats.appending(path: "moved")); #expect(await soon { await m.engine.countUsage(deadline: 60); return (try? await Self.requests(m)) == 102 })
            let copy = m.folder.appending(path: "copy"); try fm.createDirectory(at: copy, withIntermediateDirectories: true); try Data((Self.line("copied", 401) + "\n").utf8).write(to: copy.appending(path: "c.jsonl"))
            #expect(clonefile(copy.path, m.chats.appending(path: "copied").path, 0) == 0); #expect(await soon { await m.engine.countUsage(deadline: 60); return (try? await Self.requests(m)) == 103 })
        }
    }
    /// The folder is a link that leads to another place now. macOS tells of the place before, so a new chat is only found by looking.
    @Test func aFolderThatLeadsElsewhereNowIsLookedAtEveryTime() async throws {
        let m = try await Self.made(), fm = FileManager.default, a = m.folder.appending(path: "place-a"), b = m.folder.appending(path: "place-b")
        try fm.moveItem(at: m.chats, to: a); try fm.createSymbolicLink(at: m.chats, withDestinationURL: a); try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try Data((Self.line("there", 500) + "\n").utf8).write(to: b.appending(path: "there.jsonl"))
        try await Self.watched(m) { c in
            await m.engine.countUsage(deadline: 60); #expect(await c.looked == (Self.few, 0))
            try fm.removeItem(at: m.chats); try fm.createSymbolicLink(at: m.chats, withDestinationURL: b); await m.engine.countUsage(deadline: 60); #expect(try await Self.requests(m) == 101)
            try await Task.sleep(for: .seconds(ChatWalk.settles + 0.2)); await m.engine.countUsage(deadline: 60)
            try Data((Self.line("new", 501) + "\n").utf8).write(to: b.appending(path: "new.jsonl")); try await Task.sleep(for: .seconds(ChatWatch.gathers + 0.5)); await m.engine.countUsage(deadline: 60); #expect(try await Self.requests(m) == 102)
        }
    }
    /// Only of Claude Code is it known that it closes a chat after each line.
    @Test func aFolderOfAnotherToolIsLookedAtEveryTime() async throws {
        let m = try await Self.made("antigravity:default"); try await Self.watched(m) { c in
            let old = Darwin.open(m.chats.appending(path: Self.name(3)).path, O_WRONLY | O_APPEND); defer { Darwin.close(old) }
            await m.engine.countUsage(deadline: 60); let d = Array((Self.line("open", 3) + "\n").utf8); #expect(Darwin.write(old, d, d.count) == d.count)
            try await Task.sleep(for: .seconds(ChatWatch.gathers + 0.5)); await m.engine.countUsage(deadline: 60); #expect(try await Self.requests(m) == 101)
        }
    }
    /// Codex keeps its chats open and macOS says nothing while they grow, so each of them is asked for as before.
    @Test func aFolderOfCodexIsLookedAtEveryTime() async throws {
        let m = try await Self.made("codex:default"); try await Self.watched(m) { c in await m.engine.countUsage(deadline: 60); #expect(await c.looked.asked == Self.all) }
    }
}
