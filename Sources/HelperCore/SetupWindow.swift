import Foundation

/// What the app's own set-up window shows. The app says it, so an agent can answer the question a person is looking at.
public struct SetupWindow: Codable, Sendable, Equatable {
    public enum Page: String, Codable, Sendable { case start, ask, agent, done }
    public var page: Page, group: String?          // the group of the question: history, macs, drives or access
    public var number: Int?, count: Int?           // question 2 of 5
    public var pid: Int32                          // the app that says so. Once it has gone, nothing is on the screen
    public init(_ page: Page, group: String? = nil, number: Int? = nil, count: Int? = nil, pid: Int32 = ProcessInfo.processInfo.processIdentifier) { self.page = page; self.group = group; self.number = number; self.count = count; self.pid = pid }

    /// The fields each question is about.
    public static let fields: [String: [String]] = ["macs": ["macs.others"], "drives": ["drives.watch"], "history": ["history.on", "history.place", "history.every_h"], "access": ["access.level"]]
}
/// What opening a drive once came to. `waiting`: macOS is still asking, or the drive does not answer.
public enum PlaceReach: String, Codable, Sendable { case ok, refused, away, waiting }
