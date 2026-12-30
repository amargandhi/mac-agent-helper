import Foundation
import Testing
@testable import HistoryKit
@testable import HelperCore
@testable import HelperServer

/// Made-up runs of two models. `look` with model: the project’s own notes, point 4.
final class MadeUpModels: LookSource, @unchecked Sendable {
    var all: [RunFact], asked: [RunQuery] = [], summaries = 0, coverage = FactCoverage(macs: [.init(mac: "pro", title: "Pro", to: Date(), complete: true), .init(mac: "mini", title: "Mini", to: Date(), complete: true)])
    init(_ all: [RunFact]) { self.all = all }
    private func matching(_ q: RunQuery) -> [RunFact] {
        all.filter { r in let last = r.lastRequest ?? r.started!; return last >= q.from && r.started! < q.to && (q.model == nil || r.models.contains { $0.id == q.model }) && (q.project == nil || r.project == q.project) && (q.provider == nil || r.provider.rawValue == q.provider) && (q.subagents || r.parent == nil) }.sorted { ($0.lastRequest ?? $0.started!) > ($1.lastRequest ?? $1.started!) }
    }
    func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage {
        asked.append(q); let list = matching(q), from = q.after.flatMap(Int.init) ?? 0, to = min(list.count, from + q.limit); return RunFactPage(runs: Array(list[from..<to]), next: to < list.count ? String(to) : nil, total: list.count, coverage: coverage)
    }
    func summary(_ q: RunQuery) async throws -> RunFactSummary {
        summaries += 1; let list = matching(q); var s = RunFactSummary(from: q.from, to: q.to, zone: "GMT", total: .init(id: "", chats: list.count { $0.parent == nil }), coverage: coverage)
        s.models = Dictionary(grouping: list.flatMap { r in r.models.map { ($0.id, r.parent == nil) } }, by: \.0).map { .init(id: $0.key, chats: $0.value.count { $0.1 }, subagents: $0.value.count { !$0.1 }) }; return s
    }
    func periods(from: Date, to: Date) async throws -> [LimitPeriod]? { nil }
    func specs() async throws -> [MacSpec]? { nil }
}

struct LookPairTests {
    static let old = "claude-opus-5-5", new = "claude-opus-5-6", now = Date(), first = now.addingTimeInterval(-20 * 86400)
    /// Numbered from 0 in time: the old model in the days before the new one came, the new one after it.
    static func run(_ i: Int, _ model: String, _ change: (inout RunFact) -> Void = { _ in }) -> RunFact {
        MadeUp.run(i) { r in r.run = "\(model)-\(i)"; r.models = [RunModel(id: model, requests: 1, tokens: 100)]; let days = Double(i % 19) + 0.3; r.started = first.addingTimeInterval((model == new ? days : -days) * 86400 + Double(i % 300) * 60); r.ended = r.started!.addingTimeInterval(600); r.lastRequest = r.ended; r.ownerPrompts = 2; r.tools = RunTools(used: 10, failed: 1); change(&r) }
    }
    static func many(_ model: String, _ n: Int, _ change: (Int, inout RunFact) -> Void = { _, _ in }) -> [RunFact] { (0..<n).map { i in run(i, model) { change(i, &$0) } } }
    func rig(_ m: any FactSource, used: [(String, String, Date)] = [("claude", LookPairTests.old, LookPairTests.first.addingTimeInterval(-90 * 86400)), ("claude", LookPairTests.new, LookPairTests.first)], changed: [(String, String?, String?, Double)] = []) async throws -> Rig {
        let r = try await Rig(); await r.fill(); r.server.router.factPlace.source = m; _ = try await ToolWatch(places: .real, db: r.ctx.db).log(mac: "pro", title: "Pro", from: Date())       // makes the tables, reads no file
        try await r.ctx.db.transaction { d in
            for u in used { try d.run("INSERT INTO setup_use(tool,kind,value,first) VALUES(?,?,?,?)", [.text(u.0), .text("model"), .text(u.1), .real(u.2.timeIntervalSince1970)]) }
            for c in changed { try d.run("INSERT INTO setup_change VALUES(?,?,?,?)", [.real(Self.now.addingTimeInterval(-c.3 * 86400).timeIntervalSince1970), .text(c.0), c.1.map { .text($0) } ?? .null, c.2.map { .text($0) } ?? .null]) }
        }
        return r
    }
    func look(_ r: Rig, _ args: Args = [:]) async throws -> (a: Answer, look: LookAnswer) { let a = await r.ask("look", ["question": "model"].merging(args) { $1 }); #expect(a.error == nil, "\(a.text)"); return (a, try Wire.decode(LookAnswer.self, from: #require(a.data))) }
    func measure(_ m: LookModels, _ k: LookMeasure.Kind) throws -> LookMeasure { try #require(m.measures.first { $0.id == k }) }

    // MARK: The tests of the figures
    @Test func theRankTestAgreesWithAWorkedExample() {
        #expect(LookMath.ranks(old: [1, 2, 3], new: [4, 5, 6]).rounded(3) == 1.964); #expect(LookMath.ranks(old: [4, 5, 6], new: [1, 2, 3]).rounded(3) == -1.964)
        // Ties share a rank: 1, 2.5, 2.5, 4 and a smaller spread.
        #expect(LookMath.ranks(old: [1, 2], new: [2, 3]).rounded(3) == 1.225); #expect(LookMath.ranks(old: [7, 7, 7], new: [7, 7]) == 0 && LookMath.ranks(old: [], new: [1]) == 0)
    }
    @Test func theShareTestAgreesWithAWorkedExample() {
        #expect(LookMath.shares(old: 20, of: 100, new: 40, of: 100).rounded(3) == 3.086); #expect(LookMath.shares(old: 0, of: 50, new: 0, of: 50) == 0 && LookMath.shares(old: 1, of: 0, new: 1, of: 5) == 0)
    }
    @Test func theMiddleAndTheMiddleHalf() { let s = LookMath.side([5, 1, 3, 2, 4]); #expect(s.known == 5 && s.value == 3 && s.low == 2 && s.high == 4); #expect(LookMath.side([]).value == nil && LookMath.middle([1, 2]) == 1.5 && LookMath.share(0, of: 0).value == nil) }
    @Test func fewUnclearLowerAndHigher() {
        let low = (0..<30).map { 100 + Double($0) }; func sure(_ o: [Double], _ n: [Double]) -> LookMeasure.Sure { LookMath.middles(.tokens, old: o, new: n).sure }
        #expect(sure(low, low.map { $0 * 2 }) == .higher && sure(low, low.map { $0 / 2 }) == .lower && sure(low, low) == .unclear); #expect(sure(Array(low.prefix(9)), low.map { $0 * 9 }) == .few && sure(Array(low.prefix(10)), low.map { $0 * 9 }) == .higher)
        // Clear by the test, and still less than a tenth apart.
        let flat = (0..<200).map { 1000 + Double($0) / 100 }; #expect(sure(flat, flat.map { $0 + 50 }) == .unclear && sure(flat, flat.map { $0 + 150 }) == .higher)
        func shares(_ a: Int, _ n: Int, _ b: Int, _ m: Int) -> LookMeasure.Sure { LookMath.shares(.reportedDone, old: (a, n), new: (b, m)).sure }
        #expect(shares(20, 100, 40, 100) == .higher && shares(40, 100, 20, 100) == .lower && shares(20, 100, 25, 100) == .unclear); #expect(shares(10, 19, 1, 100) == .few && shares(1, 200, 4, 200) == .few, "under 20 chats, or under 5 expected cases")
    }

    // MARK: Two models
    @Test func theNewestIsSetBesideTheOneBeforeIt() async throws {
        let m = MadeUpModels(Self.many(Self.old, 30) { i, r in r.tokens = RunTokens(input: 1000 + i) } + Self.many(Self.new, 24) { i, r in r.tokens = RunTokens(input: 3000 + i); r.effort = "xhigh" }), r = try await rig(m); defer { r.done() }
        let (a, l) = try await look(r), p = try #require(l.models); #expect(p.new.model == Self.new && p.old.model == Self.old && p.new.chats == 24 && p.old.chats == 30 && l.chats == 54 && p.projects == ["alpha"] && p.leftOut == 0 && p.limitStops == 0)
        #expect(p.new.runs.count == 12 && p.old.efforts == ["high": 30] && p.new.efforts == ["xhigh": 24] && abs(p.new.from.timeIntervalSince(Self.first)) < 1 && abs(p.old.from.timeIntervalSince(Self.first) + 30 * 86400) < 1)
        let t = try measure(p, .tokens); #expect(t.sure == .higher && t.old.value == 1014.5 && t.new.value == 3011.5 && t.old.low != nil); #expect(try measure(p, .prompts).sure == .unclear && measure(p, .active).sure == .unclear && measure(p, .reportedDone).new.known == 0)
        #expect(p.measures.map(\.id) == LookMeasure.Kind.allCases); #expect(p.choices.map(\.id) == [Self.new, Self.old] && p.choices.map(\.chats) == [24, 30])
        #expect(a.text.contains("These are not the same jobs. The efforts differ, so the cause cannot be known.") && a.next == ["MacAgentHelper changes --days 51"], "\(a.text) \(a.next)"); for w in ["better", "worse", "winner", "best"] { #expect(!a.text.lowercased().contains(w)) }
        #expect(m.asked.count == 2 && m.asked.map(\.model) == [Self.old, Self.new]); _ = try await look(r); #expect(m.asked.count == 2, "kept for the same question")
    }
    @Test func onlyProjectsWhereBothWorkedAndOnlyOneModel() async throws {
        let m = MadeUpModels(Self.many(Self.old, 20) { i, r in r.project = i < 12 ? "alpha" : "beta" } + Self.many(Self.new, 20) { i, r in r.project = i < 11 ? "alpha" : "gamma"; if i == 0 { r.models.append(RunModel(id: Self.old, requests: 1, tokens: 1)) }; if i == 1 { r.project = nil } }), r = try await rig(m); defer { r.done() }
        let p = try #require(try await look(r).look.models); #expect(p.old.chats == 12 && p.new.chats == 9 && p.projects == ["alpha"] && p.leftOut == 8 + 9 + 2, "\(p.leftOut)"); #expect(try measure(p, .tokens).sure == .few)
    }
    @Test func aChatWithBothModelsIsOnNeitherSide() async throws {
        let m = MadeUpModels(Self.many(Self.old, 12) + Self.many(Self.new, 12) + [Self.run(99, Self.old) { $0.run = "both"; $0.models.append(RunModel(id: Self.new, requests: 1, tokens: 1)); $0.lastRequest = Self.now }]), r = try await rig(m); defer { r.done() }
        let p = try #require(try await look(r).look.models); #expect(p.old.chats == 12 && p.new.chats == 12 && p.leftOut == 1)
    }
    /// Two models that work alike: chats that live for days must not make the older one look larger.
    @Test func aChatThatLivedForDaysIsOnNeitherSide() async throws {
        func long(_ m: String) -> [RunFact] { Self.many(m, 40) { i, r in if i % 2 == 0 { r.lastRequest = min(Self.now, r.started!.addingTimeInterval(9 * 86400)); r.ended = r.lastRequest; r.tokens = RunTokens(input: 50_000) } } }
        let early = (0..<20).map { i in Self.run(400 + i, Self.old) { $0.started = Self.first.addingTimeInterval(-60 * 86400); $0.tokens = RunTokens(input: 90_000) } }, young = (0..<5).map { i in Self.run(500 + i, Self.new) { $0.started = Self.now.addingTimeInterval(-3600); $0.ended = Self.now; $0.lastRequest = Self.now } }
        let m = MadeUpModels(long(Self.old) + long(Self.new) + early + young), r = try await rig(m); defer { r.done() }; let (a, l) = try await look(r), p = try #require(l.models)
        #expect(p.old.chats == 20 && p.new.chats == 20 && p.overADay == 65, "\(p.old.chats) \(p.new.chats) \(p.overADay ?? -1)"); #expect(try measure(p, .tokens).sure == .unclear && measure(p, .active).sure == .unclear); #expect(a.text.contains("65 other chats not compared."), "\(a.text)")
    }
    @Test func whatAChatCostsIsOnlySaidWhereAllOfItHasAPrice() async throws {
        let m = MadeUpModels(Self.many(Self.old, 20) { i, r in r.usd = 1 + Double(i) / 100 } + Self.many(Self.new, 20) { i, r in r.usd = 3 + Double(i) / 100; if i < 4 { r.usdPartial = true } }), r = try await rig(m); defer { r.done() }
        let c = try measure(#require(try await look(r).look.models), .cost); #expect(c.old.known == 20 && c.new.known == 16 && c.sure == .higher && c.new.value! > 3)
    }
    /// More than eighty bad ends far apart are still worked out, not called too few.
    @Test func manySecondTriesAreWorkedOut() async throws {
        let bad = (0..<200).map { i in Self.run(i, i % 2 == 0 ? Self.old : Self.new) { r in let d = Double(i / 2) * 0.18 + 0.1; r.started = Self.first.addingTimeInterval((i % 2 == 0 ? -d : d) * 86400); r.ended = r.started!.addingTimeInterval(600); r.lastRequest = r.ended; r.stop = .error } }
        let again = bad.enumerated().filter { $0.offset % 4 == 1 }.map { i, b in Self.run(600 + i, "claude-haiku-5") { $0.run = "again-\(i)"; $0.started = b.ended!.addingTimeInterval(600); $0.ended = $0.started; $0.lastRequest = $0.started } }
        let r = try await rig(MadeUpModels(bad + again)); defer { r.done() }; let t = try measure(#require(try await look(r).look.models), .triedAgain); #expect(t.old.known == 100 && t.new.known == 100 && t.new.value == 0.5 && t.old.value == 0 && t.sure == .higher, "\(t)")
    }
    @Test func aLimitIsInNoFigureOfTokensTimeOrErrors() async throws {
        let m = MadeUpModels(Self.many(Self.old, 30) + Self.many(Self.new, 30) { i, r in if i < 5 { r.stop = .limit; r.tokens = RunTokens(input: 9_000_000) } }), r = try await rig(m); defer { r.done() }
        let p = try #require(try await look(r).look.models); #expect(p.limitStops == 5 && p.new.chats == 30); #expect(try measure(p, .tokens).new.known == 25 && measure(p, .active).new.known == 25 && measure(p, .stoppedByError).new.known == 25 && measure(p, .tokens).new.high == 100)
    }
    @Test func aWholeChatHasItsSubAgentsOrIsNotKnown() async throws {
        let subs = [Self.run(200, Self.new) { $0.parent = "\(Self.new)-0"; $0.tokens = RunTokens(input: 900) }]
        let m = MadeUpModels(Self.many(Self.old, 12) + Self.many(Self.new, 12) { i, r in if i == 0 { r.subagents = 1 }; if i == 1 { r.subagents = 2 } } + subs), r = try await rig(m); defer { r.done() }
        let t = try measure(#require(try await look(r).look.models), .tokens); #expect(t.new.known == 11 && t.old.known == 12); var s = LookSide(); s.add(subs[0], only: Self.new, { $0 }, now: Self.now); s.add(Self.run(0, Self.new) { $0.subagents = 1 }, only: Self.new, { $0 }, now: Self.now); #expect(s.tokens(s.chats[0]) == 1000)
    }
    @Test func errorsAndSecondTries() async throws {
        let bad = Self.many(Self.new, 40) { i, r in if i % 2 == 0 { r.stop = .error } }, again = bad.enumerated().filter { $0.offset % 4 == 0 }.map { i, b in Self.run(300 + i, "claude-haiku-5") { $0.run = "again-\(i)"; $0.started = b.ended!.addingTimeInterval(3600); $0.ended = $0.started!.addingTimeInterval(60); $0.lastRequest = $0.ended } }
        let m = MadeUpModels(Self.many(Self.old, 40) + bad + again), r = try await rig(m); defer { r.done() }; let p = try #require(try await look(r).look.models)
        let e = try measure(p, .stoppedByError), t = try measure(p, .triedAgain); #expect(e.sure == .higher && e.new.value == 0.5 && e.old.value == 0 && e.new.low == nil); #expect(t.new.known == 40 && t.new.value! >= 0.25 && t.old.value == 0 && t.sure == .higher, "another try counts with whichever model it was: \(t)")
    }
    @Test func twoThingsChangedAtOnce() async throws {
        let changed: [(String, String?, String?, Double)] = [("claude.version", "3.1.0", "3.2.0", 21), ("claude.model", Self.old, Self.new, 20), ("codex.version", "1.0.0", "1.1.0", 20), ("claude.effort.\(Self.new)", nil, "high", 20), ("claude.effort", "high", "max", 19), ("claude.version", "3.0.0", "3.1.0", 70)]
        let r = try await rig(MadeUpModels(Self.many(Self.old, 12) + Self.many(Self.new, 12)), changed: changed); defer { r.done() }; let (a, l) = try await look(r)
        #expect(l.models?.alsoChanged == ["claude.effort", "claude.version"], "\(l.models?.alsoChanged ?? [])"); #expect(a.text.contains("changed too, so the cause cannot be known."), "\(a.text)")
    }
    @Test func bothCanBeChosenAndAProjectToo() async throws {
        let third = "claude-haiku-5", m = MadeUpModels(Self.many(Self.old, 12) + Self.many(Self.new, 12) + Self.many(third, 5) + Self.many(Self.old, 3) { $1.run += "b"; $1.project = "beta" }), r = try await rig(m); defer { r.done() }
        #expect(try await look(r).look.models?.old.model == Self.old); let p = try #require(try await look(r, ["old": .string(third), "new": .string(Self.new)]).look.models); #expect(p.old.model == third && p.old.chats == 5 && p.new.chats == 12 && p.measures.first?.sure == .few)
        let b = try await look(r, ["project": "beta"]).look; #expect(b.models == nil && b.project == "beta")
        #expect(await r.ask("look", ["question": "model", "new": "claude-none-1"]).error?.code == .notFound); #expect(await r.ask("look", ["question": "model", "new": "/etc/x"]).error?.code == .usage); #expect(await r.ask("look", ["question": "model", "old": .string(Self.new), "new": .string(Self.new)]).error?.code == .usage)
    }
    @Test func noSecondModel() async throws {
        let one = try await rig(MadeUpModels(Self.many(Self.new, 30))); defer { one.done() }; let (a, l) = try await look(one); #expect(l.models == nil && l.chats == 30 && a.outcome == .partial && a.text.contains("no two models to compare"), "\(a.text)")
        let none = try await rig(MadeUpModels([]), used: []); defer { none.done() }; let b = try await look(none); #expect(b.look.models == nil && b.look.chats == 0 && b.look.tokens == nil)
        // Another maker's model is no older one of this.
        let other = try await rig(MadeUpModels(Self.many("gpt-6.2", 20) { $1.provider = .codex; $1.started! -= 40 * 86400; $1.ended = nil; $1.lastRequest = $1.started } + Self.many(Self.new, 20))); defer { other.done() }; #expect(try await look(other).look.models == nil)
    }
    /// What another Mac said of its first use counts when it is the earlier one. Nobody is asked now.
    @Test func theFirstUseOnAnotherMacCounts() async throws {
        let r = try await rig(MadeUpModels(Self.many(Self.old, 12) + Self.many(Self.new, 12)), used: [("claude", Self.old, Self.first.addingTimeInterval(-90 * 86400)), ("claude", Self.new, Self.now)]); defer { r.done() }
        let far = ToolLog(mac: "mini", title: "Mini", since: Self.first, now: [:], changes: [], used: [.init(at: Self.first, tool: "claude", kind: "model", value: Self.new)]); try await r.ctx.db.set("setup.peer.mini", String(decoding: Wire.encoder().encode(far), as: UTF8.self))
        #expect(try await look(r).look.models?.new.chats == 12)
    }
    @Test func aMacThatIsBehindIsSaidFirst() async throws {
        let m = MadeUpModels(Self.many(Self.old, 12) + Self.many(Self.new, 12)); m.coverage.macs.removeLast(); let r = try await rig(m); defer { r.done() }; let (a, l) = try await look(r); #expect(a.outcome == .partial && a.text.hasPrefix("Not complete: \"Mini\" sent nothing.") && l.models != nil, "\(a.text)")
    }
    /// The real index and count, from made-up chats in a temporary home: the same words the window and agents get.
    @Test func theRealRecordAnswersAllFour() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ah-" + UUID().uuidString), chats = base.appending(path: "chats/project"); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: base) }
        for (s, days, model) in [("a1", 10.0, Self.old), ("a2", 9, Self.old), ("b1", 3, Self.new), ("b2", 3, Self.new), ("b3", 3, Self.new)] {
            let at = -days * 1440, lines = [LookBackWholeTests.line(s, s + "-p", at, "Marzipan signing fails in /Users/person/private/alpha/Secret.swift"), LookBackWholeTests.line(s, s + "-1", at + 1, tokens: 100), LookBackWholeTests.line(s, s + "-2", at + 2, tokens: 100)]
            try Data(lines.map { $0.replacingOccurrences(of: "claude-opus-5-6", with: model) + "\n" }.joined().utf8).write(to: chats.appending(path: s + ".jsonl"))
        }
        let ctx = HelperContext(config: try ConfigStore(url: base.appending(path: "c.json")), db: try Database(path: base.appending(path: "k.sqlite").path)); try await ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }
        let engine = HistoryEngine(ctx, roots: [base.appending(path: "chats")], usage: [UsageRoot(url: base.appending(path: "chats"), folder: "claude:default")], home: "/Users/person", rest: 0); _ = await engine.index(deadline: 30); await engine.countUsage(deadline: 30); await engine.joinRuns(nil, deadline: 30)
        let r = try await Rig(history: engine); defer { r.done() }; await r.fill(); try await ToolWatch(places: .real, db: r.ctx.db).noteUse(engine, uses: engine); var out: [Answer] = []
        for (q, range, n, tokens) in [("done", "7d", 3, 672), ("tokens", "30d", 5, 1120), ("circles", "30d", 5, 1120)] {
            let a = await r.ask("look", ["question": .string(q), "range": .string(range)]); out.append(a); let l = try Wire.decode(LookAnswer.self, from: #require(a.data, "\(a)")); #expect(l.chats == n && l.tokens == tokens && l.projects?.map(\.id) == ["alpha"] && l.parts?.reduce(0) { $0 + $1.chats } == n, "\(a.text)")
        }
        let a = await r.ask("look", ["question": "model"]); out.append(a); let data = try #require(a.data, "\(a)"), told = try Wire.decode(LookAnswer.self, from: data), p = try #require(told.models, "\(a.text)")
        #expect(p.old.model == Self.old && p.new.model == Self.new && p.old.chats == 2 && p.new.chats == 3 && p.projects == ["alpha"]); #expect(try measure(p, .tokens).new.value == 224 && measure(p, .tokens).sure == .few)
        for x in out { let s = String(decoding: try x.written(), as: UTF8.self); for bad in ["arzipan", "/Users", "Secret.swift"] { #expect(!s.contains(bad), "\(bad) in \(s.prefix(300))") } }
    }
    @Test func fiveThousandRunsAreQuick() async throws {
        let r = try await rig(MadeUpModels(Self.many(Self.old, 2500) { i, r in r.tokens = RunTokens(input: i); r.project = "p\(i % 30)" } + Self.many(Self.new, 2500) { i, r in r.tokens = RunTokens(input: i); r.project = "p\(i % 30)" })); defer { r.done() }
        let t = ContinuousClock.now, p = try await look(r).look.models, took = ContinuousClock.now - t; #expect(p?.old.chats == 2500 && p?.new.chats == 2500); #expect(took < .seconds(5), "\(took)")
    }
}
private extension Double { func rounded(_ n: Int) -> Double { let k = pow(10, Double(n)); return (self * k).rounded() / k } }
