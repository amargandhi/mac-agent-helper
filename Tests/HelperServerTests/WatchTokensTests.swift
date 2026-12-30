import Foundation
import HelperCore
import Testing
@testable import HistoryKit
@testable import HelperIntelligence
@testable import HelperServer

/// What the chats of this Mac used in the last minutes, read from the real counter.
@Suite struct WatchTokensTests {
    private let now = Date().timeIntervalSince1970.rounded()
    private func reply(_ id: String, ago: Double, new: Int = 0, out: Int, chat: String = "s1", agent: String? = nil, model: String = "amber") -> String { WatchMac.reply(id, now, ago: ago, new: new, out: out, chat: chat, agent: agent, model: model) }

    @Test func eachLookReadsOnlyWhatChangedAndCountsNothingTwice() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro")
        try await m.add([reply("1", ago: 400, new: 10, out: 5), reply("2", ago: 20, out: 50)])
        let a = try #require(try await t.look(prices: WatchPrices(), now: now))
        #expect(a.bars.tokens == 65 && a.runs["s1"]?.own == WatchUse(tokens: 65, output: 55, usd: 0.000065) && a.runs["s1"]?.model == "amber" && a.runs["s1"]?.project == "Park")
        #expect(try await t.look(prices: WatchPrices(), now: now + 2) == nil, "nothing is new"); #expect(await t.rows == 2)
        // The same answer is written again with more in it, as Claude does while it writes, and another one comes.
        try await m.add([reply("2", ago: 20, out: 80), reply("3", ago: 1, out: 7)])
        let b = try #require(try await t.look(prices: WatchPrices(), now: now + 4))
        #expect(b.bars.tokens == 102 && b.runs["s1"]?.own?.tokens == 102 && b.runs["s1"]?.bars.tokens == 102)
        #expect(await t.loads == 1); #expect(await t.rows == 4, "only the two that changed were read")
        // A Mac that rests costs one short question.
        for n in 1...5 { #expect(try await t.look(prices: WatchPrices(), now: now + 4 + Double(n)) == nil) }
        #expect(await t.rows == 4); await t.close(); #expect(await !t.isOpen)
    }
    @Test func aHelperIsPartOfItsChatAndOfNothingElse() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro")
        try await m.add([reply("1", ago: 100, out: 10)]); try await m.add([reply("2", ago: 50, out: 400, agent: "helper")], to: "s1/subagents/agent-helper.jsonl")
        let a = try #require(try await t.look(prices: nil, now: now)), chat = try #require(a.runs["s1"]), sub = try #require(a.runs["helper"])
        #expect(sub.parent == "s1" && sub.isInner && !chat.isInner && chat.parent == nil && chat.children == 1)
        #expect(chat.own?.tokens == 10 && sub.own?.tokens == 400 && chat.branch?.tokens == 410 && sub.branch == nil && a.bars.tokens == 410)
        #expect(chat.own?.usd == nil && a.bars.allSatisfy { $0.usd == nil }, "no price is not nought")
        try await m.add([reply("3", ago: 5, out: 5, agent: "helper")], to: "s1/subagents/agent-helper.jsonl")
        let b = try #require(try await t.look(prices: nil, now: now + 2)); #expect(b.runs["s1"]?.branch?.tokens == 415 && b.runs["s1"]?.own?.tokens == 10 && b.bars.tokens == 415)
    }
    @Test func aPartWithoutAPriceIsSaidAsAtLeast() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro")
        try await m.add([reply("1", ago: 100, out: 1_000_000), reply("2", ago: 40, out: 5, model: "unheard")])
        let a = try #require(try await t.look(prices: WatchPrices(), now: now)); #expect(a.runs["s1"]?.own == WatchUse(tokens: 1_000_005, output: 1_000_005, usd: 1, atLeast: true))
        let sum = a.bars.sum(now: now); #expect(sum.usd == 1 && sum.atLeast == true); #expect(a.bars.last?.usd == nil && a.bars.first?.atLeast == nil)
    }
    /// A chat that was copied here from another Mac is that Mac's work, also when it is counted here.
    @Test func aSyncedCopyIsNotTheWorkOfThisMac() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro")
        try await m.add([reply("1", ago: 100, out: 10)]); try await m.add([reply("2", ago: 50, out: 999, chat: "far")], to: "far.jsonl")
        let theirs = "UPDATE usage_request SET mac=(SELECT id FROM usage_name WHERE text='mini') WHERE chat=(SELECT id FROM usage_name WHERE text='far')"
        try await m.context.db.run("INSERT OR IGNORE INTO usage_name(text) VALUES('mini')"); try await m.context.db.run(theirs)
        let a = try #require(try await t.look(prices: nil, now: now)); #expect(a.bars.tokens == 10 && Array(a.runs.keys) == ["s1"])
        try await m.add([reply("3", ago: 3, out: 7)]); try await m.add([reply("4", ago: 3, out: 999, chat: "far")], to: "far.jsonl"); try await m.context.db.run(theirs)
        let b = try #require(try await t.look(prices: nil, now: now + 2)); #expect(b.bars.tokens == 17 && Array(b.runs.keys) == ["s1"])
    }
    /// What a long chat used earlier comes from the joined hours. Until they are joined it is not known, and never too little.
    @Test func theWholeOfALongChatIsKnownOnlyWhenItWasAddedUp() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro")
        try await m.add([reply("1", ago: 9000, out: 1000), reply("2", ago: 30, out: 5)])
        let a = try #require(try await t.look(prices: nil, now: now)); #expect(a.runs["s1"]?.own == nil && a.runs["s1"]?.bars.tokens == 5 && a.bars.tokens == 5)
        #expect(await !m.engine.joinRuns(nil, deadline: 60), "none is left"); try await m.add([reply("3", ago: 2, out: 6)])
        let b = try #require(try await t.look(prices: nil, now: now + 2)); #expect(b.runs["s1"]?.own?.tokens == 1011 && b.runs["s1"]?.first == now - 9000 && b.bars.tokens == 11)
        // The same by itself after a while, read anew.
        let c = try #require(try await t.look(prices: nil, now: now + 310)); #expect(c.runs["s1"]?.own?.tokens == 1011); #expect(await t.loads == 2)
    }
    @Test func whatIsOlderThanTenMinutesGoesByItself() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro")
        try await m.add([reply("1", ago: 590, out: 10), reply("2", ago: 100, out: 5, chat: "s2")])
        #expect(try await t.look(prices: nil, now: now)?.runs.count == 2)
        let b = try #require(try await t.look(prices: nil, now: now + 60)); #expect(Array(b.runs.keys) == ["s2"] && b.bars.tokens == 5)
    }
    /// While old chats are counted for the first time, thousands of requests change. One look never takes them all one by one.
    @Test func aGreatChangeIsReadAnewAndNotAtEachLook() async throws {
        let m = try await WatchMac(), t = WatchTokens(db: m.context.db, mac: "pro"); try await m.add([reply("a", ago: 90, out: 1)]); _ = try await t.look(prices: nil, now: now)
        try await m.add((0..<500).map { reply("n\($0)", ago: 80, out: 1) }); let b = try #require(try await t.look(prices: nil, now: now + 2)); #expect(b.bars.tokens == 501); #expect(await t.loads == 2)
        try await m.add([reply("z", ago: 1, out: 1)]); #expect(try await t.look(prices: nil, now: now + 4) == nil, "it waits a little"); let c = try #require(try await t.look(prices: nil, now: now + 13)); #expect(c.bars.tokens == 502); #expect(await t.loads == 2)
    }
}
