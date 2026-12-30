import Foundation

/// What Watch shows of one Mac beside its ordinary readings (`LiveWindow`): the agents at work, what they use, who waits for a person, and what began and ended.
/// On the way it has only what changed after the reader's `mark`. `LiveWindow.merge` puts the parts together, so a reader has the whole in `window.watch`.
/// nil is not known, never 0. Times are Unix seconds by the clock of the points beside it. No word of a chat is in here.
public struct WatchPart: Codable, Equatable, Sendable {
    /// `seconds`: how far the bars go back. `step`: how long one bar is. `kept`: how long an agent that ended stays in the list.
    public static let seconds = 600.0, step = 10.0, kept = 600.0, most = 64, mostEvents = 40, mostNeeds = 8
    /// The place this part reaches in the feed it came from. Ask with it for what comes after. Another feed, or one that began anew, answers with the whole.
    public var mark: String
    /// It replaces all that the reader had.
    public var whole: Bool?
    /// Agents that did not fit in this answer. They come with the next one, which is ready at once.
    public var more: Int?
    /// When this was put together.
    public var at: Double
    public var counts: WatchCounts?
    /// What all chats that ran on this Mac used, each request once. What an agent uses is a part of it and is never added to it.
    public var burn: WatchBurn?
    /// Sorted by when they began, so nobody changes place. In a part on the way: only the new and the changed ones.
    public var agents: [WatchAgent] = []
    /// The ids of rows that left the list. Only in a part on the way.
    public var gone: [String]?
    /// Oldest first. An agent that was there at the first look is no event.
    public var events: [WatchEvent]?
    /// What waits for a person on this Mac, oldest first, eight at most. `counts.needs` is how many there are.
    public var needs: [WatchNeed]?
    /// Parts that could not be read this time: agents, tokens, needs. What they had before stays, as old as its own time says.
    public var unread: [String]?
    public init(mark: String, at: Double) { self.mark = mark; self.at = at }
}

/// How many there are, also when not all are in the list.
public struct WatchCounts: Codable, Equatable, Sendable {
    /// Agents that work now, that wait for a person, and that wrote nothing for ten minutes in the middle of their work. nil: the programs could not be looked at.
    public var working, waiting, quiet: Int?
    /// Sub-agents at work now, seen in the chats. They are not in `working`.
    public var subagents: Int?
    /// Rows of the whole list, with those that ended in the last ten minutes. More than `WatchPart.most` are counted here and not listed.
    public var listed: Int
    public var needs: Int?
    public init(listed: Int = 0) { self.listed = listed }
}

/// Ten seconds of counted requests. A request is counted when its answer is written down, so the newest bars can still grow.
public struct WatchBar: Codable, Equatable, Sendable {
    public var at: Double, tokens: Int, output: Int
    /// At API prices. nil: no price is known for any of it. `atLeast`: some of it has no known price.
    public var usd: Double?, atLeast: Bool?
    public init(at: Double, tokens: Int, output: Int, usd: Double? = nil, atLeast: Bool? = nil) { self.at = at; self.tokens = tokens; self.output = output; self.usd = usd; self.atLeast = atLeast }
}

public struct WatchBurn: Codable, Equatable, Sendable {
    /// When the chats were last looked at.
    public var at: Double
    /// Only times with requests have a bar, for the last ten minutes. A part on the way has the bars that changed, and one that is there no more with 0 tokens.
    public var bars: [WatchBar]
    public init(at: Double, bars: [WatchBar] = []) { self.at = at; self.bars = bars }
}

public struct WatchAgent: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case working, waiting, quiet, ended, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    /// For an agent that was seen as a program, `Text.shortHash(AgentRun.id)`, as in `LiveDetail.Work.run`. For one only seen in its chat, a hash of that.
    public var id: String
    /// The chat, as `RunFact.run`. nil: which chat this program has is not known, and then its tokens are not known either.
    public var run: String?
    /// The row that started it. `parentRun` is its chat, also when it has no row here. Only what the chats say themselves, never a guess from the time.
    public var parent: String?, parentRun: String?
    /// The tool (claude, codex, antigravity …), the product ("Claude Code") and the app it runs in ("T3 Code", "Terminal").
    public var tool: String, product: String?, app: String?
    public var project: String?
    /// What the chat is called. Only for whoever may read titles here, and never from another Mac: ask that one with `run-facts` and `titles`.
    public var title: String?
    /// The model that gave the last answer.
    public var model: String?
    /// `AccountUsage.id`, only when it is known for all that was counted of it in the last ten minutes.
    public var account: String?
    /// `quiet`: at work, and nothing was heard of it for long. A sub-agent is that while whoever started it works, for an hour at most. `unknown`: nothing says whether it still works.
    public var state: State
    /// Seen only in its chat, not as a program: a sub-agent, or one whose program is on no list.
    public var chatOnly: Bool?
    public var began: Double?, last: Double?, ended: Double?
    /// The program it started that uses the most, processor use in percent of one core, and memory in bytes. From the ordinary look, up to a minute old.
    public var program: String?, cpu: Int?, memory: Int64?
    /// All that was counted of this chat alone. nil: not known.
    public var own: WatchUse?
    /// The same with all its known sub-agents, theirs too. Only for a row that has any. Never add `own` or a child to it.
    public var branch: WatchUse?
    public var children: Int?
    /// Of this chat alone, for the last ten minutes. In a part on the way: the bars that changed.
    public var bars: [WatchBar]?
    public init(id: String, tool: String, state: State) { self.id = id; self.tool = tool; self.state = state }
}

/// Tokens of a whole chat so far. `usd` is an estimate at API prices, not a bill.
public struct WatchUse: Codable, Equatable, Sendable {
    public var tokens: Int, output: Int, usd: Double?, atLeast: Bool?
    public init(tokens: Int, output: Int, usd: Double? = nil, atLeast: Bool? = nil) { self.tokens = tokens; self.output = output; self.usd = usd; self.atLeast = atLeast }
}

public struct WatchEvent: Codable, Equatable, Sendable, Identifiable {
    public enum What: String, Codable, Sendable { case began, ended, asks, answered, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var id: String { "\(agent) \(what.rawValue) \(Int(at))" }
    public var at: Double, what: What
    /// The row it is about, and what is needed to name it when that row has gone.
    public var agent: String, tool: String, product: String?, project: String?
    public init(at: Double, _ what: What, _ a: WatchAgent) { self.at = at; self.what = what; agent = a.id; tool = a.tool; product = a.product; project = a.project }
}

public struct WatchNeed: Codable, Equatable, Sendable, Identifiable {
    /// `NeedItem.id`, and the row that asked where that is known.
    public var id: String, agent: String?
    public var at: Double, text: String
    public init(id: String, agent: String?, at: Double, text: String) { self.id = id; self.agent = agent; self.at = at; self.text = text }
}

// MARK: Reading it

extension [WatchBar] {
    /// The sum of the bars in the last `seconds` before `now`.
    public func sum(_ seconds: Double = WatchPart.seconds, now: Double) -> WatchUse {
        var u = WatchUse(tokens: 0, output: 0), priced = 0.0, isKnown = false, gap = false
        for b in self where b.at + WatchPart.step > now - seconds && b.at <= now + WatchPart.step { u.tokens += b.tokens; u.output += b.output; if let d = b.usd { priced += d; isKnown = true }; if b.usd == nil || b.atLeast == true { gap = true } }
        if isKnown { u.usd = priced; if gap { u.atLeast = true } }
        return u
    }
    /// Tokens a second, as the mean of the time before `t`. It falls by itself when nothing new comes, so nobody has to send that. Every rate of Watch is this one.
    /// Of the ten seconds at both ends it takes the share that lies inside, so a steady use gives one figure everywhere, and nothing shows before it was used.
    /// `known`: up to when was counted. The newest ten seconds end there, so what is being counted now is there at once.
    public func perSecond(at t: Double, known: Double, over seconds: Double = 60) -> Double {
        var sum = 0.0
        for b in self where b.at < t && b.at + WatchPart.step > t - seconds {
            let end = known > b.at ? Swift.min(b.at + WatchPart.step, known) : b.at + WatchPart.step
            sum += Double(b.tokens) * Swift.max(0, Swift.min(t, end) - Swift.max(b.at, t - seconds)) / (end - b.at)
        }
        return sum / seconds
    }
    mutating func take(_ new: [WatchBar], now: Double) {
        for b in new { if let i = firstIndex(where: { $0.at == b.at }) { self[i] = b } else { append(b) } }
        removeAll { $0.at < now - WatchPart.seconds - WatchPart.step || $0.tokens == 0 }; sort { $0.at < $1.at }
    }
}

extension WatchPart {
    /// Puts a later part to this one.
    public mutating func take(_ new: WatchPart) {
        guard new.whole != true else { self = new; whole = nil; gone = nil; agents.sort(by: Self.inOrder); return }
        mark = new.mark; more = new.more; at = new.at; unread = new.unread
        if let c = new.counts { counts = c }
        if let b = new.burn { if burn == nil { burn = WatchBurn(at: b.at) }; burn!.bars.take(b.bars, now: new.at) }
        if burn != nil, new.unread?.contains("tokens") != true { burn!.at = new.burn?.at ?? new.at }          // looked at again, and nothing was new
        if let g = new.gone { agents.removeAll { g.contains($0.id) } }
        for a in new.agents {
            let i = agents.firstIndex { $0.id == a.id }; var next = a, bars = i.flatMap { agents[$0].bars } ?? []; if let more = a.bars { bars.take(more, now: new.at) }
            next.bars = bars.isEmpty ? nil : bars; if let i { agents[i] = next } else { agents.append(next) }
        }
        agents.sort(by: Self.inOrder)
        if let e = new.events { events = Array(((events ?? []) + e.filter { x in events?.contains { $0.id == x.id } != true }).suffix(Self.mostEvents)) }
        if let n = new.needs { needs = n }
    }
    static func inOrder(_ a: WatchAgent, _ b: WatchAgent) -> Bool { (a.began ?? .infinity, a.id) < (b.began ?? .infinity, b.id) }
    /// The first part of a reader is the whole for it, whatever it says.
    static func joined(_ old: WatchPart?, _ new: WatchPart) -> WatchPart { guard var out = old else { var x = new; x.whole = true; var first = x; first.take(x); return first }; out.take(new); return out }
    /// All times by a clock that is `seconds` ahead. A reader knows its bars by their time, so whoever moves them keeps to one difference for as long as a mark lasts.
    public func moved(by seconds: Double) -> WatchPart {
        func to(_ t: Double) -> Double { ((t + seconds) * 1000).rounded() / 1000 }
        func bar(_ b: WatchBar) -> WatchBar { var b = b; b.at = to(b.at); return b }
        var out = self; out.at = to(at); if var b = burn { b.at = to(b.at); b.bars = b.bars.map(bar); out.burn = b }
        for i in agents.indices { out.agents[i].began = agents[i].began.map(to); out.agents[i].last = agents[i].last.map(to); out.agents[i].ended = agents[i].ended.map(to); out.agents[i].bars = agents[i].bars?.map(bar) }
        out.events = events?.map { var e = $0; e.at = to(e.at); return e }; out.needs = needs?.map { var n = $0; n.at = to(n.at); return n }
        return out
    }
    /// Whether what another Mac sent can be shown at all.
    public var isSound: Bool {
        func time(_ t: Double?) -> Bool { t.map { (0.0...253402300799).contains($0) } ?? true }
        func word(_ s: String?, _ n: Int = 160) -> Bool { s.map { $0.utf8.count <= n * 4 && Text.safe($0, max: n) == $0 } ?? true }
        func money(_ d: Double?) -> Bool { d.map { $0.isFinite && $0 >= 0 } ?? true }
        func bars(_ b: [WatchBar]?) -> Bool { (b?.count ?? 0) <= 80 && (b ?? []).allSatisfy { time($0.at) && $0.tokens >= 0 && $0.output >= 0 && money($0.usd) } }
        func use(_ u: WatchUse?) -> Bool { u.map { $0.tokens >= 0 && $0.output >= 0 && money($0.usd) } ?? true }
        return word(mark, 60) && time(at) && agents.count <= Self.most && (gone?.count ?? 0) <= 1024 && (gone ?? []).allSatisfy { word($0, 40) } && (events?.count ?? 0) <= Self.mostEvents && (needs?.count ?? 0) <= Self.mostNeeds && (unread?.count ?? 0) <= 8
            && time(burn?.at) && bars(burn?.bars)
            && agents.allSatisfy { a in word(a.id, 40) && [a.run, a.parentRun, a.account].allSatisfy { word($0) } && word(a.parent, 40) && [a.tool, a.product, a.app, a.project, a.model, a.program].allSatisfy { word($0) }
                && time(a.began) && time(a.last) && time(a.ended) && (a.cpu ?? 0) >= 0 && (a.memory ?? 0) >= 0 && use(a.own) && use(a.branch) && bars(a.bars) }
            && (events ?? []).allSatisfy { time($0.at) && word($0.agent, 40) && word($0.tool) && word($0.product) && word($0.project) } && (needs ?? []).allSatisfy { time($0.at) && word($0.id) && word($0.agent, 40) && word($0.text) }
    }
}

// MARK: Asking for it

/// One screen that watches one Mac. It asks `live` again and again with what it has, and says when it stops, so that nothing is read any longer for it.
/// Another screen of the same Mac has a name of its own and is not cut off.
public struct WatchAsk: Sendable, Hashable {
    /// The same name for all questions of one screen. Any short word of letters, digits and "-".
    public let viewer: String, mac: String?
    public init(mac: String?, viewer: String = "w-" + UUID().uuidString.prefix(12).lowercased()) { self.mac = mac; self.viewer = viewer }
    /// The next question. `window` is what the screen has. `sensors` adds temperatures, fans and watts, `programs` the list of programs: only while they are on screen.
    public func args(_ window: LiveWindow?, sensors: Bool = true, programs: Bool = false) -> [String: JSONValue] {
        var a: [String: JSONValue] = ["watch": true, "viewer": .string(viewer), "wait": .bool(window?.cursor != nil)]
        a["on"] = mac.map(JSONValue.string); a["after"] = window?.cursor.map(JSONValue.number); a["mark"] = window?.watch.map { .string($0.mark) }
        if sensors { a["sensors"] = true; if programs { a["programs"] = true }; if window?.lacks(programs ? [.sensors, .programs] : .sensors) ?? true { a["fresh"] = true } }
        return a
    }
    /// Said once when the screen is left, hidden or closed. Without it the feed ends by itself within twelve seconds.
    public var stop: [String: JSONValue] { var a: [String: JSONValue] = ["stop": true, "viewer": .string(viewer)]; a["on"] = mac.map(JSONValue.string); return a }
}
