import Foundation

enum When {
    /// "14:05", "Fri 08:00" or "3 Jan".
    static func at(_ d: Date) -> String { PanelWords.when(d, now: Date()) }
    /// The same for the middle of a sentence: "today at 14:00", "tomorrow at 00:00", "Monday at 00:00".
    static func inWords(_ d: Date, now: Date = Date()) -> String {
        let c = Calendar.current, t = Figures.clock(d); if c.isDate(d, inSameDayAs: now) { return say("Time.today", t) }
        let days = c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: d)).day ?? 99
        return days == 1 ? say("Time.tomorrow", t) : (2...6).contains(days) ? say("Time.weekday", d.formatted(Figures.date.weekday(.wide)), t) : at(d)
    }
    static func ago(_ d: Date) -> String { PanelWords.age(max(0, Date().timeIntervalSince(d))) }
}
enum ShortPath {
    static func of(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
