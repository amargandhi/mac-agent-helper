import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// Like an older agy, ask by place and give figures without ever naming the account.
private struct OldTool: UsageProbe {
    let probe: FakeProbe
    let provider = Provider.antigravity, slot = GoogleProbe.slot
    func read(_ ask: Ask) async -> ProbeResult {
        let answer = await probe.read(Ask(last: nil, due: { _ in ask.due(slot) }))
        guard case .account = answer.signIn else { return answer }
        return .init(signIn: .unnamed(why: "No name."), limits: answer.limits)
    }
}

extension EngineTests {
    /// A background check answers straight away with the previous list. Wait for the one it just started.
    @discardableResult private func beat(_ e: UsageEngine) async throws -> [AccountUsage] {
        _ = await e.accounts(fresh: false)
        for _ in 0..<400 {
            if await !e.isChecking { return await e.accounts(fresh: false) }
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(await e.isChecking == false)
        return await e.accounts(fresh: false)
    }

    private func requests(_ db: Database, provider: Provider, account: String) async throws {
        try await db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)")
        try await db.run("INSERT INTO usage_name VALUES(0,''),(1,?),(2,?)", [.text(provider.rawValue), .text(account)])
        try await db.run("CREATE TABLE usage_request(at REAL,chat INTEGER,provider INTEGER,account INTEGER)")
        try await db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
    }
    private func count(_ db: Database, complete: Bool = true, left: Int = 0, account: Int64? = nil) async throws {
        let cover = UsageCoverage.Mac(id: "m", title: "m", complete: complete, to: clock.now, filesLeft: left)
        try await db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
        if let account { try await db.run("INSERT INTO usage_request VALUES(?,1,1,?)", [.real(clock.now.timeIntervalSince1970 - 1), .int(account)]) }
    }

    @Test func aDayWithoutAName() async throws {
        let (_, c) = try engine([]), clock = clock
        let p = FakeProbe(Identity(provider: .antigravity, email: "ana@example.com"), read(10, resetIn: 200_000))
        let e = UsageEngine(c, probes: { _ in [OldTool(probe: p)] }, clock: { clock.now })
        try await requests(c.db, provider: .antigravity, account: "antigravity/other")
        for i in 0...288 {
            if i > 0 { clock.pass(300) }
            try await count(c.db)
            let a = try #require(try await beat(e).first)
            #expect(a.limits.state == .live && a.limits.why == nil)
            #expect(a.limits.at == clock.now.addingTimeInterval(-Double(i % 12 * 300)))
        }
        #expect(p.asked == 25 && p.looked == 289)
        #expect(try await c.db.run("SELECT 1 FROM usage_account").isEmpty)
        for account in [2, 0] as [Int64] {
            let asked = p.asked
            for i in 1...3 {
                clock.pass(300); try await count(c.db, account: i == 1 ? account : nil); try await beat(e)
                #expect(p.asked == asked + (i == 3 ? 1 : 0))
            }
        }
        let looked = p.looked
        clock.pass(300); try await count(c.db); try await beat(e)
        #expect(p.looked == looked + 1)
        clock.pass(300); try await count(c.db); try await beat(e)
        #expect(p.looked == looked + 2)
        for complete in [false, true] {
            let asked = p.asked
            for _ in 0..<3 {
                clock.pass(300); try await count(c.db, complete: complete, left: complete ? 1 : 0); try await beat(e)
            }
            #expect(p.asked == asked + 1, "a gap or chats still to count")
        }
        let before = p.looked
        for _ in 0..<2 { clock.pass(300); try await count(c.db); try await beat(e) }
        #expect(p.looked == before + 2)
        p.set(.couldNotCheck("No answer."))
        clock.pass(300); try await count(c.db); try await beat(e)
        clock.pass(300); try await count(c.db); try await beat(e)
        #expect(p.looked == before + 4, "the last answer no longer says the tool cannot name the account")
    }

    @Test func anUnchangedSignInWithoutAnAccountWaitsForTheUsualInterval() async throws {
        let p = FakeProbe(Identity(provider: .codex), .notAsked)
        p.set(.unnamed(why: "No name.")); p.mark("same")
        let (e, _) = try engine([p])
        try await beat(e)
        for i in 1...3 {
            clock.pass(300); try await beat(e)
            #expect(p.looked == (i == 3 ? 2 : 1))
        }
        clock.pass(300); p.mark("changed"); try await beat(e)
        #expect(p.looked == 3)
    }

    @Test func anUnnamedToolStillChecksSignInAndKeepsItsUsualPaceNearAReset() async throws {
        let (_, c) = try engine([]), clock = clock
        let p = FakeProbe(Identity(provider: .antigravity), read(10, resetIn: 3500))
        let e = UsageEngine(c, probes: { _ in [OldTool(probe: p)] }, clock: { clock.now })
        try await requests(c.db, provider: .antigravity, account: "antigravity/other")
        try await count(c.db); try await beat(e)
        for i in 1...3 {
            clock.pass(300); try await count(c.db, account: 0); try await beat(e)
            #expect(p.asked == (i == 3 ? 2 : 1))
        }
        clock.pass(300); try await count(c.db); try await beat(e)
        p.set(.signedOut(why: "Signed out.", worthShowing: false))
        clock.pass(300); try await count(c.db)
        #expect(try await beat(e).isEmpty)
        #expect(p.looked == 6 && p.asked == 2)
    }

    @Test func aChangeBehindALinkOrAnotherCopyIsSeenAtTheNextLook() async throws {
        let files = FileManager.default, dir = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let tool = dir.appending(path: "agy"), link = dir.appending(path: "link"), other = dir.appending(path: "other")
        func write(_ script: String, to file: URL) throws {
            try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: file, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let ask = Ask(last: nil, due: { _ in false })
        try write("exit 2", to: tool)
        try files.createSymbolicLink(at: link, withDestinationURL: tool)
        let probe = GoogleProbe(tool: link.path, app: false, proxy: ProxyConfig())
        guard case .unnamed = await probe.read(ask).signIn else { Issue.record("Expected an unnamed account."); return }
        try write("exit 1", to: tool)
        guard case .signedOut = await probe.read(ask).signIn else { Issue.record("Expected a sign-out."); return }
        try write("echo 'Signed in as ana@example.com (Google OAuth).'", to: other)
        let both = GoogleProbe(tools: [link.path, other.path], app: false, proxy: ProxyConfig())
        guard case .account(let who) = await both.read(ask).signIn else { Issue.record("Expected the second copy."); return }
        #expect(who.email == "ana@example.com")
    }

    private func peer(_ accounts: [AccountUsage], id: String = "other") -> MacSnapshot {
        MacSnapshot(id: id, title: id, takenAt: clock.now, accounts: accounts)
    }

    @Test func twoMacsWorkingAllDay() async throws {
        func day(sharing: Bool) async throws -> Int {
            let a = FakeProbe(who, read(10, resetIn: 200_000)), b = FakeProbe(who, read(20, resetIn: 200_000))
            let (one, c) = try engine([a]), (two, d) = try engine([b])
            for db in [c.db, d.db] { try await requests(db, provider: .claude, account: who.id) }
            var last = [clock.now, clock.now], previous: [AccountUsage] = []
            // Both look every five minutes, a minute apart. Each hears what the other last read.
            for _ in 0..<288 {
                for (i, e, p, db) in [(0, one, a, c.db), (1, two, b, d.db)] {
                    if sharing { await e.heard([peer(previous, id: i == 0 ? "two" : "one")]) }
                    try await count(db, account: 2)
                    let asked = p.asked
                    previous = try await beat(e)
                    #expect(clock.now.timeIntervalSince(last[i]) <= 65 * 60)
                    if p.asked > asked { last[i] = clock.now }
                    let latest = sharing && last[1 - i] > last[i] ? 1 - i : i
                    #expect(previous.first?.limits.at == last[latest] && previous.first?.limits.state == .live)
                    #expect(previous.first?.limits.source == (latest == i ? "test" : "peer"))
                    #expect(previous.first?.limits.value?.first?.usedPercent == (latest == 0 ? 10 : 20))
                    clock.pass(i == 0 ? 60 : 240)
                }
            }
            return a.asked + b.asked
        }
        let separate = try await day(sharing: false), together = try await day(sharing: true)
        #expect(separate == 192)
        #expect(together * 10 <= separate * 7)
    }

    @Test func aMacThatWentAwayStopsCounting() async throws {
        let p = FakeProbe(who, read(10)), (e, c) = try engine([p]), start = clock.now
        let service: any UsageService = e
        let mine = try #require(await e.accounts(fresh: false).first)
        var other = mine
        clock.pass(1500); other.limits.at = clock.now; other.limits.value?[0].usedPercent = 97
        other.permissionAt = clock.now; other.ordinaryUsageAllowed = false; other.paidAfterLimit = true
        other.forecasts = [Forecast(windowID: "5h", earliest: clock.now + 100, latest: clock.now + 200, note: "test")]
        other.signedInOn = ["other"]; other.displayName = "Other"
        await service.heard([peer([other]), peer([mine], id: "older")])
        let kept = try #require(try await beat(e).first)
        #expect(p.asked == 1 && kept.limits.at == clock.now && kept.limits.state == .live && kept.limits.why == nil)
        #expect(kept.limits.value?.first?.usedPercent == 97 && kept.limits.source == "peer")
        #expect(kept.permissionAt == clock.now && kept.ordinaryUsageAllowed == false && kept.paidAfterLimit == true)
        #expect(kept.forecasts == other.forecasts && kept.signedInOn == mine.signedInOn && kept.displayName == mine.displayName)
        #expect(try await c.db.points("usage/\(who.id)/5h", from: start, to: clock.now).map(\.value) == [10])
        await service.heard([])
        #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 97)
        clock.pass(300)
        let own = try #require(try await beat(e).first)
        #expect(p.asked == 2 && own.limits.at == clock.now && own.limits.source == "test")
        #expect(own.limits.value?.first?.usedPercent == 10)
    }

    @Test func aNewerPeerReadingReachesListenersBeforeTheNextCheck() async throws {
        let p = FakeProbe(who, read(80)), (e, _) = try engine([p]), heard = Heard()
        var other = try #require(await e.accounts(fresh: false).first)
        await e.whenChecked { heard.add(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent ?? -1) }
        clock.pass(60); other.limits.at = clock.now; other.limits.value?[0].usedPercent = 97
        await e.heard([peer([other])]); await e.heard([peer([other])])
        #expect(heard.all == [97] && p.asked == 1)
    }

    @Test func aPeerCannotHideALocalFailure() async throws {
        let p = FakeProbe(who, read(10)), (e, _) = try engine([p])
        var other = try #require(await e.accounts(fresh: false).first)
        clock.pass(300); p.set(.failed("No answer."))
        _ = await e.accounts(fresh: true)
        clock.pass(60); other.limits.at = clock.now; other.limits.value?[0].usedPercent = 97
        await e.heard([peer([other])])
        let answer = try #require(await e.accounts(fresh: false).first)
        #expect(answer.limits.state == .lastKnown && answer.limits.why == "No answer.")
        #expect(answer.limits.value?.first?.usedPercent == 10 && answer.limits.source == "test")
    }

    enum PeerReading: CaseIterable {
        case same, otherNative, noNative, otherID, lastKnown, future, older, problem, missingTime, empty, unknown, relayed, reset, carried
    }
    @Test(arguments: PeerReading.allCases) func onlyTheSameCodexWorkspaceCounts(_ kind: PeerReading) async throws {
        let account = Identity(provider: .codex, email: who.email, organisation: "Studio")
        let w = LimitWindow(id: "5h", title: "5 hours", usedPercent: 10, resetsAt: nil, durationSeconds: 18_000)
        let p = FakeProbe(account, .read([w], source: "test", terms: Terms(account: kind == .noNative ? nil : "one")))
        let (e, _) = try engine([p])
        var other = try #require(await e.accounts(fresh: false).first)
        clock.pass(900); other.limits.at = clock.now; other.limits.value?[0].usedPercent = 97
        switch kind {
        case .same, .noNative: break
        case .otherNative: other.native = "two"
        case .otherID: other.id = "codex/other"
        case .lastKnown: other.limits.state = .lastKnown
        case .future: other.limits.at = clock.now.addingTimeInterval(1)
        case .older: other.limits.at = clock.now.addingTimeInterval(-901)
        case .problem: other.limits.why = "Could not save."
        case .missingTime: other.limits.at = nil
        case .empty: other.limits.value = []
        case .unknown: other.limits.value?[0].usedPercent = nil
        case .relayed: other.limits.source = "peer"
        case .reset: other.limits.value?[0].resetsAt = clock.now
        case .carried: other.limits.value?[0].readAt = clock.now - 200
        }
        await e.heard([peer([other])])
        let answer = try #require(try await beat(e).first)
        #expect(p.asked == (kind == .same ? 1 : 2))
        #expect(answer.limits.value?.first?.usedPercent == (kind == .same ? 97 : 10))
    }

    @Test func aPeerCannotSettleWhichWorkspaceIsHere() async throws {
        let account = Identity(provider: .codex, email: who.email, organisation: "Studio")
        func limits(_ id: String) -> LimitsResult {
            .read([.init(id: "week", title: "Week", usedPercent: 10, resetsAt: nil, durationSeconds: nil)], source: "test", terms: Terms(account: id))
        }
        let p = FakeProbe(account, limits("one")), (e, _) = try engine([p])
        p.mark("first")
        var other = try #require(await e.accounts(fresh: false).first)
        clock.pass(300); other.limits.at = clock.now; await e.heard([peer([other])])
        p.mark("second"); p.set(limits("two"))
        var both = try await beat(e)
        try #require(both.count == 2 && p.asked == 2, "a changed sign-in needs proof at once")
        clock.pass(900)
        for i in both.indices { both[i].limits.at = clock.now }
        await e.heard([peer(both)]); try await beat(e)
        #expect(p.asked == 3, "even the right native id cannot settle which of the two is signed in")
    }
}

extension ScheduleTests {
    @Test func anotherMacCannotProveOurSignInOrMendAFailure() {
        func ask(_ a: AccountRow, _ now: TimeInterval, heard: TimeInterval, fresh: Bool = false) -> Bool {
            Schedule.due(a, fresh: fresh, every: 15, now: t.addingTimeInterval(now), heard: t.addingTimeInterval(heard))
        }
        #expect(ask(row(600), 900, heard: 599))
        #expect(ask(row(600), 900, heard: 659))
        #expect(ask(row(600), 900, heard: 660) == false)
        #expect(ask(row(7200), 3599, heard: 3500) == false)
        #expect(ask(row(7200), 3600, heard: 3500))
        #expect(ask(row(), 59, heard: 58, fresh: true) == false)
        #expect(ask(row(), 60, heard: 59, fresh: true))
        let failed = Schedule.after(row(), .failed("No answer."), now: t)
        #expect(ask(failed, 900, heard: 800))
        let refused = Schedule.after(row(), .refused("Too often."), now: t)
        #expect(ask(refused, 1799, heard: 1700) == false)
        #expect(ask(refused, 1800, heard: 1700))
    }
}
