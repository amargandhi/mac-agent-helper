import Foundation
import HelperCore

/// Moves of whole stores: one at a time, in the order they were asked for. Each is written down before it is promised, so a restart does not lose it.
actor MoveQueue {
    private struct Job { let seq: Int64, store: String, root: String?, place: String }
    private let hub: Hub, storage: StorageService, ctx: HelperContext
    private var waiting: [Job] = [], cut: [Job] = [], active: String?
    init(hub: Hub, storage: StorageService, ctx: HelperContext) { self.hub = hub; self.storage = storage; self.ctx = ctx }

    /// What the last helper left. Nothing starts before `resume`.
    func load() async throws {
        try await ctx.db.run("CREATE TABLE IF NOT EXISTS server_move(seq INTEGER PRIMARY KEY AUTOINCREMENT, store TEXT NOT NULL, root TEXT, place TEXT NOT NULL, state TEXT NOT NULL, at REAL NOT NULL)")
        for r in try await ctx.db.run("SELECT * FROM server_move ORDER BY seq") {
            guard let n = r["seq"]?.int, let s = r["store"]?.string else { continue }
            let j = Job(seq: n, store: s, root: r["root"]?.string, place: r["place"]?.string ?? ""); if r["state"]?.string == "queued" { waiting.append(j) } else { cut.append(j) }
        }
    }
    func resume() { if !cut.isEmpty || !waiting.isEmpty { begin() } }
    var busy: Bool { active != nil || !waiting.isEmpty || !cut.isEmpty }
    func has(_ store: String) -> Bool { active == store || adding.contains(store) || (waiting + cut).contains { $0.store == store } }

    /// False when that store is already here. `behind`: another move goes first.
    func add(_ store: String, _ root: String?) async throws -> (new: Bool, behind: Bool) {
        guard !has(store) else { return (false, false) }
        adding.insert(store); defer { adding.remove(store) }
        let place = await Self.place(root, ctx.config.value)
        guard let n = try await ctx.db.run("INSERT INTO server_move(store,root,place,state,at) VALUES(?,?,?,'queued',?) RETURNING seq", [.text(store), root.map { .text($0) } ?? .null, .text(place), .real(Date().timeIntervalSince1970)]).first?["seq"]?.int else { throw Failure(.failed, "The move could not be noted. Nothing was started.", retry: "safe") }
        let behind = busy; waiting.append(Job(seq: n, store: store, root: root, place: place)); begin(); return (true, behind)
    }
    private var adding: Set<String> = []
    /// The folder and drive that were agreed to. A place can be taken off the list and another added under the same id.
    private static func place(_ root: String?, _ c: Config) -> String { guard let root else { return "original" }; return c.roots.first { $0.id == root }.map { "\($0.driveID ?? "")\n\($0.path)" } ?? "" }

    private func begin() { if active == nil { active = ""; Task(executorPreference: Lanes.work) { await self.drain() } } }
    /// `active` stays until the last reading is in, so a second worker never starts beside this one.
    private func drain() async {
        defer { active = nil }
        while let j = cut.first { active = j.store; await settle(j); await drop(j); cut.removeFirst() }
        while !waiting.isEmpty {
            let j = waiting.removeFirst(); active = j.store
            await run(j)
            await drop(j); await hub.refreshStorage()
        }
    }
    private func run(_ j: Job) async {
        // Once it is marked, a restart looks at what happened instead of starting it again.
        do { try await ctx.db.run("UPDATE server_move SET state='running' WHERE seq=?", [.int(j.seq)]) } catch { return await failed(j, "It could not be noted that it began, so it was not started.") }
        let h = hub, was = await hub.storage.value?.stores.first { $0.id == j.store }; await h.beginMoving(j.store)
        do {
            // Check the agreed drive and path after waiting for the journal and hub, just before handing over.
            guard await Self.place(j.root, ctx.config.value) == j.place else {
                throw Failure(.notMet, "The place it was going to has changed. Nothing was copied.")
            }
            let r = try await storage.move(store: j.store, to: j.root) { p in Task { await h.setMoving(p) } }
            if r.phase == .verifying { await hub.log("storage", "\(r.spec.title) was copied and is not switched yet. \(Text.safe(r.message, max: 100))") }
            else if Self.isThere(r, j.root) {
                // Asking for the current place calls off a waiting move. StorageKit reports that itself.
                if was == nil || was?.rootID != j.root { await hub.log("storage", "\(r.spec.title) moved: \(Say.n(r.files, "file")), \(Text.bytes(r.bytes)). \(Text.safe(r.message, max: 80))") }
                await hub.moveSettled(j.store)
            } else { await failed(j, "The new place could not be confirmed. See MacAgentHelper show storage.") }
        } catch { await failed(j, Router.failed("", error).text) }
        await hub.endMoving(j.store)
    }
    /// Only a store that is where it was asked to be has moved.
    private static func isThere(_ s: StoreStatus, _ root: String?) -> Bool { s.rootID == root && s.phase == (root == nil ? .original : .switched) }
    /// It was under way when the helper stopped. StorageKit has put its own notes right by the time it answers.
    private func settle(_ j: Job) async {
        let s = await storage.status().stores.first { $0.id == j.store }
        if let s, Self.isThere(s, j.root) || s.phase == .verifying {
            if Self.isThere(s, j.root) { await hub.moveSettled(j.store) }
            return await hub.log("storage", "The helper restarted while \(j.store) was being moved. \(s.phase == .verifying ? "It is copied and not switched yet." : "The move is finished.")")
        }
        await failed(j, "The helper restarted during it. See MacAgentHelper show storage, then ask again to carry on.")
    }
    private func failed(_ j: Job, _ why: String) async {
        await hub.log("storage", "Move of \(j.store) did not finish. \(why)")
        await hub.moveFailed(j.store, to: j.root, why)
    }
    private func drop(_ j: Job) async { _ = try? await ctx.db.run("DELETE FROM server_move WHERE seq=?", [.int(j.seq)]) }
}
