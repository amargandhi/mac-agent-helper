import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Notes what it was asked, and how many moves ran at once.
private actor Mover: StorageService {
    var asked: [String] = [], now = 0, peak = 0, finished = 0, seconds: Double, phase: StorePhase
    init(seconds: Double = 0.05, phase: StorePhase = .switched) { self.seconds = seconds; self.phase = phase }
    private func one(_ s: String, _ p: StorePhase, _ r: String?) -> StoreStatus { StoreStatus(spec: StoreSpec(id: s, tool: .claude, title: s, path: "/x"), phase: p, rootID: r, resolvedPath: "/x", bytes: 1, files: 3, keptOriginal: nil, progress: nil, health: .ok, message: "Waiting for a quiet moment.") }
    func status() -> StorageStatus { StorageStatus(roots: [], stores: [one("a", .original, nil), one("done", .switched, "ssd")]) }
    func addRoot(_ r: StorageRoot) -> StorageRoot { r }; func removeRoot(_ id: String) {}
    func plan(store: String, to rootID: String?) -> StorePlan { StorePlan(store: store, from: "/x", to: "/y", bytes: 1, files: 1, freeAtTarget: 9, openFiles: 0, blockers: [], warnings: []) }
    func move(store: String, to rootID: String?, progress: @escaping @Sendable (StoreStatus) -> Void) async throws -> StoreStatus {
        asked.append(store); now += 1; peak = max(peak, now); defer { now -= 1; finished += 1 }; try await Task.sleep(for: .seconds(seconds)); return one(store, phase, phase == .verifying ? nil : rootID)
    }
    func deleteKeptOriginal(store: String, path: String) -> Int64 { 0 }; func tick() -> [EventItem] { [] }
}

struct MoveQueueTests {
    private func texts(_ r: Rig) async throws -> [String] { try await r.ctx.db.events(from: .distantPast).map(\.text) }
    private func left(_ r: Rig) async throws -> Int { try await r.ctx.db.run("SELECT * FROM server_move").count }

    /// A move asked for while the last one's reading is still coming in must not start a second worker.
    @Test func neverTwoAtOnce() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.storageDelay = 0.3; let m = Mover(seconds: 0.4), q = MoveQueue(hub: r.hub, storage: m, ctx: r.ctx); try await q.load()
        #expect(try await q.add("a", "ssd") == (true, false)); #expect(try await q.add("b", "ssd") == (true, true)); #expect(try await q.add("b", "ssd").new == false)
        #expect(try await soon { await m.finished >= 1 }); #expect(try await q.add("c", nil).new); #expect(await q.busy)
        #expect(try await soon { await !q.busy }); #expect(await m.asked == ["a", "b", "c"]); #expect(await m.peak == 1); #expect(try await left(r) == 0)
    }
    /// The helper stops while one is copied and another waits. The next one starts the waiting move once, and says what is known about the other.
    @Test func aRestartKeepsWhatWasPromised() async throws {
        let r = try await Rig(); defer { r.done() }; let old = Mover(seconds: 600), was = MoveQueue(hub: r.hub, storage: old, ctx: r.ctx); try await was.load()
        _ = try await was.add("a", "ssd"); #expect(try await soon { await old.asked == ["a"] }); _ = try await was.add("b", "ssd"); #expect(try await left(r) == 2)
        let m = Mover(), q = MoveQueue(hub: r.hub, storage: m, ctx: r.ctx); try await q.load()
        #expect(await q.has("a")); #expect(await q.has("b")); #expect(await q.busy); #expect(try await q.add("b", "ssd").new == false); #expect(await m.asked.isEmpty)
        await q.resume(); #expect(try await soon { await !q.busy }); #expect(await m.asked == ["b"]); #expect(try await left(r) == 0)
        #expect(try await r.hub.needs.open().contains { $0.item.text.contains("Moving a did not finish") }); #expect(try await texts(r).contains { $0.contains("b moved: 3 files") })
        // One that StorageKit had finished by then is not called a failure.
        try await r.ctx.db.run("INSERT INTO server_move(store,root,place,state,at) VALUES('done','ssd','','running',0)"); let z = MoveQueue(hub: r.hub, storage: m, ctx: r.ctx); try await z.load(); await z.resume()
        #expect(try await soon { await !z.busy }); #expect(try await texts(r).contains { $0.contains("while done was being moved. The move is finished.") }); #expect(await m.asked == ["b"])
    }
    @Test func aPlaceThatChangedMeanwhileGetsNothing() async throws {
        let r = try await Rig(); defer { r.done() }; let m = Mover(), q = MoveQueue(hub: r.hub, storage: m, ctx: r.ctx)
        func root(_ drive: String) -> StorageRoot { StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: drive, path: "/Volumes/ssd/x") }
        try await r.ctx.config.update { $0.roots = [root("one")] }; try await q.load()
        try await r.ctx.db.run("INSERT INTO server_move(store,root,place,state,at) VALUES('b','ssd',?,'queued',0)", [.text("one\n/Volumes/ssd/x")]); try await r.ctx.config.update { $0.roots = [root("two")] }
        let next = MoveQueue(hub: r.hub, storage: m, ctx: r.ctx); try await next.load(); await next.resume(); #expect(try await soon { await !next.busy })
        #expect(await m.asked.isEmpty); #expect(try await left(r) == 0); #expect(try await r.hub.needs.open().contains { $0.item.text.contains("Moving b did not finish") })
    }
    @Test func aStoreThatStillWaitsIsNotCalledMoved() async throws {
        let r = try await Rig(); defer { r.done() }; let m = Mover(phase: .verifying), q = MoveQueue(hub: r.hub, storage: m, ctx: r.ctx); try await q.load()
        _ = try await q.add("a", "ssd"); #expect(try await soon { await !q.busy }); let t = try await texts(r); #expect(t.contains { $0.contains("a was copied and is not switched yet") } && !t.contains { $0.contains("moved:") })
    }
    @Test func onlyWhatIsWrittenDownIsPromised() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); try await r.ctx.db.run("CREATE TRIGGER t BEFORE INSERT ON server_move BEGIN SELECT RAISE(ABORT,'full'); END")
        let a = await r.ask("storage-move", ["store": "claude-projects", "root": "ssd"], as: Rig.app); #expect(a.error != nil && !a.text.contains("Started")); #expect(!r.w.acts.contains("move claude-projects"))
    }
}
