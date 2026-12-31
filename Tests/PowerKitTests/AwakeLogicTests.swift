import Foundation
import Testing
import HelperCore
@testable import PowerKit

/// A Mac that is whatever the test says, on a clock that moves only when told.
struct Made {
    var logic = AwakeLogic(), world = AwakeWorld(), kept = AwakeKept(), items: [AwakeLogic.Item] = [], mode = AwakeMode.auto, timer: Date?, now = Date(timeIntervalSince1970: 1_800_000_000), pids: [Int32: Double] = [:], failing: Set<Int32> = [], boot = "B"
    init() { world.power = .init(battery: true, mains: true, charging: false, percent: 80); world.drives = []; world.apps = []; world.net = .init(wifi: true, ethernet: false); world.screens = .init(count: 1, external: false, mirrored: false); world.jobs = [:] }
    mutating func step() -> AwakeLogic.Outcome { let p = pids, failing = failing; let o = logic.step(mode: mode, timer: timer, kept: kept, items: items, world: world, boot: boot, now: now, started: { failing.contains($0) ? .failed : p[$0].map { .running($0) } ?? .gone }); items.removeAll { o.ended.contains($0.id) }; return o }
    mutating func pass(_ s: TimeInterval) { now += s }
    mutating func rule(_ when: String..., name: String = "Studio", display: Bool? = nil) { kept.rules.append(.init(id: "r_\(kept.rules.count + 1)", name: name, when: when, display: display, by: "owner", who: "owner", person: true, at: now)) }
    mutating func session(_ id: String = "s_1", for s: TimeInterval? = nil, while c: String? = nil, display: Bool? = nil, pid: Int32? = nil, started: Double? = nil) { items.append(.init(id: id, isRequest: false, reason: "Export", by: "claude", who: "claude/1", proof: "process", person: false, startedAt: now, until: s.map { now + $0 }, condition: c, display: display, pid: pid, pidStarted: started, boot: "B")) }
}
private func date(_ s: String, _ zone: String) -> Date { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = TimeZone(identifier: zone); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)! }

@Suite struct AwakeLogicTests {
    // MARK: Agents
    @Test func agentsKeepItAwakeAndForTenMinutesAfter() {
        var m = Made(); #expect(m.step().wants.isEmpty)
        m.logic.feed(["codex"], readAt: m.now); let o = m.step(); #expect(o.reasons.map(\.title) == ["Codex working"]); #expect(o.wants.first?.display == false); #expect(o.next == m.now + 600)
        m.pass(599); m.logic.feed([], readAt: m.now); #expect(m.step().wants.count == 1); m.pass(2); m.logic.feed([], readAt: m.now); #expect(m.step().wants.isEmpty)
    }
    @Test func anOldReadingIsNotFreshWork() {
        var m = Made(); let old = m.now; m.logic.feed(["claude"], readAt: old)
        m.pass(1801); m.logic.feed(["claude"], readAt: old); #expect(m.step().wants.isEmpty)      // the reader is stuck and says the same again
        m.rule("agent:claude"); #expect(m.step().rules[0].state == .unknown)
    }
    @Test func twoToolsAreNamed() { var m = Made(); m.logic.feed(["claude", "codex"], readAt: m.now); #expect(m.step().reasons[0].title == "Claude and Codex working") }
    @Test func aClockSetBackDoesNotKeepOldWorkAlive() {
        var m = Made(); m.logic.feed(["codex"], readAt: m.now); m.pass(-3600); m.logic.clockMoved(m.now); #expect(m.step().wants.count == 1); m.pass(601); m.logic.feed([], readAt: m.now); #expect(m.step().wants.isEmpty)
    }
    @Test func pausingTheAutomaticLastsForThisRunOnly() {
        var m = Made(); m.logic.feed(["codex"], readAt: m.now); m.logic.autoPaused = true
        var o = m.step(); #expect(o.wants.isEmpty); #expect(o.reasons[0].state == .paused); #expect(o.reasons[0].can == ["resume"])
        m.pass(601); m.logic.feed([], readAt: m.now); _ = m.step(); m.pass(1); m.logic.feed(["codex"], readAt: m.now); o = m.step(); #expect(o.reasons[0].state == .active)
    }

    // MARK: Conditions. Each one matches, stops, and when it cannot be read is unknown and never holds
    @Test(arguments: ["app:com.apple.TextEdit", "front:com.apple.TextEdit", "drive:D1", "screen:external", "screen:mirror", "screens:2", "net:wifi", "net:ethernet", "net:Studio", "vpn:V1", "power:ac", "power:battery", "power:charging", "above:40"])
    func matchesStopsAndIsNeverGuessed(_ c: String) {
        var yes = Made(), no = Made(), blind = Made()
        yes.world.apps = ["com.apple.TextEdit"]; yes.world.front = "com.apple.TextEdit"; yes.world.frontKnown = true; yes.world.drives = ["D1"]; yes.world.screens = .init(count: 2, external: true, mirrored: true); yes.world.net = .init(wifi: true, ethernet: true); yes.world.wifiName = "Studio"; yes.world.vpns = ["V1": true]
        yes.world.power = .init(battery: true, mains: c != "power:battery", charging: true, percent: 90)
        no.world.frontKnown = true; no.world.net = .init(wifi: false, ethernet: false); no.world.vpns = ["V1": false]; no.world.power = .init(battery: true, mains: c == "power:battery", charging: false, percent: 30)
        blind.world = AwakeWorld(); blind.kept.settings.battery = nil
        yes.rule(c); #expect(yes.step().rules[0].state == .active); #expect(yes.step().wants.map(\.id) == ["r_1"])
        no.rule(c); #expect(no.step().rules[0].state == .waiting); #expect(no.step().wants.isEmpty)
        blind.rule(c); let o = blind.step(); #expect(o.rules[0].state == .unknown); #expect(o.wants.isEmpty); #expect(o.rules[0].when[0].note != nil)
    }
    @Test func everyConditionOfARuleMustMatch() {
        var m = Made(); m.world.drives = ["D1"]; m.rule("drive:D1", "power:battery"); #expect(m.step().rules[0].state == .waiting)
        m.world.power?.mains = false; #expect(m.step().rules[0].state == .active)
        m.world.drives = nil; #expect(m.step().rules[0].state == .unknown); #expect(m.step().wants.isEmpty)
        m.kept.rules[0].when.append("moon:full"); m.world.drives = ["D1"]; #expect(m.step().rules[0].state == .unknown)      // from a newer version
    }
    @Test func overlappingRulesEachCount() {
        var m = Made(); m.world.drives = ["D1"]; m.rule("drive:D1", name: "A"); m.rule("net:wifi", name: "B", display: true)
        var o = m.step(); #expect(o.wants.map(\.id) == ["r_1", "r_2"]); #expect(o.wants.map(\.display) == [false, true])
        m.world.drives = []; o = m.step(); #expect(o.wants.map(\.id) == ["r_2"]); m.world.drives = ["D1"]; #expect(m.step().wants.count == 2)      // it waits again, it does not end
    }
    @Test func aPausedRuleComesBackAfterItStopsMatching() {
        var m = Made(); m.world.drives = ["D1"]; m.rule("drive:D1"); m.logic.rulesOff = ["r_1"]
        #expect(m.step().rules[0].state == .paused); m.world.drives = nil; #expect(m.step().rules[0].state == .paused)      // unknown is not the end of it
        m.world.drives = []; _ = m.step(); m.world.drives = ["D1"]; #expect(m.step().rules[0].state == .active)
        m.kept.rulesPaused = true; #expect(m.step().wants.isEmpty)
    }

    // MARK: Sessions
    @Test func sessionsEndOnTimeAndCountDown() {
        var m = Made(); m.session(for: 60); let o = m.step(); #expect(o.next == m.now + 60); #expect(o.wants[0].until == m.now + 60); #expect(AwakeLogic.word(o.reasons, mode: .auto, limited: false, others: []).2 == m.now + 60)
        m.pass(60); #expect(m.step().ended == ["s_1"])
    }
    @Test func untilStoppedLastsButNotPastARestart() { var m = Made(); m.session(); m.pass(30 * 86400); #expect(m.step().wants.count == 1); m.boot = "C"; #expect(m.step().ended == ["s_1"]) }
    @Test func aReusedNumberEndsIt() {
        var m = Made(); m.pids = [9: 100]; m.session(while: "pid:9", pid: 9, started: 100); #expect(m.step().wants.count == 1)
        m.pids = [9: 200]; #expect(m.step().ended == ["s_1"]); m.session(for: 60, pid: 9, started: 200); #expect(m.step().wants.count == 1); m.pids = [:]; #expect(m.step().ended == ["s_1"])
    }
    @Test func theTimersEndIsWaitedFor() { var m = Made(); m.mode = .timed; m.timer = m.now + 90; let o = m.step(); #expect(o.reasons.map(\.id) == ["timer"]); #expect(o.next == m.now + 90) }
    @Test func aFailedCheckIsNotAnExit() {
        var m = Made(); m.pids = [9: 100]; m.session(for: 600, pid: 9, started: 100); #expect(m.step().wants.count == 1)
        m.failing = [9]; var o = m.step(); #expect(o.ended.isEmpty && o.wants.count == 1 && o.unchecked); m.failing = []; o = m.step(); #expect(o.wants.count == 1 && !o.unchecked)
        m.failing = [9]; m.pass(600); #expect(m.step().ended == ["s_1"])      // its time limit still counts
        m.session("s_2", for: 600, pid: 9, started: 100); m.failing = []; m.pids = [:]; #expect(m.step().ended == ["s_2"])
    }
    @Test func whatAnAgentAskedForEndsWithItUnlessItNamedAJob() {
        var m = Made(); m.pids = [9: 100, 7: 50]; m.session("s_a", for: 600); m.session("s_b", for: 600, pid: 9, started: 100); for i in m.items.indices { m.items[i].agentPid = 7; m.items[i].agentStarted = 50 }
        #expect(m.step().wants.count == 2); m.pids[7] = 51; #expect(m.step().ended == ["s_a"]); #expect(m.step().wants.map(\.id) == ["s_b"]); m.pids = [:]; #expect(m.step().ended == ["s_b"])
    }
    @Test func aCopyIsFollowedToItsEnd() {
        var m = Made(); m.world.jobs = ["t_1": true]; m.session(while: "job:t_1"); #expect(m.step().wants.count == 1)
        m.world.jobs = nil; var o = m.step(); #expect(o.ended.isEmpty); #expect(o.wants.isEmpty); #expect(o.reasons[0].state == .waiting)      // looking for it after a restart
        m.world.jobs = ["t_1": false]; o = m.step(); #expect(o.ended == ["s_1"])
    }
    @Test func displayFollowsTheSettingUnlessSaid() {
        var m = Made(); m.session(for: 60); m.session("s_2", for: 60, display: false); #expect(m.step().wants.map(\.display) == [false, false])
        m.kept.settings.display = true; #expect(m.step().wants.map(\.display) == [true, false])
    }

    // MARK: Limits
    @Test func lowBatteryStopsEverythingUntilWellAboveTheLimit() {
        var m = Made(); m.mode = .on; m.session(for: 7200); m.world.power = .init(battery: true, mains: false, charging: false, percent: 21); #expect(m.step().wants.count == 2)
        m.world.power?.percent = 20; var o = m.step(); #expect(o.wants.isEmpty); #expect(o.pause?.word == "Battery 20%"); #expect(o.reasons.allSatisfy { $0.state == .limited }); #expect(o.ended.isEmpty)
        m.world.power?.percent = 24; #expect(m.step().wants.isEmpty); m.world.power?.percent = 25; #expect(m.step().wants.count == 2)
        m.world.power?.percent = 5; #expect(m.step().wants.isEmpty); m.world.power?.mains = true; o = m.step(); #expect(o.wants.count == 2); #expect(o.pause == nil)
        m.kept.settings.battery = nil; m.world.power = .init(battery: true, mains: false, charging: false, percent: 2); #expect(m.step().wants.count == 2)
    }
    @Test func anUnknownBatteryIsNotSafe() {
        var m = Made(); m.mode = .on; m.world.power = .init(battery: true, mains: false, charging: nil, percent: nil); #expect(m.step().pause?.why == "battery_unknown")
        m.world.power = nil; #expect(m.step().wants.isEmpty); m.world.power = .init(battery: false, mains: true, charging: false, percent: nil); #expect(m.step().wants.count == 1)      // a Mac mini has none
    }
    @Test func anUnknownBatteryClearsLikeALowOne() {
        var m = Made(); m.mode = .on; m.world.power = .init(battery: true, mains: false, charging: nil, percent: nil); #expect(m.step().wants.isEmpty)
        for p in [21, 24] { m.world.power?.percent = p; #expect(m.step().wants.isEmpty) }; m.world.power?.percent = 25; #expect(m.step().wants.count == 1)
    }
    @Test func aChangedClockGivesNoExtraTime() {
        var m = Made(); let t = m.now; m.session(for: 60); m.items[0].runsOut = 1060; m.session("s_2", for: 14400); m.items[1].capped = 1000 + 14400
        func at(_ up: Double, _ now: Date) -> [String] { m.logic.step(mode: .auto, timer: nil, kept: m.kept, items: m.items, world: m.world, boot: "B", now: now, up: up, started: { _ in .gone }).ended }
        #expect(at(1000, t).isEmpty); #expect(at(1059, t - 3600).isEmpty); #expect(at(1061, t - 3600) == ["s_1"]); #expect(at(15399, t - 7200) == ["s_1"]); #expect(at(15401, t - 7200) == ["s_1", "s_2"])
    }
    @Test func heatNeedsTwoCoolerMinutes() {
        var m = Made(); m.mode = .on; m.world.heat = .serious; #expect(m.step().pause?.why == "heat"); m.pass(600); #expect(m.step().wants.isEmpty)
        m.world.heat = .warm; #expect(m.step().next == m.now + 120); m.pass(119); #expect(m.step().wants.isEmpty); m.world.heat = .critical; _ = m.step(); m.world.heat = .normal; _ = m.step(); m.pass(119); #expect(m.step().wants.isEmpty)
        m.pass(1); #expect(m.step().wants.count == 1)
    }
    @Test func lowPowerModeOnlyWhenChosen() { var m = Made(); m.mode = .on; m.world.lowPower = true; #expect(m.step().wants.count == 1); m.kept.settings.lowPower = true; #expect(m.step().pause?.word == "Low Power Mode"); m.world.lowPower = false; #expect(m.step().wants.count == 1) }
    @Test func offHoldsNothingAndKeepsTheRequests() { var m = Made(); m.mode = .off; m.session(for: 60); m.rule("net:wifi"); let o = m.step(); #expect(o.wants.isEmpty); #expect(o.reasons.map(\.state) == [.off, .off]); #expect(o.ended.isEmpty) }

    // MARK: The line under Keep awake
    @Test func theWord() {
        func w(_ r: [AwakeReason], _ m: AwakeMode = .auto, others: [AwakeOther]? = []) -> String { let x = AwakeLogic.word(r, mode: m, limited: false, others: others); return x.0.rawValue + " " + x.1 }
        func r(_ id: String, _ t: String, _ s: AwakeReason.State = .active, quoted: Bool = false) -> AwakeReason { .init(id: id, kind: "x", title: t, quoted: quoted, by: "owner", proof: "owner", display: false, state: s) }
        let amph = AwakeOther(name: "Amphetamine", pid: 9, display: true)
        #expect(w([]) == "idle Automatic"); #expect(w([], others: [amph]) == "other Other app"); #expect(w([], others: nil) == "unknown Unknown"); #expect(w([r("a", "Codex working")], .off) == "off Off")
        #expect(w([r("a", "Codex working")]) == "active Codex working"); #expect(w([r("r", "Studio", quoted: true)]) == "active “Studio”"); #expect(w([r("a", "x"), r("b", "y"), r("c", "z", .paused)]) == "active 2 reasons")
        #expect(w([r("a", "x", .limited)]) == "paused Paused"); #expect(w([r("a", "x", .waiting)]) == "unknown Unknown"); #expect(w([r("a", "x"), r("b", "y", .unconfirmed)]) == "unknown Unknown")
    }

    // MARK: Schedules
    @Test func schedulePastMidnight() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!; let s = try AwakeSchedule("Fri@22:00-08:00")
        func on(_ t: String) -> Bool { s.state(at: date(t, "Europe/London"), cal).on }
        #expect(!on("2027-01-08 21:59")); #expect(on("2027-01-08 22:00")); #expect(on("2027-01-09 07:59")); #expect(!on("2027-01-09 08:00")); #expect(!on("2027-01-07 23:00")); #expect(!on("2027-01-09 23:00"))
        #expect(s.state(at: date("2027-01-09 08:00", "Europe/London"), cal).next == date("2027-01-15 22:00", "Europe/London")); #expect(s.state(at: date("2027-01-08 23:00", "Europe/London"), cal).next == date("2027-01-09 08:00", "Europe/London"))
    }
    @Test func scheduleWhenTheClocksChange() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!
        // 28 March 2027: 01:00 becomes 02:00, so 01:30 does not exist and the next real minute is 02:00 summer time.
        let spring = try AwakeSchedule("Sun@01:30-05:00"), gap = date("2027-03-28 00:59", "Europe/London")
        #expect(!spring.state(at: gap, cal).on); #expect(spring.state(at: gap, cal).next == gap + 60); #expect(spring.state(at: gap + 60, cal).on)
        // 31 October 2027: 01:30 comes twice. The first one counts.
        let first = date("2027-10-31 00:59", "Europe/London") + 31 * 60, autumn = try AwakeSchedule("Sun@01:30-05:00")
        #expect(!autumn.state(at: first - 60, cal).on); #expect(autumn.state(at: first, cal).on); #expect(autumn.state(at: first + 3600, cal).on)
    }
    @Test func scheduleWords() throws {
        #expect(try AwakeSchedule("weekdays@9:00-17:30").text == "Mon,Tue,Wed,Thu,Fri@09:00-17:30"); #expect(try AwakeSchedule("Sat-Mon@00:00-24:00").text == "Mon,Sat,Sun@00:00-24:00"); #expect(try AwakeSchedule("all@22:00-08:00").title == "Every day 22:00–08:00")
        for bad in ["", "Mon", "Mon@22:00", "Moo@22:00-23:00", "Mon@25:00-08:00", "Mon@08:00-08:00", "@22:00-08:00", "Mon@22:60-23:00"] { #expect(throws: Failure.self) { _ = try AwakeSchedule(bad) } }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!; #expect(try AwakeSchedule("Sat@00:00-24:00").state(at: date("2027-01-09 23:59", "UTC"), cal).on); #expect(try !AwakeSchedule("Sat@00:00-24:00").state(at: date("2027-01-10 00:00", "UTC"), cal).on)
    }
    @Test func conditionsReadBackTheSame() throws {
        for c in ["agent:codex", "app:com.apple.TextEdit", "front:com.apple.TextEdit", "pid:123", "job:t_1", "drive:net:unas/share", "screen:external", "screen:mirror", "screens:2", "net:wifi", "net:ethernet", "net:Studio 5G", "vpn:AB-1", "power:ac", "power:battery", "power:charging", "above:40", "days:Mon,Fri@22:00-08:00"] { #expect(try AwakeCondition(c).id == c) }
        // agent: takes only the agents MacKit sees running. A rule on one it cannot see, such as Gemini CLI, would never hold, so it is refused.
        for p in Provider.allCases { if Provider.first.contains(p) { #expect(try AwakeCondition("agent:" + p.rawValue).id == "agent:" + p.rawValue) } else { #expect(throws: Failure.self) { _ = try AwakeCondition("agent:" + p.rawValue) } } }
        for bad in ["", "drive", "drive:", "agent:nobody", "pid:1", "pid:x", "screens:0", "power:solar", "above:0", "above:100", "moon:full"] { #expect(throws: Failure.self) { _ = try AwakeCondition(bad) } }
    }
    @Test func shortcutsNeedAModifier() throws {
        #expect(try AwakeShortcut("Option+Control+K").text == "ctrl+opt+k"); #expect(try AwakeShortcut("cmd+shift+f5").text == "shift+cmd+f5"); for bad in ["k", "shift+k", "ctrl+", "ctrl+ctrl+k", "hyper+k", "ctrl+f99"] { #expect(throws: Failure.self) { _ = try AwakeShortcut(bad) } }
    }
    @Test func settingsFromAnOlderFile() throws {
        let k = try Wire.decoder().decode(AwakeKept.self, from: Data(#"{"settings":{"display":true},"rules":[],"rulesPaused":false}"#.utf8)); #expect(k.settings.battery == 20); #expect(k.settings.display)
        var n = k; n.settings.battery = nil; #expect(try Wire.decoder().decode(AwakeKept.self, from: Wire.encoder().encode(n)).settings.battery == nil)      // "no limit" is a choice and stays one
    }
}
