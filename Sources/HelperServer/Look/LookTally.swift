import Foundation
import HelperCore

/// Adds up one page of runs after another for `look`: every sub-agent with its chat, one outcome for each chat, and the signs of a chat that went round in circles.
/// The rules are in the project’s own notes, points 1 to 3. Numbers, names and IDs only.
struct LookTally {
    /// A chat that starts in the same project within two hours of one that ended badly is taken as another try at it.
    static let again = ReviewTally.again
    static let mostProjects = 12, mostChats = 12, mostRuns = 5, mostOfEnd = 40
    /// One chat, with what its sub-agents add to it.
    private struct Chat {
        var id: String, run: String, mac: String?, project: String?, model: String?, outcome: LookOutcome, bad: Bool, failed: Bool, atWork: Bool
        var tokens: Int?, active: Double?, prompts: Int?, used: Int?, toolsFailed: Int?, files: Int?
        var from: Date?, to: Date?, at: Date?, told: Int, joined = 0, again = 0
    }
    /// What a run adds to its chat, or to its project when its chat is not here.
    private struct Part { var id: String, chat: String?, parent: String?, mac: String?, project: String?, model: String?, modelTokens: Int, outcome: LookOutcome, tokens: Int?, active: Double?, used: Int?, failed: Int?, files: Int?, days: [Int] }
    struct Short { var run: String, mac: String?, from: Date, tokens: Int }

    private let from: Date, to: Date, zone: TimeZone, now: Date, name: (String) -> String
    private var chats: [Chat] = [], parts: [Part] = [], seen: Set<String> = [], own: [String: Int] = [:], byRun: [String: Int] = [:], days: [String: Set<Int>] = [:], models: [String: [String: Int]] = [:]
    private var subagents = 0, notCounted = 0
    /// `name`: what a model is called in the catalogue, so two spellings of one are one.
    init(from: Date, to: Date, zone: TimeZone, now: Date = Date(), name: @escaping (String) -> String = { $0 }) { self.from = from; self.to = to; self.zone = zone; self.now = now; self.name = name }

    /// The first that fits, in the order of LookOutcome: the agent’s report, then how the record ends.
    static func outcome(_ r: RunFact) -> LookOutcome {
        if r.claim == "done" { return .done }
        if r.claim == "failed" || r.stop == .error { return .failed }; if r.stop == .limit { return .limit }; if r.claim == "needs-owner" { return .waiting }
        return r.stop == .finished ? .ended : .open
    }
    /// An open one that was left hours ago is not at work. The record alone does not tell them apart.
    static func atWork(_ r: RunFact, _ now: Date) -> Bool { r.stop == .open && now.timeIntervalSince(r.lastRequest ?? r.stopAt ?? r.started ?? .distantPast) < 3600 }
    /// The model that used most of its tokens, by its name in the catalogue.
    static func model(_ r: RunFact, _ name: (String) -> String) -> (id: String, tokens: Int)? {
        let m = r.models.filter { !$0.id.isEmpty }.max { ($0.tokens, $1.id) < ($1.tokens, $0.id) }; return Plain.name((m?.id ?? r.chosenModel).map(name), max: 60).map { ($0, m?.tokens ?? 0) }
    }
    private static func key(_ mac: String?, _ run: String) -> String { "\(mac ?? "unknown")/\(run)" }
    private static func sum(_ a: Int?, _ b: Int?) -> Int? { a == nil && b == nil ? nil : (a ?? 0) + (b ?? 0) }
    private static func sum(_ a: Double?, _ b: Double?) -> Double? { a == nil && b == nil ? nil : (a ?? 0) + (b ?? 0) }

    mutating func add(_ r: RunFact) {
        guard seen.insert(r.id).inserted else { return }      // one that worked on while the pages were read can come twice
        let project = Plain.word(r.project, max: 80), model = Self.model(r, name), last = r.lastRequest ?? r.ended, t = r.tokens?.total
        if t == nil { notCounted += 1 }
        let worked = [r.started, last].compactMap { d in d.flatMap { $0 >= from && $0 < to ? Int((($0.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: $0))) / 86400).rounded(.down)) : nil } }
        if let up = r.parent {
            subagents += 1
            parts.append(Part(id: r.id, chat: r.chat, parent: up, mac: r.mac, project: project, model: model?.id, modelTokens: model?.tokens ?? 0, outcome: Self.outcome(r), tokens: t, active: r.activeSeconds, used: r.tools?.used, failed: r.tools?.failed, files: r.tools?.filesChanged, days: worked)); return
        }
        let said = r.claim == "done", failed = (r.claim == "failed" || r.stop == .error) && !said
        byRun[r.run] = byRun[r.run] == nil ? chats.count : -1; own[r.id] = chats.count      // -1: two Macs have a chat with this ID, so the ID alone does not tell which
        chats.append(Chat(id: r.id, run: r.run, mac: r.mac, project: project, model: model?.id, outcome: Self.outcome(r), bad: failed, failed: failed, atWork: Self.atWork(r, now), tokens: t, active: r.activeSeconds, prompts: r.ownerPrompts, used: r.tools?.used, toolsFailed: r.tools?.failed, files: r.tools?.filesChanged,
            from: r.started, to: r.ended ?? r.stopAt ?? r.lastRequest ?? r.started, at: last ?? r.stopAt ?? r.started, told: r.subagents ?? 0))
        let p = project ?? ""; days[p, default: []].formUnion(worked); if let model { models[p, default: [:]][model.id, default: 0] += max(1, model.tokens) }
    }
    private func place(_ p: Part) -> Int? {
        for run in [p.chat, p.parent].compactMap({ $0 }) { let run = run.split(separator: "/").last.map(String.init) ?? run; if let i = own[Self.key(p.mac, run)] ?? byRun[run], i >= 0 { return i } }; return nil
    }
    /// Chats that started more sub-agents than are here, the largest first. The missing ones worked before or after the period, or in another project.
    func short() -> [Short] {
        var have: [Int: Int] = [:]; for p in parts { if let i = place(p) { have[i, default: 0] += 1 } }
        return chats.enumerated().filter { $0.element.told > have[$0.offset, default: 0] }.map { Short(run: $0.element.run, mac: $0.element.mac, from: $0.element.from ?? from, tokens: $0.element.tokens ?? 0) }.sorted { ($0.tokens, $1.run) > ($1.tokens, $0.run) }
    }

    // MARK: The answer
    /// All of it, with every project. `answer(_:)` below keeps what one question shows.
    func whole(_ coverage: FactCoverage, project: String?) -> LookAnswer {
        var chats = chats, days = days, models = models, rows: [String: LookProject] = [:], sums: [String: [LookOutcome: LookPart]] = [:], all: [LookOutcome: LookPart] = [:]
        func count(_ outcome: LookOutcome, _ project: String, chat: Bool, _ tokens: Int?) {
            func put(_ d: inout [LookOutcome: LookPart]) { var x = d[outcome] ?? LookPart(outcome); if chat { x.chats += 1 }; x.tokens = Self.sum(x.tokens, tokens); d[outcome] = x }
            put(&all); put(&sums[project, default: [:]])
        }
        for p in parts {
            guard let i = place(p) else {
                // Its chat did not work in this time, so it counts by its own record, and never as a chat.
                let k = p.project ?? ""; count(p.outcome, k, chat: false, p.tokens); var row = rows[k] ?? LookProject(id: k); row.subagents += 1; row.tokens = Self.sum(row.tokens, p.tokens); row.activeSeconds = Self.sum(row.activeSeconds, p.active); rows[k] = row
                days[k, default: []].formUnion(p.days); if let m = p.model { models[k, default: [:]][m, default: 0] += max(1, p.modelTokens) }; continue
            }
            chats[i].joined += 1; chats[i].tokens = Self.sum(chats[i].tokens, p.tokens); chats[i].active = Self.sum(chats[i].active, p.active); chats[i].used = Self.sum(chats[i].used, p.used); chats[i].toolsFailed = Self.sum(chats[i].toolsFailed, p.failed); chats[i].files = [chats[i].files, p.files].compactMap { $0 }.max()
            let k = chats[i].project ?? ""; days[k, default: []].formUnion(p.days); if let m = p.model { models[k, default: [:]][m, default: 0] += max(1, p.modelTokens) }
        }
        for c in chats {
            let k = c.project ?? ""; count(c.outcome, k, chat: true, c.tokens); var row = rows[k] ?? LookProject(id: k)
            row.chats += 1; row.subagents += c.joined; row.tokens = Self.sum(row.tokens, c.tokens); row.activeSeconds = Self.sum(row.activeSeconds, c.active); if let f = c.files { row.filesChanged = max(row.filesChanged ?? 0, f); row.filesKnown += 1 }; rows[k] = row
        }
        Self.tries(&chats)
        let by = Dictionary(grouping: chats) { $0.project ?? "" }
        for k in rows.keys {
            rows[k]!.parts = Self.list(sums[k] ?? [:]); rows[k]!.days = max(rows[k]!.chats > 0 ? 1 : 0, days[k]?.count ?? 0)
            rows[k]!.models = (models[k] ?? [:]).sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8).map(\.key)
            rows[k]!.runs = (by[k] ?? []).sorted { a, b in (a.outcome == .done ? 1 : 0, a.tokens ?? -1, b.id) > (b.outcome == .done ? 1 : 0, b.tokens ?? -1, a.id) }.prefix(Self.mostRuns).map(\.id)
        }
        var out = LookAnswer(.done, from: from, to: to, zone: zone.identifier, project: project, coverage: coverage)
        out.chats = chats.count; out.subagents = subagents; out.notCounted = notCounted + chats.reduce(0) { $0 + max(0, $1.told - $1.joined) };      // sub-agents that are known of and were not found have tokens nobody counted
        func largest(_ c: [Chat]) -> [String] { c.filter { $0.tokens != nil }.sorted { ($0.tokens!, $1.id) > ($1.tokens!, $0.id) }.map(\.id) }
        let ends = Dictionary(grouping: chats, by: \.outcome); out.largest = Array(largest(chats).prefix(Self.mostChats))
        out.parts = Self.list(all).map { p in var p = p; if let c = ends[p.outcome] { p.runs = Array(c.sorted { ($0.at ?? .distantPast, $1.id) > ($1.at ?? .distantPast, $0.id) }.prefix(Self.mostOfEnd).map(\.id)); p.largest = Array(largest(c).prefix(Self.mostOfEnd)) }; return p }; out.tokens = out.parts!.reduce(nil) { Self.sum($0, $1.tokens) }; out.projects = Array(rows.values)
        let middle = LookMath.middle(chats.compactMap { $0.prompts.map(Double.init) })
        let looked = chats.filter { !$0.atWork }.map { (chat: $0, signs: Self.signs($0, middle: middle)) }
        let circles = looked.filter { LookSign.count($0.signs) >= 2 }.sorted { a, b in (LookSign.count(a.signs), a.chat.tokens ?? -1, b.chat.id) > (LookSign.count(b.signs), b.chat.tokens ?? -1, a.chat.id) }
        let smooth = looked.filter { x in x.chat.outcome == .done && x.signs.isEmpty && x.chat.prompts.map { $0 <= 2 } ?? false }.sorted { a, b in (a.chat.tokens ?? -1, b.chat.id) > (b.chat.tokens ?? -1, a.chat.id) }
        out.circles = circles.prefix(Self.mostChats).map { Self.row($0.chat, $0.signs) }; out.circlesTotal = circles.count; out.smooth = smooth.prefix(Self.mostChats).map { Self.row($0.chat, []) }; out.smoothTotal = smooth.count
        return out
    }
    private static func list(_ d: [LookOutcome: LookPart]) -> [LookPart] { LookOutcome.allCases.compactMap { d[$0] } }
    private static func row(_ c: Chat, _ signs: [LookSign]) -> LookChat { var x = LookChat(id: c.id, signs: signs); x.project = c.project; x.model = c.model; x.tokens = c.tokens; x.activeSeconds = c.active; x.prompts = c.prompts; x.at = c.at; return x }
    /// A limit or an interruption is no sign. `middle`: of the prompts in the chats of this period.
    private static func signs(_ c: Chat, middle: Double?) -> [LookSign] {
        var out: [LookSign] = []
        if let f = c.toolsFailed, let n = c.used, f >= 5, f * 4 >= n { out.append(.init(.tools, count: f, of: n)) }
        if let p = c.prompts, let m = middle, p >= 6, Double(p) >= 2 * m { out.append(.init(.prompts, count: p, of: Int(m.rounded()))) }
        if c.again > 0 { out.append(.init(.again, count: c.again)) }; if c.failed { out.append(.init(.failed)) }
        return out
    }
    private static func tries(_ chats: inout [Chat]) {
        for all in Dictionary(grouping: chats.indices.filter { chats[$0].project != nil && chats[$0].from != nil }, by: { chats[$0].project! }).values {
            let all = all.sorted { (chats[$0].from!, chats[$0].id) < (chats[$1].from!, chats[$1].id) }
            for (n, i) in all.enumerated() where chats[i].bad {
                guard let end = chats[i].to else { continue }
                for j in all[(n + 1)...] { let at = chats[j].from!; if at.timeIntervalSince(end) > again { break }; if at >= end { chats[i].again += 1 } }
            }
        }
    }
}
extension LookAnswer {
    /// The same walk answers three questions. Projects stand in the order of the one that was asked, twelve at most.
    func answering(_ q: LookQuestion) -> LookAnswer {
        var a = self; a.question = q
        let all = (projects ?? []).sorted { x, y in q == .tokens ? (x.tokens ?? -1, x.chats, y.id) > (y.tokens ?? -1, y.chats, x.id) : (x.chats, x.tokens ?? -1, y.id) > (y.chats, y.tokens ?? -1, x.id) }
        a.projects = Array(all.prefix(LookTally.mostProjects)); a.projectsLeftOut = max(0, all.count - LookTally.mostProjects); return a
    }
}
