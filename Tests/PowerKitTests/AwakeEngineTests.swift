import Foundation
import IOKit.pwr_mgt
import Testing
import HelperCore
@testable import PowerKit

final class FakeWatch: AwakeWatching, @unchecked Sendable {
    private let lock = NSLock(); private var _w = AwakeWorld(), tell: (@Sendable () -> Void)?, files: [String: String] = [:], _asked = 0, _alive: [String] = [], _read: (@Sendable () -> Void)?
    /// Runs at every look, so something can change exactly while a request is being saved.
    var onRead: (@Sendable () -> Void)? { get { lock.withLock { _read } } set { lock.withLock { _read = newValue } } }
    init() { _w.power = .init(battery: true, mains: true, charging: false, percent: 90); _w.drives = ["D1"]; _w.apps = []; _w.net = .init(wifi: true, ethernet: false); _w.jobs = [:]; _w.titles = ["drive:D1": "SSD"] }
    var w: AwakeWorld { get { lock.withLock { _w } } set { lock.withLock { _w = newValue } } }
    private var session = true, actions: [String] = []
    func sleepReading() -> (power: AwakeWorld.Power?, heat: AwakeWorld.Heat) { lock.withLock { (_w.power, _w.heat) } }
    func screenOffAfter() -> Double? { 600 }
    var screenSession: Bool { get { lock.withLock { session } } set { lock.withLock { session = newValue } } }
    var screenActions: [String] { lock.withLock { actions } }
    func saver() throws { lock.withLock { actions.append("saver") } }
    func lockScreen() throws { lock.withLock { actions.append("lock") } }
    var asked: Int { lock.withLock { _asked } }; var remembered: [String: String] { lock.withLock { files } }
    func change(_ f: (inout AwakeWorld) -> Void) { lock.withLock { f(&_w) }; lock.withLock { tell }?() }
    func start(_ c: @escaping @Sendable () -> Void) { lock.withLock { tell = c } }
    func world(using: Set<AwakeCondition>) -> AwakeWorld { onRead?(); return w }
    private var _moved = 0, _made = 0
    /// How often the whole list was made.
    var made: Int { lock.withLock { _made } }; var moved: Int { get { lock.withLock { _moved } } set { lock.withLock { _moved = newValue } } }
    func again(_ list: [AwakeChoice]) -> [AwakeChoice] { list }
    func choices() -> [AwakeChoice] { lock.withLock { _made += 1 }; return [AwakeChoice(id: "drive:D1", kind: "drive", title: "SSD", now: .yes), AwakeChoice(id: "app:com.apple.TextEdit", kind: "app", title: "TextEdit open", now: .no), AwakeChoice(id: "audio:AB-CD:output", kind: "audio", title: "Sound through AirPods", now: .no), AwakeChoice(id: "usb:05ac-8262", kind: "usb", title: "Dock", now: .yes), AwakeChoice(id: "vpn:V1", kind: "vpn", title: "Work", now: .no), AwakeChoice(id: "vpn:V2", kind: "vpn", title: "work", now: .no)] }
    func processes(named q: String) -> [AwakeChoice] { [] }; func transfers(in folder: URL) async -> [AwakeChoice] { [] }; func feed(_ f: AwakeFeed) {}; func askForLocation() { lock.withLock { _asked += 1 } }; func askForBluetooth() { lock.withLock { _asked += 100 } }
    var alive: [String] { lock.withLock { _alive } }; func keep(drives d: [String]) { lock.withLock { _alive = d } }; func drive(_ id: String) -> AwakeDrive { AwakeDrive(id: id, title: "SSD", state: alive.contains(id) ? .on : .waiting) }
    func file(ofJob id: String) -> String? { id == "t_1" ? "/x/big.mov" : nil }; func remember(job id: String, file: String) { lock.withLock { files[id] = file } }
}
/// The names and kinds this test program really holds with macOS.
func really(_ type: String) -> [String] {
    var raw: Unmanaged<CFDictionary>?; guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
    return (all[NSNumber(value: getpid())] ?? []).filter { ($0[kIOPMAssertionLevelKey] as? Int ?? 0) > 0 && $0[kIOPMAssertionTypeKey] as? String == type }.compactMap { $0[kIOPMAssertionNameKey] as? String }
}

@Suite(.serialized) struct AwakeEngineTests {
    let context: HelperContext, watch = FakeWatch(), e: PowerEngine, tag = "a" + UUID().uuidString.prefix(6)
    let owner = AwakeWho(key: "owner", by: "owner", proof: "owner", person: true, manage: true), codex = AwakeWho(key: "codex/1", by: "codex", proof: "process", person: false, manage: false)
    let claude = AwakeWho(key: "claude/2", by: "claude", proof: "process", person: false, manage: false), boss = AwakeWho(key: "claude/9", by: "claude", proof: "process", person: false, manage: true)
    init() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "awake-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path)); e = PowerEngine(context, watch: watch, label: String(tag))
    }
    var mac: Bool { really(kIOPMAssertPreventUserIdleSystemSleep).contains { $0.contains(tag) } }
    var screen: Bool { really(kIOPMAssertPreventUserIdleDisplaySleep).contains { $0.contains(tag) } }
    func start(_ f: (inout AwakeStart) -> Void) -> AwakeAct { var s = AwakeStart(); s.reason = String(tag); f(&s); return .start(s) }
    func code(_ f: () async throws -> Void) async -> ErrorCode? { do { try await f(); return nil } catch { return (error as? Failure)?.code } }
    func until(_ s: Double = 3, _ f: () async -> Bool) async -> Bool { let end = Date() + s; while Date() < end { if await f() { return true }; try? await Task.sleep(for: .milliseconds(30)) }; return await f() }

    @Test func theMacAndTheDisplayAreHeldSeparately() async throws {
        let a = try await e.act(start { $0.seconds = 600 }, by: owner); #expect(mac); #expect(!screen); #expect(a.text.hasPrefix("Active until ")); #expect(!a.partial)
        var s = AwakeStart(); s.display = .on; _ = try await e.act(.edit(a.id!, s), by: owner); #expect(mac); #expect(screen)
        let r = await e.report(); #expect(r.mac && r.display); #expect(r.state == .active); #expect(r.until != nil)
        s.display = .off; _ = try await e.act(.edit(a.id!, s), by: owner); #expect(!screen); #expect(mac)
        _ = try await e.act(.end(a.id!), by: owner); #expect(!mac); #expect(await code { _ = try await e.act(.end(a.id!), by: owner) } == .notFound)
    }
    @Test func extendAndEditKeepTheSameSession() async throws {
        let id = try await e.act(start { $0.seconds = 600 }, by: owner).id!, was = await e.report().reasons[0].until!
        _ = try await e.act(.extend(id, seconds: 900), by: owner); #expect(abs(await e.report().reasons[0].until!.timeIntervalSince(was) - 900) < 2)
        var s = AwakeStart(); s.indefinite = true; _ = try await e.act(.edit(id, s), by: owner); let r = await e.report().reasons; #expect(r.count == 1); #expect(r[0].until == nil); #expect(!r[0].can.contains("extend")); #expect(mac)
        #expect(await code { _ = try await e.act(.extend(id, seconds: 900), by: owner) } == .usage)
    }
    /// All that one caller started by hand, and nothing that somebody else holds.
    @Test func endingAllOfMyOwn() async throws {
        _ = try await e.act(start { $0.seconds = 600 }, by: owner); _ = try await e.act(start { $0.seconds = 900; $0.reason = "b" }, by: owner); let far = try await e.act(start { $0.seconds = 600 }, by: codex).id!
        #expect(await e.report().ownSessions.count == 2); _ = try await e.act(.end("sessions"), by: claude); #expect(await e.report().reasons.count == 3)
        _ = try await e.act(.end("sessions"), by: owner); #expect(await e.report().reasons.map(\.id) == [far]); #expect(mac); _ = try await e.act(.end("sessions"), by: codex); #expect(!mac); #expect(try await e.act(.end("sessions"), by: owner).text.hasPrefix("Nothing was running."))
    }
    @Test func agentsHaveLimits() async throws {
        #expect(await code { _ = try await e.act(start { $0.indefinite = true }, by: codex) } == .limit); #expect(await code { _ = try await e.act(start { $0.seconds = 5 * 3600 }, by: boss) } == .limit); #expect(await code { _ = try await e.act(start { _ in }, by: codex) } == .usage)
        #expect(!mac); let id = try await e.act(start { $0.seconds = 3 * 3600 }, by: codex).id!; #expect(await code { _ = try await e.act(.extend(id, seconds: 2 * 3600), by: codex) } == .limit)
        #expect(await code { _ = try await e.act(.end(id), by: claude) } == .notYours); #expect(mac); _ = try await e.act(.end(id), by: boss); #expect(!mac)      // the level that manages the Mac may end somebody else's
        let one = try await e.act(start { $0.seconds = 60 }, by: codex).id, two = try await e.act(start { $0.seconds = 90 }, by: codex).id; #expect(one == two)      // same run, same reason: renewed
        let w = try await e.act(start { $0.condition = "drive:D1"; $0.reason = "w" }, by: codex).id; #expect(await e.report().reasons.first { $0.id == w }?.until != nil)      // never without an end
        #expect(await code { _ = try await e.act(.mode(.off), by: codex) } == nil)      // the server's table refuses this one; see AwakeTests in HelperServerTests
    }
    @Test func aSessionFollowsItsConditionAtOnce() async throws {
        #expect(await code { _ = try await e.act(start { $0.condition = "net:ethernet" }, by: owner) } == .notMet); watch.w.screens = nil; #expect(await code { _ = try await e.act(start { $0.condition = "screen:external" }, by: owner) } == .notMet)
        _ = try await e.act(start { $0.condition = "drive:SSD" }, by: owner); #expect(await e.report().reasons[0].while?.id == "drive:D1"); #expect(mac)      // a name does as well as an id
        watch.change { $0.drives = nil }; #expect(await until { !mac }); #expect(await e.report().reasons[0].state == .waiting)
        watch.change { $0.drives = ["D1"] }; #expect(await until { mac }); watch.change { $0.drives = [] }; #expect(await until { !mac }); #expect(await e.report().reasons.isEmpty)
    }
    @Test func endsWhenTheCommandDoes() async throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; try p.run()
        _ = try await e.act(start { $0.condition = "pid:\(p.processIdentifier)" }, by: owner); #expect(mac); p.terminate(); #expect(await until { !mac })      // no round was needed
    }
    @Test func soundAndUSBByName() async throws {
        let a = try await e.act(.ruleAdd(name: "Head", when: ["audio:airpods"], display: nil), by: owner), b = try await e.act(.ruleAdd(name: "Dock", when: ["usb:dock"], display: nil), by: owner); #expect(await e.report().rules.map { $0.when[0].id } == ["audio:AB-CD:output", "usb:05ac-8262"]); #expect(a.id != b.id)
        #expect(await code { _ = try await e.act(.ruleAdd(name: "x", when: ["audio:Nothing"], display: nil), by: owner) } == .notFound); #expect(await code { _ = try await e.act(.ruleAdd(name: "x", when: ["usb:nothing"], display: nil), by: owner) } == .notFound)
        _ = try await e.act(.ruleAdd(name: "Away", when: ["usb:1234-5678"], display: nil), by: owner)       // by number it can be away
    }
    @Test func bluetoothIsAskedForOnlyWhenChosen() async throws {
        _ = try await e.act(.ruleAdd(name: "Dock", when: ["usb:dock"], display: nil), by: owner); _ = await e.report(); #expect(watch.asked == 0)
        #expect(await code { _ = try await e.act(.ruleAdd(name: "Phones", when: ["bt:"], display: nil), by: owner) } == .notMet); #expect(watch.asked == 100); _ = try await e.act(.ruleAdd(name: "Phones", when: ["bt:AA:BB:CC:DD:EE:FF"], display: nil), by: owner); #expect(watch.asked == 200)
        #expect(await e.report().rules.last?.when[0].id == "bt:aa-bb-cc-dd-ee-ff"); #expect(await e.report().rules.last?.state == .unknown)
        #expect(await code { _ = try await e.act(.ruleAdd(name: "Net", when: ["net:"], display: nil), by: owner) } == .notMet); #expect(watch.asked == 201)
    }
    @Test func drivesStayAwakeOnlyWhileWeHoldTheMac() async throws {
        #expect(await e.report().drives == nil); let d = try await e.act(.set("drives", .array(["SSD"])), by: owner); #expect(await e.report().settings.drives == ["D1"]); #expect(watch.alive.isEmpty); #expect(await e.report().drives?.first?.state == .waiting)
        let id = try await e.act(start { $0.seconds = 600 }, by: owner).id!; #expect(watch.alive == ["D1"]); #expect(await e.report().drives?.first?.state == .on); _ = try await e.act(.end(id), by: owner); #expect(watch.alive.isEmpty)
        #expect(await code { _ = try await e.act(.set("drives", .array(["Nope"])), by: owner) } == .notFound); #expect(await code { _ = try await e.act(.set("drives", .array(["SSD"])), by: codex) } == .ownerOnly)
        _ = try await e.act(.undo(d.change), by: owner); #expect(await e.report().settings.drives.isEmpty); #expect(await e.report().drives == nil)
    }
    @Test func aListThatCannotBeReadIsNotAnEmptyOne() async throws {
        try await context.db.run("CREATE VIEW power_hold AS SELECT 1 AS id"); let r = await e.report(); #expect(r.listRead == false && r.problem != nil); #expect(r.state == .unknown || r.state == .other)
        try await context.db.run("DROP VIEW power_hold"); #expect(await e.report().listRead == nil)
    }
    @Test func endsWhenTheAgentThatAskedIsGone() async throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; try p.run(); var c = codex; c.pid = p.processIdentifier
        _ = try await e.act(start { $0.seconds = 600 }, by: c); _ = try await e.hold(id: "h_1", reason: String(tag), by: "codex", who: "codex/1", proof: "process", pid: nil, until: .now + 600, agent: p.processIdentifier); #expect(mac)
        let again = PowerEngine(context, watch: FakeWatch()); #expect(await again.report().reasons.count == 2)      // the restarted helper still knows whose they are
        p.terminate(); #expect(await until { !mac }); #expect(await e.report().reasons.isEmpty); #expect(await again.report().reasons.isEmpty)
    }
    @Test func renewingWithoutTheJobKeepsTheJob() async throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; try p.run()
        for n in [p.processIdentifier, nil] { _ = try await e.hold(id: "h_1", reason: String(tag), by: "codex", who: "codex/1", proof: "process", pid: n, until: .now + 600) }; #expect(await e.status().holds.first?.pid == p.processIdentifier); p.terminate(); #expect(await until { !mac })
    }
    @Test func aRenewalAndAReleaseDoNotMix() async throws {
        for _ in 0..<30 {
            _ = try await e.hold(id: "h_1", reason: String(tag), by: "codex", who: "codex/1", proof: "process", pid: nil, until: .now + 100)
            async let renew = try? e.hold(id: "h_1", reason: String(tag), by: "codex", who: "codex/1", proof: "process", pid: nil, until: .now + 200); async let gone = try? e.release("h_1"); async let off: Void? = try? e.setMode(.auto, until: nil); _ = await (renew, gone, off)
            let shown = await e.status().holds.map(\.id), saved = try await context.db.run("SELECT id FROM power_hold").compactMap { $0["id"]?.string }; #expect(shown == saved); #expect(mac == !shown.isEmpty); _ = try? await e.release("h_1")
        }
        #expect(!mac); #expect(try await context.db.run("SELECT id FROM power_hold").isEmpty)
    }
    @Test func aChoiceMadeAsTheTimerEndsIsKept() async throws {
        for _ in 0..<10 { try await e.setMode(.timed, until: .now + 0.02); try await Task.sleep(for: .milliseconds(18)); async let a: Void = e.setMode(.off, until: nil), b = e.status(); _ = try await a; _ = await b; #expect(await context.config.value.awakeMode == .off); #expect(await e.status().mode == .off) }
    }
    @Test func aLongerTimeIsHeldToItsNewEnd() async throws {
        let id = try await e.act(start { $0.seconds = 2 }, by: owner).id!; var s = AwakeStart(); s.seconds = 4.5; _ = try await e.act(.edit(id, s), by: owner); let began = Date()
        while Date().timeIntervalSince(began) < 4 { #expect(mac); try await Task.sleep(for: .milliseconds(250)) }; #expect(await until(2) { !mac })
    }
    @Test func endsByItselfOnTime() async throws { _ = try await e.act(start { $0.seconds = 1.3 }, by: owner); #expect(mac); #expect(await until { await e.items.isEmpty }); #expect(!mac) }
    @Test func limitsLetGoAtOnceAndComeBack() async throws {
        _ = try await e.act(start { $0.seconds = 600 }, by: owner); watch.change { $0.heat = .serious }; #expect(await until { !mac })
        var r = await e.report(); #expect(r.state == .paused); #expect(r.word == "Paused"); #expect(r.pause?.word == "Mac too hot"); #expect(r.interruption?.why == "heat"); let first = r.interruption?.id
        #expect(await e.report().interruption?.id == first); watch.change { $0.heat = .normal; $0.power = .init(battery: true, mains: false, charging: false, percent: 12) }; try await Task.sleep(for: .milliseconds(200)); #expect(!mac)
        _ = try await e.act(.set("battery", .null), by: owner); r = await e.report(); #expect(r.pause?.why == "heat")      // still cooling
        let late = try await e.act(start { $0.seconds = 60; $0.reason = "late" }, by: owner); #expect(late.partial); #expect(late.text.hasPrefix("Paused · Mac too hot"))
    }
    @Test func offSavesTheRequest() async throws {
        _ = try await e.act(.mode(.off), by: owner); let a = try await e.act(start { $0.seconds = 600 }, by: codex); #expect(a.partial); #expect(a.text.hasPrefix("Off · Request saved")); #expect(!mac); _ = try await e.act(.mode(.auto), by: owner); #expect(mac)
    }
    @Test func rulesAndUndo() async throws {
        let r = try await e.act(.ruleAdd(name: String(tag), when: ["drive:ssd", "net:wifi"], display: nil), by: codex); #expect(mac); #expect(r.text == "Rule added. It is keeping this Mac awake now."); #expect(await e.report().rules[0].when.map(\.id) == ["drive:D1", "net:wifi"])
        #expect(await code { _ = try await e.act(.undo(r.change), by: claude) } == .ownerOnly); #expect(await code { _ = try await e.act(.ruleRemove(r.id!), by: claude) } == .notYours)
        _ = try await e.act(.undo(nil), by: codex); #expect(!mac); #expect(await e.report().rules.isEmpty); #expect(await code { _ = try await e.act(.undo(r.change), by: codex) } == .usage)
        let mine = try await e.act(.ruleAdd(name: "Mine", when: ["net:ethernet"], display: true), by: owner); #expect(mine.text == "Rule added. Waiting for “Ethernet”."); #expect(await code { _ = try await e.act(.undo(mine.change), by: boss) } == .ownerOnly)
        let gone = try await e.act(.ruleRemove(mine.id!), by: owner); _ = try await e.act(.undo(gone.change), by: owner); let back = await e.report().rules; #expect(back.map(\.name) == ["Mine"]); #expect(back[0].display == true)
        _ = try await e.act(.ruleEdit(mine.id!, name: "Renamed", when: nil, display: .asSet), by: owner); #expect(await e.report().rules[0].display == nil)
        #expect(await code { _ = try await e.act(.undo(mine.change), by: owner) } == .failed); #expect(await e.report().rules[0].name == "Renamed")      // it changed later, so nothing is lost
    }
    @Test func rulesThatCannotBe() async {
        for (when, c) in [(["pid:99"], ErrorCode.usage), (["job:t_1"], .usage), ([], .usage), (["vpn:work"], .ambiguous), (["vpn:home"], .notFound), (["app:nothing"], .notFound)] { #expect(await code { _ = try await e.act(.ruleAdd(name: "x", when: when, display: nil), by: owner) } == c) }
        #expect(await e.report().rules.isEmpty); #expect(watch.asked == 0)
    }
    @Test func locationIsAskedForOnlyWhenANetworkIsNamed() async throws {
        _ = try await e.act(.ruleAdd(name: "Wi-Fi", when: ["net:wifi"], display: nil), by: owner); #expect(watch.asked == 0)
        let r = try await e.act(.ruleAdd(name: "Studio", when: ["net:Studio 5G"], display: nil), by: owner); #expect(watch.asked == 1); #expect(r.text.contains("Allow Location")); #expect(await e.report().rules[1].state == .unknown)
    }
    @Test func settingsAreCheckedAndUndone() async throws {
        let d = try await e.act(.set("duration", 5400), by: owner); #expect(d.text.contains("1 h 30 min")); let b = try await e.act(.set("battery", 30), by: owner); #expect(await e.report().settings.battery == 30)
        for (n, v) in [("battery", 2), ("battery", 96), ("duration", 5), ("colour", 1)] as [(String, JSONValue)] { #expect(await code { _ = try await e.act(.set(n, v), by: owner) } == .usage) }
        #expect(await code { _ = try await e.act(.set("display", true), by: codex) } == .ownerOnly)
        _ = try await e.act(.undo(b.change), by: owner); let s = await e.report().settings; #expect(s.battery == 20); #expect(s.duration == 5400)
        _ = try await e.act(.shortcut("timer", "ctrl+opt+k"), by: owner); #expect(await code { _ = try await e.act(.shortcut("rules", "alt+ctrl+K"), by: owner) } == .usage)
    }
    @Test func oneClickStartsAndEndsOnlyItself() async throws {
        let other = try await e.act(start { $0.seconds = 600 }, by: codex).id!; _ = try await e.act(.toggle("timer"), by: owner); var r = await e.report(); #expect(r.preset != nil); #expect(r.word == "2 reasons")
        _ = try await e.act(.toggle("display"), by: owner); r = await e.report(); #expect(r.display); let t = try await e.act(.toggle("timer"), by: owner); #expect(t.text == "Ended · 1 reason remains."); #expect(await e.report().reasons.map(\.id) == [other])
    }
    @Test func theOldTimedModeIsATimer() async throws {
        try await e.setMode(.timed, until: .now + 3600); let r = await e.report(); #expect(r.mode == .auto); #expect(r.reasons.map(\.id) == ["timer"]); _ = try await e.act(.extend("timer", seconds: 900), by: owner)
        #expect(await context.config.value.awakeUntil!.timeIntervalSinceNow > 4400); _ = try await e.act(.end("timer"), by: owner); #expect(await e.status().mode == .auto); #expect(await e.report().reasons.isEmpty)
    }
    @Test func aRestartedHelperTakesThemUpAgain() async throws {
        _ = try await e.act(start { $0.seconds = 600 }, by: codex); _ = try await e.act(.ruleAdd(name: "Studio", when: ["drive:D1"], display: nil), by: owner); let rule = await e.report().rules[0].id; _ = try await e.act(.pause(rule), by: owner)
        watch.change { $0.jobs = ["t_1": true] }; _ = try await e.act(start { $0.condition = "job:t_1"; $0.reason = "copy" }, by: owner)
        let w2 = FakeWatch(); w2.w.jobs = nil; let again = PowerEngine(context, watch: w2); let r = await again.report()
        #expect(r.reasons.count == 3); #expect(r.rules[0].state == .paused); #expect(w2.remembered == ["t_1": "/x/big.mov"]); #expect(r.reasons.first { $0.title == "copy" }?.state == .waiting)
        let rebooted = PowerEngine(context, watch: FakeWatch(), boot: "another"); let b = await rebooted.report(); #expect(b.reasons.map(\.kind) == ["rule"]); #expect(b.rules.map(\.name) == ["Studio"])      // after the Mac restarts only rules and the mode carry on
    }
    @Test func pauseAndResume() async throws {
        let id = try await e.act(start { $0.seconds = 600 }, by: codex).id!; _ = try await e.act(.pause(id), by: codex); #expect(!mac); #expect(await e.report().reasons[0].can.first == "resume"); _ = try await e.act(.resume(id), by: codex); #expect(mac)
        await e.feed(AwakeFeed(working: ["codex"], readAt: .now, drives: nil, jobs: [])); _ = try await e.act(.pause("auto"), by: owner); #expect(await e.report().reasons.first { $0.id == "auto" }?.state == .paused); #expect(await code { _ = try await e.act(.pause("rules"), by: codex) } == .ownerOnly)
    }
    @Test func whoeverListensHearsOfAChange() async throws {
        let s = await e.changes(); let heard = Task { var i = s.makeAsyncIterator(); _ = await i.next(); return true }; try await Task.sleep(for: .milliseconds(50)); _ = try await e.act(start { $0.seconds = 60 }, by: owner); #expect(await heard.value)
    }
    @Test func nothingWrittenIsInTheSandboxCopy() async throws {
        _ = try await e.act(start { $0.seconds = 600 }, by: owner); _ = try await e.act(.ruleAdd(name: "SecretName", when: ["drive:D1"], display: nil), by: owner)
        let t = String(decoding: try Wire.encoder().encode(await e.report().redacted), as: UTF8.self); #expect(!t.contains(tag)); #expect(!t.contains("SecretName")); #expect(!t.contains("SSD")); #expect(!t.contains("D1"))
    }
}
