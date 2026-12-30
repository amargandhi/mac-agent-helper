import Foundation

/// The card of one chat or sub-agent: where it began, what it was asked, what came of it, and what was tested. Put together when somebody asks, from
/// small rows. What the joined runs already know (tokens, models, limits, the rating) is not said again here.
/// Words, branches and file names stay on the Mac that has the chat: by the same rule as `RunWords`, a card never goes over a link.
public struct JobCard: Codable, Sendable, Hashable {
    /// Why something is not known. Codes, not words: a screen says them in its own language.
    public enum Gap: String, Codable, Sendable, CaseIterable {
        case start                        // nobody looked at the checkout when the chat began
        case dirtyStart                   // files were already changed when it was first looked at, up to 90 s after it began, so what the chat changed cannot be told apart
        case shared                       // another agent worked in the same checkout at the same time
        case unwatched                    // the helper was not there all the time, or the chat went to another checkout: nobody can say who else changed files
        case parentCheckout               // a sub-agent in the checkout of its chat: the changes are said there
        case end                          // nobody looked at the checkout after it stopped
        case followed                     // another chat began there before anybody had looked, so the end is no longer only this one's
        case wentOn                       // the chat wrote more after its end was looked at. `changes` holds what was there until then
        case compare                      // git could not compare the two
        case noFolder                     // no checkout, or one that is not looked at, such as on another drive
        case commits                      // a commit command gave no number back
        case tests                        // more tests ran than could be followed, or their result was cut
        case older                        // its beginning was read before cards were made, so what came of it then is not here
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .older }
    }
    /// `at`: when it was looked at, or when the chat itself said it (`told`).
    public struct Start: Codable, Sendable, Hashable {
        public var at: Date, head: String?, branch: String?, uncommitted: Int?, told: Bool
        public init(at: Date, head: String? = nil, branch: String? = nil, uncommitted: Int? = nil, told: Bool = false) { self.at = at; self.head = head; self.branch = branch; self.uncommitted = uncommitted; self.told = told }
    }
    /// From the start to the end of the work, committed or not. `uncommitted`: files left changed at the end.
    public struct Changes: Codable, Sendable, Hashable {
        public var at: Date, head: String?, uncommitted: Int?, files: Int?, added: Int?, removed: Int?
        public init(at: Date, head: String? = nil, uncommitted: Int? = nil, files: Int? = nil, added: Int? = nil, removed: Int? = nil) { self.at = at; self.head = head; self.uncommitted = uncommitted; self.files = files; self.added = added; self.removed = removed }
    }
    /// `paths` are asked of git when the card is opened, and kept nowhere. nil: not asked, or not found.
    public struct Commit: Codable, Sendable, Hashable, Identifiable {
        public var sha: String, at: Date?, files: Int?, added: Int?, removed: Int?, paths: [String]?
        public var id: String { sha }
        public init(sha: String, at: Date? = nil, files: Int? = nil, added: Int? = nil, removed: Int? = nil, paths: [String]? = nil) { self.sha = sha; self.at = at; self.files = files; self.added = added; self.removed = removed; self.paths = paths }
    }
    public enum Family: Int, Codable, Sendable, CaseIterable { case other = 0, swiftTesting = 1, xctest = 2, pytest = 3, cargo = 4, javascript = 5, go = 6
        public init(from d: Decoder) throws { self = Self(rawValue: (try? d.singleValueContainer().decode(Int.self)) ?? 0) ?? .other } }
    public enum Result: Int, Codable, Sendable { case unknown = 0, passed = 1, failed = 2
        public init(from d: Decoder) throws { self = Self(rawValue: (try? d.singleValueContainer().decode(Int.self)) ?? 0) ?? .unknown } }
    /// One command that ran tests. Counts only where the tool wrote them: a command that merely succeeded has none.
    public struct Test: Codable, Sendable, Hashable, Identifiable {
        public var id: Int, at: Date?, family: Family, result: Result, ran: Int?, passed: Int?, failed: Int?, skipped: Int?
        public init(id: Int, at: Date?, family: Family, result: Result, ran: Int? = nil, passed: Int? = nil, failed: Int? = nil, skipped: Int? = nil) { self.id = id; self.at = at; self.family = family; self.result = result; self.ran = ran; self.passed = passed; self.failed = failed; self.skipped = skipped }
    }
    /// A file of rules or a skill that was really given to this chat. `mark` is the same for the same words.
    public struct Rule: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: Int, Codable, Sendable { case other = 0, user = 1, project = 2, memory = 3, agents = 4, skill = 5
            public init(from d: Decoder) throws { self = Self(rawValue: (try? d.singleValueContainer().decode(Int.self)) ?? 0) ?? .other } }
        public var mark: String, kind: Kind, name: String?, bytes: Int, at: Date
        public var id: String { mark }
        public init(mark: String, kind: Kind, name: String? = nil, bytes: Int, at: Date) { self.mark = mark; self.kind = kind; self.name = name; self.bytes = bytes; self.at = at }
    }

    public var id: String                 // MAC/RUN, as in RunFact.id
    public var words: RunWords?           // as `run-words` gives them
    public var start: Start?, changes: Changes?
    public var commits: [Commit] = [], tests: [Test] = [], rules: [Rule] = []       // oldest first, `tests` the newest `limit`
    public var testsInAll = 0, testsPassed = 0, testsFailed = 0                     // commands, over the whole chat
    public var gaps: [Gap] = []
    public var next: Int?                 // give it as `after` for the older tests
    public init(id: String) { self.id = id }
    public static let page = 50
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol JobCarding: Sendable {
    /// `run`: as in RunFact.run. nil: that chat is not known here. `after`: only tests before this one. `git`: names the files of its commits.
    func jobCard(_ run: String, after: Int?, limit: Int, git: (any CheckoutLooking)?) async throws -> JobCard?
}

/// What git said of a checkout at one moment. `files`, `added` and `removed` are against the commit it was asked to compare with.
public struct CheckoutLook: Sendable, Equatable {
    public var head: String?, branch: String?, uncommitted: Int?, files: Int?, added: Int?, removed: Int?
    public init(head: String? = nil, branch: String? = nil, uncommitted: Int? = nil, files: Int? = nil, added: Int? = nil, removed: Int? = nil) { self.head = head; self.branch = branch; self.uncommitted = uncommitted; self.files = files; self.added = added; self.removed = removed }
}
/// Git behind GitLook's walls, one at a time. nil: it was not read, which is never taken for "nothing changed".
public protocol CheckoutLooking: Sendable {
    /// `folder`: the top of a checkout. `since`: a complete commit id to compare the files with as they are now. nil compares nothing.
    func look(checkout folder: String, since: String?) async -> CheckoutLook?
    /// The files of these commits, at most 100 names for each. A commit that is not in this repository is left out.
    func files(of commits: [String], in folder: String) async -> [JobCard.Commit]
}
/// A history that wants to know how a checkout stands when a chat begins and after it stopped.
public protocol CheckoutAsking: Sendable { func looksAt(checkouts git: any CheckoutLooking) async }
