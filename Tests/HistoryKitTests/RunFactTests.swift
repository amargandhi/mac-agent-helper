import Foundation
import HelperCore
import Testing
@testable import HistoryKit

extension UsageMac {
    func facts(_ f: (inout RunQuery) -> Void = { _ in }, _ ask: RunFactAsk = .init()) async throws -> RunFactPage {
        var q = RunQuery(from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z")); f(&q); return try await engine.runFacts(q, ask)
    }
    func summary(_ f: (inout RunQuery) -> Void = { _ in }, _ ask: RunFactAsk = .init(zone: "UTC")) async throws -> RunFactSummary {
        var q = RunQuery(from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z")); f(&q); return try await engine.runFactSummary(q, ask)
    }
}
extension String { func from(_ entry: String, version: String = "2.0.1") -> String { replacingOccurrences(of: "\"requestId\"", with: "\"entrypoint\":\"\(entry)\",\"version\":\"\(version)\",\"requestId\"") } }

@Suite struct RunFactTests {
    /// A chat from T3 Code with a helper, one from the desktop app, and one of Codex.
    private func three() async throws -> UsageMac {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 10, read: 100, w5: 7, out: 5, think: 2).from("t3-code"), reply("2", "2026-05-01T10:05:00Z", new: 0, out: 50, model: "opal").from("t3-code"), reply("3", "2026-05-01T11:05:00Z", new: 0, out: 1).from("t3-code")])
        try m.write([reply("4", "2026-05-01T10:02:00Z", new: 0, out: 400, agent: "helper").from("t3-code")], "s1/subagents/agent-helper.jsonl")
        try m.write([reply("5", "2026-05-02T10:00:00Z", new: 0, out: 9, session: "s2", cwd: "/work/Lake").from("claude-desktop")], "b.jsonl")
        try m.write([meta("c1", "2026-05-03T10:00:00Z"), turn("2026-05-03T10:00:01Z"), record("x", "2026-05-03T10:00:05Z", [100, 40, 0, 20, 5])], "c.jsonl"); try await m.count(); return m
    }
    @Test func modelFiltersAgreeAcrossFactsAndUsage() async throws {
        let m = try await UsageMac(), base = "gemini-4-neon", custom = "claude-example-9"
        var list = Catalogue.builtIn
        list.models.append(CatalogueModel(id: custom, provider: .claude, name: "Example", prices: []))
        let book = CataloguePrices(list)
        let ids = [base + "-high", base + "-xhigh", custom, custom.uppercased() + "[1M]"]
        try m.write(ids.enumerated().map { i, id in reply("\(i)", "2026-05-01T10:0\(i):00Z", model: id) })
        try await m.count()
        for id in [base, custom] {
            let q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z"), by: .model, model: id)
            let use = try await m.report(q, prices: book)
            let summary = try await m.summary({ $0.model = id }, .init(prices: book))
            #expect(use.rows.map(\.id) == [id] && summary.models.map(\.id) == [id])
            #expect(use.total.tokens.total == 30 && summary.total.tokens?.total == 30)
            #expect(try await m.facts({ $0.model = id }, .init(prices: book)).runs.count == 1)
        }
    }

    @Test func aRunIsJoinedWithWhatIsKnownOfIt() async throws {
        let m = try await three(), p = try await m.facts({ $0.subagents = true }); #expect(p.total == 4 && p.next == nil && p.runs.map(\.run) == ["c1", "s2", "s1", "helper"])
        let r = try #require(p.runs.first { $0.run == "s1" }); #expect(r.mac == "one" && r.id == "one/s1" && r.chat == "s1" && r.parent == nil && r.provider == .claude && r.app == "T3 Code" && r.appWord == "t3-code" && r.toolVersion == "2.0.1" && r.project == "Park")
        #expect(r.tokens == RunTokens(input: 10, cacheRead: 100, cacheWrite: 7, output: 56, thinking: 2) && r.requests == 3 && r.models == [.init(id: "amber", requests: 2, tokens: 123), .init(id: "opal", requests: 1, tokens: 50)])
        #expect(r.started == at("2026-05-01T10:00:00Z") && r.lastRequest == at("2026-05-01T11:05:00Z") && r.activeSeconds == 300, "the hour without a reply is not work"); #expect(r.account == nil && r.accountProof == .unknown && r.usd == nil && r.limits.isEmpty && r.load == nil && p.titles == nil)
        let h = try #require(p.runs.first { $0.run == "helper" }); #expect(h.parent == "s1" && h.chat == "s1" && h.tokens?.total == 400, "a helper's tokens are its own"); #expect(p.runs[1].app == "Claude app" && p.runs[0].provider == .codex && p.runs[0].tokens == RunTokens(input: 60, cacheRead: 40, output: 20, thinking: 5))
        #expect(r.subagents == 1 && h.subagents == nil && p.runs[1].subagents == 0); #expect(p.coverage.macs.map(\.mac) == ["one"] && p.coverage.accountKnown == 0)
    }
    @Test func everyFilterAndThePagesWorkInTheDatabase() async throws {
        let m = try await three(); func runs(_ f: (inout RunQuery) -> Void) async throws -> [String] { try await m.facts(f).runs.map(\.run) }
        #expect(try await runs { _ in } == ["c1", "s2", "s1"]); #expect(try await runs { $0.app = "T3 Code" } == ["s1"]); #expect(try await runs { $0.model = "opal" } == ["s1"]); #expect(try await runs { $0.model = "none" } == [])
        #expect(try await runs { $0.provider = "codex" } == ["c1"]); #expect(try await runs { $0.project = "Lake" } == ["s2"]); #expect(try await runs { $0.mac = "one" }.count == 3); #expect(try await runs { $0.mac = "" } == []); #expect(try await runs { $0.account = "unknown" }.count == 3)
        #expect(try await runs { $0.parent = "s1" } == ["helper"]); #expect(try await runs { $0.runs = ["one/s2", "helper", "nobody"] } == ["s2", "helper"]); #expect(try await runs { $0.stop = "unknown" }.count == 3); #expect(try await runs { $0.stop = "limit" } == [])
        #expect(try await runs { $0.to = at("2026-05-02T00:00:00Z") } == ["s1"]); #expect(try await runs { $0.from = at("2026-05-01T10:30:00Z"); $0.to = at("2026-05-01T10:45:00Z") } == [], "a chat that was quiet then did nothing then")
        var after: String?, seen: [String] = []
        repeat { let p = try await m.facts { $0.subagents = true; $0.limit = 1; $0.after = after }; #expect(p.runs.count == 1 && p.total == 4); seen += p.runs.map(\.run); after = p.next } while after != nil && seen.count < 9
        #expect(seen == ["c1", "s2", "s1", "helper"]); await #expect(throws: Failure.self) { _ = try await m.facts { $0.after = "a word" } }
    }
    @Test func theTotalsAreThoseOfUsage() async throws {
        let m = try await three(), s = try await m.summary(), u = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z"), by: .model, zone: "UTC"))
        #expect(s.total.tokens?.total == u.total.tokens.total && s.total.requests == u.total.requests && s.total.chats == u.total.chats && s.total.subagents == 1)
        #expect(Dictionary(uniqueKeysWithValues: s.models.map { ($0.id, $0.tokens?.total) }) == Dictionary(uniqueKeysWithValues: u.rows.map { ($0.id, Optional($0.figures.tokens.total)) }))
        #expect(s.days.map { ($0.id) } == ["2026-05-01T00:00:00Z", "2026-05-02T00:00:00Z", "2026-05-03T00:00:00Z"] && s.apps.map(\.id) == ["T3 Code", "", "Claude app"] && s.stops.map(\.id) == ["unknown"] && s.macs.map(\.id) == ["one"] && s.projects.map(\.id) == ["Park", "Brook", "Lake"])
        // Ends that fall inside a quarter of an hour are read from the requests themselves.
        for (a, b) in [("2026-05-01T10:01:00Z", "2026-05-01T10:04:00Z"), ("2026-05-01T10:00:00Z", "2026-05-01T11:05:00Z"), ("2026-05-01T10:01:00Z", "2026-05-03T10:00:06Z")] {
            let x = try await m.summary { $0.from = at(a); $0.to = at(b) }, y = try await m.report(UsageQuery(.custom, from: at(a), to: at(b), zone: "UTC")); #expect(x.total.tokens?.total == y.total.tokens.total && x.total.requests == y.total.requests, "\(a) to \(b)")
        }
        #expect(try await m.summary { $0.app = "T3 Code" }.total.tokens?.output == 456)
    }
    @Test func usageCanBeListedByAppAndAddsUp() async throws {
        let m = try await three(); func by(_ a: String?, _ from: String = "2026-05-01T00:00:00Z", _ to: String = "2026-05-04T00:00:00Z") async throws -> UsageReport { var q = UsageQuery(.custom, from: at(from), to: at(to), by: .app, zone: "UTC"); q.app = a; return try await m.report(q) }
        let all = try await by(nil); #expect(all.rows.map(\.id) == ["T3 Code", "", "Claude app"] && all.rows.map(\.figures.tokens.total) == [573, 120, 9] && all.rows[1].title == "App not known" && all.total.tokens.total == 702)
        let one = try await by("T3 Code"); #expect(one.total.tokens.total == 573 && one.total.chats == 1 && one.bars.map(\.figures.tokens.total) == [573, 0, 0])
        // Part of an hour is read from the requests, and so is all of it while some runs are not joined yet.
        #expect(try await by("T3 Code", "2026-05-01T10:01:00Z", "2026-05-01T10:04:00Z").total.tokens.total == 400)
        try await m.context.db.run("INSERT INTO run_dirty SELECT run,1 FROM run_fact"); let store = await m.engine.usageCounter().store; var q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-04T00:00:00Z"), by: .app, zone: "UTC"); q.compare = false
        #expect(try await store.report(q, me: "one", prices: nil, now: at("2026-06-01T00:00:00Z")) { _ in UsageCoverage([]) }.rows.map(\.figures) == all.rows.map(\.figures))
    }
    @Test func aRunCostsWhatUsageSays() async throws {
        let m = try await three(), book = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])], "mint": [(.distantPast, [1, 1, nil, 1, 1])]], step: nil), ask = RunFactAsk(prices: book, zone: "UTC")
        let p = try await m.facts({ $0.subagents = true }, ask); func cost(_ id: String) -> Double? { p.runs.first { $0.run == id }?.usd.map { ($0 * 1e6).rounded() } }
        #expect(cost("s1") == 201 && p.runs.first { $0.run == "s1" }?.usdPartial == true && cost("helper") == 4000 && cost("c1") == 120 && p.runs.first { $0.run == "c1" }?.usdPartial == nil)
        #expect(try await abs(m.summary({ _ in }, ask).total.usd! - m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z"), zone: "UTC"), prices: book).total.cost.usd!) < 1e-9)
    }
    @Test func titlesAreOnlyInTheirOwnPlaceAndOnlyWhenAsked() async throws {
        let m = try await UsageMac(); try m.write([said("Find the hidden orchard", "2026-05-01T09:59:00.000Z").replacingOccurrences(of: "\"type\":\"user\"", with: "\"type\":\"user\",\"entrypoint\":\"cli\""), reply("1", "2026-05-01T10:00:00Z")]); _ = await m.engine.index(deadline: 20)
        let with = try await m.facts({ _ in }, .init(titles: true)); #expect(with.titles == ["s1": "Find the hidden orchard"]); #expect(with.runs.first?.turns == 1 && with.runs.first?.ownerPrompts == 1)
        let without = String(decoding: try await Wire.encoder().encode(m.facts()), as: UTF8.self); #expect(!without.contains("orchard") && !without.contains("/work"))
    }
}
