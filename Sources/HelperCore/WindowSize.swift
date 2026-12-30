import Foundation

/// How much one full short window (5 hours) of a plan holds, learned from windows that were used up in the past. Facts and codes only: what is said to a person is written elsewhere.
///
/// Work is counted in list-price dollars at ordinary counting, with `WindowWeights`: only a scale, never money.
public struct WindowWeights: Codable, Sendable, Hashable {
    public var read: Double, write: Double, output: Double            // against list price; new input counts 1
    public var models: [String: Double]                              // a part of a model's id: how many times its list price it counts. Others count 1
    public init(read: Double, write: Double, output: Double, models: [String: Double]) { self.read = read; self.write = write; self.output = output; self.models = models }
    public func model(_ id: String) -> Double { models.first { id.contains($0.key) }?.value ?? 1 }
}

/// A chat that its own record says was stopped by a limit, with the reset it named. No text, no account.
public struct WindowStop: Codable, Sendable, Hashable {
    public var chat: String, at: Date, resetsAt: Date, kind: String   // the provider's own word: five_hour, seven_day, …
    public init(chat: String, at: Date, resetsAt: Date, kind: String) { self.chat = chat; self.at = at; self.resetsAt = resetsAt; self.kind = kind }
}
public struct WindowStopsPage: Codable, Sendable {
    public var stops: [WindowStop], complete: Bool                    // false: older chats of this Mac are still to be read
    public init(stops: [WindowStop], complete: Bool) { self.stops = stops; self.complete = complete }
}

/// One window that was used up. `low` is the work of chats that were stopped by it, `high` adds chats that ended before the stop on the same Macs and may have been on another account.
public struct WindowSample: Codable, Sendable, Hashable {
    public var resetsAt: Date, hitAt: Date, low: Double, high: Double, offer: Double, account: String?   // `offer`: how much of the work counted then, 0.5 in a half-counting offer
    public init(resetsAt: Date, hitAt: Date, low: Double, high: Double, offer: Double, account: String?) { self.resetsAt = resetsAt; self.hitAt = hitAt; self.low = low; self.high = high; self.offer = offer; self.account = account }
    public var isClean: Bool { high > 0 && low / high >= 0.85 }
    public var size: Double { (low + high) / 2 * offer }              // at ordinary counting
}

/// What one job of a kind takes, from chats of the past. `kind`: `chat` is a whole chat with its sub-agents, `agent` is one sub-agent's run.
public struct JobSize: Codable, Sendable, Hashable {
    public struct Tokens: Codable, Sendable, Hashable {
        public var newInput: Double, cacheRead: Double, cacheWrite: Double, output: Double
        public init(newInput: Double, cacheRead: Double, cacheWrite: Double, output: Double) { self.newInput = newInput; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output }
        public var cachedShare: Double? { let input = newInput + cacheRead + cacheWrite; return input > 0 ? cacheRead / input : nil }
        private enum Share: CodingKey { case cachedShare }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self), share = encoder.container(keyedBy: Share.self)
            try c.encode(newInput, forKey: .newInput); try c.encode(cacheRead, forKey: .cacheRead)
            try c.encode(cacheWrite, forKey: .cacheWrite); try c.encode(output, forKey: .output)
            try share.encode(cachedShare, forKey: .cachedShare)
        }
    }
    public var kind: String, provider: Provider, model: String, effort: String?, speed: String, count: Int, tokens: Tokens
    public var mean: Double, low: Double, middle: Double, high: Double   // work at ordinary counting: mean, and the 10th, 50th and 90th of a hundred
    public var spread: Double                                            // standard deviation
    public var otherModels: Double?                                      // share of the work, 0...1, that other models than `model` did in these jobs, as sub-agents may. nil: not worked out
    public var hour: Double?                                             // work in one active hour of one agent. nil: under 15 runs of 10 minutes or more
    public init(kind: String, provider: Provider, model: String, effort: String?, speed: String, count: Int, tokens: Tokens, mean: Double, low: Double, middle: Double, high: Double, spread: Double, hour: Double?, otherModels: Double? = nil) { self.otherModels = otherModels; self.kind = kind; self.provider = provider; self.model = model; self.effort = effort; self.speed = speed; self.count = count; self.tokens = tokens; self.mean = mean; self.low = low; self.middle = middle; self.high = high; self.spread = spread; self.hour = hour }
}

public struct WindowFacts: Codable, Sendable {
    public var samples: [WindowSample], jobs: [JobSize]
    public init(samples: [WindowSample], jobs: [JobSize]) { self.samples = samples; self.jobs = jobs }
}

/// Reads and learns from this Mac's database. HistoryKit.HistoryEngine.
public protocol WindowReading: Sendable {
    /// Reads old chats for stops, a little at a time, and only what is new after that. True: nothing is left to read.
    func readStops(deadline: TimeInterval) async -> Bool
    func stops() async throws -> WindowStopsPage
    /// `others`: the stops of the other Macs, by Mac. Their requests are in the database already.
    func windowFacts(others: [String: [WindowStop]], prices: any PriceBook, now: Date) async throws -> WindowFacts
}

/// The answer to `capacity`: one for each account asked for.
public struct Capacity: Codable, Sendable {
    public enum Why: String, Codable, Sendable { case notEnoughRead, noWindow, noReading, oldReading, noPrice, readingPast }
    public enum Basis: String, Codable, Sendable { case account, allAccounts }
    public struct Size: Codable, Sendable { public var work: Double, low: Double, high: Double, windows: Int, missing: Int, basis: Basis
        public init(work: Double, low: Double, high: Double, windows: Int, missing: Int = 0, basis: Basis) { self.work = work; self.low = low; self.high = high; self.windows = windows; self.missing = missing; self.basis = basis } }
    public struct Range: Codable, Sendable, Hashable { public var middle: Double, low: Double, high: Double; public init(middle: Double, low: Double, high: Double) { self.middle = middle; self.low = low; self.high = high } }
    public struct Account: Codable, Sendable { public var account: String, name: String?, why: Why?, size: Size?, used: Double?, left: Range?, resetsAt: Date?, offer: Double, weekLeft: Double?, weekResetsAt: Date?, weekPerWindow: Range?
        public var jobsFull: Range?, jobsLeft: Range?            // typical jobs in a full window from now, and in what is left of this one
        public init(account: String, name: String?, offer: Double) { self.account = account; self.name = name; self.offer = offer } }
    /// One part of a split: this many jobs on this account between these times.
    public struct Part: Codable, Sendable, Hashable { public var account: String, from: Date, until: Date, jobs: Int; public init(account: String, from: Date, until: Date, jobs: Int) { self.account = account; self.from = from; self.until = until; self.jobs = jobs } }
    public struct Plan: Codable, Sendable { public var jobs: Int, parts: [Part], notPlaced: Int, doneBy: Date?; public init(jobs: Int, parts: [Part], notPlaced: Int, doneBy: Date?) { self.jobs = jobs; self.parts = parts; self.notPlaced = notPlaced; self.doneBy = doneBy } }
    public struct Other: Codable, Sendable {
        public var job: JobSize, windows: Range?, times: Double?, compared: String
        public init(job: JobSize, windows: Range?, times: Double?) { self.job = job; self.windows = windows; self.times = times; compared = "runsAtThisEffort" }
    }
    public var speed: String?, jobs: Int?, chosen: [String] = [], takes: Range?, others: [Other] = []
    public var at: Date, provider: Provider, model: String?, effort: String?, kind: String, job: JobSize?, why: Why?, accounts: [Account], plan: Plan?, unknown: [String]
    public init(at: Date, provider: Provider, model: String?, effort: String?, kind: String) { self.at = at; self.provider = provider; self.model = model; self.effort = effort; self.kind = kind; job = nil; why = nil; accounts = []; plan = nil; unknown = [] }
}
