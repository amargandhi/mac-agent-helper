import Foundation
import HelperCore

/// Codex writes its limits into the chat after each turn. HistoryKit keeps the newest while it counts tokens, so they cost no program to read
/// and are often newer than our own check.
///
/// The chat does not say whose limits they are, so two things must agree before they are used: the folder has been signed in to this account since before
/// the chat wrote them, and its long window (a day or more) resets at the same moment as in this account's last official answer. Otherwise they are left out.
/// They are figures only: a chat never says that work may go on, and never clears a failed check.
enum SeenLimits {
    static let source = "codex session"
    struct Seen { var name: String; var at: Date; var set: [String: Any] }
    /// Servers work out the reset afresh each time, so it can differ by a moment.
    static let sameReset: TimeInterval = 120

    /// The account with newer figures, and which windows they are for. nil when there is nothing newer that is surely its own.
    static func add(_ seen: [Seen], to old: AccountRow, now: Date) -> (row: AccountRow, windows: [LimitWindow], at: Date)? {
        guard let read = old.readAt, old.problem == nil, old.damaged == nil else { return nil }
        // Codex's main limit only. Its others are named, and are read by our own check.
        guard let s = seen.filter({ $0.name == "codex" && $0.at > read && $0.at <= now }).sorted(by: { $0.at > $1.at }).first(where: { isTheirs($0, old) }) else { return nil }
        let new = CodexProbe.windows([s.name: s.set]).filter { $0.usedPercent != nil }; var a = old
        // A chat can repeat what it was told some time ago. In one and the same period less is never used, so a lower figure is an old one, and
        // so is one whose reset had passed when it was written. A reset that was really given is seen by our own check.
        guard new.allSatisfy({ w in !w.resetPassed(at: s.at) && !old.windows.contains { o in
            guard o.id == w.id, let a = o.resetsAt, let was = o.usedPercent, let used = w.usedPercent else { return false }
            // A replay from before an early reset can still have an end in the future.
            guard let b = w.resetsAt else { return s.at < a && used < was }
            // Both long windows matched the same official reset, even at opposite ends of its tolerance.
            if (w.durationSeconds ?? 0) >= 86400 { return used < was }
            if b < a - sameReset && was > 0 { return true }
            guard used < was else { return false }
            if abs(a.timeIntervalSince(b)) <= sameReset { return true }
            // A lower short figure needs a new period that could have begun since the previous reading.
            guard let length = w.durationSeconds else { return true }
            return b - length < (o.readAt ?? read) - sameReset || b - length > s.at + sameReset
        } }) else { return nil }
        // One reading has one time. While a chat leaves out a limit, only our own check moves it.
        guard Set(new.map(\.id)).isSuperset(of: old.windows.map(\.id)) else { return nil }
        a.windows = new; a.readAt = s.at; a.paid = paid(s.set, before: old.paid); a.source = source
        return (a, new, s.at)
    }
    /// Most chats say how much credit is left and not whether it may be spent, so they do not take back what Codex itself said about that.
    private static func paid(_ set: [String: Any], before: Bool?) -> Bool? {
        if let said = CodexProbe.paid(set) { return said }
        return (set["credits"] as? [String: Any])?["hasCredits"] as? Bool == nil || before == true ? before : nil
    }
    private static func isTheirs(_ s: Seen, _ a: AccountRow) -> Bool {
        let pairs = CodexProbe.windows([s.name: s.set]).filter { ($0.durationSeconds ?? 0) >= 86400 }.map { w in (w.resetsAt, a.resets[w.id]) }
        return !pairs.isEmpty && pairs.allSatisfy { x, y in if let x, let y { abs(x.timeIntervalSince(y)) <= sameReset } else { false } }
    }
}
