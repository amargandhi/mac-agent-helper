import Foundation

/// A time that nothing is known of, and why. It is never filled in: what was read before it says nothing about it.
public struct ReadingGap: Codable, Sendable, Hashable {
    /// `sleep` this Mac was asleep · `off` it was off or starting · `helper` the helper was not running · `clock` the time was set · `late` the helper ran and did not get to it ·
    /// `failed` macOS gave no answer · `lost` it could not be saved, and there was no more room to keep it. A reader must take a word it does not know as "not known why".
    public enum Why: String, Codable, Sendable, CaseIterable { case sleep, off, helper, clock, late, failed, lost }
    public var from: Date, to: Date, why: String
    /// Which look failed: `host`, `agents`, `drives` or `network`. nil: everything.
    public var part: String?
    public init(from: Date, to: Date, why: Why, part: String? = nil) { self.from = from; self.to = to; self.why = why.rawValue; self.part = part }
}

/// For a service that knows over how long its last rates were measured. Told by a clock that nobody can set, and which stands still in sleep.
public protocol RateMeasuring: Sendable {
    /// nil when the last look had nothing to compare with.
    func measured() async -> (at: Date, over: TimeInterval)?
}
