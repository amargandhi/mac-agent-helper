import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Review of 30 December 2026: ready needs an answer over SSH (A), and adding back a removed Mac whose key changed still needs Trust (B).
@Suite struct LinkReadyTests {
    static let mini = LinkMac(id: "U-MINI", macID: "mini", title: "Mini", hosts: ["me@studio.example.com"], state: .joining, listed: true)

    @Test func aRoundHandsLinkKitOnlyTheMacsThatAnsweredLately() async throws {
        let link = FakeLink([Self.mini]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        // On the list, never asked: nothing to hand over, so it stays joining.
        await r.server.router.linkRound()
        #expect(await link.answers.last == [:])
        #expect(await link.status().macs.first?.state == .joining)
        // It answered with a live reading: its hardware ID goes in with the time of that answer, and it is ready.
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers()
        await r.server.router.linkRound()
        let answered = try #require(await link.answers.last)
        #expect(Set(answered.keys) == ["U-MINI"])
        #expect(await link.status().macs.first?.state == .ready)
        // A reading that is not live is not an answer.
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", state: .lastKnown)]; await r.hub.refreshPeers()
        await r.server.router.linkRound()
        #expect(await link.answers.last == [:])
    }

    @Test func addingBackARemovedMacWithAChangedKeyKeepsTheWarningAndSaysTrustIsStillNeeded() async throws {
        var removed = Self.mini; removed.state = .removed; removed.listed = false
        let link = FakeLink([removed]), r = try await Rig(link: link); defer { r.done() }
        await link.readdLeaves("U-MINI", .keyChanged)
        let a = await r.ask("link-readd", ["mac": "U-MINI"], as: Rig.app)
        #expect(a.error == nil && a.outcome == .complete)
        #expect(a.text.contains("changed") && a.text.contains("not let in") && !a.text.contains("let in again"))
        #expect(a.next == ["agentbar link-readd U-MINI"])
        let n = try await LinkTests.open(r)
        #expect(n.filter { LinkNotice.matches($0.ref, LinkNotice.keyChanged("U-MINI")) }.count == 1)
        // Trust: the second decision lets it in, and the warning goes.
        await link.readdLeaves("U-MINI", .joining)
        let b = await r.ask("link-readd", ["mac": "U-MINI"], as: Rig.app)
        #expect(b.error == nil && b.text.contains("let in again"))
        #expect(try await LinkTests.open(r).allSatisfy { !LinkNotice.matches($0.ref, LinkNotice.keyChanged("U-MINI")) })
        #expect(await link.calls == ["readd U-MINI", "readd U-MINI"])
    }

    @Test func aMacWaitingForApprovalStaysOffTheListAndOnlyTheOwnerApprovesIt() async throws {
        var new = LinkTests.air; new.waiting = true
        let link = FakeLink([new]), r = try await Rig(uuid: "U-MINI", link: link); defer { r.done() }
        await link.then(LinkEvent(kind: .waiting, mac: "U-AIR", title: "Air"))
        await r.server.router.linkRound()
        #expect(r.w.replaced.isEmpty)                                   // not put on the list, not reached
        let n = try await LinkTests.open(r)
        #expect(n.count == 1 && LinkNotice.matches(n[0].ref, LinkNotice.waiting("U-AIR")) && n[0].text.contains("waiting for approval"))
        // An agent alone, or Manage without the owner's words: no.
        #expect(await r.ask("link-readd", ["mac": "air"]).error?.code == .ownerOnly)
        await LinkTests.manage(r)
        #expect(await r.ask("link-readd", ["mac": "air"]).error?.code == .ownerOnly)
        #expect(await link.calls.isEmpty)
        // A person approves it.
        let a = await r.ask("link-readd", ["mac": "air"], as: Rig.app)
        #expect(a.error == nil && a.text.contains("is approved and allowed on this Mac."))
        #expect(await link.calls == ["readd U-AIR"])
        #expect(try await LinkTests.open(r).allSatisfy { !LinkNotice.matches($0.ref, LinkNotice.waiting("U-AIR")) })
    }
}
