import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The page only draws. What it draws is tested where it is made: SensorsTests and StatsReaderTests.
@MainActor @Suite struct StatsPageTests {
    @Test func aMissingReadingIsAGapAndUnknownIsSaid() {
        var w = LiveWindow(mac: "pro"); let now = Date()
        for i in 0..<10 { var p = LivePoint(at: now.addingTimeInterval(Double(i * 2)), cpu: 50, memory: nil, gpu: nil, working: nil); p.step = 2; p.cpuC = i == 5 ? nil : 60; w.add(p) }
        let c = StatsCurve(w, \.cpuC, ink: .blue); #expect(c.runs.map(\.count) == [5, 4] && c.runs.last?.last?.x == 1 && c.isLive)
        // Read with every second reading: those between are no gap, and three missing are one.
        for i in [1, 3, 4, 9] { w = Self.without(w, i) }; #expect(StatsCurve(w, \.cpuC, ink: .blue, looks: 2).runs.map(\.count) == [2, 3])
        #expect(StatsCurve(w, \.gpuC, ink: .blue).runs.isEmpty && StatsCurve(w, \.memory, ink: .blue).runs.isEmpty)
        for t in [StatsWords.percent(nil), StatsWords.celsius(nil), StatsWords.watts(nil), StatsWords.rate(nil), StatsWords.size(nil), StatsWords.of(1, nil), StatsWords.pressure(nil), StatsWords.heat(nil)] { #expect(t == DashWords.unknown) }
        #expect(StatsWords.turns(.init(rpm: 0, most: 1)) == say("Stats.fanStill"))
    }
    private static func without(_ w: LiveWindow, _ i: Int) -> LiveWindow { var out = LiveWindow(mac: w.mac); for (n, p) in w.points.enumerated() { var p = p; if n == i { p.cpuC = nil }; out.add(p) }; return out }
    @Test func everyKeyFindsItsPage() { #expect(DashPage.allCases.count <= 10 && DashPage.extras.contains(.stats) && DashPart.stats.windowTitle == SettingsTab.stats.title) }
    @Test func thePageAsksTheOneQuestion() async throws {
        let path = NSTemporaryDirectory() + "st\(getpid()).s"; nonisolated(unsafe) var seen: [Request] = []; let lock = NSLock()
        let server = try TinyHelper(path) { r in lock.withLock { seen.append(r) }; return Answer(req: r.id, data: Wire.value(StatsSample.window("mini", Date()))) }; defer { server.stop() }
        let w = try await AppModel(socket: path).live("mini", local: false, after: 5, look: [.sensors, .programs])
        #expect(w.stats != nil); #expect(lock.withLock { seen.first?.args } == ["on": "mini", "after": 5, "wait": true, "sensors": true, "programs": true])
    }
}
