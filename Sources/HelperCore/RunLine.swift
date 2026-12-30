import Foundation

/// One chat over its own time: how its tokens added up, when it was at work, and where a limit held it. Numbers and times only.
public struct RunLine: Codable, Sendable, Hashable {
    public struct Point: Codable, Sendable, Hashable {
        public var at: Date, tokens: Int, subagents: Int
        /// What all of it up to here, sub-agents included, would cost at API prices. nil: not known, or from an older version. Never $0 for want of a price.
        public var usd: Double?
        /// As in RunFact: some of the tokens up to here have no known price or were not counted, so `usd` is the least it can be.
        public var usdPartial: Bool?
        public init(at: Date, tokens: Int, subagents: Int = 0, usd: Double? = nil, usdPartial: Bool? = nil) { self.at = at; self.tokens = tokens; self.subagents = subagents; self.usd = usd; self.usdPartial = usdPartial }
    }
    public struct Stretch: Codable, Sendable, Hashable { public var from: Date, to: Date; public init(from: Date, to: Date) { self.from = from; self.to = to } }
    /// `until`: the first answer after it. nil: it never went on, or that is not known.
    public struct Held: Codable, Sendable, Hashable { public var at: Date, until: Date?; public init(at: Date, until: Date?) { self.at = at; self.until = until } }
    public var points: [Point]            // added up, oldest first: the chat's own, and those of its sub-agents
    public var work: [Stretch]            // the chat's own. A gap of over ten minutes is not work
    public var held: [Held]               // by a limit
    public init(points: [Point] = [], work: [Stretch] = [], held: [Held] = []) { self.points = points; self.work = work; self.held = held }

    /// The rule for time at work, the same as in RunFact.activeSeconds.
    public static let gap = 600.0
    /// From every answer in order. At most `most` points, evenly over the time, and always the last. `costs`: one for each answer, or none at all.
    public init(_ all: [(at: Double, tokens: Int, isSub: Bool)], held: [Held], most: Int = 160, costs: [UsageCost] = []) {
        self.init(held: held); guard let first = all.first, let last = all.last else { return }
        let step = max(1, (last.at - first.at) / Double(max(1, most))); var own = 0, subs = 0, due = first.at, from: Double?, was = 0.0, cost = UsageCost(); let isPriced = costs.count == all.count
        for (i, x) in all.enumerated() {
            if isPriced { cost += costs[i] }
            if x.isSub { subs += x.tokens } else {
                own += x.tokens
                if from == nil { from = x.at } else if x.at - was > Self.gap { work.append(.init(from: Date(timeIntervalSince1970: from!), to: Date(timeIntervalSince1970: was))); from = x.at }
                was = x.at
            }
            if x.at >= due || i == all.count - 1 { points.append(.init(at: Date(timeIntervalSince1970: x.at), tokens: own, subagents: subs, usd: isPriced ? cost.usd : nil, usdPartial: isPriced && cost.isFloor ? true : nil)); while due <= x.at { due += step } }
        }
        if let from { work.append(.init(from: Date(timeIntervalSince1970: from), to: Date(timeIntervalSince1970: was))) }
    }
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol RunLining: Sendable {
    /// `run`: as in RunFact.run. Empty when none of its answers was counted.
    func runLine(_ run: String) async throws -> RunLine
}
