import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct ConnectionSpeedTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let air = Connection(.wifi, linkMbps: 900, signal: .strong), cable = Connection(.ethernet, linkMbps: 1000), phone = Connection(.hotspot, signal: .fair)

    /// The kind of network has one record, `net/`, which every Mac has. What only a newer Mac says is beside it.
    @Test func theRecordIsPutTogetherFromTheSeries() async throws {
        let r = try await Rig(); defer { r.done() }; let l = r.hub.links, db = r.ctx.db
        func put(_ c: Connection, _ s: Double) async throws { var n = NetworkInfo(online: true, interface: "Wi-Fi", vpnActive: false, unasReachable: nil); n.connection = c; for (k, v) in [("net", NetSeries.value(n)), ("signal", NetSeries.signal(n)), ("link", NetSeries.link(n))] { try await db.record("\(k)/pro", v, at: t0 + s) } }
        try await put(air, 0); try await put(cable, 120); try await put(Connection(.thunderbolt, linkMbps: 40000), 180); try await put(phone, 240); try await db.record("net/pro", nil, at: t0 + 300)
        let all = try await l.changes(from: t0 - 1, to: t0 + 999); #expect(all.map(\.connection.kind) == [.wifi, .ethernet, .thunderbolt, .hotspot, .unknown]); #expect(all[0].connection.signal == .strong && all[1].connection.linkMbps == 1000 && all[1].connection.signal == nil && all[2].connection.linkMbps == 40000 && all[3].connection.signal == .fair && all[1].at == t0 + 120)
        #expect(try await l.at(t0 + 100)?.connection.kind == .wifi); #expect(try await l.at(t0 - 1) == nil); #expect(try await l.at(t0 + 400)?.connection.kind == .unknown); #expect(try await l.changes(from: t0 + 90, to: t0 + 130).map(\.connection.kind) == [.wifi, .ethernet], "it begins with how it was")
        for i in 0..<310 { try await l.save(SpeedResult(id: "t\(i)", kind: .internet, at: t0 + Double(i), from: "pro", figures: .init(down: 1))) }; #expect(try await l.tests(limit: 999).count == LinkLog.mostTests)
    }
    @Test func aRunSaysThunderboltAndAnOlderMacStillHasAWord() {
        var n = NetworkInfo(online: true, interface: "Ethernet", vpnActive: false, unasReachable: nil); #expect(NetSeries.value(n).flatMap(NetSeries.word) == "Ethernet"); n.connection = Connection(.thunderbolt); #expect(NetSeries.value(n).flatMap(NetSeries.word) == "Thunderbolt"); n.connection = Connection(.unknown); #expect(NetSeries.value(n).flatMap(NetSeries.word) == "Ethernet")
        n.connection = Connection(.wifi, linkMbps: 900); #expect(NetSeries.link(n) == nil, "the speed of a Wi-Fi link moves all the time")
    }
    @Test func aChangeIsShownAtOnceAndCanBeAskedForLater() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let follow = Task { await r.hub.followConnection() }; defer { follow.cancel() }
        r.w.way = air; r.w.ways.continuation.yield(air); #expect(try await soon { await r.hub.me().network?.connection?.kind == .wifi }); #expect(await r.hub.me().network?.connection?.since == nil, "nobody saw when that began"); await r.hub.record(); r.w.way = cable; r.w.ways.continuation.yield(cable)
        #expect(try await soon { await r.hub.me().network?.connection?.kind == .ethernet }); let now = await r.ask("show", ["topic": "network", "mac": "pro"]); #expect(now.text.contains("Ethernet, 1 Gbps link since"), "\(now.text)"); #expect(now.facts.first?.values["connection"]?["kind"] == "ethernet")
        await r.hub.record(); await r.hub.record()
        let was = await r.ask("show", ["topic": "network", "since": "1h"]); #expect(was.text.contains("Wi-Fi, strong signal") && was.text.contains("Ethernet"), "\(was.text)"); #expect(try Wire.decode([ConnectionChange].self, from: #require(was.data)).count == 2)
        #expect(await r.ask("show", ["topic": "network", "at": "2001-01-01T00:00:00Z"]).error?.code == .notFound)
        r.w.link = { _ in Answer(req: "x", text: "theirs") }; #expect(await r.ask("show", ["topic": "network", "mac": "mini", "since": "1h"]).text.contains("theirs"), "it is kept on that Mac, so it is asked there")
    }
    @Test func aTestSaysWhatItUsesRunsOnceAndIsKept() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = cable; await r.fill(); await r.hub.refreshNetwork()
        let p = await r.ask("speed", ["kind": "internet", "plan": true]); #expect(p.text.contains("12 seconds") && p.text.contains("150 MB")); #expect(r.w.acts.isEmpty, "saying it runs nothing")
        r.w.speedDelay = 1; async let a = r.ask("speed-test", ["kind": "internet"]); #expect(try await soon { r.w.acts == ["test internet"] }); let two = await r.ask("speed-test", ["kind": "drive"]); #expect(two.error?.code == .notMet && two.error?.message.contains("already running") == true)
        let done = await a; #expect(done.error == nil && done.text.contains("Down 400 Mbps, up 80 Mbps, round trip 20 ms") && done.text.contains("Used 700"), "\(done.text)"); #expect(r.w.acts == ["test internet"])
        let kept = try Wire.decode([SpeedResult].self, from: #require(await r.ask("speed").data)); #expect(kept.count == 1 && kept[0].here?.kind == .ethernet && kept[0].from == "pro"); #expect(await r.ask("speed", ["kind": "internet", "plan": true]).text.contains("last test used 700"))
        r.w.speedDelay = 0; #expect(await r.ask("speed-test", ["kind": "internet"]).text.contains("Before, ")); #expect(await r.hub.me().speeds?.count == 1, "the last of each kind"); #expect(await r.hub.facts().macs[0].speeds == nil)
    }
    @Test func aRunningTestCanBeStoppedAndLeavesNoResult() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = cable; await r.fill(); await r.hub.refreshNetwork()
        #expect(await r.ask("speed-test", ["stop": true]).error?.code == .notMet, "nothing runs yet"); r.w.speedDelay = 30; let start = Date()
        async let a = r.ask("speed-test", ["kind": "internet", "timeout_s": 60]); #expect(try await soon { r.w.acts == ["test internet"] })
        #expect(await r.ask("speed-test", ["stop": true, "test": "another"]).error?.code == .notMet, "only the one that is meant"); #expect(await r.ask("speed-test", ["stop": true, "kind": "internet"]).error?.code == .usage)
        let s = await r.ask("speed-test", ["stop": true]); #expect(s.error == nil && s.text.contains("was stopped"), "\(s)"); let done = await a; #expect(done.error?.message.contains("was stopped") == true && done.data == nil, "\(done)"); #expect(Date().timeIntervalSince(start) < 15)
        #expect(try await r.hub.links.tests().isEmpty); r.w.speedDelay = 0; #expect(await r.ask("speed-test", ["kind": "internet"]).error == nil, "the next one can start at once")
    }
    /// The drives are read again before a test, which can take seconds. Whoever cancels in that time must not find it running afterwards.
    @Test func aTestThatHasNotBegunCanBeStoppedToo() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let asked = Counter(), open = Counter()
        r.w.beforeDrives = { asked.add(); for _ in 0..<600 where open.count == 0 { try? await Task.sleep(for: .milliseconds(50)) } }
        async let a = r.ask("speed-test", ["kind": "drive", "timeout_s": 60], id: "r_mine"); #expect(try await soon { asked.count > 0 })
        #expect(await r.ask("speed-test", ["stop": true, "test": "r_other"]).error?.code == .notMet); #expect(await r.ask("speed-test", ["stop": true, "test": "r_mine"]).error == nil); open.add()
        let done = await a; #expect(done.error?.message.contains("was stopped") == true, "\(done)"); #expect(r.w.acts.isEmpty, "nothing was written"); #expect(await r.ask("speed-test", ["stop": true]).error?.code == .notMet, "nothing is left of it")
    }
    /// Tailscale has a tunnel with an address, and still the internet is reached beside it.
    @Test func theVPNIsNamedOnlyWhenTheTestWentThroughIt() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = cable; await r.fill(); await r.hub.refreshNetwork(); r.w.tunnel = true; await r.hub.refreshNetwork()
        let beside = await r.ask("speed-test", ["kind": "internet"]); #expect(!beside.text.contains("VPN") && beside.data?["vpn"] == false, "\(beside.text)"); r.w.port = "utun9"; #expect(await r.ask("speed-test", ["kind": "internet"]).text.contains("The VPN was on"))
        r.w.port = nil; #expect(await r.ask("speed-test", ["kind": "internet"]).data?["vpn"] == nil)
    }
    @Test func otherWorkOnTheSameConnectionIsSaid() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = cable; r.w.shared = true; r.w.peers = [mini(cable)]; await r.fill(); await r.hub.refreshNetwork(); await r.hub.refreshPeers(); let a = await r.ask("speed-test", ["kind": "mac", "to": "mini"]); #expect(a.data?["figures"]?["limit"] == "shared" && a.text.contains("Other work was using the same SSH connection"), "\(a.text)")
    }
    @Test func aPhonesDataIsOnlyUsedWhenThatIsSaid() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = phone; var far = MacSnapshot(id: "mini", title: "Mini"); far.network = NetworkInfo(online: true, interface: "", vpnActive: false, unasReachable: nil); far.network!.connection = phone; r.w.peers = [far]; await r.fill(); await r.hub.refreshNetwork()
        for k: [String: JSONValue] in [["kind": "internet"], ["kind": "mac", "to": "mini"]] { let a = await r.ask("speed-test", k); #expect(a.error?.code == .notMet && a.error?.message.contains("hotspot") == true && a.error?.fix?.contains("--hotspot") == true) }
        #expect(r.w.acts.isEmpty); #expect(await r.ask("speed-test", ["kind": "drive"]).error == nil, "the disk inside uses no data"); #expect(await r.ask("speed-test", ["kind": "internet", "hotspot": true]).error == nil)
        r.w.way = cable; await r.hub.refreshNetwork(); #expect(await r.ask("speed-test", ["kind": "mac", "to": "mini"]).error?.message.contains("Mini") == true, "the far end counts too")
        r.w.way = Connection(.none); await r.hub.refreshNetwork(); #expect(await r.ask("speed-test", ["kind": "internet", "hotspot": true]).error?.message.contains("not connected") == true)
    }
    @Test func aDriveIsTestedInOurOwnFolderAndOnlyWithRoom() async throws {
        let r = try await Rig(); defer { r.done() }; var ssd = World.drive("ssd", "SSD", .external, free: 400), nas = World.drive("nas", "NAS", .network, free: 900), full = World.drive("full", "Full", .external, free: 15.05), cd = World.drive("cd", "CD", .external, free: 90); ssd.medium = .ssd; cd.readOnly = true; nas.label = "Share"
        r.w.drives = [World.drive("int", "Macintosh HD", .internal, free: 40), ssd, nas, full, cd]; r.w.way = cable; try await r.ctx.config.update { $0.roots = [StorageRoot(id: "n", title: "N", kind: .network, driveID: "nas", path: "/Volumes/NAS/Mine")] }; await r.fill(); await r.hub.refreshNetwork()
        #expect(await r.ask("speed-test", ["kind": "drive"]).error == nil); let s = await r.ask("speed-test", ["kind": "drive", "to": "SSD"]); #expect(s.data?["medium"] == "ssd" && s.data?["limit"] == nil); #expect(await r.ask("speed-test", ["kind": "drive", "to": "Share"]).data?["medium"] == "network")
        #expect(r.w.acts == ["test drive \(r.ctx.folder.path) 1000000000", "test drive /Volumes/SSD/AgentHelper 1000000000", "test drive /Volumes/NAS/Mine 1000000000"])
        #expect(await r.ask("speed-test", ["kind": "drive", "to": "Full"]).error?.code == .limit); #expect(await r.ask("speed-test", ["kind": "drive", "to": "CD"]).error?.code == .notMet); #expect(await r.ask("speed-test", ["kind": "drive", "to": "nothing"]).error?.code == .notFound); #expect(r.w.acts.count == 3)
    }
    private func mini(_ c: Connection?, state: Freshness = .live) -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: "Mini", state: state)
        m.network = NetworkInfo(online: true, interface: "", vpnActive: false, unasReachable: nil); m.network!.connection = c; return m
    }
    /// A test to another Mac can use a gigabyte of somebody's mobile data. What is not known is asked for, and never taken for a cable.
    @Test func aWayThatIsNotKnownNeedsAWordToo() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = cable; await r.fill(); await r.hub.refreshNetwork()
        for (far, words) in [(mini(phone, state: .lastKnown), "hotspot"), (mini(nil), "Unable to check how \"Mini\" is connected"), (mini(cable, state: .lastKnown), "Unable to check how \"Mini\" is connected"), (nil, "Unable to check how \"Mini\" is connected")] as [(MacSnapshot?, String)] {
            r.w.peers = far.map { [$0] } ?? []; await r.hub.refreshPeers(); await r.hub.forgetHeard()
            let a = await r.ask("speed-test", ["kind": "mac", "to": "mini"])
            #expect(a.error?.code == .notMet && a.error?.message.contains(words) == true && a.error?.fix?.contains("--hotspot") == true, "\(a.text)")
        }
        #expect(r.w.acts.isEmpty)
        #expect(await r.ask("speed-test", ["kind": "mac", "to": "mini", "hotspot": true]).error == nil)
        // One that does not answer at all needs no word about mobile data: it cannot be tested, whatever is said.
        let sofar = r.w.acts; r.w.silence = "mini did not answer."; for hot in [false, true] { let a = await r.ask("speed-test", ["kind": "mac", "to": "mini", "hotspot": .bool(hot)]); #expect(a.error?.code == .peerDown && a.error?.message.hasPrefix("mini did not answer.") == true, "\(a.text)") }; #expect(r.w.acts == sofar); r.w.silence = nil
        // It was on a cable when it was last heard of, and is on a phone now.
        r.w.peers = [mini(cable)]; await r.hub.refreshPeers(); await r.hub.forgetHeard(); r.w.peers = [mini(phone)]
        #expect(await r.ask("speed-test", ["kind": "mac", "to": "mini"]).error?.message.contains("hotspot") == true)
    }
    /// Its drive was taken out, and another one of the same name is at the same place now.
    @Test func anotherDriveAtTheSamePlaceIsNotWrittenTo() async throws {
        let r = try await Rig(); defer { r.done() }; let inside = World.drive("int", "Macintosh HD", .internal, free: 40)
        r.w.drives = [inside, World.drive("first", "Work", .external, free: 400)]; r.w.way = cable; await r.fill()
        r.w.drives = [inside, World.drive("second", "Work", .external, free: 400)]
        #expect(await r.ask("speed-test", ["kind": "drive", "to": "first"]).error != nil); #expect(r.w.acts.isEmpty)
        #expect(await r.ask("speed-test", ["kind": "drive", "to": "second"]).error == nil && r.w.acts.count == 1)
    }
    /// It came back while another drive of its name was in, so its own place has another path now. The place that was chosen on it is then on the other one.
    @Test func thePlaceThatWasChosenIsOnlyUsedWhileItIsOnThatDrive() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = cable; var mine = World.drive("first", "Work", .external, free: 400), other = World.drive("second", "Work", .external, free: 400)
        try await r.ctx.config.update { $0.roots = [StorageRoot(id: "w", title: "W", kind: .external, driveID: "first", path: "/Volumes/Work/Mine")] }
        mine.mountPath = "/Volumes/Work 1"; other.label = "Other"; r.w.drives = [World.drive("int", "Macintosh HD", .internal, free: 40), mine, other]; await r.fill()
        #expect(await r.ask("speed-test", ["kind": "drive", "to": "first"]).error == nil); #expect(r.w.acts == ["test drive /Volumes/Work 1/AgentHelper 1000000000"])
    }
    @Test func aRefusalOnAnotherMacNamesThatMacInItsWayOut() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }; b.w.way = phone; await b.hub.refreshNetwork()
        let no = await a.ask("speed-test", ["kind": "internet", "on": "mini"])
        #expect(no.error?.fix == "MacAgentHelper speed --on mini test internet --hotspot", "\(no.error?.fix ?? "")"); #expect(b.w.acts.isEmpty)
        #expect(await a.ask("speed", ["on": "mini"]).next == ["MacAgentHelper speed test internet --on mini"])
    }
    /// The mini here has a Thunderbolt cable to the Pro, while both reach the internet another way.
    @Test func aCableOfTheirOwnIsNotCalledTheWayToTheInternet() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.way = air; r.w.port = "bridge0"; r.w.peers = [mini(cable)]; await r.fill(); await r.hub.refreshNetwork(); let a = await r.ask("speed-test", ["kind": "mac", "to": "mini"]); #expect(a.data?["here"]?["kind"] == "thunderbolt" && a.data?["there"]?["kind"] == "thunderbolt" && a.text.contains("on Thunderbolt to Thunderbolt"), "\(a.text)")
        r.w.port = nil; let b = await r.ask("speed-test", ["kind": "mac", "to": "mini"]); #expect(b.error == nil && b.data?["here"]?["kind"] == nil && b.data?["there"]?["kind"] == nil && b.data?["figures"] != nil, "not known is not guessed")
    }
    /// The number a test was asked for with is the same on the Mac that runs it, so Control-C here ends that one there.
    @Test func aTestOnAnotherMacIsStoppedFromHere() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }; b.w.way = cable; await b.hub.refreshNetwork(); b.w.speedDelay = 30
        async let far = a.ask("speed-test", ["kind": "internet", "on": "mini", "timeout_s": 60], id: "r_far"); #expect(try await soon { b.w.acts == ["test internet"] })
        #expect(await a.ask("speed-test", ["stop": true, "test": "r_other", "on": "mini"]).error?.code == .notMet); let s = await a.ask("speed-test", ["stop": true, "test": "r_far", "on": "mini"]); #expect(s.error == nil, "\(s)")
        let done = await far; #expect(done.error?.message.contains("was stopped") == true, "\(done)"); #expect(try await b.hub.links.tests().isEmpty)
    }
    @Test func anotherMacRunsItsOwnTest() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.done(); b.done() }; a.w.way = cable; b.w.way = air; a.w.peers = [mini(air)]; await a.hub.refreshNetwork(); await b.hub.refreshNetwork()
        let far = await a.ask("speed-test", ["kind": "internet", "on": "mini"]); #expect(far.error == nil && b.w.acts == ["test internet"] && a.w.acts.isEmpty, "\(far)"); #expect(try await b.hub.links.tests().first?.here?.kind == .wifi); #expect(try await a.hub.links.tests().isEmpty)
        let to = await a.ask("speed-test", ["kind": "mac", "to": "mini"]); #expect(a.w.acts == ["test mac mini 500000000"]); #expect(to.data?["figures"]?["limit"] == "ssh" && to.text.contains("SSH encryption was the limit"), "\(to.text)")
        #expect(await a.ask("speed", ["on": "mini"]).text.contains("internet"))
    }
    @Test func oneAnswerSaysHowTwoMacsReachEachOther() {
        var a = MacSnapshot(id: "pro", title: "Pro", takenAt: t0), b = MacSnapshot(id: "mini", title: "Mini", takenAt: t0)
        func test(_ s: Double, _ from: String, _ to: String, _ here: Connection?, _ there: Connection?) -> SpeedResult { SpeedResult(id: "\(s)", kind: .mac, at: t0 + s, from: from, to: to, figures: .init(down: 976e6, up: 693e6), here: here, there: there) }
        #expect(FleetAnswer(FleetSnapshot(me: "pro", macs: [a, b], accounts: [], needs: [], events: [])).links.isEmpty); a.speeds = [test(9, "pro", "mini", Connection(.thunderbolt), Connection(.thunderbolt)), test(8, "pro", "gone", air, nil)]; b.speeds = [test(1, "mini", "pro", air, cable)]
        let f = FleetSnapshot(me: "pro", macs: [a, b], accounts: [], needs: [], events: []), l = FleetAnswer(f).links; #expect(l.count == 1 && l[0].on == "Thunderbolt" && l[0].at == t0 + 9, "the newest of the pair, and only Macs on the list"); #expect(Say.fleet(f).contains { $0.hasPrefix("Pro to Mini: Thunderbolt, sends 5.5 Gbps, receives 7.8 Gbps, tested ") }, "\(Say.fleet(f))")
    }
    @Test func whoMayRunOneAndWhatIsRefused() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        for bad: [String: JSONValue] in [[:], ["kind": "moon"], ["kind": "mac"], ["kind": "mac", "to": "pro"], ["kind": "internet", "to": "x"], ["kind": "internet", "bytes": 9]] { #expect(await r.ask("speed-test", bad).error?.code == .usage, "\(bad)") }
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "read"])], as: Rig.app).error == nil); #expect(await r.ask("speed-test", ["kind": "internet"]).error?.code == .ownerOnly); #expect(r.w.acts.isEmpty); #expect(await r.ask("speed").error == nil)
    }
}
