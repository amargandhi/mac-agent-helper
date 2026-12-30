import Foundation
import HelperCore
import Testing
@testable import HistoryKit

extension UsageMac {
    func branch(_ run: String = "s1", on mac: String? = nil, prices: PriceBook? = nil, titles: Bool = false) async throws -> RunBranch {
        try #require(try await facts({ $0.runs = [(mac ?? id) + "/" + run]; $0.branch = true; $0.limit = 1 }, .init(prices: prices, titles: titles)).branch)
    }
    /// What the tool itself wrote beside a sub-agent: the agent that started it.
    func started(_ run: String, by parent: String) async throws { try await context.db.run("INSERT INTO run_title(run,parent) VALUES(?1,?2) ON CONFLICT(run) DO UPDATE SET parent=?2", [.text(run), .text(parent)]) }
}

@Suite struct RunTreeTests {
    private typealias Item = RunTree.Item
    private func item(_ n: Int64, _ parent: Int64, chat: Int64 = 1, mac: Int64 = 9) -> Item { .init(fact: n * 10 + (mac == 9 ? 0 : 1), run: n, mac: mac, chat: chat, parent: parent) }
    private func told(_ p: [RunTree.Place]) -> [String] { p.map { "\($0.fact)<\($0.parent.map(String.init) ?? "-")\($0.isLoose ? "?" : "")" } }

    @Test func eachRunComesOnceAfterTheOneThatStartedIt() {
        let root = item(1, 0), all = [root, item(2, 1), item(3, 1), item(4, 2), item(5, 4), item(6, 2)]
        #expect(told(RunTree.places(root, all)) == ["10<-", "20<10", "40<20", "50<40", "60<20", "30<10"])
        // Only what a nested one started itself, and nothing beside it.
        #expect(told(RunTree.places(all[1], all)) == ["20<-", "40<20", "50<40", "60<20"])
        #expect(told(RunTree.places(all[2], all)) == ["30<-"])
    }
    @Test func aCircleAndARunThatStartedItselfEnd() {
        let root = item(1, 0), all = [root, item(2, 3), item(3, 2), item(4, 4), item(5, 1), item(6, 3)]
        #expect(told(RunTree.places(root, all)) == ["10<-", "50<10", "40<-?", "20<-?", "30<20", "60<30"])
        // Asked for from inside the circle.
        #expect(told(RunTree.places(all[1], all)) == ["20<-", "30<20", "60<30"])
        let own = Item(fact: 70, run: 7, mac: 9, chat: 7, parent: 7); #expect(told(RunTree.places(own, [own])) == ["70<-"])
    }
    @Test func aMissingStarterIsSaidAndNotGuessed() {
        let root = item(1, 0), all = [root, item(2, 88), item(3, 0), item(4, 2)]
        #expect(told(RunTree.places(root, all)) == ["10<-", "20<-?", "40<20", "30<-?"])
    }
    @Test func aChatOnTwoMacsKeepsItsPartsApart() {
        let here = item(1, 0), there = item(1, 0, mac: 8), a = item(2, 1), b = item(3, 1, mac: 8), nobodys = item(4, 1, mac: 0), all = [here, there, a, b, nobodys]
        #expect(told(RunTree.places(here, all)) == ["10<-", "20<10", "41<10"])
        #expect(told(RunTree.places(there, all)) == ["11<-", "31<11", "41<11"])
        // With one part only, a sub-agent that another Mac ran is still its own.
        #expect(told(RunTree.places(here, [here, a, b])) == ["10<-", "20<10", "31<10"])
    }
}

@Suite struct RunBranchTests {
    private let book = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])]], step: nil)
    private func whole(_ m: UsageMac, _ p: PriceBook?) async throws -> UsageFigures { try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z"), zone: "UTC"), prices: p).total }

    @Test func wholeChatPeriodAndNestedReplayUseEachRequestOnce() async throws {
        let m = try await UsageMac(), first = reply("1", "2026-05-01T10:00:00Z", new: 100, read: 800, w5: 50, w1: 30, out: 20, think: 9)
        try m.write([first, first, reply("2", "2026-05-29T10:00:00Z", new: 300, out: 200)])
        let a = reply("a", "2026-05-03T10:00:00Z", new: 20, read: 70, out: 10, agent: "a", more: #","speed":"fast""#)
        try m.write([a, a], "s1/subagents/agent-a.jsonl")
        try m.write([reply("b", "2026-05-04T10:00:00Z", new: 0, out: 80, agent: "b")], "s1/subagents/agent-b.jsonl")
        try m.write([reply("c", "2026-05-05T10:00:00Z", new: 50, out: 10, agent: "c")], "s1/subagents/agent-c.jsonl")
        try m.write([reply("d", "2026-05-06T10:00:00Z", new: 40, out: 10, agent: "d", model: "opal")], "s1/subagents/agent-d.jsonl")
        try await m.count(); try await m.started("c", by: "a"); try await m.started("d", by: "c")
        let root = try await m.branch(prices: book), aTree = try await m.branch("a", prices: book), use = try await whole(m, book)
        let ask = RunFactAsk(prices: book, zone: "UTC"), runs = try await m.facts({ $0.subagents = true }, ask).runs
        #expect(use.requests == 6 && use.chats == 1 && use.tokens.total == 1790 && use.cost.unpriced == 50 && use.cost.fast == 100)
        #expect(root.total.tokens == 1790 && root.nodes.first?.own.tokens == 1500 && aTree.total.tokens == 210)
        #expect(runs.compactMap(\.tokens).reduce(0) { $0 + $1.total } == 1790)
        #expect(runs.first { $0.run == "d" }?.usd == nil && runs.first { $0.run == "a" }?.usdPartial == true)
        #expect(abs((root.total.cost.usd ?? -1) - 0.00528) < 1e-10 && root.total.cost.isFloor)
        #expect(abs(runs.compactMap(\.usd).reduce(0, +) - 0.00528) < 1e-10)
        let inside = try await m.summary({ $0.from = at("2026-05-02T10:07:00Z") }, ask)
        #expect(inside.total.tokens?.total == 790 && inside.total.usdPartial == true && abs((inside.total.usd ?? -1) - 0.00381) < 1e-10)
        let fast = try await m.summary({ $0.runs = ["one/a"] }, ask)
        #expect(fast.total.usdPartial == true && fast.models.first?.usdPartial == true)
        let line = try await m.engine.runLine("a"), top = try await m.engine.runLine("one/s1")
        #expect(line.points.last?.tokens == 100 && line.points.last?.subagents == 110)
        #expect(top.points.last?.tokens == 1500 && top.points.last?.subagents == 290)
    }

    @Test func aChangeExactlyAtTheFinalAnswerCountsForThatAnswer() async throws {
        let m = try await UsageMac(), time = "2026-05-02T00:00:00Z"
        let rates = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10]), (at(time), [4, 1, 3, 4, 10])]], step: nil)
        try m.write([reply("1", "2026-05-01T23:59:55Z", new: 100, out: 0), reply("2", time, new: 100, out: 0)])
        try await m.count()
        let tree = try await m.branch(prices: rates), fact = try await m.facts({ _ in }, .init(prices: rates)).runs.first
        let use = try await whole(m, rates)
        for price in [tree.total.cost.usd, fact?.usd, use.cost.usd] { #expect(abs((price ?? -1) - 0.0006) < 1e-10) }
    }

    @Test func aChatByItselfHasOnlyItsOwn() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z", new: 10, read: 100, w5: 7, out: 5, think: 2)]); try await m.count()
        let b = try await m.branch(prices: book), f = try #require(try await m.facts({ _ in }, .init(prices: book)).runs.first)
        #expect(b.nodes.count == 1 && b.nodes[0].id == f.id && b.nodes[0].whole == nil && b.nodes[0].parent == nil && b.nodes[0].isLoose == nil && b.left == nil)
        #expect(b.total == b.nodes[0].own && b.total.tokens == f.tokens?.total && b.total.tokens == 122 && b.total.cost.usd == f.usd, "thinking is part of the output and not added")
        let plain = try await m.facts { $0.runs = ["one/s1"] }, nobody = try await m.facts { $0.runs = ["one/nobody"]; $0.branch = true }; #expect(plain.branch == nil && nobody.branch == nil, "only when it is asked for")
    }
    /// s1 starts a and b, a starts c, c starts d.
    private func nested(_ m: UsageMac) async throws {
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 10, read: 100, w5: 7, out: 5, think: 2)])
        for (i, a) in ["a", "b", "c", "d"].enumerated() { try m.write([reply("x\(a)", "2026-05-01T10:0\(i + 1):00Z", new: 3 + i, read: 7, out: 11 * (i + 1), think: 1, agent: a)], "s1/subagents/agent-\(a).jsonl") }
        try await m.count(); try await m.started("c", by: "a"); try await m.started("d", by: "c")
    }
    @Test func nestedOnesAreCountedOnceAndAddUpToUsage() async throws {
        let m = try await UsageMac(); try await nested(m)
        let b = try await m.branch(prices: book), all = try await whole(m, book), one = Dictionary(uniqueKeysWithValues: b.nodes.map { ($0.run, $0) })
        #expect(b.nodes.map(\.run) == ["s1", "a", "c", "d", "b"] && b.nodes.map(\.parent) == [nil, "one/s1", "one/a", "one/c", "one/s1"] && b.nodes.allSatisfy { $0.isLoose == nil })
        #expect(b.total.tokens == all.tokens.total && b.total.runs == 5 && b.total.notCounted == 0); #expect(abs(b.total.cost.usd! - all.cost.usd!) < 1e-12 && !b.total.cost.isFloor)
        #expect(one["a"]!.whole!.tokens == one["a"]!.own.tokens + one["c"]!.own.tokens + one["d"]!.own.tokens && one["a"]!.whole!.runs == 3 && one["b"]!.whole == nil && one["s1"]!.whole == b.total)
        // From one of them down.
        let part = try await m.branch("a", prices: book); #expect(part.nodes.map(\.run) == ["a", "c", "d"] && part.total == one["a"]!.whole)
        let last = try await m.branch("d").nodes.map(\.run); #expect(last == ["d"])
        // The same through the wire.
        let p = try await m.facts({ $0.runs = ["one/s1"]; $0.branch = true }, .init(prices: book)); #expect(try Wire.decoder().decode(RunFactPage.self, from: Wire.encoder().encode(p)).branch == p.branch)
    }
    /// h1 has a file that names nobody, so the chat started it. h2 names h1. Beside h3 nothing was written, and h4 was started by h3.
    @Test func whoStartedOneIsSaidOnlyWhereItWasWrittenDown() async throws {
        let m = try await UsageMac(); try m.write([said("Paint the wall"), reply("1", "2026-05-01T10:00:00Z")], "s1.jsonl")
        for (i, a) in ["h1", "h2", "h3", "h4"].enumerated() { try m.write([reply("x\(a)", "2026-05-01T10:0\(i + 1):00Z", new: 3 + i, agent: a)], "s1/subagents/agent-\(a).jsonl") }
        for (a, more) in [("h1", ""), ("h2", #","parentAgentId":"h1""#), ("h4", #","parentAgentId":"h3""#)] { try m.write([#"{"agentType":"general","description":"Job \#(a)"\#(more)}"#], "s1/subagents/agent-\(a).meta.json") }
        _ = await m.engine.index(deadline: 30); let b = try await m.branch(prices: book), all = try await whole(m, book)
        #expect(b.nodes.map(\.run) == ["s1", "h1", "h2", "h3", "h4"] && b.nodes.map(\.parent) == [nil, "one/s1", "one/h1", nil, "one/h3"] && b.nodes.map(\.isLoose) == [nil, nil, nil, true, nil])
        #expect(b.total.tokens == all.tokens.total && b.total.runs == 5 && b.nodes[0].whole!.runs == 3 && b.nodes[3].whole!.runs == 2, "it is in the total, and not in the branch of anybody")
        let list = try await m.facts { $0.runs = ["h3"] }.runs; #expect(list.first?.parent == "s1", "in the list it is still a sub-agent of its chat")
    }
    @Test func aCircleInTheRecordHoldsNobodyUp() async throws {
        let m = try await UsageMac(); try await nested(m); try await m.started("a", by: "d")
        let b = try await m.branch(); #expect(b.nodes.count == 5 && Set(b.nodes.map(\.id)).count == 5 && b.nodes.first { $0.run == "a" }?.isLoose == true && b.nodes.first { $0.run == "b" }?.parent == "one/s1")
        let all = try await whole(m, nil).tokens.total; #expect(b.total.tokens == all)
        try await m.context.db.run("UPDATE run_fact SET parent=run"); let again = try await m.branch().total.tokens; #expect(again == b.total.tokens)
    }
    @Test func whatHasNoPriceIsNeverNought() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z", new: 0, out: 100)]); try m.write([reply("2", "2026-05-01T10:01:00Z", new: 0, out: 50, agent: "a", model: "opal")], "s1/subagents/agent-a.jsonl"); try await m.count()
        let b = try await m.branch(prices: book); #expect(b.total.tokens == 150 && b.total.cost.isFloor && b.total.cost.usd == 0.001 && b.nodes[1].own.cost.usd == nil && b.nodes[1].own.tokens == 50)
        let none = try await m.branch(); #expect(none.total.cost.usd == nil && none.total.tokens == 150)
        // One that was never counted: in the number of runs, and nothing stands for its tokens.
        try await m.context.db.run("INSERT INTO usage_name(text) VALUES('later')")
        try await m.context.db.run("INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,stop) SELECT (SELECT id FROM usage_name WHERE text='later'),mac,chat,chat,provider,app,project,first+500,last+500,'open' FROM run_fact WHERE run=chat")
        let c = try await m.branch(prices: book); #expect(c.total.runs == 3 && c.total.notCounted == 1 && c.total.tokens == 150 && c.total.cost.isFloor && c.total.cost.usd == 0.001)
        #expect(c.nodes.last?.run == "later" && c.nodes.last?.own.known == nil && c.nodes.last?.own.cost.usd == nil && c.nodes.last?.stop == .open)
    }
    @Test func moreThanAPageOfThemAreAllInTheTotal() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")])
        for i in 0..<230 { try m.write([reply("x\(i)", "2026-05-01T11:\(10 + i % 50):00Z", new: i, out: 1, agent: "a\(i)")], "s1/subagents/agent-a\(i).jsonl") }
        try await m.count(); let b = try await m.branch(prices: book); #expect(b.nodes.count == 231 && b.left == nil && b.total.runs == 231)
        let all = try await whole(m, book); #expect(b.total.tokens == all.tokens.total && abs(b.total.cost.usd! - all.cost.usd!) < 1e-9)
        // A list that is cut still has everything in its total.
        let store = await m.engine.usageCounter().store, book = book
        let cut = try await store.side.open(store.db).reading { db in
            let r = try db.run("SELECT id,run,chat FROM run_fact WHERE run=chat").first!; return try store.branch(of: r["id"]!.int!, r["run"]!.int!, r["chat"]!.int!, .init(prices: book), .init(book), most: 40, db)
        }
        #expect(cut?.nodes.count == 40 && cut?.left == 191 && cut?.total == b.total)
    }
    @Test func aCopyOnAnotherMacAddsNothing() async throws {
        let one = try await UsageMac(), two = try await UsageMac("two"); try await nested(one); try await nested(two)
        let before = try await one.branch(prices: book); try await two.send(to: one); try await one.send(to: two)
        let all = try await one.facts { $0.subagents = true }.runs.filter { $0.run == "s1" }; #expect(!all.isEmpty)
        var sum = 0; for f in all { let b = try #require(try await one.facts({ $0.runs = [f.id]; $0.branch = true }).branch); #expect(Set(b.nodes.map(\.id)).count == b.nodes.count); sum = max(sum, b.total.tokens) }
        let usage = try await whole(one, nil).tokens.total; #expect(sum == before.total.tokens && usage == before.total.tokens)
    }
    @Test func itGrowsWithTheChat() async throws {
        let m = try await UsageMac(); try await nested(m); let a = try await m.branch(prices: book)
        try m.append(reply("9", "2026-05-01T10:09:00Z", new: 0, out: 1000, agent: "d") + "\n", "s1/subagents/agent-d.jsonl"); try m.write([reply("10", "2026-05-01T10:10:00Z", new: 0, out: 30, agent: "e")], "s1/subagents/agent-e.jsonl"); try await m.count()
        let b = try await m.branch(prices: book); #expect(b.total.tokens == a.total.tokens + 1030 && b.total.runs == 6 && b.nodes.first { $0.run == "a" }!.whole!.tokens == a.nodes.first { $0.run == "a" }!.whole!.tokens + 1000)
        let all = try await whole(m, book).tokens.total; #expect(b.total.tokens == all)
    }
    /// Many other chats do not make one slower: it is found over the index.
    @Test func oneChatAmongManyIsReadAlone() async throws {
        let m = try await UsageMac(); try await nested(m); _ = try await m.branch()
        try await m.context.db.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<40000) INSERT INTO usage_name(id,text) SELECT 100000+i,'z'||i FROM n")
        try await m.context.db.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<40000) INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,requests,stop) SELECT 100000+i,mac,100000+(i/100)*100+1,iif(i%100=1,0,100000+(i/100)*100+1),provider,app,project,first+i,last+i,1,'finished' FROM n,(SELECT * FROM run_fact WHERE run=chat LIMIT 1)")
        try await m.context.db.run("INSERT INTO run_part SELECT f.id,1777600000/900*900,p.mac,p.model,p.account,p.project,p.fast,p.band,p.provider,1,5,6,0,0,7,0 FROM run_fact f,(SELECT * FROM run_part LIMIT 1) p WHERE f.run>100000")
        let clock = ContinuousClock(), store = await m.engine.usageCounter().store, book = book; var all: [Duration] = [], n = 0
        for _ in 0..<20 { all.append(try await clock.measure { n = try await store.side.open(store.db).reading { db in
            let r = try db.run("SELECT f.id,f.run,f.chat FROM run_fact f JOIN usage_name n ON n.id=f.run WHERE n.text='z20001'").first!; return try store.branch(of: r["id"]!.int!, r["run"]!.int!, r["chat"]!.int!, .init(prices: book), .init(book), db)!.nodes.count } }) }
        all.sort(); print("BRANCH of \(n) runs among 40,005: median \(all[10]), most \(all[19])"); #expect(n == 100 && all[10] < .milliseconds(200))
    }
}
