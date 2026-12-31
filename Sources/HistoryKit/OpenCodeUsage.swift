import Darwin
import Foundation
import HelperCore
import SQLite3

/// OpenCode keeps every chat in one database: `~/.local/share/opencode/opencode.db`. An assistant message is one request, and its row
/// is written when the request starts and again when it ends. Each pass reads the rows that are new since the last one (by `rowid`) and
/// those written to since then (by `time_updated`), so a row is found even when its own time is older than the last one read.
///
/// What a message says (checked on a real one): `tokens` {input, output, reasoning, cache {read, write}}, where input leaves the cache
/// out and output leaves the reasoning out (total = input + output + reasoning + cache), `modelID`, `providerID`, `time` {created,
/// completed} in milliseconds, and `path` {cwd, root}. OpenCode is a harness over other makers' models: the model name says which.
/// Only the tables `message` and `session` are read, never `account`, `credential` or `control_account`.
enum OpenCodeUsage {
    /// The database itself, and those of OpenCode's other channels beside it, as BackupKit saves them.
    static func isChat(_ name: String) -> Bool { name.hasPrefix("opencode") && name.hasSuffix(".db") && !name.contains("/") }

    struct Cursor: Codable, Sendable, Equatable {
        /// This pass reads rows after `row`, and rows written to after `updated` (milliseconds). `at`: the last row it read.
        var row: Int64 = 0, updated: Int64 = -1, at: Int64 = 0
        /// The newest row and the latest time seen so far: where the next pass begins.
        var newestRow: Int64 = 0, newestUpdated: Int64 = -1
        var size: Int64 = 0, modified = 0.0
        var finished = false
        /// Messages with tokens and no time that makes sense: they are missing, and the coverage says so.
        var missing = 0
    }
    struct Page: Sendable {
        var cursor: Cursor, items: [UsageItem] = [], bytes: Int64 = 0, rows = 0
        var finished: Bool { cursor.finished }
    }
    static let batch = 512
    /// A request written to within the same moment as the last one read could be passed over, so a new pass looks a little earlier.
    /// What is read twice keeps its key and counts once.
    static let overlap: Int64 = 5_000

    private struct Session { var parent: String?, folder: String? }

    /// `after`: what is not newer was cleared by a person and stays gone.
    static func read(_ file: TranscriptFile, _ places: UsagePlaces, after cleared: Double?, previous: Cursor?, until end: Double) throws -> Page {
        let path = file.url.path
        guard isChat(file.url.lastPathComponent), Clean.canRead(file.url), Clean.canRead(file.url.resolvingSymlinksInPath()) else { throw CocoaError(.fileReadNoPermission) }
        var s = stat()
        for suffix in ["", "-wal", "-shm", "-journal"] where lstat(path + suffix, &s) == 0 {
            guard s.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadNoPermission) }
        }
        guard let p = AntigravityChats.open(path) else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(p) }
        guard sqlite3_exec(p, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        sqlite3_busy_timeout(p, 30)
        sqlite3_limit(p, SQLITE_LIMIT_LENGTH, 16 << 20)
        let deadline = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        deadline.initialize(to: end)
        sqlite3_progress_handler(p, 2000, { pointer in
            guard let pointer else { return 1 }
            return ProcessInfo.processInfo.systemUptime >= pointer.assumingMemoryBound(to: Double.self).pointee ? 1 : 0
        }, deadline)
        defer { sqlite3_progress_handler(p, 0, nil, nil); deadline.deinitialize(count: 1); deadline.deallocate() }

        func has(_ table: String, _ column: String) -> Bool {
            sqlite3_table_column_metadata(p, "main", table, column, nil, nil, nil, nil, nil) == SQLITE_OK
        }
        guard ["id", "session_id", "time_updated", "data"].allSatisfy({ has("message", $0) }) else { throw CocoaError(.fileReadCorruptFile) }
        guard previous.map({ $0.missing >= 0 && $0.missing < Int.max - 1_000_000 }) ?? true else { throw CocoaError(.fileReadCorruptFile) }

        var page = Page(cursor: previous ?? Cursor(size: file.size, modified: file.modified))
        if let previous, previous.finished {
            var next = Cursor(size: file.size, modified: file.modified)
            next.row = previous.newestRow; next.newestRow = previous.newestRow; next.newestUpdated = previous.newestUpdated
            next.updated = previous.newestUpdated < 0 ? -1 : max(-1, previous.newestUpdated - overlap); next.missing = previous.missing
            page.cursor = next
        }

        /// Runs one statement to its end, or until time is up. False: time ran out first.
        func rows(_ sql: String, _ bind: [Database.Value], _ take: (OpaquePointer) -> Void) throws -> Bool {
            var q: OpaquePointer?
            guard sqlite3_prepare_v2(p, sql, -1, &q, nil) == SQLITE_OK, let q else { sqlite3_finalize(q); throw CocoaError(.fileReadCorruptFile) }
            defer { sqlite3_finalize(q) }
            for (i, b) in bind.enumerated() {
                switch b {
                case .int(let n): sqlite3_bind_int64(q, Int32(i + 1), n)
                case .text(let t): sqlite3_bind_text(q, Int32(i + 1), t, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                default: sqlite3_bind_null(q, Int32(i + 1))
                }
            }
            while true {
                if ProcessInfo.processInfo.systemUptime >= end { return false }
                let status = sqlite3_step(q)
                if status == SQLITE_DONE { return true }
                if status == SQLITE_INTERRUPT { return false }
                guard status == SQLITE_ROW else { throw CocoaError(.fileReadUnknown) }
                try Task.checkCancellation()
                take(q)
            }
        }
        func text(_ q: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_text(q, i).map { String(cString: $0) } }

        // Which chat a helper's session belongs to, and the folder it ran in. A few hundred rows, and no text of the chats.
        var sessions: [String: Session] = [:]
        if has("session", "id") {
            let parent = has("session", "parent_id") ? "parent_id" : "NULL", folder = has("session", "directory") ? "directory" : "NULL"
            guard try rows("SELECT id,\(parent),\(folder) FROM session LIMIT 100000", [], { q in
                guard let id = text(q, 0) else { return }
                sessions[id] = Session(parent: text(q, 1), folder: text(q, 2))
            }) else { return page }
        }
        func top(_ id: String) -> String {
            var at = id, seen: Set<String> = [id]
            while let up = sessions[at]?.parent, !up.isEmpty, seen.count < 10, seen.insert(up).inserted { at = up }
            return at
        }

        reading: while !page.finished {
            // Ids first: a message's text is only read for those taken.
            var ids: [(row: Int64, id: String, updated: Int64)] = []
            let listed = try rows("""
                SELECT rowid,id,time_updated FROM message WHERE rowid>?3 AND (rowid>?1 OR time_updated>?2)
                ORDER BY rowid LIMIT \(batch)
                """, [.int(page.cursor.row), .int(page.cursor.updated), .int(page.cursor.at)]) { q in
                guard let id = text(q, 1) else { return }
                ids.append((sqlite3_column_int64(q, 0), id, sqlite3_column_int64(q, 2)))
            }
            if !listed { break }
            if ids.isEmpty { page.cursor.finished = true; break }
            for (row, id, updated) in ids {
                let read = try rows("SELECT session_id,data FROM message WHERE id=?1", [.text(id)]) { q in
                    let length = Int(sqlite3_column_bytes(q, 1))
                    page.bytes += Int64(length)
                    guard let session = text(q, 0), let raw = sqlite3_column_blob(q, 1), length > 0 else { return }
                    let found = item(Data(bytes: raw, count: length), id: id, session: session, chat: top(session),
                                     folder: sessions[session]?.folder, written: Double(updated) / 1000, places)
                    switch found {
                    case .request(let i): if i.at > (cleared ?? 0) { page.items.append(i) }
                    case .noTime: page.cursor.missing += 1
                    case .nothing: break
                    }
                }
                if !read { break reading }
                page.rows += 1
                page.cursor.at = row; page.cursor.newestRow = max(page.cursor.newestRow, row); page.cursor.newestUpdated = max(page.cursor.newestUpdated, updated)
                if page.bytes >= 4 << 20 || page.items.count >= 2000 { break reading }
            }
        }
        return page
    }

    enum Found { case request(UsageItem), noTime, nothing }

    /// One message. Only an assistant's message with tokens is a request; one that has not ended yet has none and is read again when it does.
    static func item(_ data: Data, id: String, session: String, chat: String, folder: String?, written: Double, _ places: UsagePlaces) -> Found {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], o["role"] as? String == "assistant",
              let t = o["tokens"] as? [String: Any] else { return .nothing }
        func whole(_ v: Any?, below most: Double) -> Int? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue; guard d.isFinite, d >= 0, d < most, d == d.rounded() else { return nil }; return Int(d)
        }
        func count(_ v: Any?) -> Int? { whole(v, below: 1e12) }
        let cache = t["cache"] as? [String: Any]
        let input = count(t["input"]) ?? 0, output = count(t["output"]) ?? 0, reasoning = count(t["reasoning"]) ?? 0
        let read = count(cache?["read"]) ?? 0, write = count(cache?["write"]) ?? 0
        // Thinking is part of the output here, as it is for every other provider.
        let tokens = UsageTokens(newInput: input, cacheRead: read, cacheWrite5m: write, output: output + reasoning, thinking: reasoning)   // how long the cache is written for: not said
        guard tokens.total > 0 else { return .nothing }
        let time = o["time"] as? [String: Any]
        // Milliseconds since 1970: from 2001 to 5138.
        guard let ms = whole(time?["created"], below: 1e14), ms >= 1_000_000_000_000 else { return .noTime }
        let at = Double(ms) / 1000
        let cwd = ((o["path"] as? [String: Any])?["cwd"] as? String) ?? folder
        let place = cwd.flatMap { $0.utf8.count <= 4096 && Clean.allowed($0) ? places.look($0) : nil }
        let model = places.claudeModel(o["modelID"] as? String)
        let run = places.label(session, limit: 160) ?? "opencode-" + Text.shortHash(session)
        let top = places.label(chat, limit: 160) ?? run
        var item = UsageItem(key: UsageItem.key("opencode|\(id)"), at: at, provider: .opencode, model: model.name, project: place?.project,
                             chat: top, run: run, fast: model.fast, ran: place?.ran ?? 1, told: model.name != nil, folderName: place?.folder, tokens: tokens)
        item.written = max(at, written)
        return .request(item)
    }
}
