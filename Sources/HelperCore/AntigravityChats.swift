import Foundation
import SQLite3

/// Where Antigravity keeps what it knows about a chat, and the folder the chat was started in.
public enum AntigravityChats {
    /// `…/brain/CHAT/.system_generated/logs/transcript.jsonl` belongs to `…/conversations/CHAT.db`.
    public static func database(of transcript: String) -> String? {
        let p = transcript.components(separatedBy: "/"); guard let i = p.lastIndex(of: ".system_generated"), i > 2, p[i - 2] == "brain", Text.plainID(p[i - 1]) == p[i - 1] else { return nil }
        return (p[..<(i - 2)] + ["conversations", p[i - 1] + ".db"]).joined(separator: "/")
    }
    /// Opens such a database to read it. Antigravity takes the two files beside it away when a chat is closed, and SQLite cannot make them for a reader:
    /// then it is opened as one that does not change. Whoever keeps what it reads looks whether it did.
    public static func open(_ path: String) -> OpaquePointer? {
        var p: OpaquePointer?, s = stat(), isQuiet = lstat(path + "-wal", &s) != 0; let plain = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#%;"))
        if s.st_size == 0 { isQuiet = true }        // nothing is waiting in it
        let sql = isQuiet ? path.addingPercentEncoding(withAllowedCharacters: plain).map { "file://" + $0 + "?immutable=1" } ?? path : path
        guard sqlite3_open_v2(sql, &p, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { sqlite3_close(p); return nil }
        sqlite3_busy_timeout(p, 300); sqlite3_exec(p, "PRAGMA trusted_schema=OFF", nil, nil, nil); return p
    }
    /// The first folder is the one it was started in; others were added to it.
    public static func folder(in about: ProtoBytes) -> String? {
        var out: String?
        about.each { f, _, v in if f == 1, out == nil { v?.each { g, _, w in if g == 1, out == nil, let u = w?.text(4096), u.hasPrefix("file:///") { out = URL(string: u)?.path ?? String(u.dropFirst(7)) } } } }
        return out
    }
    /// The same for a transcript. Reads one small row and nothing of the chat.
    public static func folder(of transcript: String) -> String? {
        var s: OpaquePointer?; guard let path = database(of: transcript), let p = open(path) else { return nil }
        defer { sqlite3_finalize(s); sqlite3_close(p) }
        guard sqlite3_prepare_v2(p, "SELECT data FROM trajectory_metadata_blob LIMIT 1", -1, &s, nil) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW, let b = sqlite3_column_blob(s, 0) else { return nil }
        return folder(in: ProtoBytes(b.assumingMemoryBound(to: UInt8.self), Int(sqlite3_column_bytes(s, 0))))
    }
}

/// Protocol buffer fields, read in place. Damage ends the reading; nothing outside the bytes is ever touched.
public struct ProtoBytes {
    private let p: UnsafePointer<UInt8>, n: Int
    public init(_ p: UnsafePointer<UInt8>, _ n: Int) { self.p = p; self.n = n }
    private func number(_ i: inout Int) -> UInt64? {
        var v: UInt64 = 0, shift: UInt64 = 0
        while i < n, shift < 64 { let b = p[i]; i += 1; v |= UInt64(b & 127) << shift; if b < 128 { return v }; shift += 7 }
        return nil
    }
    /// Field, its number, and its bytes when it has some.
    public func each(_ f: (Int, UInt64, ProtoBytes?) -> Void) {
        var i = 0
        while i < n {
            guard let tag = number(&i), tag >> 3 > 0 else { return }; let field = Int(clamping: tag >> 3)
            switch tag & 7 {
            case 0: guard let v = number(&i) else { return }; f(field, v, nil)
            case 1: guard n - i >= 8 else { return }; i += 8
            case 2: guard let len = number(&i), len <= UInt64(n - i) else { return }; f(field, 0, ProtoBytes(p + i, Int(len))); i += Int(len)
            case 5: guard n - i >= 4 else { return }; i += 4
            default: return
            }
        }
    }
    public func numbers(most: Int) -> [Int] { var i = 0, out: [Int] = []; while i < n, out.count < most, let v = number(&i) { out.append(Int(clamping: v)) }; return out }
    public func text(_ most: Int) -> String? { n > 0 && n <= most ? String(validating: UnsafeBufferPointer(start: p, count: n), as: UTF8.self) : nil }
}
