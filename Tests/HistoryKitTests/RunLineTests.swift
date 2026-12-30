import Foundation
import HelperCore
@testable import HistoryKit
import Testing

/// One chat over its own time, from what was counted. Every chat here is made up.
@Suite struct RunLineTests {
    @Test func aChatAddsUpToWhatItUsedAndItsWaitsAreNoWork() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 100, out: 0), reply("2", "2026-05-01T10:05:00Z", new: 20, out: 0), reply("3", "2026-05-01T12:00:00Z", new: 3, out: 0)]); try await m.count()
        let l = try await m.engine.runLine("s1"); #expect(l.points.last?.tokens == 123 && l.points.last?.subagents == 0 && l.held.isEmpty)
        #expect(l.work.count == 2 && l.work[0].to.timeIntervalSince(l.work[0].from) == 300 && l.work[1].from == at("2026-05-01T12:00:00Z"))
        #expect(try await m.engine.runLine("nobody") == RunLine())
    }
    @Test func aReplayOnlyShowsTheChosenMacAndVisibleHistory() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), t = at("2026-05-01T10:00:00Z").timeIntervalSince1970
        try await made.store.change { db in
            try made.add(1, t, run: "root", tokens: 1, db)
            try made.add(2, t + 120, run: "root", tokens: 2, db)
            try made.add(3, t + 180, run: "root", mac: "two", tokens: 3, copied: false, db)
            try db.set("records.chats", String(t + 60)); try db.set("records.local", "one")
        }
        _ = try await m.facts()
        #expect(try await m.engine.runLine("one/root").points.last?.tokens == 10)
        #expect(try await m.engine.runLine("two/root").points.last?.tokens == 12)
        #expect(try await m.engine.runLine("root").points.last?.tokens == 22)
        #expect(try await m.engine.runLine("three/root").points.isEmpty)
    }

    @Test func theLastMinuteIsNotCutOff() async throws {
        let m = try await UsageMac()
        try await m.engine.prepare()
        try await m.context.db.run("INSERT INTO usage_name(text) VALUES('long')")
        try await m.context.db.run("""
            WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM i WHERE n<50001)
            INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking)
            SELECT n,1777600000+n*60,0,0,0,id,id,0,0,0,0,1,0,0,0,0,0 FROM i,usage_name WHERE text='long'
            """)
        let line = try await m.engine.runLine("long")
        #expect(line.points.count <= 160 && line.work.count == 1 && line.work.first?.from == Date(timeIntervalSince1970: 1777600060))
        #expect(line.points.last?.tokens == 50001 && line.points.last?.at == Date(timeIntervalSince1970: 1777600000 + 50001 * 60))
    }

    @Test func aStopIsHeldUntilItWentOn() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); _ = try await m.facts()
        try await m.context.db.transaction { d in try LimitFacts.stop(run: "s1", at: at("2026-05-01T10:05:00Z").timeIntervalSince1970, wentOn: at("2026-05-01T12:00:00Z").timeIntervalSince1970, account: nil, now: 0, d) }
        #expect(try await m.engine.runLine("s1").held == [.init(at: at("2026-05-01T10:05:00Z"), until: at("2026-05-01T12:00:00Z"))])
    }

    // MARK: What it would cost
    private func same(_ a: Double?, _ b: Double?) -> Bool { a.flatMap { x in b.map { abs(x - $0) < 1e-12 } } ?? (a == nil && b == nil) }

    @Test func eachAnswerAddsItsOwnPriceAndNotAShareOfTheTokens() async throws {
        let m = try await UsageMac(), day = at("2026-05-02T00:00:00Z")
        let book = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10]), (day, [4, 1, 3, 4, 10])], "opal": [(.distantPast, [100, 0, 0, 0, 0])]], step: nil)
        try m.write([reply("1", "2026-05-01T23:50:00Z", new: 1000, out: 0),                          // $0.002
                     reply("2", "2026-05-01T23:52:00Z", new: 0, read: 100_000, out: 0),              // $0.1
                     reply("3", "2026-05-02T00:00:00Z", new: 1000, w5: 100, w1: 10, out: 50)])       // $0.004 + 0.0003 + 0.00004 + 0.0005, at the new price
        try m.write([reply("a", "2026-05-01T23:55:00Z", new: 10, out: 0, agent: "a", model: "opal")], "s1/subagents/agent-a.jsonl")     // $0.001
        try await m.count()
        let whole = try await m.branch(prices: book).total.cost, p = try await m.engine.runLine("one/s1", prices: book).points
        #expect(p.map(\.tokens) == [1000, 101_000, 101_000, 102_160] && p.map(\.subagents) == [0, 0, 10, 10])
        #expect(zip(p.map(\.usd), [0.002, 0.102, 0.103, 0.10784]).allSatisfy { same($0, $1) }, "\(p.map(\.usd))"); #expect(p.allSatisfy { $0.usdPartial == nil })
        #expect(same(p.last?.usd, whole.usd) && !whole.isFloor)
        // From the sub-agent down there is only its own.
        let sub = try await m.engine.runLine("one/a", prices: book).points; #expect(sub.count == 1 && same(sub[0].usd, 0.001) && sub[0].subagents == 0)
    }
    @Test func withoutAPriceItIsNotKnownAndFromThenOnTheLeast() async throws {
        let m = try await UsageMac(), book = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])]], step: nil)
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 100, out: 0, model: "opal"), reply("2", "2026-05-01T10:02:00Z", new: 100, out: 0)]); try await m.count()
        let p = try await m.engine.runLine("s1", prices: book).points
        #expect(p.count == 2 && p[0].usd == nil && p[0].usdPartial == true && same(p[1].usd, 0.0002) && p[1].usdPartial == true)
        try m.write([reply("3", "2026-05-01T11:00:00Z", new: 100, out: 0, session: "s2"), reply("4", "2026-05-01T11:02:00Z", new: 100, out: 0, session: "s2", model: "opal"), reply("5", "2026-05-01T11:04:00Z", new: 100, out: 0, session: "s2")], "b.jsonl"); try await m.count()
        let q = try await m.engine.runLine("s2", prices: book).points
        #expect(zip(q.map(\.usd), [0.0002, 0.0002, 0.0004]).allSatisfy { same($0, $1) } && q.map(\.usdPartial) == [nil, true, true])
        #expect(try await m.engine.runLine("s2", prices: nil).points.allSatisfy { $0.usd == nil && $0.usdPartial == nil })
    }
    @Test func speedAndPromptSizeCountAsInTheBranch() async throws {
        let m = try await UsageMac(), book = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])]], step: (200_000, 2))
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 1000, out: 10), reply("2", "2026-05-01T10:00:30Z", new: 250_000, out: 10), reply("3", "2026-05-01T10:02:00Z", new: 1000, out: 0, more: #","speed":"fast""#)]); try await m.count()
        _ = try await m.report(prices: book)          // splits what was counted at the prompt sizes of this list, as opening the app does
        let whole = try await m.branch(prices: book).total.cost, p = try await m.engine.runLine("one/s1", prices: book).points
        #expect(p.count == 2 && same(p[0].usd, 0.0021 + 1.0002) && p[0].usdPartial == nil, "\(p)")
        #expect(same(p.last?.usd, whole.usd) && p.last?.usdPartial == true && whole.isFloor, "a faster, dearer answer is a least")
    }
    @Test func oneThatWasNotCountedMakesItALeast() async throws {
        let m = try await UsageMac(), book = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])]], step: nil)
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 100, out: 0)]); try m.write([reply("a", "2026-05-01T10:01:00Z", new: 50, out: 0, agent: "a")], "s1/subagents/agent-a.jsonl"); try await m.count(); _ = try await m.facts()
        #expect(try await m.engine.runLine("one/s1", prices: book).points.allSatisfy { $0.usdPartial == nil })
        try await m.context.db.run("DELETE FROM usage_request WHERE run=(SELECT id FROM usage_name WHERE text='a')"); try await m.context.db.run("UPDATE run_fact SET requests=NULL WHERE run=(SELECT id FROM usage_name WHERE text='a')")
        let p = try await m.engine.runLine("one/s1", prices: book).points; #expect(p.count == 1 && same(p[0].usd, 0.0002) && p[0].usdPartial == true)
    }
    @Test func thePriceFollowsTheChosenMacAndVisibleHistory() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), t = at("2026-05-01T10:00:00Z").timeIntervalSince1970, book = FakePrices(models: ["amber": [(.distantPast, [1, 0, 0, 0, 0])]], step: nil)
        try await made.store.change { db in
            try made.add(1, t, run: "root", tokens: 1, db); try made.add(2, t + 120, run: "root", tokens: 2, db); try made.add(3, t + 180, run: "root", mac: "two", tokens: 3, copied: false, db)
            try db.set("records.chats", String(t + 60)); try db.set("records.local", "one")
        }
        _ = try await m.facts()
        for (id, dollars) in [("one/root", 2e-6), ("two/root", 3e-6), ("root", 5e-6)] { let usd = try await m.engine.runLine(id, prices: book).points.last?.usd; #expect(same(usd, dollars), "\(id)") }
        #expect(try await m.engine.runLine("three/root", prices: book).points.isEmpty)
    }
    @Test func aVeryLongChatKeepsItsWholePrice() async throws {
        let m = try await UsageMac(); try await m.engine.prepare()
        try await m.context.db.run("INSERT INTO usage_name(text) VALUES('long'),('claude'),('amber') ON CONFLICT DO NOTHING")
        try await m.context.db.run("""
            WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM i WHERE n<50001)
            INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking)
            SELECT n,1777600000+n*60,(SELECT id FROM usage_name WHERE text='claude'),(SELECT id FROM usage_name WHERE text='amber'),0,id,id,0,0,0,0,1,0,0,0,n>50000,0 FROM i,usage_name WHERE text='long'
            """)
        let start = Date(), book = FakePrices(models: ["amber": [(.distantPast, [1, 0, 0, 0, 1000])]], step: nil), p = try await m.engine.runLine("long", prices: book).points, priced = Date().timeIntervalSince(start)
        #expect(p.count <= 160 && p.allSatisfy { $0.usdPartial == nil } && zip(p, p.dropFirst()).allSatisfy { $0.usd! < $1.usd! })
        #expect(abs((p.last?.usd ?? 0) - 0.051001) < 1e-9 && p.dropLast().allSatisfy { abs($0.usd! - Double($0.tokens) / 1e6) < 1e-9 }, "the one dear answer at the end stands at the end")
        print("50,001 minutes with prices: \(Int(priced * 1000)) ms")
    }
    @Test func theAppsOwnListIsUsedWithoutBeingAskedFor() async throws {
        let m = try await UsageMac(), model = try #require(Catalogue.builtIn.models.first { $0.id.hasPrefix("claude-") && !$0.id.hasSuffix("*") && $0.price(at: at("2026-05-01T00:00:00Z"))?.rates.input != nil }).id
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 1000, out: 100, model: model)]); try await m.count()
        let whole = try await m.branch(prices: CataloguePrices(.builtIn)).total.cost, p = try await m.engine.runLine("one/s1").points.last
        #expect(p?.usd != nil && same(p?.usd, whole.usd))
    }
    @Test func olderVersionsAndNewerOnesReadEachOther() throws {
        struct Older: Codable { struct Point: Codable { var at: Date, tokens: Int, subagents: Int }; var points: [Point] }
        let plain = RunLine([(0, 5, false), (60, 7, true)], held: []), priced = RunLine([(0, 5, false), (60, 7, true)], held: [], costs: [.init(usd: 1, priced: 5), .init(usd: 2, unpriced: 7)])
        #expect(!String(decoding: Wire.bytes(plain), as: UTF8.self).contains("usd"), "nothing is said for what is not known")
        #expect(try Wire.decoder().decode(RunLine.self, from: Wire.bytes(plain)) == plain); #expect(try Wire.decoder().decode(RunLine.self, from: Wire.bytes(priced)) == priced)
        #expect(try Wire.decoder().decode(Older.self, from: Wire.bytes(priced)).points.map(\.subagents) == [0, 7])
        #expect(priced.points.map(\.usd) == [1, 3] && priced.points.map(\.usdPartial) == [nil, true] && priced.points.map(\.tokens) == plain.points.map(\.tokens))
    }
}
