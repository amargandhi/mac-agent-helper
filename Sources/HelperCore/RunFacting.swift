import Foundation

// Asking for the joined record of runs (RunFact.swift), its totals, and what one Mac tells another about its runs.

/// Counts and tokens of a query. Tokens are those used inside the period, so they are the same as `usage` gives for it, sub-agents included.
/// A chat is one the person or another program started. Its sub-agents are counted beside it, never as chats.
public struct RunFactSummary: Codable, Sendable {
    public struct Row: Codable, Sendable, Identifiable, Hashable {
        public var id: String                           // "" is what could not be told. For `days` the start of the day, for `stops` a RunStop
        public var title: String?                       // the account's or the Mac's own name, filled in by the helper
        public var chats: Int, subagents: Int
        /// Of the runs in this row whose tokens are known. nil when that is none of them: nothing is known then, which is not 0.
        public var requests: Int?, tokens: RunTokens?, usd: Double?
        /// How many runs of this row, sub-agents too, have no count. Their tokens are in none of the figures.
        public var notCounted: Int?
        /// Some of the tokens have no known price or were not counted, so `usd` is the least it can be.
        public var usdPartial: Bool?
        public init(id: String, chats: Int = 0, subagents: Int = 0, requests: Int? = nil, tokens: RunTokens? = nil) { self.id = id; self.chats = chats; self.subagents = subagents; self.requests = requests; self.tokens = tokens }
    }
    public var from: Date, to: Date, zone: String
    public var total: Row
    public var notCounted: Int                          // runs in it whose tokens are not known. They are in the counts, and nothing is in the tokens for them
    public var days: [Row], apps: [Row], models: [Row], accounts: [Row], projects: [Row], macs: [Row], stops: [Row]     // days oldest first, the others largest first
    public var coverage: FactCoverage
    public init(from: Date, to: Date, zone: String, total: Row, notCounted: Int = 0, coverage: FactCoverage = .init()) { self.from = from; self.to = to; self.zone = zone; self.total = total; self.notCounted = notCounted; days = []; apps = []; models = []; accounts = []; projects = []; macs = []; stops = []; self.coverage = coverage }
}

/// What must be known from outside to answer: the accounts as this Mac names them, the prices, and the other Macs.
public struct RunFactAsk: Sendable {
    public var aliases: [UsageAlias]?, prices: PriceBook?, macs: [String: String], titles: Bool, zone: String?
    public init(aliases: [UsageAlias]? = nil, prices: PriceBook? = nil, macs: [String: String] = [:], titles: Bool = false, zone: String? = nil) { self.aliases = aliases; self.prices = prices; self.macs = macs; self.titles = titles; self.zone = zone }
}
/// Limits and the Mac's state during a run, from the readings this Mac kept. nil or empty: nobody read them then.
public protocol RunReadings: Sendable {
    func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit]
    func macDuring(from: Date, to: Date) async -> RunMac?
    func appVersion(_ app: String, at: Date) async -> String?
}
public extension RunReadings {
    func appVersion(_ app: String, at: Date) async -> String? { nil }
}
/// Runs one Mac tells another about, each as one line of JSON: numbers, names and ids. Never a title, an email or a path.
public struct RunNotePage: Codable, Sendable {
    public var book: String, notes: [String], next: Int, more: Bool
    public var to: Date?, complete: Bool                // when that Mac last joined its runs, and whether all its older chats have been read for this
    public init(book: String, notes: [String], next: Int, more: Bool, to: Date?, complete: Bool) { self.book = book; self.notes = notes; self.next = next; self.more = more; self.to = to; self.complete = complete }
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol RunFacting: Sendable {
    /// One page, newest first. Every filter and the paging work in the database.
    func runFacts(_ q: RunQuery, _ ask: RunFactAsk) async throws -> RunFactPage
    func runFactSummary(_ q: RunQuery, _ ask: RunFactAsk) async throws -> RunFactSummary
    /// Joins again the runs that changed. True when some are left for the next time.
    @discardableResult func joinRuns(_ readings: RunReadings?, deadline: TimeInterval) async -> Bool
    func runNotes(after cursor: Int, book: String?, limit: Int) async throws -> RunNotePage
    /// To be called before `runNotes`: takes in the chats that ended since the last joining, for a moment. `all`: those at work too, for somebody who looks.
    func joinForOthers(all: Bool) async
    func runNotesCursor(of mac: String) async throws -> (book: String?, cursor: Int)
    func addRunNotes(_ page: RunNotePage, from mac: String, now: Date) async throws
    /// The seconds since that Mac last told of its runs. nil: not since the helper started.
    func runsHeard(of mac: String) async -> TimeInterval?
}
extension RunFacting {
    public func runFacts(_ q: RunQuery) async throws -> RunFactPage { try await runFacts(q, .init()) }
    public func joinForOthers(all: Bool) async {}
    public func runsHeard(of mac: String) async -> TimeInterval? { nil }
}

public protocol CatchingUp: Sendable {
    func catchUp(_ readings: RunReadings?, share: Double, slice: TimeInterval) async -> Bool
    func backlog() async -> Backlog?
}
public struct Backlog: Codable, Sendable, Hashable {
    public var files: Int, counted: Int, searchable: Int, toJoin: Int
    public var isLeft: Bool
    public init(files: Int, counted: Int, searchable: Int, toJoin: Int, isLeft: Bool) {
        self.files = files; self.counted = counted; self.searchable = searchable; self.toJoin = toJoin; self.isLeft = isLeft
    }
}
