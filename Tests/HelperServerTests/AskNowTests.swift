import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// "Live" for somebody who will only take live: that Mac is asked at that moment, and its age is said when it does not answer.
@Suite struct AskNowTests {
    private func mini(_ age: Double, state: Freshness = .live) -> MacSnapshot { MacSnapshot(id: "mini", title: "Mini", takenAt: Date(timeIntervalSinceNow: -age), state: state) }

    @Test func aNamedMacIsAskedAtThatMoment() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [mini(170)]; await r.fill()
        let light = await r.ask("show", ["topic": "macs", "mac": "mini"]); #expect(light.error == nil && light.facts.first?.ageSeconds ?? 0 >= 170 && light.text.contains("read 3 min ago"), "the age is always there: \(light.text)")
        await r.hub.forgetHeard(); r.w.peers = [mini(2)]
        let now = await r.ask("show", ["topic": "macs", "mac": "mini", "require_live": true]); #expect(now.error == nil && now.facts.first?.state == .live && now.facts.first?.ageSeconds ?? 99 < 10, "\(now.text)")
        // It stops answering.
        await r.hub.forgetHeard(); r.w.peers = [mini(172, state: .lastKnown)]
        let none = await r.ask("show", ["topic": "macs", "mac": "Mini", "require_live": true]); #expect(none.error?.code == .stale && none.error?.message.contains("did not answer just now. Its last reading is 3 min old.") == true, "\(none)")
        let still = await r.ask("show", ["topic": "macs", "mac": "mini"]); #expect(still.error == nil && still.facts.first?.state == .lastKnown)
    }
    @Test func oneHeardAMomentAgoIsNotAskedAgain() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [mini(1)]; await r.fill(); r.w.peers = []
        for _ in 0..<3 { #expect(await r.ask("snapshot", ["scope": "fleet", "require_live": true]).error == nil) }
        #expect(await r.hub.fleet().macs.last?.state == .live); #expect(await r.hub.askNow(["mini"]).isEmpty)
        await r.hub.forgetHeard(); #expect(await r.hub.askNow(["mini"]) == ["mini"]); #expect(await r.hub.fleet().macs.last?.state == .lastKnown)
    }
    @Test func thisMacNeedsNobodyElse() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.forgetHeard(); r.w.snapshotDelay = 5; let t = Date()
        #expect(await r.ask("show", ["topic": "drives", "mac": "pro", "require_live": true]).error == nil); #expect(Date().timeIntervalSince(t) < 3)
    }
}
