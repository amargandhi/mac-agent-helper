import Foundation
import Synchronization
import Testing
import HelperCore
@testable import HelperServer

/// How soon this Mac shows what another one read, and that an older answer never takes the place of a newer one. Everything here is made up, and no Mac is asked.
@Suite struct PeerFreshTests {
    private static let uuid = "00000000-0000-4000-8000-0000000000AA"
    private func account(_ used: Double?, _ resets: Date?, on mac: String = "pro", state: Freshness = .live, source: String = "test", id: String = "claude/a") -> AccountUsage {
        var a = AccountUsage(id: id, provider: .claude, email: "alex@example.com", organisation: "Studio", plan: "Max", displayName: "Studio", signedInOn: [mac],
                             limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: resets, durationSeconds: 18_000)], state: state, at: Date(), source: source))
        a.ordinaryUsageAllowed = true; return a
    }
    private func mini(_ title: String = "Mini", _ used: Double = 40, state: Freshness = .live) -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: title, takenAt: Date(), state: state); m.accounts = [account(used, Date() + 9000, on: "mini", state: state)]; return m
    }
    private func told(_ r: Rig) -> Int { r.w.lifeCalls.filter { if case .tell = $0 { true } else { false } }.count }
    private func shown(_ r: Rig) async -> (title: String?, state: Freshness?, used: Double?) { let m = await r.hub.fleet().macs.first { $0.id == "mini" }; return (m?.title, m?.state, m?.accounts.first?.limits.value?.first?.usedPercent) }

    /// The word itself has no figures. Whoever hears it asks for them.
    @Test func aNewReadingIsToldOnceAndOnlyWhenItChangesWhatIsShown() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; let now = Date(); r.w.peers = [mini()]; r.w.accounts = [account(92, now + 3600)]; await r.fill()
        // The Mac's own picture can have told of its state by now, and nothing below changes that.
        try await Task.sleep(for: .milliseconds(100)); var n = told(r)
        func read(_ a: AccountUsage, tells: Bool, _ what: Comment) async throws {
            r.w.accounts = [a]; await r.hub.refreshAccounts()
            if tells { n += 1; #expect(try await soon { told(r) >= n }, what) } else { try await Task.sleep(for: .milliseconds(80)) }
            #expect(told(r) == n, what)
        }
        try await read(account(0, nil), tells: true, "a reset, and nothing used since")
        try await read(account(3, nil), tells: false, "three points")
        try await read(account(3, nil), tells: false, "the same again")
        try await read(account(6, now + 18_000), tells: true, "six points since the last word")
        try await read(account(6, now + 18_030), tells: false, "the reset time moves a little from one answer to the next")
        try await read(account(6, now + 18_030, state: .lastKnown), tells: false, "a look that failed has nothing new")
        try await read(account(6, now + 18_030), tells: true, "it reads again: the others show it as old")
        try await read(account(60, now + 18_030, source: "peer"), tells: false, "it came from another Mac"); try await read(account(80, now + 18_030, source: "peer"), tells: false, "and again")
    }
    @Test func aLimitLeavesHalfOfTheWordsForEverythingElse() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; r.w.peers = [mini()]; r.w.accounts = [account(0, Date() + 3600)]; await r.fill()
        for i in 1...45 { r.w.accounts = [account(i % 2 == 0 ? 0 : 50, Date() + 3600)]; await r.hub.refreshAccounts() }
        #expect(try await soon { told(r) >= 30 }); try await Task.sleep(for: .milliseconds(100)); #expect(told(r) == 30, "\(told(r))")
    }

    /// The second one was told that a Mac which was just answering is silent.
    @Test func severalWhoAskAtOnceShareOneQuestion() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; let m = mini(), asked = Mutex(0); r.w.peers = [m]; await r.fill(); await r.hub.forgetHeard()
        r.w.peersNow = { asked.withLock { $0 += 1 }; try? await Task.sleep(for: .milliseconds(150)); return [m] }
        let silent = await withTaskGroup(of: Set<String>.self) { g in for _ in 0..<6 { g.addTask { await r.hub.askNow(["mini"]) } }; var all: [Set<String>] = []; for await s in g { all.append(s) }; return all }
        #expect(silent.count == 6 && silent.allSatisfy(\.isEmpty), "\(silent)"); #expect(asked.withLock { $0 } == 1); #expect(await shown(r).state == .live)
        // And all of them hear it when there is no answer.
        await r.hub.forgetHeard(); r.w.peersNow = { try? await Task.sleep(for: .milliseconds(100)); return [] }
        async let a = r.hub.askNow(["mini"]), b = r.hub.askNow(["mini", "mini"]); let both = await (a, b); #expect(both.0 == ["mini"] && both.1 == ["mini"]); #expect(await shown(r).state == .lastKnown)
    }
    /// A word says that something is new. The answer to a question from before it is not enough.
    @Test func aWordIsNotAnsweredByAnOlderQuestion() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; let old = mini("Old", 95), new = mini("New", 0), asked = Mutex(0); r.w.peers = [old]; await r.fill(); await r.hub.forgetHeard()
        let gate = AsyncStream<Void>.makeStream()
        r.w.peersNow = { let n = asked.withLock { $0 += 1; return $0 }; if n == 1 { for await _ in gate.stream {}; return [old] }; return [new] }
        let first = Task { await r.hub.askNow(["mini"]) }; #expect(try await soon { asked.withLock { $0 } == 1 })
        try await r.hub.heard(LifeWord(n: 10, state: .here, uuid: Self.uuid), via: "mini"); try await r.hub.heard(LifeWord(n: 10, state: .here, uuid: Self.uuid), via: "mini"); gate.continuation.finish(); _ = await first.value
        #expect(try await soon { await shown(r).title == "New" }); #expect(await shown(r).used == 0); #expect(asked.withLock { $0 } == 2, "one for the word, though it came twice")
    }

    @Test(arguments: [Freshness.live, .lastKnown]) func aSlowRoundDoesNotPutBackANewerAnswer(_ state: Freshness) async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; let old = mini("Old", 95, state: state), new = mini("New", 0), first = Mutex(true), gate = AsyncStream<Void>.makeStream()
        r.w.peersNow = { if first.withLock({ let f = $0; $0 = false; return f }) { for await _ in gate.stream {}; return [old] }; return [new] }
        let round = Task { await r.hub.refreshPeers() }; #expect(try await soon { !first.withLock { $0 } })
        #expect(await r.hub.askNow(["mini"]).isEmpty); gate.continuation.finish(); await round.value
        let now = await shown(r); #expect(now.title == "New" && now.state == .live && now.used == 0, "\(now)")
        await r.hub.refreshPeers(); r.w.peersNow = { [old] }; await r.hub.refreshPeers(); #expect(await shown(r).title == "Old", "the next round counts again")
    }
    /// A question that ran out of time proves nothing against an answer that took longer.
    @Test func anAnswerThatTookLongerCountsAfterAQuestionWithoutOne() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; let m = mini(), first = Mutex(true), gate = AsyncStream<Void>.makeStream()
        r.w.peersNow = { if first.withLock({ let f = $0; $0 = false; return f }) { for await _ in gate.stream {}; return [m] }; return [] }
        let round = Task { await r.hub.refreshPeers() }; #expect(try await soon { !first.withLock { $0 } })
        #expect(await r.hub.askNow(["mini"]) == ["mini"]); gate.continuation.finish(); await round.value; #expect(await shown(r).state == .live)
    }

    /// Somebody looks at that Mac and its connection breaks: it was shown as live until the next round, and one that came back within ten seconds kept its old figures.
    @Test func aBrokenConnectionIsShownAtOnceAndItsReturnToo() async throws {
        actor Wire { var isCut = false, end: AsyncStream<Void>.Continuation?
            func cut(_ v: Bool) { isCut = v; end?.finish(); end = nil }
            func follow(_ take: @escaping @Sendable (LiveWindow) async -> Void) async throws {
                if isCut { throw Failure(.peerDown, "Cut", retry: "safe") }
                let (s, c) = AsyncStream<Void>.makeStream(); end = c; var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(), cpu: 15, memory: 40, gpu: nil, working: 1)); let t = LiveWindow.clocks(); w.sentAt = t.wall; w.sentUp = t.steady
                await take(w); for await _ in s {}; throw Failure(.peerDown, "Cut", retry: "safe")
            }
        }
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; r.w.peers = [mini()]; await r.fill(); let wire = Wire(), hub = r.hub, lost = Counter()
        let feed = RemoteLive("mini", onBack: { await hub.rejoined("mini") }, onLost: { lost.add(); await hub.lost("mini") }); defer { Task { await feed.end() } }
        _ = try await feed.read(after: nil, ask: .now) { try await wire.follow($1) }; #expect(await shown(r).state == .live)
        r.w.peers = []; await wire.cut(true); #expect(try await soon { await shown(r).state == .lastKnown })
        for _ in 0..<3 { await feed.again(); _ = try? await feed.read(after: nil, ask: .now) { try await wire.follow($1) } }; #expect(lost.count == 1, "once, not with each try")
        r.w.peers = [mini("Mini", 0)]; await wire.cut(false); await feed.again(); _ = try? await feed.read(after: nil, ask: .now) { try await wire.follow($1) }
        #expect(try await soon { let m = await shown(r); return m.state == .live && m.used == 0 })
    }
    /// An answer is kept for fifteen seconds at most. A reset on another Mac within them ends it sooner. Nothing is waited for: only the moment is looked at.
    @Test func aResetOnAnotherMacEndsWhatIsStillTheSame() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; r.w.peers = [mini()]; r.w.accounts = []; await r.fill(); var resets = Date.distantPast, s = await r.hub.stamped()
        // On a busy Mac a round can take longer than the reset is away. Then it is tried again.
        for _ in 0..<50 where resets < Date() { resets = Date() + 8; var m = mini(); m.accounts = [account(80, resets, on: "mini", id: "claude/other")]; r.w.peers = [m]; await r.hub.refreshPeers(); s = await r.hub.stamped() }
        #expect(s.until <= resets); await r.hub.keep("fleet", "a", stamp: s.stamp, until: Date()); #expect(await !r.hub.isStill("fleet", "a"))
    }

    @Test func aDirectAnswerCountsBeforeTheFirstRoundAndKeepsItsReadingTime() async throws {
        let r = try await Rig(); defer { r.done() }
        var m = mini(); m.takenAt = Date() - 310; m.accounts[0].limits.state = .lastKnown; r.w.peers = [m]
        let a = await r.ask("show", ["topic": "macs", "mac": "mini", "require_live": true])
        #expect(a.error == nil && a.outcome == .complete && a.facts.first?.state == .live)
        #expect((a.facts.first?.ageSeconds ?? 0) >= 310)
        #expect(await r.hub.fleet().macs.last?.accounts.first?.limits.state == .lastKnown)
        #expect(await r.hub.canFromReadings().first { $0.id == "macs/mini" }?.answer == .yes)
        #expect(await r.hub.peers.at == nil)
    }

    @Test func oneAnswerAfterFourMinutesDoesNotRenewAnotherMac() async throws {
        let r = try await Rig(); defer { r.done() }
        try await r.ctx.config.update { $0.peers.append(PeerSpec(id: "air", title: "Air", hosts: ["air"])) }
        await r.hub.refreshConfig()
        let air = MacSnapshot(id: "air", title: "Air")
        r.w.peers = [mini(), air]; await r.fill(); await r.hub.agePeers(by: 241)
        let round = await r.hub.peers.at
        r.w.peers = [mini("New", 7)]
        #expect(await r.hub.askNow(["mini"]).isEmpty)
        let a = await r.ask("show", ["topic": "macs"])
        #expect(a.outcome == .partial && a.facts.first { $0.id == "air" }?.state == .lastKnown)
        #expect(a.facts.first { $0.id == "mini" }?.state == .live)
        #expect(await r.hub.peers.at == round)
        #expect(await r.hub.facts().macs.first { $0.id == "mini" }?.accounts.first?.limits.state == .live)
        #expect(await r.hub.icon().signal.macs.first { $0.id == "air" }?.state == .lastKnown)
        await r.hub.agePeers(by: 241)
        #expect(await shown(r).state == .lastKnown)
        #expect(await r.hub.fleet().macs.first { $0.id == "mini" }?.accounts.first?.limits.state == .lastKnown)
        #expect(r.w.lifeCalls.filter { $0 == .snapshots }.count == 2)
    }

    @Test(arguments: [Freshness.lastKnown, .unknown])
    func aFailedRoundEndsTenSecondReuse(_ state: Freshness) async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [mini()]; await r.fill()
        r.w.peers = [mini(state: state)]; await r.hub.refreshPeers()
        let a = await r.ask("show", ["topic": "macs", "mac": "mini", "require_live": true])
        #expect(a.error?.code == .stale)
        #expect(await shown(r).state == state)
        r.w.peers = [mini("Back", 7)]
        #expect(await r.hub.askNow(["mini"]).isEmpty)
        #expect(await shown(r).used == 7)
    }

    @Test func anEmptyRoundCannotEraseANewerAnswerOrRenewAnOlderOne() async throws {
        let r = try await Rig(); defer { r.done() }
        let gate = AsyncStream<Void>.makeStream(), first = Mutex(true), new = mini("New", 7)
        defer { gate.continuation.finish() }
        r.w.peersNow = { if first.withLock({ let f = $0; $0 = false; return f }) { for await _ in gate.stream {}; return [] }; return [new] }
        let round = Task { await r.hub.refreshPeers() }
        try #require(try await soon { first.withLock { $0 } == false })
        #expect(await r.hub.askNow(["mini"]).isEmpty)
        gate.continuation.finish(); await round.value
        let fresh = await shown(r)
        #expect(fresh.state == .live && fresh.used == 7)
        r.w.peersNow = { [] }; await r.hub.refreshPeers()
        let old = await shown(r)
        #expect(old.state == .lastKnown && old.used == 7)
        #expect(await r.hub.askNow(["mini"]) == ["mini"])
    }

    @Test func hereDoesNotReviveTheReadingOrTheRoundFromBeforeSleep() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; r.w.peers = [mini()]; await r.fill()
        let old = AsyncStream<Void>.makeStream(), next = AsyncStream<Void>.makeStream(), calls = Mutex(0)
        defer { old.continuation.finish(); next.continuation.finish() }
        let before = mini("Before"), after = mini("After")
        r.w.peersNow = {
            if calls.withLock({ $0 += 1; return $0 }) == 1 { for await _ in old.stream {}; return [before] }
            for await _ in next.stream {}; return [after]
        }
        let round = Task { await r.hub.refreshPeers() }
        try #require(try await soon { calls.withLock { $0 } == 1 })
        try await r.hub.heard(LifeWord(n: 1, state: .asleep, uuid: Self.uuid), via: "mini")
        #expect(await r.hub.canFromReadings().first { $0.id == "macs/mini" }?.answer == .unknown)
        try await r.hub.heard(LifeWord(n: 2, state: .here, uuid: Self.uuid), via: "mini")
        try #require(try await soon { calls.withLock { $0 } == 2 })
        #expect(await shown(r).state == .lastKnown)
        old.continuation.finish(); await round.value
        let waiting = await shown(r)
        #expect(waiting.title == "Mini" && waiting.state == .lastKnown)
        next.continuation.finish()
        #expect(try await soon { let m = await shown(r); return m.title == "After" && m.state == .live })
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func wakingHereNeedsANewReplyEvenAfterABriefSleep() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [mini()]; await r.fill()
        let gate = AsyncStream<Void>.makeStream(), after = mini("After"); defer { gate.continuation.finish() }
        r.w.peersNow = { for await _ in gate.stream {}; return [after] }
        let waking = Task { await r.hub.back(.woke) }
        try #require(try await soon { r.w.lifeCalls.filter { $0 == .snapshots }.count == 2 })
        #expect(await shown(r).state == .lastKnown)
        gate.continuation.finish(); await waking.value
        let m = await shown(r)
        #expect(m.state == .live && m.title == "After")
    }

    @Test(arguments: [false, true])
    func aBrokenLinkDatesTheReadingUntilCheckedAndRejoinAsksAgain(_ probeAnswered: Bool) async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [mini()]; await r.fill()
        let gate = AsyncStream<Void>.makeStream(); defer { gate.continuation.finish() }
        let probe = mini("Probe")
        r.w.peersNow = { for await _ in gate.stream {}; return probeAnswered ? [probe] : [] }
        let check = Task { await r.hub.lost("mini") }
        try #require(try await soon { r.w.lifeCalls.filter { $0 == .snapshots }.count == 2 })
        #expect(await r.hub.pictureOfBeat().macs.last?.state == .lastKnown)
        gate.continuation.finish(); await check.value
        #expect(await shown(r).state == (probeAnswered ? .live : .lastKnown))
        r.w.peersNow = nil; r.w.peers = [mini("Back")]
        await r.hub.rejoined("mini")
        let back = await shown(r)
        #expect(back.title == "Back" && back.state == .live)
    }

    /// The check of a broken link can still be under way when a round ends, and a word only says that something changed there. A Mac that answers all the time has neither stopped nor come back.
    @Test func aBrokenLinkOrAWordIsNoStopAndNoReturn() async throws {
        let r = try await Rig(uuid: Self.uuid); defer { r.done() }; let m = mini(); r.w.peers = [m]; await r.fill(); await r.hub.refreshPeers()
        func events() async throws -> [String] { try await r.ctx.db.events(from: .distantPast).map(\.text).filter { $0.contains("repl") } }
        let before = try await events().count, round = AsyncStream<Void>.makeStream(), check = AsyncStream<Void>.makeStream(), calls = Mutex(0)
        defer { round.continuation.finish(); check.continuation.finish() }
        r.w.peersNow = { let n = calls.withLock { $0 += 1; return $0 }; if n == 1 { for await _ in round.stream {} } else if n == 2 { for await _ in check.stream {} }; return [m] }
        let a = Task { await r.hub.refreshPeers() }; try #require(try await soon { calls.withLock { $0 } == 1 })
        let b = Task { await r.hub.lost("mini") }; try #require(try await soon { calls.withLock { $0 } == 2 })
        round.continuation.finish(); await a.value; check.continuation.finish(); await b.value; await r.hub.refreshPeers()
        #expect(try await events().count == before, "a link that broke during a round")
        for n in 1...3 { try await r.hub.heard(LifeWord(n: Int64(n), state: .here, uuid: Self.uuid), via: "mini"); await r.hub.refreshPeers() }
        #expect(try await events().count == before, "three words that something changed")
        // One that is really gone is written down, and so is its return.
        r.w.peersNow = { [] }; await r.hub.refreshPeers(); r.w.peersNow = { [m] }; await r.hub.refreshPeers()
        #expect(try await events().count == before + 2)
    }
}
