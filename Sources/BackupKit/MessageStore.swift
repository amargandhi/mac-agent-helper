import Foundation
import HelperCore
import SQLite3

/// SQLite refuses a path with any link in it, and macOS's own temp folder is behind one (/var). The file itself is not followed.
private func truePath(_ url: URL) -> String {
    guard let folder = realpath(url.deletingLastPathComponent().path, nil) else { return url.path }
    defer { free(folder) }
    return String(cString: folder) + "/" + url.lastPathComponent
}

final class ReadOnlyStore {
    private let handle: OpaquePointer

    /// `still`: our own finished copy, which nothing else writes to. Otherwise SQLite would want to make files beside it.
    init(_ url: URL, still: Bool = false) throws {
        var pointer: OpaquePointer?
        let name = still ? URL(fileURLWithPath: truePath(url)).absoluteString + "?immutable=1" : truePath(url)
        guard sqlite3_open_v2(name, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | (still ? SQLITE_OPEN_URI : 0), nil) == SQLITE_OK,
              let pointer else {
            sqlite3_close(pointer)
            throw ArchiveError.unreadable
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 500)
    }

    /// T3's own database. A link on the way to it must not lead into a folder for logins.
    convenience init(messages url: URL) throws {
        guard !Source.mayHoldLogin(url.path), !Source.mayHoldLogin(truePath(url)) else { throw ArchiveError.unsafePath }
        try self.init(url)
    }

    deinit { sqlite3_close(handle) }

    // Finalise each SELECT before compressing or waiting for the destination.
    private func query(_ sql: String, row: (OpaquePointer) throws -> Bool) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ArchiveError.schema
        }
        defer { sqlite3_finalize(statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return
            case SQLITE_ROW: if try !row(statement) { return }
            default: throw ArchiveError.unreadable
            }
        }
    }

    /// All that is asked inside sees the database as it was at one moment, whatever T3 writes meanwhile.
    func atOneMoment<T>(_ body: () throws -> T) throws -> T {
        guard sqlite3_exec(handle, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw ArchiveError.unreadable }
        defer { sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) }
        return try body()
    }

    /// SQLite copies a damaged database without a word, so the copy is examined.
    func examine() throws {
        var rows: [String] = []
        try query("PRAGMA integrity_check") { rows.append(sqlite3_column_text($0, 0).map { String(cString: $0) } ?? ""); return true }
        guard rows == ["ok"] else { throw ArchiveError.unreadable }
    }

    private func names(_ sql: String) throws -> Set<String> {
        var result = Set<String>()
        try query(sql) { statement in
            if let name = sqlite3_column_text(statement, 0) { result.insert(String(cString: name)) }
            return true
        }
        return result
    }

    struct Table {
        let name: String
        let fields: String
        let text: String
        let last: Int64
    }

    func messageTables() throws -> [Table] {
        let names = try names("SELECT name FROM sqlite_schema WHERE type='table' AND name LIKE '%message%'")
        let candidates = ["projection_thread_messages", "orchestration_v2_projection_messages",
                          "messages", "thread_messages"]
        var tables: [Table] = []
        for name in candidates where names.contains(name) {
            let columns = try self.names("SELECT name FROM pragma_table_info('\(name)')")
            let metadata = ["message_id","id","thread_id","turn_id","run_id","node_id","role","created_at","updated_at"]
            // The newer T3 keeps the whole message as JSON, with its text inside. "search_text" there is only filled in for some, so it must not stand for the text.
            // Only the text is taken out. The rest of that JSON never leaves this Mac.
            let inside = "CASE WHEN json_valid(payload_json) AND json_type(payload_json, '$.text') = 'text' THEN json_extract(payload_json, '$.text') END AS text"
            guard let text = columns.contains("text") ? "text" : columns.contains("payload_json") ? inside : ["content", "search_text"].first(where: columns.contains) else {
                throw ArchiveError.schema
            }
            var last: Int64 = 0
            try query("SELECT max(rowid) FROM \(name)") { last = sqlite3_column_int64($0, 0); return true }
            let fields = (metadata.filter(columns.contains) + [text]).joined(separator: ",")
            tables.append(Table(name: name, fields: fields, text: text == inside ? "text" : text, last: last))
        }
        guard !tables.isEmpty else { throw ArchiveError.schema }
        return tables
    }

    // Use the index for total rows and bound each range scan, including after a long gap.
    func coverage(_ table: Table, after: Int64) throws -> (total: Int, pending: Int, first: Date?) {
        var total = 0
        try query("SELECT count(*) FROM \(table.name)") { total = Int(sqlite3_column_int64($0, 0)); return true }
        var cursor = after, pending = 0
        var first: Date?
        while cursor < table.last {
            let column = table.fields.contains("created_at") ? "created_at" : "NULL"
            let sql = """
                SELECT count(*), max(rowid), min(stamp) FROM
                (SELECT rowid, \(column) AS stamp FROM \(table.name)
                 WHERE rowid > \(cursor) AND rowid <= \(table.last) ORDER BY rowid LIMIT 512)
                """
            try query(sql) { row in
                let count = Int(sqlite3_column_int64(row, 0))
                guard count > 0 else { throw ArchiveError.changed }
                pending += count
                cursor = sqlite3_column_int64(row, 1)
                if let value = sqlite3_column_text(row, 2) {
                    let string = String(cString: value)
                    let parser = ISO8601DateFormatter()
                    var date = parser.date(from: string)
                    parser.formatOptions.insert(.withFractionalSeconds)
                    if date == nil { date = parser.date(from: string) }
                    if let date { first = min(first ?? date, date) }
                }
                return true
            }
        }
        return (total, pending, first)
    }

    /// `through`: exactly the rows up to that one, to compare with what was saved. Otherwise the next lot, of a sensible size.
    /// `bare`: how many of them have no text that can be read. They are not messages that were saved.
    func batch(_ table: Table, after: Int64, through: Int64? = nil) throws -> (data: Data, end: Int64, count: Int, bare: Int) {
        var result = Data(), end = after, count = 0, bare = 0
        let sql = """
            SELECT rowid AS backup_rowid,\(table.fields) FROM \(table.name)
            WHERE rowid > \(after) AND rowid <= \(through ?? table.last) ORDER BY rowid \(through == nil ? "LIMIT 256" : "")
            """
        try query(sql) { stmt in
            var object: [String: Any] = ["table": table.name]
            end = sqlite3_column_int64(stmt, 0)
            for index in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, index))
                switch sqlite3_column_type(stmt, index) {
                case SQLITE_NULL: object[name] = NSNull()
                case SQLITE_INTEGER: object[name] = sqlite3_column_int64(stmt, index)
                case SQLITE_FLOAT: object[name] = sqlite3_column_double(stmt, index)
                case SQLITE_TEXT:
                    let buffer = UnsafeBufferPointer(start: sqlite3_column_text(stmt, index),
                                                     count: Int(sqlite3_column_bytes(stmt, index)))
                    object[name] = String(validating: buffer, as: UTF8.self) ?? NSNull()
                default: throw ArchiveError.schema
                }
            }
            result += try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            result.append(10)
            count += 1
            if object[table.text] is NSNull { bare += 1 }
            return through != nil || result.count < Part.limit
        }
        return (result, end, count, bare)
    }

    // Antigravity conversation databases can have committed pages in a WAL.
    func snapshot(to url: URL) throws {
        var output: OpaquePointer?
        defer { sqlite3_close(output) }
        guard sqlite3_open_v2(truePath(url), &output, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let copy = sqlite3_backup_init(output, "main", handle, "main") else { throw ArchiveError.unreadable }
        let deadline = Date().addingTimeInterval(30)
        var result: Int32
        repeat {
            result = sqlite3_backup_step(copy, 256)
        } while result == SQLITE_OK && Date() < deadline && !Task.isCancelled
        let finish = sqlite3_backup_finish(copy)
        guard result == SQLITE_DONE, finish == SQLITE_OK else { throw ArchiveError.changed }
    }
}

func exportMessages(_ source: URL, manifest: inout Manifest, status: inout BackupSource,
                    progress: @Sendable (String) -> Void) async throws {
    let store = try ReadOnlyStore(messages: source)
    let previous = Dictionary(grouping: manifest.entries, by: \.key), folder = manifest.folder, whole = manifest.whole
    let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try directory(scratch, create: true, exclusive: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    struct Waiting { let table: String; let file: URL; let end: Int64; let count: Int; let bare: Int; let bytes: Int; let hash: String }
    var waiting: [Waiting] = [], vanished = false, spoiled = 0, textless = 0, trouble: Error?
    try checkLoad()
    // Everything is read at one moment and set aside on this Mac, because T3 must not wait for the backup drive.
    try store.atOneMoment {
        let tables = try store.messageTables()
        vanished = !Set(previous.keys).isSubset(of: Set(tables.map(\.name)))
        func setAside(_ table: String, _ data: Data, _ end: Int64, _ count: Int, _ bare: Int) throws {
            if let free = freeBytes(scratch), free < Int64(data.count) + 2_000_000_000 { throw ArchiveError.scratchFull }
            let file = scratch.appending(path: "\(waiting.count)")
            try data.write(to: file, options: .withoutOverwriting)
            waiting.append(Waiting(table: table, file: file, end: end, count: count, bare: bare, bytes: data.count, hash: digest(data)))
        }
        for table in tables {
            var bookmark: Int64 = 0
            status.found += try store.coverage(table, after: table.last).total
            do {
                // T3 fills a message in after adding it, and a deleted row's number is used again. So what was saved is compared, not assumed.
                for range in MessageRange.of(previous[table.name] ?? []) {
                    let (data, _, count, bare) = try store.batch(table, after: bookmark, through: range.end); textless += bare
                    let saved = range.versions.last(where: whole)
                    if let last = range.versions.last, !whole(last) { spoiled += 1 }
                    if count > 0 && saved?.hash != digest(data) { try setAside(table.name, data, range.end, count, bare) } else { status.saved += count - bare }
                    if count < range.versions.map({ $0.count ?? 0 }).max() ?? 0 { vanished = true }
                    bookmark = range.end
                }
                while bookmark < table.last {
                    let (data, end, count, bare) = try store.batch(table, after: bookmark); textless += bare
                    guard end > bookmark else { throw ArchiveError.changed }
                    try setAside(table.name, data, end, count, bare)
                    bookmark = end
                }
            } catch { trouble = error }                    // what could be read is still saved
        }
    }
    for item in waiting {
        try checkLoad()
        let data = try readFile(item.file, limit: .max - 1)
        guard data.count == item.bytes, digest(data) == item.hash else { throw ArchiveError.changed }     // it waited on this Mac's disk
        var parts: [Part] = []
        for start in stride(from: 0, to: data.count, by: Part.limit) {
            parts.append(try Part.save(data.subdata(in: start..<min(start + Part.limit, data.count)), in: folder, compress: true))
        }
        try await manifest.add(Entry(version: UUID(), key: item.table, path: item.table + ".jsonl", stamp: nil, parts: parts,
                                     bytes: Int64(data.count), hash: item.hash, bookmark: item.end, count: item.count, shrank: false))
        try await manifest.flush()
        status.saved += item.count - item.bare
        progress("T3 saved \(status.saved) messages.")
    }
    status.skipped = max(0, status.found - status.saved)
    if let trouble { status.issue(trouble) }
    if textless > 0 { status.also("\(textless) \(textless == 1 ? "message has" : "messages have") no text this Mac can read, so \(textless == 1 ? "it is" : "they are") not counted as saved.") }
    if spoiled > 0 { status.also("Some saved messages were missing or damaged on the drive. Those still on this Mac were saved again.") }
    if vanished { status.also("Messages vanished or changed. Earlier versions are kept.") }
}
