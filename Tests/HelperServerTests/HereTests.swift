import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct HereTests {
    private func mac(_ id: String, here: Date? = nil, mains: Bool? = nil, since: Date? = nil) -> MacSnapshot {
        var m = MacSnapshot(id: id, title: id.capitalized); if let here { m.here = HereUntil(until: here, by: "owner") }
        if let mains { m.condition = MacCondition(); m.condition!.onMains = mains }
        if let since { m.network = NetworkInfo(online: true, interface: "en0", vpnActive: false, unasReachable: nil); m.network!.connection = Connection(.ethernet, since: since) }; return m
    }
    @Test func itIsSaidShownAndTakenBack() async throws {
        let r = try await Rig(); defer { r.done() }; let end = Date().addingTimeInterval(7200)
        let a = await r.ask("here", ["action": "say", "until": .string(end.ISO8601Format())]); #expect(a.error == nil, "\(a.error?.message ?? "")")
        #expect(await r.hub.me().here?.by != "owner"); #expect(a.facts.first?.values["here_until"] != nil)
        await r.hub.refreshHost(); await r.hub.refreshAgents(); await r.hub.refreshDrives(); let f = await r.ask("fit"); #expect(f.text.contains("here until "), "\(f.text)"); #expect(await r.hub.facts().macs[0].here != nil)
        #expect(await r.ask("here", ["action": "end"]).error == nil); #expect(await r.hub.me().here == nil); #expect(await r.ask("here", ["action": "end"]).error == nil)
    }
    @Test func whatTheOwnerSaidIsNotAnAgentsToChange() async throws {
        let r = try await Rig(); defer { r.done() }
        #expect(await r.ask("here", ["action": "say", "for_s": 3600], as: Rig.app).error == nil); #expect(await r.hub.me().here?.by == "owner")
        #expect(await r.ask("here", ["action": "end"]).error?.code == .ownerOnly); #expect(await r.ask("here", ["action": "say", "for_s": 60]).error?.code == .ownerOnly); #expect(await r.hub.me().here != nil)
        #expect(await r.ask("here", ["action": "end"], as: Rig.app).error == nil)
    }
    @Test func timesThatMakeNoSenseChangeNothing() async throws {
        let r = try await Rig(); defer { r.done() }
        for a: [String: JSONValue] in [["action": "say"], ["action": "say", "for_s": -5], ["action": "say", "for_s": 0], ["action": "say", "for_s": 9e9], ["action": "say", "until": "2020-01-01T00:00:00Z"], ["action": "say", "until_local": "25:00"], ["action": "stay"], [:]] { #expect(await r.ask("here", a).error?.code == .usage, "\(a)") }
        #expect(await r.hub.me().here == nil)
        let now = Date(); #expect(try #require(Router.next("16:00", now)) > now && Router.next("16", now) == nil && Router.next("24:00", now) == nil)
    }
    @Test func itEndsByItselfAndAtSleep() async throws {
        let r = try await Rig(); defer { r.done() }
        await r.setHere(HereUntil(until: Date().addingTimeInterval(0.3), by: "owner")); #expect(await r.hub.me().here != nil); try await Task.sleep(for: .milliseconds(350)); #expect(await r.hub.me().here == nil)
        await r.setHere(HereUntil(until: Date().addingTimeInterval(3600), by: "owner")); await r.hub.leaving(MacLife(state: .asleep, at: Date())); #expect(await r.hub.me().here == nil)
        await r.hub.back(.woke); #expect(await r.hub.me().here == nil); try await r.hub.loadHere(broken: nil); #expect(await r.hub.me().here == nil)
    }
    @Test func aRestartOfTheHelperKeepsItAndOneOfTheMacDoesNot() async throws {
        let r = try await Rig(); defer { r.done() }; let said = Date()
        await r.setHere(HereUntil(until: said.addingTimeInterval(3600), since: said, by: "owner"))
        await r.hub.unsay(); try await r.hub.loadHere(broken: said.addingTimeInterval(60)); #expect(await r.hub.me().here == nil)
        try await r.hub.loadHere(broken: said.addingTimeInterval(-60)); #expect(await r.hub.me().here != nil); #expect(Hub.lastBreak().map { $0 < Date() } == true)
    }
    @Test func theMacThatStaysComesFirst() {
        let now = Date(), end = now.addingTimeInterval(7200)
        #expect(Staying(mac("a", here: end, mains: true, since: now.addingTimeInterval(-900)), now: now).rank(until: nil) == 8)
        #expect(Staying(mac("b", mains: false, since: now.addingTimeInterval(-5)), now: now).rank(until: nil) == 0); #expect(Staying(mac("c"), now: now).rank(until: nil) == 2)
        #expect(Staying(mac("a", here: end), now: now).rank(until: end.addingTimeInterval(60)) < Staying(mac("a", here: end), now: now).rank(until: end))
        var off = mac("d", since: now.addingTimeInterval(-900)); off.network!.online = false; #expect(Staying(off, now: now).steady == false)
        #expect(Say.stay(mac("c"), until: end, now: now)["stays"] == .null && Say.stay(mac("a", here: end), until: end, now: now)["stays"] == true)
    }
    @Test func aJobThatOutlastsItIsOnlyJustPossible() async throws {
        let r = try await Rig(); defer { r.done() }; await r.setHere(HereUntil(until: Date().addingTimeInterval(3600), by: "owner"))
        await r.hub.refreshHost(); await r.hub.refreshAgents(); await r.hub.refreshDrives(); let short = await r.ask("fit", ["lasts_s": 600]), long = await r.ask("fit", ["lasts_s": 7200]); #expect(short.facts.first?.values["stays"] == true && long.facts.first?.values["stays"] == false)
        #expect(short.facts.first?.values["answer"] == "yes", "\(short.text)"); if short.facts.first?.values["answer"] == "yes" { #expect(long.facts.first?.values["answer"] == "tight" && long.text.contains("only here until")) }
    }
    @Test func theWayAndTailscaleAreFactsAndGoNowhereElse() async throws {
        let uuid = "00000000-0000-4000-8000-000000000001", r = try await Rig(uuid: uuid); defer { r.done() }; var m = mac("mini", here: Date().addingTimeInterval(3600)); m.way = MacWay(.tailscale, since: Date()); m.tailnet = Tailnet(.on, app: "/Applications/Tailscale.app", copies: 2, node: "nSecret")
        r.w.peers = [m]; await r.hub.refreshPeers(); let f = await r.ask("show", ["topic": "macs"])
        #expect(f.facts.first { $0.id == "mini" }?.values["way"] == "tailscale" && f.text.contains("through Tailscale")); let n = await r.ask("show", ["topic": "network"]); #expect(n.text.contains("Two copies") && !"\(n)".contains("nSecret"))
        let kept = String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self); #expect(!kept.contains("nSecret") && !kept.contains("Tailscale.app") && kept.contains("tailscale"))
        // Asleep: whatever was said is over.
        try await r.hub.heard(LifeWord(n: 3, state: .asleep, uuid: uuid), via: "mini"); let x = await r.hub.fleet().macs.first { $0.id == "mini" }; #expect(x?.life?.state == .asleep && x?.here == nil && x?.way == nil)
    }
}
private extension Rig { func setHere(_ h: HereUntil) async { _ = await hub.takeHere(h, overOwner: true); await hub.keepHere() } }
