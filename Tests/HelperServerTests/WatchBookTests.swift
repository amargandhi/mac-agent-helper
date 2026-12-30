import Foundation
import HelperCore
import Testing
@testable import HelperServer

/// What a reader gets of the picture, and how it puts the parts together again.
@Suite struct WatchBookTests {
    private let at = 1_800_000_000.0
    private func row(_ n: Int, tokens: Int = 100) -> WatchAgent {
        var a = WatchAgent(id: "agent\(n)", tool: "claude", state: .working); a.began = at - 1000 + Double(n); a.project = "Park"; a.model = "claude-opus-5-6"; a.run = "run-\(n)"; a.title = "Secret \(n)"
        a.bars = (0..<50).map { WatchBar(at: at - 500 + Double($0) * 10, tokens: tokens + $0, output: 5, usd: 0.25) }; return a
    }
    private func part(_ rows: [WatchAgent], at t: Double? = nil) -> WatchPart { var p = WatchPart(mark: "", at: t ?? at); p.agents = rows; p.counts = WatchCounts(listed: rows.count); p.burn = WatchBurn(at: t ?? at, bars: [WatchBar(at: at - 10, tokens: rows.count, output: 1)]); return p }
    /// Reads until there is nothing more. Every answer has to fit.
    private func read(_ b: WatchBook, _ have: inout WatchPart?, room: Int = 12_000, titles: Bool = false) throws -> (asked: Int, bytes: Int) {
        var n = 0, bytes = 0
        repeat { let p = b.part(after: have?.mark, room: room, titles: titles), size = try Wire.encoder().encode(p).count; bytes += size; #expect(size <= room, "\(size)"); #expect(p.isSound); if have == nil { var x = p; x.whole = nil; have = x; have!.agents = p.agents } else { have!.take(p) }; n += 1 } while have!.more != nil && n < 100
        return (n, bytes)
    }
    private func same(_ a: WatchPart?, _ b: WatchPart) -> Bool { a?.agents.map(\.id) == b.agents.map(\.id) && a?.agents.map(\.bars) == b.agents.map(\.bars) && a?.counts == b.counts && a?.burn?.bars == b.burn?.bars }

    @Test func twentyFiveAgentsComeInPagesAndTheNumberIsKnownFromTheFirst() throws {
        var b = WatchBook(at: at), have: WatchPart?; b.put(part((0..<25).map { row($0) }))
        let first = b.part(after: nil, room: 12_000, titles: false); #expect(first.whole == true && first.counts?.listed == 25 && first.agents.count < 25 && first.more == 25 - first.agents.count)
        let got = try read(b, &have); #expect(got.asked > 1 && same(have, b.now)); #expect(have?.agents.allSatisfy { $0.title == nil } == true)
        #expect(!b.hasNews(have?.mark))
    }
    @Test func onlyWhatChangedIsSentAndTwiceIsOnce() throws {
        var b = WatchBook(at: at), have: WatchPart?; b.put(part((0..<8).map { row($0) })); _ = try read(b, &have)
        var rows = (0..<8).map { row($0) }; rows[3].bars![49].tokens = 7; b.put(part(rows, at: at + 2)); rows[3].bars![49].tokens = 9; b.put(part(rows, at: at + 4))
        let p = b.part(after: have?.mark, room: 12_000, titles: false); #expect(p.whole == nil && p.agents.map(\.id) == ["agent3"] && p.agents[0].bars?.map(\.tokens) == [9] && p.counts == nil && p.burn == nil)
        #expect(try Wire.encoder().encode(p).count < 600); have!.take(p); #expect(same(have, b.now) && have?.at == at + 4)
        b.put(part(rows, at: at + 6)); #expect(!b.hasNews(have?.mark)); let quiet = b.part(after: have?.mark, room: 12_000, titles: false); #expect(try Wire.encoder().encode(quiet).count < 60, "nothing new is a mark and a time")
    }
    @Test func aReaderThatWasAwayGetsWhatItMissedAndWhatWent() throws {
        var b = WatchBook(at: at), have: WatchPart?; b.put(part((0..<6).map { row($0) })); _ = try read(b, &have)
        b.put(part((2..<7).map { row($0) }, at: at + 2)); b.put(part((3..<8).map { row($0) }, at: at + 4))
        _ = try read(b, &have); #expect(have?.agents.map(\.id) == ["agent3", "agent4", "agent5", "agent6", "agent7"] && same(have, b.now))
        // So many went that it cannot be told any more: it begins again.
        for n in 0..<(WatchBook.mostGone + 10) { b.put(part([row(1000 + n)], at: at + 6)) }; #expect(b.part(after: have?.mark, room: 12_000, titles: false).whole == true); _ = try read(b, &have); #expect(same(have, b.now))
    }
    @Test func theMarkOfAnotherBookGetsTheWhole() throws {
        var a = WatchBook(at: at), b = WatchBook(at: at), have: WatchPart?; a.put(part([row(1), row(2)])); b.put(part([row(2), row(5)])); _ = try read(a, &have)
        #expect(b.hasNews(have?.mark)); _ = try read(b, &have); #expect(have?.agents.map(\.id) == ["agent2", "agent5"])
        for bad in ["", "x", "1.2.3", a.part(after: nil, room: 9000, titles: false).mark + "9"] { #expect(b.part(after: bad, room: 9000, titles: false).whole == true) }
    }
    /// Agents change while a reader still fetches the pages of the first picture.
    @Test func whatChangesBetweenTwoPagesIsNotLost() throws {
        var b = WatchBook(at: at), have: WatchPart?, rows = (0..<25).map { row($0) }; b.put(part(rows)); have = b.part(after: nil, room: 8000, titles: false)
        rows[0].model = "another"; rows[24].bars![0].tokens = 1; rows.remove(at: 12); b.put(part(rows, at: at + 2)); have!.whole = nil; _ = try read(b, &have, room: 8000)
        #expect(same(have, b.now) && have?.agents.first?.model == "another" && have?.agents.count == 24)
    }
    /// A request that was counted at another time, or taken back, leaves no bar behind at a reader. A bar that only got too old is not sent again.
    @Test func aBarThatIsCorrectedAwayGoesAtTheReader() throws {
        var b = WatchBook(at: at), have: WatchPart?, rows = [row(1), row(2)], p = part(rows); p.burn!.bars = rows[0].bars!; b.put(p); _ = try read(b, &have)
        rows[0].bars!.remove(at: 40); rows[1].bars = nil; p = part(rows, at: at + 2); p.burn!.bars = rows[0].bars!; b.put(p)
        let sent = b.part(after: have?.mark, room: 12_000, titles: false); #expect(sent.burn?.bars.map(\.tokens) == [0] && sent.agents.first { $0.id == "agent1" }?.bars?.map(\.at) == [at - 100])
        _ = try read(b, &have); #expect(same(have, b.now) && !b.hasNews(have?.mark))
        // It comes back, and another reader begins only now.
        rows[1].bars = [WatchBar(at: at - 100, tokens: 5, output: 5)]; b.put(part(rows, at: at + 4)); _ = try read(b, &have); #expect(same(have, b.now))
        rows[1].bars = nil; rows.append(row(3)); b.put(part(rows, at: at + 6)); rows[2].bars!.removeLast(); b.put(part(rows, at: at + 8)); _ = try read(b, &have); #expect(same(have, b.now) && have?.agents.allSatisfy { $0.bars?.allSatisfy { $0.tokens > 0 } ?? true } == true)
        var late: WatchPart?; _ = try read(b, &late); #expect(same(late, b.now))
        rows[0].bars!.removeFirst(); b.put(part(rows, at: at + 400)); #expect(b.part(after: have?.mark, room: 12_000, titles: false).agents.allSatisfy { $0.bars == nil })
    }
    @Test func aNameIsOnlyForWhoMayReadIt() { var b = WatchBook(at: at); b.put(part([row(1)])); #expect(b.part(after: nil, room: 9000, titles: true).agents[0].title == "Secret 1" && b.part(after: nil, room: 9000, titles: false).agents[0].title == nil) }
}

/// How programs, chats and questions become rows.
@Suite struct WatchDeskTests {
    private let now = Date().timeIntervalSince1970.rounded()
    private func sources(_ runs: [AgentRun]?, chats: [String: String] = [:], stamp: UInt64 = 1, needs: [NeedItem]? = []) -> WatchDesk.Sources { var s = WatchDesk.Sources(); s.runs = runs; s.agentsStamp = stamp; s.needsStamp = stamp; s.chats = { chats }; s.needs = { needs }; s.prices = { WatchPrices() }; return s }

    @Test func aProgramAndItsChatAreOneRow() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"); let a = agent(1), b = agent(2)
        try await m.add([WatchMac.reply("1", now, ago: 30, out: 10)]); try await m.add([WatchMac.reply("2", now, ago: 20, out: 400, agent: "helper")], to: "s1/subagents/agent-helper.jsonl")
        let p = await d.look(sources([a, b], chats: [a.id: "s1"]), now: now), one = try #require(p.agents.first { $0.run == "s1" }), sub = try #require(p.agents.first { $0.run == "helper" })
        #expect(p.agents.count == 3 && one.id == Text.shortHash(a.id) && one.chatOnly == nil && one.own?.tokens == 10 && one.branch?.tokens == 410 && one.product == "Claude Code" && one.app == "T3 Code")
        #expect(sub.chatOnly == true && sub.parent == one.id && sub.parentRun == "s1" && sub.state == .working && sub.own?.tokens == 400)
        // Which chat the second program has is not known, so its tokens are not either.
        let other = try #require(p.agents.first { $0.id == Text.shortHash(b.id) }); #expect(other.run == nil && other.own == nil && other.bars == nil)
        #expect(p.counts?.working == 2 && p.counts?.subagents == 1 && p.counts?.listed == 3 && p.burn?.bars.tokens == 410 && p.events == nil && p.unread == nil)
        #expect(try !String(decoding: Wire.encoder().encode(p), as: UTF8.self).contains("never leave")); await d.end(); #expect(await !d.isOpen)
    }
    @Test func aChatWhoseProgramIsNotKnownIsNotASecondAgent() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"); try await m.add([WatchMac.reply("1", now, ago: 30, out: 10)])
        let p = await d.look(sources([agent(1)]), now: now); #expect(p.agents.count == 1 && p.agents[0].run == nil && p.burn?.bars.tokens == 10)
        // With no such program it is an agent that is only seen in its chat.
        let q = await WatchDesk(db: m.context.db, mac: "pro").look(sources([]), now: now); #expect(q.agents.map(\.run) == ["s1"] && q.agents[0].chatOnly == true && q.agents[0].state == .working && q.counts?.working == 0)
    }
    @Test func aProgramThatGoesOnToAnotherChatIsFollowed() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"), a = agent(1)
        try await m.add([WatchMac.reply("1", now, ago: 30, out: 10)]); try await m.add([WatchMac.reply("2", now, ago: 5, out: 7, chat: "s2")], to: "b.jsonl")
        #expect(await d.look(sources([a], chats: [a.id: "s1"]), now: now).agents.first { $0.id == Text.shortHash(a.id) }?.own?.tokens == 10)
        let p = await d.look(sources([a], chats: [a.id: "s2"]), now: now + 16), row = try #require(p.agents.first { $0.id == Text.shortHash(a.id) }); #expect(p.agents.count == 1 && row.run == "s2" && row.own?.tokens == 7 && p.burn?.bars.tokens == 17 && row.began == a.startedAt?.timeIntervalSince1970)
    }
    private func reader(_ b: WatchBook, _ have: inout WatchPart?) { repeat { let p = b.part(after: have?.mark, room: 24_000, titles: false); if have == nil { have = p; have!.whole = nil } else { have!.take(p) } } while have!.more != nil }
    private func reply(_ id: String, _ ago: Double, _ out: Int, chat: String = "s1", agent: String? = nil) -> String { WatchMac.reply(id, now, ago: ago, out: out, chat: chat, agent: agent) }

    /// The counter keeps the earlier time of one answer that it finds twice.
    @Test func aRequestThatMovesIsNotCountedTwiceByTheReader() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"); var have: WatchPart?, b = WatchBook(at: now)
        try await m.add([reply("1", 40, 1000)]); b.put(await d.look(sources([]), now: now)); reader(b, &have); #expect(have?.burn?.bars.tokens == 1000)
        try await m.add([reply("1", 100, 1000)]); let c = await d.look(sources([]), now: now + 2); b.put(c); reader(b, &have)
        #expect(c.burn?.bars.tokens == 1000 && have?.burn?.bars == c.burn?.bars && have?.agents.first?.bars == c.agents.first?.bars && have?.agents.first?.bars?.tokens == 1000)
    }
    @Test func aRequestThatIsTakenBackGoesAtTheReader() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"); var have: WatchPart?, b = WatchBook(at: now)
        try await m.add([reply("1", 40, 1000), reply("2", 100, 5)]); b.put(await d.look(sources([]), now: now)); reader(b, &have); #expect(have?.burn?.bars.tokens == 1005)
        try await m.context.db.run("INSERT INTO usage_withdrawn SELECT key,(SELECT max(rev)+1 FROM usage_copy) FROM usage_request WHERE output=1000"); try await m.context.db.run("DELETE FROM usage_request WHERE output=1000")
        let c = await d.look(sources([]), now: now + 2); b.put(c); reader(b, &have); #expect(c.burn?.bars.tokens == 5 && have?.burn?.bars.tokens == 5 && have?.agents.first?.bars?.tokens == 5)
    }
    /// The second half of one read fails: at the first look, when the last minutes are read anew, and when something changed.
    private func broken(_ m: WatchMac, _ f: () async throws -> Void) async throws { try await m.context.db.run("ALTER TABLE run_tally RENAME TO run_tally_x"); try await f(); try await m.context.db.run("ALTER TABLE run_tally_x RENAME TO run_tally") }
    @Test func aFirstReadThatFailedIsMadeGoodAtTheNextLook() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"); try await m.add([reply("1", 40, 1000)])
        try await broken(m) { #expect(await d.look(sources([]), now: now).unread == ["tokens"]) }
        for n in [2.0, 4, 60, 200] { let p = await d.look(sources([]), now: now + n); #expect(p.burn?.bars.tokens == 1000 && p.agents.count == 1 && p.unread == nil, "after \(n) s") }
        #expect(await d.reads.loads == 2)
    }
    @Test func aRereadThatFailedKeepsTheAgents() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"), one = agent(1), s = sources([one], chats: [one.id: "s1"]); try await m.add([reply("1", 40, 1000)]); try await m.add([reply("2", 30, 70, chat: "s2")], to: "b.jsonl")
        #expect(await d.look(s, now: now).agents.first { $0.run == "s1" }?.bars?.tokens == 1000)
        // Nothing of what was known goes, and it says how old it is.
        try await broken(m) { let p = await d.look(s, now: now + 301); #expect(p.unread == ["tokens"] && p.burn?.bars.tokens == 1070 && p.burn?.at == now && p.agents.first { $0.run == "s1" }?.bars?.tokens == 1000) }
        try await m.add([reply("3", -310, 9, chat: "s2")], to: "b.jsonl")
        let p = await d.look(s, now: now + 312); #expect(p.unread == nil && p.burn?.bars.tokens == 1079 && p.agents.first { $0.run == "s1" }?.bars?.tokens == 1000)
    }
    @Test func aLookThatFailedLosesNoTokensAndIsNotTriedWithoutAPause() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"); try await m.add([reply("1", 40, 1000)]); _ = await d.look(sources([]), now: now)
        try await m.add([reply("2", 5, 500)])
        try await broken(m) { for n in 1...20 { let p = await d.look(sources([]), now: now + Double(n) * 2); #expect(p.unread == ["tokens"] && p.burn?.bars.tokens == 1000 && p.burn?.at == now) } }
        let tried = await d.reads.looks; #expect(tried <= 7, "\(tried) reads in 40 s"); let p = await d.look(sources([]), now: now + 72); #expect(p.burn?.bars.tokens == 1500 && p.unread == nil)
    }
    /// A long build or test run in a sub-agent.
    @Test func aSubAgentInOneLongStepStaysWhileItsProgramWorks() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"), a = agent(1), s = sources([a], chats: [a.id: "s1"]), home = Text.shortHash(a.id)
        try await m.add([reply("1", 60, 10)]); try await m.add([reply("2", 580, 400, agent: "helper")], to: "s1/subagents/agent-helper.jsonl")
        func sub(_ p: WatchPart) -> WatchAgent? { p.agents.first { $0.run == "helper" } }
        #expect(sub(await d.look(s, now: now))?.state == .working)
        for n in [30.0, 320, 1500] { let p = await d.look(s, now: now + n), x = try #require(sub(p)); #expect(x.state == .quiet && x.own?.tokens == 400 && x.bars == nil && x.parent == home && p.events == nil && p.counts?.subagents == 0, "after \(n) s") }
        // The step is over.
        try await m.add([reply("3", -1590, 50, agent: "helper")], to: "s1/subagents/agent-helper.jsonl"); let on = await d.look(s, now: now + 1600); #expect(sub(on)?.state == .working && on.events == nil)
        // Its program goes, and it ends with it, once.
        _ = await d.look(s, now: now + 2300); let over = await d.look(sources([], stamp: 2), now: now + 2302); #expect(sub(over)?.state == .ended && over.events?.filter { $0.agent == sub(over)?.id }.map(\.what) == [.ended])
        #expect(sub(await d.look(sources([], stamp: 2), now: now + 2800))?.state == .ended); #expect(sub(await d.look(sources([], stamp: 2), now: now + 3000)) == nil)
    }
    @Test func aSubAgentThatIsSilentForAnHourIsNotKnownToWork() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"), a = agent(1), s = sources([a], chats: [a.id: "s1"])
        try await m.add([reply("1", 60, 10)]); try await m.add([reply("2", 100, 400, agent: "helper")], to: "s1/subagents/agent-helper.jsonl"); func sub(_ p: WatchPart) -> WatchAgent? { p.agents.first { $0.run == "helper" } }
        _ = await d.look(s, now: now); #expect(sub(await d.look(s, now: now + 3400))?.state == .quiet); #expect(sub(await d.look(s, now: now + 3600))?.state == .unknown); #expect(sub(await d.look(s, now: now + 4100))?.state == .unknown); #expect(sub(await d.look(s, now: now + 4300)) == nil)
    }
    @Test func aSubAgentThatWritesAfterItsParentIsDoneGoesOn() async throws {
        let m = try await WatchMac(), d = WatchDesk(db: m.context.db, mac: "pro"), a = agent(1), still = agent(1, false), chats = [a.id: "s1"]
        try await m.add([reply("1", 60, 10)]); try await m.add([reply("2", 20, 400, agent: "helper")], to: "s1/subagents/agent-helper.jsonl")
        _ = await d.look(sources([a], chats: chats), now: now); _ = await d.look(sources([still], chats: chats), now: now + 2); try await m.add([reply("3", -11, 50, agent: "helper")], to: "s1/subagents/agent-helper.jsonl")
        let p = await d.look(sources([still], chats: chats), now: now + 12); #expect(p.agents.first { $0.run == "helper" }?.state == .working && p.agents.first { $0.run == "s1" }?.state == .ended && p.counts?.subagents == 1 && p.events?.count == 1)
    }
    @Test func beginningsAndEndsAreEventsButNotWhatWasThere() async {
        let d = WatchDesk(db: nil, mac: "pro"), a = agent(1), b = agent(2, began: 1)
        #expect(await d.look(sources([a]), now: now).events == nil)
        let two = await d.look(sources([a, b]), now: now + 2); #expect(two.events?.map(\.what) == [.began] && two.events?[0].agent == Text.shortHash(b.id))
        // One that is quiet for a moment has not ended. One that stays quiet has, at the moment it went quiet.
        var still = b; still.busy = false; let pause = await d.look(sources([a, still]), now: now + 4); #expect(pause.agents.allSatisfy { $0.state == .working } && pause.events?.count == 1)
        #expect(await d.look(sources([a, b]), now: now + 6).events?.count == 1); _ = await d.look(sources([a, still]), now: now + 8)
        let over = await d.look(sources([a, still]), now: now + 18); #expect(over.events?.map(\.what) == [.began, .ended] && over.events?.last?.at == now + 8 && over.agents.count == 2 && over.agents.first { $0.state == .ended }?.ended == now + 8)
        // Its program has gone as well. The row stays for ten minutes and is not told twice.
        #expect(await d.look(sources([a]), now: now + 20).events?.count == 2); let late = await d.look(sources([a]), now: now + 700); #expect(late.agents.count == 1)
    }
    @Test func whatNeedsAPersonHasItsRowAndItsNumber() async {
        let d = WatchDesk(db: nil, mac: "pro"); var a = agent(1); a.load = AgentLoad(); a.load?.waiting = true; let list = (0..<11).map { n in var x = NeedItem(id: "n\(n)", mac: "pro", text: "Question \(n)", by: "claude", ref: nil, createdAt: Date(timeIntervalSince1970: now - Double(n))); if n == 10 { x.agentRun = a.id }; return x }
        let p = await d.look(sources([a], needs: list), now: now); #expect(p.agents[0].state == .waiting && p.counts?.waiting == 1 && p.counts?.needs == 11 && p.needs?.count == 8 && p.needs?[0].agent == p.agents[0].id && p.needs?[0].text == "Question 10")
        a.load?.waiting = false; #expect(await d.look(sources([a], stamp: 2, needs: []), now: now + 2).events?.map(\.what) == [.answered]); #expect(await d.look(sources([a], stamp: 2, needs: nil), now: now + 4).needs?.isEmpty == true)
        let asked = (await d.needReads, await d.linkReads); #expect(asked == (2, 2), "asked again only when something changed")
    }
    @Test func whatCouldNotBeReadIsSaidAndWhatWasKnownStays() async {
        let d = WatchDesk(db: nil, mac: "pro"); _ = await d.look(sources([agent(1)]), now: now)
        let p = await d.look(sources(nil, needs: nil), now: now + 2); #expect(p.unread == ["tokens", "agents"] && p.agents.count == 1 && p.counts?.working == nil && p.burn == nil)
    }
    @Test func manyAreCountedAndTheBusyOnesAreListed() async {
        let d = WatchDesk(db: nil, mac: "pro"), all = (1...90).map { agent($0) }; let p = await d.look(sources(all), now: now); #expect(p.agents.count == WatchPart.most && p.counts?.listed == 90 && p.counts?.working == 90)
    }
}
