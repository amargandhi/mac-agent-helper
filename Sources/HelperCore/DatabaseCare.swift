import Foundation
import SQLite3
import Synchronization

public final class DatabaseDamage: Sendable {
    private typealias Hook = @Sendable (Int32) -> Void
    private let hook = Mutex<Hook?>(nil)
    private static let called = Mutex(false)

    public func whenFound(_ f: @escaping @Sendable (Int32) -> Void) { hook.withLock { $0 = f } }
    public func found(_ code: Int32) {
        guard let f = hook.withLock({ $0 }) else { return }
        let first = Self.called.withLock { done in defer { done = true }; return !done }
        if first { f(code) }
    }
}

public enum DatabaseCare {
    public struct Repair: Codable, Sendable, Equatable {
        public var at: Date, why: String, kept: String?, rows: Int, fromBackup: Int
        public var cut: [String], backupAt: Date?, readAgain: Bool
    }
    public struct Damaged: Error {}
    struct SQL: Error {
        let code: Int32
        var damaged: Bool { code & 255 == SQLITE_CORRUPT || code & 255 == SQLITE_NOTADB }
    }
    private static func file(_ url: URL, _ suffix: String) -> URL { URL(fileURLWithPath: url.path + suffix) }
    private static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    private static func literal(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
    private static func text(_ s: OpaquePointer, _ i: Int32 = 0) -> String { String(cString: sqlite3_column_text(s, i)) }
    private static func check(_ ok: Bool) throws { if !ok { throw POSIXError(.init(rawValue: errno) ?? .EIO) } }
    private static func info(_ url: URL) throws -> stat? {
        var st = stat()
        if lstat(url.path, &st) == 0 { return st }
        if errno == ENOENT { return nil }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
    private static func remove(_ url: URL) throws { try check(unlink(url.path) == 0 || errno == ENOENT) }

    private final class Handle {
        let db: OpaquePointer
        /// Set when the file is read as it lies, without a side file. See `init`.
        let still: Bool
        init(_ url: URL, writing: Bool = false) throws {
            let path = url.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: url.lastPathComponent).path
            func opened(_ name: String) throws -> OpaquePointer {
                var p: OpaquePointer?
                let rc = sqlite3_open_v2(name, &p, (writing ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_URI, nil)
                guard rc == SQLITE_OK, let p else { sqlite3_close(p); throw SQL(code: rc) }
                return p
            }
            var p = try opened(path), still = false
            // A program that closes the database last takes the side files away, and then macOS's SQLite cannot open it for reading only.
            // Without a side file everything is in the file itself, so it can be read as it lies.
            if !writing, sqlite3_exec(p, "SELECT 1 FROM sqlite_master LIMIT 1", nil, nil, nil) & 255 == SQLITE_CANTOPEN,
               try DatabaseCare.info(DatabaseCare.file(url, "-wal")) == nil {
                sqlite3_close_v2(p); still = true
                p = try opened(URL(fileURLWithPath: path).absoluteString + "?immutable=1")
            }
            self.still = still
            db = p
            guard SearchText.register(db) else { throw SQL(code: sqlite3_extended_errcode(db)) }
            if writing { try run("PRAGMA journal_mode=DELETE"); try run("PRAGMA synchronous=OFF"); try run("PRAGMA foreign_keys=OFF") }
            else { try run("PRAGMA query_only=ON") }
        }
        deinit { sqlite3_close_v2(db) }
        func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw SQL(code: sqlite3_extended_errcode(db)) }
            defer { sqlite3_finalize(s) }
            return try body(s)
        }
        func step(_ s: OpaquePointer) throws -> Bool {
            switch sqlite3_step(s) {
            case SQLITE_DONE: return false
            case SQLITE_ROW: return true
            default: throw SQL(code: sqlite3_extended_errcode(db))
            }
        }
        func each(_ sql: String, _ row: (OpaquePointer) throws -> Void) throws {
            try statement(sql) { s in while try step(s) { try row(s) } }
        }
        @discardableResult func run(_ sql: String) throws -> Int {
            try each(sql) { _ in }; return Int(sqlite3_changes(db))
        }
        func number(_ sql: String) throws -> Int64? {
            try statement(sql) { s in try step(s) && sqlite3_column_type(s, 0) != SQLITE_NULL ? sqlite3_column_int64(s, 0) : nil }
        }
        func good(_ table: String? = nil) throws -> Bool {
            let part = table.map { "(" + quote($0) + ")" } ?? ""
            do { return try statement("PRAGMA main.quick_check" + part) { s in try step(s) && text(s) == "ok" } }
            catch let e as SQL where e.damaged { return false }
        }
        func attach(_ url: URL, as name: String, still: Bool) throws {
            try run("ATTACH \(literal(url.resolvingSymlinksInPath().absoluteString + (still ? "?immutable=1" : "?mode=ro"))) AS \(name)")
        }
        // Separate connections keep a failed read from rolling back rows already saved.
        func copy(_ select: String, from source: Handle, into insert: String, count: inout Int, copied: (OpaquePointer) -> Void = { _ in }) throws {
            try statement(insert) { dst in
                try source.each(select) { src in
                    for i in 0..<sqlite3_bind_parameter_count(dst) {
                        let rc = sqlite3_bind_value(dst, i + 1, sqlite3_column_value(src, i))
                        if rc != SQLITE_OK { throw SQL(code: rc) }
                    }
                    _ = try step(dst); count += Int(sqlite3_changes(db)); sqlite3_reset(dst); copied(src)
                }
            }
        }
    }

    private struct Table {
        let name: String, sql: String
        var id: String { quote(name) }
        var fts: Bool { sql.range(of: #"\bUSING\s+fts5\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        var contentless: Bool { fts && sql.range(of: #"\bcontent\s*=\s*(''|"")"#, options: [.regularExpression, .caseInsensitive]) != nil }
        var shadows: [String] { ["data","idx","content","docsize","config"].map { name + "_" + $0 } }
        var source: String { fts ? quote(name + "_content") : id }
        var withoutID: Bool { sql.range(of: #"\bWITHOUT\s+ROWID\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        func columns(_ h: Handle) throws -> [String] {
            var names = [String]()
            try h.each("PRAGMA main.table_info(\(id))") { names.append(text($0, 1)) }
            return names
        }
        func transfer(_ h: Handle) throws -> ([String], String, String, String) {
            let names = try columns(h), cols = names.map(quote).joined(separator: ",")
            let fields = fts ? "rowid," + cols : cols
            let select = fts ? "id," + names.indices.map { "c\($0)" }.joined(separator: ",") : cols
            let args = Array(repeating: "?", count: names.count + (fts ? 1 : 0)).joined(separator: ",")
            return (names, fields, select, args)
        }
    }
    private struct Schema {
        var tables = [Table](), later = [String]()
        init(_ h: Handle, saved: Bool = false) throws {
            let catalogue = saved ? "backup_schema" : "sqlite_master"
            try h.each("SELECT type,name,sql FROM \(catalogue) WHERE sql IS NOT NULL AND name NOT GLOB 'sqlite_*' ORDER BY rowid") { s in
                let name = text(s, 1), sql = text(s, 2)
                if text(s) == "table" { tables.append(Table(name: name, sql: sql)) }
                else { later.append(sql) }
            }
            let shadows = Set(tables.filter(\.fts).flatMap(\.shadows))
            tables.removeAll { shadows.contains($0.name) }
        }
    }

    private static func build(_ url: URL, _ body: (Handle) throws -> Void) throws {
        for end in ["", "-journal", "-wal", "-shm"] { try remove(file(url, end)) }
        let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        try check(fd >= 0)
        defer { close(fd) }
        do {
            try body(Handle(url, writing: true))
            guard try Handle(url).good() else { throw Damaged() }
            try check(fsync(fd) == 0)
        } catch {
            for end in ["", "-journal", "-wal", "-shm"] { unlink(url.path + end) }
            throw error
        }
    }

    private static func log(_ url: URL) -> URL { url.deletingLastPathComponent().appending(path: "repairs.json") }
    public static func repairs(_ url: URL) -> [Repair] {
        (try? JSONDecoder().decode([Repair].self, from: Data(contentsOf: log(url)))) ?? []
    }
    @discardableResult public static func mark(_ url: URL, _ code: Int32) -> Bool {
        let now = Date()
        guard repairs(url).filter({ (0..<86400).contains(now.timeIntervalSince($0.at)) }).count < 3 else { return false }
        do { try WholeFile.save(Data(String(code).utf8), to: file(url, ".check")); return true }
        catch { return false }
    }

    private struct Backup { let url: URL, at: Date, db: Handle }
    private static func backup(_ url: URL, verify: Bool = true) throws -> Backup? {
        for end in [".backup", ".backup-1"] {
            let u = file(url, end)
            guard let st = try info(u), st.st_size > 0 else { continue }
            do {
                let h = try Handle(u)
                if verify, try !h.good() { continue }
                guard try h.number("SELECT 1 FROM sqlite_master WHERE name='backup_info'") != nil else { continue }
                var at: Date?
                try h.each("SELECT at FROM backup_info") { at = Date(timeIntervalSince1970: sqlite3_column_double($0, 0)) }
                if let at { return Backup(url: u, at: at, db: h) }
            } catch let e as SQL where e.damaged { continue }
        }
        return nil
    }
    public static func backupDate(_ url: URL) -> Date? { (try? backup(url, verify: false))??.at }
    public static func savedSettings(_ url: URL) -> Data? {
        guard let b = try? backup(url) else { return nil }
        return try? b.db.statement("SELECT body FROM backup_settings LIMIT 1") { s -> Data? in
            guard try b.db.step(s) else { return nil }
            return sqlite3_column_blob(s, 0).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(s, 0))) } ?? Data()
        }
    }

    /// The list of saved chats came back from the daily copy, or in part. BackupKit reads the lists on the drives again before it trusts it. The value is another one for each repair.
    public static let copiesUnsure = "copies.unsure"
    private static let omitted: Set<String> = ["history_files", "history_messages", "history_fts", "copies_text", "copies_fts",
        "copies_indexed", "usage_file", "usage_hour", "usage_work", "usage_dirty", "usage_touched", "project_where", "copies_seen", "copies_resume"]
    private static let limited: Set<String> = ["usage_request", "usage_copy", "history_usage"]

    /// One daily copy is made at a time, and none while something is being cleared. `changes`: how often something was, so that a copy that was begun before is never used.
    private struct Turn { var changes = 0, held = 0, isBusy = false }
    private static let turns = Mutex<[String: Turn]>([:])
    /// Clears something while there is no daily copy that has it. They go before the first step, so that a helper that is killed in the middle leaves none.
    public static func withoutCopies<T>(_ url: URL?, isolation: isolated (any Actor)? = #isolation, _ f: () async throws -> T) async throws -> T {
        guard let url else { return try await f() }
        turns.withLock { $0[url.path, default: Turn()].held += 1 }; defer { turns.withLock { $0[url.path]?.held -= 1; $0[url.path]?.changes += 1 } }
        try forget(url); return try await f()
    }
    /// Something was cleared, and no copy has been made since.
    public static func wantsCopy(_ url: URL) -> Bool { var s = stat(); return turns.withLock { ($0[url.path]?.changes ?? 0) > 0 } && lstat(url.path + ".backup", &s) != 0 }
    /// What the owner cleared must not come back with a repair, so the daily copies go. They are the helper's own, and a new one follows.
    /// `all`: also the damaged files that were kept after a repair. What could be read in them is in the database, and a person said that something is to be gone.
    public static func forget(_ url: URL, all: Bool = false) throws {
        try turns.withLock { t in
            t[url.path, default: Turn()].changes += 1; for end in [".backup", ".backup-1"] { try remove(file(url, end)) }
            // One that was cut off. One that is being made now is thrown away by who makes it.
            if t[url.path]?.isBusy != true { for end in ["", "-journal", "-wal", "-shm"] { try remove(file(url, ".backup.new" + end)) } }
        }
        if all { for u in try kept(url) { for end in ["-wal", "-shm", ""] { try remove(file(u, end)) } } }
    }
    private static func lastClear(_ h: Handle) -> String? { (try? h.statement("SELECT v FROM kv WHERE k='records.change'") { s in try h.step(s) ? text(s) : nil }) ?? nil }

    @discardableResult public static func backUp(_ url: URL, settings: URL?, now: Date = Date(), every: TimeInterval = 20*3600) throws -> Bool {
        if let b = try backup(url, verify: false), now.timeIntervalSince(b.at) < every { return false }
        let begun = turns.withLock { t -> Int? in
            var x = t[url.path] ?? Turn(); guard !x.isBusy, x.held == 0 else { return nil }; x.isBusy = true; t[url.path] = x; return x.changes
        }
        guard let begun else { return false }; defer { turns.withLock { $0[url.path]?.isBusy = false } }
        let next = file(url, ".backup.new"), current = file(url, ".backup")
        do {
            let old = try Handle(url)
            try old.run("BEGIN")
            let cleared = lastClear(old)
            guard try old.good() else { throw Damaged() }
            let schema = try Schema(old)
            try build(next) { h in
                try h.run("BEGIN")
                // Keep the definitions for a lost header without maintaining a second set of indexes.
                try h.run("CREATE TABLE backup_schema(type TEXT,name TEXT,sql TEXT)")
                var definitions = 0
                try h.copy("SELECT type,name,sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT GLOB 'sqlite_*' ORDER BY rowid",
                           from: old, into: "INSERT INTO backup_schema VALUES(?,?,?)", count: &definitions)
                var left = [String]()
                let hasT3 = schema.tables.contains { $0.name == "usage_t3" }
                for t in schema.tables {
                    let n = t.name
                    // reader_file only says by which rules the lists that stay behind were read, and it has the paths of chats.
                    if omitted.contains(n) || n == "reader_file" || t.contentless { left.append(n); continue }
                    let total = try old.number("SELECT count(*) FROM \(t.source)") ?? 0
                    let isLarge = limited.contains(n) && total > 500_000
                    if isLarge { left.append(n) }
                    // What was learnt from T3 Code may have no chat any more, so nobody could count it again. Only that is kept of a large table.
                    if isLarge, !hasT3 || !["usage_request", "usage_copy"].contains(n) { continue }
                    try h.run(t.sql)
                    let (_, fields, select, args) = try t.transfer(h)
                    var copied = 0
                    if isLarge {
                        try h.copy("SELECT \(select) FROM \(t.source) WHERE key IN (SELECT k FROM usage_t3)", from: old, into: "INSERT INTO \(t.id)(\(fields)) VALUES(\(args))", count: &copied)
                        continue
                    }
                    try h.copy("SELECT \(select) FROM \(t.source) NOT INDEXED", from: old, into: "INSERT INTO \(t.id)(\(fields)) VALUES(\(args))", count: &copied)
                    guard Int64(copied) == total, try h.number("SELECT count(*) FROM \(t.id)") == total else { throw Damaged() }
                    if t.sql.uppercased().contains("AUTOINCREMENT"), let seq = try old.number("SELECT seq FROM sqlite_sequence WHERE name=\(literal(n))") {
                        try sequence(h, n, seq)
                    }
                }
                try h.run("CREATE TABLE backup_info(at REAL, left_out TEXT)")
                try h.run("INSERT INTO backup_info VALUES(\(now.timeIntervalSince1970),\(literal(left.joined(separator: ","))))")
                if let settings {
                    let data = try Data(contentsOf: settings)
                    try h.run("CREATE TABLE backup_settings(name TEXT, body BLOB)")
                    try h.statement("INSERT INTO backup_settings VALUES(\(literal(settings.lastPathComponent)),?)") { s in
                        let rc = data.withUnsafeBytes { sqlite3_bind_blob64(s, 1, $0.baseAddress, UInt64(data.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                        guard rc == SQLITE_OK else { throw SQL(code: rc) }
                        _ = try h.step(s)
                    }
                }
                try h.run("COMMIT")
            }
            try old.run("COMMIT")
            // The owner cleared something while this was being written. It would be in here, so this copy goes and the next one is made without it.
            if lastClear(old) != cleared { try remove(next); return false }
        } catch let e as SQL where e.damaged { mark(url, SQLITE_CORRUPT); throw Damaged() }
        catch is Damaged { mark(url, SQLITE_CORRUPT); throw Damaged() }
        return try turns.withLock { t in
            guard let x = t[url.path], x.changes == begun, x.held == 0 else { try remove(next); return false }
            if try info(current) != nil { try check(rename(current.path, current.path + "-1") == 0) }
            try check(rename(next.path, current.path) == 0); return true
        }
    }

    private static func sequence(_ h: Handle, _ name: String, _ n: Int64) throws {
        let key = literal(name)
        if try h.run("UPDATE sqlite_sequence SET seq=max(seq,\(n)) WHERE name=\(key)") == 0 {
            try h.run("INSERT INTO sqlite_sequence VALUES(\(key),\(n))")
        }
    }

    private static func attempt<T>(_ f: () throws -> T) throws -> T? {
        do { return try f() } catch let e as SQL where e.damaged { return nil }
    }

    private static func salvage(_ t: Table, _ old: Handle, _ h: Handle, _ fields: String, _ select: String, _ args: String) throws -> Int {
        var count = 0
        let insert = "INSERT OR IGNORE INTO main.\(t.id)(\(fields)) VALUES(\(args))"
        let read = "SELECT " + select + (t.withoutID ? "" : ",rowid") + " FROM \(t.source) NOT INDEXED"
        try h.run("BEGIN")
        if t.withoutID {
            var keys = [(Int64, String)]()
            try h.each("PRAGMA main.table_info(\(t.id))") { s in
                let pos = sqlite3_column_int64(s, 5)
                if pos > 0 { keys.append((pos, quote(text(s, 1)))) }
            }
            for direction in [" ASC", " DESC"] {
                let order = keys.sorted { $0.0 < $1.0 }.map { $0.1 + direction }.joined(separator: ",")
                _ = try attempt { try h.copy(read + " ORDER BY " + order, from: old, into: insert, count: &count) }
            }
        } else {
            let ids = "SELECT rowid FROM \(t.source) NOT INDEXED"
            let top: Int64? = try attempt { try old.number(ids + " ORDER BY rowid DESC LIMIT 1") } ?? nil
            var last: Int64?, seek: Int64?, limit = 500
            while true {
                if let last, last >= (top ?? .max) { break }
                let after = seek.map { " WHERE rowid>=\($0)" } ?? last.map { " WHERE rowid>\($0)" } ?? ""
                let before = count
                let ok = try attempt {
                    try h.copy(read + after + " ORDER BY rowid LIMIT \(limit)", from: old, into: insert, count: &count) { s in
                        last = sqlite3_column_int64(s, sqlite3_column_count(s) - 1); seek = nil
                    }
                    return true
                }
                if ok == true {
                    if count - before < limit { break }
                    limit = 500; continue
                }
                if limit > 1 { limit = 1; continue }
                // Seek past a broken leaf, then narrow the gap to the first readable key.
                var low = seek ?? last ?? Int64.min, step: Int64 = 1, high: Int64?
                let end = top ?? Int64.max
                func probe(_ x: Int64) throws -> Bool {
                    try attempt { try old.statement(read + " WHERE rowid>=\(x) ORDER BY rowid LIMIT 1") { try old.step($0) } } != nil
                }
                while low < end {
                    let next = min(end, low > Int64.max - step ? .max : low + step)
                    if try probe(next) { high = next; break }
                    low = next; step = step > Int64.max / 2 ? .max : step * 2
                }
                guard var upper = high else { break }
                while upper - low > 1 {
                    let mid = low + (upper - low) / 2
                    if try probe(mid) { upper = mid } else { low = mid }
                }
                seek = upper; limit = 500
            }
        }
        try h.run("COMMIT")
        return count
    }

    private static func restore(_ h: Handle, _ old: Handle?, _ schema: Schema, _ b: Backup?, _ r: inout Repair) throws {
        var incomplete = Set<String>()
        for t in schema.tables { try h.run(t.sql) }
        for t in schema.tables {
            if t.contentless { r.cut.append(t.name); continue }
            let (names, fields, select, args) = try t.transfer(h)
            var cut = old == nil
            if let old {
                try h.run("SAVEPOINT whole")
                do {
                    let n = try h.run("INSERT INTO main.\(t.id)(\(fields)) SELECT \(select) FROM old.\(t.source) NOT INDEXED")
                    try h.run("RELEASE whole"); r.rows += n
                } catch let e as SQL where e.damaged {
                    if sqlite3_get_autocommit(h.db) == 0 { try h.run("ROLLBACK") }
                    cut = true
                    r.rows += try salvage(t, old, h, fields, select, args)
                }
            }
            if let old, t.fts, !cut {
                for shadow in t.shadows where try !old.good(shadow) { cut = true; break }
            }
            if cut {
                r.cut.append(t.name)
                let copied = try b?.db.number("SELECT 1 FROM sqlite_master WHERE type='table' AND name=\(literal(t.name))") != nil
                let isPart = try copied && b?.db.number("SELECT 1 FROM backup_info WHERE instr(','||left_out||',',\(literal("," + t.name + ",")))>0") != nil
                // A whole backup has matching positions. A salvaged table can be behind them, as can one left out for size.
                if old != nil || !copied || isPart { incomplete.insert(t.name) }
                // A pending change only belongs to the settings write in progress at that instant.
                // Keep a surviving journal, but never roll a later file back from yesterday's journal.
                if let b, copied, t.name != "setup_pending" {
                    let available = Set(try t.columns(b.db))
                    let common = names.filter { available.contains($0) }.map(quote).joined(separator: ",")
                    let list = t.fts ? "rowid," + common : common
                    if !common.isEmpty {
                        r.fromBackup += try h.run("INSERT OR IGNORE INTO main.\(t.id)(\(list)) SELECT \(list) FROM bak.\(t.id) EXCEPT SELECT \(list) FROM main.\(t.id)")
                    }
                }
            }
            if t.sql.uppercased().contains("AUTOINCREMENT") {
                let query = "SELECT seq FROM sqlite_sequence WHERE name=\(literal(t.name))"
                if let old {
                    let oldSeq: Int64? = try attempt { try old.number(query) } ?? nil
                    if let oldSeq { try sequence(h, t.name, oldSeq) }
                }
                if let b, try b.db.number("SELECT 1 FROM sqlite_master WHERE name='sqlite_sequence'") != nil,
                   let seq = try b.db.number(query) { try sequence(h, t.name, seq) }
            }
        }
        try h.run("BEGIN")
        for sql in schema.later { try h.run(sql) }
        let tables = Set(schema.tables.map(\.name)), cut = Set(r.cut)
        // A daily copy may predate a decision to stop sharing or lower agent access.
        if cut.contains("kv") {
            try h.run("DELETE FROM kv WHERE k='sync.chats.on' OR k GLOB 'sync.chats.with.*' OR k GLOB 'sync.shared.*' OR k GLOB 'sync.agreed.*'")
            try h.run("INSERT OR REPLACE INTO kv(k,v) VALUES('setup.start','read')")
            // Keep destinations and counters, but do not resume sending or receiving from a stale decision.
            try h.run("UPDATE kv SET v=json_set(v,'$.on',json('false'),'$.takes',json('[]')) WHERE k='carry.plan' AND json_valid(v)")
            try h.run("UPDATE kv SET v=json_set(v,'$.on',json('false'),'$.everyMac',json('false')) WHERE k='mailbox' AND json_valid(v)")
        }
        if cut.contains("setup_choice") {
            try h.run(#"INSERT OR REPLACE INTO setup_choice(field,value) VALUES('access.level','"read"')"#)
            try h.run("UPDATE setup_choice SET value='false' WHERE field IN ('history.on','history.keep')")
        }
        // Older copies without backup_schema may not even have a definition for an omitted table.
        let lostUsage = !incomplete.isDisjoint(with: ["usage_request","usage_copy","usage_name","usage_total"])
            || (tables.contains("usage_peer") && (!tables.contains("usage_request") || !tables.contains("usage_copy")))
        let rewind = lostUsage || !incomplete.isDisjoint(with: ["usage_inbox","usage_move_wait","usage_peer"])
        if rewind {
            // The last waiting page also supplies a cursor. Ask for the pages together again, leaving local clear dates and revisions alone.
            for name in ["usage_inbox","usage_move_wait"] where tables.contains(name) { try h.run("DELETE FROM \(name)") }
            if tables.contains("usage_peer") {
                // Removed Macs are known only here. Keep their end dates, but no period before then is assured.
                try h.run("""
                    UPDATE usage_peer SET book='',cursor=0,coverage=CASE WHEN json_valid(coverage)
                    THEN json_remove(json_set(coverage,'$.complete',json('false')),'$.from') ELSE coverage END
                    """)
            }
            if tables.contains("kv") {
                try h.run("DELETE FROM kv WHERE k GLOB 'usage_totals/*' OR k GLOB 'usage_moved.*' OR k GLOB 'usage_later.*'")
                if lostUsage { try h.run("DELETE FROM kv WHERE k='usage_coverage'") }
            }
        }
        r.readAgain = try reset(h, schema, cut) || rewind
        // What was learnt from T3 Code goes with its request, and its file is read again.
        if lostUsage, tables.isSuperset(of: ["usage_t3", "usage_request"]) { try h.run("DELETE FROM usage_t3 WHERE k NOT IN (SELECT key FROM usage_request)") }
        if tables.contains("kv") {
            if lostUsage { try h.run("DELETE FROM kv WHERE k IN ('usage_t3_stamp','usage_t3_slots')") }
            // The search has everything only after the next whole pass.
            if !cut.isDisjoint(with: Self.readAgain) { try h.run("UPDATE kv SET v='0' WHERE k='history_read_once'") }
            // Other Macs may already have seen revisions newer than even a complete daily copy.
            if old == nil || lostUsage || !cut.isDisjoint(with: ["kv","usage_moved","run_note","project_entry"]) {
                try h.run("UPDATE kv SET v=\(literal(UUID().uuidString)) WHERE k='usage_book'")
            }
            // Which chats were read before is not sure any more. So what a person cleared until now is told from what is new by its date (`Cleared`).
            for f in ["history_files", "usage_file"] where cut.contains(f) || f == "usage_file" && (lostUsage || !cut.isDisjoint(with: Self.countedAgain)) {
                try h.run("INSERT OR REPLACE INTO kv(k,v) VALUES('records.lost.\(f)','\(Date().timeIntervalSince1970)')")
            }
            if cut.contains("copies_version") { try h.run("INSERT OR REPLACE INTO kv(k,v) VALUES('\(copiesUnsure)','\(UUID().uuidString)')") }
            // The damaged file is kept, and has what was just being taken away.
            try h.run("UPDATE kv SET v='files,'||v WHERE k='wipe.due' AND v<>'' AND instr(v,'files')=0")
        }
        try h.run("COMMIT")
    }

    /// When one of these was hurt, the tokens of all chats are counted again.
    private static let countedAgain: Set<String> = ["usage_file", "usage_request", "usage_copy", "usage_name", "usage_run", "usage_total"]
    /// When one of these was hurt, all chats are read again for the search.
    private static let readAgain: Set<String> = ["history_files", "history_runs", "history_messages", "history_fts"]
    private static func reset(_ h: Handle, _ schema: Schema, _ cut: Set<String>) throws -> Bool {
        let tables = Set(schema.tables.map(\.name))
        var changed = false
        // WordIndex keeps no text of its own. Queue the surviving messages for its cutter.
        for (name, rows) in [("history_words","history_messages"), ("copies_words","copies_text")]
            where cut.contains(name) && tables.contains(name + "_due") && tables.contains(rows) {
            try h.run("INSERT OR IGNORE INTO \(name)_due SELECT seq FROM \(rows)"); changed = true
        }
        if !cut.isDisjoint(with: readAgain), tables.contains("history_files") {
            try h.run("UPDATE history_files SET complete=0,state=NULL"); changed = true
        }
        if cut.contains(where: { $0.hasPrefix("copies_") }) {
            for n in ["copies_seen","copies_indexed"] where tables.contains(n) { try h.run("DELETE FROM \(n)"); changed = true }
        }
        if !cut.isDisjoint(with: countedAgain), tables.contains("usage_file") {
            try h.run("DELETE FROM usage_file"); changed = true
        }
        // Repair copies the rows before reinstalling the triggers that withdraw completed days.
        if tables.contains("change_day"), !cut.isDisjoint(with: ["usage_request", "usage_name", "change_sum"]) {
            try h.run("DELETE FROM change_day"); changed = true
        }
        if cut.contains("usage_name") {
            for t in schema.tables where ["usage_request","usage_copy"].contains(t.name) {
                let ids = try t.columns(h).filter { ["run","mac","model","project","account","chat"].contains($0) }
                if !ids.isEmpty {
                    let missing = ids.map { "\(quote($0)) NOT IN (SELECT id FROM usage_name)" }.joined(separator: " OR ")
                    try h.run("DELETE FROM \(t.id) WHERE \(missing)"); changed = true
                }
            }
        }
        if cut.contains(where: { $0.hasPrefix("usage_") }) {
            if tables.contains("usage_dirty"), tables.contains("usage_request") {
                try h.run("INSERT OR IGNORE INTO usage_dirty(hour) SELECT DISTINCT CAST(at/3600 AS INTEGER)*3600 FROM usage_request")
                changed = true
            }
            for t in ["usage_hour", "usage_work"] where tables.contains(t) { try h.run("DELETE FROM \(t)"); changed = true }
        }
        return changed
    }

    private static func kept(_ url: URL) throws -> [URL] {
        let folder = url.deletingLastPathComponent(), prefix = url.lastPathComponent + ".damaged-"
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
            $0.hasPrefix(prefix) && $0.dropFirst(prefix.count).range(of: #"^[0-9]{8}-[0-9]{6}$"#, options: .regularExpression) != nil
        }.sorted(by: >).map { folder.appending(path: $0) }
    }
    private static func aside(_ url: URL, _ now: Date) throws -> URL {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(secondsFromGMT: 0); format.dateFormat = "yyyyMMdd-HHmmss"
        var at = now
        while true {
            let u = file(url, ".damaged-" + format.string(from: at))
            if try info(file(u, "-wal")) == nil {
                if link(url.path, u.path) == 0 { return u }
                try check(errno == EEXIST)
            }
            at.addTimeInterval(1)
        }
    }

    public static func isBusy(_ e: Error) -> Bool { let code = (e as? SQL)?.code ?? (e as? Database.SQLError)?.code; return code.map { $0 & 0xff == SQLITE_BUSY } ?? false }
    /// Reads the whole file. nil: it could not be read now, which says nothing about it.
    public static func isSound(_ url: URL) -> Bool? { try? Handle(url).good() }

    public static func healIfNeeded(_ url: URL, now: Date = Date()) throws -> Repair? {
        try healIfNeeded(url, now: now, maxPages: nil)
    }
    static func healIfNeeded(_ url: URL, now: Date, maxPages: Int?) throws -> Repair? {
        let st = try info(url)
        let marker = file(url, ".check"), wal = file(url, "-wal"), shm = file(url, "-shm")
        // A stop between unlink and rename leaves the original inode at both names.
        if let st, st.st_nlink > 1, try info(wal) == nil {
            for u in try kept(url) where try info(u)?.st_ino == st.st_ino {
                if try info(file(u, "-wal")) != nil { try check(link(u.path + "-wal", wal.path) == 0); break }
            }
        }
        let marked = try info(marker) != nil
        let empty = try (st?.st_size ?? 0) == 0 && (info(file(url, ".backup")) != nil || info(file(url, ".backup-1")) != nil)
        // Both a first start and a deliberate reset have no daily copies.
        if st == nil, !empty { return nil }
        var source: Handle?, schema: Schema?
        if !empty {
            do {
                let old = try Handle(url)
                _ = try old.number("SELECT count(*) FROM sqlite_master")
                guard marked else { return nil }
                let code = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                if try old.good(), code != "267" { try remove(marker); return nil }
                schema = try Schema(old); source = old
            } catch let e as SQL where e.damaged { source = nil }
        }
        let b = try backup(url), next = file(url, ".new")
        if empty, b == nil { throw Damaged() } // do not rotate unreadable copies away
        if schema == nil, let b {
            let saved = try b.db.number("SELECT 1 FROM sqlite_master WHERE name='backup_schema'") != nil
            schema = try Schema(b.db, saved: saved)
            if !saved { schema?.tables.removeAll { ["backup_info","backup_settings"].contains($0.name) } }
        }
        var r = Repair(at: now, why: empty ? "empty" : schema == nil ? "unreadable" : "damaged",
                       kept: nil, rows: 0, fromBackup: 0, cut: [], backupAt: b?.at, readAgain: false)
        try build(next) { h in
            if let maxPages { try h.run("PRAGMA max_page_count=\(maxPages)") }
            try h.run("PRAGMA user_version=0")
            if let source { try h.attach(url, as: "old", still: source.still) }
            if let b { try h.attach(b.url, as: "bak", still: b.db.still) }
            if let schema { try restore(h, source, schema, b, &r) }
        }
        source = nil
        if st == nil {
            // Never replay an orphan journal against the restored file, or replace a file that arrived during the repair.
            guard try info(url) == nil else { throw POSIXError(.EEXIST) }
            let aside = url.path + ".orphan-" + UUID().uuidString
            for end in ["-wal","-shm","-journal"] where try info(file(url, end)) != nil {
                try check(renamex_np(url.path + end, aside + end, UInt32(RENAME_EXCL)) == 0)
            }
            try check(renamex_np(next.path, url.path, UInt32(RENAME_EXCL)) == 0)
        } else {
            let saved = try aside(url, now)
            r.kept = saved.lastPathComponent
            if try info(wal) != nil { try check(link(wal.path, saved.path + "-wal") == 0) }
            try remove(shm); try remove(wal)
            try check(rename(next.path, url.path) == 0)
        }
        try remove(marker)
        try WholeFile.save(JSONEncoder().encode((repairs(url) + [r]).suffix(20)), to: log(url))
        for u in try kept(url).dropFirst(2) { try remove(file(u, "-wal")); try remove(u) }
        return r
    }
}
