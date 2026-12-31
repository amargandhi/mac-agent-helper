import Darwin
import Foundation
import HelperCore
import SQLite3

/// Graph readings kept by an earlier copy of this helper's own database: a backup made before a reinstall, or the folder an uninstall put aside.
/// They were real readings from the providers at the time, so they go on the same graphs. Nothing this Mac read itself is ever changed:
/// only a reading from before this Mac's first own reading of that limit is added, and only where none is at that time already.
/// Each added reading keeps where it came from in `old_copy_reading`, and the file it was read from is kept once, in `old_copy_file`.
enum OldCopy {
    /// The source an added reading has in `sample`, so it is never taken for one this Mac read.
    static let source = "old copy"
    static let schema = """
        CREATE TABLE IF NOT EXISTS old_copy_file(id INTEGER PRIMARY KEY AUTOINCREMENT, file TEXT NOT NULL, file_size INTEGER, file_modified REAL, imported REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS old_copy_reading(series TEXT NOT NULL, at REAL NOT NULL, value REAL, was TEXT NOT NULL, file INTEGER NOT NULL, PRIMARY KEY(series, at)) WITHOUT ROWID
        """
    /// More than any copy has held (a year of readings every few minutes for a handful of limits); past it the file is not one of ours.
    static let most = 500_000
    /// Reading the copy stops after this long: a file made to keep SQLite busy for ever is not one of ours.
    static let longest: TimeInterval = 60

    struct Point: Sendable, Equatable { let series: String, at: Double, value: Double?, src: String }

    /// `usage/<provider>/<id>/<limit>` and `resets/<provider>/<id>/<limit>`: what the limit graphs and their resets are kept as.
    static func usable(_ series: String) -> Bool {
        let p = series.split(separator: "/", omittingEmptySubsequences: false)
        guard p.count == 4, p[0] == "usage" || p[0] == "resets", Provider(rawValue: String(p[1])) != nil, series.utf8.count <= 160 else { return false }
        return p[2...].allSatisfy { part in !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 } }
    }

    /// Reads the copy without changing it, its folder or its side files.
    static func read(_ path: String, live: URL, now: Date) throws -> (points: [Point], skipped: Int) {
        guard path.hasPrefix("/") else { throw Failure(.usage, OldCopyWords.needFile, fix: OldCopyWords.needFileFix) }
        var info = stat(), wal = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw Failure(.notFound, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
        var mine = stat()
        if stat(live.path, &mine) == 0, mine.st_dev == info.st_dev, mine.st_ino == info.st_ino { throw Failure(.usage, OldCopyWords.isLive) }
        // Read as it is, the copy cannot take in what its side file still holds. That part would be missed without a word.
        if lstat(path + "-wal", &wal) == 0, wal.st_size > 0 { throw Failure(.notMet, OldCopyWords.sideFile, fix: OldCopyWords.sideFileFix) }
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        // The file itself is no link (checked above). A folder above it may be one, as /var is, and SQLite refuses any link on the way.
        guard let real = realpath(path, nil) else { throw Failure(.notFound, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
        let name = URL(fileURLWithPath: String(cString: real)).absoluteString + "?immutable=1"; free(real)
        guard sqlite3_open_v2(name, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db,
              sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK else { throw Failure(.failed, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
        // Found in review: a `sample` view over an endless query held a core until the helper restarted. Only a plain table is read, and never for longer than `longest`.
        let deadline = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        deadline.initialize(to: ProcessInfo.processInfo.systemUptime + longest)
        sqlite3_progress_handler(db, 2000, { pointer in
            guard let pointer else { return 1 }
            return ProcessInfo.processInfo.systemUptime >= pointer.assumingMemoryBound(to: Double.self).pointee ? 1 : 0
        }, deadline)
        defer { sqlite3_progress_handler(db, 0, nil, nil); deadline.deinitialize(count: 1); deadline.deallocate() }
        guard plainTable(db) else { throw Failure(.failed, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
        var s: OpaquePointer?
        defer { sqlite3_finalize(s) }
        let sql = """
            SELECT series, at, value, src FROM sample
            WHERE (series >= 'usage/' AND series < 'usage0') OR (series >= 'resets/' AND series < 'resets0') ORDER BY series, at
            """
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw Failure(.failed, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
        var points: [Point] = [], skipped = 0, rc = sqlite3_step(s)
        let end = now.timeIntervalSince1970
        while rc == SQLITE_ROW {
            guard points.count + skipped < most else { throw Failure(.failed, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
            func text(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
            let series = text(0) ?? "", at = sqlite3_column_double(s, 1), src = text(3) ?? ""
            let value: Double? = sqlite3_column_type(s, 2) == SQLITE_NULL ? nil : sqlite3_column_double(s, 2)
            let fits = series.hasPrefix("usage/") ? value.map { $0.isFinite && $0 >= 0 } ?? true : value.map { $0.isFinite && $0 > 0 } ?? true
            if usable(series), at.isFinite, at >= 1_577_836_800, at <= end, fits, src.utf8.count <= 80 {
                points.append(Point(series: series, at: at, value: value, src: src))
            } else { skipped += 1 }
            rc = sqlite3_step(s)
        }
        guard rc == SQLITE_DONE else { throw Failure(.failed, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
        return (points, skipped)
    }

    /// `sample` is an ordinary table of the main database: not a view, not a virtual table, not a temporary one, and with no generated
    /// or hidden column, which SQLite works out inside one step where the time limit cannot stop it (found in review).
    static func plainTable(_ db: OpaquePointer) -> Bool {
        func one(_ sql: String) -> String? {
            var q: OpaquePointer?
            defer { sqlite3_finalize(q) }
            guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK, let q, sqlite3_step(q) == SQLITE_ROW else { return nil }
            let v = sqlite3_column_text(q, 0).map { String(cString: $0) }
            return sqlite3_step(q) == SQLITE_DONE ? v : nil
        }
        return one("SELECT type FROM pragma_table_list WHERE schema = 'main' AND name = 'sample' COLLATE NOCASE") == "table"
            && one("SELECT count(*) FROM main.pragma_table_xinfo('sample') WHERE hidden <> 0") == "0"
            && one("SELECT count(*) FROM main.pragma_table_xinfo('sample')").flatMap(Int.init).map { $0 > 0 } == true
    }

    static func save(path: String, live: URL, now: Date, db: Database) async throws -> OldCopyCount {
        let (points, skipped) = try read(path, live: live, now: now)
        var info = stat(); _ = lstat(path, &info)
        let size = Int64(info.st_size), modified = Double(info.st_mtimespec.tv_sec)
        return try await db.atomically { d in
            for statement in schema.split(separator: ";") { try d.run(String(statement)) }
            var file: Int64?
            var count = OldCopyCount(file: path), touched = Set<String>()
            count.skipped = skipped
            var cutoffs: [String: Double?] = [:]
            for p in points {
                // Counted only for the graphs themselves. A reset goes with them and follows the same rules.
                let graph = p.series.hasPrefix("usage/")
                // This Mac's own first reading of the limit, and everything after it, stays as it is.
                let cutoff: Double?
                if let known = cutoffs[p.series] { cutoff = known } else {
                    cutoff = try d.run("SELECT min(at) at FROM sample WHERE series=? AND src<>?", [.text(p.series), .text(source)]).first?["at"]?.double
                    cutoffs[p.series] = .some(cutoff)
                }
                if let cutoff, p.at >= cutoff { if graph { count.later += 1 }; continue }
                if try !d.run("SELECT 1 x FROM sample WHERE series=? AND at=? LIMIT 1", [.text(p.series), .real(p.at)]).isEmpty { if graph { count.already += 1 }; continue }
                try d.record(p.series, p.value, at: Date(timeIntervalSince1970: p.at), src: source)
                if file == nil {
                    file = try d.run("INSERT INTO old_copy_file(file,file_size,file_modified,imported) VALUES(?,?,?,?) RETURNING id", [.text(path), .int(size), .real(modified), .real(now.timeIntervalSince1970)]).first?["id"]?.int
                }
                guard let fid = file else { throw Failure(.failed, OldCopyWords.unreadable, fix: OldCopyWords.unreadableFix) }
                try d.run("INSERT OR REPLACE INTO old_copy_reading(series,at,value,was,file) VALUES(?,?,?,?,?)", [.text(p.series), .real(p.at), p.value.map { .real($0) } ?? .null, .text(p.src), .int(fid)])
                guard graph else { continue }
                count.new += 1; touched.insert(p.series)
                let t = Date(timeIntervalSince1970: p.at)
                count.from = min(count.from ?? t, t); count.to = max(count.to ?? t, t)
            }
            count.series = touched.count
            return count
        }
    }
}
