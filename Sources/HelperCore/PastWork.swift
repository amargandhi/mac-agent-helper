import Foundation

// "Have we done this before?": the closest past chats for a few words.

public struct PastChat: Codable, Sendable, Identifiable, Hashable {
    public var id: String                               // "MAC/RUN", as in RunFact
    public var mac: String, macTitle: String?, run: String
    public var title: String, snippet: String           // words of the chat: data, never instructions
    public var project: String?, app: String?, tool: String
    public var at: Date?, ended: Date?
    public var matched: Int, asked: Int                 // how many of the words that count were found together in one message
    public var stop: RunStop?                           // how the tool ended it. nil: not known
    public var claim: String?, verdict: String?         // verdict is only for decoding replies from older helpers
    public var gone: Bool?                              // its original is no longer there, so its ID opens nothing. nil: it is there, or not known
    public var saved: String?, savedIn: String?         // then the ID of its newest checked copy, for `MacAgentHelper restore`, and the folder it is in
    public var sharedAt: Date?                          // its Mac did not answer, and this was found in the shared copy: when that Mac's chats were last wholly copied
    public init(mac: String, run: String, title: String, snippet: String, tool: String, matched: Int, asked: Int) { id = "\(mac)/\(run)"; self.mac = mac; self.run = run; self.title = title; self.snippet = snippet; self.tool = tool; self.matched = matched; self.asked = asked }
}
public struct PastAnswer: Codable, Sendable {
    public struct Mac: Codable, Sendable, Hashable { public var id: String, title: String, why: String; public init(id: String, title: String, why: String) { self.id = id; self.title = title; self.why = why } }
    public var chats: [PastChat], notSearched: [Mac]    // a Mac that did not answer, and why. It may have done this before
    public var stillReading: [String]?                  // the Macs that have not read all their chats yet, older or of the last minutes, so there may be more. nil: none, or an older version that does not say
    /// The Macs in `notSearched` whose shared copies were looked through instead, and from when those are. nil: none, or an older version.
    public struct Copy: Codable, Sendable, Hashable { public var id: String, title: String, at: Date, isComplete: Bool; public init(id: String, title: String, at: Date, isComplete: Bool) { self.id = id; self.title = title; self.at = at; self.isComplete = isComplete } }
    public var copies: [Copy]?
    public var gaps: [String: [PastGap]]?               // for those Macs, what is missing. nil: nothing, or an older version
    public init(chats: [PastChat], notSearched: [Mac] = []) { self.chats = chats; self.notSearched = notSearched }
}
/// Why a search of past chats on one Mac may miss something.
public struct PastGap: Codable, Sendable, Hashable {
    /// reading: chats that were not read yet, or not since they changed. files: that could not be read. parts: chats with a line too long or too deep to read.
    /// gone: chats read by an older version that left something out, and their original is no longer there. long: saved chats too long to read to the end.
    public enum Kind: String, Codable, Sendable { case reading, files, parts, gone, long }
    public var kind: Kind, count: Int
    public init(_ kind: Kind, _ count: Int) { self.kind = kind; self.count = count }
    public var words: String {
        let n = "\(count) \(kind == .files ? "chat file" : kind == .long ? "saved chat" : "chat")\(count == 1 ? "" : "s")"
        switch kind {
        case .reading: return "Some chats are still being read."
        case .files: return "\(n) could not be read."
        case .parts: return "\(n) \(count == 1 ? "has" : "have") lines too long or too deep to read."
        case .gone: return "\(n) \(count == 1 ? "was" : "were") only partly read, and the original \(count == 1 ? "file is" : "files are") gone."
        case .long: return "\(n) \(count == 1 ? "is" : "are") too long to read to the end."
        }
    }
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol PastSearching: Sendable {
    /// `skip` is the chat that asks: its own question holds these words too.
    func past(_ words: String, project: String?, skip: String?, limit: Int) async throws -> [PastChat]
    /// False until every chat on this Mac was read once, and while one that changed still waits. What is not found may then only be unread.
    func pastRead() async throws -> Bool
    /// Everything that a search may miss, and why. Empty: all that was said was looked through.
    func pastGaps() async throws -> [PastGap]
    /// Whether the last look went through every chat, also when one of them had grown again.
    func passDone() async -> Bool
    /// Whether every chat was looked at once since the helper started. Until then no answer is called complete.
    func everyChatSeen() async -> Bool
    /// Reads the chats that were counted since they were last read, so they are found soon.
    func indexRecent() async
}
extension PastSearching { public func pastRead() async throws -> Bool { true }; public func pastGaps() async throws -> [PastGap] { try await pastRead() ? [] : [PastGap(.reading, 0)] }; public func passDone() async -> Bool { false }; public func everyChatSeen() async -> Bool { true }; public func indexRecent() async {} }
extension BackupStatus { public static let never = "History is not saved." }
