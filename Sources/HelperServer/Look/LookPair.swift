import Foundation
import HelperCore

/// Summaries by model, beside the pages of runs. Tests give made-up ones.
protocol LookSource: FactSource { func summary(_ q: RunQuery) async throws -> RunFactSummary }
extension HelperFacts: LookSource {
    func summary(_ q: RunQuery) async throws -> RunFactSummary {
        let h = try router.facting(), accounts = await router.hub.mergedAccounts(), c = await router.ctx.config.value
        return try await h.runFactSummary(q, RunFactAsk(aliases: Accounts.aliases(accounts), macs: Dictionary(c.peers.map { ($0.id, $0.title) }) { a, _ in a }))
    }
}

/// The few tests behind "lower", "higher", "no clear difference" and "too few". Nothing here knows which way is good.
enum LookMath {
    static let fewest = 10, fewestShare = 20, clear = 2.58, least = 0.1, expected = 5.0
    /// Where a part of them lies, between the two nearest when it falls between two.
    static func at(_ part: Double, _ sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }; let x = part * Double(sorted.count - 1), i = Int(x), j = min(i + 1, sorted.count - 1); return sorted[i] + (sorted[j] - sorted[i]) * (x - Double(i))
    }
    static func middle(_ v: [Double]) -> Double? { at(0.5, v.sorted()) }
    static func side(_ v: [Double]) -> LookMeasure.Side { let s = v.sorted(); return .init(known: s.count, value: at(0.5, s), low: at(0.25, s), high: at(0.75, s)) }
    static func share(_ hits: Int, of n: Int) -> LookMeasure.Side { .init(known: n, value: n > 0 ? Double(hits) / Double(n) : nil) }

    /// Mann-Whitney by the normal curve, with ties. Above 0: the new ones are the larger. 0 when all are the same.
    static func ranks(old: [Double], new: [Double]) -> Double {
        let a = Double(old.count), b = Double(new.count), n = a + b; guard a > 0, b > 0 else { return 0 }
        let all = (old.map { ($0, false) } + new.map { ($0, true) }).sorted { $0.0 < $1.0 }; var i = 0, sum = 0.0, ties = 0.0
        while i < all.count {
            var j = i; while j + 1 < all.count, all[j + 1].0 == all[i].0 { j += 1 }
            let same = Double(j - i + 1), rank = Double(i + j) / 2 + 1; for k in i...j where all[k].1 { sum += rank }; ties += same * same * same - same; i = j + 1
        }
        let u = sum - b * (b + 1) / 2, spread = a * b / 12 * (n + 1 - ties / (n * (n - 1))); return spread > 0 ? (u - a * b / 2) / spread.squareRoot() : 0
    }
    /// Two shares, with one common share for both when nothing differs.
    static func shares(old: Int, of a: Int, new: Int, of b: Int) -> Double {
        guard a > 0, b > 0 else { return 0 }; let p = Double(old + new) / Double(a + b), spread = p * (1 - p) * (1 / Double(a) + 1 / Double(b)); return spread > 0 ? (Double(new) / Double(b) - Double(old) / Double(a)) / spread.squareRoot() : 0
    }
    /// The test and the size of the difference have to agree, and both have to be clear.
    static func sure(_ z: Double, _ old: Double?, _ new: Double?) -> LookMeasure.Sure {
        guard let old, let new, abs(z) >= clear, new != old, (new > old) == (z > 0), abs(new - old) >= least * abs(old) else { return .unclear }; return z > 0 ? .higher : .lower
    }
    static func middles(_ id: LookMeasure.Kind, old: [Double], new: [Double]) -> LookMeasure {
        let a = side(old), b = side(new); return .init(id, old: a, new: b, sure: min(a.known, b.known) < fewest ? .few : sure(ranks(old: old, new: new), a.value, b.value))
    }
    static func shares(_ id: LookMeasure.Kind, old: (hits: Int, of: Int), new: (hits: Int, of: Int)) -> LookMeasure {
        let a = share(old.hits, of: old.of), b = share(new.hits, of: new.of), p = Double(old.hits + new.hits) / Double(max(1, old.of + new.of)), n = Double(min(old.of, new.of))
        // With a handful of cases a share says nothing, however many chats there were.
        let few = min(old.of, new.of) < fewestShare || n * p < expected || n * (1 - p) < expected
        return .init(id, old: a, new: b, sure: few ? .few : sure(shares(old: old.hits, of: old.of, new: new.hits, of: new.of), a.value, b.value))
    }
}

/// One of the two models: its chats from one filtered walk.
struct LookSide {
    struct Chat { var id: String, project: String, raw: String, effort: String, limit: Bool, atWork: Bool, stop: RunStop, claim: String?, start: Date?, last: Date?, end: Date?, tokens: Int?, usd: Double?, active: Double?, prompts: Int?, tools: Double?, told: Int }
    var chats: [Chat] = [], mixed: Set<String> = [], homeless: Set<String> = []       // mixed: used another model too. homeless: no project known
    private var subs: [String: (n: Int, tokens: Int?, usd: Double?)] = [:], seen: Set<String> = []
    /// Newest first, as the pages come. Sub-agents add their tokens to their chat. The other figures are the chat's own: sub-agents work beside it.
    mutating func add(_ r: RunFact, only model: String, _ name: (String) -> String, now: Date) {
        guard seen.insert(r.id).inserted else { return }
        if let up = r.parent { let k = Self.key(r.mac, r.chat ?? up), t = r.tokens?.total, d = Self.usd(r), s = subs[k] ?? (0, 0, 0); subs[k] = (s.n + 1, s.tokens.flatMap { x in t.map { x + $0 } }, s.usd.flatMap { x in d.map { x + $0 } }); return }
        let used = Set(r.models.map { name($0.id) }); guard used == [model] else { mixed.insert(r.id); return }
        guard let raw = r.project, let project = Plain.word(raw, max: 80) else { homeless.insert(r.id); return }
        chats.append(Chat(id: r.id, project: project, raw: raw, effort: Plain.name(r.effort, max: 16) ?? "", limit: LookTally.outcome(r) == .limit, atWork: LookTally.atWork(r, now), stop: r.stop, claim: r.claim, start: r.started, last: [r.ended, r.stopAt, r.lastRequest].compactMap { $0 }.max() ?? r.started, end: r.ended ?? r.stopAt ?? r.lastRequest ?? r.started,
            tokens: r.tokens?.total, usd: Self.usd(r), active: r.activeSeconds, prompts: r.ownerPrompts, tools: r.tools.flatMap { $0.used > 0 ? Double($0.failed) / Double($0.used) : nil }, told: r.subagents ?? 0))
    }
    /// How long a chat can live and still be compared.
    static let day: TimeInterval = 86400
    /// Both sides follow one rule, so that neither is the longer by construction: the chat began in the time of its model, it had a whole day to run, and it was over within one.
    /// Without it the older model would keep every chat that went on for days, and the new one only what fits since it came.
    static func fits(_ c: Chat, from: Date, to: Date, now: Date) -> Bool { guard let s = c.start, let e = c.last else { return false }; return s >= from && s < to && now.timeIntervalSince(s) >= day && e.timeIntervalSince(s) <= day }
    func subagents(_ c: Chat) -> Int { subs[c.id]?.n ?? 0 }
    private static func key(_ mac: String?, _ run: String) -> String { "\(mac ?? "unknown")/\(run.split(separator: "/").last.map(String.init) ?? run)" }
    private static func usd(_ r: RunFact) -> Double? { r.usdPartial == true ? nil : r.usd }
    /// What the whole chat would cost at API prices, by the same rule as its tokens.
    func usd(_ c: Chat) -> Double? { let s = subs[c.id] ?? (0, 0, 0); guard s.n >= c.told, let own = c.usd, let more = s.usd else { return nil }; return own + more }
    /// Tokens of the whole chat. Not known when a sub-agent of it is missing here, such as one that used another model.
    func tokens(_ c: Chat) -> Int? { let s = subs[c.id] ?? (0, 0, 0); guard s.n >= c.told, let own = c.tokens, let more = s.tokens else { return nil }; return own + more }
}

extension Router {
    /// Every model there is a first use of: from this Mac's own record, and from what the others last said of theirs.
    private func firstUses(_ name: (String) -> String) async throws -> [(id: String, provider: Provider, first: Date)] {
        var all: [String: (provider: Provider, first: Date)] = [:]
        func add(_ tool: String, _ value: String, _ at: Date) {
            guard let p = Provider(rawValue: tool), SetupScan.isWord(value) else { return }; let id = name(value); guard SetupScan.isWord(id) else { return }
            if all[id].map({ at < $0.first }) ?? true { all[id] = (p, at) }
        }
        for r in try await ctx.db.run("SELECT tool,value,first FROM setup_use WHERE kind='model'") { if let t = r["tool"]?.string, let v = r["value"]?.string, let at = r["first"]?.double { add(t, v, Date(timeIntervalSince1970: at)) } }
        // The record above is only written now and then. The counter knows a model from its first counted reply.
        if let h = s.history as? ModelUses, let now = try? await within(8, ends: true, { try await h.firstUses() }) { for u in now { add(u.tool.rawValue, u.model, u.at) } }
        for l in await peerLogs() { for u in l.used where u.kind == "model" { add(u.tool, u.value, u.at) } }
        return all.map { ($0.key, $0.value.provider, $0.value.first) }.sorted { ($0.first, $1.id) > ($1.first, $0.id) }
    }
    /// What each other Mac last said of its tools. Nobody is asked now.
    private func peerLogs() async -> [ToolLog] {
        var out: [ToolLog] = []; for p in await ctx.config.value.peers { if let t = try? await ctx.db.get("setup.peer." + p.id), let l = try? Wire.decoder().decode(ToolLog.self, from: Data(t.utf8)) { out.append(l.checked()) } }; return out
    }

    func lookModels(_ args: Args, zone: String, project: String?) async throws -> LookAnswer {
        let mark = try await lookMark(), name = mark.name
        func word(_ k: String) throws -> String? { try args.text(k, max: 80).map { guard SetupScan.isWord($0) else { throw Failure(.usage, "\(k) must be a model id, such as claude-opus-5-6.") }; return name($0) } }
        let old = try word("old"), new = try word("new"); if let old, old == new { throw Failure(.usage, "Name two different models.") }
        let key = ["model", old ?? "", new ?? "", zone, project ?? "", mark.key].joined(separator: "\u{1f}")
        return try await checkedLook(key, mark) { [self] in try await paired(old, new, zone, project, name) }
    }
    private func paired(_ askedOld: String?, _ askedNew: String?, _ zone: String, _ project: String?, _ name: @escaping @Sendable (String) -> String) async throws -> LookAnswer {
        let now = Date(), day = 86400.0, c = await ctx.config.value
        guard let source = source as? LookSource else { throw Failure(.failed, "Runs are not joined on this Mac.") }
        // Makes the tables when this Mac never looked at its tools yet.
        let log = try await ToolWatch(places: .real, db: ctx.db).log(mac: c.macID, title: c.macTitle, from: now.addingTimeInterval(-365 * day)), firsts = try await firstUses(name)
        func summary(_ from: Date, _ to: Date, _ p: Provider?) async throws -> RunFactSummary { var q = RunQuery(from: from, to: to, subagents: true); q.project = project; q.provider = p?.rawValue; return try await source.summary(q) }
        func chats(_ s: RunFactSummary) -> [String: Int] { s.models.reduce(into: [:]) { if !$1.id.isEmpty { $0[name($1.id), default: 0] += $1.chats } } }

        let recent = try await summary(now.addingTimeInterval(-90 * day), now, nil), used = chats(recent)
        var choices = firsts.map { LookModels.Choice(id: $0.id, provider: $0.provider, first: $0.first, chats: used[$0.id] ?? 0) }
        for (id, n) in used.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) where n > 0 && !choices.contains(where: { $0.id == id }) && SetupScan.isWord(id) { if let p = Self.maker(id) { choices.append(.init(id: id, provider: p, first: nil, chats: n)) } }
        for m in [askedOld, askedNew].compactMap({ $0 }) where !choices.contains(where: { $0.id == m }) { throw Failure(.notFound, "No chat with \(Say.quote(m, max: 60)) is known.", fix: "MacAgentHelper review model --json lists the models there are.") }

        /// The model with most chats in the 30 days before another one was first used.
        func before(_ n: LookModels.Choice) async throws -> String? {
            guard let first = n.first else { return nil }; let all = chats(try await summary(first.addingTimeInterval(-30 * day), first, n.provider))
            return all.filter { $0.key != n.id && $0.value > 0 && SetupScan.isWord($0.key) }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
        var pair: (old: String, new: String, first: Date)?
        if let n = askedNew { if let ch = choices.first(where: { $0.id == n }), let first = ch.first { if let o = askedOld { pair = (o, n, first) } else if let o = try await before(ch) { pair = (o, n, first) } } }
        else if let o = askedOld { let p = choices.first { $0.id == o }?.provider; if let ch = choices.first(where: { $0.provider == p && $0.id != o && $0.first != nil && $0.chats > 0 }) { pair = (o, ch.id, ch.first!) } }
        else { for ch in choices.filter({ $0.chats > 0 && $0.first.map { $0 > now.addingTimeInterval(-60 * day) } ?? false }).prefix(4) { if let o = try await before(ch) { pair = (o, ch.id, ch.first!); break } } }
        guard let pair else { var a = LookAnswer(.model, from: recent.from, to: recent.to, zone: zone, project: project, coverage: await whole(recent.coverage)); a.chats = recent.total.chats; a.subagents = recent.total.subagents; a.notCounted = recent.notCounted; return a }

        let from = pair.first.addingTimeInterval(-30 * day), to = min(now, pair.first.addingTimeInterval(30 * day)); var sides = [LookSide(), LookSide()], cover: FactCoverage?
        for (i, m, a, b) in [(0, pair.old, from, pair.first), (1, pair.new, pair.first, to)] where a < b {
            var q = RunQuery(from: a, to: b, subagents: true, limit: 1000); q.model = m; q.project = project
            try await eachRun(q) { page in try Task.checkCancellation(); if cover == nil { cover = page.coverage }; for r in page.runs { sides[i].add(r, only: m, name, now: now) } }
        }
        // Before the projects are compared: what lived for days, or is not a day old yet, is on neither side.
        var overADay = 0
        // The first use is the first reply, and its chat began with the prompt before it.
        for (i, a, b) in [(0, from, pair.first), (1, pair.first.addingTimeInterval(-3600), to)] { let n = sides[i].chats.count; sides[i].chats.removeAll { !LookSide.fits($0, from: a, to: b, now: now) }; overADay += n - sides[i].chats.count }
        let both = Set(sides[0].chats.map(\.project)).intersection(sides[1].chats.map(\.project))
        var out = LookModels(old: .init(model: pair.old, from: from, to: pair.first), new: .init(model: pair.new, from: pair.first, to: to))
        out.leftOut = sides.reduce(into: Set<String>()) { s, x in s.formUnion(x.mixed); s.formUnion(x.homeless); s.formUnion(x.chats.filter { !both.contains($0.project) }.map(\.id)) }.count
        out.overADay = overADay; for i in 0...1 { sides[i].chats.removeAll { !both.contains($0.project) } }
        func fill(_ s: inout LookModels.Side, _ x: LookSide) { s.chats = x.chats.count; s.efforts = x.chats.reduce(into: [:]) { $0[$1.effort, default: 0] += 1 }; s.runs = x.chats.prefix(12).map(\.id) }
        fill(&out.old, sides[0]); fill(&out.new, sides[1]); out.projects = both.sorted { a, b in let n = { (p: String) in sides.reduce(0) { $0 + $1.chats.count { $0.project == p } } }; return (n(a), b) > (n(b), a) }
        out.limitStops = sides.reduce(0) { $0 + $1.chats.count(where: \.limit) }; out.choices = choices
        out.measures = Self.measures(sides, again: try await triedAgain(sides, now)); out.alsoChanged = Self.alsoChanged([log] + (await peerLogs()), provider: choices.first { $0.id == pair.new }?.provider, models: [pair.old, pair.new], from: from, to: to, name)
        var a = LookAnswer(.model, from: from, to: to, zone: zone, project: project, coverage: await whole(cover ?? recent.coverage)); a.models = out; a.chats = out.old.chats + out.new.chats
        for s in sides { for c in s.chats { a.subagents += s.subagents(c); if s.tokens(c) == nil { a.notCounted += 1 } } }; return a
    }
    private static func maker(_ id: String) -> Provider? { ["claude": Provider.claude, "gpt": .codex, "gemini": .antigravity][ModelName(id)?.maker ?? ""] }

    /// Chats that a limit stopped, and those still at work, are in none of the figures: how long they were says nothing of the work.
    static func measures(_ sides: [LookSide], again: [(hits: Int, of: Int)]?) -> [LookMeasure] {
        let whole = sides.map { s in s.chats.filter { !$0.limit && !$0.atWork } }
        func middles(_ id: LookMeasure.Kind, _ f: (Int, LookSide.Chat) -> Double?) -> LookMeasure { LookMath.middles(id, old: whole[0].compactMap { f(0, $0) }, new: whole[1].compactMap { f(1, $0) }) }
        func shares(_ id: LookMeasure.Kind, _ of: (LookSide.Chat) -> Bool, _ hit: (LookSide.Chat) -> Bool) -> LookMeasure { let n = [0, 1].map { i in let k = whole[i].filter(of); return (hits: k.count(where: hit), of: k.count) }; return LookMath.shares(id, old: n[0], new: n[1]) }
        return [middles(.tokens) { i, c in sides[i].tokens(c).map(Double.init) }, middles(.cost) { i, c in sides[i].usd(c) }, middles(.active) { $1.active }, middles(.prompts) { $1.prompts.map(Double.init) }, middles(.toolsFailed) { $1.tools },
                shares(.stoppedByError, { $0.stop != .unknown }, { $0.stop == .error }), LookMath.shares(.triedAgain, old: again?[0] ?? (0, 0), new: again?[1] ?? (0, 0)),
                shares(.reportedDone, { $0.claim != nil }, { $0.claim == "done" })]
    }
    private static func endedBadly(_ c: LookSide.Chat) -> Bool { (c.claim == "failed" || c.stop == .error) && c.claim != "done" }
    /// Another try can be with any model, so the two hours after each bad end are looked at by themselves. When there are many, each project is read once from the first of them to the last.
    private func triedAgain(_ sides: [LookSide], _ now: Date) async throws -> [(hits: Int, of: Int)] {
        let whole = sides.map { s in s.chats.filter { !$0.limit && !$0.atWork } }; var spans: [String: [(from: Date, to: Date)]] = [:], n = 0
        for (p, all) in Dictionary(grouping: whole.joined().filter(Self.endedBadly), by: \.raw) {
            for end in all.compactMap(\.end).sorted() where end < now {
                let to = min(now, end.addingTimeInterval(LookTally.again)); if let last = spans[p]?.last, end <= last.to { spans[p]![spans[p]!.count - 1].to = max(last.to, to) } else { spans[p, default: []].append((end, to)); n += 1 }
            }
        }
        if n > 80 { spans = spans.mapValues { [($0[0].from, $0[$0.count - 1].to)] } }; var starts: [String: [(at: Date, id: String)]] = [:]
        for (p, all) in spans { for s in all { try Task.checkCancellation(); var q = RunQuery(from: s.from, to: s.to.addingTimeInterval(1), limit: 500); q.project = p; try await eachRun(q) { page in for r in page.runs where r.parent == nil { if let at = r.started { starts[p, default: []].append((at, r.id)) } } } } }
        return whole.map { side in (side.count { c in guard Self.endedBadly(c), let end = c.end else { return false }; return starts[c.raw]?.contains { $0.id != c.id && $0.at >= end && $0.at <= end.addingTimeInterval(LookTally.again) } ?? false }, side.count) }
    }
    /// What else changed in the tools of that maker, or in the apps, in the same time. The models' own keys are left out: a new model is what this is about.
    static func alsoChanged(_ logs: [ToolLog], provider: Provider?, models: [String], from: Date, to: Date, _ name: (String) -> String) -> [String] {
        var out: Set<String> = []
        for c in logs.flatMap(\.changes) where c.at >= from && c.at < to {
            let p = c.key.split(separator: ".").first.map(String.init) ?? ""; guard p == "tool" || p == provider?.rawValue, !c.key.hasSuffix(".model"), !c.key.hasPrefix("codex.list.") else { continue }
            // The effort of one model counts when it is one of these two, and was set to something else before.
            if let r = c.key.range(of: ".effort.") { guard c.was != nil, models.contains(name(String(c.key[r.upperBound...]))) else { continue } }
            out.insert(c.key)
        }
        return Array(out.sorted { ($0.hasPrefix("tool.") ? 1 : 0, $0) < ($1.hasPrefix("tool.") ? 1 : 0, $1) }.prefix(12))
    }
}

extension Say {
    static func lookPair(_ a: LookAnswer, now: Date) -> [String] {
        guard let m = a.models else { return ["There are no two models to compare yet. It takes one that was first used lately, and chats with another of the same maker in the 30 days before."] }
        func v(_ k: LookMeasure.Kind, _ s: LookMeasure.Side) -> String {
            guard let x = s.value else { return "not known" }
            switch k { case .tokens: return UsageWords.tokens(Int(x)); case .cost: return UsageWords.money(x); case .active: return x < 5400 ? "\(Int((x / 60).rounded())) min" : String(format: "%.1f h", x / 3600); case .prompts: return x == x.rounded() ? "\(Int(x))" : String(format: "%.1f", x); default: return "\(Int((x * 100).rounded()))%" }
        }
        let names: [LookMeasure.Kind: String] = [.tokens: "Tokens, whole chat", .cost: "API price estimate, whole chat", .active: "Time at work", .prompts: "Prompts by the person", .toolsFailed: "Tools that failed", .stoppedByError: "Stopped by an error", .triedAgain: "Tried again within two hours", .reportedDone: "Reported done, of those with a report"]
        let sure: [LookMeasure.Sure: String] = [.unclear: "no clear difference", .lower: "lower", .higher: "higher"]
        var out = ["\(m.new.model) from \(clock(m.new.from, now: now)): \(n(m.new.chats, "chat")). \(m.old.model) in the 30 days before: \(n(m.old.chats, "chat")). Only projects where both worked: \(m.projects.count)."]
        // A figure that rests on too few is not given: whoever reads it would quote it.
        out += m.measures.map { $0.sure == .few ? "\(names[$0.id]!): too few to judge, \(n($0.new.known, "chat")) and \(n($0.old.known, "chat")) before." : "\(names[$0.id]!): \(v($0.id, $0.new)), before \(v($0.id, $0.old)): \(sure[$0.sure]!)." }
        out.append("Only chats that began in that time, are a day old and were over within a day, so that both had the same time to run." + ((m.overADay ?? 0) > 0 ? " \(n(m.overADay!, "other chat")) not compared." : ""))
        if m.limitStops > 0 { out.append("\(n(m.limitStops, "chat")) stopped by a limit \(m.limitStops == 1 ? "is" : "are") not in these figures.") }; if m.leftOut > 0 { out.append("\(n(m.leftOut, "chat")) left out: in other projects, or with more than one model.") }
        let efforts = Self.effortsDiffer(m); var why: [String] = []; if !m.alsoChanged.isEmpty { why.append("\(m.alsoChanged.prefix(4).map(ToolWords.title).joined(separator: ", ")) changed too") }; if efforts { why.append("the efforts differ") }
        out.append("These are not the same jobs." + (why.isEmpty ? "" : " " + why.joined(separator: " and ").prefix(1).uppercased() + why.joined(separator: " and ").dropFirst() + ", so the cause cannot be known.")); return out
    }
    /// The share of any effort moved by a tenth of the chats or more.
    static func effortsDiffer(_ m: LookModels) -> Bool {
        guard m.old.chats > 0, m.new.chats > 0 else { return false }
        return Set(m.old.efforts.keys).union(m.new.efforts.keys).contains { abs(Double(m.old.efforts[$0] ?? 0) / Double(m.old.chats) - Double(m.new.efforts[$0] ?? 0) / Double(m.new.chats)) >= 0.1 }
    }
}
