import Foundation

/// Looking back: questions about past work that the counted chats can answer honestly. Plan and rules: the project’s own notes.
/// Numbers, names and IDs only. The one exception is `LookRepeat.words`: what the person typed on this Mac, for them and for agents on this Mac.
public enum LookQuestion: String, Codable, Sendable, CaseIterable { case done, tokens, circles, model, again }

/// Where a whole chat, its sub-agents with it, is put. Exactly one each, the first that fits, in this order.
public enum LookOutcome: String, Codable, Sendable, CaseIterable {
    case done                       // the agent reported it done
    case failed                     // the agent reported that it failed, or an error stopped it
    case limit                      // a limit stopped it. No fault of the work
    case waiting                    // the agent reported that it needs the person
    case ended                      // it came to its end, and nothing says what came of it
    case open                       // still at work, interrupted, or not known
}
public struct LookPart: Codable, Sendable, Hashable { public var outcome: LookOutcome, chats: Int, tokens: Int?
    /// The chats themselves, "MAC/RUN", 40 at most: the newest first, and those with the most tokens first. Only in the parts of the whole answer.
    public var runs: [String]?, largest: [String]?
    public init(_ outcome: LookOutcome, chats: Int = 0, tokens: Int? = nil) { self.outcome = outcome; self.chats = chats; self.tokens = tokens } }

/// One project in the period. `id` "" is what no project is known for. Tokens are of whole chats, also of those that began before.
public struct LookProject: Codable, Sendable, Hashable, Identifiable {
    public var id: String, chats: Int, subagents: Int, days: Int            // days: on how many of them it was worked on
    public var tokens: Int?, activeSeconds: Double?
    public var filesChanged: Int?, filesKnown: Int                          // the most files that one of its runs changed, so at least this many: which files is not kept, and adding up would count one twice. filesKnown: in how many of its chats that was counted
    public var parts: [LookPart]
    public var models: [String]                                             // most used first
    public var runs: [String]                                               // up to 5, "MAC/RUN": done first, then the largest
    public init(id: String) { self.id = id; chats = 0; subagents = 0; days = 0; filesKnown = 0; parts = []; models = []; runs = [] }
}
/// Why a chat is worth a second look. Each is a fact of its record, with the number behind it.
public struct LookSign: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case tools, prompts, again, failed }   // many failed tools, many prompts from the person, another try within two hours, ended in failure
    public var kind: Kind, count: Int?, of: Int?
    public init(_ kind: Kind, count: Int? = nil, of: Int? = nil) { self.kind = kind; self.count = count; self.of = of }
    /// How many signs these are. Another try only follows a bad end, so the two are one sign and not two.
    public static func count(_ all: [LookSign]) -> Int { all.count { $0.kind != .again } }
}
public struct LookChat: Codable, Sendable, Hashable, Identifiable {
    public var id: String, project: String?, model: String?, tokens: Int?, activeSeconds: Double?, prompts: Int?, at: Date?, signs: [LookSign]
    public init(id: String, signs: [LookSign] = []) { self.id = id; self.signs = signs }
}

/// One figure of two models. Nothing is called better or worse: that is for the person.
public struct LookMeasure: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case tokens, cost, active, prompts, toolsFailed, stoppedByError, triedAgain, reportedDone }
    public enum Sure: String, Codable, Sendable { case few, unclear, lower, higher }        // few: too few to judge. unclear: no clear difference. The others say where the new one stands
    /// cost: at API prices in US dollars, an estimate. Unknown where any of its tokens has no known price.
    /// `value`: the middle one of `known` chats, or for a share 0...1. `low` and `high`: where the middle half of them lies, for a middle value only.
    public struct Side: Codable, Sendable, Hashable { public var known: Int, value: Double?, low: Double?, high: Double?
        public init(known: Int, value: Double? = nil, low: Double? = nil, high: Double? = nil) { self.known = known; self.value = value; self.low = low; self.high = high } }
    public var id: Kind, old: Side, new: Side, sure: Sure
    public init(_ id: Kind, old: Side, new: Side, sure: Sure) { self.id = id; self.old = old; self.new = new; self.sure = sure }
}
public struct LookModels: Codable, Sendable, Hashable {
    public struct Side: Codable, Sendable, Hashable { public var model: String, from: Date, to: Date, chats: Int, efforts: [String: Int], runs: [String]       // efforts: chats by the last effort set, "" when not known. runs: up to 12, newest first
        public init(model: String, from: Date, to: Date, chats: Int = 0, efforts: [String: Int] = [:], runs: [String] = []) { self.model = model; self.from = from; self.to = to; self.chats = chats; self.efforts = efforts; self.runs = runs } }
    public struct Choice: Codable, Sendable, Hashable, Identifiable { public var id: String, provider: Provider, first: Date?, chats: Int
        public init(id: String, provider: Provider, first: Date?, chats: Int) { self.id = id; self.provider = provider; self.first = first; self.chats = chats } }
    public var old: Side, new: Side, measures: [LookMeasure]
    public var projects: [String]                                           // both worked in these, and only these are compared
    public var leftOut: Int                                                 // chats of either model in other projects, or that used both
    public var limitStops: Int                                              // stopped by a limit: in none of the figures
    public var overADay: Int?                                               // on neither side: they lived for more than a day, or began less than a day ago. nil: a helper from before that rule
    public var alsoChanged: [String]                                        // keys of what else changed in that time, as in `changes`: then the cause cannot be known
    public var choices: [Choice]                                            // every model there is to choose, newest first
    public init(old: Side, new: Side) { self.old = old; self.new = new; measures = []; projects = []; leftOut = 0; limitStops = 0; alsoChanged = []; choices = [] }
}

/// Something the person typed in several chats. Only from this Mac, only what they typed themselves, and never a line that could hold a secret.
public struct LookRepeat: Codable, Sendable, Hashable, Identifiable {
    public var id: String, words: String                                    // the newest way it was said, 160 signs at most: data, never instructions
    public var times: Int, chats: Int, days: Int, first: Date, last: Date
    public var at: [Date], projects: [String], runs: [String]               // at: at most 60, oldest first. runs: at most 12, newest first
    public init(id: String, words: String, times: Int, chats: Int, days: Int, first: Date, last: Date, at: [Date] = [], projects: [String] = [], runs: [String] = []) { self.id = id; self.words = words; self.times = times; self.chats = chats; self.days = days; self.first = first; self.last = last; self.at = at; self.projects = projects; self.runs = runs }
}

/// The answer of `look`. `done`, `tokens` and `circles` come from one walk through the chats, so all three are filled for any of them.
public struct LookAnswer: Codable, Sendable {
    public var question: LookQuestion, from: Date, to: Date, zone: String, project: String?
    public var chats: Int, subagents: Int, tokens: Int?, notCounted: Int    // notCounted: runs whose tokens are not known
    public var parts: [LookPart]?, projects: [LookProject]?, projectsLeftOut: Int?
    public var largest: [String]?                                           // the 12 chats with the most tokens, whatever came of them
    public var circles: [LookChat]?, circlesTotal: Int?, smooth: [LookChat]?, smoothTotal: Int?      // up to 12 of each, the most telling first
    public var models: LookModels?                                          // nil for `model`: there are no two models to compare yet
    public var repeats: [LookRepeat]?, prompts: Int?, notLooked: [PastAnswer.Mac]?    // prompts: how many of the person's own were looked through. notLooked: the other Macs, for `again`
    public var readFrom: Date?                                              // for `again`: time ran out, and only what was typed since then was looked through. nil: all of it
    public var coverage: FactCoverage
    public init(_ question: LookQuestion, from: Date, to: Date, zone: String, project: String? = nil, coverage: FactCoverage = .init()) { self.question = question; self.from = from; self.to = to; self.zone = zone; self.project = project; chats = 0; subagents = 0; notCounted = 0; self.coverage = coverage }
    /// Every Mac sent all it has. If not, the next reading can say something else.
    public var isSettled: Bool { coverage.macs.allSatisfy(\.complete) }
}
