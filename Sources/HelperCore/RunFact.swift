import Foundation

// One run of an agent, joined with the account, model, app, project, limits and Mac it had at the time.
// Numbers and names only: no email, path, command, file name or word of a chat. nil always means "not known", never zero.

/// Which account a run used, and how that is known.
public enum AccountProof: String, Codable, Sendable { case session, folder, stated, mixed, unknown
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
/// How a run ended, in the tool's own record. `open` is still going or was left. It is not a judgement of the work.
public enum RunStop: String, Codable, Sendable { case finished, limit, error, interrupted, open, unknown
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }

public struct RunModel: Codable, Sendable, Hashable { public var id: String; public var requests: Int; public var tokens: Int
    public init(id: String, requests: Int, tokens: Int) { self.id = id; self.requests = requests; self.tokens = tokens } }
/// Requests that shared a model, effort, speed and tier.
public struct RunUse: Codable, Sendable, Hashable {
    public var model: String?, modelTold: Bool?, effort: String?, effortHow: String?, speed: String?, tier: String?, fast: Bool?
    public var requests: Int, input: Int?, cacheRead: Int?, cacheWrite: Int?, cacheWrite5m: Int?, cacheWrite1h: Int?, output: Int?, thinking: Int?, cacheMisses: Int?
    public init(requests: Int) { self.requests = requests }
}
/// Tokens of the whole run, never only the part inside a period that was asked for. A sub-agent's own are not in its parent's.
public struct RunTokens: Codable, Sendable, Hashable {
    public var input: Int, cacheRead: Int, cacheWrite: Int, output: Int; public var thinking: Int?
    public var total: Int { input + cacheRead + cacheWrite + output }
    public init(input: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int = 0, thinking: Int? = nil) { self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output; self.thinking = thinking }
}
/// Counts from the tool's own lines. Names of tools only, never what was passed to them or came back.
public struct RunTools: Codable, Sendable, Hashable {
    public var used: Int, failed: Int, filesChanged: Int?, linesAdded: Int?, linesRemoved: Int?, byTool: [String: Int]
    public init(used: Int = 0, failed: Int = 0, filesChanged: Int? = nil, linesAdded: Int? = nil, linesRemoved: Int? = nil, byTool: [String: Int] = [:]) { self.used = used; self.failed = failed; self.filesChanged = filesChanged; self.linesAdded = linesAdded; self.linesRemoved = linesRemoved; self.byTool = byTool }
}
/// One limit of the account around a run. The change belongs to the account, not to the run: other work shares it.
public struct RunLimit: Codable, Sendable, Hashable {
    public var account: String, window: String          // AccountUsage.id and LimitWindow.id
    public var before: Double?, beforeAt: Date?, after: Double?, afterAt: Date?, resetsAt: Date?
    public var reset: Bool?                             // it was reset during the run, so before and after cannot be compared
    public var others: Int?                             // other runs on this account at the same time. nil = not known
    public init(account: String, window: String, before: Double? = nil, beforeAt: Date? = nil, after: Double? = nil, afterAt: Date? = nil, resetsAt: Date? = nil, reset: Bool? = nil, others: Int? = nil) { self.account = account; self.window = window; self.before = before; self.beforeAt = beforeAt; self.after = after; self.afterAt = afterAt; self.resetsAt = resetsAt; self.reset = reset; self.others = others }
}
/// What the whole Mac was doing during a run, other work included.
public struct RunMac: Codable, Sendable, Hashable {
    public var covered: Double?                         // 0...1, the share of the run that has readings
    public var cpuAverage: Double?, cpuMost: Double?, pressureMost: Double?, heatMost: Double?, swapMostBytes: Double?, agentsMost: Int?, noRoomSeconds: Double?
    public var power: String?, network: String?         // "mains", "battery", "both"; "Wi-Fi", "Ethernet"
    public init() {}
}
public struct RunAccount: Codable, Sendable, Hashable { public var id: String, requests: Int, tokens: Int; public init(id: String, requests: Int, tokens: Int) { self.id = id; self.requests = requests; self.tokens = tokens } }
public struct RunFact: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(mac ?? "unknown")/\(run)" }     // what a review points to
    public var mac: String?                             // the Mac that did the work. nil = two Macs have an equal claim to a copied chat
    public var run: String, chat: String?, parent: String?     // `parent` is set for a sub-agent: the run that started it
    public var provider: Provider, models: [RunModel], chosenModel: String?, effort: String?
    public var uses: [RunUse]?
    public var engine: String?, appHow: String?, route: String?
    public var app: String?, appWord: String?, appVersion: String?, toolVersion: String?   // "T3 Code"; the tool's own word; the app's version; the version of Claude Code or Codex
    public var account: String?, accountProof: AccountProof    // known for all of it, or with `mixed` the main one. nil when any part has none
    public var accountFrom: String?
    public var accounts: [RunAccount]?                  // what each used, "" for the part whose account is not known. nil = one account, or an older version
    public var project: String?
    public var started: Date?, lastRequest: Date?, ended: Date?
    public var turns: Int?, ownerPrompts: Int?, activeSeconds: Double?     // a gap of over ten minutes is not work
    public var tokens: RunTokens?, requests: Int?, tools: RunTools?
    public var stop: RunStop, stopAt: Date?
    public var subagents: Int?                          // how many it started that are known. nil = not counted, or this is one
    public var claim: String?, verdict: String?         // verdict is read only for compatibility with older helpers
    public var limits: [RunLimit], load: RunMac?
    public var startedBy: RunStarter?                   // the chat that started this one through another program, whatever its provider or Mac. nil = none is known. Not a sub-agent: see `parent`
    public var startedOthers: Int?                      // how many chats it started so. nil = none that is known
    public var halts: RunHalts?                         // when it waited for its person or was ended from outside, as the program around it wrote it down. nil = nothing was, or nobody did
    public var saved: Bool?                             // a checked copy of its chat exists. nil = saving is off or not known
    public var usd: Double?, usdPartial: Bool?          // the whole run at API prices, worked out for each answer. Partial: some of its tokens have no known price
    public init(mac: String?, run: String, provider: Provider, models: [RunModel] = [], accountProof: AccountProof = .unknown, stop: RunStop = .unknown, limits: [RunLimit] = []) { self.mac = mac; self.run = run; self.provider = provider; self.models = models; self.accountProof = accountProof; self.stop = stop; self.limits = limits }
}
/// One period of one account's limit, written as readings arrive so that a peak or a reset is never lost.
public struct LimitPeriod: Codable, Sendable, Hashable, Identifiable {
    public var source: String?, mixed: Bool?
    public var id: String { (source.map { $0 + "/" } ?? "") + "\(account)/\(window)/\(Int((resetsAt ?? from).timeIntervalSince1970))" }
    public var account: String, window: String, from: Date, resetsAt: Date?
    public var most: Double?, last: Double?, lastAt: Date?, first80: Date?, first95: Date?, first100: Date?, hoursFull: Double?
    public var complete: Bool                           // read from near its start until near its reset. When false, "left unused" is not known
    public init(account: String, window: String, from: Date, resetsAt: Date?, complete: Bool = false) { self.account = account; self.window = window; self.from = from; self.resetsAt = resetsAt; self.complete = complete }
}
/// What a Mac was, from one date to the next change.
public struct MacSpec: Codable, Sendable, Hashable { public var mac: String, from: Date, until: Date?, modelCode: String?, chip: String?, cores: Int?, memoryBytes: Int64?, os: String?
    public init(mac: String, from: Date) { self.mac = mac; self.from = from } }
/// An agent app, a command or a developer tool installed on a Mac. Read from the app's own Info.plist or the tool's own version answer.
public struct ToolVersion: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case app, command, developer }
    public var id: String, title: String, version: String, build: String?, kind: String, running: Bool?, selected: Bool?   // `selected`: the Xcode that xcode-select uses. An empty `version`: installed, but its version could not be read
    public var ssh: Bool? = nil                         // for a command: does one sent over SSH find this copy? nil = not known, not a command, or an older version
    public init(id: String, title: String, version: String, build: String? = nil, kind: Kind, running: Bool? = nil, selected: Bool? = nil) { self.id = id; self.title = title; self.version = version; self.build = build; self.kind = kind.rawValue; self.running = running; self.selected = selected }
}

// MARK: Asking
public struct RunQuery: Codable, Sendable, Hashable { public var from: Date, to: Date; public var mac: String?, account: String?, provider: String?, model: String?, app: String?, project: String?, stop: String?, parent: String?, startedBy: String?, runs: [String]?; public var subagents: Bool; public var uses: Bool?, branch: Bool?; public var after: String?, limit: Int
    public init(from: Date, to: Date, subagents: Bool = false, limit: Int = 200) { self.from = from; self.to = to; self.subagents = subagents; self.limit = limit } }
/// How much of the answer is really known, so nobody takes a gap for a fact.
public struct FactCoverage: Codable, Sendable, Hashable {
    public struct MacPart: Codable, Sendable, Hashable { public var mac: String, title: String, to: Date?, complete: Bool; public init(mac: String, title: String, to: Date?, complete: Bool) { self.mac = mac; self.title = title; self.to = to; self.complete = complete } }
    public var macs: [MacPart]; public var accountKnown: Double?, stopKnown: Double?, limitsSince: Date?, macStateSince: Date?
    public init(macs: [MacPart] = []) { self.macs = macs }
}
public struct RunFactPage: Codable, Sendable { public var runs: [RunFact]; public var next: String?; public var total: Int?; public var coverage: FactCoverage
    /// Run ID: its title. For the person's own window, from this Mac or from one of theirs that its app asked. Never saved from another Mac, and never in an export unless asked for.
    public var titles: [String: String]?
    /// The runs among them whose title somebody gave here, so it can be taken back. nil: none, or no titles were asked for.
    public var named: [String]? = nil
    /// The first run of this page with everything it started. Only when `branch` was asked for.
    public var branch: RunBranch? = nil
    public init(runs: [RunFact], next: String? = nil, total: Int? = nil, coverage: FactCoverage = .init(), titles: [String: String]? = nil) { self.runs = runs; self.next = next; self.total = total; self.coverage = coverage; self.titles = titles } }

// MARK: A run and what it started
/// One run with its sub-agents, and theirs, each counted once. Who started whom is what the tools wrote down and never a guess from the times.
public struct RunBranch: Codable, Sendable, Hashable {
    /// What several runs used together. The cost is added up before anything is rounded.
    public struct Sum: Codable, Sendable, Hashable {
        public var runs: Int, tokens: Int, cost: UsageCost
        public var notCounted: Int                      // of the runs, those whose tokens are not known. Nothing in `tokens` stands for them
        public init(runs: Int = 0, tokens: Int = 0, cost: UsageCost = .init(), notCounted: Int = 0) { self.runs = runs; self.tokens = tokens; self.cost = cost; self.notCounted = notCounted }
        public static func += (a: inout Self, b: Self) { a.runs += b.runs; a.tokens += b.tokens; a.cost += b.cost; a.notCounted += b.notCounted }
        /// nil when not one of them was counted.
        public var known: Int? { runs > notCounted ? tokens : nil }
    }
    public struct Node: Codable, Sendable, Hashable, Identifiable {
        public var id: String { "\(mac ?? "unknown")/\(run)" }
        public var mac: String?, run: String
        public var parent: String?                      // the `id` of the run that started it. nil for the first one, and for one with `isLoose`
        /// It belongs to this chat, and which of its agents started it is not known.
        public var isLoose: Bool?
        public var provider: Provider, model: String?, models: Int, effort: String?, app: String?, stop: RunStop, claim: String?
        public var started: Date?, last: Date?
        public var own: Sum                             // this run alone
        public var whole: Sum?                          // with everything it started. nil: it started none
        public init(mac: String?, run: String, provider: Provider, parent: String? = nil, model: String? = nil, models: Int = 0, stop: RunStop = .unknown, own: Sum = .init(runs: 1)) { self.mac = mac; self.run = run; self.provider = provider; self.parent = parent; self.model = model; self.models = models; self.stop = stop; self.own = own }
    }
    /// The run itself first, then each one after the one that started it, the oldest first. What is loose comes last.
    public var nodes: [Node]
    public var total: Sum                               // of all of them, also those that are not listed
    public var left: Int?                               // so many more are in the total and not in the list
    public init(nodes: [Node], total: Sum, left: Int? = nil) { self.nodes = nodes; self.total = total; self.left = left }
    public static let most = 1000
}

// MARK: Reviews
/// A review an agent or the person saved, with the runs it rests on.
public struct SavedReview: Codable, Sendable, Identifiable, Hashable {
    public struct Finding: Codable, Sendable, Identifiable, Hashable {
        public enum Answer: String, Codable, Sendable { case agreed, notUseful = "not_useful", done }
        public var id: String, claim: String, suggestion: String?, evidence: [String]    // "run:MAC/ID", "limit:ID", "mac:ID"
        public var answer: String?, answeredAt: Date?
        public init(id: String, claim: String, suggestion: String? = nil, evidence: [String]) { self.id = id; self.claim = claim; self.suggestion = suggestion; self.evidence = evidence }
    }
    public var id: String, at: Date, title: String, by: String, from: Date, to: Date, project: String?, summary: String?, findings: [Finding]
    public init(id: String, at: Date, title: String, by: String, from: Date, to: Date, project: String? = nil, summary: String? = nil, findings: [Finding]) { self.id = id; self.at = at; self.title = title; self.by = by; self.from = from; self.to = to; self.project = project; self.summary = summary; self.findings = findings }
}
