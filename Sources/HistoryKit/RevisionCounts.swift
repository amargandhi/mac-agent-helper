import HelperCore

/// One set per rise, however many columns changed. Zero is a rise outside the named columns.
struct RevisionCounts: Sendable, Equatable {
    private static let columns = ["new", "at", "model", "project", "chat", "run", "fast", "tokens", "seen", "bits", "ran"]
    private static let key = "usage_rev_causes"
    private var counts: [Int: Int] = [:]

    mutating func otherRise() { counts[0, default: 0] += 1 }
    mutating func rise(_ was: SavedRequest?, _ new: SavedRequest, changed: Bool) {
        guard let was else { counts[1, default: 0] += 1; return }
        // Unchanged figures: our first copy of a peer's request, or we now know it ran here.
        if !changed { counts[1 << 10, default: 0] += 1; return }
        var mask = 0
        if was.at != new.at { mask |= 1 << 1 }
        if was.model != new.model { mask |= 1 << 2 }
        if was.project != new.project { mask |= 1 << 3 }
        if was.chat != new.chat { mask |= 1 << 4 }
        if was.run != new.run { mask |= 1 << 5 }
        if was.fast != new.fast { mask |= 1 << 6 }
        if was.tokens != new.tokens { mask |= 1 << 7 }
        if was.seen != new.seen { mask |= 1 << 8 }
        if was.bits != new.bits { mask |= 1 << 9 }
        counts[mask, default: 0] += 1
    }

    var other: Int { counts[0] ?? 0 }
    var total: Int { counts.values.reduce(0, +) }
    private static func names(_ mask: Int) -> [String] {
        columns.indices.compactMap { mask & (1 << $0) == 0 ? nil : columns[$0] }
    }
    var sets: [String: Int] {
        var out: [String: Int] = [:]
        for (mask, n) in counts where mask != 0 { out[Self.names(mask).joined(separator: "+")] = n }
        return out
    }
    var byColumn: [String: Int] {
        var out: [String: Int] = [:]
        for (mask, n) in counts { for name in Self.names(mask) { out[name, default: 0] += n } }
        return out
    }

    static func saved(_ db: isolated Database) throws -> RevisionCounts {
        guard let text = try db.get(key) else { return Self() }
        var result = Self(), left = Int.max / 2       // Leave room for pending rises even if the row is damaged.
        for entry in text.split(separator: ",", omittingEmptySubsequences: false) {
            let pair = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard pair.count == 2, let n = Int(pair[1]), n > 0, n <= left else { return Self() }
            var mask = 0
            if pair[0] != "other" {
                for name in pair[0].split(separator: "+", omittingEmptySubsequences: false) {
                    guard let i = columns.firstIndex(of: String(name)), mask & (1 << i) == 0 else { return Self() }
                    mask |= 1 << i
                }
                // A new request and an unchanged one each stand alone.
                if mask & (1 | 1 << 10) != 0, mask.nonzeroBitCount != 1 { return Self() }
            }
            guard result.counts[mask] == nil else { return Self() }
            result.counts[mask] = n; left -= n
        }
        return result
    }

    func includingSaved(_ db: isolated Database) throws -> Self {
        var all = try Self.saved(db); all.counts.merge(counts, uniquingKeysWith: +); return all
    }
    mutating func save(_ db: isolated Database) throws {
        guard !counts.isEmpty else { return }
        let all = try includingSaved(db)
        var rows = all.sets.map { "\($0.key):\($0.value)" }.sorted()
        if all.other > 0 { rows.append("other:\(all.other)") }
        try db.set(Self.key, rows.joined(separator: ",")); counts = [:]
    }
}
