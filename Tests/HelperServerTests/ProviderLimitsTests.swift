import Foundation
import HelperCore
import Testing
@testable import HelperServer

struct ProviderLimitsTests {
    @Test func crossVersionAndRedactedSnapshots() throws {
        let old = MacSnapshot(id: "test", title: "Air")
        let decoded = try Wire.decoder().decode(MacSnapshot.self, from: Wire.encoder().encode(old))
        #expect(decoded.allowances == nil)
        var mac = old
        mac.allowances = [.init(product: "muse", source: "cli", plan: "Max")]
        let f = FleetSnapshot(me: "test", macs: [mac], accounts: [], needs: [], events: [])
        let next = try Wire.decoder().decode(FleetSnapshot.self, from: Wire.encoder().encode(f))
        #expect(next.macs.first?.allowances == mac.allowances)
        #expect(Hub.forAnyReader(next).macs.first?.allowances == nil)
    }

    @Test func showUsageDoesNotAdvertiseExpiredOrOfflineLimits() throws {
        let now = Date(), reset = now.addingTimeInterval(5)
        let window = LimitWindow(id: "weekly", title: "Weekly", usedPercent: 24, resetsAt: reset, durationSeconds: 604800)
        var mac = MacSnapshot(id: "test", title: "Air")
        mac.allowances = [.init(product: "grok", source: "cli", checkedAt: now, windows: [window])]
        let line = try #require(Router.providerLimits([mac], now: now).first)
        #expect(line.line.contains("24% used") && line.line.contains("Grok Build"))
        #expect(Router.providerLimits([mac], now: reset).first?.line.contains("24%") == false)
        mac.state = .lastKnown
        #expect(Router.providerLimits([mac], now: now).first?.line.contains("24%") == false)
    }
}
