import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private func soon(_ seconds: Double = 20, _ yes: () async throws -> Bool) async rethrows -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end { if try await yes() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return false
}
/// Nobody searches in these tests: they look into the index itself, since a search reads what is new before it answers.
@Suite(.serialized) struct FirstLineFoundTests {
    private func line(_ text: String, _ id: String) -> String {
        #"{"type":"user","uuid":"\#(id)","sessionId":"s1","turnOrigin":"human","timestamp":"2026-05-01T10:01:00.000Z","message":{"role":"user","content":"\#(text)"}}"#
    }
    private func isIndexed(_ m: UsageMac, _ word: String) async throws -> Bool { try await !m.context.db.run("SELECT 1 x FROM history_fts WHERE history_fts MATCH ?", [.text(word)]).isEmpty }
    /// `quiet`: so long nothing was read for finding when the test begins.
    private func watched(quiet: Double) async throws -> (UsageMac, Task<Void, Never>) {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); while await m.engine.index(deadline: 60) > 0 {}
        let e = m.engine; await e.recent(every: 60); await e.quiet(for: 3600)
        let t = Task { await e.watchChats() }; #expect(await soon { await e.watch != nil })
        // macOS can still tell of the file above, which is then read once more. That is over before the test begins.
        try await Task.sleep(for: .seconds(4)); #expect(await soon { let waits = await e.soon != nil, left = await e.unread.count; return !waits && left == 0 }); await e.quiet(for: quiet); return (m, t)
    }

    @Test func thePauseKeepsReadingsApartAndNothingElse() {
        func pause(_ waited: Double, _ since: Double, every: Double = 60) -> Double { HistoryEngine.recentPause(every: every, waited: waited, since: since) }
        #expect(pause(0, 0) == 60); #expect(pause(3, 10) == 50); #expect(pause(60, 10) == 0.5)
        #expect(pause(0, 60) == 0.5); #expect(pause(0, 86400) == 0.5); #expect(pause(0, 99, every: 0.3) == 0.3, "never longer than the round itself")
        // Never later than the count alone would have it.
        for waited in [0.0, 3, 30, 60] { for since in [0.0, 5, 59, 600] { #expect(pause(waited, since) <= min(60, max(0.5, 60 - waited))) } }
    }

    @Test func theFirstLineAfterAQuietMinuteIsReadAtOnceAndTheNextWaits() async throws {
        let (m, watching) = try await watched(quiet: 3600); defer { watching.cancel() }
        let t = ProcessInfo.processInfo.systemUptime; try m.append(line("Count the zebra", "b") + "\n")
        #expect(try await soon { try await isIndexed(m, "zebra") }, "the round is 60 s"); print(String(format: "UNASKED first line after %.2f s", ProcessInfo.processInfo.systemUptime - t))
        #expect(await soon { let left = await m.engine.unread.count, last = await m.engine.recentRead; return left == 0 && ProcessInfo.processInfo.systemUptime - last < 30 })
        try m.append(line("Paint the violet door", "c") + "\n"); #expect(await soon { await !m.engine.unread.isEmpty })
        try await Task.sleep(for: .seconds(3)); #expect(try await !isIndexed(m, "violet"), "an agent that goes on writing is read once a minute"); #expect(await m.engine.soon != nil)
        // Whoever searches does not wait for that.
        #expect(try await soon(5) { try await !m.engine.search("violet", limit: 3).isEmpty })
    }

    /// After a start there is enough to do.
    @Test func theFirstMinuteOfAHelperIsLeftAlone() async throws {
        let (m, watching) = try await watched(quiet: 0); defer { watching.cancel() }
        try m.append(line("Count the zebra", "b") + "\n"); #expect(await soon { await !m.engine.unread.isEmpty })
        try await Task.sleep(for: .seconds(3)); #expect(try await !isIndexed(m, "zebra"))
    }

    /// The first try fails, and the long quiet before it must not make the next ones come every half second.
    @Test func aHeldDatabaseIsNotAskedWithoutAPause() async throws {
        let (m, watching) = try await watched(quiet: 3600); defer { watching.cancel() }; let e = m.engine
        try await m.context.db.run("PRAGMA busy_timeout=50"); let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await other.run("BEGIN IMMEDIATE")
        try m.append(line("Count the zebra", "b") + "\n"); #expect(await soon { await e.cannotRead })
        #expect(await soon { let since = await e.recentRead; return ProcessInfo.processInfo.systemUptime - since < 20 }); #expect(await soon { await e.soon != nil })
        let tried = await e.recentRead; try await Task.sleep(for: .seconds(3)); #expect(await e.recentRead == tried, "no second try yet")
        try await other.run("COMMIT"); #expect(try await soon { try await !e.search("zebra", limit: 3).isEmpty })
    }
}
