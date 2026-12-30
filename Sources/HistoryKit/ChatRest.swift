import Darwin
import Foundation

/// What macOS says of the folders of chats at the moment of a count.
struct ChatNews: Sendable {
    /// The folders of which it tells every change, by the path the tool uses.
    var told: Set<String>
}

/// What a look at a root found, kept while macOS tells of every change in it, so that a count with nothing new does not ask for each of 10,000 chats.
///
/// It holds until a name in the root comes or goes, macOS has lost something, the Mac has slept, the root is another folder, or its time is over. Whoever holds it
/// drops it then, and the next count looks at every chat. Chats that have grown are asked for by name.
struct ChatRest: Sendable {
    /// So long at most until every chat is looked at again, whatever macOS said.
    static let most = 1800.0
    /// With more chats than this still to be read, asking for each is no gain.
    static let mostWaiting = 500
    let root: UsageRoot, files: Int, notRead: Int
    private let id: UsageFiles.ID, up: Double, all: Double
    /// Chats that were not as they were counted when somebody last looked, or were written to since.
    var waiting: Set<String> = []
    /// Chats that were counted and are not there any more. Nobody needs to look for them again.
    var gone: Set<String>

    /// nil when a later count must go through everything again: something could not be read, or it lies on a drive that does not keep the time of a change.
    init?(_ l: ChatLook, files: Int, gone: Set<String>, up: Double = Self.awake(), all: Double = Self.always()) {
        var s = stat(); guard l.failed == 0, l.still * 2 >= l.folders.folders.count, !l.hasLinks, stat(l.root.url.path, &s) == 0 else { return nil }
        root = l.root; self.files = files; notRead = l.notRead; id = .init(s); self.up = up; self.all = all; self.gone = gone
    }
    /// The clock that goes on in sleep has run ahead of the other when the Mac has slept.
    func holds(up now: Double = Self.awake(), all then: Double = Self.always(), most: Double = Self.most) -> Bool { now - up < most && (then - all) - (now - up) < 5 }
    /// Asking for one chat by name costs about twice what it costs in a look at all, so with most of them written to in the last day that look is cheaper.
    func pays(_ recent: Set<String>) -> Bool { recent.count <= max(2 * ChatWatch.mostOpen, files / 2) }
    static func awake() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
    static func always() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    struct Now: Sendable {
        var files: [TranscriptFile] = [], asked = 1
        /// Counted, and not there now.
        var missing: Set<String> = []
        /// False: everything has to be looked at.
        var holds = true
    }
    /// Only these: what waits, what was written to in the last day, and the newest. Asks the disk, so it has its turn like a look.
    func now(_ recent: Set<String>) -> Now {
        var out = Now(), s = stat(), gate = UsageFiles.Gate()
        guard root.readable, stat(root.url.path, &s) == 0, id == .init(s) else { out.holds = false; return out }
        for p in waiting.union(recent) {
            out.asked += 1
            if let f = UsageFiles.one(p, [root], &gate) { out.files.append(f.file); if gone.contains(p) { out.holds = false } }
            else { out.missing.insert(p); if !gone.contains(p) { out.holds = false } }
        }
        return out
    }
}
