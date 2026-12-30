import Foundation
import HelperCore

enum TurnEnd { case finished, yielded, cut, failed }
struct TurnResult {
    var end: TurnEnd
    var changed = false
    var bytes: Int64 = 0           // advance of the checkpoint, which can be less than the reader gave us
}

struct TurnLimit: Sendable {
    var seconds = 5.0
    var bytes: Int64 = 32 << 20    // 2 MiB would add about 20,000 checkpoints over 39 GB
    var long: Int64 = 32 << 20     // a larger chat begins after the short ones, one at a time
    static let none = TurnLimit(seconds: .infinity, bytes: .max, long: .max)
}

struct TurnClock: Sendable {
    var now: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    var processor: @Sendable () -> Double = { Pace.processor() }
}

/// The processor clock covers the whole helper, so leave out rests and the time between passes.
struct FileTurn {
    let path: String
    var seconds = 0.0, bytes: Int64 = 0
    private var started = 0.0, asked = 0.0

    init(_ path: String) { self.path = path }
    mutating func resume(_ clock: TurnClock) { started = clock.processor(); asked = clock.now() }
    mutating func pause(_ clock: TurnClock) { seconds += clock.processor() - started }
    // Let the parser use the rest of its block. A cut discards those bytes, so they still count on resuming.
    mutating func isOver(_ limit: TurnLimit, _ clock: TurnClock, buffered: Int = 0) -> Bool {
        if bytes - Int64(buffered) >= limit.bytes || seconds >= limit.seconds { return true }
        let now = clock.now()
        guard now - asked >= 0.02 else { return false }
        asked = now
        return seconds + (clock.processor() - started) >= limit.seconds
    }
}

/// HistoryEngine's indexing flag gives the worker sole use of these dates.
final class TitleTurns: @unchecked Sendable {
    var clock = TurnClock()
    private(set) var t3Reads = 0, passes = 0
    private var saved = "", asked = -Double.infinity, due = false, passed: Double?

    func run(_ indexer: HistoryIndexer, _ db: Database, homes: [URL], t3: URL?, mac: String? = nil, walked: Bool, rest pause: Double?) async -> Int {
        var changed = 0
        // Folders on a drive that comes and goes begin the walk again each time, so it may never end.
        let now = clock.now(); if walked || now - (passed ?? now) >= 1800 { due = true }
        if passed == nil { passed = now }
        if due, !Task.isCancelled {
            changed += await indexer.names(homes)
            if !Task.isCancelled, let n = try? await RunTitles.inside(db, rest: pause) {
                changed += n
                if !Task.isCancelled { due = false; passed = now; passes += 1 }
            }
        }
        guard !Task.isCancelled, let t3, pause == nil || clock.now() - asked >= 600 else { return changed }
        let before = Self.stamp(t3)
        guard before != saved else { return changed }
        // A failed attempt can cost as much as a good one.
        asked = clock.now(); t3Reads += 1
        // Its names, and who started whom. A version of it that keeps one of the two in another way does not lose the other. It is due again until both were saved.
        var whole = true
        if let names = RunTitles.t3(t3), let n = try? await RunTitles.save(t3: names, db) { changed += n } else { whole = false }
        if let mac { if let work = T3Work.read(t3), let n = try? await RunLinks.save(work, mac: mac, db) { changed += n } else { whole = false } }
        if whole { saved = before }
        return changed
    }

    /// Its size and date and those of what was written to it since, so a database that did not change is not opened.
    private static func stamp(_ url: URL) -> String { ["", "-wal"].map { s in let v = try? URL(fileURLWithPath: url.path + s).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]); return "\(v?.fileSize ?? 0) \(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)" }.joined(separator: " ") }
}
