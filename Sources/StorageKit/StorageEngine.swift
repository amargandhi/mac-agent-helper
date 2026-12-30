import Foundation
import HelperCore

/// Moves the tools' own folders to a place the owner chose, and keeps them working when that place goes away.
/// The tool always uses the same path; a link there points to the real folder.
public actor StorageEngine: StorageService {
    let config: ConfigStore, db: Database, catalog: StoreCatalog
    var states: [String: StoreState] = [:], loaded = false
    var showing: [String: StoreStatus] = [:]        // stores being moved right now
    var busy: Set<String> = [], rechecked: Set<String> = [], jobs: [String: Job] = [:], queue: [String: [CheckedContinuation<Void, Never>]] = [:], manifests: [String: Manifest] = [:]
    var asking: [String: (id: UUID, answer: Task<(any Sendable)?, Never>)] = [:], misses: [String: Int] = [:], news: [EventItem] = [], counting: Set<String> = [], going: [String: String] = [:], leaving: Set<String> = []       // places that moves are going to, and places being removed
    var countPause: [String: TimeInterval] = [:], counts = 0      // how long each size is good for, and how many times a folder was counted
    private var stalledCounts: [String: Job] = [:]
    var macID = ""
    // Tests only.
    var crashAt: String?, probeSeconds: TimeInterval = 8, stall: TimeInterval = 90, watchAll = false
    var during: (@Sendable (String) async -> Void)?, afterSwap: (@Sendable () -> Void)?, glanceAt: @Sendable (String) -> Entry? = { FS.lstat($0) }
    func set(probe: TimeInterval, glanceAt: @escaping @Sendable (String) -> Entry?) { probeSeconds = probe; self.glanceAt = glanceAt }
    func set(stall: TimeInterval) { self.stall = stall }
    struct Crash: Error {}

    public init(_ context: HelperContext) { config = context.config; db = context.db; catalog = StoreCatalog() }
    init(_ context: HelperContext, home: String) { config = context.config; db = context.db; catalog = StoreCatalog(home: home); watchAll = true }
    func testing(crashAt: String? = nil, during: (@Sendable (String) async -> Void)? = nil, afterSwap: (@Sendable () -> Void)? = nil) { self.crashAt = crashAt; self.during = during; self.afterSwap = afterSwap }

    // MARK: Loading
    func ready() async throws {
        guard !loaded else { return }
        try await Manifest.prepare(db); let c = await config.value; macID = c.macID
        var ids = Set(c.storeRoots.keys)
        for k in try await noted() { ids.insert(k) }
        for spec in await specs(moved: ids) {
            if var s = try await StoreState.load(db, spec.id) { states[s.id] = s; if s.move != nil { try await recover(&s) } }
            else if FS.lstat(spec.path)?.kind == .link, let to = FS.readlink(spec.path), let r = c.roots.first(where: { to.hasPrefix($0.path + "/" + c.macID + "/" + spec.id) }) {
                states[spec.id] = StoreState(id: spec.id, path: spec.path, rootID: r.id, live: to)   // our link, though the notes were lost
            }
        }
        loaded = true
    }
    private func noted() async throws -> [String] { try await db.run("SELECT k FROM kv WHERE k LIKE 'storage/%'").compactMap { $0["k"]?.string.map { String($0.dropFirst(8)) } } }
    /// Only folders that exist, or that we have moved before. One that does not answer is left out until it does, so it cannot hold up the others.
    func specs(moved: Set<String>? = nil) async -> [StoreSpec] {
        let c = await config.value, moved = moved ?? Set(states.values.filter { $0.rootID != nil }.map(\.id)), all = catalog.candidates(extraClaude: c.claudeFolders)
        func isPlace(_ e: Entry?) -> Bool { e?.kind == .dir || e?.kind == .link }
        var out = all.own.filter { moved.contains($0.id) || isPlace(FS.lstat($0.path)) }
        for s in all.added { if let e = await glance(s.path), moved.contains(s.id) || isPlace(e.entry) { out.append(s) } }
        return out
    }
    struct Glance: Sendable { var entry: Entry? }
    /// Looks at a path that may be on a drive. nil: no answer.
    func glance(_ p: String) async -> Glance? { let look = glanceAt; return await ask("look|" + p) { Glance(entry: look(p)) } }
    /// One question to a drive, however many are waiting for the answer. nil: none in time. After that nobody asks it again until the first call has come back.
    private func ask<T: Sendable>(_ key: String, _ f: @escaping @Sendable () -> T) async -> T? {
        if let a = asking[key] { return await a.answer.value as? T }
        let id = UUID(), me = self, t = probeSeconds
        let answer = Task<(any Sendable)?, Never> { await Work.timed(t) { () -> T in let r = f(); Task { await me.answered(key, id) }; return r } }
        asking[key] = (id, answer); return await answer.value as? T
    }
    private func answered(_ key: String, _ id: UUID) { if asking[key]?.id == id { asking[key] = nil } }
    func spec(_ id: String) async throws -> StoreSpec {
        let all = await specs()
        if let s = all.first(where: { $0.id == id }) { return s }
        throw oops(.notFound, "There is no store called \(Text.safe(id)) on this Mac. Nothing was changed.", fix: all.isEmpty ? "See the names with: MacAgentHelper show storage" : "Choose \(all.map { Text.safe($0.id) }.joined(separator: ", ")).")
    }
    func state(_ s: StoreSpec) -> StoreState { states[s.id] ?? StoreState(id: s.id, path: s.path, live: s.path) }
    /// Only the drive check (`away`) may change the stand-in. A move that was running when the drive went away must not undo it with its older notes.
    /// Notes are used only once they are saved. One save at a time per store, so the newest one is the last.
    func keep(_ s: StoreState, away: Bool = false) async throws {
        let turn = "notes/" + s.id; await takeTurn(turn); defer { passTurn(turn) }
        var s = s; if !away { s.standIn = states[s.id]?.standIn }; try await s.save(db); states[s.id] = s
    }
    /// For a store that something else may be working on: changes the stand-in and nothing else.
    func keepStandIn(_ id: String, _ here: StoreState.StandIn) async throws {
        let turn = "notes/" + id; await takeTurn(turn); defer { passTurn(turn) }
        guard var s = states[id] else { return }; s.standIn = here; try await s.save(db); states[id]?.standIn = here
    }
    func manifest(_ set: String) async throws -> Manifest { if let m = manifests[set] { return m }; let m = try await Manifest.load(db, set: set); manifests[set] = m; return m }
    func root(_ id: String?) async -> StorageRoot? { guard let id else { return nil }; return await config.value.roots.first { $0.id == id } }
    func tell(_ kind: String, _ text: String) { news.append(EventItem(mac: macID, kind: kind, text: Text.safe(text, max: 160))) }

    enum Reach: Sendable { case yes, no, hung }
    /// Is the drive attached and answering, and is the folder there?
    func reach(_ r: StorageRoot, folder: String? = nil) async -> Reach {
        let look = glanceAt, a = await ask([r.id, r.path, r.driveID ?? "", folder ?? ""].joined(separator: "|")) { () -> Bool in
            Mounts.attached(r) && (folder.map { p in look(p)?.kind == .dir && opendir(p).map { closedir($0) == 0 } ?? false } ?? true)
        }
        return a.map { $0 ? .yes : .no } ?? .hung
    }

    // MARK: Places
    /// The lasting name of the drive that is at a path under /Volumes now. Nil: none is, or it did not say.
    private func onNow(_ path: String) async -> String? {
        guard path.hasPrefix("/Volumes/") else { return nil }
        return await Work.timed(probeSeconds) { Mounts.holding(path).flatMap { $0.point.hasPrefix("/Volumes/") ? Mounts.identity($0) : nil } } ?? nil
    }
    public func addRoot(_ r: StorageRoot) async throws -> StorageRoot {
        try await ready()
        var r = r; r.path = URL(fileURLWithPath: (r.path as NSString).expandingTildeInPath).standardizedFileURL.path; r.title = Text.safe(r.title, max: 40)
        while r.path.count > 1 && r.path.hasSuffix("/") { r.path.removeLast() }
        if r.id.isEmpty { r.id = Text.slug(r.title) }; if r.id.isEmpty || r.id == "original" { r.id = "place-" + Text.shortHash(r.path) }
        let c = await config.value
        // Another drive can have the name of one that is on the list. It gets a line of its own, and what is on the first one stays with that.
        let at = c.roots.filter { $0.path == r.path }, now = at.isEmpty ? nil : await onNow(r.path)
        let path = r.path, isSame: @Sendable (StorageRoot) -> Bool = { o in o.path == path && (now == nil || o.driveID == nil || o.driveID!.lowercased() == now!.lowercased()) }
        if let same = at.first(where: isSame) { return same }; if let now { r.driveID = now }
        if c.roots.contains(where: { $0.id == r.id }) { r.id += "-" + Text.shortHash(r.path + (at.isEmpty ? "" : now ?? "")) }
        guard r.path.hasPrefix("/"), r.path != "/" else { throw oops(.usage, "That is not a folder that can be used. Nothing was added.") }
        for s in await specs() where (r.path + "/").hasPrefix(s.path + "/") || (r.path + "/").hasPrefix(state(s).live + "/") { throw oops(.usage, "That folder is inside \(s.title). Nothing was added.", fix: "Choose a folder somewhere else.") }
        let place = r
        guard await reach(place) == .yes else { throw oops(.notMet, "\(r.title) is not attached or did not answer. Nothing was added.", fix: "Connect the drive in Finder, then try again.") }
        if r.driveID == nil, r.kind != .local { let p = r.path; r.driveID = await Work.timed(probeSeconds) { Mounts.holding(p).flatMap(Mounts.identity) } ?? nil }
        let chosen = r
        // Every folder a tool may keep chats in, also one that is not there yet, and wherever links lead. Copies in there would be copied again.
        let known = catalog.candidates(extraClaude: c.claudeFolders)
        guard let within = await Work.timed(probeSeconds, { () -> String? in let to = FS.whereabouts(place.path); return (known.own + known.added).first { FS.isIn(place.path, $0.path) || FS.isIn(to, FS.whereabouts($0.path)) }?.title }) else { throw oops(.failed, "\(r.title) did not answer in time. Nothing was added.") }
        if let within { throw oops(.usage, "That folder is inside \(within). Nothing was added.", fix: "Choose a folder somewhere else.") }
        let bad = await Work.timed(20) { () -> [String] in
            guard Mounts.attached(chosen) else { return ["It is no longer connected."] }
            do { try FileManager.default.createDirectory(atPath: place.path, withIntermediateDirectories: true); return try Probe.test(place.path, names: []) } catch let e as PosixError { return ["\(e)."] } catch { return [error.localizedDescription] }
        }
        guard let bad else { throw oops(.failed, "\(r.title) did not answer in time. Nothing was added.") }
        // A place for copies only is still worth having. A move tests the place again and refuses it there.
        guard bad.allSatisfy({ $0 == Probe.noSafeRename }) else { throw oops(.failed, "\(r.title) cannot be used. \(bad.joined(separator: " ")) Nothing was added.") }
        // Checked again as it is saved: another folder may have been added while this one was tested.
        do { try await config.update { c in guard !c.roots.contains(where: { $0.id == chosen.id || isSame($0) }) else { throw oops(.failed, "Another folder was added at the same moment. Nothing was added.", fix: "Try again.") }; c.roots.append(chosen) } }
        catch { if let same = await config.value.roots.first(where: isSame) { return same }; throw error }
        return chosen
    }
    public func removeRoot(_ id: String) async throws {
        try await ready()
        guard let r = await root(id) else { throw oops(.notFound, "There is no place called \(Text.safe(id)). Nothing was removed.") }
        guard !going.values.contains(id) else { throw oops(.notMet, "Something is being moved to \(r.title) now. It was not removed.", fix: "Wait for the move, or call it off first.") }
        leaving.insert(id); defer { leaving.remove(id) }
        let using = states.values.filter { s in s.rootID == id || s.move?.rootID == id || s.asides.contains { $0.rootID == id } }
        guard using.isEmpty else { throw oops(.notMet, "\(r.title) still holds \(using.map(\.id).sorted().joined(separator: ", ")). It was not removed.", fix: "Move those somewhere else first, and delete the kept originals.") }
        try await config.update { c in
            guard c.libraryRootID != id else { throw oops(.notMet, "\(r.title) holds shared and saved chats. It was not removed.", fix: "Choose another place for those first.") }
            c.roots.removeAll { $0.id == id }
        }
    }

    // MARK: Status
    public func status() async -> StorageStatus {
        let c = await config.value
        do { try await ready() } catch {
            // An empty list would say that nothing was ever moved. The uninstaller asks exactly that.
            let all = catalog.candidates(extraClaude: c.claudeFolders), ids = try? await noted()
            let some = (all.own + all.added).filter { s in ids?.contains(s.id) ?? true || c.storeRoots[s.id] != nil }
            return StorageStatus(roots: c.roots, stores: (some.isEmpty ? all.own : some).map { unknown($0, "The storage notes could not be read, so where this is kept is not known. No files were changed. \(Text.safe("\(error)", max: 120))") })
        }
        var out: [StoreStatus] = []
        for s in await specs() {
            if var live = showing[s.id] {
                // A move has its own inventory. Do not give it the date of an earlier background count.
                live.sizeKnown = !live.isUncounted
                out.append(live)
            } else { await count(s); out.append(await describe(s)) }
        }
        for s in catalog.candidates(extraClaude: c.claudeFolders).added where states[s.id]?.rootID != nil && !out.contains(where: { $0.id == s.id }) { out.append(unknown(s, "The drive that this folder is on does not answer.")) }
        return StorageStatus(roots: c.roots, stores: out)
    }
    private func unknown(_ spec: StoreSpec, _ why: String) -> StoreStatus {
        let s = state(spec)
        return StoreStatus(spec: spec, phase: .needsAttention, rootID: s.rootID, resolvedPath: spec.path, bytes: s.bytes, files: s.files, keptOriginal: nil, progress: nil, health: .problem, message: why + " " + s.sizeNote,
                           sizeKnown: s.countedAt != nil, countedAt: s.countedAt, countAttempt: s.countAttempt)
    }
    /// How long a size is good for, from the processor time it took. A folder with a few files is counted again after ten minutes. One with tens of thousands costs a
    /// good part of a second each time, so it waits up to an hour.
    static func pause(afterCounting seconds: Double) -> TimeInterval { min(3600, max(600, seconds * 20_000)) }
    /// Only the first count of a local folder is waited for; a drive is counted in the background.
    func count(_ spec: StoreSpec) async {
        let s = state(spec), id = spec.id
        let last = s.countProblem == nil ? s.countedAt : s.countAttempt
        if s.needsRecount != true, let last, (0..<(countPause[id] ?? 600)).contains(Date().timeIntervalSince(last)) { return }
        guard s.standIn == nil, !busy.contains(id), stalledCounts[id]?.ended != false, counting.insert(id).inserted else { return }
        stalledCounts[id] = nil
        let t = Task { await recount(spec, s) }
        if s.countAttempt == nil, s.countedAt == nil, s.rootID == nil { await t.value }
    }
    private func recount(_ spec: StoreSpec, _ before: StoreState) async {
        let id = spec.id, p = before.live
        defer { counting.remove(id) }
        let job = Job()
        typealias Total = (bytes: Int64, files: Int, took: Double)
        let result: Result<Total, StoreState.CountProblem>
        do {
            if let rootID = before.rootID {
                guard let r = await root(rootID), await reach(r, folder: p) == .yes else { throw StoreState.CountProblem.unavailable }
            }
            let total: Total = try await Work.block(job, stall: stall) {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), all = try FS.total(p, job: job)
                return (all.bytes, all.files, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9)
            }
            result = .success(total)
        } catch let problem as StoreState.CountProblem { result = .failure(problem) }
        catch let error as PosixError where error.no == EACCES || error.no == EPERM { result = .failure(.denied) }
        catch {
            // A timed-out thread may still be inside the drive. Never start another walk on top of it.
            if !job.ended { stalledCounts[id] = job; result = .failure(.stalled) } else { result = .failure(.incomplete) }
        }
        counts += 1
        var s = state(spec)
        guard !busy.contains(id), s.live == p, s.rootID == before.rootID, s.standIn == nil,
              s.countAttempt == before.countAttempt, s.countedAt == before.countedAt, s.needsRecount == before.needsRecount else { return }
        switch result {
        case .success(let result):
            countPause[id] = Self.pause(afterCounting: result.took)
            s.counted(bytes: result.bytes, files: result.files)
        case .failure(let issue):
            let retry = s.countProblem != nil && s.needsRecount != true
            countPause[id] = retry ? min(3600, 2 * (countPause[id] ?? 600)) : 600
            s.countAttempt = Date(); s.countProblem = issue; s.needsRecount = nil
        }
        states[id] = s
    }
    func describe(_ spec: StoreSpec) async -> StoreStatus {
        let s = state(spec), r = await root(s.rootID), stays = catalog.stays(spec.id), seen = await glance(spec.path), entry = seen?.entry
        var phase = StorePhase.original, health = Health.ok, msg = "On this Mac, in its original place. \(stays)"
        if s.rootID == nil, entry?.kind == .link { health = .warning; msg = "This is already a link made outside Mac Agent Helper, so it is left alone." }
        if s.rootID != nil {
            phase = .switched; msg = "On \(r?.title ?? "a place that was removed"). \(stays)"
            if s.standIn != nil { phase = .away; health = .warning; msg = "\(r?.title ?? "The drive") is not connected. New work is saved on this Mac and will be copied to it when it is back. Older chats cannot be opened until then."; if let n = s.standIn?.note, misses[s.id] == nil { msg = n } }
            else if entry?.kind == .dir { phase = .needsAttention; health = .problem; msg = "The link to \(r?.title ?? "the drive") was replaced by an ordinary folder, so new work is not reaching the drive. Nothing was lost." }
        }
        if s.move?.ready == true, s.standIn == nil { phase = .verifying; msg = s.move?.note ?? "Copied and checked. Waiting for a quiet moment to switch." }
        if let issue = s.countProblem {
            if health == .ok { health = .warning }
            msg = "Size check failed. \(issue.message) \(s.sizeNote) It will retry automatically. " + msg
        } else if s.countedAt == nil || s.standIn != nil || s.needsRecount == true { msg += " " + s.sizeNote }
        if let p = s.problem { msg += " " + p; if health == .ok { health = .warning } }
        let late = s.asides.flatMap { $0.late ?? [] }, kept = s.asides.first(where: \.original)
        if let n = late.last { if health == .ok { health = .warning }; msg += " \(late.count == 1 ? "One chat" : "\(late.count) chats") changed after the switch. The whole of it is beside the one in use, as \(Text.safe((n as NSString).lastPathComponent, max: 80))." }
        if kept != nil { msg += " The original is still kept on disk." }
        if let a = s.asides.last(where: { !$0.original }) { msg += " Work saved while the drive was away is also still kept, at \(a.path)." }
        return StoreStatus(spec: spec, phase: phase, rootID: s.rootID, resolvedPath: s.standIn?.path ?? s.live, bytes: s.bytes, files: s.files, keptOriginal: kept?.path, progress: nil, health: health, message: msg,
                           sizeKnown: s.countedAt != nil, countedAt: s.countedAt, countAttempt: s.countAttempt)
    }

    // MARK: Plan
    public func plan(store: String, to rootID: String?) async throws -> StorePlan { try await ready(); return try await makePlan(spec(store), rootID == "original" ? nil : rootID).plan }

    func makePlan(_ spec: StoreSpec, _ rootID: String?, ownsTurn: Bool = false) async throws -> (plan: StorePlan, odd: [String], moving: StoreState.Move?, need: Int64) {
        let s = state(spec), to = await root(rootID), c = await config.value
        if let rootID, to == nil { throw oops(.notFound, "There is no place called \(Text.safe(rootID)). Nothing was changed.", fix: "Add it first in Storage settings.") }
        var stop: [String] = [], warn: [String] = []; let from = await root(s.rootID)?.title ?? "original place", target = to?.title ?? "original place"
        func result(_ b: Int64 = 0, _ n: Int = 0, _ free: Int64 = 0, _ open: Int = 0) -> StorePlan { StorePlan(store: spec.id, from: from, to: target, bytes: b, files: n, freeAtTarget: free, openFiles: open, blockers: stop, warnings: warn) }
        if !ownsTurn, busy.contains(spec.id) { stop.append("It is being moved now."); return (result(), [], nil, 0) }
        if s.rootID == rootID, let m = s.move, !m.switching { warn.append("This calls off the move that is waiting. The unused copy stays at \(m.partial)."); return (result(), [], nil, 0) }
        if s.rootID == rootID { stop.append("It is already there."); return (result(), [], nil, 0) }
        if s.standIn != nil { stop.append("Its drive is not connected, so nothing can be read from it yet.") }
        let entry = await glance(spec.path)?.entry
        if s.rootID == nil, entry?.kind == .link { stop.append("This folder is already a link made outside Mac Agent Helper.") }
        if s.rootID != nil, entry?.kind == .dir { stop.append("The link was replaced by an ordinary folder. That needs sorting out first.") }
        if let id = s.rootID {
            if let r = await root(id) {
                if await reach(r, folder: s.live) != .yes { stop.append("\(r.title) is not connected.") }
            } else { stop.append("The current place is no longer in the storage settings.") }
        }
        if let to, await reach(to) != .yes { stop.append("\(to.title) is not connected.") }
        guard stop.isEmpty else { return (result(), [], nil, 0) }

        let live = s.live, targetPath = to?.path ?? (spec.path as NSString).deletingLastPathComponent, walk = Job()
        let (all, barrier) = try await Work.block(walk, stall: stall) { () -> ([(rel: String, e: Entry)], String?) in
            let f = try Folder(live), all = try FS.walk(f, job: walk); var up = targetPath; while up != "/", try FS.look(up) == nil { up = (up as NSString).deletingLastPathComponent }
            return (all, StoreCatalog.barrier(all, in: f, tool: spec.path, mixesCapitals: !FS.tellsCapitalsApart(up)))
        }
        if let barrier { stop.append(barrier) }
        let files = all.filter { $0.e.kind == .file }, bytes = files.reduce(Int64(0)) { $0 + $1.e.size }
        let mount = await Work.timed(probeSeconds) { Mounts.holding(targetPath) } ?? nil, free = mount?.free ?? 0
        if let mount, !mount.isOurs {
            if let x = all.first(where: { ($0.rel as NSString).lastPathComponent.hasPrefix("._") }) { stop.append("It holds a file called \(Text.safe((x.rel as NSString).lastPathComponent, max: 60)), and this drive keeps names like that for itself.") }
            if let l = all.first(where: { $0.e.kind == .link }) { stop.append("It holds a link (\(Text.safe(l.rel, max: 60))), and this drive cannot keep links.") }
            warn.append("While the drive is away, new work is saved on this Mac and copied to it later, but older chats cannot be opened.")
            warn.append("macOS may ask Claude, Codex, your terminal and Mac Agent Helper for access to network volumes. Say yes to each, or they cannot save.")
        }
        // Space: whatever an unfinished copy or an older local copy already covers is not needed again.
        var have: Int64 = 0; let old = s.move
        let resume = try await Work.block(stall: 20) { () -> StoreState.Move? in
            guard var m = old, m.rootID == rootID, m.src == live, let source = m.source, try FS.look(live).map(FolderID.init) == source, let mine = try m.ours() else { return nil }; m.partial = mine; return m
        }
        // Only files that are really there, and that the copy would really use again.
        func reusable(_ folder: String, _ f: @escaping @Sendable (String, Entry) -> Bool) async throws -> Int64 { let j = Job(); return try await Work.block(j, stall: stall) { try FS.walk(folder, job: j).reduce(Int64(0)) { $0 + ($1.e.kind == .file && f($1.rel, $1.e) ? $1.e.size : 0) } } }
        if let resume { let rows = try await manifest(resume.set).all; have = try await reusable(resume.partial) { rows[$0]?.size == $1.size } }
        else if s.move != nil { warn.append("An earlier unfinished copy is still at \(s.move!.partial). It is not used by anything.") }
        if rootID == nil, let seed = seed(s) { let now = Dictionary(files.map { ($0.rel, $0.e) }, uniquingKeysWith: { a, _ in a }); have = max(have, try await reusable(seed) { now[$0]?.size == $1.size && now[$0]?.mtime == $1.mtime }) }
        let floorGB = to?.driveID.flatMap { c.driveLabels[$0]?.keepFreeGB } ?? c.defaultKeepFreeGB, need = max(0, bytes - have)
        if !watchAll || need > free, free - need < Int64(floorGB * 1e9) { stop.append("Not enough room: it needs \(Text.bytes(need)), and \(Text.bytes(free)) is free with \(Text.bytes(Int64(floorGB * 1e9))) to be kept free.") }
        let open = await Work.timed(20) { OpenFiles.under(live, writing: true) } ?? nil
        if let open, !open.isEmpty { warn.append("\(OpenFiles.names(open)) has \(open.count) files open. The copy runs meanwhile, and the switch waits until they are closed.") }
        if open == nil { warn.append("Could not check which files are open.") }
        let pair = ["codex-sessions": "codex-archive", "codex-archive": "codex-sessions"][spec.id]
        if let pair, let other = await specs().first(where: { $0.id == pair }), state(other).rootID != rootID { warn.append("Move \(other.title) to the same place too. Codex cannot archive a chat from one drive to another.") }
        warn.append("The original is kept until you delete it, so no space is freed yet.")
        return (result(bytes, files.count, free, open?.count ?? 0), Probe.oddNames(all), resume, need)
    }
    /// An older copy of this store next to its original place.
    func seed(_ s: StoreState) -> String? {
        let folder = (s.path as NSString).deletingLastPathComponent + "/"
        return s.asides.first { a in
            guard a.original, a.rootID == nil, a.path.hasPrefix(folder), let e = FS.lstat(a.path), e.kind == .dir else { return false }
            return a.folder == nil || a.folder == FolderID(e)
        }?.path
    }
}
