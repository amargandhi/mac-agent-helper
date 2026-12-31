import Foundation
import HelperCore

/// What two helpers say to each other while one carries for the other. Each question and each answer is one JSON text under `d`, because the
/// times in it keep their fractions. Every question may be asked twice: nothing is done a second time.
enum CarryTalk {
    /// Bytes of files in one question. As text it is a third more, and a request holds 1 MB.
    static let most = 480_000
    enum Step: String { case hello, ask, put, land, file, list }

    /// `writer` and `names`: whose folder it is, as `CopyDrive.claim` needs them. `list`: the newest list this Mac knows on its own place, which shows whether the two places are one.
    struct Hello: Codable, Sendable { var v = 1; var writer: String, names: [String], level: HistoryLevel, drive: String? = nil, path: String? = nil, list: String? = nil, held: [String] }
    struct Welcome: Codable, Sendable {
        var ready: Bool, why: String? = nil, here = false, title: String? = nil, isSame = false, mac: String? = nil        // mac: the folder it goes to. nil while the drive is away
        var placed: [String] = [], list: String? = nil, held: [String] = []                                 // of the versions that were asked about
        /// The providers the Mac that takes them can read. A helper of 1.0.1 or older says none, and reads only the first three: one newer provider
        /// in a batch would make it refuse the whole batch.
        var providers: [String]? = nil
        func reads(_ p: Provider) -> Bool { Provider.first.contains(p) || providers?.contains(p.rawValue) == true }
    }
    /// A file on its way. `sum`: of all of it.
    struct Item: Codable, Sendable { var name: String, bytes: Int64, sum: String }
    /// How much of it is there already, and the fingerprint of that much. `done`: all of it, compared.
    struct Has: Codable, Sendable, Equatable { var name: String, at: Int64, sum: String = "", done = false, why: String? = nil }
    struct Piece: Codable, Sendable { var item: Item, at: Int64, data: Data, fresh = false }        // fresh: begin again
    struct Landed: Codable, Sendable { var placed: [String] = [], held: [String] = [], lacking: [String] = [], list: String? = nil, mac: String? = nil, why: String? = nil }
    /// One readable file. `from`: what is already on the drive, as the Mac that sends has it written down.
    struct File: Codable, Sendable { var path: String, item: Item, was: SavedOriginal? = nil, from: Int64, modified: Double, sum: String, bytes: Int64 }
    struct Fits: Codable, Sendable { var fits: [Bool], why: String? = nil }
    struct Put: Codable, Sendable { var path: String, ok: Bool, aside: String? = nil, asideBytes: Int64 = 0, why: String? = nil }

    static func pack<T: Encodable>(_ v: T) throws -> String { String(decoding: try CopyCode.write.encode(v), as: UTF8.self) }
    static func unpack<T: Decodable>(_ t: T.Type, _ v: JSONValue?) throws -> T {
        guard let s = v?["d"]?.string else { throw Failure(.usage, "That was not part of carrying saved chats. Nothing was done.") }
        do { return try CopyCode.read.decode(t, from: Data(s.utf8)) } catch { throw Failure(.usage, "That was not part of carrying saved chats. Nothing was done.") }
    }
    static func answer<T: Encodable>(_ v: T) throws -> JSONValue { .object(["d": .string(try pack(v))]) }
    /// A name for a readable file on its way. The same file goes on under it after a break, also when it has grown since.
    static func name(_ level: HistoryLevel, _ path: String, from: Int64) -> String { "f-" + digest(Data("\(level.rawValue)\n\(path)\n\(from)".utf8)).prefix(40) }
    static func isName(_ n: String) -> Bool { CopyFolder.isOurs(n) || n.hasPrefix("f-") && n.count == 42 && n.dropFirst(2).allSatisfy { $0.isHexDigit } }
    /// The same folder of the same drive. One network drive can hang under another folder on every Mac, so there only the way inside it counts.
    static func isOne(_ r: StorageRoot, drive: String?, path: String?, mount: String?) -> Bool {
        guard let id = r.driveID?.lowercased(), let path, id == drive?.lowercased() else { return false }; if r.path == path { return true }
        guard id.hasPrefix("net:"), let mount, r.path.hasPrefix(mount + "/"), let share = id.split(separator: "/").last.map(String.init) else { return false }; let inside = r.path.dropFirst(mount.count + 1).split(separator: "/"), theirs = path.split(separator: "/")
        guard let at = theirs.firstIndex(where: { let n = $0.lowercased(); return n == share || n.hasPrefix(share + "-") && Int(n.dropFirst(share.count + 1)) != nil }) else { return false }; return Array(theirs[(at + 1)...]) == inside
    }
    /// The fingerprint of the first `n` bytes of a file.
    static func sum(_ u: URL, _ n: Int64? = nil, fresh: Bool = false) throws -> (sum: String, bytes: Int64) {
        let h = try openReader(u); defer { try? h.close() }; if fresh { forget(h.fileDescriptor) }; var r = RunningHash(), at: Int64 = 0
        while n.map({ at < $0 }) ?? true, let d = try autoreleasepool(invoking: { try h.read(upToCount: n.map { Int(min(1 << 20, $0 - at)) } ?? 1 << 20) }), !d.isEmpty { r.add(d); at += Int64(d.count) }
        return (r.text, at)
    }
}
