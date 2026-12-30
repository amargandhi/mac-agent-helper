import Foundation
import Testing
@testable import HelperServer
import HelperCore

@Suite struct RoomWordsTests {
    static func mac(_ a: Room.Answer?, _ why: [Room.Reason] = [], free: Double = 40, id: String = "mini", online: Bool = true, agents: [AgentRun] = [], _ change: (inout MacReadings) -> Void = { _ in }) -> MacSnapshot {
        var h = HostStats(cpuPercent: 10, load1: 1, cores: 10, memoryUsedPercent: 40, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: 1)
        if let a { var r = MacReadings(room: Room(answer: a, reasons: why, since: Date())); change(&r); h.readings = r }
        return MacSnapshot(id: id, title: "Mini", host: h, agents: agents, drives: [World.drive("int", "Macintosh HD", .internal, free: free)], network: NetworkInfo(online: online, interface: "Wi-Fi", vpnActive: false, unasReachable: nil))
    }
    static let hot = Room.Reason(what: "heat", text: "hot, so macOS is slowing it down"), swap = Room.Reason(what: "swap", text: "swapping 45 MB a second")

    /// The words the panel and the main window use too (AppUITests has the other half). The data keeps `tight`, which scripts read.
    @Test func roomIsCalledTheSameEverywhere() async throws {
        #expect([Room.Answer.yes, .tight, .no, .unknown].map(\.word) == ["Yes", "Limited", "No", "Unknown"])
        for a in [Room.Answer.yes, .tight, .no, .unknown] { let m = Self.mac(a, a == .yes ? [] : [Self.hot]), w = "room for another agent: " + a.word.lowercased()
            #expect(Say.words(Say.verdict(m)).hasPrefix(a.word.lowercased()) && Say.macLine(m).contains(w) && Say.hostLine(m).lowercased().contains(w), "\(a)")
        }
        let r = try await Rig(); defer { r.done() }; await r.fill(); #expect(await r.ask("now").text.contains("room for another agent: yes"))
    }
    @Test func fitSaysYesTightOrNoAndWhy() {
        #expect(Say.fitRow(Self.mac(.yes), wantGB: 0).1.hasPrefix("Mini: yes. 40 GB free, 25 GB usable"))
        let t = Say.fitRow(Self.mac(.tight, [Self.swap, Self.hot]), wantGB: 0); #expect(t.0 == 1 && t.1.hasPrefix("Mini: limited, swapping 45 MB a second and hot, so macOS"))
        let d = Say.fitRow(Self.mac(.tight, [Self.swap], free: 3), wantGB: 0); #expect(d.2 == .no && d.3 == ["the startup disk is 12 GB below its minimum of 15 GB"])
        #expect(Say.verdict(Self.mac(.yes), wantGB: 30).answer == .no); #expect(Say.verdict(Self.mac(.yes, online: false)).why == ["it is offline"])
        let old = Say.fitRow(Self.mac(nil), wantGB: 0); #expect(old.2 == .yes && old.1.contains("older version"))
        #expect(Say.fitRow(Self.mac(.unknown, [.init(what: "memory", text: "memory pressure could not be read")]), wantGB: 0).0 == 2)
    }
    @Test func aReadOnlyDestinationRulesOutAMacEvenWithoutStartupSpace() async throws {
        let r = try await Rig(); defer { r.done() }
        var ssd = World.drive("ssd", "SSD", .external, free: 100); ssd.readOnly = true
        r.w.drives[0].spaceKnown = false; r.w.drives.append(ssd); await r.fill()
        let a = await r.ask("fit", ["drive": "SSD", "disk_gb": 40, "on": "pro"])
        #expect(a.text.contains("Pro: no") && a.facts.first?.values["answer"] == "no" && a.facts.first?.values["fits"] == false)
        let m = await r.hub.me(); #expect(Say.fitRow(m, to: (ssd, "SSD", 0, true)).0 == 3)
    }
    @Test func driveFactsSayWhetherWritesArePossible() {
        var d = World.drive("ssd", "SSD", .external, free: 100)
        for status in [true, false, nil] as [Bool?] {
            d.readOnly = status
            let line = Say.driveLine(d, on: "Mini"), fact = Say.fact(d, on: Self.mac(.yes), me: "mini")
            #expect(fact.values["read_only"] == (status.map(JSONValue.bool) ?? .null))
            #expect(line.contains("Read-only") == (status == true) && line.contains("Write access unknown") == (status == nil))
        }
    }
    @Test func anOverloadNamesItsCause() throws {
        func mac(_ load: Double, _ change: (inout MacReadings) -> Void) -> MacSnapshot { var m = Self.mac(.no, [.init(what: "processor", text: "about 79 jobs for every core")], change); m.host!.load1 = load; return m }
        var sim = ProgramUse(name: "iOS Simulator", cpuPercent: 610, memoryBytes: nil, gpuPercent: nil); sim.processes = 1100; sim.startedAt = Date().addingTimeInterval(-60)
        var m = mac(790) { $0.others = [sim] }; #expect(m.overloadedBy == "iOS Simulator, starting"); #expect(Say.hostLine(m).contains("Overloaded, mostly by iOS Simulator, starting.") && Say.macLine(m).contains("overloaded mostly by iOS Simulator, starting") && Say.fact(m, me: "x").values["overloaded_by"] == .string("iOS Simulator, starting") && Say.breakdown(m).joined().contains("iOS Simulator\", starting"), "\(Say.breakdown(m))")
        m.state = .lastKnown; #expect(Say.hostLine(m).contains("mostly by iOS Simulator, starting") && Say.macLine(m).contains("overloaded, mostly by iOS Simulator, starting"))
        #expect(mac(5) { $0.others = [sim] }.overloadedBy == "iOS Simulator, starting", "the Mac's own verdict, not the load"); m = mac(790) { $0.others = [sim] }; m.host!.readings!.room = Room(answer: .tight, reasons: [], since: Date()); #expect(m.overloadedBy == nil && Say.fact(m, me: "x").values["load"] == "busy"); #expect(mac(790) { _ in }.overloadedBy == nil)
        sim.startedAt = Date().addingTimeInterval(-3600); #expect(mac(790) { $0.others = [sim] }.overloadedBy == "iOS Simulator")
        sim.cpuKnown = false; sim.cpuPercent = 0; #expect(mac(790) { $0.others = [sim] }.overloadedBy == nil, "only counted, and not new: no claim"); sim.startedAt = Date(); #expect(mac(790) { $0.others = [sim] }.overloadedBy == "iOS Simulator, starting")
        let old = try JSONDecoder().decode(ProgramUse.self, from: Data(#"{"name":"x","cpuPercent":3}"#.utf8)); #expect(old.processes == nil && old.cpuKnown == nil && !old.isStarting(at: Date()))
    }
    @Test func unknownSpaceIsNeverAFigure() async throws {
        let r = try await Rig(); defer { r.done() }; var ssd = World.drive("ssd", "SSD", .external, free: 90); ssd.spaceKnown = false; r.w.drives[0].spaceKnown = false; r.w.drives.append(ssd); await r.fill(); await r.hub.record()
        let me = await r.hub.me(); try #require(me.drives.count == 2); let f = Say.fact(me.drives[1], on: me, me: "pro"); #expect(f.values["free_gb"] == .null && f.values["spare_gb"] == .null && f.health == .unknown); #expect(Say.verdict(me).why == ["startup disk space unknown"] && Say.hostLine(me).contains("Startup disk free space unknown"))
        #expect(await r.ask("wait", ["what": "drive", "id": "SSD", "up_to_s": 1]).error?.code == .notMet); #expect(await !r.hub.isMet(.init(kind: .drive, id: "ssd"), since: .distantPast)); #expect(try await r.hub.seenDrives().isEmpty)
        #expect(try await r.ctx.db.points("disk/pro/ssd", from: Date().addingTimeInterval(-60), to: Date()).allSatisfy { $0.value == nil })
        r.w.drives[1].spaceKnown = nil; await r.hub.refreshDrives(); #expect(await r.ask("wait", ["what": "drive", "id": "SSD", "up_to_s": 1]).error == nil)
    }
    @Test func aFailedListStopsNothingAndNobody() async throws {
        let r = try await Rig(); defer { r.done() }; let a = AgentRun(id: "a", pid: 4, tool: "claude", host: "T3", project: "Shop", startedAt: nil, cpuPercent: 0, busy: true); var b = a; b.id = "b"; b.busy = false
        r.w.agents = [a, b]; await r.fill(); let events = await r.hub.fleet().events.count
        r.w.noList = true; await r.hub.refreshAgents(); await r.hub.refreshDrives(); var me = await r.hub.me(); #expect(me.agents.count == 2 && me.drives.count == 1 && me.state == .lastKnown && me.why?.contains("macOS did not give the list") == true)
        r.w.noList = false; r.w.scan = AgentScan(runs: [b], complete: false); await r.hub.refreshAgents(); #expect(await r.hub.me().agents.contains { $0.busy }, "one that could not be checked is not called idle")
        r.w.scan = AgentScan(runs: [a], complete: false); await r.hub.refreshAgents(); me = await r.hub.me(); #expect(Set(me.agents.map(\.id)) == ["a", "b"] && me.agents.filter(\.busy).map(\.id) == ["a"])
        #expect(await r.hub.fleet().events.count == events); #expect(await r.hub.workEnded == nil)
        r.w.scan = AgentScan(runs: []); await r.hub.refreshAgents(); #expect(await r.hub.fleet().events.count == events + 2); #expect(await r.hub.workEnded != nil)
    }
    @Test func waitingAndQuietAreNotWorking() async throws {
        let r = try await Rig(); defer { r.done() }; func run(_ id: String, _ busy: Bool, waiting: Bool? = nil, quiet: Double? = nil) -> AgentRun { var a = AgentRun(id: id, pid: 4, tool: "claude", host: "T3", project: nil, startedAt: nil, cpuPercent: 0, busy: busy); a.load = AgentLoad(waiting: waiting, quietSeconds: quiet); return a }
        r.w.agents = [run("a", true), run("b", true, waiting: true, quiet: 700), run("c", true, quiet: 700), run("d", false)]; await r.fill(); let me = await r.hub.me()
        #expect(me.agents.filter(\.isWorking).map(\.id) == ["a"] && me.agents.filter(\.needsTheMac).map(\.id) == ["a", "c"]); #expect(Say.macLine(me).contains("1 agent working") && Say.fact(me, me: "pro").values["agents_working"] == .number(1))
    }
    /// A look at this Mac has a few seconds. If it waited behind every build, a busy Mac would be shown as one that does not answer.
    @Test func aBusyMacStillLooksAtItself() async throws {
        let r = try await Rig(); defer { r.done() }; await Task.detached(priority: .background) { await r.hub.refreshDrives() }.value; #expect(r.w.turn.rawValue >= QOS_CLASS_USER_INITIATED.rawValue)
    }
    @Test func aFailedReadDatesTheValueAtOnce() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); #expect(await r.hub.me().state == .live)
        // The reset must come after a first look, however busy this Mac is.
        for wait in [1.0, 5, 30, 120] {
            let reset = Date().addingTimeInterval(wait); var a = AccountUsage(id: "claude/1", provider: .claude, displayName: "W", limits: .init([.init(id: "w", title: "Week", usedPercent: 40, resetsAt: reset, durationSeconds: nil)], state: .live, at: Date(), source: "t", why: nil)); a.signedInOn = ["pro"]
            r.w.accounts = [a]; await r.hub.refreshAccounts(); let state = await r.hub.fleet().accounts.first?.limits.state
            if Date() >= reset, wait < 120 { continue }; #expect(state == .live)
            try await Task.sleep(for: .seconds(max(0, reset.timeIntervalSinceNow) + 0.1)); #expect(await r.hub.fleet().accounts.first?.limits.state == .lastKnown, "reset since it was read"); break
        }
        r.w.noList = true; await r.hub.refreshDrives(); let me = await r.hub.me(); #expect(me.state == .lastKnown && me.drives.count == 1 && me.why?.contains("drives") == true); #expect(await !r.hub.isMet(.init(kind: .drive, id: "int"), since: .distantPast))
        r.w.noList = false; await r.hub.refreshDrives(); #expect(await r.hub.me().state == .live)
    }
    @Test func onlyTheStartupDiskDecides() async throws {
        var archive = World.drive("arc", "Archive", .internal, free: 115); archive.mountPath = "/Volumes/Archive"
        let main = World.drive("main", "Main", .internal, free: 17)
        for d in [[archive, main], [main, archive]] {
            var m = Self.mac(.yes); m.drives = d; #expect(Say.fitRow(m, wantGB: 8).2 == .no && Say.fitRow(m, wantGB: 0).2 == .yes && Say.hostLine(m).contains("Startup disk 17 GB free"))
        }
        for d in [[archive], [], [main, main]] {
            var m = Self.mac(.yes); m.drives = d; let r = Say.fitRow(m, wantGB: 0); #expect(r.0 == 2 && r.1 == "Mini: unknown, startup disk space unknown." && r.3 == ["startup disk space unknown"]); #expect(Say.fact(m, me: "x").values["free_gb"] == nil)
        }
        var edge = Self.mac(.yes); edge.drives = [main]; edge.drives[0].freeBytes = main.keepFreeBytes + 8_000_000_000; #expect(Say.verdict(edge, wantGB: 8).answer == .yes)
        edge.drives[0].freeBytes -= 1; #expect(Say.verdict(edge, wantGB: 8).answer == .no)
        let r = try await Rig(); defer { r.done() }; r.w.drives = [archive, main]; await r.fill()
        let f = await r.ask("fit", ["disk_gb": 8]).facts.first { $0.id == "pro" }; #expect(f?.values["answer"] == "no" && f?.values["fits"] == false && f?.values["spare_gb"] == 2)
        r.w.drives = [archive]; await r.hub.refreshDrives(); let g = await r.ask("fit").facts.first { $0.id == "pro" }; #expect(g?.values["answer"] == "unknown" && g?.values["fits"] == .null && g?.values["spare_gb"] == nil)
    }
    @Test func whatIsNotKnownIsNeverAYes() {
        var old = Self.mac(nil); old.host!.memoryPressure = "unknown"; #expect(Say.verdict(old).answer == .unknown && Say.fact(old, me: "x").health == .unknown)
        var m = Self.mac(.tight, [Self.hot]); m.drives = []; #expect(Say.verdict(m).answer == .unknown); m.network!.online = false; #expect(Say.verdict(m).answer == .no, "a no needs nothing else"); #expect(Say.fact(Self.mac(.tight, [Self.hot]), me: "x").health == .warning && Say.fact(Self.mac(.yes), me: "x").health == .ok)
    }
    @Test func theDriveTheJobWritesToIsChecked() async throws {
        let r = try await Rig(); defer { r.done() }; var ssd = World.drive("d1", "Scratch", .external, free: 40); ssd.readOnly = false; ssd.keepFreeBytes = 10_000_000_000
        r.w.drives = [World.drive("int", "Main", .internal, free: 20), ssd]; await r.fill()
        func ask(_ gb: JSONValue, _ drive: JSONValue = "Scratch") async -> (JSONValue?, JSONValue?, String) { let a = await r.ask("fit", ["disk_gb": gb, "drive": drive]), f = a.facts.first { $0.id == "pro" }; return (f?.values["answer"], f?.values["after_bytes"], a.error?.message ?? a.text) }
        let a = await ask(8); #expect(a.0 != "no" && a.1 == 22_000_000_000 && a.2.contains("Drive \"Scratch\": 40 GB free, 22 GB above its minimum afterwards."), "\(a)"); #expect(await ask(30).0 != "no", "exactly the minimum left"); let over = await ask("30.000000001"); #expect(over.0 == "no" && over.1 == -1); #expect(await ask(8, "nope").2.contains("No drive called"))
        r.w.drives[1].readOnly = true; #expect(await ask(8).2.contains("can only be read")); r.w.drives[1].readOnly = false; r.w.drives[1].spaceKnown = false; #expect(await ask(8).0 == "unknown"); r.w.drives[1].spaceKnown = nil; r.w.drives[0].freeBytes = 14_000_000_000; let low = await ask(8); #expect(low.0 == "no" && low.2.contains("the startup disk is"))
        for bad in ["eight", -1] as [JSONValue] { #expect(await r.ask("fit", ["disk_gb": bad]).error?.code == .usage) }
    }
    @Test func fitGoesThroughTheRouter() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [Self.mac(.tight, [Self.hot])]; await r.fill()
        let a = await r.ask("fit"); #expect(a.text.contains("Mini: limited, hot") && a.facts.first { $0.id == "mini" }?.values["answer"] == "tight" && a.facts.first { $0.id == "mini" }?.values["fits"] == .null, "tight is no promise")
    }
    @Test func aJobIsOnlyOfferedWhereItCanRun() async throws {
        let now = Date(); func checks(_ no: String? = nil, old: Double = 0, ids: [String]? = ["com.apple.CoreSimulator.SimRuntime.iOS-27-2"]) -> [CanCheck] {
            ["xcode", "licence", "first-launch", "simulators"].map { var c = CanCheck("xcode", $0, $0, $0 == no ? .no : .yes, "x", at: now.addingTimeInterval(-old), from: "helper"); if $0 == "simulators" { c.ids = ids }; return c } }
        func row(_ a: Room.Answer, _ c: [CanCheck]?, _ j: Say.Job, _ change: (inout MacReadings) -> Void = { _ in }) -> (Int, String, Room.Answer, [String]) { var m = Self.mac(a, a == .yes ? [] : [Self.hot], change); m.drives = [World.drive("int", "Macintosh HD", .internal, free: 60)]; m.can = c; return Say.fitRow(m, wantGB: 8, job: j, now: now) }
        #expect(row(.yes, checks(), .build).2 == .yes && row(.tight, checks(), .build).2 == .tight); #expect(row(.yes, checks("xcode"), .build).2 == .no && row(.yes, checks("licence"), .xcode).3 == ["the Xcode licence is not accepted"] && row(.yes, checks("first-launch"), .build).2 == .no)
        #expect(row(.tight, checks(), .build).0 < row(.yes, checks("xcode"), .build).0); #expect(row(.yes, nil, .build).2 == .unknown && row(.yes, checks(old: 700), .build).2 == .unknown && row(.yes, Array(checks().prefix(2)), .build).2 == .unknown); #expect(row(.no, nil, .build).2 == .no)
        #expect(row(.yes, checks(ids: ["com.apple.CoreSimulator.SimRuntime.watchOS-27-2"]), .simulator).2 == .no && row(.yes, checks(ids: ["com.apple.CoreSimulator.SimRuntime.watchOS-27-2"]), .build).2 == .yes && row(.yes, checks(ids: nil), .simulator).2 == .unknown)
        #expect(row(.yes, checks(), .build) { $0.simulatorStartedAt = now.addingTimeInterval(-30) }.3 == ["a simulator is starting"])
        var old = Self.mac(nil); old.host?.memoryPressure = "critical"; #expect(Say.verdict(old).answer == .no)
        let r = try await Rig(); defer { r.done() }; await r.fill(); let good = checks(); await r.hub.works.use { good }; await r.hub.works.refresh(r.hub); #expect(await r.ask("fit", ["for": "machine-learning"]).text.contains("Only capacity checked")); #expect(await r.ask("fit", ["for": "ios-build"]).text.contains("on the Mac that runs it"))
    }
    @Test func aFailedReadingIsCalledUnknown() {
        let l = Say.full(MacFull(Self.mac(.yes) { $0.memoryFreePercent = 70 })).joined(separator: "\n")
        #expect(l.contains("performance cores unknown") && l.contains("GPU unknown") && l.contains("swapping unknown") && l.contains("Heat unknown") && l.contains("about unknown available") && !l.contains("70%"), "the kernel's level is not what a job can have: \(l)")
    }
    @Test func theBreakdownNamesTheBiggestAndNeverSaysKill() async throws {
        var a = AgentRun(id: "a", pid: 4, tool: "claude", host: "T3 Code", project: "Shop", startedAt: nil, cpuPercent: 310, busy: true); a.load = AgentLoad(memoryBytes: 4_000_000_000, gpuPercent: nil, processes: 12, mostly: "swift-frontend", quietSeconds: 1320)
        let b = AgentRun(id: "b", pid: 5, tool: "codex", host: "SSH", project: nil, startedAt: nil, cpuPercent: 5, busy: true)
        let m = Self.mac(.tight, [.init(what: "processor", text: "performance cores 91% busy")], agents: [b, a]) {
            $0.leftBehind = [LeftBehind(pid: 9, name: "node\nkill 1", kind: "server", tool: "claude", project: nil, startedAt: Date(), agentEndedAt: Date(), memoryBytes: 1_200_000_000, cpuPercent: 0, ports: [3000])]; $0.unread = ["graphics"] }
        let r = try await Rig(); defer { r.done() }; r.w.peers = [m]; await r.fill()
        let t = await r.ask("show", ["topic": "macs", "id": "mini"]).text
        #expect(t.contains("Biggest user of the processor: Claude in T3 Code") && t.contains("mostly \"swift-frontend\"") && t.contains("quiet for 22 min") && t.contains("use unknown") && t.contains("on port 3000") && t.contains("Could not be read: ") && t.contains("graphics use"))
        #expect(t.contains("Leave what you did not start running")); #expect(!t.contains("node\nkill")); #expect(t.contains("Reason: performance cores 91% busy.") && !t.contains("more row"), "all of it, for the one Mac that was named")
        #expect(await r.ask("show", ["topic": "macs"]).text.contains("room for another agent: limited, performance cores 91% busy"))
        let facts = await r.hub.facts(); #expect(facts.macs.last?.host?.readings?.leftBehind == nil && facts.macs.last?.host?.readings?.room?.answer == .tight)
    }
    @Test func graphRowsAreThinned() {
        /// Whether the second of two readings is written.
        func keep(_ v: Double?, _ last: Double?, _ age: Double) -> Bool { var r = Recorder(); let t = Date(); r.put("gpu/a", last, at: t, src: "", step: 5, still: RoomSeries.still); r.put("gpu/a", v, at: t + age, src: "", step: 5, still: RoomSeries.still); return r.waiting.rows.count == 2 }
        #expect(!keep(42, 40, 60)); #expect(keep(46, 40, 60)); #expect(keep(40, 40, 301)); #expect(keep(nil, 40, 60)); #expect(!keep(nil, nil, 900))
        #expect(RoomSeries.rows(Self.mac(nil)) == nil); #expect(RoomSeries.rows(Self.mac(.tight))?.first { $0.name == "room/mini" }?.value == 1); #expect(RoomSeries.rows(Self.mac(.unknown))?.last?.value == nil)
    }
    @Test func olderAndNewerMacsUnderstandEachOther() throws {
        let new = try Wire.encoder().encode(Self.mac(.tight, [Self.hot])); var s = String(decoding: new, as: UTF8.self)
        #expect(try Wire.decoder().decode(MacSnapshot.self, from: new).host?.readings?.room?.answer == .tight)
        s = s.replacingOccurrences(of: "\"tight\"", with: "\"later-word\""); #expect(try Wire.decoder().decode(MacSnapshot.self, from: Data(s.utf8)).host?.readings?.room?.answer == .unknown)
        #expect(try Wire.decoder().decode(MacSnapshot.self, from: Wire.encoder().encode(Self.mac(nil))).host?.readings == nil)
    }
}
