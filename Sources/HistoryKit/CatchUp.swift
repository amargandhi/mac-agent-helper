import Foundation
import HelperCore

extension GroupLimit {
    /// Old chats come by the thousand and nobody waits for one of them. Saved in larger groups while that is quick, the pages that all of them change are written less often.
    static let old = GroupLimit(upTo: 4)
}

extension HistoryEngine: CatchingUp {
    public func backlog() async -> Backlog? {
        do {
            try await prepare(); let c = await usageCounter(), recent = recentlyJoined()
            let failed = await c.failedEnds
            func ask(_ roots: [String]) async throws -> Backlog { try await context.db.reading { db in try Self.backlog(UsageCounter.saved(db, c.me, c.title), recent, db, roots: roots, failed: failed) } }
            // The folders only decide when nothing else is left, and looking for them asks the disk about each one.
            let known = try await ask([])
            guard !known.isLeft, try await !context.db.run("SELECT 1 FROM past_end LIMIT 1").isEmpty else { return known }
            return try await ask(countedRoots().filter { !$0.stuck }.map { $0.url.path + "/" })
        } catch { return nil }
    }
    /// Every count comes from an index: a row of either list of files is thousands of bytes long.
    static let backlogSQL = """
        SELECT (SELECT count(*) FROM usage_file) known,
          (SELECT count(*) FROM usage_file WHERE size<0)+(SELECT count(*) FROM run_again a WHERE EXISTS (SELECT 1 FROM usage_file u WHERE u.path=a.path))
            -(SELECT count(*) FROM run_again a WHERE EXISTS (SELECT 1 FROM usage_file u INDEXED BY usage_left WHERE u.path=a.path AND u.size<0)) uncounted,
          EXISTS (SELECT 1 FROM run_again) again,
          (SELECT count(*) FROM history_files)-(SELECT count(*) FROM history_files WHERE complete IS NOT 1) searchable,
          (SELECT count(*) FROM (SELECT 1 FROM history_words_due LIMIT 501)) words,
          (SELECT count(*) FROM run_dirty)-(SELECT count(*) FROM run_dirty WHERE run IN (SELECT value FROM json_each(?))) dirty
        """
    /// `recent`: runs joined a moment ago that are being written to. They wait on purpose.
    static func backlog(_ cover: UsageCoverage.Mac, _ recent: String, _ db: isolated Database, roots: [String]?, failed: Set<String>) throws -> Backlog {
        let row = try db.run(Self.backlogSQL, [.text(recent)]).first
        func n(_ name: String) -> Int { Int(row?[name]?.int ?? 0) }
        let counted = n("known") - n("uncounted")       // by what is left: a row is thousands of bytes long, and there is one for every chat
        let files = cover.files ?? max(n("known"), counted + cover.filesLeft, n("searchable")), dirty = n("dirty"), read = try db.get(HistoryStore.readOnce) == "1"
        func json<T: Encodable>(_ value: T) throws -> Database.Value { .text(String(decoding: try JSONEncoder().encode(value), as: UTF8.self)) }
        let past = try db.get("usage_ends_pass") != "done" || db.get("usage_whole") != nil || db.get("usage_past") != nil || UsageStore.newCreators(db)
            || !db.run("SELECT 1 FROM usage_heard LIMIT 1 OFFSET 200").isEmpty || RulePast.isLeft(db)
            || !db.run("""
                SELECT 1 FROM past_end WHERE path NOT IN (SELECT value FROM json_each(?3)) AND (?1 OR EXISTS
                  (SELECT 1 FROM json_each(?2) WHERE instr(past_end.path,value)=1)) LIMIT 1
                """, [.int(roots == nil ? 1 : 0), json(roots ?? []), json(failed)]).isEmpty
        return Backlog(files: files, counted: min(counted, max(0, files - cover.filesLeft)), searchable: min(files, n("searchable")), toJoin: dirty,
                       isLeft: past || dirty > 200 || n("again") > 0 || n("words") > 500 || !read || cover.filesLeft > 50)
    }
    func recentlyJoined() -> String { trimJoined(); return "[" + joined.keys.map(String.init).joined(separator: ",") + "]" }

    public func catchUp(_ readings: RunReadings?, share: Double, slice: TimeInterval) async -> Bool {
        guard share > 0, share <= 1, slice.isFinite, slice > 0, !Task.isCancelled else { return false }
        let store = await usageCounter().store, hasRoom = (try? await store.takeRoom()) != nil
        await indexer.group(.old)
        let more = await catchUpRound(readings, share: share, slice: slice)
        await indexer.group(GroupLimit()); if hasRoom { await store.giveRoom() }
        return more
    }
    private func catchUpRound(_ readings: RunReadings?, share: Double, slice: TimeInterval) async -> Bool {
        let before = await progress()
        let pause = rest == 0 ? 0 : (1 - share) / share
        await indexRecent(rest: pause)
        do { try await prepare() } catch { return false }
        // While old requests still get their accounts, most runs joined now would have to be joined again.
        let looking = (try? await context.db.get("usage_whole")) ?? nil != nil
        holdOld(true)
        await joinRuns(readings, deadline: looking ? min(5, slice / 2) : slice / 2, rest: pause, calm: true)
        let reading = await countUsage(deadline: slice, rest: pause, past: true)
        holdOld(reading)
        await joinRuns(readings, deadline: min(5, slice / 2), rest: pause, calm: true)
        guard !Task.isCancelled else { return false }
        let read = await index(deadline: slice, rest: pause, count: false)      // also of one long chat that is as it was, which changes nothing here
        // A file on a drive that is away stays on the list. Asking for it again and again would be work for nothing.
        // Nor on a full drive or while somebody holds the database: the lines read again each time would look like progress.
        guard await backlog()?.isLeft == true, !Task.isCancelled, !couldNotSave, await !usageCounter().hasFailed else { return false }
        if read > 0 { return true }; return await progress() != before
    }
    static let progressSQL = """
        SELECT (SELECT count(*) FROM run_dirty) a,(SELECT count(*) FROM run_again) b,(SELECT count(*) FROM history_files)-(SELECT count(*) FROM history_files WHERE complete IS NOT 1) c,(SELECT max(seq) FROM history_messages) d,(SELECT count(*) FROM history_words_due) e,
          (SELECT count(*) FROM past_end) f,(SELECT CAST(v AS INTEGER) FROM kv WHERE k='usage_whole') g,
          (SELECT CAST(v AS INTEGER) FROM kv WHERE k='usage_ends_pass') h,(SELECT CAST(v AS INTEGER) FROM kv WHERE k='rule_past') i
        """
    /// Changes with whatever a round gets done, also part of one long chat.
    func progress() async -> [Int64] {
        let read = await usageCounter().bytesRead
        let rows = try? await context.db.reading { try $0.run(Self.progressSQL).first }
        return [read] + ["a", "b", "c", "d", "e", "f", "g", "h", "i"].map { rows?[$0]?.int ?? -1 }
    }
}
