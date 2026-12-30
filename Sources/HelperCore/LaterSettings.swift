import CryptoKit
import Foundation

/// What config.json holds that the version installed on 26 December 2026 (dffaa77) does not know. That version reads the file, and writes it
/// back without these. So they are also kept beside it, and a Mac that went back a version and returned has lost nothing.
struct LaterSettings: Codable {
    /// Of config.json, as it was saved with this and as it was before. Either means that no older version has written it since.
    var files: [String]
    var top: [String: JSONValue] = [:], proxy: [String: JSONValue] = [:], peers: [String: Peer] = [:]
    struct Peer: Codable { var hosts: JSONValue, more: [String: JSONValue] }

    private static let known: Set = ["macID", "macTitle", "peers", "accountNames", "driveLabels", "defaultKeepFreeGB", "roots", "storeRoots", "extraClaudeConfigDirs", "libraryRootID", "syncEnabled", "syncMinutes", "backupEnabled", "backupHours",
                                    "awakeMode", "awakeUntil", "proxy", "usageMinutes", "notify", "setupDone"]
    private static let knownProxy: Set = ["kind", "title", "endpoint", "secretFile", "domains", "blockIfDown", "enabled", "localPort"], knownPeer: Set = ["id", "title", "hosts", "syncChats"]
    private static func beside(_ u: URL) -> URL { u.deletingPathExtension().appendingPathExtension("later.json") }
    private static func mark(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
    private static func object(_ v: JSONValue?) -> [String: JSONValue] { if case .object(let o)? = v { o } else { [:] } }
    private static func list(_ v: JSONValue?) -> [JSONValue] { if case .array(let a)? = v { a } else { [] } }

    private init(_ d: Data, over old: Data?) throws {
        files = [d, old].compactMap { $0.map(Self.mark) }; let o = Self.object(try Wire.decoder().decode(JSONValue.self, from: d))
        top = o.filter { !Self.known.contains($0.key) }; proxy = Self.object(o["proxy"]).filter { !Self.knownProxy.contains($0.key) }
        for p in Self.list(o["peers"]) { let more = Self.object(p).filter { !Self.knownPeer.contains($0.key) }; if let id = p["id"]?.string, !more.isEmpty { peers[id] = Peer(hosts: p["hosts"] ?? .null, more: more) } }
    }
    /// Beside it first. When the file itself then cannot be saved, this still says which one it was.
    /// A file that something else changed keeps what it has, here too.
    static func save(_ d: Data, to u: URL, over old: Data?) throws -> Data {
        if let old, (try? Data(contentsOf: u)) != old { throw WholeFile.Changed() }
        try WholeFile.save(Wire.encoder().encode(Self(d, over: old)), to: beside(u)); try WholeFile.save(d, to: u, replacing: old); return d
    }
    /// The file with what an older version left out. Nil when there is nothing to put back. What that version did save is kept.
    static func putBack(in d: Data, of u: URL) -> Data? {
        guard let s = try? Data(contentsOf: beside(u)), let l = try? Wire.decoder().decode(Self.self, from: s), !l.files.contains(mark(d)), let v = try? Wire.decoder().decode(JSONValue.self, from: d) else { return nil }
        var o = object(v).merging(l.top) { a, _ in a }; if o["proxy"] != nil { o["proxy"] = .object(object(o["proxy"]).merging(l.proxy) { a, _ in a }) }
        // A Mac that is reached another way now may be another Mac.
        if o["peers"] != nil { o["peers"] = .array(list(o["peers"]).map { p in guard let id = p["id"]?.string, let x = l.peers[id], x.hosts == p["hosts"] else { return p }; return .object(object(p).merging(x.more) { a, _ in a }) }) }
        return try? Wire.encoder().encode(JSONValue.object(o))
    }
}
