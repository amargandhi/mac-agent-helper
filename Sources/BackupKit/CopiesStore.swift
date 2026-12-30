import Foundation
import CryptoKit
import HelperCore

/// One saved piece. `src` is how far into the original it reaches, so a chat that grew carries on from there. Nil: it stops in the middle of a line.
struct Piece: Codable, Sendable { var part: Part, stored: Int64, src: Int64? = nil, srcHash: String? = nil }

/// One version of one thing. This is what the lists on the drive hold, and `record` in the database.
struct Copy: Codable, Sendable {
    var id: String, mac: String, provider: Provider, kind: HistoryKind, key: String, chat: String, parent: String?, title: String, project: String?
    var name: String                        // where it was, inside the tool's own folder
    var started: Date?, last: Date?, copied: Date, checked: Date?
    var size: Int64, modified: Date, inode: UInt64, rules: Int     // of the original when it was read
    var pieces: [Piece], bytes: Int64, hash: String, left: [String: Int], shrank: Bool, facts: ChatFacts?
    // Nil on old lists. Dates still decide age, never whether it is safe to discard another version.
    var sequence: Int64? = nil, protectedWhole: Bool? = nil
    // A number reserved while the drive was away is provisional until the previous ID agrees with the drive.
    var unordered: Bool? = nil, previous: String? = nil
    static func ambiguous(_ rows: [Copy]) -> Set<String> {
        var seen = [String: [Int64: String]](), unsure = Set<String>()
        for c in rows {
            guard c.unordered != true, let n = c.sequence, n > 0 else { unsure.insert(c.key); continue }
            if let id = seen[c.key, default: [:]].updateValue(c.id, forKey: n), id != c.id { unsure.insert(c.key) }
        }
        guard !unsure.isEmpty else { return [] }
        var first = [String: String](), ambiguous = Set<String>()
        for c in rows where unsure.contains(c.key) {
            if let id = first.updateValue(c.id, forKey: c.key), id != c.id { ambiguous.insert(c.key) }
        }
        return ambiguous
    }
    static func earlier(_ a: Copy, _ b: Copy) -> Bool { (a.sequence ?? 0, a.copied) < (b.sequence ?? 0, b.copied) }
    static func newID() -> String { "v_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased() }
    /// A list lies where others can write. Sizes that cannot be would stop every later sum.
    var isSensible: Bool { let most: Int64 = 1 << 50; return pieces.allSatisfy { CopyFolder.isOurs($0.part.name) && (0...Part.limit).contains($0.part.bytes) && (0...Int64(Part.limit + 65536)).contains($0.stored) && (0...most).contains($0.src ?? 0) } && (0...most).contains(bytes) && (0...most).contains(size) }
    static func hash(_ p: [Piece]) -> String { digest(Data(p.map { "\($0.part.hash):\($0.part.bytes)" }.joined(separator: ",").utf8)) }
}
/// Times keep their fractions here, because they are compared with a file's own.
enum CopyCode {
    static var write: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }
    static var read: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}
struct CopyList: Codable, Sendable { var v = 1; var mac: String, at: Date, copies: [Copy], removed: [String]
    func file() throws -> (String, Data) {
        let d = try CopyCode.write.encode(self)
        return (String(format: "%015lld-", Int64(at.timeIntervalSince1970 * 1000)) + digest(d) + ".json", d)
    }
}

/// The list of copies in the database.
struct CopyLedger: Sendable {
    let db: Database
    private static func text(_ s: String?) -> Database.Value { s.map { .text($0) } ?? .null }
    private static func time(_ d: Date?) -> Database.Value { d.map { .real($0.timeIntervalSince1970) } ?? .null }

    // Reserve before publishing the list. A stopped run can leave a gap. A rebuilt ledger takes over the largest number it sees.
    private static let counter = "copies.sequence"
    func numbered(_ batch: [Copy]) async throws -> [Copy] {
        let count = Int64(batch.count)
        let start = try await db.atomically { d in
            let n = try Self.last(d)
            guard n <= Int64.max - count else { throw ArchiveError.corrupt }
            try d.set(Self.counter, String(n + count)); return n
        }
        return batch.enumerated().map { i, c in var x = c; x.sequence = start + Int64(i) + 1; return x }
    }
    private static func last(_ d: isolated Database) throws -> Int64 {
        guard let v = try d.get(counter) else { return 0 }
        guard let n = Int64(v), n >= 0 else { throw ArchiveError.corrupt }; return n
    }

    func advance(to high: Int64) async throws {
        guard high > (try await db.reading { try Self.last($0) }) else { return }
        try await db.transaction { d in if try Self.last(d) < high { try d.set(Self.counter, String(high)) } }
    }

    func add(_ copies: [Copy], place: String, waiting: Bool, parts waitingParts: Set<String> = [], list: String?, mac: String, looked: Date, recovering: Bool = false, releases: [String: String] = [:]) async throws {
        let rows = try copies.map { ($0, String(decoding: try CopyCode.write.encode($0), as: UTF8.self)) }, now = looked.timeIntervalSince1970
        let high = copies.compactMap(\.sequence).max()
        let keys = recovering ? Set(copies.filter { $0.kind.isChat }.map(\.key)) : []
        try await db.transaction { d in
            if let high, try Self.last(d) < high { try d.set(Self.counter, String(high)) }
            for (c, json) in rows {
                try d.run("INSERT OR REPLACE INTO copies_version VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,?)", [.text(c.id), .text(place), .text(c.mac), .text(c.provider.rawValue), .text(c.kind.rawValue), .text(c.key), .text(c.chat), .text(c.title), Self.text(c.project), Self.time(c.started), Self.time(c.last), .real(c.copied.timeIntervalSince1970), Self.time(c.checked), .int(waiting ? 1 : 0), .int(c.bytes), .text(json)])
                if c.protectedWhole == true { try d.run("INSERT OR IGNORE INTO copies_short VALUES(?,?)", [.text(c.key), .text(c.id)]) }
                for p in c.pieces { let here = waitingParts.contains(p.part.name)
                    try d.run("INSERT INTO copies_part VALUES(?,?,?,?,?,?,0) ON CONFLICT(place,name) DO UPDATE SET waiting=excluded.waiting,bad=0", [.text(place), .text(p.part.name), .text(c.mac), .int(p.stored), .int(here ? 1 : 0), .real(now)]) }
            }
            // A predecessor may arrive after its shortened successor. Rebuild the guard in this commit.
            for key in keys {
                let versions = try d.run("""
                    SELECT id,json_extract(record,'$.shrank') AS shrank FROM copies_version
                    WHERE place=? AND mac=? AND key=? ORDER BY json_extract(record,'$.sequence'),copied,rowid
                    """, [.text(place), .text(mac), .text(key)])
                for (a, b) in zip(versions, versions.dropFirst()) where b["shrank"]?.int == 1 {
                    guard let id = a["id"]?.string else { throw ArchiveError.corrupt }
                    try d.run("INSERT OR IGNORE INTO copies_short VALUES(?,?)", [.text(key), .text(id)])
                    // Another place or an incomplete earlier recovery may already hold a different guard.
                    try d.run("""
                        UPDATE copies_version SET record=json_set(record,'$.protectedWhole',json('true'))
                        WHERE place=? AND id=? AND EXISTS(SELECT 1 FROM copies_short WHERE key=? AND version<>?)
                        """, [.text(place), .text(id), .text(key), .text(id)])
                }
            }
            for c in copies where !waiting && c.checked != nil && c.unordered != true {
                guard let id = releases[c.id] else { continue }
                try d.run("UPDATE copies_version SET record=json_remove(record,'$.protectedWhole') WHERE key=? AND id=? AND json_extract(record,'$.protectedWhole')=1", [.text(c.key), .text(id)])
                try d.run("DELETE FROM copies_short WHERE key=? AND version=?", [.text(c.key), .text(id)])
            }
            if let list { try d.run("INSERT OR IGNORE INTO copies_list VALUES(?,?,?)", [.text(place), .text(mac), .text(list)]) }
        }
    }
    static func copy(_ r: [String: Database.Value]) throws -> Copy { guard let j = r["record"]?.string else { throw ArchiveError.corrupt }; return try CopyCode.read.decode(Copy.self, from: Data(j.utf8)) }
    /// The newest sound version of everything this Mac saved for a place, by key.
    func latest(place: String, mac: String) async throws -> [String: Copy] {
        try await db.run("SELECT record FROM copies_version WHERE place=? AND mac=? AND damaged=0 ORDER BY rowid", [.text(place), .text(mac)]).reduce(into: [String: Copy]()) { out, row in
            let c = try Self.copy(row)
            if let last = out[c.key], Copy.earlier(c, last) { return }
            out[c.key] = c
        }
    }
    func all(place: String, mac: String, waiting: Bool? = nil) async throws -> [Copy] {
        try await db.run("SELECT record FROM copies_version WHERE place=? AND mac=?\(waiting.map { " AND waiting=\($0 ? 1 : 0)" } ?? "") ORDER BY rowid", [.text(place), .text(mac)]).map(Self.copy).sorted(by: Copy.earlier)
    }
    func ids(place: String, mac: String, waiting: Bool? = nil) async throws -> Set<String> { Set(try await db.run("SELECT id FROM copies_version WHERE place=? AND mac=?\(waiting.map { " AND waiting=\($0 ? 1 : 0)" } ?? "")", [.text(place), .text(mac)]).compactMap { $0["id"]?.string }) }
    func lists(place: String, mac: String) async throws -> Set<String> { Set(try await db.run("SELECT name FROM copies_list WHERE place=? AND mac=?", [.text(place), .text(mac)]).compactMap { $0["name"]?.string }) }
    func listed(_ name: String, place: String, mac: String) async throws { try await db.run("INSERT OR IGNORE INTO copies_list VALUES(?,?,?)", [.text(place), .text(mac), .text(name)]) }
    /// Takes versions off the list, and gives back the pieces nothing else uses. `first` is asked inside the same step, and false leaves everything as it is.
    /// `gives`: a piece that a cleared version still needs, and that no version here uses any more, belongs to that clear from then on.
    func remove(_ ids: Set<String>, place: String, mac: String, gives: [String: String] = [:], if first: @Sendable (isolated Database) throws -> Bool = { _ in true }) async throws -> [Part]? {
        guard !ids.isEmpty else { return [] }
        let rows = try await all(place: place, mac: mac), kept = Set(rows.filter { !ids.contains($0.id) }.flatMap(\.pieces).map(\.part.name)), parts = rows.filter { ids.contains($0.id) }.flatMap(\.pieces).map(\.part).reduce(into: [String: Part]()) { if !kept.contains($1.name) { $0[$1.name] = $1 } }, names = Array(parts.keys)
        let given = try parts.values.compactMap { p in try gives[p.name].map { ($0, p, String(decoding: try JSONEncoder().encode(p), as: UTF8.self)) } }
        nonisolated(unsafe) var went = false
        try await db.transaction { d in
            guard try first(d) else { return }; went = true
            for (clear, p, json) in given { try d.run("INSERT OR IGNORE INTO kept_item VALUES(?,'light','part',?,?,?,?,?,0)", [.text(clear), .text(p.name), .text(p.name), .int(Int64(p.bytes)), .text(p.hash), .text(json)]) }
            for i in ids { try d.run("DELETE FROM copies_version WHERE place=? AND mac=? AND id=?", [.text(place), .text(mac), .text(i)]); try d.run("DELETE FROM copies_short WHERE version=? AND NOT EXISTS(SELECT 1 FROM copies_version WHERE id=?)", [.text(i), .text(i)]); try d.run("DELETE FROM copies_seen WHERE version=? AND NOT EXISTS(SELECT 1 FROM copies_version WHERE id=?)", [.text(i), .text(i)]) }
            for n in names { try d.run("DELETE FROM copies_part WHERE place=? AND name=?", [.text(place), .text(n)]) }
            for (t, c) in [("text", "key"), ("indexed", "version"), ("cut", "version")] { try d.run("DELETE FROM copies_\(t) WHERE \(c) NOT IN (SELECT id FROM copies_version)") }
        }
        return went ? Array(parts.values) : nil
    }
    func policy() async throws -> HistoryPolicy {
        nonisolated(unsafe) var p: HistoryPolicy?; try await db.transaction { d in p = try HistoryPolicy.read(d) }; guard let p else { throw ArchiveError.unavailable }; return p
    }
    /// What waits here belongs to this Mac, whatever its folder on the drive is called by now.
    func rename(waiting place: String, to mac: String) async throws {
        let rows = try await db.run("SELECT record FROM copies_version WHERE place=? AND waiting=1 AND mac<>?", [.text(place), .text(mac)]).map { r in var c = try Self.copy(r); c.mac = mac; return (c.id, String(decoding: try CopyCode.write.encode(c), as: UTF8.self)) }
        guard !rows.isEmpty else { return }
        try await db.transaction { d in
            for (i, j) in rows { try d.run("UPDATE copies_version SET mac=?,record=? WHERE place=? AND id=?", [.text(mac), .text(j), .text(place), .text(i)]) }
            try d.run("UPDATE copies_part SET mac=? WHERE place=? AND waiting=1", [.text(mac), .text(place)])
        }
    }
    /// Waiting copies whose own files here cannot be read. They stay, and are copied again from the original while it is there.
    func spoil(_ ids: Set<String>, place: String) async throws {
        guard !ids.isEmpty else { return }
        try await db.transaction { d in
            for i in ids { try d.run("UPDATE copies_version SET damaged=1 WHERE place=? AND id=?", [.text(place), .text(i)]); try d.run("DELETE FROM copies_seen WHERE version=?", [.text(i)]) }
            try d.run("DELETE FROM copies_seen WHERE path LIKE '%#pictures' OR path LIKE '%#plans'")
        }
    }
    /// After a repair the list here can be a day old. Then a place counts again only when its own lists were read since. Nil: nothing was repaired.
    private func repaired() async throws -> String? { try await db.get(DatabaseCare.copiesUnsure).flatMap { $0.isEmpty ? nil : $0 } }
    private static func sure(_ place: String) -> String { "copies.sure.\(place)" }
    func isUnsure(_ place: String) async throws -> Bool { guard let r = try await repaired() else { return false }; return try await db.get(Self.sure(place)) != r }
    func isSure(_ place: String) async throws { if let r = try await repaired(), try await db.get(Self.sure(place)) != r { try await db.set(Self.sure(place), r) } }
    func shorts() async throws -> [String: String] { try await db.run("SELECT key,version FROM copies_short").reduce(into: [:]) { if let k = $1["key"]?.string { $0[k] = $1["version"]?.string } } }
    /// The first one stays: that is the whole chat.
    /// One that got longer and shorter again has a second version with words nothing else has: that one is held by its own record.
    func short(_ key: String, keep version: String) async throws {
        try await db.transaction { d in
            try d.run("INSERT OR IGNORE INTO copies_short VALUES(?,?)", [.text(key), .text(version)])
            try d.run("""
                UPDATE copies_version SET record=json_set(record,'$.protectedWhole',json('true'))
                WHERE key=? AND id=? AND NOT EXISTS(SELECT 1 FROM copies_short WHERE key=? AND version=?)
                """, [.text(key), .text(version), .text(key), .text(version)])
        }
    }
    /// Pieces that are missing or no longer match. Every version made of them is marked, and copied again from the original while it is there.
    func bad(_ names: Set<String>, place: String, mac: String) async throws {
        guard !names.isEmpty else { return }
        let ids = try await all(place: place, mac: mac).filter { $0.pieces.contains { names.contains($0.part.name) } }.map(\.id)
        try await db.transaction { d in
            for n in names { try d.run("UPDATE copies_part SET bad=1 WHERE place=? AND name=?", [.text(place), .text(n)]) }
            for i in ids { try d.run("UPDATE copies_version SET damaged=1 WHERE place=? AND id=?", [.text(place), .text(i)]); try d.run("DELETE FROM copies_seen WHERE version=?", [.text(i)]) }
            try d.run("DELETE FROM copies_seen WHERE path LIKE '%#pictures' OR path LIKE '%#plans'")       // several things from one chat: look through it again
        }
    }
    func forgetSeen() async throws { try await db.run("DELETE FROM copies_seen") }
    func number(_ sql: String, _ a: [Database.Value] = []) async throws -> Int { Int(try await db.run(sql, a).first?["n"]?.double ?? 0) }

    struct Seen: Sendable { var stamp: Stamp, rules: Int, version: String?, left: String?, key: String, kind: HistoryKind, provider: Provider, resume: Resume? = nil }
    func seen() async throws -> [String: Seen] {
        try await db.run("SELECT * FROM copies_seen").reduce(into: [:]) { o, r in
            guard let p = r["path"]?.string, let s = r["stamp"]?.string.flatMap({ try? JSONDecoder().decode(Stamp.self, from: Data($0.utf8)) }), let k = r["kind"]?.string.flatMap(HistoryKind.init), let v = r["provider"]?.string.flatMap(Provider.init) else { return }
            o[p] = Seen(stamp: s, rules: Int(r["rules"]?.int ?? 0), version: r["version"]?.string, left: r["left"]?.string, key: r["key"]?.string ?? "", kind: k, provider: v)
        }
    }
    func saw(_ rows: [(String, Seen)]) async throws {
        let all = try rows.map { ($0.0, $0.1, String(decoding: try JSONEncoder().encode($0.1.stamp), as: UTF8.self)) }
        try await db.transaction { d in for (p, s, j) in all {
            try d.run("INSERT OR REPLACE INTO copies_seen VALUES(?,?,?,?,?,?,?,?)", [.text(p), .text(s.provider.rawValue), .text(s.kind.rawValue), .text(s.key), .text(j), .int(Int64(s.rules)), Self.text(s.version), Self.text(s.left)])
            if let r = s.resume, let j = try? JSONEncoder().encode(r) { try d.run("INSERT OR REPLACE INTO copies_resume VALUES(?,?)", [.text(p), .text(String(decoding: j, as: UTF8.self))]) } else { try d.run("DELETE FROM copies_resume WHERE path=?", [.text(p)]) }
        } }
    }
    func resumes() async throws -> [String: Resume] {
        try await db.run("SELECT path,resume FROM copies_resume").reduce(into: [:]) { o, r in if let p = r["path"]?.string, let j = r["resume"]?.string { o[p] = try? JSONDecoder().decode(Resume.self, from: Data(j.utf8)) } }
    }
}
