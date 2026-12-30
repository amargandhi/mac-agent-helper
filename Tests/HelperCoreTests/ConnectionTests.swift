import Foundation
import Testing
@testable import HelperCore

struct ConnectionTests {
    @Test func aSignalThatWaversIsNotAListOfChanges() {
        typealias S = Connection.Signal
        #expect(S.of(dBm: -40) == .strong && S.of(dBm: -65) == .fair && S.of(dBm: -80) == .weak); #expect(S.of(dBm: 0) == nil && S.of(dBm: -127) == nil)
        #expect(S.of(dBm: -62, last: .strong) == .strong && S.of(dBm: -58, last: .fair) == .fair); #expect(S.of(dBm: -66, last: .strong) == .fair && S.of(dBm: -50, last: .fair) == .strong)
    }
    @Test func onlyAnotherWayOfBeingConnectedIsAChange() {
        let w = Connection(.wifi, linkMbps: 1200, signal: .strong)
        #expect(w.isSame(as: .init(.wifi, linkMbps: 286, signal: .strong))); #expect(!w.isSame(as: .init(.wifi, linkMbps: 1200, signal: .weak)) && !w.isSame(as: .init(.hotspot, signal: .strong)))
        #expect(!Connection(.ethernet, linkMbps: 1000).isSame(as: .init(.ethernet, linkMbps: 100))); #expect(w.words == "Wi-Fi, strong signal, 1.2 Gbps link"); #expect(Connection(.none).words == "Not connected")
    }
    @Test func olderAndNewerVersionsStillRead() throws {
        let old = try Wire.decoder().decode(NetworkInfo.self, from: Data(#"{"online":true,"interface":"Wi-Fi","vpnActive":false}"#.utf8)); #expect(old.connection == nil && old.online)
        let new = try Wire.decoder().decode(NetworkInfo.self, from: Data(#"{"online":true,"interface":"Wi-Fi","vpnActive":false,"connection":{"kind":"satellite","signal":"dim","extra":1}}"#.utf8)); #expect(new.connection == Connection(.unknown, signal: .unknown))
        var m = MacSnapshot(id: "a", title: "A"); m.speeds = [SpeedResult(id: "t", kind: .internet, at: Date(timeIntervalSince1970: 1_790_000_000), from: "a", figures: .init(down: 1, up: 2, usedBytes: 3))]
        #expect(try Wire.decoder().decode(MacSnapshot.self, from: Wire.encoder().encode(m)).speeds == m.speeds)
    }
    @Test func theEthernetPortOfADockIsNotAThunderboltCable() {
        #expect(Connection.isThunderbolt("Thunderbolt Bridge"))
        for name in ["Thunderbolt Ethernet Slot 1", "Ethernet", "Wi-Fi", "", nil] { #expect(Connection.isThunderbolt(name) == false) }
    }
    @Test func aTunnelTakesPrecedenceOverThePortUnderneathIt() {
        var r = SpeedResult(id: "t", kind: .mac, at: .now, from: "pro", to: "mini", figures: .init())
        #expect(r.route == .other)
        for (kind, way) in [(Connection.Kind.thunderbolt, MacRoute.Kind.thunderbolt), (.ethernet, .ethernet), (.wifi, .wifi), (.hotspot, .other)] {
            r.here = Connection(kind); #expect(r.route == way)
        }
        r.here = Connection(.wifi); r.vpn = true; #expect(r.route == .other)
        r.overTailscale = true; #expect(r.route == .tailscale)
    }
    @Test func oldTestsAndPlansAndANewKindOfRouteStillRead() throws {
        let result = try Wire.decoder().decode(SpeedResult.self, from: Data(#"{"id":"t","kind":"mac","at":"2026-12-01T12:00:00Z","from":"pro","to":"mini","figures":{"usedBytes":1},"here":{"kind":"ethernet"}}"#.utf8))
        #expect(result.overTailscale == nil && result.route == .ethernet)
        let plan = try Wire.decoder().decode(SpeedPlan.self, from: Data(#"{"kind":"mac","seconds":10,"text":"To Mini"}"#.utf8))
        #expect(plan.route == nil && plan.kind == .mac)
        let route = try Wire.decoder().decode(MacRoute.self, from: Data(#"{"kind":"satellite","inUse":true,"found":false}"#.utf8))
        #expect(route == MacRoute(.other, inUse: true))
    }
    @Test func theLimitIsNamedOnlyWhenTheFiguresShowIt() {
        let cable = Connection(.ethernet, linkMbps: 1000), quick = Connection(.ethernet, linkMbps: 2500), air = Connection(.wifi, linkMbps: 1200)
        func f(_ mbps: Double) -> SpeedFigures { .init(down: mbps * 125_000, up: mbps * 60_000) }
        #expect(SpeedLimit.of(.mac, f(300), here: cable, sshBusy: 0.97) == "ssh"); #expect(SpeedLimit.of(.internet, f(300), here: cable, sshBusy: 0.97) == nil)
        #expect(SpeedLimit.of(.mac, f(940), here: quick, there: cable, sshBusy: 0.3) == "far-link"); #expect(SpeedLimit.of(.mac, f(940), here: cable, there: quick) == "link"); #expect(SpeedLimit.of(.mac, f(7800), here: cable) == nil, "faster than that link can be, so it went another way")
        #expect(SpeedLimit.of(.internet, f(700), here: air) == "link"); #expect(SpeedLimit.of(.internet, f(300), here: air) == nil); #expect(SpeedLimit.of(.internet, f(300), here: nil) == nil && SpeedLimit.of(.internet, .init(), here: cable) == nil)
    }
    @Test func speedsAreSaidInTheUnitPeopleKnow() {
        let i = SpeedResult(id: "t", kind: .internet, at: .now, from: "a", figures: .init(down: 67_609_312, up: nil, roundTripMs: 111.7, usedBytes: 1)); #expect(i.words == "Down 541 Mbps, up not measured, round trip 112 ms")
        let d = SpeedResult(id: "t", kind: .drive, at: .now, from: "a", figures: .init(down: 2_840_000_000, up: 95_400_000)); #expect(d.words == "Read 2.8 GB/s, write 95 MB/s")
    }
}
