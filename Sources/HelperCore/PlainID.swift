import Foundation

extension Text {
    /// An ID as the tools and this app make them, or nil. A chat file, a list on a shared drive and an older version on another Mac can hold any
    /// text where an ID belongs, and an ID is said without quotes. Letters, digits, `-`, `_`, `.` and `:` only, 128 at most, and no more than
    /// three parts that are words rather than digits: real ones are `019a…`, `agent-a01…`, `rollout-2026-12-27T10-15-30-019a…`, `v_0a1…`.
    /// `slash`: also `/`, for an ID of two parts such as `mini/019a…` or `claude/0a1b…`. Never at the start, so it is no path.
    public static func plainID(_ s: String?, slash: Bool = false) -> String? {
        guard let s, (1...128).contains(s.utf8.count) else { return nil }
        func isLetter(_ c: UInt8) -> Bool { (97...122).contains(c | 32) }; func isDigit(_ c: UInt8) -> Bool { (48...57).contains(c) }
        guard s.utf8.allSatisfy({ isLetter($0) || isDigit($0) || "-_.:".utf8.contains($0) || slash && $0 == 47 }), let first = s.utf8.first, isLetter(first) || isDigit(first), !s.contains("//"), !s.contains("..") else { return nil }
        // "27T10" is the day and hour in the name of a Codex chat.
        let words = s.utf8.split { !isLetter($0) && !isDigit($0) }.filter { part in part.contains { isLetter($0) && !(97...102).contains($0 | 32) } && !(part.count == 5 && part.first.map(isDigit) == true) }
        return words.count <= 3 ? s : nil
    }
}
