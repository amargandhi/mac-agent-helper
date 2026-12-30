import Foundation
import Testing
import HelperCore
@testable import PowerKit

private func job(_ kind: AwakeWork.Kind, _ since: Date, busy: Bool = false) -> AwakeWork { AwakeWork(kind: kind, tool: "claude", since: since, busy: busy) }

/// Everything that can go wrong beside a hold, on a Mac made of nothing but a clock: `needed` counts every second in which the Mac could have gone to sleep.
@Suite(.timeLimit(.minutes(3))) struct AwakeHardTests {
    let h: Hard; var mac: FakeMac { h.mac }
    init() throws { h = try Hard() }

    // MARK: Something hangs
    @Test func aDatabaseThatHangsLosesNoHold() async throws {
        let a = h.helper(); await a.round(["codex"]); #expect(mac.mac); mac.needed = true
        let stuck = await Stuck(h.context.db), asked = Task { try await a.start { $0.seconds = 7200 } }; try await Task.sleep(for: .milliseconds(100)); await a.beside()
        var fed = true
        for _ in 0..<160 { await mac.pass(15) { await a.beside() }; if fed { fed = await inTime { await a.feed(["codex"]) } } }      // 40 minutes
        #expect(fed, "whoever feeds stands still"); #expect(mac.bare == 0); #expect(mac.longest <= Assertion.longest); mac.needed = false
        for _ in 0..<44 where fed { await mac.pass(15) { await a.beside() }; fed = await inTime { await a.feed([]) } }; #expect(!mac.mac)      // the work ended, and nothing holds on to it
        stuck.open(); let id = try await asked.value; #expect(mac.mac); _ = try await a.e.act(.end(id), by: Hard.owner); #expect(!mac.mac); #expect(try await h.rows("power_session") == 0)
    }
    @Test func newWorkIsHeldWhileTheDatabaseHangs() async throws {
        let a = h.helper(); await a.round([]); let stuck = await Stuck(h.context.db), asked = Task { try? await a.start { $0.seconds = 60 } }; try await Task.sleep(for: .milliseconds(100)); #expect(!mac.mac)
        // A new scan has a new timestamp. Feeding the previous scan twice must not mark it fresh.
        await mac.pass(1) { await a.beside() }
        #expect(await inTime { await a.feed(["claude"]) }); await mac.pass(20) { await a.beside() }; #expect(mac.mac); stuck.open(); _ = await asked.value
    }
    @Test func aDatabaseThatHangsAtTheStartHoldsWhatIsKnown() async throws {
        try await h.context.config.update { $0.awakeMode = .on }
        let stuck = await Stuck(h.context.db), a = h.helper(), asked = Task { _ = await a.e.tick(agentsBusy: false) }
        for _ in 0..<50 { if mac.waiting > 0 { break }; try await Task.sleep(for: .milliseconds(20)) }
        await mac.pass(6) { await a.beside() }; #expect(mac.mac); mac.needed = true; await mac.pass(1900) { await a.beside() }; #expect(mac.bare == 0); stuck.open(); await asked.value; #expect(await a.e.report().reasons.map(\.id) == ["always"])
    }
    /// A service such as VPN is silent for good. Only its own rule may suffer.
    @Test func aServiceThatHangsStopsOnlyItsRule() async throws {
        let a = h.helper(), gate = DispatchSemaphore(value: 0); _ = try await a.e.act(.ruleAdd(name: "Office", when: ["vpn:V1"], display: nil), by: Hard.owner)
        a.watch.block = { c in if c.contains(where: { $0.kind == "vpn" }) { gate.wait() } }; defer { a.watch.block = nil; for _ in 0..<500 { gate.signal() } }
        #expect(await inTime(20) { await a.round(["codex"]) }); #expect(mac.mac); mac.needed = true
        guard mac.mac else { return }
        for _ in 0..<120 { await a.pass(15); #expect(await inTime(20) { await a.round(["codex"]) }) }; #expect(mac.bare == 0)
        mac.needed = false; a.watch.on.w.power?.mains = false; a.watch.on.w.power?.percent = 5; await a.round(["codex"]); #expect(!mac.mac)      // the battery is still read
    }
    @Test func aLateServiceIsKnownForAWhileAndThenNot() async throws {
        let mac = HardWatch(FakeMac().helper().claims), r = WorldReader(most: 0.1, keeps: 0.6), gate = DispatchSemaphore(value: 0), news = DispatchSemaphore(value: 0), c: Set<AwakeCondition> = [.vpn("V1")]
        mac.on.w.vpns = ["V1": true]; r.changed = { news.signal() }; #expect(r.read(mac, c).vpns == ["V1": true]); mac.block = { _ in gate.wait() }
        mac.on.w.vpns = ["V1": false]; #expect(r.read(mac, c).vpns == ["V1": true]); mac.on.w.power?.percent = 7; #expect(r.read(mac, c).power?.percent == 7)
        try await Task.sleep(for: .milliseconds(700)); #expect(r.read(mac, c).vpns.isEmpty); gate.signal(); #expect(await inTime { news.wait() }); gate.signal(); #expect(r.read(mac, c).vpns == ["V1": false])
        let at = Date(); mac.block = { _ in }; #expect(r.read(mac, [.mains]).power?.percent == 7); #expect(Date().timeIntervalSince(at) < 0.1)
    }
    /// The engine itself stands still in a question to macOS. The spare claims take over for half an hour, and not for ever.
    @Test func anEngineThatStandsStillIsCoveredForHalfAnHour() async throws {
        let a = h.helper(), gate = DispatchSemaphore(value: 0); await a.round(["codex"]); let s = await a.e.spare; mac.needed = true
        a.watch.block = { _ in gate.wait() }; Task { await a.e.look() }; #expect(await inTime(1) { await a.e.look() } == false)
        func pass(_ t: Double) async { await mac.pass(t) { await withCheckedContinuation { c in s.queue.async { c.resume() } } } }
        await pass(1795); #expect(mac.bare == 0); #expect(mac.longest <= Assertion.longest); mac.needed = false; await pass(10); #expect(!mac.mac); #expect(s.isWaiting == false)
        a.watch.block = nil; for _ in 0..<9 { gate.signal() }; await a.round(["codex"]); #expect(mac.mac); #expect(s.count == 0); #expect(mac.claims.filter { $0.kind == .system }.count == 1)
    }
    @Test func theSparesKeepToTheEndSomebodyChose() async throws {
        let a = h.helper(), gate = DispatchSemaphore(value: 0); _ = try await a.start { $0.seconds = 900 }; let s = await a.e.spare
        a.watch.block = { _ in gate.wait() }; #expect(await inTime(1) { await a.e.look() } == false); mac.needed = true
        func pass(_ t: Double) async { await mac.pass(t) { await withCheckedContinuation { c in s.queue.async { c.resume() } } } }
        await pass(895); #expect(mac.bare == 0); mac.needed = false; await pass(10); #expect(!mac.mac); a.watch.block = nil; for _ in 0..<9 { gate.signal() }; await a.settle()
    }
    @Test func aHubThatStopsFeedingHoldsForHalfAnHourAndSaysSo() async throws {
        let a = h.helper(); await a.round(["codex"]); mac.needed = true
        func only(_ s: Double) async -> AwakeReport { var r = await a.e.report(); for _ in 0..<Int(s / 15) { await a.pass(15); _ = await a.e.tick(agentsBusy: false); r = await a.e.report() }; return r }
        #expect(await only(1770).mac); #expect(mac.bare == 0); mac.needed = false; let r = await only(60); #expect(!r.mac && !mac.mac); #expect(r.work == nil); #expect(r.state != .active)
        #expect(await a.e.choices().first { $0.id == "agent:any" }?.now == .unknown)
    }

    // MARK: The helper or the Mac starts again
    enum State: String, CaseIterable { case timer, untilStopped, whileDrive, rule, always, oldTimer, automatic, extended, request, paused, pausedAutomatic, pausedRule }
    func reach(_ s: State, _ a: HardHelper) async throws {
        let owner = Hard.owner
        switch s {
        case .timer: _ = try await a.start { $0.seconds = 7200 }
        case .untilStopped: _ = try await a.start { $0.indefinite = true }
        case .whileDrive: _ = try await a.start { $0.condition = "drive:D1" }
        case .rule: _ = try await a.e.act(.ruleAdd(name: "SSD", when: ["drive:D1"], display: nil), by: owner)
        case .always: _ = try await a.e.act(.mode(.on), by: owner)
        case .oldTimer: try await a.e.setMode(.timed, until: mac.date + 7200)
        case .automatic: await a.round(["codex"], [job(.build, mac.date, busy: true)])
        case .extended: let id = try await a.start { $0.seconds = 60 }; await a.pass(59.5); _ = try await a.e.act(.extend(id, seconds: 7200), by: owner)
        case .request: _ = try await a.e.hold(id: "h_1", reason: "r", by: "codex", who: "codex/1", proof: "process", pid: nil, until: mac.date + 7200)
        case .paused: let id = try await a.start { $0.seconds = 7200 }; _ = try await a.e.act(.pause(id), by: owner)
        case .pausedAutomatic: await a.round(["codex"]); _ = try await a.e.act(.pause("auto"), by: owner)
        case .pausedRule: let id = try await a.e.act(.ruleAdd(name: "SSD", when: ["drive:D1"], display: nil), by: owner).id!; _ = try await a.e.act(.pause(id), by: owner)
        }
    }
    @Test(arguments: State.allCases) func everyStateOutlivesTheHelperAndTheRightOnesTheMac(_ s: State) async throws {
        let a = h.helper(), isPaused = s.rawValue.hasPrefix("paused"); try await reach(s, a); let was = await a.e.report(); #expect(was.mac == !isPaused)
        a.kill(); #expect(!mac.mac); let b = h.helper(); await b.feed([], complete: false); let now = await b.e.status().report!      // the first look of a helper that has just started has not read every chat
        func said(_ r: AwakeReport) -> [String] { r.reasons.map { "\($0.id) \($0.state) \($0.until.map { Int($0.timeIntervalSince1970.rounded()) } ?? 0)" } }
        if s != .pausedAutomatic { #expect(said(now) == said(was)) }; #expect(now.mac == !isPaused); #expect(mac.mac == !isPaused)
        await b.run(600, s == .automatic ? ["codex"] : []); #expect(mac.mac == !isPaused); b.kill()
        let c = h.helper(boot: "B2"), last = await c.round([])
        #expect(mac.mac == [.rule, .always, .oldTimer, .pausedRule].contains(s)); #expect(last.reasons.count == ([.rule, .always, .oldTimer, .pausedRule].contains(s) ? 1 : 0)); #expect(try await h.rows("power_session") == 0); #expect(try await h.rows("power_hold") == 0)
    }

    // MARK: Two at once
    @Test func oneThatEndsLeavesTheOtherAlone() async throws {
        let a = h.helper(); var s = AwakeStart(); s.reason = "Export"; s.seconds = 3600
        let one = try await a.e.act(.start(s), by: Hard.codex).id!, two = try await a.e.act(.start(s), by: Hard.claude).id!, me = try await a.e.act(.start(s), by: Hard.owner).id!; #expect(Set([one, two, me]).count == 3)
        mac.needed = true; for id in [one, me] { _ = try await a.e.act(.end(id), by: Hard.owner); await a.pass(700); #expect(mac.mac) }; #expect(mac.bare == 0)
        mac.needed = false; _ = try await a.e.act(.end(two), by: Hard.claude); #expect(mac.claims.isEmpty)
    }
    @Test func anotherAppBesideUsIsNamedAndLeftAlone() async throws {
        let a = h.helper(); mac.apps = [AwakeOther(name: "Amphetamine", pid: 7, display: false)]; var r = await a.round([]); #expect(r.state == .other && !r.mac && !mac.mac); #expect(await a.e.status().awake)
        let id = try await a.start { $0.seconds = 600 }; r = await a.e.report(); #expect(r.state == .active && r.mac && r.others?.map(\.name) == ["Amphetamine"]); mac.apps = []; #expect(await a.e.report().mac)
        mac.apps = [AwakeOther(name: "caffeinate", pid: 8, display: true)]; _ = try await a.e.act(.end(id), by: Hard.owner); r = await a.e.report(); #expect(!r.mac && r.state == .other); mac.apps = []; #expect(await a.e.report().state == .idle)
    }
    /// During an update the old helper may still be there when the new one looks.
    @Test func twoHelpersForAMomentLoseNothingAndLeaveNothing() async throws {
        let a = h.helper(), id = try await a.start { $0.seconds = 3600 }; mac.needed = true; await a.pass(300)
        let b = h.helper(); #expect(await b.round([]).mac); await a.pass(30); a.kill(); #expect(mac.mac); await b.pass(900); #expect(mac.bare == 0); mac.needed = false
        _ = try await b.e.act(.end(id), by: Hard.owner); #expect(mac.claims.isEmpty); #expect(try await h.rows("power_session") == 0)
    }

    // MARK: Power and heat
    @Test func pulledOutAndInWithinOneLookIsNothing() async throws {
        let a = h.helper(); a.watch.on.w.power?.percent = 15; let was = await a.round(["codex"]); #expect(was.mac); a.watch.on.w.power?.mains = false; a.watch.on.w.power?.mains = true
        let r = await a.round(["codex"]); #expect(r.mac && r.interruption == nil && r.pause == nil)
    }
    @Test func aLoosePlugIsOneInterruptionAndTheEndIsRight() async throws {
        let a = h.helper(); a.watch.on.w.power?.percent = 15; await a.round(["codex"]); var ids: Set<String> = []
        for n in 0..<180 { a.watch.on.w.power?.mains = n % 2 == 1; await a.pass(1); await a.e.look(); #expect(mac.mac == (n % 2 == 1)); if let i = await a.e.report().interruption { ids.insert(i.id) } }
        #expect(ids.count == 1); await a.pass(120); a.watch.on.w.power?.mains = false; await a.round(["codex"]); #expect(await a.e.report().interruption.map { !ids.contains($0.id) } == true)      // two minutes later it is a new one
    }
    @Test func oneReadingThatFailsPausesNothing() async throws {
        let a = h.helper(); await a.round(["codex"]); let good = a.watch.on.w.power; mac.needed = true
        a.watch.on.w.power = nil; #expect(await a.round(["codex"]).mac); await a.run(45, ["codex"]); #expect(mac.mac); a.watch.on.w.power = good; await a.round(["codex"]); #expect(mac.bare == 0); mac.needed = false
        a.watch.on.w.power = nil; await a.run(75, ["codex"]); let r = await a.e.report(); #expect(!mac.mac && r.pause?.why == "battery_unknown")      // unknown for longer is not safe
        let desk = try Hard(), d = desk.helper(); d.watch.on.w.power = .init(battery: false, mains: true, charging: nil, percent: nil); await d.round(["codex"]); d.watch.on.w.power = nil; await d.run(600, ["codex"]); #expect(desk.mac.mac)      // a Mac without a battery does not get one
    }
    @Test func aKnownUnplugIsNotHiddenByAnUnknownPercentage() async throws {
        let a = h.helper()
        _ = try await a.e.act(.set("mains_only", true), by: Hard.owner)
        _ = try await a.e.act(.set("battery", .null), by: Hard.owner)
        #expect(await a.round(["codex"]).mac)
        a.watch.on.w.power = .init(battery: true, mains: false, charging: false, percent: nil)
        #expect(await a.round(["codex"]).pause?.why == "mains")
        #expect(!mac.mac)
        a.watch.on.w.power = nil
        #expect(await a.round(["codex"]).pause?.why == "mains")
        #expect(!mac.mac)
    }
    @Test func theLimitIsMetExactlyAndCanChangeWhileHeld() async throws {
        let a = h.helper(); a.watch.on.w.power = .init(battery: true, mains: false, charging: false, percent: 21); #expect(await a.round(["codex"]).mac)
        a.watch.on.w.power?.percent = 20; #expect(await a.round(["codex"]).pause?.why == "battery"); a.watch.on.w.power?.percent = 24; #expect(await a.round(["codex"]).mac == false); a.watch.on.w.power?.percent = 25; #expect(await a.round(["codex"]).mac)
        _ = try await a.e.act(.set("battery", 30), by: Hard.owner); #expect(!mac.mac); _ = try await a.e.act(.set("battery", .null), by: Hard.owner); #expect(mac.mac)
        a.watch.on.w.lowPower = true; #expect(await a.round(["codex"]).mac); _ = try await a.e.act(.set("low_power", true), by: Hard.owner); #expect(!mac.mac); a.watch.on.w.lowPower = false; #expect(await a.round(["codex"]).mac)
    }
    @Test func heatThatComesAndGoesIsOnePause() async throws {
        let a = h.helper(); await a.round(["codex"]); var ids: Set<String> = []
        for n in 0..<20 { a.watch.on.w.heat = n % 2 == 0 ? .serious : .warm; await a.run(30, ["codex"]); #expect(!mac.mac); if let i = await a.e.report().interruption { ids.insert(i.id) } }
        #expect(ids.count == 1); await a.run(120, ["codex"]); #expect(mac.mac)
    }
    @Test func whatMacOSRefusesIsAskedAgainSoon() async throws {
        let a = h.helper(); mac.refuses = [.system]; let r = await a.round(["codex"]); #expect(!mac.mac && r.interruption?.why == "refused" && r.problem != nil && !r.mac)
        mac.refuses = []; await a.pass(6); #expect(mac.mac); #expect(await a.e.report().interruption == nil)      // no round in between
        mac.forget(); #expect(await a.round(["codex"]).mac); #expect(mac.mac); mac.silent = true; #expect(await a.e.report().mac == false); #expect(await a.e.report().problem != nil); #expect(mac.mac)      // held, but nobody confirmed it: it is not claimed
    }

    // MARK: The screen
    enum Kind: CaseIterable { case always, session, request, rule, automatic }
    @Test(arguments: Kind.allCases, AwakeScreen.Want.allCases) func theScreenFollowsItsOwnChoice(_ k: Kind, _ want: AwakeScreen.Want) async throws {
        let a = h.helper(); _ = try await a.e.act(.set("screen", .string(want.rawValue)), by: Hard.owner)
        switch k {
        case .always: _ = try await a.e.act(.mode(.on), by: Hard.owner)
        case .session: _ = try await a.start { $0.indefinite = true }
        case .request: _ = try await a.e.hold(id: "h_1", reason: "r", by: "codex", who: "codex/1", proof: "process", pid: nil, until: mac.date + 14400)
        case .rule: _ = try await a.e.act(.ruleAdd(name: "SSD", when: ["drive:D1"], display: nil), by: Hard.owner)
        case .automatic: await a.round(["codex"])
        }
        #expect(mac.screen == (want == .on || want == .work && k == .automatic)); #expect(mac.mac)
        a.watch.on.screenSession = false; await a.round(["codex"]); #expect(mac.mac); #expect(mac.screen == (want != .off)); await a.run(330); #expect(mac.mac); #expect(mac.screen == (want == .on))      // the screen's session ended, and the agent did too
    }

    // MARK: Times
    @Test func aTimerEndsOnTheMomentWithoutARound() async throws {
        let a = h.helper(); _ = try await a.start { $0.seconds = 100 }; mac.needed = true; await a.pass(99.9); #expect(mac.mac && mac.bare == 0); mac.needed = false; await a.pass(0.2); #expect(mac.claims.isEmpty); #expect(try await h.rows("power_session") == 0)
        _ = try await a.start { $0.seconds = 3 }; await a.pass(2.9); #expect(mac.mac); await a.pass(0.2); #expect(mac.claims.isEmpty)      // shorter than one look
        let id = try await a.start { $0.seconds = 100 }; mac.needed = true; await a.pass(99.5); _ = try await a.e.act(.extend(id, seconds: 900), by: Hard.owner); await a.pass(900.4); #expect(mac.bare == 0); mac.needed = false; await a.pass(0.2); #expect(mac.claims.isEmpty)
    }
    @Test func aShortTimerDoesNotDoubleEveryClaim() async throws {
        let a = h.helper()
        _ = try await a.start { $0.seconds = 60 }
        #expect(await a.e.spare.isWaiting == false)
        _ = try await a.start { $0.seconds = 7200 }
        let made = mac.made
        await a.pass(30)
        #expect(mac.made == made)
        #expect(mac.claims.filter { $0.kind == .system }.count == 2)
    }
    @Test func sevenDaysWithoutOneRound() async throws {
        let a = h.helper(); _ = try await a.start { $0.seconds = 7 * 86400 }; mac.needed = true; await a.pass(7 * 86400 - 1); #expect(mac.bare == 0); #expect(mac.longest <= Assertion.longest); mac.needed = false; await a.pass(2); #expect(mac.claims.isEmpty)
    }
    @Test func anAgentThatExtendsItsEndTimeGetsIt() async throws {
        let a = h.helper(); var s = AwakeStart(); s.until = mac.date + 3 * 3600; let id = try await a.e.act(.start(s), by: Hard.codex).id!; mac.needed = true
        await a.pass(10000); _ = try await a.e.act(.extend(id, seconds: 3 * 3600), by: Hard.codex); #expect(await a.e.report().until == s.until! + 10800); await a.pass(6 * 3600 - 10001); #expect(mac.bare == 0); mac.needed = false; await a.pass(2); #expect(mac.claims.isEmpty)
    }

    // MARK: The clock
    static let days = 86400.0
    @Test(arguments: [-2 * days, -3600, -200, 200, 2700, 2 * days]) func aClockThatIsSetChangesNoLength(_ by: Double) async throws {
        let a = h.helper(), id = try await a.start { $0.seconds = 7200 }; mac.needed = true; await a.pass(1800); mac.set(clock: by); await a.pass(5399); #expect(mac.bare == 0); mac.needed = false; await a.pass(2); #expect(mac.claims.isEmpty); #expect(await a.e.report().reasons.contains { $0.id == id } == false)
    }
    @Test(arguments: [-2 * days, -3600, -200, 200, 2700, 2 * days]) func aClockThatIsSetEndsNoWork(_ by: Double) async throws {
        let a = h.helper(); await a.round(["codex"], [job(.remote, mac.date, busy: true)]); await a.run(300, ["codex"]); mac.needed = true; mac.set(clock: by)
        #expect(await a.e.report().mac); await a.pass(14); await a.run(1200, ["codex"]); #expect(mac.bare == 0); #expect(await a.e.report().reasons.first?.title == "Codex working")
        mac.set(clock: -by); await a.run(590); #expect(mac.bare == 0); mac.needed = false; await a.run(30); #expect(!mac.mac)      // the time after work is ten minutes, whatever the clock says
    }
    @Test(arguments: [-2 * days, -3600, 3600, 2 * days], [false, true]) func anEndTimeStaysThatTimeUnlessTheDateWasWrong(_ by: Double, _ old: Bool) async throws {
        let a = h.helper(); if old { try await a.e.setMode(.timed, until: mac.date + 10800) } else { var s = AwakeStart(); s.until = mac.date + 10800; _ = try await a.e.act(.start(s), by: Hard.owner) }
        await a.pass(600); mac.set(clock: by); mac.needed = true; let left = abs(by) < Self.days ? 10200 - by : 10200; await a.run(left - 1, every: 300); #expect(mac.bare == 0); mac.needed = false; await a.run(20); #expect(!mac.mac)
    }
    @Test func aNightWhenTheClocksChangeIsHeldToItsEnd() async throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!
        for (day, hours) in [(DateComponents(year: 2027, month: 3, day: 27, hour: 21, minute: 50), 9.0), (DateComponents(year: 2027, month: 10, day: 30, hour: 21, minute: 50), 11.0)] {
            let h = try Hard(), mac = h.mac; mac.set(clock: cal.date(from: day)!.timeIntervalSince(mac.date)); let a = h.helper(); a.watch.on.w.calendar = cal
            _ = try await a.e.act(.ruleAdd(name: "Night", when: ["days:Sat@22:00-08:00"], display: nil), by: Hard.owner); #expect(!mac.mac); await a.pass(601); #expect(mac.mac); mac.needed = true; await a.pass(hours * 3600 - 2); #expect(mac.bare == 0); mac.needed = false; await a.pass(2); #expect(!mac.mac)
        }
    }
    @Test func fourteenHoursAsleep() async throws {
        let a = h.helper(); _ = try await a.start { $0.seconds = 3600 }; let stay = try await a.start { $0.indefinite = true }; await a.round(["codex"]); let at = mac.date
        await a.e.asleep(lid: true, asked: false, at: at); mac.sleep(14 * 3600); #expect(!mac.mac); await a.e.awoke(at: mac.date); #expect(mac.mac); let r = await a.e.report(); #expect(Set(r.reasons.map(\.id)) == [stay, "auto"]); #expect(r.slept?.first.map { $0.at == at && $0.until == mac.date } == true)
        _ = try await a.e.act(.end(stay), by: Hard.owner); #expect(mac.mac); await a.run(615); #expect(!mac.mac)      // the agent did not go on after the wake
    }

    // MARK: Sleep that happens anyway
    @Test(arguments: [
        (true, true, false, 80, 0, false, "lid"), (true, true, true, 80, 0, false, "chosen"), (true, true, true, 80, 0, true, "idle"), (true, true, true, 80, 2, false, "heat"), (true, false, true, 80, 0, false, "lid"), (true, true, false, 80, 2, false, "lid"),
        (false, true, false, 15, 0, false, "chosen"), (false, false, false, 15, 0, false, "battery"), (false, false, false, 20, 0, true, "battery"), (false, true, false, 3, 0, true, "idle"), (false, false, false, 21, 0, true, "idle"),
    ] as [(Bool, Bool, Bool, Int, Int, Bool, String)]) func theReasonIsTheRealOne(_ c: (lid: Bool, mains: Bool, display: Bool, percent: Int, heat: Int, asked: Bool, why: String)) async throws {
        let a = h.helper(); a.watch.on.w.lid = .init(closed: false, display: !c.display, disabled: false); await a.round(["codex"])
        a.watch.on.w.power = .init(battery: true, mains: c.mains, charging: false, percent: c.percent); a.watch.on.w.heat = .init(rawValue: c.heat)!; a.watch.on.w.lid = .init(closed: c.lid, display: c.display, disabled: false)      // as it is now, not at the last look
        await a.e.asleep(lid: c.lid, asked: c.asked, at: mac.date); #expect(await a.e.report().slept?.first?.why.rawValue == c.why)
    }
    @Test func aNightOfSleepsAndDarkWakes() async throws {
        let a = h.helper(); await a.round(["codex"])
        for n in 1...3 {
            await a.e.asleep(lid: true, asked: false, at: mac.date); let at = mac.date; await a.e.asleep(lid: true, asked: false, at: mac.date + 1); mac.sleep(3000); mac.forget(); await a.e.awoke(at: mac.date); #expect(mac.mac)      // dark, and the job goes on
            let r = await a.round(["codex"]); #expect(r.slept?.count == n); #expect(r.slept?.first.map { $0.at == at && $0.until == mac.date && $0.held && $0.work.map(\.kind) == [.agent] } == true); await a.run(60, ["codex"])
        }
        #expect(await a.e.report().slept?.allSatisfy { $0.until != nil } == true)
    }
    @Test func aSleepRightAtTheStartOfAHold() async throws {
        let a = h.helper(); mac.needed = true; let id = try await a.start { $0.seconds = 3600 }; await a.e.asleep(lid: false, asked: false, at: mac.date); mac.sleep(600); mac.forget(); await a.e.awoke(at: mac.date); #expect(mac.mac)
        var r = await a.e.report(); #expect(r.slept?.first.map { $0.held && $0.work.isEmpty && $0.why == .chosen } == true); #expect(r.reasons.first?.id == id); await a.pass(2990); #expect(mac.bare == 0); mac.needed = false; await a.pass(11); r = await a.e.report(); #expect(!r.mac)
    }
    @Test func aJobSomebodyWaitsForIsWorkInTheRecord() async throws {
        let a = h.helper(), me = getpid(); a.watch.on.w.jobs = ["t_1": true]; let at = mac.date
        func slept() async -> [AwakeWork]? { await a.e.asleep(lid: false, asked: false, at: mac.date); let w = await a.e.report().slept?.first?.work; await a.pass(1); await a.e.awoke(at: mac.date); return w }
        let copy = try await a.start { $0.condition = "job:t_1" }; #expect(await slept() == [AwakeWork(kind: .command, since: at)]); a.watch.on.w.heat = .critical; #expect(await slept()?.count == 1); a.watch.on.w.heat = .normal      // also when a limit had let go
        _ = try await a.e.act(.pause(copy), by: Hard.owner); #expect(await slept() == []); _ = try await a.e.act(.end(copy), by: Hard.owner)
        let pid = try await a.start { $0.condition = "pid:\(me)" }; #expect(await slept()?.map(\.kind) == [.command]); _ = try await a.e.act(.end(pid), by: Hard.owner)
        _ = try await a.start { $0.seconds = 3600 }; #expect(await slept() == [])      // a timer says nothing about work
    }

    // MARK: What is said
    @Test func aModeThatHoldsNothingNowIsNotCalledDone() async throws {
        let a = h.helper(); a.watch.on.w.power = .init(battery: true, mains: false, charging: false, percent: 15)
        for m in [AwakeMode.on, .auto] { let d = try await a.e.act(.mode(m), by: Hard.owner); #expect(d.partial && d.text.contains("Battery 15%") && d.text.contains("25%")); #expect(d.change != nil); #expect(!mac.mac) }
        a.watch.on.w.power?.mains = true; let d = try await a.e.act(.mode(.on), by: Hard.owner); #expect(d.text == "Always on." && !d.partial); #expect(mac.mac); _ = try await a.e.act(.undo(d.change!), by: Hard.owner); #expect(!mac.mac)
        a.watch.on.w.power?.mains = false; let off = try await a.e.act(.mode(.off), by: Hard.owner); #expect(!off.partial)
    }
    @Test func pullingThePlugIsARiskWhenOnlyMainsCounts() async throws {
        let a = h.helper(); await a.round(["codex"]); #expect(await a.e.report().risks?.contains("unplugged") == false); _ = try await a.e.act(.set("mains_only", true), by: Hard.owner); #expect(await a.e.report().risks?.contains("unplugged") == true)
        a.watch.on.w.power = .init(battery: false, mains: true, charging: nil, percent: nil); #expect(await a.e.report().risks?.contains("unplugged") == false)
    }

    // MARK: The end
    @Test func nothingIsLeft() async throws {
        let a = h.helper(); _ = try await a.e.act(.set("drives", .array(["SSD"])), by: Hard.owner); _ = try await a.e.act(.set("disks", true), by: Hard.owner); _ = try await a.e.act(.set("screen", "on"), by: Hard.owner)
        let id = try await a.start { $0.seconds = 3600 }, rule = try await a.e.act(.ruleAdd(name: "SSD", when: ["drive:D1"], display: nil), by: Hard.owner).id!; _ = try await a.e.act(.mode(.on), by: Hard.owner); await a.round(["codex"], [job(.build, mac.date, busy: true)])
        for k in Assertion.Kind.allCases where k != .system { #expect(mac.has(k)) }; #expect(a.watch.on.alive == ["D1"]); await a.pass(500)
        _ = try await a.e.act(.end(id), by: Hard.owner); _ = try await a.e.act(.ruleRemove(rule), by: Hard.owner); _ = try await a.e.act(.mode(.auto), by: Hard.owner); await a.run(630)
        #expect(mac.claims.isEmpty); #expect(a.watch.on.alive.isEmpty); #expect(mac.waiting == 0); #expect(await a.e.spare.count == 0); #expect(try await h.rows("power_session") == 0); #expect(try await h.rows("power_hold") == 0); #expect(try await AwakeStore(db: h.context.db).automatic(boot: "B1").isEmpty)
    }

    // MARK: Signs of work
    @Test func aLongAnswerIsHeldForAsLongAsItTakes() async throws { let a = h.helper(); await a.round(["claude"]); mac.needed = true; await a.run(6 * 3600, ["claude"], every: 60); #expect(mac.bare == 0); mac.needed = false; await a.run(615); #expect(!mac.mac) }
    /// Five hours of building, then a few quiet minutes. It must not go to sleep in the middle.
    @Test(arguments: [AwakeWork.Kind.command, .remote, .build]) func aLongJobThatFallsQuietForAMomentGoesOn(_ kind: AwakeWork.Kind) async throws {
        let a = h.helper(), since = mac.date; await a.round([], [job(kind, since, busy: true)]); mac.needed = true; await a.run(5 * 3600, [], [job(kind, since, busy: true)], every: 60)
        await a.run(480, [], [job(kind, since)]); #expect(mac.bare == 0); await a.run(60, [], [job(kind, since, busy: true)]); await a.run(540, [], [job(kind, since)]); #expect(mac.bare == 0); mac.needed = false; await a.run(90, [], [job(kind, since)]); #expect(!mac.mac)      // and one that stays quiet lets go
    }
    @Test func aQuietJobAndAnUnansweredQuestionDoNotHoldForEver() async throws {
        let a = h.helper(), since = mac.date; await a.round([], [job(.command, since)]); await a.run(4 * 3600 - 30, [], [job(.command, since)], every: 30); #expect(mac.mac); await a.run(60, [], [job(.command, since)]); #expect(!mac.mac)
        let q = try Hard(), b = q.helper(); func wait() -> [AwakeWork] { [job(.answer, q.mac.date)] }
        await b.round([], wait()); for _ in 0..<119 { await b.pass(30); await b.round([], wait()) }; #expect(q.mac.mac); for _ in 0..<3 { await b.pass(30); await b.round([], wait()) }; #expect(!q.mac.mac)
    }
    @Test func manyShortCommandsOverSSHWithNobodySignedIn() async throws {
        let a = h.helper(); a.watch.on.screenSession = false; await a.round([], [AwakeWork(kind: .remote, since: mac.date, busy: true)]); mac.needed = true
        for n in 0..<240 { await a.pass(15); await a.round([], n % 20 == 0 ? [AwakeWork(kind: .remote, name: "tool\(n)", since: mac.date, busy: n % 40 == 0)] : []) }; #expect(mac.bare == 0)
    }
    @Test func theDrivesFileIsTakenAwayAfterAKill() async throws {
        let a = h.helper(); _ = try await a.e.act(.set("drives", .array(["SSD"])), by: Hard.owner); let id = try await a.start { $0.seconds = 600 }; #expect(a.watch.on.alive == ["D1"]); a.kill()
        let b = h.helper(); await b.round([]); #expect(b.watch.tidied.isEmpty && b.watch.on.alive == ["D1"]); _ = try await b.e.act(.end(id), by: Hard.owner); b.kill(); let c = h.helper(); await c.round([]); await c.round([]); #expect(c.watch.tidied == ["D1"])
        let f = h.folder.appending(path: AwakeDrives.file), d = AwakeDrives(); #expect(AwakeDrives.touch(h.folder.path) == nil); d.tidy([h.folder.path]); #expect(await inTime { while FileManager.default.fileExists(atPath: f.path) { usleep(5000) } })
    }
    @Test func aDriveThatHangsFillsOrComesBackElsewhere() async throws {
        let two = h.folder.appending(path: "two"); try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true); let gate = DispatchSemaphore(value: 0), one = h.folder.path, full = OSAllocated(true)
        let a = AwakeDrives(every: 0.05, slow: 0.05, touch: { p in if p == one { gate.wait() } else if full.value { return "This drive is full, so it can still sleep." }; return AwakeDrives.touch(p) })
        a.keep(["D": one]); #expect(await inTime { while a.state("D")?.state != .unavailable { usleep(5000) } }); a.keep(["D": two.path]); #expect(await inTime { while a.state("D")?.note?.contains("full") != true { usleep(5000) } })
        full.value = false; #expect(await inTime { while a.state("D")?.state != .on { usleep(5000) } }); a.keep([:]); gate.signal(); let left: @Sendable () -> Bool = { [one, two.path].contains { FileManager.default.fileExists(atPath: $0 + "/" + AwakeDrives.file) } }; try await Task.sleep(for: .milliseconds(100)); #expect(await inTime { while left() { usleep(5000) } })
    }
}
private final class OSAllocated: @unchecked Sendable { private let l = NSLock(); private var v: Bool; init(_ v: Bool) { self.v = v }; var value: Bool { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
