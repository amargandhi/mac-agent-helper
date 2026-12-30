import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct MoveCompletionEvidenceTests {
    @Test func anAwayStoreIsNotFinishedOnRestart() async throws {
        let r = try await Rig(); defer { r.done() }
        let storage = FakeStorage(w: r.w), q = MoveQueue(hub: r.hub, storage: storage, ctx: r.ctx)
        var away = storage.one(.away, nil)
        away.spec.id = "away-store"; away.rootID = "ssd"; r.w.stores = [away]
        try await r.ctx.db.run("INSERT INTO server_move(store,root,place,state,at) VALUES('away-store','ssd','','running',0)")
        try await q.load(); await q.resume()
        #expect(try await soon { await !q.busy })
        let events = try await r.ctx.db.events(from: .distantPast).map(\.text)
        #expect(!events.contains { $0.contains("The move is finished") })
        #expect(events.contains { $0.contains("Move of away-store did not finish") })
        #expect(!r.w.acts.contains("move away-store"))
    }

    @Test func aDifferentDestinationIsNotLoggedAsSuccess() async throws {
        let r = try await Rig(); defer { r.done() }
        let q = MoveQueue(hub: r.hub, storage: FakeStorage(w: r.w), ctx: r.ctx)
        try await q.load()
        // The fake always reports a switch to ssd.
        _ = try await q.add("claude-projects", "another")
        #expect(try await soon { await !q.busy })
        let events = try await r.ctx.db.events(from: .distantPast).map(\.text)
        #expect(r.w.acts.contains("move claude-projects"))
        #expect(!events.contains { $0.contains("Claude chats moved:") })
        #expect(events.contains { $0.contains("Move of claude-projects did not finish") })
    }
}
