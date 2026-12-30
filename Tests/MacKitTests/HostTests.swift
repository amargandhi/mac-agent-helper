import Foundation
import Testing
import HelperCore
@testable import MacKit

struct HostTests {
    private func engine() throws -> MacEngine {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mackit-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return MacEngine(HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: ":memory:")))
    }
    private let ticks: [[UInt32]] = [[100, 0, 100, 0], [0, 0, 0, 0]]
    private func raw(_ change: (inout RawLook) -> Void = { _ in }) -> RawLook {
        var r = RawLook(); r.sinceStart = Sensors.sinceStart(); r.awake = 100; r.cores = [[150, 0, 150, 0], [100, 0, 0, 0]]
        r.pressure = "normal"; r.load1 = 3; r.memoryUsedPercent = 61.5; r.battery = .init(onBattery: true, percent: 80); change(&r); return r
    }

    @Test func theModelCodeIsApplesOwn() async throws {
        let code = try #require(await engine().modelCode()); #expect(code.wholeMatch(of: #/[A-Za-z]+\d+,\d+/#) != nil, "\(code)")
    }
    @Test func oneLookGivesEveryFigure() {
        let s = HostReader.stats(raw(), before: ticks, idle: 4)
        #expect(s.cpuPercent == 75 && s.load1 == 3 && s.memoryUsedPercent == 61.5 && s.onBattery && s.batteryPercent == 80 && s.ownerIdleSeconds == 4)
        #expect(s.unread == nil && s.knownCPU == 75 && s.knownOnBattery == true)
    }
    @Test func aFailedReadIsUnknownNeverZero() {
        let s = HostReader.stats(RawLook(), before: ticks, idle: nil)
        #expect(s.unread == ["processor", "load", "memory", "battery"])
        #expect(s.knownCPU == nil && s.knownLoad == nil && s.knownMemoryUsed == nil && s.knownOnBattery == nil && s.memoryPressure == "unknown")
        #expect(s.busyWord == "unknown", "an unread load is not a quiet Mac")
        #expect(HostReader.stats(raw { $0.load1 = nil; $0.pressure = "critical" }, before: nil, idle: nil).busyWord == "overloaded")
    }
    @Test func anOlderVersionsAnswerStillReads() throws {
        let old = #"{"cpuPercent":12.5,"load1":2,"cores":10,"memoryUsedPercent":40,"memoryPressure":"normal","onBattery":false}"#
        let s = try Wire.decoder().decode(HostStats.self, from: Data(old.utf8)); #expect(s.unread == nil && s.knownCPU == 12.5 && s.busyWord == "quiet")
        let whole = HostReader.stats(raw(), before: ticks, idle: nil)
        #expect(!String(decoding: try Wire.encoder().encode(whole), as: UTF8.self).contains("unread"), "nothing new is sent when everything was read")
        let gap = HostReader.stats(RawLook(), before: nil, idle: nil)
        #expect(try Wire.decoder().decode(HostStats.self, from: Wire.encoder().encode(gap)) == gap)
    }
    @Test func askersCloseTogetherShareOneLook() async throws {
        let e = try engine()
        let all = await withTaskGroup(of: HostStats.self) { g in for _ in 0..<8 { g.addTask { await e.host() } }; return await g.reduce(into: []) { $0.append($1) } }
        #expect(Set(all).count == 1); #expect(all[0].knownCPU != nil, "the first answer has a processor figure too")
        #expect(await e.host() == all[0])
        // An old look, as after a sleep, is not used again.
        let stale = await e.take(raw { $0.sinceStart -= 4000; $0.load1 = 77 }, before: ticks, idle: nil); #expect(stale.load1 == 77)
        let now = await e.host(); #expect(now.load1 != 77 && now.knownCPU != nil)
        // Asleep for most of the last hundred seconds: the long idle before it is not what this Mac does now, so a fresh moment is measured.
        let flat = Sensors.cores()?.map { c in [c[0], c[1], c[2] &- 900_000_000, c[3]] }
        _ = await e.take(raw { $0.sinceStart = Sensors.sinceStart() - 100; $0.awake = Sensors.clocks().awake - 5; $0.cores = flat }, before: ticks, idle: nil); let woke = await e.host(); #expect(woke.knownCPU.map { $0 > 0.01 } ?? true)
    }
}
