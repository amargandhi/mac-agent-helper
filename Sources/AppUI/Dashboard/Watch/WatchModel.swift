import Foundation
import HelperCore
import HelperFacts

/// What can be shown for each Mac. The words are those of `StripItem.Kind`, so one reading has one name in all preferences. The network is not in the menu bar, so it has its own.
enum WatchReading: String, CaseIterable, Codable, Identifiable, Sendable { case tokens, cpu, gpu, memory, temperature, network, cost
    var id: String { rawValue }
    /// It is a line as well. The others stand in the column only.
    var hasLine: Bool { self != .temperature && self != .network && self != .cost }
    var strip: StripItem.Kind? { StripItem.Kind(rawValue: rawValue) }
}

/// What a person chose. It outlives the window. That live monitoring was started does not.
struct WatchLayout: Equatable {
    static let key = "watch.layout", spans = [2, 5, 10]
    var readings = WatchReading.allCases, minutes = 5, isWeek = false
    /// The Macs that are not shown and not asked, by their names in the fleet.
    var off: Set<String> = []
    init() {}
    /// `tokens cpu gpu span=5 week mac-studio`, the last for a Mac that is off. A word that is not known here is left alone and dropped.
    init(words: String?) {
        guard let all = words?.split(separator: " ").map(String.init), !all.isEmpty else { return }
        var seen = Set<WatchReading>(); readings = all.compactMap(WatchReading.init).filter { seen.insert($0).inserted }
        if let m = all.lazy.compactMap({ $0.hasPrefix("span=") ? Int($0.dropFirst(5)) : nil }).first, Self.spans.contains(m) { minutes = m }
        isWeek = all.contains("week"); off = Set(all.compactMap { $0.hasPrefix("mac-") ? String($0.dropFirst(4)).removingPercentEncoding : nil })
    }
    var words: String { (readings.map(\.rawValue) + ["span=\(minutes)"] + (isWeek ? ["week"] : []) + off.sorted().map { "mac-" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) }).joined(separator: " ") }
    var seconds: Double { Double(minutes) * 60 }
    /// Those that are on first, in the person's order, then the others.
    var all: [WatchReading] { readings + WatchReading.allCases.filter { !readings.contains($0) } }
    mutating func turn(_ r: WatchReading) { if let i = readings.firstIndex(of: r) { if readings.count > 1 { readings.remove(at: i) } } else { readings.append(r) } }
    mutating func move(_ r: WatchReading, by n: Int) {
        guard let i = readings.firstIndex(of: r), readings.indices.contains(i + n) else { return }; readings.swapAt(i, i + n)
    }
    /// Dragged to the place of another one.
    mutating func move(_ r: WatchReading, to other: WatchReading) {
        guard r != other, let i = readings.firstIndex(of: r), let k = readings.firstIndex(of: other) else { return }; readings.remove(at: i); readings.insert(r, at: k)
    }
    /// One of these Macs on or off. The last one stays on.
    mutating func turn(_ mac: String, of all: [String]) { if off.contains(mac) { off.remove(mac) } else if all.count(where: { !off.contains($0) }) > 1 { off.insert(mac) } }
}

/// An agent as a lane shows it: what the helper says of it, and what it is called here.
struct WatchRow: Equatable, Identifiable {
    let agent: WatchAgent
    /// What its chat is called, or its product where that is not known.
    var name: String, brands: ChatBrands, mac: String
    /// The same agent can have the same short id on no other Mac, but nobody promises that.
    var id: String { mac + "/" + agent.id }
    var parent: String? { agent.parent.map { mac + "/" + $0 } }
    /// The chat to open in History.
    var chat: String? { agent.run }
    var isEnded: Bool { agent.state == .ended }
    var needsPerson: Bool { agent.state == .waiting }
}

/// Whether what a lane shows is from now.
enum WatchReach: Equatable {
    case waiting, live, stale, away(String)
    /// The Mac is answering again, but its last reading is still the old one.
    case recovering
    var answers: Bool { self == .live || self == .recovering }
}

/// The feed sends merged windows. A successful reply can carry exactly the points
/// we saw before it went away. Only an advancing cursor ends that wait.
struct WatchSample: Equatable {
    var reach = WatchReach.waiting
    var at: Double?
    private(set) var resetPending = false

    mutating func receive(_ window: LiveWindow) {
        // A clock correction can move the next sample backwards. An empty
        // reset retires the cursor, but its old time still belongs on screen.
        if window.reset == true { resetPending = true }
        if let t = window.cursor {
            let advances = at.map { t > $0 || (resetPending && t != $0) } ?? true
            if advances { at = t; resetPending = false }
            if window.stale { reach = .stale }
            else if advances || (reach == .live && t == at && !resetPending) { reach = .live }
            else { reach = .recovering }
        } else {
            if let last = window.lastKnownAt, resetPending || last >= (at ?? -.infinity) {
                at = last
                resetPending = false
            }
            reach = window.stale ? .stale : at == nil ? .waiting : .recovering
        }
    }
}

/// One Mac on the ruler.
struct WatchLane: Equatable, Identifiable {
    var id: String, title: String, code: String?, symbol: String, isMe = false
    var sample = WatchSample()
    var reach: WatchReach {
        get { sample.reach }
        set { sample.reach = newValue }
    }
    var points: [LivePoint] = [], part: WatchPart?, memoryTotal: Int64?
    /// An older version, which sends its load and not what its agents use. It says so itself: chats that cannot be read just now, or an answer from before the first look at them, make no Mac an older one.
    var isOlder = false
    var rows: [WatchRow] = []
    var last: LivePoint? { points.last }
    var isLive: Bool { reach == .live }
    /// What its agents use is known. Not of an older version, and not while its chats cannot be read.
    var counts: Bool { part?.burn != nil }
    /// Agents that work now. The processes are looked at for each point; the feed knows of those that wait as well.
    var working: Int? { part?.counts?.working ?? last?.working }
}

/// The time a board shows.
struct WatchSpan: Equatable {
    var end: Double, seconds: Double
    var start: Double { end - seconds }
    /// 0 at the left edge, 1 at the live edge.
    func x(_ t: Double) -> Double { (t - start) / seconds }
    func time(_ x: Double) -> Double { start + min(1, max(0, x)) * seconds }
    /// Whole minutes on the ruler, farther apart where there are more of them.
    var ticks: [Double] {
        let every = seconds <= 120 ? 30.0 : seconds <= 300 ? 60 : 120
        return Array(stride(from: (start / every).rounded(.up) * every, through: end, by: every))
    }
}

/// Everything over the lanes, at one moment.
struct WatchSummary: Equatable {
    var working: Int?, subagents: Int?, rate: Double?, sum: WatchUse?
    /// The tokens of some of the Macs are not known up to that moment, so their figures are not of all of them.
    var isPart = false
    /// The same of the agents at work. An older version knows these and not its tokens.
    var isWorkingPart = false
    /// Tokens in each ten seconds up to that moment, for the small bars.
    var pulse: [Int] = []
}

/// The rules of the board. Nothing here knows of a screen, so all of it can be tested.
enum WatchRules {
    static let pulses = 30
    /// The rate is the mean of a minute: one answer is counted in one piece, and a figure that jumps with each says nothing.
    static let mean = 60.0
    struct Dot: Equatable { var at: Double, value: Double }

    static func read(_ r: WatchReading, _ p: LivePoint) -> Double? {
        switch r {
        case .tokens: nil
        case .cpu: p.cpu.map(Double.init)
        case .gpu: p.gpu.map(Double.init)
        case .memory: p.memory.map(Double.init)
        case .temperature: p.cpuC ?? p.gpuC
        case .network: p.down == nil && p.up == nil ? nil : Double(p.down ?? 0) + Double(p.up ?? 0)
        case .cost: nil
        }
    }
    /// Unbroken stretches of one reading. A missed reading is a break, never a straight line over it.
    static func runs(_ all: [LivePoint], _ r: WatchReading) -> [[Dot]] {
        var out: [[Dot]] = [], before: LivePoint?
        for p in all {
            guard let v = read(r, p) else { before = nil; continue }
            if before.map({ SeriesRules.joins($0, p) }) != true { out.append([]) }
            out[out.count - 1].append(Dot(at: p.at, value: v)); before = p
        }
        return out
    }
    /// How long a reading stands for. The sensors are read less often than the rest.
    static func holds(_ r: WatchReading, _ p: LivePoint) -> Double { p.step.map { 1.6 * Double($0) * (r == .temperature ? Double(LiveStats.sensorLooks) : 1) } ?? 65 }
    /// What was read at that moment. In a gap there is nothing, and nothing is carried over from before it.
    static func value(_ r: WatchReading, _ all: [LivePoint], at t: Double) -> Double? { point(all, at: t, r) { read(r, $0) != nil }.flatMap { read(r, $0) } }
    static func point(_ all: [LivePoint], at t: Double, _ r: WatchReading = .cpu, where fits: (LivePoint) -> Bool = { _ in true }) -> LivePoint? {
        for p in all.reversed() where p.at <= t + 0.001 { if t - p.at > holds(r, p) { return nil }; if fits(p) { return p } }
        return nil
    }
    /// Up to when the tokens of a Mac are known. A new reading without new tokens says that none came. Where the chats could not be read it says nothing.
    static func counted(_ l: WatchLane) -> Double? { l.part.flatMap { p in p.burn.map { b in p.unread?.contains("tokens") == true ? b.at : max(b.at, l.last?.at ?? 0) } } }
    /// From when on the tokens are all there. A Mac sends the last ten minutes, and what is older has gone.
    static func whole(_ p: WatchPart) -> Double { p.at - WatchPart.seconds }
    /// Whether what was used up to that moment is known: not before the first ten seconds that are there, and not after the last look.
    static func isCounted(_ l: WatchLane, at t: Double) -> Bool {
        guard let p = l.part, let to = counted(l), t >= whole(p) - WatchPart.step else { return false }
        if t <= to { return true }
        // Allow for ordinary sample spacing only while the helper confirms the token count.
        return p.unread?.contains("tokens") != true && t <= to + 1.6 * Double(l.last?.step ?? 2)
    }
    /// The rate at a moment. nil: this Mac does not count, or not the whole minute before it is known.
    /// The Macs do not answer in step: what one has not said yet of the last seconds is not nought, so its minute ends where it had counted.
    static func rate(_ l: WatchLane, at t: Double) -> Double? {
        guard let p = l.part, let b = p.burn, let to = counted(l), isCounted(l, at: t), t >= whole(p) + mean else { return nil }
        return perSecond(b.bars, at: min(t, to), known: to)
    }
    static func perSecond(_ bars: [WatchBar], at t: Double, known: Double) -> Double { bars.perSecond(at: t, known: known, over: mean) }
    /// The rate every ten seconds, and at the edge itself.
    static func rates(_ l: WatchLane, _ span: WatchSpan) -> [Dot] {
        guard let p = l.part, let b = p.burn, let known = counted(l) else { return [] }; let from = max(span.start, whole(p) + mean), to = min(span.end, known)
        guard to > from else { return [] }
        var at = [from] + stride(from: (from / WatchPart.step).rounded(.up) * WatchPart.step, through: to, by: WatchPart.step).drop { $0 == from }; if at.last! < to { at.append(to) }
        return at.map { Dot(at: $0, value: perSecond(b.bars, at: $0, known: known)) }
    }
    /// A round number over the highest line. It rises at once and falls only when the lines have become much lower, so the scale is calm.
    static func top(_ peak: Double, was: Double) -> Double { let need = nice(max(20, peak * 1.12)); return need > was || need < was * 0.45 ? need : was }
    static func nice(_ v: Double) -> Double { let p = pow(10, floor(log10(v))); return ([1, 1.5, 2, 3, 4, 5, 6, 8].first { $0 * p >= v } ?? 10) * p }
    static func peak(_ lanes: [WatchLane], _ span: WatchSpan) -> Double { lanes.flatMap { rates($0, span) + bars($0, span) }.map(\.value).max() ?? 0 }
    /// What was counted in each ten seconds, as tokens a second. Ten seconds without tokens have none.
    static func bars(_ l: WatchLane, _ span: WatchSpan) -> [Dot] { (l.part?.burn?.bars ?? []).filter { $0.tokens > 0 && $0.at + WatchPart.step > span.start && $0.at < span.end }.map { Dot(at: $0.at, value: Double($0.tokens) / WatchPart.step) } }

    /// `at`: the moment somebody looks back to. Then every figure is of that moment, and what is only known of now is not said.
    static func summary(_ lanes: [WatchLane], _ span: WatchSpan, at cursor: Double?) -> WatchSummary {
        var s = WatchSummary(); let t = cursor ?? span.end, here = lanes.filter { cursor != nil || $0.isLive }
        let counts = here.compactMap { l in cursor == nil ? l.working : point(l.points, at: t)?.working }
        if !counts.isEmpty { s.working = counts.reduce(0, +) }; s.isWorkingPart = counts.count < lanes.count
        if cursor == nil { let subs = here.compactMap { $0.part?.counts?.subagents }; if !subs.isEmpty { s.subagents = subs.reduce(0, +) } }
        let counted = here.filter { isCounted($0, at: t) }, rates = counted.compactMap { rate($0, at: t) }
        if !rates.isEmpty, rates.count == counted.count { s.rate = rates.reduce(0, +) }; s.isPart = counted.count < lanes.count
        // A Mac that has gone away used what it used: its bars stay in the sum of the time that is shown.
        for l in lanes { if let u = sum(l, span, to: t) { s.sum = joined(s.sum, u) } }
        s.pulse = pulse(lanes, to: t)
        return s
    }
    /// What one Mac used in the time that is shown, up to a moment. nil: it is not known.
    /// One that answers no more, or whose chats cannot be read, used at least what is still on the ruler. With nothing of it left there nothing is known, and that is not nought.
    static func sum(_ l: WatchLane, _ span: WatchSpan, to t: Double) -> WatchUse? {
        guard let p = l.part, let b = p.burn, t >= whole(p) - WatchPart.step else { return nil }
        var u = use(b.bars, from: span.start, to: t); if isCounted(l, at: t) { return u }
        guard u.tokens > 0 else { return nil }; u.atLeast = true; return u
    }
    /// What was used between two moments. A bar belongs to where it begins.
    static func use(_ bars: [WatchBar], from: Double, to: Double) -> WatchUse {
        var u = WatchUse(tokens: 0, output: 0), usd: Double?, gap = false
        for b in bars where b.at >= from - WatchPart.step / 2 && b.at <= to { u.tokens += b.tokens; u.output += b.output; if let d = b.usd { usd = (usd ?? 0) + d }; if b.usd == nil || b.atLeast == true { gap = true } }
        u.usd = usd ?? (gap ? nil : 0); if gap { u.atLeast = true }; return u
    }
    static func joined(_ a: WatchUse?, _ b: WatchUse) -> WatchUse {
        guard let a else { return b }
        var u = WatchUse(tokens: a.tokens + b.tokens, output: a.output + b.output, usd: a.usd == nil && b.usd == nil ? nil : (a.usd ?? 0) + (b.usd ?? 0))
        if a.atLeast == true || b.atLeast == true || (a.usd == nil) != (b.usd == nil) { u.atLeast = true }; return u
    }
    static func pulse(_ lanes: [WatchLane], to t: Double) -> [Int] {
        var out = [Int](repeating: 0, count: pulses), known = false
        for l in lanes { guard let b = l.part?.burn else { continue }; known = true
            for x in b.bars { let i = pulses - 1 - Int(((t - x.at) / WatchPart.step).rounded(.down)); if out.indices.contains(i), x.at <= t { out[i] += x.tokens } } }
        return known ? out : []
    }

    // MARK: Agents

    /// Each parent and then those it started, at any depth. Whoever began first stands first, so a row never jumps.
    static func ordered(_ all: [WatchRow]) -> [WatchRow] {
        let ids = Set(all.map(\.id)), sorted = all.sorted { ($0.agent.began ?? 0, $0.id) < ($1.agent.began ?? 0, $1.id) }
        var kids: [String: [WatchRow]] = [:], out: [WatchRow] = [], done = Set<String>()
        for a in sorted { if let p = a.parent, p != a.id, ids.contains(p) { kids[p, default: []].append(a) } }
        func put(_ a: WatchRow) { guard done.insert(a.id).inserted else { return }; out.append(a); kids[a.id]?.forEach(put) }
        for a in sorted { let p = a.parent; if p == nil || p == a.id || !ids.contains(p!) { put(a) } }
        for a in sorted { put(a) }      // a circle, which should not be
        return out
    }
    static func children(of id: String, in all: [WatchRow]) -> [WatchRow] {
        var out: [WatchRow] = [], seen: Set<String> = [id], next = [id]
        while let p = next.popLast() { for a in all where a.parent == p && seen.insert(a.id).inserted { out.append(a); next.append(a.id) } }
        return ordered(out)
    }
    /// How an agent was at a moment. `works` also stands for one of which it is not known that it asked then.
    enum Moment { case before, works, asks, ended }
    static func moment(_ r: WatchRow, _ p: WatchPart?, at t: Double?) -> Moment {
        guard let t else { return r.isEnded ? .ended : r.needsPerson ? .asks : .works }
        if let b = r.agent.began, b > t { return .before }
        if r.isEnded, let e = r.agent.ended ?? r.agent.last, e <= t { return .ended }
        let said = p?.events?.last { $0.agent == r.agent.id && $0.at <= t && ($0.what == .asks || $0.what == .answered) }
        if let said { return said.what == .asks ? .asks : .works }
        return r.needsPerson && p?.needs?.contains { $0.agent == r.agent.id && $0.at <= t } == true ? .asks : .works
    }
    /// A finished one stays as its result while the ruler still shows when it ended.
    static func kept(_ all: [WatchRow], since start: Double) -> [WatchRow] { all.filter { !$0.isEnded || ($0.agent.ended ?? $0.agent.last ?? 0) >= start } }
    /// Whoever needs a person first, then those at work, then results. Among each as they stand, so only a real change moves anybody.
    /// `picked`: the agent that was chosen. Those it started stand right after it, however they are.
    static func shown(_ all: [WatchRow], picked: String? = nil) -> [WatchRow] {
        let out = all.filter(\.needsPerson) + all.filter { !$0.needsPerson && !$0.isEnded } + all.filter(\.isEnded)
        guard let picked, out.contains(where: { $0.id == picked }) else { return out }
        let kids = children(of: picked, in: all), ids = Set(kids.map(\.id)); guard !ids.isEmpty else { return out }
        return out.filter { !ids.contains($0.id) }.flatMap { $0.id == picked ? [$0] + kids : [$0] }
    }

    /// How many of these stand in a row of that width, with room for the figure that says how many more there are.
    static func fit(_ widths: [Double], in room: Double, gap: Double, more: Double) -> Int { flow(widths, in: room, gap: gap, more: more, rows: 1).reduce(0, +) }
    /// How many stand in each of so many rows, one after the other. Only the last row leaves room for the figure of the rest. `others`: there are more of them in any case.
    static func flow(_ widths: [Double], in room: Double, gap: Double, more: Double, rows: Int, others: Bool = false) -> [Int] {
        var out: [Int] = [], i = 0
        while i < widths.count, out.count < rows {
            var x = 0.0, n = 0; let isLastRow = out.count == rows - 1
            while i < widths.count {
                let to = x + widths[i], isLast = i == widths.count - 1 && !others
                if to > room + 0.5 || isLastRow && !isLast && to + gap + more > room + 0.5 { break }
                x = to + gap; n += 1; i += 1
            }
            guard n > 0 else { break }; out.append(n)
        }
        return out
    }
    /// Which of these stand in each row. Where there is not room for all, those in `must` stay and the last of the others go.
    static func placed(_ widths: [Double], must: Set<Int> = [], in room: Double, gap: Double, more: Double, rows: Int) -> [[Int]] {
        var on = Array(widths.indices)
        while true {
            let f = flow(on.map { widths[$0] }, in: room, gap: gap, more: more, rows: rows, others: on.count < widths.count), n = f.reduce(0, +)
            if on.dropFirst(n).contains(where: must.contains), let k = on.prefix(n).lastIndex(where: { !must.contains($0) }) { on.remove(at: k); continue }
            var out: [[Int]] = [], i = 0; for c in f { out.append(Array(on[i..<i + c])); i += c }; return out
        }
    }
    /// The height of a lane: all of them on the page where there is room, and never so low that a line cannot be read.
    static func lane(_ n: Int, room: Double, least: Double) -> Double { min(n <= 1 ? 340 : 220, max(least, (room / Double(max(1, n))).rounded(.down))) }
}
