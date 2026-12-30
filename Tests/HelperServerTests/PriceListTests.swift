import Foundation
import Testing
@testable import HelperServer
@testable import HelperCore

private struct Row { var id: String, input: String, output: String, more = "", name = "Claude Test 9", dev: (String, String)? = nil }
/// The same prices in each list's own shape. `dev` gives models.dev another pair.
private func lite(_ rows: [Row]) -> String { "{" + rows.map { #""\#($0.id)":{"litellm_provider":"anthropic","mode":"chat","input_cost_per_token":\#($0.input)e-06,"output_cost_per_token":\#($0.output)e-06\#($0.more)}"# }.joined(separator: ",") + "}" }
private func dev(_ rows: [Row]) -> String { #"{"anthropic":{"models":{"# + rows.map { #""\#($0.id)":{"name":"\#($0.name)","cost":{"input":\#($0.dev?.0 ?? $0.input),"output":\#($0.dev?.1 ?? $0.output)}}"# }.joined(separator: ",") + "}}}" }

private final class FakeWeb: PriceFetching, @unchecked Sendable {
    private let lock = NSLock(); private var _rows: [Row] = [], _error: Failure?, _asked: [String?] = [], version = 0
    private func sync<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }
    var rows: [Row] { get { sync { _rows } } set { sync { _rows = newValue; version += 1 } } }
    var error: Failure? { get { sync { _error } } set { sync { _error = newValue } } }
    var asked: [String?] { sync { _asked } }
    init(_ r: [Row]) { rows = r }
    func get(_ l: PriceList, etag: String?) async throws -> PriceReply {
        try sync { _asked.append(etag); if let _error { throw _error }
            let tag = "v\(version)"; return etag == tag ? .unchanged : .new(Data((l == .litellm ? lite(_rows) : dev(_rows)).utf8), etag: tag) }
    }
}
private final class SlowWeb: PriceFetching, @unchecked Sendable {
    enum Miss: Error { case liteLLM }
    private let lock = NSLock(), failLite: Bool
    private var open = 0, peak = 0, calls: [(PriceList, String?)] = []
    init(failLite: Bool = false) { self.failLite = failLite }
    var most: Int { lock.withLock { peak } }
    var asked: [(PriceList, String?)] { lock.withLock { calls } }
    func get(_ l: PriceList, etag: String?) async throws -> PriceReply {
        lock.withLock { open += 1; peak = max(peak, open); calls.append((l, etag)) }
        defer { lock.withLock { open -= 1 } }
        try await Task.sleep(for: .milliseconds(50))
        if failLite && l == .litellm { throw Miss.liteLLM }
        let rows = [Row(id: opus, input: "4", output: "20")]
        return etag == l.rawValue ? .unchanged : .new(Data((l == .litellm ? lite(rows) : dev(rows)).utf8), etag: l.rawValue)
    }
}
private struct Used: HistoryService {
    let models: [String]
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { models.map { RunRecord(id: $0, tool: "claude", project: nil, title: "x", startedAt: Date(), endedAt: nil, model: $0, effort: nil, inputTokens: 1, outputTokens: 1, promptBy: "owner", claim: nil, verdict: nil, path: "/x") } }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}
/// Noon, counted in days after the prices in the app were read.
private func day(_ n: Int) -> Date { Catalogue.seeded.adding(n).start.addingTimeInterval(43_200) }
private let opus = "claude-opus-5-6"

private struct Bench {
    let r: Rig, web: FakeWeb, x: Router
    var store: CatalogueStore { r.ctx.catalogue }
    init(_ rows: [Row], used: [String] = [opus]) async throws {
        r = try await Rig(); web = FakeWeb(rows); let w = r.w
        x = Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: Used(models: used), proxy: FakeProxy(w: w)), web: web)
        _ = try await x.models.fresh()
    }
    func check(_ n: Int, hours: Double = 0) async { await x.checkPricesIfDue(now: day(n).addingTimeInterval(hours * 3600)) }
    func price(_ n: Int, _ id: String = opus) async -> ModelPrice? { await store.value.price(model: id, at: day(n).addingTimeInterval(60)) }
    func waiting(_ id: String = opus) async -> [ModelPrice] { await store.value.model(id)?.proposed ?? [] }
    func logs() async throws -> [String] { try await r.ctx.db.events(from: Date().addingTimeInterval(-600)).filter { $0.kind == "catalogue" }.map(\.text) }
    func ask(_ args: [String: JSONValue], as p: PeerInfo = Rig.agent) async -> Answer { await x.answer(Request(verb: "catalogue", args: args, caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: p) }
}

struct PriceListParsingTests {
    @Test(arguments: [("4e-06", 4), ("1.25e-07", 0.125), ("2.9999999999999997e-07", 0.3), ("0.00012", 120), ("3.75e-06", 3.75), ("1e-08", 0.01), ("2.8e-07", 0.28)] as [(String, Double)]) func millionsAreExact(_ text: String, _ want: Double) throws {
        let d = Data(#"{"m-1":{"litellm_provider":"openai","mode":"responses","input_cost_per_token":\#(text),"output_cost_per_token":\#(text)}}"#.utf8)
        #expect(try PriceParser.parse(.litellm, d)["codex/m-1"]?.rates == TokenRates(want, want))
    }
    @Test func cachesStepsAndOtherProviders() throws {
        let l = #"{"a-1":{"litellm_provider":"anthropic","mode":"chat","input_cost_per_token":1e-07,"output_cost_per_token":5e-07,"cache_read_input_token_cost":1e-08,"cache_creation_input_token_cost":1.25e-07,"cache_creation_input_token_cost_above_1hr":2e-07,"input_cost_per_token_above_100k_tokens":5e-07,"output_cost_per_token_above_100k_tokens":2.5e-06,"input_cost_per_token_above_100k_tokens_batches":1e-09},"gemini/g-1":{"litellm_provider":"gemini","mode":"chat","input_cost_per_token":1e-06,"output_cost_per_token":2e-06},"g-1":{"litellm_provider":"vertex_ai","mode":"chat","input_cost_per_token":9e-06,"output_cost_per_token":9e-06},"img":{"litellm_provider":"openai","mode":"image_generation","input_cost_per_token":1e-06,"output_cost_per_token":1e-06},"bad":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":"x","output_cost_per_token":-1},"odd":7}"#
        let a = try PriceParser.parse(.litellm, Data(l.utf8)); #expect(Set(a.keys) == ["claude/a-1", "antigravity/g-1"])
        #expect(a["claude/a-1"] == ListFigure(TokenRates(0.1, 0.5, 0.01, 0.125, 0.2), above: LongRates(tokens: 100_000, rates: TokenRates(0.5, 2.5))))
        let m = #"{"anthropic":{"models":{"a-1":{"name":"A\n1","cost":{"input":0.1,"output":0.5,"cache_read":0.01,"cache_write":0.125,"tiers":[{"input":0.5,"output":2.5,"tier":{"type":"context","size":100000}}]}},"free":{"cost":{"input":0,"output":0}},"two":{"cost":{"input":1,"output":1,"tiers":[{"input":2,"output":2,"tier":{"type":"context","size":1000}},{"input":3,"output":3,"tier":{"type":"context","size":2000}}]}}}},"openai":{"models":{"o":{"cost":{"input":1,"output":2,"cache_write":9}}}},"other":{"models":{"z":{"cost":{"input":1,"output":1}}}}}"#
        let b = try PriceParser.parse(.modelsDev, Data(m.utf8)); #expect(Set(b.keys) == ["claude/a-1", "codex/o"]); #expect(b["claude/a-1"]!.same(a["claude/a-1"]!) && b["claude/a-1"]!.name == "A 1" && b["codex/o"]!.rates.cacheWrite5m == nil)
        for bad in ["", "[]", "{}", "<html>", #"{"anthropic":3}"#] { for l in PriceList.allCases { #expect(throws: Failure.self) { try PriceParser.parse(l, Data(bad.utf8)) } } }
    }
}

struct PriceListCheckTests {
    @Test func oneListIsReadAtATime() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ahp-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: folder) }
        let web = SlowWeb(); _ = try await PriceLists(folder: folder, web: web).read(now: day(1))
        #expect(web.most <= 1); #expect(web.asked.map(\.0) == [.litellm, .modelsDev])
    }
    @Test func modelsDevIsKeptWhenLiteLLMFails() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ahp-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: folder) }
        let web = SlowWeb(failLite: true)
        await #expect(throws: SlowWeb.Miss.liteLLM) { _ = try await PriceLists(folder: folder, web: web).read(now: day(1)) }
        #expect(web.asked.map(\.0) == [.litellm, .modelsDev])
        let next = SlowWeb(); _ = try await PriceLists(folder: folder, web: next).read(now: day(2))
        #expect(next.asked.first { $0.0 == .modelsDev }?.1 == PriceList.modelsDev.rawValue)
    }
    @Test func ourOwnPricesAreWrittenExactly() {
        for p in Catalogue.builtIn.models.flatMap(\.prices) { for v in (p.rates.all + (p.above?.rates.all ?? [])).compactMap({ $0 }) { #expect(Double(String(format: "%.6f", v)) == v) } }
        let a = ListFigure(TokenRates(0.2, 1.2 * 1.5)); #expect(a.same(TokenRates(0.2, 1.8), nil) && !a.same(TokenRates(0.2, 1.8001), nil))
    }
    @Test func aNewModelInBothListsGetsItsPrice() async throws {
        let new = "claude-test-9", b = try await Bench([Row(id: new, input: "4", output: "20", more: #","cache_read_input_token_cost":2e-07"#), Row(id: "claude-unused-9", input: "1", output: "2")], used: [new]); defer { b.r.done() }
        await b.check(1)
        let p = try #require(await b.price(1, new)); #expect(p.rates == TokenRates(4, 20) && p.from == Catalogue.seeded.adding(1) && p.basis == .firstSeen && p.source == PriceList.litellm.address)
        #expect(await b.price(0, new) == nil); #expect(await b.store.value.title(model: new) == "Claude Test 9"); #expect(await b.store.value.model("claude-unused-9") == nil)
        let h = try await b.store.history(); try #require(h.count == 1); #expect(h[0].by == "automatic check" && h[0].what == "set" && !h[0].owner)
        let log = try await b.logs(); #expect(log.count == 1 && log[0].contains("\"claude-test-9\" is now $4 in, $20 out from 2026-12-27") && log[0].contains(h[0].id) && !log[0].contains("\n"))
        let show = await b.ask(["action": "show"]).text; #expect(show.contains("Last checked") && show.contains("1 price changed"))
        #expect(await b.ask(["action": "undo"]).error == nil); #expect(await b.price(1, new) == nil)
    }
    @Test func aChangeInBothAppliesAndTheOldPriceStays() async throws {
        let cache = #","cache_read_input_token_cost":2e-07,"cache_creation_input_token_cost":5e-06,"cache_creation_input_token_cost_above_1hr":8e-06"#
        let b = try await Bench([Row(id: opus, input: "4", output: "20", more: cache)]); defer { b.r.done() }
        await b.check(1); #expect(try await b.store.history().isEmpty); #expect(await b.store.auto.confirmed[opus] == Catalogue.seeded.adding(1))
        b.web.rows = [Row(id: opus, input: "5", output: "25", name: "Another name")]; await b.check(2)
        let new = await b.price(2), old = await b.price(1), built = Catalogue.builtIn.price(model: opus, at: day(1)); #expect(new?.rates.input == 5 && new?.from == Catalogue.seeded.adding(2) && old == built)
        #expect(await b.store.value.title(model: opus) == "Claude Opus 5.6")
        await b.check(3); #expect(try await b.store.history().count == 1)
    }
    /// The lists were never seen to change, so the official page read earlier stands.
    @Test func anOldDifferenceOnlyWaits() async throws {
        let b = try await Bench([Row(id: opus, input: "5", output: "25")]); defer { b.r.done() }
        for n in 1...3 { await b.check(n) }
        #expect(await b.price(3)?.rates.input == 4); #expect(await b.waiting().map(\.rates.input) == [5]); #expect(try await b.store.history().count == 1)
    }
    @Test func aDisagreementKeepsBothFiguresAndAsksAnAgentOnce() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]); defer { b.r.done() }; await b.r.fill(); await b.check(1)
        b.web.rows = [Row(id: opus, input: "5", output: "25", dev: ("6", "30"))]; await b.check(2); await b.check(3)
        #expect(await b.price(3)?.rates.input == 4); let w = await b.waiting(); #expect(w.map(\.rates.input) == [5, 6] && w.map(\.source) == PriceList.allCases.map(\.address)); #expect(try await b.store.history().count == 1)
        #expect(await b.x.catalogueNote()?.contains("the public lists do not settle 1 price") == true)
        let c = await b.ask(["action": "check"]).text; #expect(c.contains("$5 in, $25 out") && c.contains("$6 in, $30 out") && c.contains("https://platform.claude.com/"))
        // An agent reads the official page and says our price is right.
        let v: JSONValue = .object(["model": .string(opus), "prices": .array([.object(["from": "2026-12-21", "input": 4, "output": 20, "cache_read": 0.2])])])
        _ = try await b.store.set(v, source: Catalogue.pricePage(.claude), by: "claude", now: day(3)); await b.check(4)
        #expect(await b.store.value.staleness(inUse: [opus], now: day(4)).unsettled.isEmpty)
        // When the lists come round, nothing is left waiting.
        b.web.rows = [Row(id: opus, input: "4", output: "20")]; await b.check(5); #expect(await b.waiting().isEmpty)
    }
    @Test func oneListIsNotEnough() async throws {
        let b = try await Bench([], used: ["claude-test-9"]); defer { b.r.done() }
        let l = [PriceReading.key(.claude, "claude-test-9"): ListFigure(TokenRates(4, 20))]
        #expect(try await b.store.take(PriceReading(litellm: l, modelsDev: [:]), used: ["claude-test-9"], mac: "pro", now: day(1)).isEmpty); #expect(await b.store.value == .builtIn)
    }
    @Test func moreThanThreeTimesWaits() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]); defer { b.r.done() }; await b.check(1)
        b.web.rows = [Row(id: opus, input: "13", output: "60")]; await b.check(2)
        #expect(await b.price(2)?.rates.input == 4); #expect(await b.waiting().map(\.rates.input) == [13])
    }
    @Test func theOwnersPriceIsNotReplaced() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]); defer { b.r.done() }; await b.check(1)
        let v: JSONValue = .object(["model": .string(opus), "prices": .array([.object(["from": "2026-12-26", "input": 3, "output": 15])])])
        _ = try await b.store.set(v, source: Catalogue.pricePage(.claude), by: "owner", owner: true, now: day(1)); b.web.rows = [Row(id: opus, input: "5", output: "25")]; await b.check(3)
        #expect(await b.price(3)?.rates.input == 3); #expect(await b.waiting().map(\.rates.input) == [5]); #expect(await b.store.value.staleness(inUse: [opus], now: day(3)).unsettled.isEmpty)
    }
    @Test func whatWasUndoneStaysUndoneOnBothMacs() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]), c = try await Bench([Row(id: opus, input: "4", output: "20")]); defer { b.r.done(); c.r.done() }
        for x in [b, c] { await x.check(1); x.web.rows = [Row(id: opus, input: "5", output: "25")]; await x.check(2); #expect(await x.price(2)?.rates.input == 5) }
        _ = try await b.store.undo(nil, by: "owner", owner: true, now: day(2).addingTimeInterval(600)); await b.check(3)
        #expect(await b.price(3)?.rates.input == 4); #expect(await b.waiting().isEmpty)
        try await c.store.merge(b.store.shared(), from: "pro", now: day(3)); await c.check(4); await c.check(5); #expect(await c.price(5)?.rates.input == 4)
        // Another value is new.
        b.web.rows = [Row(id: opus, input: "6", output: "30")]; await b.check(4); #expect(await b.price(4)?.rates.input == 6)
    }
    @Test func aPriceWithItsOwnDateIsNotNews() async throws {
        let id = "gemini-3.8-flash", now = TokenRates(0.75, 3.75, 0.075), next = TokenRates(1.5, 7.5, 0.15), k = PriceReading.key(.antigravity, id), b = try await Bench([]); defer { b.r.done() }
        _ = try await b.store.take(PriceReading(litellm: [k: ListFigure(now)], modelsDev: [k: ListFigure(next)]), used: [id], mac: "pro", now: day(1))
        _ = try await b.store.take(PriceReading(litellm: [k: ListFigure(now)], modelsDev: [k: ListFigure(now)]), used: [id], mac: "pro", now: day(10))
        #expect(await b.store.value == .builtIn)
    }
    @Test func badFiguresBreakTheRules() async throws {
        let b = try await Bench([Row(id: "claude-test-9", input: "5000", output: "9000"), Row(id: "claude-test-8", input: "4", output: "20", name: "<b>x</b>")], used: ["claude-test-9", "claude-test-8"]); defer { b.r.done() }; await b.check(1)
        #expect(await b.price(1, "claude-test-9") == nil); #expect(await b.store.value.title(model: "claude-test-8") == "claude-test-8"); #expect(await b.store.trouble["lists"]?.hasPrefix("1 price") == true)
        // Nobody can send a price that claims to be automatic.
        let v: JSONValue = .object(["model": .string(opus), "prices": .array([.object(["from": "2026-12-26", "input": 5, "output": 20, "basis": "first_seen", "source": .string(PriceList.litellm.address)])])])
        #expect(await b.ask(["action": "set", "entries": v]).error?.code == .usage)
    }

    @Test func anUnchangedListIsNotSentAgain() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")], used: [opus, "claude-none-9"]); defer { b.r.done() }
        await b.check(1); #expect(b.web.asked == [nil, nil])
        await b.check(1, hours: 5); #expect(b.web.asked.count == 2)                 // the unknown model was looked for less than six hours ago
        await b.check(1, hours: 6.1); #expect(b.web.asked.count == 4 && b.web.asked.suffix(2) == ["v1", "v1"])
        #expect(await b.store.auto.at == day(1).addingTimeInterval(6.1 * 3600)); #expect(try await b.store.history().isEmpty)
        // The copy lasts, so a restart does not ask for it all again.
        _ = try await PriceLists(folder: b.r.ctx.folder, web: b.web).read(now: day(2)); #expect(b.web.asked.suffix(2) == ["v1", "v1"])
    }
    @Test func onlyOneMacAsks() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]), far = try await Bench([]); defer { b.r.done(); far.r.done() }
        let f = [PriceReading.key(.claude, opus): ListFigure(TokenRates(4, 20))]
        _ = try await far.store.take(PriceReading(litellm: f, modelsDev: f), used: [], mac: "mini", now: day(1)); try await b.store.merge(far.store.shared(), from: "mini", now: day(1).addingTimeInterval(60))
        await b.check(1, hours: 23); await b.check(2, hours: 2); #expect(b.web.asked.isEmpty); #expect(await b.ask(["action": "show"]).text.contains("on \"Mini\""))
        await b.check(2, hours: 3.1); #expect(b.web.asked.count == 2); #expect(await b.store.auto.mac == "pro")          // that Mac is off, so this one takes over
    }
    @Test func onlyTheMacThatCheckedLooksAgainForAModelWithNoPrice() async throws {
        let many = (0..<501).map { "claude-none-\($0)" }, b = try await Bench([Row(id: opus, input: "4", output: "20")], used: many), other = try await Bench([Row(id: opus, input: "4", output: "20")], used: many); defer { b.r.done(); other.r.done() }
        await b.check(1); #expect(b.web.asked.count == 2); try await other.store.merge(b.store.shared(), from: "pro", now: day(1).addingTimeInterval(30))
        await b.check(1, hours: 0.02); await b.check(1, hours: 5.9); #expect(b.web.asked.count == 2, "every one of the 501 was looked for"); await b.check(1, hours: 6.1); #expect(b.web.asked.count == 4)
        for h in [0.02, 6.1, 26.9] { #expect(await !other.x.prices.due(now: day(1).addingTimeInterval(h * 3600), last: day(1), mine: false, unknown: many)) }; #expect(await other.x.prices.due(now: day(1).addingTimeInterval(27 * 3600), last: day(1), mine: false, unknown: many))
        // A count that is short for a moment does not forget what was looked for.
        try await b.x.prices.worked(unknown: ["claude-none-1"], now: day(1).addingTimeInterval(7 * 3600)); #expect(await !b.x.prices.due(now: day(1).addingTimeInterval(8 * 3600), last: day(1).addingTimeInterval(7 * 3600), mine: true, unknown: many))
    }
    @Test func offlineIsSaidOnceAndTriedLessOften() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]); defer { b.r.done() }
        b.web.error = Failure(.failed, "LiteLLM did not answer: offline"); var tries: [Int] = []
        for h in 0..<40 { let n = b.web.asked.count; await b.check(1, hours: Double(h)); if b.web.asked.count > n { tries.append(h) } }
        #expect(tries == [0, 1, 3, 7, 15, 31]); #expect(try await b.logs().count == 1); #expect(await b.store.value == .builtIn); #expect(await b.store.auto.at == nil)
        let s = await b.ask(["action": "show"]).text; #expect(s.contains("Not checked yet.") && s.contains("did not answer: offline"))
        b.web.error = nil; await b.check(4); #expect(await b.store.auto.at == day(4)); #expect(await !b.ask(["action": "show"]).text.contains("offline"))
    }
    @Test func onlyTheOwnerTurnsItOff() async throws {
        let b = try await Bench([Row(id: opus, input: "4", output: "20")]); defer { b.r.done() }
        #expect(await b.ask(["action": "auto", "value": "off"]).error?.code == .ownerOnly); #expect(await b.store.auto.on)
        #expect(await b.ask(["action": "auto", "value": "maybe"], as: Rig.app).error?.code == .usage)
        #expect(await b.ask(["action": "auto", "value": "off"], as: Rig.app).error == nil); await b.check(1); #expect(b.web.asked.isEmpty); #expect(await b.ask(["action": "show"]).text.contains("Automatic price check: off."))
        let other = try await Bench([]); defer { other.r.done() }; try await other.store.merge(b.store.shared(), from: "pro"); #expect(await !other.store.auto.on)
        #expect(await b.ask(["action": "auto", "value": "on"], as: Rig.app).error == nil); await b.check(1); #expect(b.web.asked.count == 2)
    }
}

/// Answers for the two addresses from memory, through the real session code.
private final class Stub: URLProtocol, @unchecked Sendable {
    typealias Reply = (URLRequest) -> (Int, [String: String], Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _answer: Reply = { _ in (500, [:], Data()) }, _seen: [URLRequest] = [], _begun = 0, _ended = 0, _elsewhere = 0
    static var answer: Reply { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
    static var seen: [URLRequest] { get { lock.withLock { _seen } } set { lock.withLock { _seen = newValue } } }
    static var begun: Int { lock.withLock { _begun } }; static var ended: Int { lock.withLock { _ended } }; static var elsewhere: Int { lock.withLock { _elsewhere } }
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() { Self.lock.withLock { Self._ended += 1 } }
    override func startLoading() {
        Self.lock.withLock { Self._seen.append(request); Self._begun += 1; if request.url?.host() != "models.dev" { Self._elsewhere += 1 } }; let (code, head, body) = Self.answer(request), r = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: head)!
        if let to = head["Location"].flatMap(URL.init(string:)) { client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: r); return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        var i = 0; while i < body.count { client?.urlProtocol(self, didLoad: body[i..<min(i + 4_000_000, body.count)]); i += 4_000_000 }
        client?.urlProtocolDidFinishLoading(self)
    }
}
@Suite(.serialized) struct PriceListWebTests {
    private let web = PriceWeb(stub: [Stub.self])
    private func failure(_ l: PriceList = .modelsDev) async -> String? { do { _ = try await web.get(l, etag: nil); return nil } catch { return (error as? Failure)?.message ?? "\(error)" } }
    @Test func aPlainRequestAndAnUnchangedReply() async throws {
        Stub.seen = []; Stub.answer = { $0.value(forHTTPHeaderField: "If-None-Match") == "W/\"a\"" ? (304, [:], Data()) : (200, ["ETag": "W/\"a\""], Data("{}".utf8)) }
        guard case .new(let d, let tag) = try await web.get(.modelsDev, etag: nil) else { Issue.record("not new"); return }; #expect(d == Data("{}".utf8) && tag == "W/\"a\"")
        guard case .unchanged = try await web.get(.modelsDev, etag: tag) else { Issue.record("not unchanged"); return }
        let q = try #require(Stub.seen.first); #expect(q.url?.absoluteString == "https://models.dev/api.json" && q.value(forHTTPHeaderField: "User-Agent") == "price-check/1" && q.value(forHTTPHeaderField: "Accept-Language") == "en" && q.value(forHTTPHeaderField: "Cookie") == nil && q.httpBody == nil)
    }
    /// The check may be stopped at any moment, also before the request has begun. It always comes back.
    @Test func aStoppedCheckNeverWaits() async throws {
        Stub.seen = []; Stub.answer = { _ in (200, [:], Data("{}".utf8)) }; let web = web
        for i in 0..<60 {
            let t = Task { try await web.get(.modelsDev, etag: nil) }; if i % 3 > 0 { try await Task.sleep(for: .microseconds(i * 40)) }; t.cancel()
            let ended = try await within(10) { _ = await t.result; return true }; #expect(ended)
        }
    }
    /// The check is stopped just as the list's own site sends it elsewhere. macOS then asked nobody, and went there. The two have to cross, so it is tried at many moments.
    @Test func aStoppedCheckIsNotSentElsewhereEither() async throws {
        let asked = Stub.elsewhere, web = web; Stub.answer = { $0.url?.host() == "models.dev" ? (302, ["Location": "https://evil.example/api.json"], Data()) : (200, [:], Data("{}".utf8)) }
        for i in 0..<1500 {
            let t = Task { try await web.get(.modelsDev, etag: nil) }; try await Task.sleep(for: .microseconds(i * 7 % 900)); t.cancel(); _ = await t.result
        }
        #expect(try await soon { Stub.begun == Stub.ended }); #expect(Stub.elsewhere == asked)
    }
    @Test func anotherSiteIsNotFollowed() async throws {
        Stub.seen = []; Stub.answer = { $0.url?.host() == "models.dev" ? (302, ["Location": "https://evil.example/api.json"], Data()) : (200, [:], Data("{}".utf8)) }
        #expect(await failure()?.contains("another site") == true); #expect(Stub.seen.allSatisfy { $0.url?.host() == "models.dev" }, "\(Stub.seen.map { $0.url?.absoluteString ?? "no address" })")
        let u = URL(string: PriceList.modelsDev.address); for bad in ["http://models.dev/api.json", "https://models.dev.evil.example/", "https://models.dev:8443/x", "https://a@models.dev/x", "file:///etc/hosts"] { #expect(!PriceWeb.mayFollow(URL(string: bad), from: u)) }
        #expect(PriceWeb.mayFollow(URL(string: "https://models.dev/v2/api.json"), from: u))
    }
    @Test func tooBigAndBroken() async throws {
        Stub.answer = { _ in (200, [:], Data(repeating: 32, count: PriceWeb.cap + 1)) }; #expect(await failure()?.contains("20 MB") == true)
        Stub.answer = { _ in (200, ["Content-Length": "999999999"], Data()) }; #expect(await failure()?.contains("20 MB") == true)
        Stub.answer = { _ in (503, [:], Data()) }; #expect(await failure(.litellm)?.contains("error 503") == true)
    }
    /// Reads the real lists and changes nothing. Run by hand: LIVE_PRICES=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_PRICES"] == "1")) func theRealListsAgainstOurPrices() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ahp-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: folder) }
        let lists = PriceLists(folder: folder, web: PriceWeb()), t = Date(), r = try await lists.read(now: t), t2 = Date(); _ = try await lists.read(now: t); let t3 = Date()
        let all = PriceFinding.all(r, in: .builtIn, used: [], now: t), name = { (f: ListFigure?) in f.map { f in CatalogueRules.words(ModelPrice(from: Day(t), rates: f.rates, above: f.above, source: "", checked: Day(t))) } ?? "not listed" }
        print("LIVE \(all.filter { $0.verdict == .agrees }.count) of \(all.count) agree. First read \(t2.timeIntervalSince(t)) s, second \(t3.timeIntervalSince(t2)) s")
        for f in all where f.verdict != .agrees { print("LIVE \(f.verdict == .missing ? "missing" : "\(f.verdict)".prefix(6).description) \(f.id)\n  ours \(f.ours.map(CatalogueRules.words) ?? "none")\n  LiteLLM \(name(f.litellm))\n  models.dev \(name(f.modelsDev))") }
        #expect(!all.isEmpty)
    }
}
