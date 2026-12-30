import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// LinkKit as a test sets it: a status that the decisions and the switch change, the events of the next round, and every call it was given.
/// `fail` makes a call throw what LinkKit says when it could not do it. `reads` counts the status as it is read.
actor FakeLink: LinkService {
    var st: LinkStatus, next: [LinkEvent] = [], calls: [String] = [], rounds: [Set<String>] = [], answers: [[String: Date]] = [], readdTo: [String: LinkMac.State] = [:], reads = 0, fail: [String: Failure] = [:]
    init(_ macs: [LinkMac], on: Bool = true) { st = LinkStatus(on: on, folder: on ? .ok : .off, remoteLoginHere: true, me: nil, macs: macs) }
    func status() -> LinkStatus { reads += 1; return st }
    /// As LinkKit does: on the list and answered over SSH means ready, otherwise joining. The decisions are already in the status.
    func round(listed: Set<String>, answered: [String: Date]) -> [LinkEvent] {
        rounds.append(listed); answers.append(answered); defer { next = [] }
        for i in st.macs.indices {
            st.macs[i].listed = listed.contains(st.macs[i].id)
            let lately = answered[st.macs[i].id] != nil
            if st.macs[i].state == .joining, st.macs[i].listed, lately { st.macs[i].state = .ready } else if st.macs[i].state == .ready, !st.macs[i].listed || !lately { st.macs[i].state = .joining }
        }
        return next
    }
    func remove(_ uuid: String) throws { calls.append("remove \(uuid)"); if let f = fail["remove"] { throw f }; set(uuid, .removed) }
    func readd(_ uuid: String) throws { calls.append("readd \(uuid)"); if let f = fail["readd"] { throw f }; set(uuid, readdTo[uuid] ?? .joining); if let i = st.macs.firstIndex(where: { $0.id == uuid }) { st.macs[i].waiting = nil } }
    func setOn(_ on: Bool) throws { calls.append("setOn \(on)"); if let f = fail["setOn"] { throw f }; st.on = on; st.folder = on ? .ok : .off }
    func remoteLoginHere() -> Bool? { true }
    func then(_ e: LinkEvent...) { next = e }
    /// A decision from another Mac's card, or a new card.
    func set(_ mac: String, _ state: LinkMac.State) { if let i = st.macs.firstIndex(where: { $0.id == mac }) { st.macs[i].state = state } }
    func hosts(_ mac: String, _ h: [String]) { if let i = st.macs.firstIndex(where: { $0.id == mac }) { st.macs[i].hosts = h } }
    func failing(_ call: String, _ f: Failure?) { fail[call] = f }
    func turned(_ on: Bool) { st.on = on }
    func resetReads() { reads = 0 }
    /// Where `readd` leaves a Mac: `.keyChanged` for a removed Mac whose key changed meanwhile, as LinkKit does.
    func readdLeaves(_ mac: String, _ state: LinkMac.State) { readdTo[mac] = state }
}

/// Linking Macs through iCloud, as the helper wires it: verbs, who may use them, what a round brings, and the switch.
@Suite struct LinkTests {
    static let air = LinkMac(id: "U-AIR", macID: "air", title: "Air", modelCode: "Mac16,12", hosts: ["me@host-a.local", "me@192.0.2.20", "-o ProxyCommand=x", "me@host-a.local"], state: .joining, listed: false)
    static let mini = LinkMac(id: "U-MINI", macID: "mini", title: "Mini", hosts: ["me@mini.local"], state: .ready, listed: true)
    static let words: [String: JSONValue] = ["owner_said": "Remove the old Air"]
    static func said(_ a: Answer) -> String? { a.data?["said"]?["code"]?.string }
    static func manage(_ r: Rig) async { #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage"])], as: Rig.app).error == nil) }
    static func open(_ r: Rig) async throws -> [NeedItem] { try await r.hub.needs.open().map(\.item) }

    @Test func linksAnswersEveryCaller() async throws {
        let link = FakeLink([Self.air, Self.mini]), r = try await Rig(link: link); defer { r.done() }
        let a = await r.ask("links"); #expect(a.error == nil)
        let st = try Wire.decode(LinkStatus.self, from: #require(a.data)); #expect(st.macs.map(\.id) == ["U-AIR", "U-MINI"] && st.on)
        #expect(a.text.contains("\"Air\" (air): joining.") && a.text.contains("\"Mini\" (mini): ready, on the list."))
        // An older set of services has no linking: said so, with its code.
        let old = try await Rig(); defer { old.done() }
        let n = await old.ask("links"); #expect(n.error?.code == .failed && Self.said(n) == "link.not_built")
    }

    @Test func removingAndAddingAgainNeedAPersonOrManageWithTheOwnersWords() async throws {
        let link = FakeLink([Self.air, Self.mini]), r = try await Rig(link: link); defer { r.done() }
        // Existing permissions, even with the owner's words: no.
        #expect(await r.ask("link-remove", ["mac": "air"].merging(Self.words) { $1 }).error?.code == .ownerOnly)
        await Self.manage(r)
        #expect(await r.ask("link-remove", ["mac": "air"]).error?.code == .ownerOnly)          // Manage alone: no
        #expect(await link.calls.isEmpty)
        let a = await r.ask("link-remove", ["mac": "air"].merging(Self.words) { $1 }); #expect(a.error == nil, "\(a.text)")
        #expect(await link.calls == ["remove U-AIR"])
        // Never over SSH, whatever was said.
        let far = await r.ask("link-readd", ["mac": "U-AIR"].merging(Self.words) { $1 }, as: Rig.far); #expect(far.error?.code == .ownerOnly)
        // A person may, by any of its names.
        #expect(await r.ask("link-readd", ["mac": "Air"], as: Rig.app).error == nil); #expect(await link.calls == ["remove U-AIR", "readd U-AIR"])
    }

    @Test func anUnknownMacOrLinkingOffIsRefusedWithItsCode() async throws {
        let link = FakeLink([Self.air]), r = try await Rig(link: link); defer { r.done() }
        let u = await r.ask("link-remove", ["mac": "studio"], as: Rig.app)
        #expect(u.error?.code == .notFound && Self.said(u) == "link.unknown_mac"); #expect(try Wire.decode(Said.self, from: #require(u.data?["said"])).values == [.text("studio")])
        try await r.ctx.config.update { $0.linkOn = false }
        let off = await r.ask("link-readd", ["mac": "air"], as: Rig.app); #expect(off.error?.code == .notMet && Self.said(off) == "link.off")
        #expect(await link.calls.isEmpty)
    }

    @Test func removingAMacFromTheListAlsoRemovesItsLink() async throws {
        let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        let a = await r.ask("peer-remove", ["id": "mini"], as: Rig.app); #expect(a.error == nil && a.outcome == .complete)
        #expect(r.w.acts.contains("remove mini")); #expect(await link.calls == ["remove U-MINI"])
        // A Mac on the list from before there were hardware ids has no link to remove.
        let plain = FakeLink([]), q = try await Rig(link: plain); defer { q.done() }
        #expect(await q.ask("peer-remove", ["id": "mini"], as: Rig.app).error == nil); #expect(await plain.calls.isEmpty)
    }

    /// Taken off through its link, by a person here or by another Mac's decision in a round, a Mac loses its yes to share chats, as with
    /// peer-remove. On the list again it shares nothing until it is chosen again.
    @Test func removingThroughTheLinkForgetsTheYesToShareChats() async throws {
        for byRound in [false, true] {
            let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
            try await r.ctx.config.update { $0.peers[0].syncChats = true }
            try await ChatConsent(r.ctx.db).add("U-MINI"); #expect(try await ChatConsent(r.ctx.db).macs() == ["U-MINI"])
            if byRound { await link.set("U-MINI", .removed); await r.server.router.linkRound() }
            else { #expect(await r.ask("link-remove", ["mac": "mini"], as: Rig.app).error == nil) }
            #expect(r.w.acts.contains("remove mini"), "\(byRound)")
            #expect(try await ChatConsent(r.ctx.db).macs().isEmpty, "\(byRound)")
            try await r.ctx.config.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], syncChats: true, uuid: "U-MINI")] }
            #expect(try await r.server.router.sharing().allows(await r.ctx.config.value.peers[0]) == false, "\(byRound)")
        }
    }

    @Test func aMacThatJoinedGoesOnTheListWithChatsOffAndRaisesANotice() async throws {
        let link = FakeLink([Self.air]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await link.then(LinkEvent(kind: .joined, mac: "U-AIR", title: "Air"))
        await r.server.router.linkRound()
        #expect(await link.rounds == [["U-MINI"]])          // the hardware ids on the list
        let list = try #require(r.w.replaced.last); #expect(list.map(\.id) == ["mini", "air"])
        let p = try #require(list.last); #expect(!p.syncChats && p.uuid == "U-AIR" && p.title == "Air")
        #expect(p.hosts == ["me@host-a.local", "me@192.0.2.20"])        // plain ways only, each once
        let n = try await Self.open(r); #expect(n.count == 1 && LinkNotice.matches(n[0].ref, LinkNotice.joined("U-AIR")) && n[0].kind == NeedItem.asked && n[0].by == NeedItem.helper)
        // Removing it settles its notice.
        try await r.ctx.config.update { $0.peers.append(p) }
        #expect(await r.ask("link-remove", ["mac": "air"], as: Rig.app).error == nil); #expect(r.w.acts.contains("remove air")); #expect(try await Self.open(r).isEmpty)
    }

    @Test func aChangedKeyRaisesItsNoticeAndAddsNothing() async throws {
        var changed = Self.air; changed.state = .keyChanged
        let link = FakeLink([changed]), r = try await Rig(link: link); defer { r.done() }
        await link.then(LinkEvent(kind: .keyChanged, mac: "U-AIR", title: "Air"), LinkEvent(kind: .joined, mac: "U-AIR", title: "Air"))
        await r.server.router.linkRound()
        #expect(r.w.replaced.isEmpty)
        let n = try await Self.open(r); #expect(n.count == 1 && LinkNotice.matches(n[0].ref, LinkNotice.keyChanged("U-AIR")))
        #expect(await r.ask("link-readd", ["mac": "air"], as: Rig.app).error == nil)
        #expect(try await Self.open(r).allSatisfy { !LinkNotice.matches($0.ref, LinkNotice.keyChanged("U-AIR")) })
    }

    @Test func aRemovedMacLeavesTheList() async throws {
        let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await link.set("U-MINI", .removed); await link.then(LinkEvent(kind: .removed, mac: "U-MINI", title: "Mini"))
        await r.server.router.linkRound()
        #expect(r.w.acts.contains("remove mini")); #expect(await link.calls.isEmpty)       // the decision is already in a card
    }

    // MARK: Rounds that are made good from the status

    /// 1. LinkKit told of the join, and the helper stopped before acting on it. The next round puts it on the list anyway, and says so once.
    @Test func aJoinThatWasNeverActedOnIsMadeGoodAndToldOnce() async throws {
        let link = FakeLink([Self.air]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await r.server.router.linkRound()                       // no event at all: it was told before the stop
        let list = try #require(r.w.replaced.last); #expect(list.map(\.id) == ["mini", "air"] && list.last?.uuid == "U-AIR" && list.last?.syncChats == false)
        try await r.ctx.config.update { $0.peers = list }
        for _ in 0..<3 { await r.server.router.linkRound() }
        #expect(r.w.replaced.count == 1)
        #expect(try await Self.open(r).filter { LinkNotice.matches($0.ref, LinkNotice.joined("U-AIR")) }.count == 1)
        // Taken off the list by somebody, it stays off until a person adds it again.
        try await r.ctx.config.update { $0.peers = [list[0]] }
        await r.server.router.linkRound(); #expect(r.w.replaced.count == 1)
        #expect(await r.ask("link-readd", ["mac": "air"], as: Rig.app).error == nil)
        await r.server.router.linkRound(); #expect(try await soon { r.w.replaced.count == 2 })
    }

    /// 1. Put on the list, and the helper stopped before the notice: it is raised in the next round.
    @Test func aNoticeLostToAStopIsRaisedNextRound() async throws {
        let link = FakeLink([Self.air]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        let air = PeerSpec(id: "air", title: "Air", hosts: Router.linkHosts(Self.air), uuid: "U-AIR")
        try await r.ctx.config.update { $0.peers.append(air) }
        await r.server.router.setLinkMark("U-AIR", LinkMark(hosts: air.hosts, told: false, on: false))
        await r.server.router.linkRound()
        #expect(try await Self.open(r).filter { LinkNotice.matches($0.ref, LinkNotice.joined("U-AIR")) }.count == 1)
        #expect(await r.server.router.linkMark("U-AIR") == LinkMark(hosts: air.hosts, told: true, on: true))
        #expect(r.w.replaced.isEmpty)
    }

    /// 1. A removal that failed, here because the VPN goes through that Mac, is tried again every round until it works.
    @Test func aRemovalThatFailedIsTriedAgainEachRound() async throws {
        let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        try await r.ctx.config.update { $0.proxy.kind = "ssh"; $0.proxy.endpoint = "mini" }
        await link.set("U-MINI", .removed); await link.then(LinkEvent(kind: .removed, mac: "U-MINI", title: "Mini"))
        await r.server.router.linkRound(); await r.server.router.linkRound()
        #expect(!r.w.acts.contains("remove mini")); #expect(await r.ctx.config.value.peers.map(\.id) == ["mini"])
        try await r.ctx.config.update { $0.proxy.kind = "none"; $0.proxy.endpoint = nil }
        await r.server.router.linkRound()                       // no event this time: the status says removed
        #expect(r.w.acts.contains("remove mini"))
    }

    /// 2. The round read the status, then waited for the list. A removal that finished meanwhile is not undone.
    @Test func aRemovalWhileTheRoundWaitsForTheListIsNotUndone() async throws {
        let link = FakeLink([Self.air]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        let held: Set = ["macs.others"]; try await r.hub.desk.begin(held)
        await link.resetReads()
        let round = Task { await r.server.router.linkRound() }
        // The switch, the status kept after the round, and the look before waiting for the list.
        #expect(try await soon { let n = await link.rounds.count, k = await link.reads; return n == 1 && k >= 3 })
        await link.set("U-AIR", .removed)
        await r.hub.desk.end(held); await round.value
        #expect(r.w.replaced.isEmpty)
        #expect(try await Self.open(r).isEmpty)
    }

    /// 4. The settings are the one truth: LinkKit's switch follows them in every round, whichever way, and again after a failure.
    @Test func theSwitchFollowsTheSettingsEveryRound() async throws {
        let link = FakeLink([Self.air], on: true), r = try await Rig(link: link); defer { r.done() }
        // The helper stopped after LinkKit was turned on and before the settings said so.
        try await r.ctx.config.update { $0.linkOn = false }
        await r.server.router.linkRound()
        #expect(await link.calls == ["setOn false"]); #expect(await link.st.on == false); #expect(await link.rounds.isEmpty)
        await r.server.router.linkRound(); #expect(await link.calls == ["setOn false"])       // in line: nothing more
        // And the other way.
        try await r.ctx.config.update { $0.linkOn = true }
        await r.server.router.linkRound()
        #expect(await link.calls == ["setOn false", "setOn true"]); #expect(await link.rounds.count == 1)
        // A failure is tried again next time.
        await link.failing("setOn", Failure(.failed, "The setting could not be saved. Nothing was changed.", said: Said("link.switch_failed")))
        try await r.ctx.config.update { $0.linkOn = false }
        await r.server.router.linkRound(); await r.server.router.linkRound()
        #expect(await link.calls.suffix(2) == ["setOn false", "setOn false"]); #expect(await link.st.on)
        await link.failing("setOn", nil)
        await r.server.router.alignLink(); #expect(await link.st.on == false)      // as at start-up
    }

    /// 5. A Mac the link put on the list gets the ways its new card gives. One a person set by hand keeps its own.
    @Test func aJoinedMacGetsItsNewWaysAndAHandSetOneKeepsItsOwn() async throws {
        let link = FakeLink([Self.air, Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await r.server.router.linkRound()
        try await r.ctx.config.update { $0.peers = r.w.replaced.last! }
        await link.hosts("U-AIR", ["me@host-a.home.arpa", "me@192.0.2.9", "me@host-a.local"])
        await link.hosts("U-MINI", ["me@host-b.new"])
        await r.server.router.linkRound()
        let list = try #require(r.w.replaced.last)
        #expect(list.first { $0.id == "air" }?.hosts == ["me@host-a.home.arpa", "me@192.0.2.9", "me@host-a.local"])
        #expect(list.first { $0.id == "mini" }?.hosts == ["mini"])        // on the list by hand
        try await r.ctx.config.update { $0.peers = list }
        // Changed by hand afterwards: the link leaves it alone from then on.
        try await r.ctx.config.update { c in c.peers = c.peers.map { var p = $0; if p.id == "air" { p.hosts = ["air.vpn"] }; return p } }
        let n = r.w.replaced.count; await link.hosts("U-AIR", ["me@host-a.other"])
        await r.server.router.linkRound(); #expect(r.w.replaced.count == n)
        #expect(await r.server.router.linkMark("U-AIR")?.hosts == nil)
    }

    /// 6. The other Macs removed this one. Nothing joins, nothing leaves the list, and links says so.
    @Test func thisMacRemovedByTheOthersLeavesTheListAlone() async throws {
        let link = FakeLink([Self.air, Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await link.then(LinkEvent(kind: .removedHere, mac: "U-PRO", title: "Pro"))
        await r.server.router.linkRound()
        #expect(r.w.replaced.isEmpty && !r.w.acts.contains("remove mini") && !r.w.acts.contains("remove U-PRO"))
        #expect(try await Self.open(r).isEmpty)
        let a = await r.ask("links"); let st = try Wire.decode(LinkStatus.self, from: #require(a.data))
        #expect(st.problems.contains("link.removed_here") && a.text.contains("removed this Mac"))
        // Trusted again: a Mac that joins is told of, and goes on the list.
        await link.then(LinkEvent(kind: .joined, mac: "U-AIR", title: "Air"))
        await r.server.router.linkRound()
        #expect(r.w.replaced.last?.map(\.id) == ["mini", "air"])
    }

    // MARK: Who may take a Mac with a link off the list

    /// 3. peer-remove of a Mac with a link takes it off every Mac, so it needs what link-remove needs.
    @Test func peerRemoveOfALinkedMacNeedsWhatLinkRemoveNeeds() async throws {
        let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await Self.manage(r)
        let bare = await r.ask("peer-remove", ["id": "mini"])
        let words = await r.ask("link-remove", ["mac": "mini"])
        #expect(bare.error?.code == .ownerOnly && bare.text == words.text && bare.text.contains("Nothing was done."))
        let far = await r.ask("peer-remove", ["id": "mini"].merging(Self.words) { $1 }, as: Rig.far, via: "studio")
        #expect(far.error?.code == .ownerOnly)
        #expect(!r.w.acts.contains("remove mini")); #expect(await link.calls.isEmpty)
        let ok = await r.ask("peer-remove", ["id": "mini"].merging(Self.words) { $1 }); #expect(ok.error == nil && ok.outcome == .complete, "\(ok.text)")
        #expect(r.w.acts.contains("remove mini")); #expect(await link.calls == ["remove U-MINI"])
    }

    /// 3. Without a link it is as before: Manage is enough.
    @Test func peerRemoveWithoutALinkNeedsManageAsBefore() async throws {
        let link = FakeLink([]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await Self.manage(r)
        let a = await r.ask("peer-remove", ["id": "mini"]); #expect(a.error == nil && a.outcome == .complete, "\(a.text)")
        #expect(r.w.acts.contains("remove mini"))
    }

    // MARK: What LinkKit could not do

    /// 7. A failure from LinkKit is a refusal or partial, with its code, never success.
    @Test func whatLinkKitCouldNotDoIsNeverSaidAsDone() async throws {
        let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        let f = Failure(.failed, "The key could not be taken out of the SSH keys file.", fix: "Look at ~/.ssh/authorized_keys", said: Said("link.keys_not_written"))
        await link.failing("remove", f)
        let rm = await r.ask("link-remove", ["mac": "mini"], as: Rig.app)
        #expect(rm.outcome == .notDone && rm.error?.code == .failed && Self.said(rm) == "link.keys_not_written" && rm.text == f.message)
        #expect(!r.w.acts.contains("remove mini"))          // still on the list, as the key is still there
        let pr = await r.ask("peer-remove", ["id": "mini"], as: Rig.app)
        #expect(pr.outcome == .partial && Self.said(pr) == "link.keys_not_written" && pr.text.contains("was not removed"))
        await link.failing("readd", f)
        let back = await r.ask("link-readd", ["mac": "U-MINI"], as: Rig.app); #expect(back.outcome == .notDone && Self.said(back) == "link.keys_not_written")
        await link.failing("setOn", Failure(.failed, "Linking is off, but the app's lines could not be taken out of the SSH keys file.", said: Said("link.off_failed")))
        let sw = await r.ask("setup-set", ["action": "set", "values": .object(["macs.icloud": false])], as: Rig.app)
        #expect(sw.outcome == .notDone && sw.error?.said?.code == "link.off_failed"); #expect(await r.ctx.config.value.linkOn)
    }

    @Test func theSwitchTurnsLinkingOnAndOffAndStopsTheRounds() async throws {
        let link = FakeLink([Self.air]), r = try await Rig(link: link); defer { r.done() }
        func set(_ v: [String: JSONValue], _ more: [String: JSONValue] = [:], as p: PeerInfo = Rig.agent) async -> Answer { await r.ask("setup-set", ["action": "set", "values": .object(v)].merging(more) { $1 }, as: p) }
        // Manage with the owner's words, as the contract says: not at Existing permissions.
        #expect(await set(["macs.icloud": false], ["owner_said": "Turn off iCloud linking"]).error?.code == .ownerOnly)
        #expect(await link.calls.isEmpty)
        #expect(await set(["macs.icloud": false], as: Rig.app).error == nil)
        #expect(await link.calls == ["setOn false"]); #expect(await r.ctx.config.value.linkOn == false)
        await r.server.router.linkRound(); #expect(await link.rounds.isEmpty)
        await Self.manage(r)
        #expect(await set(["macs.icloud": true]).error?.code == .ownerOnly)
        #expect(await set(["macs.icloud": true], ["owner_said": "Turn iCloud linking back on"]).error == nil)
        #expect(await link.calls == ["setOn false", "setOn true"]); #expect(await r.ctx.config.value.linkOn)
        #expect(try await soon { await !link.rounds.isEmpty })
        // More names: a list of plain names, kept where LinkKit reads them.
        #expect(await set(["macs.extra_names": .array(["Mini.tailnet.ts.net", "100.64.0.7"])]).error == nil)
        #expect(await r.ctx.config.value.linkExtraNames == ["mini.tailnet.ts.net", "100.64.0.7"])
        #expect(await set(["macs.extra_names": .array(["me@host"])]).error?.code == .usage)
        // facts.json has the states and counts beside the fleet, as the last round left them.
        #expect(try await soon { await r.server.router.linkFacts()?["on"]?.bool == true })
        let url = r.folder.appending(path: "facts-links.json"); await Scheduler.writeFacts(await r.hub.facts(), links: await r.server.router.linkFacts(), to: url)
        let f = try Wire.decoder().decode(JSONValue.self, from: Data(contentsOf: url))
        #expect(f["links"]?["on"]?.bool == true && f["links"]?["macs"]?.double == 1 && f["links"]?["states"]?["joining"]?.double == 1 && f["links"]?["listed"]?.double == 0)
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("192.0.2.20"))
    }

    @Test func aMacIsReachedAsTheLoginItsCardNames() {
        let m = LinkMac(id: "U-X", macID: "x", title: "X", hosts: ["host-c.local", "192.0.2.2", "other@host-c.vpn", "-o bad"], state: .joining, listed: false, user: "someone")
        #expect(Router.linkHosts(m) == ["someone@host-c.local", "someone@192.0.2.2", "other@host-c.vpn"])
        var odd = m; odd.user = "-oProxy"; #expect(Router.linkHosts(odd) == ["host-c.local", "192.0.2.2", "other@host-c.vpn"])
    }
}
