import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

@Suite struct LookCorrectionCacheTests {
    @Test func sameHourCorrectionsAndCoverageInvalidateTheSharedWalk() async throws {
        let source = MadeUp([MadeUp.run(1)]), helper = LookTests()
        let rig = try await helper.rig(source)
        defer { rig.done() }
        let db = rig.ctx.db
        try await db.run("CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL,output INTEGER)")
        try await db.run("INSERT INTO usage_request VALUES(1,1000,100)")
        try await db.run("CREATE TABLE run_peer(mac TEXT PRIMARY KEY,complete INTEGER)")
        try await db.run("INSERT INTO run_peer VALUES('mini',1)")
        #expect(try await helper.look(rig, "tokens").look.tokens == 100)
        try await db.set("unrelated", "a")
        _ = try await helper.look(rig, "done")
        #expect(source.asked.count == 1)
        for tokens in [40, 60] {
            try await db.run("UPDATE usage_request SET output=? WHERE key=1", [.int(Int64(tokens))])
            source.all = [MadeUp.run(1, tokens: tokens)]
            #expect(try await helper.look(rig, "tokens").look.tokens == tokens)
            _ = try await helper.look(rig, "circles")
        }
        #expect(source.asked.count == 3)
        try await db.run("UPDATE run_peer SET complete=0")
        source.coverage.macs[1].complete = false
        #expect(try await helper.look(rig, "done").look.isSettled == false)
        try await db.run("DELETE FROM usage_request")
        source.all = []
        #expect(try await helper.look(rig, "tokens").look.tokens == nil)
    }

    @Test func changedPriceInvalidatesModelComparison() async throws {
        let helper = LookPairTests()
        let source = MadeUpModels([LookPairTests.run(1, LookPairTests.old), LookPairTests.run(2, LookPairTests.new)])
        let rig = try await helper.rig(source)
        defer { rig.done() }
        _ = try await helper.look(rig)
        let before = source.summaries
        _ = try await helper.look(rig)
        #expect(source.summaries == before)
        let entry: JSONValue = .object(["model": .string(LookPairTests.new), "prices": .array([
            .object(["from": "2026-12-21", "input": 4, "output": 20, "cache_read": 0.2])
        ])])
        _ = try await rig.ctx.catalogue.set(entry, source: Catalogue.pricePage(.claude), by: "owner", owner: true, now: Catalogue.seeded.start)
        _ = try await helper.look(rig)
        #expect(source.summaries > before)
    }

    @Test func clearDuringWalkRefusesTheOldAnswer() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let router = rig.server.router, db = rig.ctx.db
        let mark = try await router.lookMark()
        await #expect(throws: Failure.self) {
            _ = try await router.checkedLook(mark.key, mark) {
                try await db.set("records.change", "cleared")
                return LookAnswer(.tokens, from: .distantPast, to: .distantFuture, zone: "GMT")
            }
        }
    }
}
