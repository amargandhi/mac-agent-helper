import Foundation
import HelperCore

/// What is known about one source file: this much of it, with this hash, was read back from the new place.
/// `seen`, `changed` and `ino` are the dates and file id the copy had then. `from` and `fromIno` are the same for the source: an edit can keep a file's
/// length and date, but not these. 0 means not known. `kept` is its name there when that is not its own.
struct Row: Sendable, Equatable { var size: Int64; var mtime: Int64; var sha: String; var mode: UInt16; var verified: Bool; var kept: String?; var seen: Int64 = 0; var changed: Int64 = 0; var ino: Int64 = 0; var from: Int64 = 0; var fromIno: Int64 = 0
    func isStill(_ e: Entry?) -> Bool { e.map { $0.kind == .file && $0.size == size && $0.mtime == seen && $0.ctime == changed && $0.ino == ino } ?? false }
    func matches(_ e: Entry?) -> Bool { e.map { $0.kind == .file && $0.size == size && $0.mtime == mtime && (fromIno == 0 || fromIno == $0.ino && from == $0.ctime) } ?? false }
}

/// One per source folder. Kept in memory while working and saved in batches, so a crash costs a few seconds of copying at most.
final class Manifest: @unchecked Sendable {
    let set: String
    private let lock = NSLock(); private var rows: [String: Row], dirty: Set<String> = []
    init(set: String, rows: [String: Row] = [:]) { self.set = set; self.rows = rows }
    subscript(_ k: String) -> Row? { get { lock.withLock { rows[k] } } set { lock.withLock { rows[k] = newValue; dirty.insert(k) } } }
    var all: [String: Row] { lock.withLock { rows } }

    static func prepare(_ db: Database) async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS storage_files(\"set\" TEXT, path TEXT, size INTEGER, mtime INTEGER, sha TEXT, mode INTEGER, verified INTEGER, kept TEXT, seen INTEGER, changed INTEGER, ino INTEGER, PRIMARY KEY(\"set\", path)) WITHOUT ROWID")
        let have = Set(try await db.run("PRAGMA table_info(storage_files)").compactMap { $0["name"]?.string })
        for c in ["src_changed", "src_ino"] where !have.contains(c) { try await db.run("ALTER TABLE storage_files ADD COLUMN \(c) INTEGER") }
    }
    static func load(_ db: Database, set: String) async throws -> Manifest {
        var r: [String: Row] = [:]
        for x in try await db.run("SELECT * FROM storage_files WHERE \"set\"=?", [.text(set)]) {
            guard let k = x["path"]?.string else { continue }; func n(_ c: String) -> Int64 { x[c]?.int ?? 0 }
            r[k] = Row(size: n("size"), mtime: n("mtime"), sha: x["sha"]?.string ?? "", mode: UInt16(n("mode")), verified: n("verified") == 1, kept: x["kept"]?.string, seen: n("seen"), changed: n("changed"), ino: n("ino"), from: n("src_changed"), fromIno: n("src_ino"))
        }
        return Manifest(set: set, rows: r)
    }
    func save(_ db: Database) async throws {
        let batch = lock.withLock { () -> [(String, Row?)] in defer { dirty = [] }; return dirty.map { ($0, rows[$0]) } }
        guard !batch.isEmpty else { return }; let set = set
        do {
            try await db.transaction { db in
                for (p, r) in batch {
                    if let r { try db.run("INSERT OR REPLACE INTO storage_files (\"set\",path,size,mtime,sha,mode,verified,kept,seen,changed,ino,src_changed,src_ino) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", [.text(set), .text(p), .int(r.size), .int(r.mtime), .text(r.sha), .int(Int64(r.mode)), .int(r.verified ? 1 : 0), r.kept.map { .text($0) } ?? .null, .int(r.seen), .int(r.changed), .int(r.ino), .int(r.from), .int(r.fromIno)]) }
                    else { try db.run("DELETE FROM storage_files WHERE \"set\"=? AND path=?", [.text(set), .text(p)]) }
                }
            }
        } catch { lock.withLock { dirty.formUnion(batch.map(\.0)) }; throw error }
    }
    static func drop(_ db: Database, set: String) async throws { try await db.run("DELETE FROM storage_files WHERE \"set\"=?", [.text(set)]) }
}
