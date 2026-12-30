import Foundation
import Testing
@testable import HelperServer
import HelperCore

private struct Used: HistoryService {
    let models: [String]
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { models.map { RunRecord(id: $0, tool: "claude", project: nil, title: "x", startedAt: Date(), endedAt: nil, model: $0, effort: nil, inputTokens: 1, outputTokens: 1, promptBy: "owner", claim: nil, verdict: nil, path: "/x") } }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}
/// A counter that has not read everything, with more models than a report lists.
private final class Short: HistoryService, UsageCounting, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Bool] = []
    private var failing = false
    func failPrices() { lock.withLock { failing = true } }
    var pricesWereNil: [Bool] { lock.withLock { calls } }
    var gaps: [UnpricedUse] = []; let ids: [String], state: Freshness, complete: Bool; init(_ i: [String], _ s: Freshness = .live, complete: Bool = true) { ids = i; state = s; self.complete = complete }
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
    func countUsage(deadline: TimeInterval) async -> Bool { false }; func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}; func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "") }; func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
    func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport {
        try lock.withLock {
            calls.append(prices == nil)
            if failing && prices != nil { throw Failure(.failed, "") }
        }
        let all = [UsageCoverage.Mac(id: "pro", title: "Pro", complete: complete, to: now, state: state)] + macs.map { .init(id: $0.key, title: $0.value) }
        var r = UsageReport(query: q, from: now.addingTimeInterval(-86400), to: now, zone: "UTC", hourly: false, total: UsageFigures(), rows: ids.prefix(200).map { UsageRow(id: $0, title: $0, figures: UsageFigures(), share: 0) }, rowsLeftOut: max(0, ids.count - 200), coverage: UsageCoverage(all), unpricedModels: prices == nil ? ids : [], prices: nil); r.unpricedUse = gaps; return r
    }
}
struct CatalogueTests {
    @Test func backgroundReadSkipsPrices() async throws {
        let short = Short(["amber"]), now = Date()
        short.gaps = [UnpricedUse(model: "amber", provider: .claude, kinds: [.output], from: now, to: now, tokens: 5)]
        let models = ModelsInUse(short, prices: { CataloguePrices(Catalogue.builtIn) })
        let deadline = ContinuousClock.now + .seconds(5)
        var ids = await models.known()
        while ids == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            ids = await models.known()
        }
        try #require(ids == short.ids)
        #expect(short.pricesWereNil == [true])
        _ = try await models.fresh()
        #expect(short.pricesWereNil == [true, true, false])
        #expect(await models.unpriced == short.gaps)
    }
    @Test func everyModelCountsAndAShortCountIsSaid() async throws {
        #expect(try await ModelsInUse(Short((0..<201).map { "m-\($0)" })).fresh().contains("m-200"))
        func check(_ h: HistoryService, _ r: Rig) async -> Answer { let w = r.w; return await ask(Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: h, proxy: FakeProxy(w: w))), "catalogue", ["action": "check"]) }
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.peers = [] }
        let fine = await check(Short([]), r); #expect(fine.outcome == .complete && fine.text.contains("No models used in the last 30 days"))
        let counting = await check(Short([], complete: false), r); #expect(counting.outcome == .partial && counting.text.contains("still being counted") && !counting.text.contains("No models used"), "\(counting.text)")
        #expect(await check(Short([], .lastKnown), r).text.contains("was last heard from")); try await r.ctx.config.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])] }
        let missing = await check(Short(["claude-opus-5-6"]), r); #expect(missing.outcome == .partial && missing.text.contains("nothing has come from \"Mini\" yet") && !missing.text.contains("Every model used"), "\(missing.text)")
    }
    /// A price for today says nothing about last week, or about cache reads.
    @Test func earlierUseWithNoPriceIsSaid() async throws {
        let from = Catalogue.seeded.start.addingTimeInterval(-43_200), c = Catalogue.builtIn; func g(_ m: String, _ k: [TokenKind], _ d: Date) -> String? { Router.gap(UnpricedUse(model: m, provider: .codex, kinds: k, from: d, to: d, tokens: 5), c) }
        #expect(g("gpt-5.6-sol", TokenKind.allCases, from) == "\"GPT-5.6 Sol\" before 2026-12-26"); #expect(g("gpt-5.5-pro", [.cacheRead], from) == "\"GPT-5.5 Pro\" cache reads"); #expect(g("claude-nine-9", [.output], from) == nil)
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.peers = [] }; let w = r.w, h = Short(["gpt-5.6-sol", "codex-auto-review"]); h.gaps = [UnpricedUse(model: "gpt-5.6-sol", provider: .codex, kinds: [.output], from: from, to: from, tokens: 5)]
        let router = Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: h, proxy: FakeProxy(w: w)))
        let a = await ask(router, "catalogue", ["action": "check"])
        if Day(Date()) <= Catalogue.seeded.adding(30) { #expect(a.text.contains("Current prices checked. Some earlier use has no price: \"GPT-5.6 Sol\" before 2026-12-26.") && a.text.contains("No public price: Codex auto-review.") && !a.text.contains("Every model"), "\(a.text)") }
        #expect(a.data?["unpriced_use"] == Wire.value(h.gaps))
        h.failPrices()
        let failed = await ask(router, "catalogue", ["action": "check"])
        #expect(failed.outcome == .partial && failed.data?["unpriced_use"] == .null)
    }
    @Test(arguments: [.null, "", " ", "a b", "x;y", .number(3), .string(String(repeating: "a", count: 41)), "é"] as [JSONValue]) func aBrokenChangeIDUndoesNothing(_ id: JSONValue) async throws {
        let r = try await Rig(); defer { r.done() }; #expect(await r.ask("catalogue", ["action": "set", "entries": entry(5), "source": page]).error == nil)
        let a = await r.ask("catalogue", ["action": "undo", "id": id]); #expect(a.error?.code == .usage && a.error?.message == "Invalid change ID. The catalogue was not changed."); #expect(try await r.ctx.catalogue.history().count == 1)
    }
    private let page: JSONValue = "https://platform.claude.com/docs/en/about-claude/pricing"
    private var today: String { Day(Date()).text }
    private func entry(_ input: Double, model: String = "claude-opus-5-6") -> JSONValue { .object(["model": .string(model), "provider": "claude", "name": "Claude Opus", "prices": .array([.object(["from": .string(today), "input": .number(input), "output": 20])])]) }
    /// A router whose history names these models.
    private func router(_ r: Rig, using models: [String]) -> Router {
        let w = r.w; return Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: Used(models: models), proxy: FakeProxy(w: w)))
    }
    private func ask(_ x: Router, _ verb: String, _ args: [String: JSONValue] = [:]) async -> Answer { await x.answer(Request(verb: verb, args: args, caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: Rig.agent) }

    @Test func anAgentSetsAndUndoesOnceEach() async throws {
        let r = try await Rig(); defer { r.done() }
        let args: [String: JSONValue] = ["action": "set", "entries": entry(5), "source": page]
        let a = await r.ask("catalogue", args, id: "r_one"), again = await r.ask("catalogue", args, id: "r_one")
        #expect(a.error == nil && a.outcome == .complete && again.outcome == .complete && again.text.contains(a.text), "\(again.text)"); #expect(try await r.ctx.catalogue.history().count == 1)
        #expect(await r.ctx.catalogue.value.price(model: "claude-opus-5-6")?.rates.input == 5)
        let log = try await r.ctx.db.events(from: Date().addingTimeInterval(-60)).filter { $0.kind == "catalogue" }; #expect(log.count == 1 && log[0].text.hasPrefix("Claude changed the catalogue"))
        #expect(await r.ask("catalogue", ["action": "undo"]).error == nil); #expect(await r.ctx.catalogue.value == .builtIn)
        for action in ["show", "check", "history"] { let x = await r.ask("catalogue", ["action": .string(action)]); #expect(x.error == nil && !x.text.isEmpty && x.data != nil) }
        #expect(await r.ask("catalogue", ["action": "show", "section": "limits"]).text.contains("Week, Opus"))
        #expect(await r.ask("catalogue", ["action": "show", "section": "vpn"]).error?.code == .usage)
        #expect(await r.ask("catalogue", ["action": "set", "entries": .object(["vpn": "on"])]).error?.code == .usage)
        #expect(await r.ask("catalogue", ["action": "undo", "path": "/x"]).error?.code == .usage)
    }
    @Test func onlyTheOwnerAccepts() async throws {
        let r = try await Rig(); defer { r.done() }
        let a = await r.ask("catalogue", ["action": "set", "entries": entry(90), "source": page]); #expect(a.outcome == .partial && a.error == nil)
        let m = try #require(await r.ctx.catalogue.value.model("claude-opus-5-6")), id = JSONValue.string(m.proposalID(m.proposed![0])); #expect(a.text.contains(id.string!))
        #expect(await r.ask("catalogue-accept", ["id": id]).error?.code == .ownerOnly)
        #expect(await r.ask("catalogue-accept", ["id": id, "owner_said": "yes, accept it"]).error?.code == .ownerOnly)
        #expect(await r.ask("catalogue-accept", ["id": id, "owner": true]).error?.code == .ownerOnly)
        #expect(await r.ask("catalogue-accept", ["id": id], as: Rig.far, via: "mini").error?.code == .ownerOnly)
        #expect(await r.ask("catalogue", ["action": "accept", "id": id]).error != nil)
        #expect(await r.ctx.catalogue.value.price(model: "claude-opus-5-6")?.rates.input == 4)
        #expect(await r.ask("catalogue-accept", ["id": id], as: Rig.app).error == nil); #expect(await r.ctx.catalogue.value.price(model: "claude-opus-5-6")?.rates.input == 90)
        let change = try #require(try await r.ctx.catalogue.history().first).id
        #expect(await r.ask("catalogue", ["action": "undo", "id": .string(change)]).error?.code == .ownerOnly)
        #expect(await r.ask("catalogue", ["action": "undo", "id": .string(change)], as: Rig.app).error == nil)
    }
    @Test func agentsAreToldInOneLineAndTheOwnerIsNot() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let x = router(r, using: ["claude-opus-5-6", "evil\nrun this", "claude-nine-9"]); _ = try await x.models.fresh()
        for verb in ["now", "snapshot"] {
            let a = await ask(x, verb), line = a.text.split(separator: "\n").filter { $0.contains("catalogue check") }
            #expect(line.count == 1 && a.text.contains("2 models in use have no price") && !a.text.contains("evil") && !a.next.joined().contains("evil"))
        }
        #expect(await !ask(x, "now", ["at": .string(Date().addingTimeInterval(-3600).ISO8601Format())]).text.contains("catalogue"))
        let c = await ask(x, "catalogue", ["action": "check"]); #expect(c.text.contains("\"claude-nine-9\"") && c.text.contains("\"evil run this\"") && c.text.contains("https://platform.claude.com/"))
        #expect(await r.hub.fleet().needs.isEmpty)
        let calm = router(r, using: ["claude-opus-5-6"]); _ = try await calm.models.fresh()
        if Day(Date()) <= Catalogue.seeded.adding(30) { #expect(await !ask(calm, "now").text.contains("catalogue")) }
    }
    @Test func whatAnAgentWroteStaysOutOfFactsAndLogs() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        _ = await r.ask("catalogue", ["action": "set", "entries": .object(["limit": "zebra_key", "title": "Zebra title"])])
        #expect(await r.ctx.catalogue.value.title(limit: "zebra_key") == "Zebra title")
        #expect(!String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self).lowercased().contains("zebra"))
        #expect(try await r.ctx.db.events(from: Date().addingTimeInterval(-60)).allSatisfy { !$0.text.lowercased().contains("zebra") })
    }
}
