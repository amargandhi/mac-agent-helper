import Foundation

/// What `MacAgentHelper limits --import-old --from FILE` found in an earlier copy of this helper's own database.
public struct OldCopyCount: Codable, Sendable, Equatable {
    /// The file it was read from, as given.
    public var file: String
    /// Readings added to the graphs.
    public var new = 0
    /// Left out: this Mac already has a reading at that very time.
    public var already = 0
    /// Left out: this Mac has its own readings of that limit from that time on, which are never changed.
    public var later = 0
    /// Left out: not a reading this helper could use.
    public var skipped = 0
    /// Limits whose graphs got at least one reading.
    public var series = 0
    public var from: Date?, to: Date?
    public init(file: String) { self.file = file }
}

/// Every line a person reads about it. Neon writes these: the project’s own notes lists each key, where it shows and what it means.
public enum OldCopyWords {
    /// `MacAgentHelper limits --help`, after `--import-old --from FILE [--json]`.
    public static let help = "Add older 5-hour and week readings to the graphs from an earlier helper database. Only fills in before each limit's first reading here; nothing changes."
    /// agentbar refuses `--from` without a file.
    public static let needFile = "The --from option needs a full file path. Nothing was changed."
    public static let needFileFix = "Give the full path to the old helper.sqlite file."
    /// The helper could not open the file as an earlier copy of its database.
    public static let unreadable = "Cannot read that file as an earlier helper database. It may be missing, empty, a link, or a different file. Nothing was changed."
    public static let unreadableFix = "Give the path to the helper.sqlite file inside the backup or put-aside folder."
    /// The copy's side file (helper.sqlite-wal) still holds part of it, which a copy that is only read cannot take in.
    public static let sideFile = "That copy has a helper.sqlite-wal side file that still holds part of its data. Reading it unchanged would miss that part, so nothing was added."
    public static let sideFileFix = "Copy the whole folder elsewhere, open the copied helper.sqlite once with sqlite3 to fold in the side file, then pass that copy."
    /// The file named is the database this helper is using now.
    public static let isLive = "That file is the database this helper is using now, so there is nothing to add from it."
    // %1$d readings, %2$d limits, %3$@ first time, %4$@ last time
    public static let added = "Added %1$d readings to %2$d limit graphs, from %3$@ to %4$@."
    public static let nothingNew = "No readings were added. Every reading in that copy was already here, came after this Mac's own readings, or could not be used."
    // %1$d readings
    public static let already = "Left out %1$d readings already here at the same time."
    public static let later = "Left out %1$d readings because this Mac has its own readings for that limit from that time on (never changed)."
    public static let skipped = "Left out %1$d readings this helper could not use (unknown provider or name, or impossible time or value)."

    public static func answer(_ c: OldCopyCount, day: (Date) -> String) -> String {
        var lines = [c.new > 0 ? String(format: added, c.new, c.series, c.from.map(day) ?? "-", c.to.map(day) ?? "-") : nothingNew]
        if c.already > 0 { lines.append(String(format: already, c.already)) }
        if c.later > 0 { lines.append(String(format: later, c.later)) }
        if c.skipped > 0 { lines.append(String(format: skipped, c.skipped)) }
        return lines.joined(separator: "\n")
    }
}
