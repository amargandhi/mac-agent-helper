import Foundation

/// What a look for sentences the person keeps typing found on this Mac. It is worked out when somebody asks, and kept nowhere.
public struct RepeatsFound: Sendable {
    public var repeats: [LookRepeat]                                        // the most chats first, 20 at most
    public var prompts: Int, chats: Int                                     // how many of the person's own were looked through, and in how many chats
    public var readFrom: Date?                                              // time ran out: only what was typed since then was looked through. nil: all of it
    public init(repeats: [LookRepeat] = [], prompts: Int = 0, chats: Int = 0, readFrom: Date? = nil) { self.repeats = repeats; self.prompts = prompts; self.chats = chats; self.readFrom = readFrom }
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol Repeating: Sendable {
    /// Only prompts that the person typed, never an agent's. `seconds`: when it has to be done, with what it has by then.
    func repeats(from: Date, to: Date, zone: TimeZone, project: String?, seconds: Double) async throws -> RepeatsFound
}
