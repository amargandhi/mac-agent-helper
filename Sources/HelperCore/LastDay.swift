import Foundation

/// What is kept for a time and then deleted for good goes only when it was seen in its last day, a whole day before. So a clock that jumps ahead deletes nothing at once.
public enum LastDay {
    static let day = 86400.0
    /// Those that may go now. `seen`: when each of them was first seen in its last day.
    static func due(_ until: [String: Date], now: Date, seen: inout [String: Double]) -> Set<String> {
        let t = now.timeIntervalSince1970; seen = until.reduce(into: [:]) { o, x in if t >= x.value.timeIntervalSince1970 - day { o[x.key] = min(seen[x.key] ?? t, t) } }
        return Set(until.compactMap { $0.value <= now && t - (seen[$0.key] ?? t) >= day ? $0.key : nil })
    }
}
extension Database {
    /// `key`: where it is noted since when they are seen.
    public func due(_ key: String, _ until: [String: Date], now: Date) throws -> Set<String> {
        let text = try get(key), old = text.flatMap { try? JSONDecoder().decode([String: Double].self, from: Data($0.utf8)) } ?? [:]; var seen = old; let due = LastDay.due(until, now: now, seen: &seen)
        if seen != old { try set(key, String(decoding: try JSONEncoder().encode(seen), as: UTF8.self)) }; return due
    }
}
