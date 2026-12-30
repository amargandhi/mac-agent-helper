import Foundation
import Testing
import HelperCore
@testable import PowerKit

struct ConditionTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func aBatteryThatFallsWhilePluggedInIsSaid() {
        var c = ChargeTrend(); #expect(c.note(mains: true, charging: false, percent: 62, at: t0) == nil); #expect(c.note(mains: true, charging: false, percent: 62, at: t0 + 600) == nil); #expect(c.note(mains: true, charging: false, percent: 60, at: t0 + 900) == nil, "two points are not enough")
        #expect(c.note(mains: true, charging: false, percent: 59, at: t0 + 1200) == .init(since: t0 + 600, from: 62, to: 59)); #expect(c.note(mains: true, charging: false, percent: 58, at: t0 + 1500)?.to == 58)
        #expect(c.note(mains: true, charging: true, percent: 59, at: t0 + 1800) == nil, "it rises again")
    }
    /// A battery that is held at 80%, or sinks to that limit, is what the owner chose.
    @Test func aChosenLimitIsNotAWeakCharger() {
        var c = ChargeTrend(); for (i, p) in [100, 95, 90, 85, 80, 80, 79, 78, 76].enumerated() { #expect(c.note(mains: true, charging: false, percent: p, at: t0 + Double(i) * 600) == nil, "\(p)") }
        var d = ChargeTrend(); _ = d.note(mains: true, charging: true, percent: 95, at: t0); #expect(d.note(mains: true, charging: true, percent: 92, at: t0 + 60) != nil, "macOS says that it charges, and still it falls")
    }
    @Test func onBatteryOrUnknownNothingIsSaidOfTheCharger() {
        var c = ChargeTrend(); _ = c.note(mains: true, charging: false, percent: 60, at: t0); #expect(c.note(mains: false, charging: false, percent: 50, at: t0 + 60) == nil); #expect(c.note(mains: true, charging: false, percent: 49, at: t0 + 90) == nil, "what fell while unplugged does not count")
        #expect(c.note(mains: nil, charging: false, percent: 40, at: t0 + 99) == nil && c == ChargeTrend())
    }

    @Test func onlyANewerMacOSIsAnUpdate() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "condition-" + UUID().uuidString), u = root.appending(path: "Library/Preferences/com.apple.SoftwareUpdate.plist"); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["RecommendedUpdates": [["Display Name": "macOS 27.3.1", "Display Version": "27.3.1"], ["Display Name": "Command Line Tools for Xcode 27.4", "Display Version": "99"]]], format: .binary, options: 0).write(to: u)
        #expect(SlowFacts.update(root, running: .init(majorVersion: 27, minorVersion: 2, patchVersion: 0)) == "macOS 27.3.1"); #expect(SlowFacts.update(root, running: .init(majorVersion: 27, minorVersion: 3, patchVersion: 1)) == nil, "already installed"); #expect(SlowFacts.update(root, running: .init(majorVersion: 28, minorVersion: 0, patchVersion: 0)) == nil)
    }
    /// This Mac, whatever it is: it answers at once and nothing in it is impossible.
    @Test func thisMacAnswers() async {
        let w = ConditionWatch(), t = Date(), c = w.read(); #expect(Date().timeIntervalSince(t) < 2); #expect(c.restartedAt.map { $0 < Date() } == true); #expect((c.hasLid == nil) == (c.lidClosed == nil)); #expect(c.lidClosed == MacPower.lid()); #expect((c.displays ?? 0) >= (c.otherDisplays ?? 0)); _ = w.follow()
    }
}
