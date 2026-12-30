import Foundation
import HelperCore
import SQLite3

/// A copy of a database that a tool may have open, made on this Mac by SQLite itself as it was at one moment. Then everything for signing in is taken out of the copy.
enum OriginalsDatabase {
    /// Tables that hold nothing but sign-ins, and columns that hold one.
    private static let tables = ["credential", "auth_", "authsession", "oauth", "cookie", "secret", "keychain"], columns = ["access_token", "accesstoken", "refresh_token", "refreshtoken", "id_token", "idtoken", "auth_token", "authtoken", "oauth_token", "oauthtoken", "api_key", "apikey", "password", "passwd", "secret", "credential", "private_key", "privatekey", "webhook_token", "session_token", "bearer", "authorization"]
    private static let keys = ["cursorauth", "secret://", "accesstoken", "refreshtoken", "access_token", "refresh_token", "apikey", "api_key", "password", "credential", "authtoken", "idtoken", "oauth"]
    static func isDatabase(_ u: URL) -> Bool { guard let f = try? openReader(u) else { return false }; defer { try? f.close() }; return (try? f.read(upToCount: 16)) == Data("SQLite format 3\0".utf8) }

    /// What core takes from a database: these tables, or these keys of one table. Nothing else in it is copied, because sign-ins lie beside the chats. Nil: not a database core knows.
    static func wanted(_ name: String) -> [String: [String]]? {
        if name.hasPrefix("opencode") { return ["session": [], "message": [], "part": [], "project": [], "todo": []] }; return name == "state.vscdb" ? ["cursorDiskKV": ["composerData:", "bubbleId:"]] : nil
    }
    /// `mask`: at the level core every text in it is masked too. `stops` is asked again and again, so the owner never waits for it.
    static func copy(_ from: URL, to: URL, mask: Bool, stops: () throws -> Void) throws {
        guard let real = realpath(from.deletingLastPathComponent().path, nil) else { throw ArchiveError.unreadable }; let path = String(cString: real) + "/" + from.lastPathComponent; free(real)
        var a: OpaquePointer?, b: OpaquePointer?; defer { sqlite3_close(a); sqlite3_close(b) }
        // One that keeps its changes in a file beside it is not open anywhere when there is no such file. Then it is read as it lies, and SQLite makes nothing beside the original.
        let before = try Stamp(from), beside = URL(fileURLWithPath: path + "-wal"), head = try readHead(from), isStill = head.count > 18 && head[18] == 2 && absent(beside)
        let name = isStill ? URL(fileURLWithPath: path).absoluteString + "?immutable=1" : URL(fileURLWithPath: path).absoluteString + "?mode=ro"
        guard sqlite3_open_v2(name, &a, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_URI, nil) == SQLITE_OK, sqlite3_exec(a, "PRAGMA trusted_schema=OFF; BEGIN; SELECT count(*) FROM sqlite_schema", nil, nil, nil) == SQLITE_OK else { throw ArchiveError.unreadable }
        sqlite3_busy_timeout(a, 2000); guard let folder = realpath(to.deletingLastPathComponent().path, nil) else { throw ArchiveError.unavailable }; let out = String(cString: folder) + "/" + to.lastPathComponent; free(folder)
        guard sqlite3_open_v2(out, &b, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { throw ArchiveError.scratchFull }; chmod(out, 0o600)
        guard let job = sqlite3_backup_init(b, "main", a, "main") else { throw ArchiveError.unreadable }; var rc = SQLITE_OK, tries = 0
        // The reading above holds one moment fast, so what the tool writes meanwhile never starts this over.
        do { while true { try stops(); rc = sqlite3_backup_step(job, 4096); if rc == SQLITE_BUSY || rc == SQLITE_LOCKED, tries < 50 { tries += 1; usleep(100_000); continue }; if rc != SQLITE_OK { break } } } catch { sqlite3_backup_finish(job); throw error }
        sqlite3_backup_finish(job); guard rc == SQLITE_DONE else { throw rc == SQLITE_FULL || rc == SQLITE_IOERR ? ArchiveError.scratchFull : .unreadable }; sqlite3_exec(a, "ROLLBACK", nil, nil, nil)
        if isStill { guard try Stamp(from) == before, absent(beside) else { throw ArchiveError.changed } }
        try clean(b!, mask: mask, wanted: wanted(from.lastPathComponent), stops: stops); guard sqlite3_exec(b, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else { throw ArchiveError.corrupt }
    }

    private static func readHead(_ u: URL) throws -> [UInt8] { let f = try openReader(u); defer { try? f.close() }; return [UInt8](try f.read(upToCount: 100) ?? Data()) }
    private static func rows(_ db: OpaquePointer, _ sql: String) throws -> [[String]] {
        var s: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { throw ArchiveError.schema }; defer { sqlite3_finalize(s) }; var out: [[String]] = []
        while true { switch sqlite3_step(s) { case SQLITE_DONE: return out; case SQLITE_ROW: out.append((0..<sqlite3_column_count(s)).map { i in sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }); default: throw ArchiveError.corrupt } }
    }
    private static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    /// Whatever cannot be cleaned is not saved at all.
    private static func clean(_ db: OpaquePointer, mask: Bool, wanted: [String: [String]]?, stops: () throws -> Void) throws {
        func run(_ s: String) throws { guard sqlite3_exec(db, s, nil, nil, nil) == SQLITE_OK else { throw ArchiveError.sensitiveSetup } }
        try run("PRAGMA journal_mode=DELETE; PRAGMA trusted_schema=OFF; PRAGMA secure_delete=ON; PRAGMA foreign_keys=OFF")
        // A trigger of the tool's own must not write what was just taken out somewhere else. The names are kept in the copy's own schema, so the triggers go from the copy alone.
        let all = try rows(db, "SELECT name, COALESCE(sql,'') LIKE 'CREATE VIRTUAL%' FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'"), virtual = all.filter { $0[1] == "1" }.map { $0[0] }; var changed = false
        func touch() throws { if !changed { changed = true; for t in try rows(db, "SELECT name FROM sqlite_schema WHERE type='trigger'") { try run("DROP TRIGGER \(quote(t[0]))") } } }
        if mask {
            guard let wanted else { throw ArchiveError.sensitiveSetup }; try touch(); for v in try rows(db, "SELECT name FROM sqlite_schema WHERE type='view'") { try run("DROP VIEW \(quote(v[0]))") }
            for v in virtual { try run("DROP TABLE IF EXISTS \(quote(v))") }                                // a word list would still hold what is masked in the words
            for t in try rows(db, "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'").map({ $0[0] }) { guard let k = wanted[t] else { try run("DROP TABLE \(quote(t))"); continue }
                if !k.isEmpty { try run("DELETE FROM \(quote(t)) WHERE NOT (" + k.map { "substr(CAST(key AS TEXT),1,\($0.count))='\($0)'" }.joined(separator: " OR ") + ")") } }
        }
        if mask { guard sqlite3_create_function_v2(db, "masked", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { c, _, v in
            guard let x = v?[0] else { return }; let n = Int(sqlite3_value_bytes(x)); guard n > 7, let p = sqlite3_value_blob(x) else { sqlite3_result_value(c, x); return }; let d = Data(bytes: p, count: n), isBlob = sqlite3_value_type(x) == SQLITE_BLOB; if isBlob, String(data: d, encoding: .utf8) == nil { sqlite3_result_value(c, x); return }
            let m = MaskedLine.mask(d); if m == d { sqlite3_result_value(c, x); return }; let T = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            m.withUnsafeBytes { b in if isBlob { sqlite3_result_blob(c, b.baseAddress, Int32(b.count), T) } else { sqlite3_result_text(c, b.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(b.count), T) } } }, nil, nil, nil) == SQLITE_OK else { throw ArchiveError.sensitiveSetup } }
        for t in try rows(db, "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%' AND COALESCE(sql,'') NOT LIKE 'CREATE VIRTUAL%'").map({ $0[0] }) {
            try stops(); let low = t.lowercased(), info = try rows(db, "SELECT name,\"notnull\",hidden,pk FROM pragma_table_xinfo('\(t.replacingOccurrences(of: "'", with: "''"))')").filter { $0[2] == "0" }, names = info.map { $0[0] }
            if low == "auth" || low == "sessions_auth" || tables.contains(where: low.contains) { if try rows(db, "SELECT EXISTS(SELECT 1 FROM \(quote(t)))") != [["0"]] { try touch(); try run("DELETE FROM \(quote(t))") }; continue }
            // Several in one column count as well: "access_tokens". A name that only counts tokens, such as "input_tokens", stays.
            for c in info { let l = c[0].lowercased(), one = l.hasSuffix("tokens") ? String(l.dropLast()) : l; guard l == "token" || columns.contains(where: { one == $0 || one.hasSuffix("_" + $0) || l.contains($0) && (!l.contains("tokens") || !$0.hasSuffix("token")) }) else { continue }
                if try rows(db, "SELECT EXISTS(SELECT 1 FROM \(quote(t)) WHERE typeof(\(quote(c[0]))) IN ('text','blob'))") == [["0"]] { continue }
                // A value that must be one of a kind cannot be blanked in every row. Then the rows go.
                try touch(); if sqlite3_exec(db, "UPDATE \(quote(t)) SET \(quote(c[0]))=\(c[1] == "0" ? "NULL" : "''") WHERE typeof(\(quote(c[0]))) IN ('text','blob')", nil, nil, nil) != SQLITE_OK { try run("DELETE FROM \(quote(t))") } }
            if let k = names.first(where: { ["key", "name", "k"].contains($0.lowercased()) }), names.contains(where: { ["value", "v", "data"].contains($0.lowercased()) }) {
                let q = keys.map { "instr(lower(CAST(\(quote(k)) AS TEXT)),'\($0)')>0" }.joined(separator: " OR "); if try rows(db, "SELECT EXISTS(SELECT 1 FROM \(quote(t)) WHERE \(q))") != [["0"]] { try touch(); try run("DELETE FROM \(quote(t)) WHERE \(q)") } }
            if mask { for c in info where c[3] == "0" { try stops(); let x = quote(c[0]); try run("UPDATE \(quote(t)) SET \(x)=masked(\(x)) WHERE typeof(\(x)) IN ('text','blob') AND masked(\(x)) IS NOT \(x)") } }
        }
        // What was taken out may still lie in space that is no longer used, from before.
        let pages = Int64(try rows(db, "PRAGMA page_count").first?.first ?? "0") ?? 0; if changed || pages < 250_000 { try run("VACUUM") }
    }
}
