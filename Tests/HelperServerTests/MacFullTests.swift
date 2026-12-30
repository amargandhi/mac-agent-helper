import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// `show macs <mac>`: everything read of one Mac, in one answer.
struct MacFullTests {
    static func rich(_ now: Date = Date()) -> MacSnapshot {
        var a = AgentRun(id: "a", pid: 4, tool: "claude", host: "T3 Code", project: "Shop", startedAt: nil, cpuPercent: 310, busy: true); a.load = AgentLoad(memoryBytes: 4_000_000_000, gpuPercent: 12, processes: 12, mostly: "swift-frontend")
        let b = AgentRun(id: "b", pid: 5, tool: "codex", host: "SSH", project: nil, startedAt: nil, cpuPercent: 5, busy: true)
        var m = RoomWordsTests.mac(.tight, [.init(what: "processor", text: "about 1.9 jobs for every core", said: Said("room.queue", .decimal(1.9)))], free: 20, id: "mini", agents: [b, a]) {
            $0.at = now.addingTimeInterval(-6); $0.room!.since = now.addingTimeInterval(-300); $0.room!.more = [.init(what: "power", text: "Low Power Mode is on", said: Said("room.power"))]
            $0.performanceCorePercent = 91; $0.efficiencyCorePercent = 60; $0.gpuPercent = 100; $0.gpuMemoryBytes = 2_000_000_000; $0.memoryFreePercent = 67; $0.memoryAvailableBytes = 4_200_000_000; $0.performanceCores = 8; $0.efficiencyCores = 2; $0.everySeconds = 15; $0.diskWatched = true
            $0.swapBytesPerSecond = 0; $0.swapUsedBytes = 3_000_000_000; $0.compressedBytes = 5_000_000_000; $0.heat = "warm"; $0.temperatureC = 71; $0.lowPower = true; $0.diskWaitMS = 1.2; $0.diskBytesPerSecond = 40e6; $0.openFilesPercent = 4; $0.processesPercent = 12; $0.simulators = 1
            $0.others = [.init(name: "Xcode", cpuPercent: 38, memoryBytes: 5_200_000_000, gpuPercent: 4)]
        }
        m.host!.load1 = 19; m.host!.cpuPercent = 85; m.osVersion = "macOS 27.2"; m.model = "Mac mini"; m.modelCode = "Mac16,10"; m.spec = MacSpec(mac: "mini", from: now); m.spec!.chip = "Apple M4"; m.spec!.memoryBytes = 16_000_000_000
        m.network!.connection = Connection(.wifi, signal: .strong); return m
    }
    @Test func anAgentCanJudgeItsOwnJob() async throws {
        let now = Date(), x = MacFull(Self.rich(now), now: now)
        #expect(x.verdict.answer == "tight" && x.verdict.reasons.map(\.code) == ["room.queue", "room.power"] && x.verdict.stoodSeconds == 300 && x.verdict.overloaded == false && x.read.state == "live" && x.read.ageSeconds == 6 && x.read.everySeconds == 15)
        #expect(x.hardware.chip == "Apple M4" && x.hardware.cores == 10 && x.hardware.performanceCores == 8 && x.hardware.efficiencyCores == 2 && x.cpu.wholePercent == 85 && x.cpu.loadPerCore == 1.9)
        #expect(x.memory.totalBytes == 16_000_000_000 && x.memory.availableBytes == 4_200_000_000 && x.memory.availableIsEstimate && x.memory.pressure == "normal" && x.gpu.percent == 100)
        #expect(x.disk.freeBytes == 20_000_000_000 && x.disk.usableBytes == 5_000_000_000 && x.disk.minimumBytes == 15_000_000_000 && x.disk.isFilling == false && x.missing.isEmpty, "\(x.missing)")
        #expect(x.agents.map(\.shared) == [nil, true] && x.agents.map(\.state) == ["working", "working"] && x.agents[1].cpuPercent == nil && x.programs.map(\.name) == ["Xcode"])
        let r = try await Rig(); defer { r.done() }; r.w.peers = [Self.rich(now)]; await r.fill()
        let a = await r.ask("show", ["topic": "macs", "id": "mini"]), t = a.text
        for part in ["Reason: about 1.9 jobs for every core (room.queue).", "Low Power Mode is on (room.power)", "8 performance, 2 efficiency", "Load 19.0, 1.9 for every core", "about 4.2 GB available (estimate)", "GPU 100%", "5.0 GB usable above it", "It is not filling", "71°C", "shares a program with another chat", "Xcode", "every 15 s"] { #expect(t.contains(part), "\(part) in \(t)") }
        #expect(!t.contains("more row") && !t.contains("67%") && t.split(separator: "\n").allSatisfy { $0.count <= 330 }, "whole, in short lines: \(t)")
        let machine = try Wire.decode(MacFull.self, from: #require(a.data?["machine"])); #expect(machine.verdict.answer == "tight" && machine.memory.availableBytes == 4_200_000_000); #expect(a.data?["agents"].map { if case .array(let l) = $0 { l.count } else { 0 } } == 2 && a.data?["readings"]?["memoryFreePercent"]?.double == 67, "what was there before is still there")
    }
    @Test func fullGraphicsChangeNothing() { var m = Self.rich(); m.host!.readings!.room = Room(answer: .yes, reasons: [], since: Date()); #expect(m.readiness.answer == .yes && MacFull(m).gpu.percent == 100 && MacFull(m).verdict.reasons.isEmpty) }
    /// Not there because macOS did not say, not there yet, from before, and never looked at are four different things.
    @Test func whatIsMissingSaysWhy() {
        func why(_ m: MacSnapshot) -> [String: String] { Dictionary(MacFull(m).missing.map { ($0.what, $0.why) }) { a, _ in a } }
        var m = Self.rich(); m.host!.readings!.gpuPercent = nil; m.host!.readings!.temperatureC = nil; m.host!.readings!.diskWatched = false; m.host!.readings!.unread = ["graphics", "programs"]; m.host!.unread = ["battery"]
        var w = why(m); #expect(w["graphics use"] == "unavailable" && w["temperature"] == "not_read" && w["disk forecast"] == "warming_up" && w["programs"] == "stale" && w["battery"] == "unavailable" && w["swap rate"] == nil, "\(w)")
        m = Self.rich(); m.host!.readings!.warming = true; m.host!.readings!.performanceCorePercent = nil; m.host!.readings!.swapBytesPerSecond = nil; w = why(m); #expect(w["performance core use"] == "warming_up" && w["swap rate"] == "warming_up")
        m.host!.readings!.unread = ["core kinds"]; #expect(why(m)["performance core use"] == "unavailable")
        m = Self.rich(); m.state = .lastKnown; m.takenAt = Date().addingTimeInterval(-7200); m.host!.readings!.at = m.takenAt; w = why(m); let x = MacFull(m); #expect(w["current readings"] == "stale" && x.read.state == "stale" && x.verdict.answer == "unknown" && x.verdict.overloaded == nil); #expect(Say.full(x).joined().contains("this was then and not now"))
        let old = RoomWordsTests.mac(nil); w = why(old); #expect(w["available memory"] == "not_read" && w["graphics use"] == "not_read" && MacFull(old).verdict.answer == "yes")
        var none = Self.rich(); none.host = nil; #expect(why(none) == ["all": "warming_up"] && MacFull(none).verdict.answer == "unknown" && Say.full(MacFull(none)).joined().contains("unknown") == false)
    }
    @Test func nothingPrivateIsInIt() async throws {
        let r = try await Rig(); defer { r.done() }; var m = Self.rich(); m.agents[0].project = "sam@example.com"; m.agents[1].product = "sam@example.com"
        m.accounts = [AccountUsage(id: "claude/1", provider: .claude, email: "sam@example.com", organisation: "Studio Secret", displayName: "sam@example.com", limits: .unknown("", source: "t"))]
        m.needs = [NeedItem(id: "n", mac: "mini", text: "The title of a chat", by: "claude", ref: nil, createdAt: Date())]; m.host!.readings!.others![0].name = "tool --token abc sam@example.com"
        r.w.peers = [m]; await r.fill(); let a = await r.ask("show", ["topic": "macs", "id": "mini"]), machine = String(decoding: try Wire.encoder().encode(#require(a.data?["machine"])), as: UTF8.self)
        for secret in ["@example", "Studio Secret", "The title of a chat"] { #expect(!machine.contains(secret), "\(secret)") }
        for secret in ["Studio Secret", "The title of a chat"] { #expect(!a.text.contains(secret), "\(secret)") }
    }
    @Test func showAndFitNameItWhereThereIsRoom() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let now = await r.ask("now").text, fit = await r.ask("fit").text
        #expect(now.contains("MacAgentHelper show macs pro") && now.count <= Router.nowRoom); #expect(fit.contains("MacAgentHelper show macs pro") && fit.count <= 1140)
        var f = await r.hub.fleet(); f.macs[0].proxy?.state = .failed; for i in 0..<9 { var d = World.drive("d\(i)", "A drive with a long name \(i)", .external, free: 1); d.label = nil; f.macs[0].drives.append(d) }
        let full = Router.today(f, note: nil).text; #expect(!full.contains("show macs pro") && full.count <= Router.nowRoom, "it takes the place of no warning")
    }
    /// The same Mac is told alike to people and to agents, whatever stops it.
    @Test func theDiskMinimumIsTheSameAnswerForAgents() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.drives[0].freeBytes = 3_000_000_000; await r.fill(); let me = await r.hub.me()
        #expect(me.readiness.answer == .no && Say.verdict(me).answer == .no && Say.roomCodes(me).answer == .no && Say.roomCodes(me).why == ["disk_space"]); #expect(FleetAnswer(await r.hub.fleet()).macs[0].room == "no")
        #expect(await r.ask("now").text.contains("room for another agent: no, the startup disk is 12 GB below its minimum of 15 GB")); #expect(await r.ask("fit").facts.first { $0.id == "pro" }?.values["answer"] == "no")
        #expect(MacFull(me).disk.belowMinimumBytes == 12_000_000_000 && MacFull(me).disk.usableBytes == 0)
    }
}
