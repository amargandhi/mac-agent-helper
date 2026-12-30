import Foundation

/// The two ends of a chat in its own words: the first thing that was asked, and the last thing that was answered. Read when somebody looks at the chat, on the Mac that has it, and kept nowhere.
public struct RunWords: Codable, Sendable, Hashable {
    /// nil: there is none, or it could hold something secret and is left out.
    public var first: String?, last: String?
    public init(first: String? = nil, last: String? = nil) { self.first = first; self.last = last }
    /// Longer ones are cut here. The whole of it is in the chat itself.
    public static let most = 1200
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol RunWording: Sendable {
    /// `run`: as in RunFact.run.
    func runWords(_ run: String) async throws -> RunWords
}
