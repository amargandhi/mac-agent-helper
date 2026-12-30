import Foundation

// Did a model begin to use more or less for like work? Codes and values only: every word a person reads comes from elsewhere.
// Three questions stay apart. `measures`: tokens for each step, at the same mix of cases. `parts.requests`: how much was asked of it.
// What the provider takes of a limit for the same tokens is not answered here: see LimitPace.

/// What is compared. A step is one request to the model. A step that does more in one go is not the same as a job that costs more: `task` looks at whole sub-agent runs.
public enum ChangeMeasure: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case output, added, step, task                    // output tokens; tokens added to the chat; price-weighted tokens of a warm step; price-weighted tokens of one sub-agent run
}
public enum ChangeCode: String, Codable, Sendable { case more, less, noChangeSeen = "no_change_seen", notEnoughRead = "not_enough_read"
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .notEnoughRead } }

/// The sums of one chat in one case, on one side. The model is fixed first. A case is effort, speed, main or sub-agent and size of the chat. The app is in `ChangeParts.mix` and beside.
public struct ChangeCell: Sendable, Hashable {
    public var chat: Int64, after: Bool, stratum: Int, count: Double, sum: Double
    public init(chat: Int64, after: Bool, stratum: Int, count: Double, sum: Double) { self.chat = chat; self.after = after; self.stratum = stratum; self.count = count; self.sum = sum }
}
/// The bare result: natural logarithm of after ÷ before, and its standard error from chat to chat.
public struct ChangeEstimate: Sendable, Hashable {
    public var log: Double, error: Double, chatsBefore: Int, chatsAfter: Int, shareBefore: Double, shareAfter: Double
    public init(log: Double, error: Double, chatsBefore: Int, chatsAfter: Int, shareBefore: Double, shareAfter: Double) { self.log = log; self.error = error; self.chatsBefore = chatsBefore; self.chatsAfter = chatsAfter; self.shareBefore = shareBefore; self.shareAfter = shareAfter }
}
public struct ChangeResult: Codable, Sendable, Hashable {
    public var measure: ChangeMeasure, code: ChangeCode
    public var ratio: Double?, low: Double?, high: Double?          // after ÷ before. The range holds the usual drift between ordinary periods too
    public var seenFrom: Double?                                     // the smallest ratio above 1 that would be found four times in five
    public var chatsBefore: Int, chatsAfter: Int
    public var sameCases: Double?                                    // the smaller share, 0...1, of the two sides that has a like case on the other side
    public var drift: Double?                                        // usual spread between ordinary periods, as a logarithm
    public var driftSource: String                                   // `history` or `assumed`
    public var effort: String = "known"                              // `known`: only steps whose effort is known. `with_unknown`: too few of those, so unknown effort is in it, as a case of its own
    public init(measure: ChangeMeasure, code: ChangeCode, ratio: Double? = nil, low: Double? = nil, high: Double? = nil, seenFrom: Double? = nil, chatsBefore: Int = 0, chatsAfter: Int = 0, sameCases: Double? = nil, drift: Double? = nil, driftSource: String = "assumed") {
        self.measure = measure; self.code = code; self.ratio = ratio; self.low = low; self.high = high; self.seenFrom = seenFrom; self.chatsBefore = chatsBefore; self.chatsAfter = chatsAfter; self.sameCases = sameCases; self.drift = drift; self.driftSource = driftSource }
}
/// How the whole difference in price-weighted tokens is made up: requests × model × effort × speed × mix × sameCase, one after another in this order.
/// The first three after `requests` are the person's own choices, never the provider's doing. Steps without a like case stay out, so the product need not equal `total`.
public struct ChangeParts: Codable, Sendable, Hashable {
    public var total: Double, requests: Double
    public var model: Double                                         // from one family of models to another. A newer model of the same family is not here but in `sameCase`
    public var effort: Double, speed: Double, mix: Double            // mix: app, main or sub-agent, size of the chat
    public var sameCase: Double, covered: Double                     // covered: share, 0...1, of the later steps with a like case before
    public init(total: Double, requests: Double, model: Double, effort: Double, speed: Double, mix: Double, sameCase: Double, covered: Double) { self.total = total; self.requests = requests; self.model = model; self.effort = effort; self.speed = speed; self.mix = mix; self.sameCase = sameCase; self.covered = covered }
}
/// The steps of one choice of model, effort and speed, for the whole provider. An effort that is not known is a row of its own with nil.
public struct ChangeChoice: Codable, Sendable, Hashable {
    public var model: String, effort: String?, speed: String         // speed: `normal`, or `fast` for every faster one: which is not recorded
    public var stepsBefore: Int, stepsAfter: Int, shareBefore: Double, shareAfter: Double
    public var weightedBefore: Double?, weightedAfter: Double?       // price-weighted tokens for each step, all steps
    public init(model: String, effort: String?, speed: String, stepsBefore: Int, stepsAfter: Int, shareBefore: Double, shareAfter: Double, weightedBefore: Double?, weightedAfter: Double?) { self.model = model; self.effort = effort; self.speed = speed; self.stepsBefore = stepsBefore; self.stepsAfter = stepsAfter; self.shareBefore = shareBefore; self.shareAfter = shareAfter; self.weightedBefore = weightedBefore; self.weightedAfter = weightedAfter }
}
public struct ChangeSide: Codable, Sendable, Hashable {
    public var model: String, from: Date, to: Date, chats: Int, runs: Int, requests: Int
    public var readWhole: Bool                                       // false: some of this time was not summed yet
    public var shortened: Double?                                    // of 1,000 steps, how many came just after the chat was made shorter
    public var lostCache: Double?                                    // of 1,000 warm steps, how many had to write the chat again. Rises when a cache stops working
    public var firstSize: Double?                                    // middle size of the first step of a main chat. Rises when a tool sends more
    public var noEffort: Double?                                     // share, 0...1, of steps whose effort is not known
    public init(model: String, from: Date, to: Date, chats: Int = 0, runs: Int = 0, requests: Int = 0, readWhole: Bool = true) { self.model = model; self.from = from; self.to = to; self.chats = chats; self.runs = runs; self.requests = requests; self.readWhole = readWhole }
}
/// Something that began in the time compared. It stands beside a change; it is not said to be its reason.
public struct ChangeBeside: Codable, Sendable, Hashable {
    public var kind: String                                          // model, effort, speed, version, app, offer_start, offer_end
    public var value: String, day: Date
    public var shareBefore: Double?, shareAfter: Double?             // of the steps
    public init(kind: String, value: String, day: Date, shareBefore: Double? = nil, shareAfter: Double? = nil) { self.kind = kind; self.value = value; self.day = day; self.shareBefore = shareBefore; self.shareAfter = shareAfter }
}
/// A change the daily check found, kept once.
public struct ChangeNote: Codable, Sendable, Hashable { public var at: Date, model: String, beforeModel: String, measure: ChangeMeasure, code: ChangeCode, ratio: Double, low: Double, high: Double, day: Date?
    public init(at: Date, model: String, beforeModel: String, measure: ChangeMeasure, code: ChangeCode, ratio: Double, low: Double, high: Double, day: Date?) { self.at = at; self.model = model; self.beforeModel = beforeModel; self.measure = measure; self.code = code; self.ratio = ratio; self.low = low; self.high = high; self.day = day } }
public struct ChangeReport: Codable, Sendable, Hashable {
    public var at: Date, provider: String, before: ChangeSide, after: ChangeSide
    public var measures: [ChangeResult], parts: ChangeParts?
    public var choices: [ChangeChoice] = [], providerParts: ChangeParts?   // the whole provider, every model: what was chosen before and after, and what that alone explains
    public var day: Date?                                            // where the two sides differ most for `step`. nil: no change, or no day stands out
    public var beside: [ChangeBeside], noted: [ChangeNote]
    public var limitWeight = "not_measured_here"
    public init(at: Date, provider: String, before: ChangeSide, after: ChangeSide, measures: [ChangeResult] = [], parts: ChangeParts? = nil, day: Date? = nil, beside: [ChangeBeside] = [], noted: [ChangeNote] = []) { self.at = at; self.provider = provider; self.before = before; self.after = after; self.measures = measures; self.parts = parts; self.day = day; self.beside = beside; self.noted = noted }
}

public struct ChangeAsk: Sendable, Hashable { public var model: String, beforeModel: String?, since: Double, against: Double
    public init(model: String, beforeModel: String? = nil, since: Double = 7 * 86400, against: Double = 7 * 86400) { self.model = model; self.beforeModel = beforeModel; self.since = since; self.against = against } }
/// HistoryKit.HistoryEngine. `limit`: seconds it may take to sum days that are not summed yet.
public protocol ChangeReading: Sendable {
    /// nil: that model was never seen.
    func change(_ ask: ChangeAsk, now: Date, limit: Double) async throws -> ChangeReport?
    func noteChanges(now: Date) async throws -> [ChangeNote]
}
/// Times when a provider counted use differently. Dated facts with their source.
public struct LimitOffer: Codable, Sendable, Hashable { public var id: String, provider: String, from: Date, to: Date, factor: Double, source: String
    public static let known = [LimitOffer(id: "claude-holiday-2026", provider: "claude", from: Date(timeIntervalSince1970: 1_797_879_600), to: Date(timeIntervalSince1970: 1_799_020_800), factor: 0.5, source: "https://support.claude.com/en/articles/19096155-holiday-2026-usage-promotion")]
}
