import Testing
import Foundation
@testable import HelperCore
@testable import LinkKit

// Approved once by the owner (30 December 2026): a card that verifies is not let in until a person approves it on a trusted Mac.

@Suite struct ApprovalTests {
    @Test func aCardNobodyApprovedGetsNoKeyLineAndWaits() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        let ev = await w.rounds([a, b], approve: false)
        #expect(!a.lets(in: b) && !b.lets(in: a))
        #expect(!a.knownHosts().contains("macbook-air.local"))
        let m = try #require(await a.engine.status().macs.first { $0.id == b.uuid })
        #expect(m.state == .joining && m.isWaiting)
        #expect(ev["Mac mini"]?.filter { $0.kind == .waiting }.map(\.mac) == [b.uuid])        // said once
        #expect(ev["Mac mini"]?.contains { $0.kind == .joined } == false)
        // On the list or not, a waiting Mac is never ready.
        _ = await a.engine.round(listed: [b.uuid], answered: [b.uuid: w.clock.now])
        #expect(await a.state(of: b) == .joining && !a.lets(in: b))
    }

    @Test func oneApprovalReachesASecondMacThroughTheCard() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])                                   // the owner approved each on the other
        #expect(a.lets(in: b) && b.lets(in: a))
        let c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c], approve: false)
        #expect(!a.lets(in: c) && !b.lets(in: c))
        // Approved once, on the Mac mini.
        try await a.engine.readd(c.uuid)
        #expect(a.lets(in: c))
        _ = await w.rounds([a, b, c], approve: false)
        #expect(b.lets(in: c))                                       // through the mini's signed card
        #expect(await b.engine.status().macs.first { $0.id == c.uuid }?.isWaiting == false)
        // The new Mac trusts nobody yet. Approving the mini there brings it the Air too, through the mini's card.
        #expect(!c.lets(in: a) && !c.lets(in: b))
        try await c.engine.readd(a.uuid)
        _ = await w.rounds([a, b, c], approve: false)
        #expect(c.lets(in: a) && c.lets(in: b))
    }

    @Test func aPlantedCardCannotApproveAnother() async throws {
        let w = try World(); let a = try await w.mac("Mac mini")
        let x = try await w.mac("Planted one"), y = try await w.mac("Planted two")
        _ = await w.rounds([a, x, y], approve: false)
        // Each planted card says the other is added.
        try await x.engine.readd(y.uuid); try await y.engine.readd(x.uuid)
        _ = await w.rounds([a, x, y], approve: false)
        #expect(!a.lets(in: x) && !a.lets(in: y))
        #expect(await a.engine.status().macs.allSatisfy { $0.isWaiting })
    }

    @Test func aMacLinkedBeforeTheUpgradeStaysTrustedAndANewOneWaits() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        #expect(a.lets(in: b))
        // As state written before approval was needed: no decision about b, never migrated. b's key is in a's authorized_keys.
        var m = try Wire.decoder().decode(LinkEngine.Memory.self, from: Data(try #require(try await a.db.get("link.state")).utf8))
        m.mine = [:]; m.decisions = [:]; m.approvalsMigrated = nil; m.waitingSaid = nil
        try await a.db.set("link.state", String(decoding: try Wire.encoder().encode(m), as: UTF8.self))
        let a2 = LinkEngine(HelperContext(config: try ConfigStore(url: a.home.appending(path: "config.json"), title: a.name), db: a.db), setup: a.setup)
        let c = try await w.mac("Studio"); _ = await c.engine.round(listed: [])
        let ev = await a2.round(listed: [])
        #expect(a.lets(in: b))
        #expect(!ev.contains { $0.kind == .waiting && $0.mac == b.uuid })
        #expect(await a2.status().macs.first { $0.id == b.uuid }?.isWaiting == false)
        #expect(!a.lets(in: c) && ev.contains { $0.kind == .waiting && $0.mac == c.uuid })   // not let in before: waits
        // Once only: a card seen later waits too.
        let d = try await w.mac("Mac Pro"); _ = await d.engine.round(listed: []); _ = await a2.round(listed: [])
        #expect(!a.lets(in: d))
    }

    @Test func removalStillWorksAfterApproval() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        #expect(a.lets(in: c) && b.lets(in: c))
        try await a.engine.remove(c.uuid)
        #expect(!a.lets(in: c))
        _ = await w.rounds([a, b, c], approve: false)
        #expect(!b.lets(in: c)); #expect(await b.state(of: c) == .removed)
        // Added back by a person: let in again, everywhere, with no second approval.
        try await a.engine.readd(c.uuid)
        _ = await w.rounds([a, b, c], approve: false)
        #expect(a.lets(in: c) && b.lets(in: c))
    }
}
