import Foundation
import Testing
import HelperCore
@testable import AppUI

@MainActor @Suite struct TailscaleSaidTests {
    @Test func aButtonOnlyWhereItHelps() {
        let app = "/Applications/Tailscale.app"
        for s in [Tailnet.State.off, .signedOut, .waiting] { #expect(TailscaleApp.offer(.init(s, app: app)) == .open); #expect(TailscaleApp.offer(.init(s)) == nil) }
        for s in [Tailnet.State.on, .starting, .unknown] { #expect(TailscaleApp.offer(.init(s, app: app)) == nil) }
        #expect(TailscaleApp.offer(.init(.absent)) == .get && TailscaleApp.offer(nil) == nil)
    }
    @Test func everyStateHasWordsAndNoneHasAnID() {
        #expect(TailscaleSaid.line(nil) == nil)
        for s in Tailnet.State.allCases { let l = TailscaleSaid.line(.init(s, app: "/x/y", copies: 1, node: "nSecret")); #expect(l?.isEmpty == false && l?.contains("Tailscale.") == false && l?.contains("nSecret") == false, "\(s)") }
        var m = MacSnapshot(id: "a", title: "A"); #expect(TailscaleSaid.way(m) == nil); m.way = .init(.tailscale, since: Date()); #expect(TailscaleSaid.way(m) != nil); m.state = .lastKnown; #expect(TailscaleSaid.way(m) == nil)
    }
    @Test func hereIsShownOnlyWhileItHolds() {
        let now = Date(); var m = MacSnapshot(id: "a", title: "A"); m.here = .init(until: now.addingTimeInterval(60), by: "owner")
        #expect(HereSaid.until(m, now: now) != nil && HereSaid.until(m, now: now.addingTimeInterval(61)) == nil)
        let c = HereSaid.choices(now); #expect(c.count == 6 && c[0] > now.addingTimeInterval(1700) && zip(c, c.dropFirst()).allSatisfy { $0 < $1 })
    }
}
