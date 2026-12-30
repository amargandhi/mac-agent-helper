import Foundation

// Moving what was saved, clearing a part of it, and deleting all of it. See "Moving and clearing saved history" in docs/CONTRACT.md.

/// How a move would go. Nothing was changed.
public struct KeptMovePlan: Codable, Sendable, Equatable {
    public var from: String, to: String, fromTitle: String, toTitle: String
    public var files = 0, bytes: Int64 = 0, already = 0                         // already: files that are there from an earlier try, and are not counted in bytes
    public var free: Int64?, keepFree: Int64 = 0, seconds: Double?              // seconds: from a small file written and read back there just now
    public var others: [String] = []                                            // Macs that save to the same place. Each moves its own
    /// Why it cannot go: same, inside, away, full, names, limit, cloud. Nil: it can.
    public var problem: String?, refused = 0, sharesBlocks = false               // refused: names that cannot stand there. sharesBlocks: on the same disk it takes no space
    public init(from: String, to: String, fromTitle: String, toTitle: String) { self.from = from; self.to = to; self.fromTitle = fromTitle; self.toTitle = toTitle }
}

/// What a person wants to go. Everything named must fit. Nothing named: everything but the last ones.
public struct ClearChoice: Codable, Sendable, Equatable {
    public enum What: String, Codable, Sendable, CaseIterable { case chats, toolOutput = "tool-output", databases, older, other }
    public var place: String?, days: Int?, tools: [String] = [], projects: [String] = [], what: [What] = [], downTo: Int64?
    /// Also those whose original the tool has deleted, so that this copy is the last one. Only a person says so.
    public var lastOnes = false
    /// Every saved file on the place, the last ones too.
    public var everything = false
    /// The words in this Mac's search go as well, once it is deleted for good. A chat that its tool still has stays in search.
    public var words = false
    /// These chats and nothing else: the tool's own ID of a chat, or the ID of one saved version of it. Their sub-agents, tool output, pictures and older versions go with them.
    public var chats: [String] = []
    /// A choice with any other name in it is refused: left unread, it would clear more than was meant.
    public static let names: Set<String> = ["place", "days", "tools", "projects", "what", "downTo", "lastOnes", "everything", "words", "chats"]
    public init() {}
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); func list<T: Decodable>(_ k: CodingKeys) throws -> [T] { try c.decodeIfPresent([T].self, forKey: k) ?? [] }
        place = try c.decodeIfPresent(String.self, forKey: .place); days = try c.decodeIfPresent(Int.self, forKey: .days); tools = try list(.tools); projects = try list(.projects); what = try list(.what)
        downTo = try c.decodeIfPresent(Int64.self, forKey: .downTo); lastOnes = try c.decodeIfPresent(Bool.self, forKey: .lastOnes) ?? false; everything = try c.decodeIfPresent(Bool.self, forKey: .everything) ?? false; words = try c.decodeIfPresent(Bool.self, forKey: .words) ?? false; chats = try list(.chats)
    }
}
public struct ClearPlan: Codable, Sendable, Equatable {
    public struct Sum: Codable, Sendable, Equatable { public var chats = 0, files = 0, bytes: Int64 = 0; public init() {} }
    public struct Last: Codable, Sendable, Equatable { public var title: String, tool: String, at: Date?, bytes: Int64; public init(title: String, tool: String, at: Date?, bytes: Int64) { self.title = title; self.tool = tool; self.at = at; self.bytes = bytes } }
    public var place: String, title: String, choice: ClearChoice
    public var goes = Sum(), from: Date?, to: Date?, total: Int64 = 0            // total: all that is saved there
    /// Fits the choice, and its original is gone. `goes` holds them only when `lastOnes` was said. `named`: the largest of them, for a person to read.
    public var last = Sum(), named: [Last] = []
    public var unknown = 0, waiting = 0                                         // unknown: files in the folder that no list of ours names. They stay
    /// Has to come back with the act, so that nothing goes that was not shown.
    public var mark = ""
    public init(place: String, title: String, choice: ClearChoice) { self.place = place; self.title = title; self.choice = choice }
}
/// Something that was cleared and lies in the folder of recently deleted things on the same place.
public struct ClearedHistory: Codable, Sendable, Equatable, Identifiable {
    /// moving: being set aside. held: can be put back until `until`. deleting and restoring: on their way, and finished at the next chance.
    public var id: String, place: String, title: String, at: Date, until: Date, state: String, chats: Int, files: Int, bytes: Int64
    public var stayed = 0                                                       // files that were not what our list said. They were left alone
    public init(id: String, place: String, title: String, at: Date, until: Date, state: String, chats: Int, files: Int, bytes: Int64) { self.id = id; self.place = place; self.title = title; self.at = at; self.until = until; self.state = state; self.chats = chats; self.files = files; self.bytes = bytes }
}
/// The copy on the drive when chats are kept on this Mac first. Its own state: it can be behind while this Mac's is whole.
public struct BackupState: Codable, Sendable, Equatable {
    public var place: CopyPlace?, lastChecked: Date?, behind = 0, chats = 0, waitingFor: HistoryWait?, problems: [CopyProblem] = [], move: CopyMove?, counts = CopyCounts()   // behind: files kept here and not there yet
    public init() {}
}

public protocol KeptHistoryService: Sendable {
    func movePlan(to place: String) async throws -> KeptMovePlan
    func clearPlan(_ c: ClearChoice) async throws -> ClearPlan
    /// `mark` is that of the plan the person saw. `now`: not kept for 30 days.
    func clear(_ c: ClearChoice, mark: String, now: Bool) async throws -> ClearedHistory
    func cleared() async -> [ClearedHistory]
    func putBack(_ id: String) async throws -> ClearedHistory
    func deleteNow(_ id: String) async throws -> ClearedHistory
    /// The next time saving looks, everything of the place in use goes there first.
    func wantsMove(to place: String?) async throws
    /// Now and then: what was cut off is finished, and what has lain for 30 days goes. Without any it costs one look at a short list.
    func tidyCleared() async
}

/// Deleted for good means that the words are in no part of the helper's database any more. SQLite leaves them in pages that are free, in parts of the search index
/// that were joined to others, and in its log. What is on this list is still to be cleaned, in this order, a small step at a time (`RecordsStore.wipe`).
public enum Wipe {
    public static let key = "wipe.due", pages = ["pages", "blank", "wal", "files", "rewrite", "log"], copies = ["copies_fts!", "copies_words!"], history = ["words", "history_fts!", "history_words!"], order = history + copies + pages
    /// In the step that deletes. What was begun already begins again.
    public static func mark(_ what: [String], _ d: isolated Database) throws {
        let old = Set((try d.get(key) ?? "").split(separator: ",").map { ["history_fts", "history_words", "copies_fts", "copies_words"].contains(String($0)) ? $0 + "!" : String($0) }), all = old.union(what).union(pages)
        try d.set(key, order.filter(all.contains).joined(separator: ","))
    }
}
