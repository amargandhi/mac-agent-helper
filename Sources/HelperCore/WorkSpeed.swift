import Foundation

/// How much of a plan's allowance work takes, against ordinary work at list price: a faster speed of one model, or an offer with an end.
/// A figure the maker does not give is nil, and never guessed.
/// Data like the prices: agents correct it with `MacAgentHelper catalogue set`, and every change has a revision and an undo.
public struct UseRate: Codable, Sendable, Hashable, Identifiable {
    /// Open words, so a newer Mac can send one that an older one does not know.
    public struct Speed: RawRepresentable, Codable, Sendable, Hashable { public var rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
        public static let fast = Speed(rawValue: "fast"), ultrafast = Speed(rawValue: "ultrafast")
        public static let any = Speed(rawValue: "any") }       // an offer: for work at every speed, on top of the speed's own figure
    public var provider: Provider
    public var model: String?             // an id as in the price list, or the start of one ending in *. nil: every model, only for an offer
    public var speed: Speed
    public var gain: Double?              // how many times as fast the model answers
    public var included: Double?          // times the plan's allowance the same work takes. 0: none of it, it is paid with credits only
    public var credits: Double?           // times the credits or money the same work costs
    public var plans: [String]?           // only on these plans, as the provider names them ("team"). nil: every plan without an entry of its own
    public var from: Date?                // nil: the maker's page gives no beginning
    public var until: Date?               // the moment it ends. nil: no end is given
    public var mayEndEarly: Bool?
    public var source: String, checked: Day
    public var off: Bool?                 // true hides one the app shipped
    public init(_ provider: Provider, _ model: String?, _ speed: Speed = .fast, gain: Double? = nil, included: Double?, credits: Double?, plans: [String]? = nil, from: Date? = nil, until: Date? = nil, mayEndEarly: Bool? = nil, source: String, checked: Day) {
        self.provider = provider; self.model = model; self.speed = speed; self.gain = gain; self.included = included; self.credits = credits; self.plans = plans; self.from = from; self.until = until; self.mayEndEarly = mayEndEarly; self.source = source; self.checked = checked }
    /// One entry for each model, speed, set of plans and beginning.
    public var id: String { [model ?? provider.rawValue, speed.rawValue, plans?.sorted().joined(separator: "+") ?? "all", from.map { String(Int($0.timeIntervalSince1970)) } ?? "always"].joined(separator: "/") }
    public func holds(at d: Date) -> Bool { off != true && (from.map { $0 <= d } ?? true) && (until.map { d < $0 } ?? true) }
}

/// Where these figures come from, beside the prices. A price book without them knows none.
public protocol RateBook: Sendable {
    /// A faster speed of a model. The entry for that plan first, then the one for every plan; of those the one that began last. nil: not known.
    func rate(_ speed: UseRate.Speed, model: String, provider: Provider, plan: String?, at: Date) -> UseRate?
    /// An offer for that plan at that moment. nil: none is known.
    func offer(_ provider: Provider, plan: String?, at: Date) -> UseRate?
    /// The moments strictly between two dates at which any of these figures changes.
    func rateChanges(from: Date, to: Date) -> [Date]
    /// Changes when any figure, plan or date changes, not when a page was only read again. What was learned with other figures is learned anew.
    var rateMark: String { get }
}
public extension PriceBook {
    /// How many times as much of the allowance this work takes as ordinary work without an offer. nil: not known.
    func use(fast: Bool, model: String, provider: Provider, plan: String?, at: Date) -> Double? {
        let book = self as? any RateBook, offer = book?.offer(provider, plan: plan, at: at)?.included ?? 1
        return fast ? book?.rate(.fast, model: model, provider: provider, plan: plan, at: at)?.included.map { $0 * offer } : offer
    }
}

/// How much one allowance limit holds, learned from the past by somebody else: the list price in dollars of ordinary work without an offer that takes 1% of it.
/// Handed to the pace engine, which then does not learn its own.
public struct LimitSize: Codable, Sendable, Hashable {
    public var windowID: String, work: Double, low: Double, high: Double
    public init(windowID: String, work: Double, low: Double, high: Double) { self.windowID = windowID; self.work = work; self.low = low; self.high = high }
}

/// How the work of the last minutes would use one limit at another speed, in percent an hour at its present amount of work.
public struct SpeedFacts: Codable, Sendable, Hashable {
    public var ordinary: Double, fast: Double                    // what each uses now; the two together are the live pace
    public var ordinaryAsFast: Double, fastAsOrdinary: Double    // the same work at the other speed, before the model's own speed is counted
    public var gain: Gain
    public var rate: UseRate?                                    // Fast of the model that does most of the work
    /// Work done an hour in Fast against ordinary speed: the model answers faster, its tools and tests do not.
    public struct Gain: Codable, Sendable, Hashable { public var middle: Double, low: Double, high: Double, isLearned: Bool
        public init(middle: Double, low: Double, high: Double, isLearned: Bool) { self.middle = middle; self.low = low; self.high = high; self.isLearned = isLearned } }
    public init(ordinary: Double, fast: Double, ordinaryAsFast: Double, fastAsOrdinary: Double, gain: Gain, rate: UseRate? = nil) { self.ordinary = ordinary; self.fast = fast; self.ordinaryAsFast = ordinaryAsFast; self.fastAsOrdinary = fastAsOrdinary; self.gain = gain; self.rate = rate }
}
