import Foundation

/// What was counted of each chat: its size and date then, and of a packed one what it was packed from. By a number made of its path, because
/// 14,000 paths held several times as much as all the rest of it. Only the chats of the last two days are kept by name too, for `recent`.
struct CountedChats: Sendable {
    struct One: Sendable { let size: Int64, modified: Double, packed: Int }
    private var all: [Int: One] = [:], names: [String: Double] = [:], since: Double
    init(now: Double = Date().timeIntervalSince1970, room: Int = 0) { since = now - 2 * 86400; all.reserveCapacity(room) }

    func has(_ path: String) -> Bool { all[ChatPath.number(path)] != nil }
    mutating func set(_ path: String, size: Int64, modified: Double, stamp: String?) {
        all[ChatPath.number(path)] = One(size: size, modified: modified, packed: ChatPath.packed(stamp)); if modified > since { names[path] = modified } else { names[path] = nil }
    }
    mutating func forget(_ path: String) { all[ChatPath.number(path)] = nil; names[path] = nil }

    /// Drives round times differently, so a hair's difference is not a change.
    private func isSame(_ path: Int, _ size: Int64, _ modified: Double, isPacked: Bool, _ packed: Int) -> Bool {
        guard let k = all[path] else { return false }; return k.size == size && !(isPacked && (packed == 0 || k.packed != packed)) && abs(k.modified - modified) < 0.001
    }
    func isNew(_ c: ChatSeen) -> Bool { !isSame(c.path, c.size, c.modified, isPacked: c.packed != 0, c.packed) }
    func isNew(_ f: TranscriptFile) -> Bool { !isSame(ChatPath.number(f.url.path), f.size, f.modified, isPacked: f.compressed, ChatPath.packed(f.packedID)) }

    /// The chats written to since then, or nil when that is longer ago than names are kept. Asked again and again with a later time, so older names go.
    mutating func recent(since t: Double) -> [String]? {
        guard t >= since else { return nil }
        if t - since > 2 * 86400 { since = t - 86400; names = names.filter { $0.value > since } }
        return names.filter { $0.value > t }.map(\.key)
    }
    /// Those written to since then, as far as names are kept.
    func names(since t: Double) -> [String] { names.filter { $0.value > t }.map(\.key) }
    /// For measuring.
    var size: Int { all.capacity * 4 / 3 * (MemoryLayout<One>.stride + 9) + names.keys.reduce(0) { $0 + 48 + $1.utf8.count } }
}
