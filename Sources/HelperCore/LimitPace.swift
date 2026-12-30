import Foundation

/// How fast one limit of an account is used, and what that means for its reset. Facts only: what is said to a person is written elsewhere.
/// `pace × hours to the reset` is always what `leftAtReset` is worked out from, so no two figures here can disagree.
public struct LimitPace: Codable, Sendable, Hashable {
    /// Open words, so a newer Mac can send one that an older one does not know.
    public struct Code: RawRepresentable, Codable, Sendable, Hashable { public var rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
        public static let usedUp = Code(rawValue: "usedUp"), idle = Code(rawValue: "idle"), settling = Code(rawValue: "settling"), willUse = Code(rawValue: "willUse"), onPace = Code(rawValue: "onPace"),
                          short = Code(rawValue: "short"), willNotUse = Code(rawValue: "willNotUse"), unknown = Code(rawValue: "unknown") }
    public enum Why: String, Codable, Sendable { case noReading, oldReading, noReset, notLearned, unseenWork, countBehind, noTokens, tooFar }
    public enum Basis: String, Codable, Sendable { case live, usual }             // which has the larger part in `pace`
    public enum Source: String, Codable, Sendable { case tokens, readings }       // tokens and the learned tokens for 1%, or the provider's percentages alone
    public enum Confidence: String, Codable, Sendable { case good, fair, low }
    public var windowID: String
    public var code: Code
    public var why: Why? = nil                       // only with `unknown`
    public var at: Date                              // when it was worked out
    public var readAt: Date? = nil                   // the provider's last figure it stands on
    public var usedNow: Double? = nil                // that figure and what was used since, 0...100
    public var left: Double? = nil
    public var resetsAt: Date? = nil
    public var pace: Double? = nil, paceLow: Double? = nil, paceHigh: Double? = nil                          // percent an hour from now to the reset. nil is not known; 0 is a real zero
    public var needed: Double? = nil                 // percent an hour that would use it all
    public var times: Double? = nil                  // needed ÷ pace
    public var leftAtReset: Double? = nil, leftLow: Double? = nil, leftHigh: Double? = nil
    public var allUsedAt: Date? = nil                // when it would be all used, if before the reset
    public var settlesAt: Date? = nil                // only with `settling`
    public var basis: Basis? = nil, source: Source? = nil, confidence: Confidence? = nil
    public var turnsAt: Date? = nil                  // before the reset the same work starts to take more or less: an offer begins or ends. `pace` is the average to the reset, over both parts
    public var turnsBy: Double? = nil                // times as much from then on
    public var share: LimitShare? = nil              // at readAt, only on a current local request
    public var cappedBy: String? = nil               // another limit of this account that is used up and resets later than now
    public var reset: LimitReset? = nil              // the last new period of this limit that was seen, once for each period. nil: none was, or an older version
    public var burn: LimitBurn? = nil                // what two readings say was used between them. Only the provider's own percentages, never `usedNow`
    public init(windowID: String, code: Code, at: Date) { self.windowID = windowID; self.code = code; self.at = at }
}

/// "Used so much between this reading and that one", from the provider's own percentages of one period. The two readings are facts. When the limit would be
/// reached is an estimate, and only there when at least three readings of the same period support it.
public struct LimitBurn: Codable, Sendable, Hashable {
    public struct Point: Codable, Sendable, Hashable { public var at: Date, used: Double; public init(at: Date, used: Double) { self.at = at; self.used = used } }
    /// Why there is no estimate. An open word: `few` readings, `flat`, `lasts` to the reset, `full`, `noReset`, `old` readings.
    public struct Why: RawRepresentable, Codable, Sendable, Hashable { public var rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
        public static let few = Why(rawValue: "few"), flat = Why(rawValue: "flat"), lasts = Why(rawValue: "lasts"), full = Why(rawValue: "full"), noReset = Why(rawValue: "noReset"), old = Why(rawValue: "old") }
    public var windowID: String
    public var points: Double                        // used from the first to the last of `readings`
    public var readings: [Point]                     // oldest first, at least two, all of one period. Their times are how old they are
    public var fullEarliest: Date? = nil, fullLatest: Date? = nil     // the estimate. No `fullLatest`: at the slowest that fits the readings it lasts to the reset
    public var why: Why? = nil                       // only without an estimate
    public var from: Date { readings.first!.at }
    public var to: Date { readings.last!.at }
    public var minutes: Double { to.timeIntervalSince(from) / 60 }
    /// Percent an hour between the first and the last.
    public var perHour: Double { minutes > 0 ? points / minutes * 60 : 0 }

    /// Not further back than this, so it is what goes on now.
    static let back = 35 * 60.0, most = 12
    init(windowID: String, readings: [Point]) { self.windowID = windowID; self.readings = readings; points = max(0, readings.last!.used - readings.first!.used) }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        windowID = try c.decode(String.self, forKey: .windowID); points = try c.decode(Double.self, forKey: .points); readings = try c.decode([Point].self, forKey: .readings)
        fullEarliest = try c.decodeIfPresent(Date.self, forKey: .fullEarliest); fullLatest = try c.decodeIfPresent(Date.self, forKey: .fullLatest); why = try c.decodeIfPresent(Why.self, forKey: .why)
        guard readings.count >= 2 else { throw DecodingError.dataCorruptedError(forKey: .readings, in: c, debugDescription: "It takes two readings.") }
    }

    /// `points`: what was read of this limit, oldest first, with an empty one for a check that gave nothing. nil without two readings of the period that goes on.
    public static func work(_ w: LimitWindow, readAt: Date, points: [SeriesPoint], now: Date) -> LimitBurn? {
        guard let used = w.usedPercent, used.isFinite, w.isCurrent(at: now), readAt <= now else { return nil }
        var from = readAt.addingTimeInterval(-back)
        if let r = w.resetsAt, let d = w.durationSeconds { from = max(from, r.addingTimeInterval(-d)) }
        var run = [Point(at: readAt, used: used)], whole = true, sure = 1          // newest first; `sure`: those since the last check that gave nothing
        for p in points.reversed() where p.at < readAt.addingTimeInterval(-1) {
            guard p.at >= from else { break }
            guard let v = p.value, v.isFinite else { whole = false; continue }
            // Within one period less is never used, but for the rounding. Before that it was another one, or a mistake.
            guard v <= run.last!.used + 1.5 else { break }
            guard run.last!.at.timeIntervalSince(p.at) >= 1 else { continue }
            run.append(Point(at: p.at, used: v)); if whole { sure += 1 }
        }
        guard run.count >= 2 else { return nil }
        var b = LimitBurn(windowID: w.id, readings: thin(run.reversed()))
        let base = Array(run.prefix(sure).reversed())
        guard used < 100 else { b.why = .full; return b }
        guard now.timeIntervalSince(readAt) <= 1200 else { b.why = .old; return b }
        guard let reset = w.resetsAt else { b.why = .noReset; return b }
        guard base.count >= 3, readAt.timeIntervalSince(base[0].at) >= 240 else { b.why = .few; return b }
        // Whole-number meters can be a point out over the span; exact ones by a tenth.
        let slack = base.allSatisfy { $0.used == $0.used.rounded() } ? 1.0 : 0.1, span = readAt.timeIntervalSince(base[0].at), rise = used - base[0].used
        guard rise > slack else { b.why = .flat; return b }
        var rates = [(rise - slack) / span, (rise + slack) / span]
        if let half = base.first(where: { $0.at >= base[0].at.addingTimeInterval(span / 2) }), half.at < readAt, half.at > base[0].at { rates += [(half.used - base[0].used) / half.at.timeIntervalSince(base[0].at), (used - half.used) / readAt.timeIntervalSince(half.at)] }
        func full(_ rate: Double) -> Date { readAt.addingTimeInterval((100 - used) / rate) }
        guard full(rise / span) < reset else { b.why = .lasts; return b }
        let slow = rates.min()!; b.fullEarliest = max(now, full(rates.max()!))
        if slow > 0, full(slow) < reset { b.fullLatest = max(now, full(slow)) }
        return b
    }
    /// The first and the last always stay: they are what is said.
    private static func thin(_ all: [Point]) -> [Point] {
        guard all.count > most else { return all }
        return (0..<most).map { all[$0 * (all.count - 1) / (most - 1)] }
    }
}

/// What the pace of one limit is worked out from. No names, no ids.
public struct PaceFacts: Sendable, Hashable {
    /// Percent an hour from requests, by the learned tokens for 1%.
    public struct Tokens: Sendable, Hashable {
        public var sinceReading: Double                  // percent used since `readAt`
        public var last5, last15, last30, last60: Double // percent an hour over the last minutes
        public var lastAt: Date?                         // the newest request
        public var beganAt: Date?                        // when the present work began: the first request after 20 minutes without one. nil: longer ago than was looked at
        public init(sinceReading: Double, last5: Double, last15: Double, last30: Double, last60: Double, lastAt: Date?, beganAt: Date?) { self.sinceReading = sinceReading; self.last5 = last5; self.last15 = last15; self.last30 = last30; self.last60 = last60; self.lastAt = lastAt; self.beganAt = beganAt }
    }
    public var windowID: String
    public var used: Double?, readAt: Date?, resetsAt: Date?, length: Double?
    public var readings: [SeriesPoint]               // the last 90 minutes of this limit, oldest first
    public var usual: Double?                        // percent an hour, average of the last 7 days
    public var tokens: Tokens?
    public var noTokens: LimitPace.Why?              // why there are none
    public var agentsWorking: Int?                   // on every Mac that answers, for this provider. nil: not known
    public var speed: SpeedFacts? = nil, noSpeed: SpeedAdvice.Why? = nil                    // what another speed would use; or why that is not known
    public var size: Double? = nil                   // list price in dollars of ordinary work without an offer that takes 1% of it, as used for `tokens`
    public var spread: ClosedRange<Double>? = nil    // of a size learned elsewhere: how far the figures in `tokens` can be off, 0.8...1.3
    public var turnsAt: Date? = nil, turnsBy: Double? = nil                                 // the first change of an offer after now and before the reset: from then the same work takes so many times as much
    public var sizeMoved: Double? = nil              // the newest stretches need so many times the work of those before: over 1 the provider gave more, under 1 it gave less or there is work elsewhere
    public var beside: Double? = nil                 // the limit rose lately so many times as much as the work counted here explains, 1.1...2. Already in `tokens`
    public init(windowID: String, used: Double?, readAt: Date?, resetsAt: Date?, length: Double?, readings: [SeriesPoint] = [], usual: Double? = nil, tokens: Tokens? = nil, noTokens: LimitPace.Why? = nil, agentsWorking: Int? = nil) { self.windowID = windowID; self.used = used; self.readAt = readAt; self.resetsAt = resetsAt; self.length = length; self.readings = readings; self.usual = usual; self.tokens = tokens; self.noTokens = noTokens; self.agentsWorking = agentsWorking }
}

public struct PaceAsk: Sendable {
    public var account: String, aliases: [UsageAlias]?, provider: Provider, plan: String?, windows: [LimitWindow], readAt: Date?, agentsWorking: Int?
    public var sizes: [LimitSize] = []               // what others learned about these limits. Used before our own
    public init(account: String, aliases: [UsageAlias]?, provider: Provider, plan: String?, windows: [LimitWindow], readAt: Date?, agentsWorking: Int?) { self.account = account; self.aliases = aliases; self.provider = provider; self.plan = plan; self.windows = windows; self.readAt = readAt; self.agentsWorking = agentsWorking }
}
/// Reads the facts from this Mac's database. HistoryKit.HistoryEngine. Only when somebody asks: nothing here runs by itself.
public protocol PaceReading: Sendable { func paceFacts(_ asks: [PaceAsk], prices: any PriceBook, now: Date) async throws -> [String: [PaceFacts]] }

/// Somebody looks at the limits as they change. UsageKit.UsageEngine. Until then Codex's own figures from its chats are looked at every few seconds, and an
/// account in heavy use is asked for as often as is still safe. Without a watcher nothing is different. Say it again to go on; a time that is over ends it.
public protocol LimitWatching: Sendable { func watch(until: Date) async }

public extension LimitWindow {
    /// The word of the one model a limit is for, from its id: "fable" of "week-fable". nil for a limit that all work counts in.
    static func only(_ id: String) -> String? { id.firstIndex(of: "-").map { String(id[id.index(after: $0)...]) } }
    var isShared: Bool { extra != true && Self.only(id) == nil }
}
