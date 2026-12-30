import Darwin
import Foundation
import SQLite3

/// One new file. It is made in the helper's own folder, copied beside its place at the end, read back, and only then given its name. So a half-written one is never found there and nothing is ever replaced.
public final class ExportFile {
    public enum Format: String, Sendable { case jsonl, sqlite }
    private let format: Format, draft: URL
    private var db: OpaquePointer?, handle: FileHandle?, statements: [String: OpaquePointer] = [:]
    public private(set) var records = 0
    private var writable = true
    private static let knownRecords = Set(ExportSchema.records.map(\.name))

    public init(_ format: Format, in work: URL) throws {
        self.format = format; draft = work.appending(path: "export-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: draft.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Failure(.failed, "The export could not be started. No file was made.", fix: "Check the free space on this Mac.") }
        if format == .jsonl { handle = try FileHandle(forWritingTo: draft); return }
        guard sqlite3_open_v2(draft.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw failed() }
        // An ordinary journal, so the one file is all there is and any tool can read it.
        try run("PRAGMA journal_mode=DELETE; PRAGMA synchronous=OFF; BEGIN; CREATE TABLE field(record TEXT, name TEXT, type TEXT, unit TEXT, source TEXT, empty TEXT, PRIMARY KEY(record,name))")
        for r in ExportSchema.records where r.name != "end" {
            try run("CREATE TABLE \"\(r.name)\"(\(r.fields.map { "\"\($0.name)\" \(ExportSchema.sqlType($0))" }.joined(separator: ",")))")
            for f in r.fields { try insert("field", ["record", "name", "type", "unit", "source", "empty"], ["record": .string(r.name), "name": .string(f.name), "type": .string(f.type), "unit": .string(f.unit), "source": .string(f.source), "empty": .string(f.empty)]) }
        }
    }
    deinit { close(); try? FileManager.default.removeItem(at: draft) }

    /// Records as the `export` verb gives them: {"record": NAME, …}.
    public func add(_ all: [JSONValue]) throws {
        guard writable else { throw failed() }
        writable = false
        let encoder = Wire.encoder()
        for r in all {
            try Task.checkCancellation()
            guard case .object(let o) = r, let name = o["record"]?.string, Self.knownRecords.contains(name) else { throw failed() }
            if format == .jsonl {
                guard let handle else { throw failed() }
                var d = try encoder.encode(r); d.append(10)
                do { try handle.write(contentsOf: d) } catch { throw failed() }
            } else if name != "end" {
                let f = ExportSchema.fields(name).map(\.name)
                guard !f.isEmpty else { throw failed() }
                try insert(name, f, o)
            }
            records += 1
        }
        writable = true
    }
    /// Copies the finished file to `folder`. A name that is taken gets a number.
    public func finish(_ name: String, in folder: URL) throws -> (url: URL, bytes: Int64) {
        guard writable else { throw failed() }
        writable = false
        try Task.checkCancellation()
        if let handle {
            do { try handle.close() } catch { throw failed() }
            self.handle = nil
        }
        if format == .sqlite { try run("CREATE UNIQUE INDEX run_id ON run(run_id); CREATE INDEX run_started ON run(started); COMMIT") }
        close()
        for i in 1...100 {
            let to = folder.appending(path: "\(name)\(i == 1 ? "" : "-\(i)").\(format.rawValue)")
            if exists(to) { continue }
            var bytes: Int64 = 0
            let why = try place(to, bytes: &bytes)
            if why == 0 { return (to, bytes) }
            if why == EEXIST { continue }
            throw Failure(.failed, why == ENOSPC || why == EDQUOT ? "There is not enough space there. No file was made." : why == EPERM || why == EACCES ? "The helper may not write in that folder. No file was made." : "The file could not be written there. No file was made.", fix: "Choose another folder, or write it yourself: MacAgentHelper export all --format jsonl > FILE")
        }
        throw Failure(.notMet, "That folder has too many exports with this name. No file was made.", fix: "Choose another folder.")
    }

    private func exists(_ u: URL) -> Bool { var s = stat(); return lstat(u.path, &s) == 0 }
    /// Written beside its place under a name nobody reads, sent to the disk, read back and compared, and only then given its own name. 0, or the system's reason: then nothing of it stays.
    private func place(_ to: URL, bytes: inout Int64) throws -> Int32 {
        let from = open(draft.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC); guard from >= 0 else { return errno }; defer { Darwin.close(from) }
        let part = to.deletingLastPathComponent().path + "/.agenthelper-part-" + UUID().uuidString, new = open(part, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600); guard new >= 0 else { return errno == EEXIST ? EIO : errno }
        var renamed = false
        defer { Darwin.close(new); if !renamed { unlink(part) } }
        _ = fcntl(new, F_NOCACHE, 1); errno = 0
        var a = [UInt8](repeating: 0, count: 1 << 20), b = a
        func fill(_ f: Int32, _ d: inout [UInt8]) -> Int { var n = 0; while n < d.count { let k = d.withUnsafeMutableBytes { Darwin.read(f, $0.baseAddress! + n, $0.count - n) }; if k < 0, errno == EINTR { continue }; if k < 0 { return -1 }; if k == 0 { break }; n += k }; return n }
        while true { try Task.checkCancellation(); let n = fill(from, &a); guard n >= 0 else { return errno }; if n == 0 { break }; var at = 0
            while at < n { let k = a.withUnsafeBytes { Darwin.write(new, $0.baseAddress! + at, n - at) }; if k < 0, errno == EINTR { continue }; guard k > 0 else { return errno == 0 ? EIO : errno }; at += k }; bytes += Int64(n) }
        guard fsync(new) == 0 else { return errno }; guard lseek(from, 0, SEEK_SET) == 0, lseek(new, 0, SEEK_SET) == 0 else { return EIO }
        while true { try Task.checkCancellation(); let n = fill(from, &a), m = fill(new, &b); guard n >= 0, n == m, a[..<n] == b[..<m] else { return EIO }; if n == 0 { break } }
        try Task.checkCancellation()
        // Both operations refuse an existing destination, including a dangling link.
        // A placeholder followed by an ordinary rename would allow a racing replacement.
        if renamex_np(part, to.path, UInt32(RENAME_EXCL)) == 0 { renamed = true; return 0 }
        guard errno == ENOTSUP || errno == EINVAL else { return errno }
        return link(part, to.path) == 0 ? 0 : errno
    }

    private func close() { for s in statements.values { sqlite3_finalize(s) }; statements = [:]; if let db { sqlite3_close(db) }; db = nil; try? handle?.close(); handle = nil }
    private func failed() -> Failure { Failure(.failed, "The export could not be written. No file was made.", fix: "Check the free space on this Mac.") }
    private func run(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failed() } }
    private func insert(_ table: String, _ fields: [String], _ o: [String: JSONValue]) throws {
        let s: OpaquePointer
        if let have = statements[table] { s = have } else {
            var new: OpaquePointer?; guard sqlite3_prepare_v2(db, "INSERT INTO \"\(table)\" VALUES(\(fields.map { _ in "?" }.joined(separator: ",")))", -1, &new, nil) == SQLITE_OK, let new else { throw failed() }; statements[table] = new; s = new
        }
        guard sqlite3_reset(s) == SQLITE_OK, sqlite3_clear_bindings(s) == SQLITE_OK else { throw failed() }
        for (i, f) in fields.enumerated() {
            let n = Int32(i + 1), copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let result = switch o[f] {
            case .string(let t)?: sqlite3_bind_text(s, n, t, Int32(clamping: t.utf8.count), copy)
            case .bool(let b)?: sqlite3_bind_int(s, n, b ? 1 : 0)
            case .number(let d)?: if d == d.rounded(), abs(d) < 9e15 { sqlite3_bind_int64(s, n, Int64(d)) } else { sqlite3_bind_double(s, n, d) }
            default: sqlite3_bind_null(s, n)
            }
            guard result == SQLITE_OK else { throw failed() }
        }
        guard sqlite3_step(s) == SQLITE_DONE else { throw failed() }
    }
}
