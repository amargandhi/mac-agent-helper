import Foundation

/// What the service of the limits knows besides the figures: which accounts were used after they were read, so that nobody calls such a figure one of now.
public protocol LimitWatchUse: Sendable {
    /// The newest request that was counted for each account, by the account's id. Newer than its reading: the figure is behind. Nothing for an account nobody used.
    func lastUse() async -> [String: Date]
    /// Somebody has a screen with the limits open. For a minute and a half less use is enough for another look. It starts nothing by itself.
    func looked() async
    /// Somebody asks for figures of now: each account signed in here that was used since its reading is asked once, if that is older than three minutes. True when one was asked.
    func askUsed() async -> Bool
}
