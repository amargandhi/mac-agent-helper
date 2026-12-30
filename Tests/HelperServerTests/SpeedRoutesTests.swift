import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct SpeedRoutesTests {
    private func rig(here: Connection.Kind = .ethernet, far: Connection.Kind = .wifi) async throws -> Rig {
        let r = try await Rig(); r.w.way = Connection(here)
        var net = NetworkInfo(online: true, interface: "", vpnActive: false, unasReachable: nil); net.connection = Connection(far)
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", network: net)]
        await r.fill(); await r.hub.refreshNetwork(); return r
    }
    private func past(_ id: String, _ kind: Connection.Kind, _ down: Double, _ limit: String? = nil) -> SpeedResult {
        SpeedResult(id: id, kind: .mac, at: Date(timeIntervalSince1970: 1_790_000_000), from: "pro", to: "mini", figures: .init(down: down, limit: limit), here: Connection(kind))
    }

    @Test func eachWayHasItsOwnLastTestAndLimit() async throws {
        let r = try await rig(); defer { r.done() }
        r.w.routes = [.init(.thunderbolt, inUse: true, found: true), .init(.ethernet), .init(.wifi)]
        let cable = past("cable", .thunderbolt, 980e6, "ssh"), lan = past("lan", .ethernet, 110e6, "link")
        for t in [past("old", .ethernet, 20e6), cable, lan] { try await r.hub.links.save(t) }
        let a = await r.ask("speed", ["routes": true])
        let all = try Wire.decode([MacRoutes].self, from: #require(a.data))
        #expect(all == [MacRoutes(to: "mini", title: "Mini", routes: [.init(.thunderbolt, inUse: true, found: true, last: cable), .init(.ethernet, last: lan), .init(.wifi)])])
        #expect(a.text.contains("in use") && a.text.contains("SSH encryption was the limit") && a.text.contains("Wi-Fi, not tested yet"))
        #expect(a.facts.map(\.id) == ["mini/thunderbolt", "mini/ethernet", "mini/wifi"])
        #expect(a.facts.compactMap { $0.values["in_use"]?.bool } == [true, false, false])
        #expect(a.facts.compactMap { $0.values["limit"] } == ["ssh", "link", .null])
        let one = await r.ask("speed", ["routes": true, "to": "mini"])
        #expect(one.data == a.data); #expect(r.w.routeCalls == ["mini false", "mini true"] && r.w.acts.isEmpty)
    }
    @Test func wrongKeysAndWaysAreRefusedBeforeTesting() async throws {
        let r = try await rig(); defer { r.done() }
        for bad: [String: JSONValue] in [["routes": true, "bytes": 1], ["routes": true, "kind": "mac"], ["routes": true, "route": "wifi"], ["routes": true, "plan": true], ["routes": true, "to": "pro"]] {
            #expect(await r.ask("speed", bad).error?.code == .usage, "\(bad)")
        }
        for bad: [String: JSONValue] in [["kind": "mac", "to": "mini", "route": "moon"], ["kind": "mac", "to": "mini", "route": "tailscale"], ["kind": "mac", "to": "mini", "route": "other"], ["kind": "internet", "route": "ethernet"]] {
            #expect(await r.ask("speed-test", bad).error?.code == .usage, "\(bad)")
            #expect(await r.ask("speed", bad.merging(["plan": true]) { $1 }).error?.code == .usage, "\(bad)")
            #expect(await r.ask("speed", bad).error?.code == .usage, "\(bad)")
        }
        #expect(r.w.acts.isEmpty && r.w.routeCalls.isEmpty)
    }
    @Test func anUnknownRouteWithoutAKindIsStillRefused() async throws {
        let r = try await rig(); defer { r.done() }
        #expect(await r.ask("speed", ["route": "moon"]).error?.code == .usage)
    }
    @Test func thePlanAndTheTestUseTheCapOfTheChosenWay() async throws {
        let r = try await rig(); defer { r.done() }
        r.w.routes = [.init(.thunderbolt, inUse: true), .init(.ethernet), .init(.wifi)]
        for (kind, bytes) in [(MacRoute.Kind.thunderbolt, Int64(6_000_000_000)), (.ethernet, 6_000_000_000), (.wifi, 500_000_000)] {
            let q: [String: JSONValue] = ["kind": "mac", "to": "mini", "route": .string(kind.rawValue)]
            let plan = await r.ask("speed", q.merging(["plan": true]) { $1 })
            let p = try Wire.decode(SpeedPlan.self, from: #require(plan.data))
            #expect(p.route == kind && p.maxBytes == 2 * bytes && p.refused == nil)
            r.w.port = kind == .thunderbolt ? "bridge0" : "en0"; r.w.way = Connection(kind == .wifi ? .wifi : .ethernet)
            #expect(await r.ask("speed-test", q).error == nil)
            #expect(r.w.acts.last == "test mac mini over \(kind.rawValue) \(bytes)")
        }
        #expect(r.w.acts.count == 3)
    }
    @Test func withoutAChoiceTheWayInUseSetsTheCap() async throws {
        let r = try await rig(); defer { r.done() }
        for k in [MacRoute.Kind.ethernet, .tailscale] {
            r.w.routes = [.init(k, inUse: true)]; r.w.port = k == .tailscale ? "utun3" : "en1"
            let a = await r.ask("speed-test", ["kind": "mac", "to": "mini"])
            #expect(try Wire.decode(SpeedResult.self, from: #require(a.data)).route == k)
        }
        #expect(r.w.acts == ["test mac mini 6000000000", "test mac mini 500000000"])
    }
    @Test(arguments: [true, false])
    func aPhoneAtEitherEndKeepsTheSmallerCapEvenOnEthernet(_ here: Bool) async throws {
        let r = try await rig(here: here ? .hotspot : .ethernet, far: here ? .ethernet : .hotspot); defer { r.done() }
        r.w.routes = [.init(.ethernet, inUse: true)]
        let q: [String: JSONValue] = ["kind": "mac", "to": "mini", "route": "ethernet", "hotspot": true]
        #expect(await r.ask("speed", q.merging(["plan": true]) { $1 }).data?["maxBytes"] == 1_000_000_000)
        #expect(await r.ask("speed-test", q).error == nil); #expect(r.w.acts == ["test mac mini over ethernet 500000000"])
    }
    @Test func theFarPortCountsAndOnlyTwoThunderboltEndsGiveTheLowerSSHLimit() async throws {
        let r = try await rig(); defer { r.done() }; r.w.sshBusy = 0.65
        for (port, far) in [("bridge0", Connection.Kind.thunderbolt), ("bridge0", .ethernet), ("en1", .thunderbolt), ("en1", .ethernet)] {
            r.w.port = port; r.w.there = far
            let a = await r.ask("speed-test", ["kind": "mac", "to": "mini"])
            let s = try Wire.decode(SpeedResult.self, from: #require(a.data))
            #expect(s.there == Connection(far), "Mini uses Wi-Fi for the internet")
            #expect(s.figures.limit == (port == "bridge0" && far == .thunderbolt ? "ssh" : nil))
        }
    }
    @Test func beforeSkipsTheNewerTestOverAnotherWay() async throws {
        let r = try await rig(); defer { r.done() }
        let q: [String: JSONValue] = ["kind": "mac", "to": "mini", "route": "ethernet"]
        try await r.hub.links.save(past("air", .wifi, 10e6))
        let first = await r.ask("speed-test", q)
        #expect(first.error == nil && first.text.contains("Before,") == false)
        try await r.hub.links.save(past("cable", .thunderbolt, 900e6))
        r.w.speed = .init(down: 25e6, up: 15e6)
        let next = await r.ask("speed-test", q)
        let before = try #require(next.text.split(separator: "\n").first { $0.hasPrefix("Before,") })
        #expect(before.contains("Receive 400 Mbps") && before.contains("on Ethernet"))
    }
    @Test func lookingBackAtOneMacAsksForNoRoutes() async throws {
        let r = try await rig(); defer { r.done() }
        let lan = past("lan", .ethernet, 100e6), wifi = past("wifi", .wifi, 10e6)
        try await r.hub.links.save(lan); try await r.hub.links.save(wifi)
        let both = await r.ask("speed", ["kind": "mac", "to": "mini"])
        #expect(try Wire.decode([SpeedResult].self, from: #require(both.data)) == [wifi, lan])
        let one = await r.ask("speed", ["kind": "mac", "to": "mini", "route": "ethernet", "limit": 1])
        #expect(try Wire.decode([SpeedResult].self, from: #require(one.data)) == [lan])
        #expect(r.w.routeCalls.isEmpty && r.w.acts.isEmpty)
    }
    @Test func aHundredWiFiTestsDoNotHideTheLastEthernetTest() async throws {
        let r = try await rig(); defer { r.done() }
        r.w.routes = [.init(.ethernet, inUse: true), .init(.wifi)]
        let lan = past("lan", .ethernet, 100e6)
        try await r.hub.links.save(lan)
        for i in 0..<100 { try await r.hub.links.save(past("wifi\(i)", .wifi, 10e6)) }
        let a = await r.ask("speed", ["routes": true, "to": "mini"])
        let all = try Wire.decode([MacRoutes].self, from: #require(a.data))
        #expect(all.first?.routes.first?.last == lan)
        let q: [String: JSONValue] = ["kind": "mac", "to": "mini", "route": "ethernet"]
        let history = await r.ask("speed", q)
        #expect(try Wire.decode([SpeedResult].self, from: #require(history.data)) == [lan])
        let next = await r.ask("speed-test", q)
        #expect(next.text.contains("Before,") && next.text.contains("Receive 800 Mbps"))
    }
}
