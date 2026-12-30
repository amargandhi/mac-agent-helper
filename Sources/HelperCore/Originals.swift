import Foundation

// How much of the agent history is saved, and where the readable folders are. See "Readable folders" in docs/CONTRACT.md.

/// The owner's three words. Each holds what the one before it holds.
public enum HistoryLevel: String, Codable, Sendable, CaseIterable, Comparable {
    /// light: words and actions, in the copies' own form. core: whole chats with tool output, recognised logins masked, in ordinary folders.
    /// all: every file of every tool that is known, byte for byte, in ordinary folders.
    case light, core, all
    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    /// The folder on the drive. Masked files and exact ones never share one, so neither is ever taken for the other. Light has none.
    public var folder: String? { switch self { case .light: nil; case .core: "core"; case .all: "originals" } }
}

/// One tool's readable folder on this Mac. Counts are files, never names.
public struct OriginalsTool: Codable, Sendable, Equatable, Identifiable {
    public var id: String, title: String                                    // id: also the name of its folder
    public var found = 0, saved = 0, waiting = 0, bytes: Int64 = 0          // bytes: of what is found here
    public var left: [String: Int] = [:]                                    // private, link, unreadable, database (only in all), opaque
    public var text: String?                                                // the line a person reads, put in by the helper that answers
    public var state: String                                                // found, none (not on this Mac), unsupported (there, and no chats can be told from its files)
    public init(id: String, title: String, state: String = "found") { self.id = id; self.title = title; self.state = state }
}
public struct OriginalsStatus: Codable, Sendable, Equatable {
    public var level: HistoryLevel, tools: [OriginalsTool] = [], bytes: Int64 = 0       // bytes: on the drive, every version
    public var lastChecked: Date?, waitingFor: String?                                  // waitingFor: stopped, away, full, limit, this_mac_full, busy, slice
    public var versions = 0                                                             // earlier versions kept beside newer ones
    public init(level: HistoryLevel) { self.level = level }
}
/// Where another program can read. `path` is a whole folder path, `here`: it answers now.
public struct OriginalsFolder: Codable, Sendable, Equatable { public var mac: String, tool: String, level: HistoryLevel, path: String, mine: Bool
    public init(mac: String, tool: String, level: HistoryLevel, path: String, mine: Bool) { self.mac = mac; self.tool = tool; self.level = level; self.path = path; self.mine = mine } }
public struct OriginalsPlaces: Codable, Sendable, Equatable { public var place: String?, connected: Bool, folders: [OriginalsFolder]
    public init(place: String?, connected: Bool, folders: [OriginalsFolder]) { self.place = place; self.connected = connected; self.folders = folders } }

/// Beside CopyService, so that a helper without it still answers.
public protocol OriginalsService: Sendable {
    func originals() async -> OriginalsStatus?
    func places() async -> OriginalsPlaces
}
