import Foundation

// Projects, and the names of accounts, Macs, drives and chats. One list of choices on every Mac: see "Projects and names" in docs/CONTRACT.md.
// Read with the verb `projects`, changed with the verb `organise`. The counts are never touched: a choice only says where they are shown.

/// Who decided where a chat belongs. The first one that says something counts.
public enum PlacedBy: String, Codable, Sendable, CaseIterable { case person, agent, rule, folder
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .folder } }

/// A project as it is kept and told to the other Macs.
public struct ProjectSpec: Codable, Sendable, Hashable {
    public var name: String
    public var colour: String?            // "#3B82F6", or a name in `colours`
    public var symbol: String?            // an SF Symbol
    public var archived: Bool?
    public var into: String?              // joined with this project: everything in it is shown there
    public init(name: String, colour: String? = nil, symbol: String? = nil, archived: Bool? = nil, into: String? = nil) { self.name = name; self.colour = colour; self.symbol = symbol; self.archived = archived; self.into = into }
    public static let colours = ["blue", "purple", "pink", "red", "orange", "yellow", "green", "mint", "teal", "cyan", "indigo", "brown", "grey"]
    public static func isColour(_ s: String) -> Bool { colours.contains(s) || s.count == 7 && s.first == "#" && s.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit } }
    public static func isSymbol(_ s: String) -> Bool { (1...60).contains(s.count) && s.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 46 } }
}
/// Puts chats into a project by themselves, as long as no person and no agent has.
public struct ProjectRule: Codable, Sendable, Hashable, Identifiable {
    /// `folder`: ran in this folder or one inside it. `repo`: the repository or folder name. `title`: every one of these words is in the title.
    public enum Kind: String, Codable, Sendable, CaseIterable { case folder, repo, title }
    public var id: String, kind: Kind, text: String, project: String
    public init(id: String, kind: Kind, text: String, project: String) { self.id = id; self.kind = kind; self.text = text; self.project = project }
}
/// Who chose something, when, and why in a few words.
public struct Chosen: Codable, Sendable, Hashable { public var by: PlacedBy, who: String, at: Date, why: String?
    public init(by: PlacedBy, who: String, at: Date, why: String? = nil) { self.by = by; self.who = who; self.at = at; self.why = why } }

/// A project with what it used in the time asked for, over all Macs.
public struct ProjectRow: Codable, Sendable, Identifiable, Hashable {
    public var id: String                 // "project/pr_1a2b3c4d"; a folder nobody has put in a project has its own name as its id
    public var name: String, colour: String?, symbol: String?, archived: Bool
    public var isFolder: Bool             // only a folder's name. Changing it makes it a project
    public var folders: [String], rules: [ProjectRule], joined: [String]      // joined: names of the projects that were joined into this one
    public var chosen: Chosen?
    public var figures: UsageFigures, share: Double, last: Date?
    public init(id: String, name: String, colour: String? = nil, symbol: String? = nil, archived: Bool = false, isFolder: Bool = false, folders: [String] = [], rules: [ProjectRule] = [], joined: [String] = [], chosen: Chosen? = nil, figures: UsageFigures = .init(), share: Double = 0, last: Date? = nil) {
        self.id = id; self.name = name; self.colour = colour; self.symbol = symbol; self.archived = archived; self.isFolder = isFolder; self.folders = folders; self.rules = rules; self.joined = joined; self.chosen = chosen; self.figures = figures; self.share = share; self.last = last }
}
public struct ProjectList: Codable, Sendable {
    public var projects: [ProjectRow]     // the ones somebody made, most tokens first, also with nothing in them
    public var folders: [ProjectRow]      // folder names nobody has put in a project, most tokens first
    public var foldersLeftOut: Int
    public var total: UsageFigures, none: UsageFigures      // none: chats that ran in no folder and are in no project
    public var from: Date, to: Date, coverage: UsageCoverage
    public var stamp: String              // changes when a project, a rule or a name does
    public init(projects: [ProjectRow], folders: [ProjectRow], foldersLeftOut: Int, total: UsageFigures, none: UsageFigures, from: Date, to: Date, coverage: UsageCoverage, stamp: String) { self.projects = projects; self.folders = folders; self.foldersLeftOut = foldersLeftOut; self.total = total; self.none = none; self.from = from; self.to = to; self.coverage = coverage; self.stamp = stamp }
}
/// One chat, for sorting it or for a project's own list.
public struct ProjectChat: Codable, Sendable, Identifiable, Hashable {
    public var id: String                 // the chat
    public var title: String?             // only on the Mac that has it
    public var folders: [String]          // the folders it ran in, most used first
    public var mac: String?, provider: Provider?, first: Date, last: Date, figures: UsageFigures
    public var project: String?, chosen: Chosen?         // where it is now. nil: nowhere yet
    public var guess: String?             // the project most other chats of that folder are in
    public init(id: String, title: String?, folders: [String], mac: String?, provider: Provider?, first: Date, last: Date, figures: UsageFigures, project: String? = nil, chosen: Chosen? = nil, guess: String? = nil) { self.id = id; self.title = title; self.folders = folders; self.mac = mac; self.provider = provider; self.first = first; self.last = last; self.figures = figures; self.project = project; self.chosen = chosen; self.guess = guess }
}
/// A portion of the chats in no project. Folders first: one choice about a folder sorts many chats.
public struct UnsortedPage: Codable, Sendable {
    public struct Folder: Codable, Sendable, Hashable { public var name: String, chats: Int, tokens: Int; public init(name: String, chats: Int, tokens: Int) { self.name = name; self.chats = chats; self.tokens = tokens } }
    public var folders: [Folder], chats: [ProjectChat], left: Int, next: String?      // left: chats after this portion. next: where the next one starts
    public init(folders: [Folder], chats: [ProjectChat], left: Int, next: String?) { self.folders = folders; self.chats = chats; self.left = left; self.next = next }
}
/// What a change did, or would do.
public struct OrganiseDone: Codable, Sendable, Hashable {
    public var act: String?               // for `undo`. nil: nothing changed, or this was a preview
    public var project: String?           // the project it was about, also a new one
    public var chats: Int, tokens: Int    // that are shown in another place than before
    public var stayed: Int                // asked for and left where a person had put them
    public var moved: [Moved]             // where from and where to, most chats first
    public struct Moved: Codable, Sendable, Hashable { public var from: String, to: String, chats: Int, tokens: Int; public init(from: String, to: String, chats: Int, tokens: Int) { self.from = from; self.to = to; self.chats = chats; self.tokens = tokens } }
    public init(act: String? = nil, project: String? = nil, chats: Int = 0, tokens: Int = 0, stayed: Int = 0, moved: [Moved] = []) { self.act = act; self.project = project; self.chats = chats; self.tokens = tokens; self.stayed = stayed; self.moved = moved }
}
/// One line of what was organised on this Mac.
public struct OrganiseNote: Codable, Sendable, Identifiable, Hashable {
    public var id: String, action: String, what: String, chosen: Chosen, undone: Bool, mayUndo: Bool
    public init(id: String, action: String, what: String, chosen: Chosen, undone: Bool, mayUndo: Bool) { self.id = id; self.action = action; self.what = what; self.chosen = chosen; self.undone = undone; self.mayUndo = mayUndo }
}
/// What a label can be given to.
public enum Labelled: String, Codable, Sendable, CaseIterable { case account, mac, project, drive, chat }

/// One choice, as it is kept and told. The newest wins, whichever Mac it was made on. `value` nil: taken back.
public struct OrganiseEntry: Codable, Sendable, Hashable { public var key: String, value: String?, at: Double, person: Bool, who: String, why: String?, act: String
    public init(key: String, value: String?, at: Double, person: Bool, who: String, why: String?, act: String) { self.key = key; self.value = value; self.at = at; self.person = person; self.who = who; self.why = why; self.act = act }
    /// The same second on two Macs is settled by the words, so both settle the same way.
    public func beats(_ o: OrganiseEntry) -> Bool { at == o.at ? (value ?? "", who) > (o.value ?? "", o.who) : at > o.at }
}
/// What one Mac tells another. `told`: which of its own chats a folder or a title rule fits, by id. No title and no path of a chat is in it.
public struct OrganisePage: Codable, Sendable { public var book: String, entries: [OrganiseEntry], next: Int, more: Bool, told: [String: [String]]?, toldMark: String
    public init(book: String, entries: [OrganiseEntry], next: Int, more: Bool, told: [String: [String]]?, toldMark: String) { self.book = book; self.entries = entries; self.next = next; self.more = more; self.told = told; self.toldMark = toldMark } }

public enum OrganiseChange: Sendable {
    case make(ProjectSpec, folders: [String], chats: [String])
    case change(String, name: String?, colour: String?, symbol: String?)      // "" takes a colour or symbol away
    case join([String], into: String)
    case archive(String, Bool)
    case put(chats: [String], folders: [String], into: String?)              // nil: out of every project, back to the folder it ran in
    case rule(ProjectRule.Kind, String, into: String)
    case endRule(String)
    case name(Labelled, [String], String?)                                    // every id it goes by. nil: the first name again
    case undo(String?)                                                        // nil: the last one
}
/// The longest name each can have. A chat's own title is often a whole sentence, and changing one word of it must not be too long.
extension Labelled { public var most: Int { self == .chat ? 120 : 60 } }
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol Organising: Sendable {
    func projects(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> ProjectList
    func projectChats(_ project: String, _ q: UsageQuery, prices: PriceBook?, after: String?, limit: Int, titles: Bool, now: Date) async throws -> UnsortedPage
    func unsorted(folder: String?, after: String?, limit: Int, titles: Bool, now: Date) async throws -> UnsortedPage
    /// `isDry`: only says what would change.
    func organise(_ c: OrganiseChange, by: Chosen, isDry: Bool) async throws -> OrganiseDone
    func organised(limit: Int, person: Bool) async throws -> [OrganiseNote]
    /// The labels that hold now, by "account/ID", "mac/ID" or "drive/ID".
    func labels() async throws -> [String: OrganiseEntry]
    /// Names that were given in another way, such as in the settings. Each is kept if it is newer.
    func noteLabels(_ e: [OrganiseEntry]) async throws
    func organisePage(after: Int, book: String?, told: String?, limit: Int) async throws -> OrganisePage
    func organiseCursor(of mac: String) async throws -> (book: String?, after: Int, told: String?)
    /// True when something here changed.
    func addOrganised(_ p: OrganisePage, from mac: String, now: Date) async throws -> Bool
}
