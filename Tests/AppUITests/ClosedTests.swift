import AppKit
import Testing
import HelperCore
import HelperFacts
@testable import AppUI

/// A window that is closed, or left open with nobody at the Mac, asks for little and keeps little.
@MainActor @Suite(.serialized) struct ClosedTests {
    /// Made-up time: a wait is over at once, and input only happens when the test says so.
    private final class Hands: @unchecked Sendable {
        private let l = NSLock(); private var t = 0.0, lastInput: Double, until: Double
        init(idle: Double, until: Double = .infinity) { lastInput = -idle; self.until = until }
        var idle: Double { l.withLock { t - lastInput } }
        var now: Double { l.withLock { t } }
        func input() { l.withLock { lastInput = t } }
        func pass(_ s: Double) async {
            let isOver = l.withLock { () -> Bool in guard t < until else { return true }; t += s; return t >= until }
            if isOver { try? await Task.sleep(for: .seconds(3600)) }
        }
        func add(_ s: Double) -> Double { l.withLock { t += s; return t } }
    }
    /// Made-up time for several that wait at once: it goes on to the next one that is due when all of them wait.
    private final class Hours: @unchecked Sendable {
        private let l = NSLock(); private var t = 0.0, lastInput: Double, asleep: [UUID: (until: Double, go: CheckedContinuation<Void, Never>)] = [:], gone: Set<UUID> = []
        init(idle: Double) { lastInput = -idle }
        var idle: Double { l.withLock { t - lastInput } }
        var now: Double { l.withLock { t } }
        func input() { l.withLock { lastInput = t } }
        func sleep(_ s: Double) async {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { c in
                    if l.withLock({ () -> Bool in if gone.remove(id) != nil { return true }; asleep[id] = (t + s, c); return false }) { c.resume() }
                }
            } onCancel: {
                l.withLock { () -> CheckedContinuation<Void, Never>? in if let a = asleep.removeValue(forKey: id) { return a.go }; gone.insert(id); return nil }?.resume()
            }
        }
        /// `n` wait when everybody has done what they do. With 0 a moment of real time stands for that.
        func pass(to end: Double, sleepers n: Int = 0) async throws -> Bool {
            while true {
                var tries = 0
                if n == 0 { try await Task.sleep(for: .milliseconds(25)) }
                while l.withLock({ asleep.count }) < n { tries += 1; if tries > 5000 { return false }; try await Task.sleep(for: .milliseconds(2)) }
                let next = l.withLock { () -> CheckedContinuation<Void, Never>? in
                    guard let d = asleep.min(by: { $0.value.until < $1.value.until }), d.value.until <= end else { t = end; return nil }
                    t = d.value.until; asleep[d.key] = nil; return d.value.go
                }
                guard let next else { return true }; next.resume()
            }
        }
    }
    private final class Asked: @unchecked Sendable {
        private let l = NSLock(); private var all: [Request] = []
        func add(_ r: Request) { l.withLock { all.append(r) } }
        var list: [Request] { l.withLock { all } }
        var pictures: [Request] { list.filter { $0.verb == "snapshot" } }
    }
    /// Holds an answer back for as long as it is shut.
    private final class Gate: @unchecked Sendable {
        private let c = NSCondition(); private var isShut = false
        func shut(_ yes: Bool) { c.withLock { isShut = yes; c.broadcast() } }
        func pass() { c.withLock { while isShut { c.wait() } } }
    }
    private func soon(_ f: () -> Bool) async throws -> Bool { for _ in 0..<1000 where !f() { try await Task.sleep(for: .milliseconds(10)) }; return f() }
    private func place() throws -> (path: String, end: () -> Void) {
        let d = "/tmp/cl-\(UUID().uuidString.prefix(8))"; try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return (d + "/s", { try? FileManager.default.removeItem(atPath: d) })
    }
    /// How often an open window asks for the live picture in ten minutes.
    private func questions(idle: Double) async throws -> [Request] {
        let at = try place(), fleet = Wire.value(DashPreview.fleet(Date(), trouble: false)), asked = Asked(), hands = Hands(idle: idle, until: 600); defer { at.end() }
        let server = try TinyHelper(at.path) { r in if r.verb == "snapshot" { asked.add(r) }; return Answer(req: r.id, data: fleet) }; defer { server.stop() }
        let m = AppModel(socket: at.path)
        m.here.idle = { hands.idle }; m.here.sleep = { s, _ in await hands.pass(s) }
        m.viewerOpened(); defer { m.viewerClosed(); m.stop() }
        #expect(try await soon { hands.now >= 600 })
        return asked.list
    }

    @Test func aWindowNobodyIsAtAsksLessOften() async throws {
        #expect(!PanelRules.isUnderWay(DashPreview.fleet(Date(), trouble: false)))
        let here = try await questions(idle: -600), left = try await questions(idle: Presence.away), long = try await questions(idle: 2820)
        print("questions in 10 minutes: somebody here \(here.count), left 2 minutes ago \(left.count), left 47 minutes ago \(long.count)")
        #expect(here.count >= 190 && here.allSatisfy { $0.args["background"] == nil && $0.args["pace"] == true })
        #expect(left.count <= 31 && long.count <= 15)            // the first of them is the opening
        #expect((left + long).allSatisfy { $0.args["background"] == true && $0.args["pace"] == true })     // the helper may rest, and the pace on screen stays
    }

    /// A model whose waits are in made-up time, and the helper it asks.
    private func rig(_ time: Hours, fleet: @escaping @Sendable () -> FleetSnapshot, _ more: @escaping @Sendable (Request) -> Answer? = { _ in nil }) throws -> (m: AppModel, asked: Asked, end: () -> Void) {
        let at = try place(), asked = Asked()
        let server = try TinyHelper(at.path) { r in asked.add(r); return more(r) ?? Answer(req: r.id, data: r.verb == "snapshot" ? Wire.value(fleet()) : nil) }
        let m = AppModel(socket: at.path)
        m.here.idle = { time.idle }; m.here.sleep = { s, _ in await time.sleep(s) }
        return (m, asked, { m.stop(); server.stop(); at.end() })
    }
    private func count(_ asked: [Request]) -> [String: Int] { Dictionary(asked.map { ($0.verb, 1) }, uniquingKeysWith: +) }

    /// Answers live questions as the real helper does (HelperServer/Live.swift), in made-up time. Another Mac is only followed for 12 s after a question. What was kept from then on is old,
    /// and who waits for something newer than its cursor gets it at once, marked as old. Without `wait` a reading from now is fetched.
    private final class Readings: @unchecked Sendable {
        private let l = NSLock(), time: Hours, me: String, start = Date().addingTimeInterval(-3000); private var asked: [String: Double] = [:], work = 0
        init(_ time: Hours, me: String) { self.time = time; self.me = me }
        var working: Int { get { l.withLock { work } } set { l.withLock { work = newValue } } }
        func answer(_ r: Request) -> Answer {
            l.withLock {
                let mac = r.args["on"]?.string ?? me, now = time.now, last = asked[mac], isFollowed = mac == me || last.map { now - $0 <= 12 } ?? false; asked[mac] = now
                let isOld = !isFollowed && r.args["wait"] != nil, at = isOld ? (last ?? -20) + 12 : now
                var w = LiveWindow(mac: mac); w.every = 5; w.add(LivePoint(at: start.addingTimeInterval(at), cpu: 5, memory: 5, gpu: 5, working: work)); w.stale = isOld
                return Answer(req: r.id, data: Wire.value(w))
            }
        }
    }

    /// The picture, a page of Settings and the live figures of three Macs on Overview, ten minutes long, a minute after the window opened. The pages of the main window keep their own pace.
    @Test func aWholeWindowNobodyIsAtIsQuiet() async throws {
        let now = Date(), fleet = DashPreview.fleet(now, trouble: false), macs = fleet.macs.prefix(3).map(\.id)
        for idle in [-1000.0, 130, 2820] {
            let time = Hours(idle: idle), isLeft = idle > 0, live = Readings(time, me: fleet.me)
            let r = try rig(time, fleet: { fleet }) { $0.verb == "live" ? live.answer($0) : nil }; defer { r.end() }
            r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
            let set = SettingsStore(model: r.m); var tasks = [Task { await set.watch("mailbox") }]
            if isLeft { for id in macs { tasks.append(Task { await LiveWatch.follow(id, isMe: id == fleet.me, r.m, .now) }) } }
            defer { for t in tasks { t.cancel() } }
            let n = 1 + tasks.count, start = idle == 130 ? 0.0 : 60, end = start + (idle == 130 ? 460 : 600)
            #expect(try await time.pass(to: start, sleepers: n)); let before = r.asked.list.count
            #expect(try await time.pass(to: end, sleepers: n))
            let all = count(Array(r.asked.list.dropFirst(before)))
            print("a whole window for \(Int(end - start)) s, last input \(idle) s before, \(isLeft ? macs.count : 0) Macs with live figures: \(all.sorted { $0.key < $1.key })")
            guard isLeft else { #expect(all["snapshot"]! >= 190 && all["mailbox"]! >= 115); continue }
            #expect(all["snapshot"]! <= (idle == 130 ? 24 : 14) && all["mailbox"]! <= 11 && all["live"]! <= (all["snapshot"]! + 1) * macs.count)      // one question for each Mac and picture
            #expect(macs.allSatisfy { r.m.liveWindows[$0]?.stale == false })
        }
    }

    /// The live figures of the other Macs stay on Overview. The question after a rest asks for a reading from now, since the one the helper kept is old.
    @Test func liveFiguresOfOtherMacsStayWhileNobodyIsHere() async throws {
        let fleet = DashPreview.fleet(Date(), trouble: false), other = try #require(fleet.macs.first { $0.id != fleet.me }).id
        for idle in [130.0, 1800] {
            let time = Hours(idle: idle), live = Readings(time, me: fleet.me), r = try rig(time, fleet: { fleet }) { $0.verb == "live" ? live.answer($0) : nil }; defer { r.end() }
            r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
            let t = Task { await LiveWatch.follow(other, isMe: false, r.m, .now) }; defer { t.cancel() }
            var cursors: Set<Double> = []
            for s in stride(from: 0.0, through: 200, by: 5) {
                #expect(try await time.pass(to: s, sleepers: 2)); let w = try #require(r.m.liveWindows[other]); #expect(!w.stale, "\(s) s"); cursors.insert(w.cursor ?? 0)
            }
            #expect(cursors.count >= 4)          // and they are new ones
            #expect(r.asked.list.last { $0.verb == "live" }.map { $0.args["wait"] == nil && $0.args["after"] != nil } == true)
        }
    }

    /// The live figures are drawn over the picture, so they never stay behind it: not after a signal, not when it comes while they are asked for, and not without one.
    @Test func liveFiguresComeWithThePicture() async throws {
        let calm = DashPreview.fleet(Date(), trouble: false), me = calm.me, run = try #require(calm.macs.flatMap(\.agents).first)
        func fleet(_ n: Int) -> FleetSnapshot { var f = calm; for i in f.macs.indices where f.macs[i].id == me { f.macs[i].agents = (0..<n).map { var a = run; a.id = "made-up-\($0)"; return a } }; return f }
        let made = [fleet(0), fleet(1), fleet(2)]
        for way in ["signal", "signal while a live question is under way", "no signal"] {
            let time = Hours(idle: 1800), live = Readings(time, me: me), gate = Gate()
            let r = try rig(time, fleet: { made[live.working] }) { r in guard r.verb == "live" else { return nil }; let a = live.answer(r); gate.pass(); return a }; defer { gate.shut(false); r.end() }
            func shown() -> (picture: Int?, live: Int?) { (r.m.fleet?.macs.first { $0.id == me }?.agents.count, r.m.liveWindows[me]?.points.last?.working) }
            r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
            let t = Task { await LiveWatch.follow(me, isMe: true, r.m, .now) }; defer { t.cancel() }
            #expect(try await time.pass(to: 10, sleepers: 2)); #expect(shown() == (0, 0))
            switch way {
            case "signal":
                live.working = 1; r.m.nudged(); #expect(try await soon { shown() == (1, 1) }); #expect(time.now == 10)
            case "no signal":
                live.working = 1; #expect(try await time.pass(to: 60, sleepers: 2)); #expect(shown() == (1, 1))
                live.working = 2; var last = shown()
                for s in 61...110 { #expect(try await time.pass(to: Double(s), sleepers: 2)); let now = shown(); #expect(now.picture == now.live, "\(s) s"); last = now }
                #expect(last == (2, 2))
            default:
                // The answer to a live question is held back with nobody at work in it. Meanwhile an agent starts and the helper says so.
                gate.shut(true); let n = r.asked.list.count { $0.verb == "live" }; r.m.here.next(); #expect(try await soon { r.asked.list.count { $0.verb == "live" } == n + 1 })
                live.working = 1; r.m.nudged(); try await Task.sleep(for: .milliseconds(100)); gate.shut(false)
                #expect(try await soon { shown() == (1, 1) }); #expect(time.now == 10)
            }
            #expect(try await time.pass(to: time.now, sleepers: 2))       // and both rest again
        }
    }

    // MARK: Watched without a hand on the mouse

    /// A large copy is watched by somebody who touches nothing. It is followed as ever, and so is the VPN.
    @Test func whatIsUnderWayIsFollowedAsEver() async throws {
        let quiet = SettingsPreview.history; guard case .object(var h) = quiet else { Issue.record(); return }
        h["state"] = "running"; h["progress"] = ["step": "Saving to the drive", "done": 40, "of": 900]; let running = JSONValue.object(h)
        var bin = SettingsPreview.held; for i in bin.indices { bin[i].state = i == 0 ? "restoring" : "held" }
        let fleet = DashPreview.fleet(Date(), trouble: false)
        for (verb, args, answer, isBusy) in [("history", [:], running, true), ("history", [:], quiet, false), ("carry", [:], SettingsPreview.carry(.sending), true), ("carry", [:], SettingsPreview.carry(.done), false),
                                             ("vpn-state", [:], SettingsPreview.vpn, true), ("fleet-settings", ["about": "vpn"], [:], true), ("fleet-settings", ["about": "awake"], [:], false), ("awake", ["choices": true], SettingsPreview.awake, false)] as [(String, [String: JSONValue], JSONValue, Bool)] {
            let time = Hours(idle: 1800), r = try rig(time, fleet: { fleet }) { $0.verb == verb ? Answer(req: $0.id, data: answer) : nil }; defer { r.end() }
            r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
            let set = SettingsStore(model: r.m), t = Task { await set.watch(verb, args) }; defer { t.cancel() }
            #expect(try await time.pass(to: 600, sleepers: 2)); let n = r.asked.list.count { $0.verb == verb }
            #expect(isBusy ? n >= 118 : n <= 12, "\(verb) \(args) \(n)")
            #expect(r.asked.list.count { $0.verb == "snapshot" } <= 16)
        }
        // What was cleared, on its way back.
        for (list, isBusy) in [(bin, true), (Array(bin.dropFirst()), false)] {
            let cleared = SettingsPreview.cleared(list)
            let time = Hours(idle: 1800), r = try rig(time, fleet: { fleet }) { $0.verb == "history" ? Answer(req: $0.id, data: cleared) : nil }; defer { r.end() }
            r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
            let flow = SavedFlow(), set = SettingsStore(model: r.m), t = Task { await flow.watch(set) }; defer { t.cancel() }
            #expect(try await time.pass(to: 600, sleepers: 2)); let n = r.asked.list.count { $0.verb == "history" }
            #expect(isBusy ? n >= 73 : n <= 12, "cleared \(n)")
        }
    }

    /// The picture tells that a run began. The page that waited for a minute asks at once, and both go on as ever until it is over.
    @Test func thePaceIsBackWhenARunBegins() async throws {
        final class Copies: @unchecked Sendable { let l = NSLock(); var on = false; var isOn: Bool { get { l.withLock { on } } set { l.withLock { on = newValue } } } }
        let copies = Copies(), time = Hours(idle: 1800), calm = DashPreview.fleet(Date(), trouble: false), quiet = SettingsPreview.history
        guard case .object(var h) = quiet else { Issue.record(); return }; h["state"] = "running"; let running = JSONValue.object(h)
        let r = try rig(time, fleet: { var f = calm; if copies.isOn { f.macs[0].backup?.running = true }; return f }) { $0.verb == "history" ? Answer(req: $0.id, data: copies.isOn ? running : quiet) : nil }; defer { r.end() }
        #expect(calm.macs[0].backup != nil)
        r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
        let set = SettingsStore(model: r.m), t = Task { await set.watch("history") }; defer { t.cancel() }
        #expect(try await time.pass(to: 300, sleepers: 2)); copies.isOn = true
        var n = count(r.asked.list), began: Double?
        while began == nil, time.now < 400 { #expect(try await time.pass(to: time.now + 1, sleepers: 2)); if r.m.here.isUnderWay { began = time.now } }
        let at = try #require(began); #expect(at <= 346 && !r.m.here.isAway)            // no later than the next picture
        #expect(try await soon { self.count(r.asked.list)["history"]! > n["history"]! })            // at once, without a wait in between
        n = count(r.asked.list); #expect(try await time.pass(to: at + 300, sleepers: 2))
        var more = count(r.asked.list); #expect(more["history"]! - n["history"]! >= 58 && more["snapshot"]! - n["snapshot"]! >= 95)
        #expect(r.asked.list.last { $0.verb == "snapshot" }?.args["background"] == nil)
        copies.isOn = false; #expect(try await time.pass(to: at + 370, sleepers: 2)); n = count(r.asked.list)
        #expect(try await time.pass(to: at + 970, sleepers: 2)); more = count(r.asked.list); #expect(more["history"]! - n["history"]! <= 11 && more["snapshot"]! - n["snapshot"]! <= 15)
    }
    @Test func onlyWhatPassesIsUnderWay() throws {
        let calm = DashPreview.fleet(Date(), trouble: false); #expect(!PanelRules.isUnderWay(calm))
        let changes: [(inout MacSnapshot) -> Void] = [{ $0.backup?.running = true }, { $0.sync?.running = true }, { $0.proxy?.state = .starting }, { $0.storage?.stores[0].phase = .copying }, { $0.storage?.stores[0].phase = .verifying },
            { $0.update = UpdateGlance(build: "1", version: "1", hasSource: true); $0.update?.job = UpdateJob(id: "u", by: "", owner: true, build: "2", version: "2", macs: [UpdateMac(id: "pro", title: "Pro")]) }]
        for (i, change) in changes.enumerated() {
            var f = calm, m = try #require(f.macs.first { $0.state == .live && $0.backup != nil && $0.storage?.stores.isEmpty == false && $0.sync != nil && $0.proxy != nil }); change(&m)
            let at = try #require(f.macs.firstIndex { $0.id == m.id }); f.macs[at] = m; #expect(PanelRules.isUnderWay(f), "\(i)")
            f.macs[at].state = .lastKnown; #expect(!PanelRules.isUnderWay(f), "a silent Mac, \(i)")
        }
        for s in CarryState.allCases { #expect(PanelRules.isUnderWay(SettingsPreview.carry(s)) == (s == .sending), "\(s)") }
        for s in MailboxReport.State.allCases { #expect(PanelRules.isUnderWay(SettingsPreview.mailbox(s)) == (s == .starting), "\(s)") }
        for s in ["moving", "going", "deleting", "restoring", "held"] { var x = SettingsPreview.held[0]; x.state = s; #expect(PanelRules.isUnderWay(SettingsPreview.cleared([x])) == (s != "held"), "\(s)") }
        for r in [SettingsPreview.history, SettingsPreview.awake, .null, [:], ["state": "checked", "job": ["state": "interrupted"], "move": .null, "progress": .null]] { #expect(!PanelRules.isUnderWay(r)) }
        #expect(PanelRules.isUnderWay(try #require(SettingsPreview.changing.live["history"]))); #expect(PanelRules.isUnderWay(["state": "waiting", "job": ["state": "accepted"]])); #expect(PanelRules.isUnderWay(["backup": ["move": ["done": 1]]]))
    }

    // MARK: Back, and told

    /// The helper rested. It takes the second of two looks for somebody (Hub.asked, tested in ComingBackTests), so that one does not wait for 3 s.
    @Test func comingBackAsksTwice() async throws {
        let fleet = DashPreview.fleet(Date(), trouble: false)
        for away in [130.0, 1800] { for early in [true, false] {        // back in the 3 s after a reading, and later
            let time = Hours(idle: away), r = try rig(time, fleet: { fleet }); defer { r.end() }
            r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
            #expect(try await time.pass(to: 0, sleepers: 1)); if !early { #expect(try await time.pass(to: 10, sleepers: 1)) }
            let n = r.asked.pictures.count, t = time.now; time.input(); r.m.here.back(); if early { #expect(try await time.pass(to: 3, sleepers: 1)) }
            #expect(try await soon { r.asked.pictures.count >= n + 2 }); #expect(try await time.pass(to: time.now, sleepers: 1))
            let new = r.asked.pictures.dropFirst(n); #expect(new.count == 2 && new.allSatisfy { $0.args["background"] == nil } && time.now <= t + 3)
            #expect(try await time.pass(to: time.now + 3, sleepers: 1)); #expect(r.asked.pictures.count == n + 3)          // and then as ever
        } }
    }

    /// The helper writes its signal every second while nobody is here: read once every 3 s at the most, as when somebody is.
    @Test func manySignalsAreOneReading() async throws {
        let fleet = DashPreview.fleet(Date(), trouble: false), time = Hours(idle: 1800); let r = try rig(time, fleet: { fleet }); defer { r.end() }
        r.m.viewerOpened(); defer { r.m.viewerClosed() }; #expect(try await soon { r.m.fleet != nil })
        #expect(try await time.pass(to: 0, sleepers: 1))
        var times: [Double] = [], n = r.asked.pictures.count
        for s in 1...600 {
            r.m.nudged(); #expect(try await time.pass(to: Double(s), sleepers: 1)); #expect(try await time.pass(to: Double(s), sleepers: 1))
            let now = r.asked.pictures.count; for _ in n..<now { times.append(time.now) }; n = now
        }
        print("a signal every second for 10 minutes, nobody here: \(times.count) readings")
        #expect(times.count <= 201 && times.count >= 190); #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 >= 3 })
        #expect(r.asked.pictures.dropFirst().allSatisfy { $0.args["background"] == true })
        // One signal in a long wait is read at once.
        #expect(try await time.pass(to: 610, sleepers: 1)); n = r.asked.pictures.count; r.m.nudged(); #expect(try await soon { r.asked.pictures.count == n + 1 }); #expect(time.now == 610)
    }

    /// The menu bar shows nothing from a picture older than 75 s. The longest wait, all of its slack and an answer that takes as long as it may stay under that.
    @Test func aSlowHelperNeverLeavesTheMenuBarWithoutAPicture() async throws {
        for idle in [Presence.away, 2820] {
            let at = try place(), fleet = Wire.value(DashPreview.fleet(Date(), trouble: false)), hands = Hands(idle: idle, until: 1200), asked = Asked(); defer { at.end() }
            final class Times: @unchecked Sendable { let l = NSLock(); var all: [Double] = [] }; let times = Times()
            let server = try TinyHelper(at.path) { r in
                guard r.verb == "snapshot" else { return Answer(req: r.id) }
                asked.add(r); let t = hands.add(11.9); times.l.withLock { times.all.append(t) }; return Answer(req: r.id, data: fleet)
            }; defer { server.stop() }
            let m = AppModel(socket: at.path); m.here.idle = { hands.idle }; m.here.sleep = { s, slack in await hands.pass(s + slack) }
            m.viewerOpened(); defer { m.viewerClosed(); m.stop() }
            #expect(try await soon { hands.now >= 1200 }); let all = times.l.withLock { times.all }
            let longest = zip(all, all.dropFirst()).map { $1 - $0 }.max() ?? 0; print("longest time between two pictures with a slow helper: \(longest) s, \(all.count) in 20 minutes")
            #expect(all.count >= 15 && longest < AppModel.oldAfter - 5)
        }
    }

    /// Overview only shows figures of now beside the picture. The Live lines are watched, also without a hand on the mouse.
    @Test func theLivePageIsFollowedAsEver() async throws {
        let at = try place(), asked = Asked(); defer { at.end() }
        let server = try TinyHelper(at.path) { r in asked.add(r); var w = LiveWindow(mac: "a"); w.every = 5; w.add(LivePoint(at: Date(), cpu: 5, memory: 5, gpu: 5, working: 0)); return Answer(req: r.id, data: Wire.value(w)) }; defer { server.stop() }
        for (part, idle) in [(DashPart.compare, 3000.0), (.now, 3000), (.now, 0)] {
            let m = AppModel(socket: at.path); m.here.idle = { idle }; let before = asked.list.count
            let t = Task { await LiveWatch.follow("a", isMe: true, m, part) }
            if part == .now, idle > 0 {        // Overview comes with the picture
                #expect(try await soon { m.here.isListening }); try await Task.sleep(for: .seconds(1.5)); #expect(asked.list.count == before + 1)
                m.here.idle = { 0 }; m.here.back(); #expect(try await soon { asked.list.count > before + 1 })     // back: at once
            } else { #expect(try await soon { asked.list.count >= before + 4 }); #expect(!m.here.isListening) }
            t.cancel(); await t.value
        }
    }

    /// What macOS tells of: a movement or a key here. Keys in other apps are seen at the next glance, 20 s at the most.
    @Test func handsAreNoticed() async throws {
        _ = NSApplication.shared
        let target = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 120, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        target.isReleasedWhenClosed = false
        target.acceptsMouseMovedEvents = true
        target.orderFrontRegardless()
        defer { target.close() }
        let h = Presence(); h.idle = { 900 }
        for e in [NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .shift, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56),
                  NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)] {
            let clock = ContinuousClock(), began = clock.now, t = Task { await h.rest(300) }
            #expect(try await soon { h.isListening })
            let event = try #require(e)
            NSApplication.shared.sendEvent(event)
            #expect(!h.isListening)
            if h.isListening { t.cancel() }
            await t.value; #expect(began.duration(to: clock.now) < .seconds(10) && !h.isListening)
        }
        let time = Hours(idle: 900); h.idle = { time.idle }; h.sleep = { s, _ in await time.sleep(s) }
        let t = Task { await h.rest(60, as: Presence.picture) }
        #expect(try await time.pass(to: 25, sleepers: 1)); time.input()
        #expect(try await time.pass(to: 39)); #expect(h.isListening)
        #expect(try await time.pass(to: 40)); await t.value; #expect(time.now == 40 && !h.isListening)
    }

    @Test func theFirstMovementAndAChangeAreReadAtOnce() async throws {
        let at = try place(), fleet = Wire.value(DashPreview.fleet(Date(), trouble: false)), asked = Asked(), hands = Hands(idle: 3000); defer { at.end() }
        let server = try TinyHelper(at.path) { r in if r.verb == "snapshot" { asked.add(r) }; return Answer(req: r.id, data: fleet) }; defer { server.stop() }
        let m = AppModel(socket: at.path), clock = ContinuousClock()
        m.here.idle = { hands.idle }     // the waits are real: 45 s
        m.viewerOpened(); defer { m.viewerClosed(); m.stop() }
        #expect(try await soon { m.here.isListening })
        var page = false; let waiting = Task { await m.here.rest(300); page = true }
        await Task.yield()
        var n = asked.list.count, began = clock.now
        m.nudged()
        #expect(try await soon { asked.list.count > n }); #expect(began.duration(to: clock.now) < .seconds(8) && !page)
        #expect(asked.list.last?.args["background"] == true)
        try await Task.sleep(for: .seconds(4)); n = asked.list.count; began = clock.now       // it waits again
        hands.input(); m.here.back()
        #expect(try await soon { asked.list.count >= n + 2 }); #expect(began.duration(to: clock.now) < .seconds(8) && asked.list.suffix(2).allSatisfy { $0.args["background"] == nil })
        await waiting.value; #expect(page && !m.here.isListening)
    }

    @Test func pagesWaitLongerOnlyWhileNobodyIsHere() async {
        for (idle, every, whole) in [(0.0, 5.0, 5.0), (0, 60, 60), (130, 5, 60), (130, 60, 60), (130, 120, 120), (900, 5, 60), (900, 60, 60), (900, 600, 600)] {
            let hands = Hands(idle: idle), here = Presence(); here.idle = { hands.idle }; here.sleep = { s, _ in await hands.pass(s) }
            await here.pause(every); #expect(hands.now == whole && !here.isListening, "\(idle) \(every)")
            await here.pause(every) { true }; #expect(hands.now == whole + every)
            here.isUnderWay = true; await here.pause(every); #expect(hands.now == whole + 2 * every && here.wait == nil)
        }
        let here = Presence(); here.idle = { nil }; #expect(!here.isAway && here.wait == nil)       // no desktop session to ask: as before
        here.idle = { 900 }; let t = Task { await here.rest(300) }; while !here.isListening { await Task.yield() }
        t.cancel(); await t.value; #expect(!here.isListening)
    }

    // MARK: Answers

    /// Good answers to the two large questions never become a tree of values, and say the same as when they did.
    @Test func largeAnswersAreReadStraightIntoTheirTypes() async throws {
        let at = try place(); defer { at.end() }
        let now = Date(timeIntervalSince1970: 1_798_000_000), q = UsageQuery(.days30), whole = DashPreview.report(q, now)
        let line = Series(id: "usage/a/week", title: "", unit: "%", points: (0..<500).map { SeriesPoint(at: now.addingTimeInterval(Double($0) * 60), value: $0 % 50 == 7 ? nil : Double($0) / 5) })
        let server = try TinyHelper(at.path) { r in
            if r.verb == "series" { return Answer(req: r.id, data: Wire.value([line])) }
            if r.args["by"]?.string == "model" { return Answer(req: r.id) }                                       // no report in it
            if r.args["by"]?.string == "mac" { return Answer(req: r.id, data: .object(["what": "is this"])) }     // cannot be read
            return Answer(req: r.id, outcome: .partial, text: "This is partial: 2 hours with new requests are still being added up. Ask again in a minute.", data: Wire.value(whole))
        }; defer { server.stop() }
        let m = AppModel(socket: at.path), reads = DashReads(model: m)
        let a = try await m.typedAnswer([Series].self, "series", [:]), b = try await m.typedAnswer(UsageReport.self, "usage", [:])
        #expect(a.data != nil && a.answer.data == nil && b.data != nil && b.answer.data == nil && b.answer.outcome == .partial)
        await reads.loadUsage(q)
        let old = try DashReads.report(Wire.value(whole), answer: b.answer), new = try #require(reads.usage(q))
        #expect(Wire.bytes(new) == Wire.bytes(old) && new.adding == 2)
        let points = try #require(await reads.slice(["usage/a/week"], from: now, to: now.addingTimeInterval(30000))?["usage/a/week"])
        let tree = try Wire.decode([Series].self, from: Wire.value([line]))
        #expect(points.count == 500 && points[7].value == nil && Wire.bytes(points) == Wire.bytes(tree[0].points))
        var none = q; none.by = .model; await reads.loadUsage(none); #expect(reads.usage(none) == nil && reads.usageProblem(for: none) == say("DashReads.theHelperSentNo"))
        var bad = q; bad.by = .mac; await reads.loadUsage(bad); #expect(reads.usage(bad) == nil && reads.usageProblem(for: bad) != nil)
        server.stop(); await reads.loadUsage(q); #expect(reads.usage(q) == nil && reads.usageProblem(for: q) != nil)
    }

    // MARK: Kept

    /// Ten rounds with large made-up answers: what is kept after closing is what the page in view needs, and it does not grow.
    @Test func tenRoundsKeepOnlyThePageInView() async {
        let m = AppModel(socket: ""), now = Date(); m.fleet = DashPreview.fleet(now, trouble: false); m.connection = .live
        let s = DashStore(model: m, part: .now, defaults: nil); s.clock = { now }
        let points = (0..<2000).map { SeriesPoint(at: now.addingTimeInterval(Double($0 - 2000) * 60), value: Double($0 % 100)) }
        var questions = 0; s.reads.request = { verb, _, _ in questions += 1; return Answer(req: verb, data: verb == "series" ? Wire.value([Series(id: "late", title: "", unit: "", points: points)]) : nil) }
        for _ in 0..<10 {
            s.seen(true)
            for part in [DashPart.limits, .compare, .tokens, .activity, .now] {
                s.go(part)
                for k in 0..<30 { s.reads.keep(points, for: "made/up/\(part.rawValue)/\(k)", from: now.addingTimeInterval(-120_000), to: now) }
                for d in [UsageRange.days7, .days30, .days90] { s.reads.keep(DashPreview.report(UsageQuery(d), now), for: UsageQuery(d)) }
            }
            s.seen(false); s.closed(); let asked = questions
            await s.follow(); await s.read(s.reading)
            #expect(questions == asked)      // nothing is filled again for a closed window
            for part in [DashPart.limits, .compare, .tokens, .activity, .now] { for k in 0..<30 { #expect(s.reads.track("made/up/\(part.rawValue)/\(k)") == nil) } }
            for d in [UsageRange.days30, .days90] { #expect(s.reads.usage(UsageQuery(d)) == nil) }
        }
    }
    /// What the panel keeps of its graphs goes a minute after the last window closed. One that opens before finds it, and asks for no more than before. The row in the menu bar needs none of it.
    @Test func keptGraphsGoAMinuteAfterTheLastWindowClosed() async throws {
        // Asynchronous icon loading changes the picture even when all readings stay the same.
        await ProviderIcons.shared.prepare()
        let fleet = DashPreview.fleet(Date(), trouble: false), time = Hours(idle: 0), gate = Gate()
        let r = try rig(time, fleet: { fleet }) { r in
            guard r.verb == "series", let name = r.args["names"]?.items.first?.string, let from = r.args["from"]?.date, let to = r.args["to"]?.date else { return nil }
            gate.pass()
            return Answer(req: r.id, data: Wire.value([Series(id: name, title: "", unit: "%", points: (0..<600).map { SeriesPoint(at: from.addingTimeInterval(to.timeIntervalSince(from) * Double($0) / 600), value: 5) })]))
        }; defer { r.end() }
        let m = r.m, names = (0..<30).flatMap { a in (0..<4).map { "usage/made-\(a)/\($0)" } }
        func series() -> [Request] { r.asked.list.filter { $0.verb == "series" } }
        #expect(m.keptReadings == 0)
        for round in 0..<3 {
            m.viewerOpened(isPanel: true); #expect(try await soon { m.fleet != nil })
            for n in names { await m.loadSeries(prefix: n, hours: 168) }
            #expect(m.series.count == 120 && m.keptReadings > 120 * 600); let full = m.keptReadings, strip = MenuStrip(StripItem.Kind.allCases.map { StripItem($0) }), now = Date()
            let row = StripFacts(m, strip: strip, now: now).picture
            m.viewerClosed(isPanel: true); let t = time.now
            #expect(try await time.pass(to: t + 59)); #expect(m.keptReadings == full)
            if round == 0 {         // open again in time: only what is new is asked for
                m.viewerOpened(isPanel: true); #expect(try await time.pass(to: t + 200)); #expect(m.keptReadings == full); let n = series().count
                await m.loadSeries(prefix: try #require(names.last), hours: 168); let last = try #require(series().last)
                #expect(series().count == n + 1 && last.args["to"]!.date!.timeIntervalSince(last.args["from"]!.date!) < 400)
                m.viewerClosed(isPanel: true); #expect(try await time.pass(to: time.now + 59)); #expect(m.keptReadings >= full)
            }
            gate.shut(true); let late = Task { await m.loadSeries(prefix: "usage/late/0", hours: 24) }; let n = series().count; #expect(try await soon { series().count > n })
            let end = time.now + 2; #expect(try await time.pass(to: end)); #expect(try await soon { m.keptReadings == 0 }); #expect(m.series.isEmpty)
            gate.shut(false); await late.value; #expect(m.keptReadings == 0 && m.series.isEmpty)       // an answer that comes late fills nothing
            #expect(StripFacts(m, strip: strip, now: now).picture == row && row.cells.count > 5)
        }
    }
    /// Made-up data stays for as long as its window does.
    @Test func picturesKeepTheirMadeUpLines() async {
        let m = AppModel(previewFleet: DashPreview.fleet(Date(), trouble: false), series: ["a": Series(id: "a", title: "", unit: "", points: [])]); m.here.sleep = { _, _ in }
        m.viewerOpened(); m.viewerClosed(); for _ in 0..<50 { await Task.yield() }; #expect(m.series.count == 1)
    }
}
