import Foundation

public enum OldReadingText {
    public static let help = "Import old limit readings from CodexBar and the Claude app for --periods (does not change today)"
    public static let heading = "Earlier periods from other programs (account not known)"
    public static let mixed = "May be from more than one account"
    public static let local = "This command works only on the Mac you are on."
    public static let unavailable = "Old readings could not be imported."
    public static func name(_ source: String) -> String { source == "codexbar" ? "CodexBar" : source == "claude_app" ? "Claude" : source }
    public static func answer(_ c: OldReadingCount, day: (Date) -> String) -> String {
        let source = name(c.source)
        if c.missing { return "\(source): no readings found on this Mac, or the file could not be read" }
        var lines = [c.new > 0 ? "\(source): added \(c.new) \(c.new == 1 ? "reading" : "readings") (\(c.from.map(day) ?? "-") to \(c.to.map(day) ?? "-"))"
                               : "\(source): nothing new; all readings are already here"]
        if c.skipped > 0 { lines.append("Left out \(c.skipped) \(c.skipped == 1 ? "line" : "lines") that could not be used") }
        return lines.joined(separator: "\n")
    }
    public static func period(_ source: String, _ limit: String, _ from: String, _ to: String, _ most: String) -> String {
        "\(name(source)) (\(limit)): \(from) to \(to), highest use \(most)"
    }
}

public struct OldReadingCount: Codable, Sendable {
    public let source: String
    public var new = 0, skipped: Int, duplicates = 0
    public var from: Date?, to: Date?
    /// Nothing could be read: no file, or not one of the kind we know.
    public var missing: Bool
    public init(source: String, skipped: Int = 0, missing: Bool = false) { self.source = source; self.skipped = skipped; self.missing = missing }
}

extension LimitLog {
    public static let oldSchema = """
        CREATE TABLE IF NOT EXISTS limit_old(source TEXT, provider TEXT, window TEXT, at REAL, used REAL, resets REAL,
            length REAL, PRIMARY KEY(source,provider,window,at)) WITHOUT ROWID
        """

    // Replay the whole window before filtering. Its first crossing or evidence of mixed resets may predate the request.
    public static func periods(old from: Date, now: Date = Date(), _ db: isolated Database) throws -> [LimitPeriod] {
        guard try !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='limit_old'").isEmpty else { return [] }
        var result: [LimitPeriod] = []
        for key in try db.run("SELECT DISTINCT source,provider,window FROM limit_old") {
            guard let source = key["source"]?.string, let provider = key["provider"]?.string, let window = key["window"]?.string else { continue }
            var readings: [Reading] = []
            var after = 0.0
            while true {
                let page = try db.run("""
                    SELECT at,used,resets,length FROM limit_old WHERE source=? AND provider=? AND window=? AND at>? AND at<=?
                    ORDER BY at LIMIT 4096
                    """, [.text(source), .text(provider), .text(window), .real(after), .real(now.timeIntervalSince1970)])
                for row in page {
                    guard let at = row["at"]?.double, let used = row["used"]?.double else { continue }
                    readings.append(Reading(at: at, used: used, resets: row["resets"]?.double, length: row["length"]?.double))
                }
                guard page.count == 4096, let last = page.last?["at"]?.double else { break }
                after = last
            }
            let groups = byReset(readings)
            for group in groups {
                var current: Row?
                func finish(_ row: Row?) {
                    guard let row, (row.resets ?? row.lastAt) >= from.timeIntervalSince1970 else { return }
                    var item = period(row, provider + "/unknown", window, now, source: source)
                    if groups.count > 1 { item.mixed = true }
                    result.append(item)
                }
                for var reading in group {
                    // Without a reset, elapsed time cannot establish a boundary. A fall alone starts the next period.
                    if reading.resets == nil {
                        reading.length = nil
                        if let previous = current, previous.resets == nil, reading.used < previous.last {
                            finish(previous)
                            current = nil
                        }
                    }
                    switch step(current, reading) {
                    case .nothing, .earlier: break
                    case .keep(let row): current = row
                    case .next(let closed, let next):
                        if let old = closed ?? current, old.most > 0 || next == nil { finish(old) }
                        current = next
                    }
                }
                finish(current)
            }
        }
        return result.sorted { ($0.from, $0.id) > ($1.from, $1.id) }
    }

    // Only a return to an earlier reset distinguishes alternating readings from an ordinary change of reset.
    private static func byReset(_ readings: [Reading]) -> [[Reading]] {
        guard readings.contains(where: { $0.resets != nil }) else { return [readings] }
        // Anchors are more than one jitter apart, so each bucket has at most one.
        var anchors: [Int: Double] = [:]
        var previous: Double?, mixed = false
        var groups: [Double?: [Reading]] = [:]
        for r in readings {
            guard let end = r.resets else { groups[nil, default: []].append(r); continue }
            let bucket = Int(end / jitter)
            let anchor: Double
            if let previous, abs(previous - end) <= jitter {
                anchor = previous
            } else if let earlier = ((bucket - 1)...(bucket + 1)).compactMap({ anchors[$0] }).first(where: { abs($0 - end) <= jitter }) {
                anchor = earlier
                mixed = true
            } else {
                anchors[bucket] = end
                anchor = end
            }
            groups[anchor, default: []].append(r)
            previous = anchor
        }
        return mixed ? Array(groups.values) : [readings]
    }
}
