import Foundation

/// One case in which a choice changes what an allowance gives. Facts and codes, never a sentence, never an order. The app informs: nothing here changes a chat, its speed or its model, or starts one.
/// design/use-it-all-cases.md has every case. The values of each code are listed in docs/CONTRACT.md.
public struct UseCase: Codable, Sendable, Hashable {
    /// Open words, so a newer Mac can send one that an older one does not know.
    public struct Code: RawRepresentable, Codable, Sendable, Hashable { public var rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
        public static let paidUse = Code(rawValue: "paidUse"), stopsFirst = Code(rawValue: "stopsFirst"), willExpire = Code(rawValue: "willExpire"), offerEnds = Code(rawValue: "offerEnds"), codexSpeed = Code(rawValue: "codexSpeed"),
                          savedReset = Code(rawValue: "savedReset"), accountOrder = Code(rawValue: "accountOrder"), coldChats = Code(rawValue: "coldChats"), weekCeiling = Code(rawValue: "weekCeiling"), noRoom = Code(rawValue: "noRoom") }
    public enum Sure: String, Codable, Sendable { case official, measured, estimate }
    public enum Money: String, Codable, Sendable { case none, credits, charged, unknown }       // `unknown` is never offered as a way to use more
    public var code: Code, at: Date, sure: Sure, money: Money
    public var windowID: String? = nil               // the limit it is about
    public var until: Date? = nil                    // it holds until then
    public var source: String? = nil                 // the provider's page
    public var unknown: [String] = []                // names of values that are not known
    public var values: [String: JSONValue] = [:]     // by the names in the contract. A value that is not known is left out and named in `unknown`
    public var speed: SpeedAdvice? = nil             // only with codexSpeed
    public init(_ code: Code, at: Date, sure: Sure, money: Money) { self.code = code; self.at = at; self.sure = sure; self.money = money }
}

/// Whether Fast fits in every limit of one account.
public struct SpeedAdvice: Codable, Sendable, Hashable {
    public struct Code: RawRepresentable, Codable, Sendable, Hashable { public var rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
        public static let fits = Code(rawValue: "fits")                     // something would be lost, and every limit has room for Fast until then
        public static let fitsPart = Code(rawValue: "fitsPart")             // the same, but only for `hours` of work like the present
        public static let endsTooEarly = Code(rawValue: "endsTooEarly")     // `savesID` would lose something, but `limitID` would end before its reset
        public static let stay = Code(rawValue: "stay")                     // nothing would be lost at the present speed
        public static let sameRate = Code(rawValue: "sameRate")             // Fast takes no more of this plan than the ordinary speed
        public static let costsMoney = Code(rawValue: "costsMoney")         // Fast is paid with credits here, not from the plan
        public static let unknown = Code(rawValue: "unknown") }
    public enum Why: String, Codable, Sendable { case noPace, noWork, noMultiplier, unpriced, notLearned, usedUp }
    public var code: Code, why: Why? = nil, at: Date
    public var savesID: String? = nil                // the limit that would lose something
    public var limitID: String? = nil                // the limit that decides how much fits
    public var until: Date? = nil                    // the reset of `savesID`, or with `sameRate` the end of that rate: advice ends there
    public var hours: Double? = nil, hoursLow: Double? = nil, hoursHigh: Double? = nil       // of work like the present in Fast that fit in every limit, at most until then
    public var fastShare: Double? = nil              // 0...1 of the present work that is in Fast, by the work done
    public var gain: SpeedFacts.Gain? = nil
    public var agentsFirst: Bool? = nil              // true: some Mac has room, and another agent gets more work from the same allowance than Fast. nil: not known
    public var confidence: LimitPace.Confidence? = nil
    public var limits: [Limit] = []
    /// One limit of the account at each speed, in percent an hour. nil is not known.
    public struct Limit: Codable, Sendable, Hashable {
        public var id: String, now: Double? = nil, allFast: Double? = nil, allFastLow: Double? = nil, allFastHigh: Double? = nil, allOrdinary: Double? = nil
        public var hours: Double? = nil              // of all work in Fast before nothing of it would be left at its reset. nil with `now` known: Fast uses no more than now
        public init(id: String) { self.id = id }
    }
    public init(_ code: Code, at: Date) { self.code = code; self.at = at }
}

/// The chats of one account that were used in the last day, and what the next message of each would read. Counts only: no chat, title or folder.
public struct ColdFacts: Codable, Sendable, Hashable {
    public var cold: Int, warm: Int              // the provider has forgotten the chat; still remembers it
    public var tokens: Int                       // that waking every cold one would read anew
    public var work: Double?                     // the same at list price, as the limit counts it now. nil: some model has no price
    public var coldAt: [Date]                    // when each warm chat goes cold if nothing is sent, soonest first, 20 at most
    public init(cold: Int, warm: Int, tokens: Int, work: Double?, coldAt: [Date]) { self.cold = cold; self.warm = warm; self.tokens = tokens; self.work = work; self.coldAt = coldAt }
}
/// All that the cases of one account are worked out from.
public struct UseCaseFacts: Sendable {
    public var account: AccountUsage                 // its limits, plan and paidAfterLimit
    public var paces: [LimitPace] = [], facts: [PaceFacts] = []
    public var speed: SpeedAdvice? = nil
    public var offer: UseRate? = nil                 // the one that holds now for its plan
    public var offerAfter: Double = 1                // the factor once it ends
    public var resetsAvailable: LimitCredits? = nil, resets: [LimitCredit] = []      // saved resets. nil: the provider never said
    public var cold: ColdFacts? = nil
    public var room: Bool? = nil                     // some Mac has room for another agent. nil: no Mac says
    public init(account: AccountUsage) { self.account = account }
}
/// Reads the cold chats from this Mac's database. HistoryKit.HistoryEngine. Only when somebody asks.
public protocol ColdReading: Sendable { func coldChats(_ asks: [PaceAsk], prices: any PriceBook, now: Date) async throws -> [String: ColdFacts] }
