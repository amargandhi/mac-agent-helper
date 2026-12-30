import Foundation
import HelperCore

extension StorageEngine {
    static func stamp(_ d: Date = Date()) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"; return f.string(from: d) }
    func point(_ name: String) async throws { await during?(name); if crashAt == name { throw Crash() } }

    // One move at a time per place; the next one waits its turn.
    func takeTurn(_ key: String) async { if queue[key] == nil { queue[key] = []; return }; await withCheckedContinuation { queue[key]!.append($0) } }
    func passTurn(_ key: String) { if queue[key]?.isEmpty == false { queue[key]!.removeFirst().resume() } else { queue[key] = nil } }

    /// Copies, checks and switches. If the store is in use it returns in phase .verifying, and tick() switches when it is quiet.
    public func move(store: String, to rootID: String?, progress: @escaping @Sendable (StoreStatus) -> Void) async throws -> StoreStatus {
        try await ready()
        let spec = try await spec(store), rootID = rootID == "original" ? nil : rootID
        guard !busy.contains(spec.id) else { throw oops(.notMet, "\(spec.title) is already being moved. Nothing new was started.") }
        // One turn from here to the end. Nobody else can work on this store meanwhile, and its place cannot be removed.
        busy.insert(spec.id); defer { busy.remove(spec.id); showing[spec.id] = nil; going[spec.id] = nil }
        var s = state(spec)
        if s.move != nil, s.rootID == rootID {      // asking for where it is now calls off a waiting move
            if s.move!.switching { try await recover(&s); guard s.move != nil else { throw oops(.notMet, "\(spec.title) had just been switched. Nothing was called off.") } }
            let left = s.move!.partial; s.move = nil; s.problem = nil; try await keep(s); tell("storage", "The move of \(spec.title) was called off. The unused copy is at \(left)."); return await describe(spec)
        }
        if let rootID { guard !leaving.contains(rootID) else { throw oops(.notMet, "That place is being removed. Nothing was started.") }; going[spec.id] = rootID }
        let turn = rootID ?? s.rootID ?? "original"
        if queue[turn] != nil {
            let note = s.countedAt == nil || s.countProblem != nil || s.needsRecount == true ? " " + s.sizeNote : ""
            let waiting = StoreStatus(spec: spec, phase: .copying, rootID: s.rootID, resolvedPath: s.live, bytes: s.bytes, files: s.files, keptOriginal: nil, progress: 0, health: s.countProblem == nil ? .ok : .warning, message: "Waiting for another move to finish." + note, sizeKnown: s.countedAt != nil, countedAt: s.countedAt, countAttempt: s.countAttempt)
            showing[spec.id] = waiting; progress(waiting)
        }
        await takeTurn(turn); defer { passTurn(turn) }
        do {
            try Task.checkCancellation()
            let (plan, odd, resume, _) = try await makePlan(spec, rootID, ownsTurn: true)
            guard plan.blockers.isEmpty else { throw oops(.notMet, "\(spec.title) was not moved. " + plan.blockers.joined(separator: " ")) }
            s = state(spec); try await copy(spec, &s, rootID, plan, odd, resume, progress)
            _ = try await finish(spec, &s, tries: 6)
        } catch is Crash { throw Crash() }
        catch {
            if states[spec.id]?.move?.switching == true, var now = states[spec.id] {
                if jobs[spec.id]?.harmless == false { throw oops(.failed, "It is not known yet whether \(spec.title) was switched, because a drive has not answered.", fix: "Nothing is lost. Mac Agent Helper looks again by itself. See MacAgentHelper show storage.") }
                try? await recover(&now)
            }
            if state(spec).rootID != rootID { throw truth(spec, error) }
            tell("storage-error", "\(spec.title) was switched, but a later step failed: \(error)")
        }
        let done = await describe(spec); showing[spec.id] = nil; progress(done); return done
    }
    /// Says which place is in use now, from what is on disk.
    private func truth(_ spec: StoreSpec, _ error: Error) -> Failure {
        let s = state(spec), link = FS.readlink(spec.path), place = link == nil ? (FS.lstat(spec.path)?.kind == .dir ? "its original place" : nil) : link == s.live ? "its old place" : link
        let now = place.map { "It is still in use from \($0)." } ?? "Its folder is missing. The files are at \(s.live)."
        if let f = error as? Failure { return Failure(f.code, f.message.contains("was not moved") ? f.message : "\(spec.title) was not moved. \(f.message) \(now)", fix: f.fix) }
        return oops(.failed, "\(spec.title) was not moved. \(error is CancellationError ? "It was stopped." : "\(error).") \(now)", fix: "Start it again to carry on where it stopped.")
    }

    /// Work on one store's files. If an earlier call is still stuck in a drive, nothing new is started on top of it.
    func work<T: Sendable>(_ id: String, _ job: Job = Job(), _ f: @escaping @Sendable () throws -> T) async throws -> T {
        if let j = jobs[id], j !== job, !j.ended { throw oops(.notMet, "The drive has not answered an earlier request yet.") }
        jobs[id] = job; return try await Work.block(job, stall: stall, f)
    }
    /// How much must stay free where a store is going, or where it is.
    private func limits(_ to: StorageRoot?) async -> Int64 { let c = await config.value; return Int64((to?.driveID.flatMap { c.driveLabels[$0]?.keepFreeGB } ?? c.defaultKeepFreeGB) * 1e9) }
    private func tree(_ s: StoreState, _ m: StoreState.Move, _ job: Job) async throws -> TreeCopy {
        let to = await root(m.rootID), floor = await limits(to), man = try await manifest(m.set), dir = to?.path ?? (s.path as NSString).deletingLastPathComponent
        if m.rootID != nil, to == nil { throw oops(.notMet, "The place it was going to is no longer on the list.", fix: "Add it again, or call the move off.") }
        if let to, !m.partial.hasPrefix(to.path + "/") { throw oops(.notMet, "\(to.title) is not the folder that the copy was made in.", fix: "Call the move off, then start it again.") }
        var modes: [String: UInt16] = [:]; if s.rootID != nil { for a in s.asides { for (k, r) in try await manifest(a.set).all { modes[k] = r.mode } } }
        let seed = m.rootID == nil ? seed(s) : nil, had = modes
        return try await Work.block(stall: 20) {
            let bound = try Bound(to, dir: dir, floor: floor), src = try Folder(m.src, is: m.source), dst = try Folder(m.partial, is: m.folder)
            var t = TreeCopy(src: src, dst: dst, manifest: man, job: job); t.bound = bound; t.usedFrom = s.path; t.modes = had; t.seed = seed
            t.sourceIsNetwork = Mounts.at(m.src)?.isNetwork ?? false; t.targetIsNetwork = Mounts.at(dir)?.isNetwork ?? false; t.mixesCapitals = !FS.tellsCapitalsApart(m.partial)
            guard dst.dev == bound.dev else { throw oops(.notMet, "The copy is on another disk than expected.") }; return t
        }
    }

    private func copy(_ spec: StoreSpec, _ s: inout StoreState, _ rootID: String?, _ plan: StorePlan, _ odd: [String], _ resume: StoreState.Move?, _ progress: @escaping @Sendable (StoreStatus) -> Void) async throws {
        let to = await root(rootID), id = spec.id, when = Self.stamp() + "-" + UUID().uuidString.prefix(4).lowercased(), title = to?.title ?? "its original place", mac = macID, path = spec.path
        var m: StoreState.Move
        if let resume { m = resume; m.switching = false; m.ready = false } else {
            var dst = path, partial = path + ".agenthelper-partial-" + when
            if let to {
                let up = (to.path as NSString).deletingLastPathComponent
                let (bad, free) = try await Work.block { () -> ([String], String) in
                    guard Mounts.attached(to) else { throw oops(.notMet, "\(to.title) is not connected.") }
                    if try FS.look(to.path) == nil { guard try FS.look(up) != nil, up != "/Volumes" else { throw oops(.notMet, "\(to.title) is not connected.") }; try FS.mkdir(to.path) }
                    let folder = to.path + "/" + mac; try FS.mkdir(folder); let bad = try Probe.test(folder, names: odd)
                    var d = folder + "/" + id, n = 1; while try FS.look(d) != nil || FS.look(d + ".partial") != nil { n += 1; d = folder + "/" + id + "-\(n)" }
                    return (bad, d) }
                guard bad.isEmpty else { throw oops(.notMet, "\(spec.title) was not moved. " + bad.joined(separator: " ")) }
                dst = free; partial = dst + ".partial"
            }
            // The original lands under the set-aside name in the same step as the switch.
            let aside = s.rootID == nil ? path + ".agenthelper-original-" + when : s.live
            m = .init(set: id + "#" + UUID().uuidString, rootID: rootID, src: s.live, fromRoot: s.rootID, partial: partial, dst: dst,
                      entry: rootID == nil ? partial : s.rootID == nil ? aside : path + ".agenthelper-link-" + when, asidePath: aside)
        }
        s.move = m; s.problem = nil; try await keep(s)
        // Which folders these are is noted before the first file is written. From then on a folder that only has the right name is not ours.
        if resume == nil {
            let floor = await limits(to), dir = to?.path ?? (path as NSString).deletingLastPathComponent, x = m
            let (source, folder) = try await work(id) { () -> (FolderID, FolderID) in try Bound(to, dir: dir, floor: floor).check(); let source = try Folder(x.src).id; try FS.mkdir(x.partial, new: true); return (source, try Folder(x.partial).id) }
            m.source = source; m.folder = folder; s.move = m; try await keep(s)
        }
        let job = Job(), t = try await tree(s, m, job), man = t.manifest
        try await work(id, job) { try t.bound?.check(); if resume != nil { _ = try t.checkDestination() } }
        rechecked.insert(m.set)

        // Tells the owner twice a second, and saves the notes so a restart can carry on.
        func show(_ phase: StorePhase, _ total: Int64, _ base: Int64, _ msg: String) -> Task<Void, Never> {
            let shown = StoreStatus(spec: spec, phase: phase, rootID: s.rootID, resolvedPath: s.live, bytes: plan.bytes, files: plan.files, keptOriginal: nil, progress: 0, health: .ok, message: msg, sizeKnown: true)
            showing[id] = shown; progress(shown)
            return Task { [weak self] in
                var n = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500)); if Task.isCancelled { return }
                    var x = shown; x.progress = total > 0 ? min(1, Double(job.bytes - base) / Double(total)) : 1
                    x.message = "\(msg) \(Text.bytes(min(total, job.bytes - base))) of \(Text.bytes(total))."
                    await self?.show(id, x); progress(x); n += 1; if n % 4 == 0, let db = self?.db { try? await man.save(db) }
                }
            }
        }
        // Copy, read back, then catch up with whatever the agents wrote meanwhile, until little is left.
        for round in 1...12 {
            let d = try await work(id, job) { try t.delta() }
            if d.files.isEmpty, man.all.values.allSatisfy(\.verified) { if round == 1 { try await point("copied"); try await point("verified") }; break }
            let c = show(.copying, d.bytes, job.bytes, round == 1 ? "Copying to \(title)." : "Catching up with new work.")
            do { try await work(id, job) { try t.copy(d) } } catch { c.cancel(); try? await man.save(db); throw error }
            c.cancel(); try await man.save(db); if round == 1 { try await point("copied") }
            let left = man.all.values.filter { !$0.verified }.reduce(Int64(0)) { $0 + $1.size }
            let v = show(.verifying, left, job.bytes, "Reading it back from \(title) to check it.")
            let bad: [String]; do { bad = try await work(id, job) { try t.verify() } } catch { v.cancel(); try? await man.save(db); throw error }
            v.cancel(); try await man.save(db)
            if round >= 4, !bad.isEmpty { throw oops(.failed, "\(bad.count) files did not read back correctly from \(title), such as \(Text.safe((bad[0] as NSString).lastPathComponent)).", fix: "Check the drive before trying again.") }
            if round == 1 { try await point("verified") }
            if bad.isEmpty, round > 1, d.files.count <= 20, d.bytes < 64 << 20 { break }
        }
        guard man.all.values.allSatisfy(\.verified) else { throw oops(.failed, "The copy could not be checked.") }
        if t.lost.count > 0 { tell("storage", "\(title) did not keep the Finder tags of \(t.lost.count) files in \(spec.title). Their contents were checked and match.") }
        try await work(id, job) { try t.folderDates() }
        try Task.checkCancellation()
        // The finished copy gets its final name once. It is not in use yet.
        if m.partial != m.dst, rootID != nil { try await work(id, job) { [m] in try t.bound?.check(); try t.dst.check(); try job.change { try FS.renameNew(m.partial, m.dst) } }; try await point("placed"); m.partial = m.dst } else { try await point("placed") }
        m.ready = true; m.note = nil; s.move = m; try await keep(s)
        let flush = m.partial; _ = await Work.timed(30) { sync_volume_np(flush, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) }
    }
    func show(_ id: String, _ x: StoreStatus) { if busy.contains(id) { showing[id] = x } }

    private enum Look: Sendable { case switched, inUse(String), changed, halfway(String) }
    /// Switches if nothing is using the store. Otherwise keeps the copy up to date and says what it is waiting for.
    func finish(_ spec: StoreSpec, _ s: inout StoreState, tries: Int) async throws -> Bool {
        // A swap that was stuck in a drive may have gone through after we stopped waiting for it.
        if let j = jobs[spec.id], !j.harmless { throw oops(.notMet, "The drive has not answered an earlier request yet.") }
        if let m = s.move, try Switch.swapped(s, m) { try await recover(&s); return true }
        if let j = jobs[spec.id], !j.ended { throw oops(.notMet, "The drive has not answered an earlier request yet.") }
        guard var m = s.move, m.ready else { return false }
        guard await root(m.rootID) != nil || m.rootID == nil else { throw oops(.notMet, "The place it was going to is no longer on the list.", fix: "Add it again, or call the move off.") }
        let job = Job(), id = spec.id
        // A copy that has gone, or that is no longer ours, is made again from the start. It is never switched to.
        guard try await work(id, job, { [m] in try m.ours() == m.partial }) else {
            if let to = await root(m.rootID), await reach(to, folder: to.path) != .yes { throw oops(.notMet, "\(to.title) is not connected.") }
            m.ready = false; m.switching = false; s.move = m; s.problem = "The copy at \(m.partial) has gone or was replaced. Nothing was lost. Start the move again to copy it afresh."; try await keep(s); throw oops(.notMet, s.problem!)
        }
        let t = try await tree(s, m, job), man = t.manifest
        let first = rechecked.insert(m.set).inserted
        if first { _ = try await work(id, job) { try t.checkDestination() } }
        var why = "Copied and checked. Waiting for new work to pause before switching."
        for _ in 0..<tries {
            let now = s, mv = m
            func catchUpCopy() async throws { let bad = try await work(id, job) { () -> [String] in try t.copy(try t.delta()); let bad = try t.verify(); try t.folderDates(); return bad }; try await man.save(db); if !bad.isEmpty { why = "\(bad.count) files did not read back correctly. They will be copied again." } }
            let look = try await work(id, job) { () -> Look in
                guard let open = OpenFiles.under(mv.src, writing: true) else { return .inUse("macOS to say which files are open (a network drive may be stuck)") }
                if !open.isEmpty { return .inUse(OpenFiles.names(open)) }
                let d = try t.delta(); if !d.files.isEmpty { return .changed }
                if let h = try t.halfway(d) { return .halfway(h) }
                return try t.checkDestination() == 0 ? .switched : .changed
            }
            if case .inUse(let who) = look { try await catchUpCopy(); why = "Copied and checked. Waiting for \(who) to finish before switching."; break }
            if case .halfway(let f) = look { why = "Copied and checked. Waiting for the last line of \(Text.safe((f as NSString).lastPathComponent, max: 60)) to be finished."; break }
            if case .changed = look { try await catchUpCopy(); continue }
            guard man.all.values.allSatisfy(\.verified) else { try await catchUpCopy(); continue }
            // Note it, look twice more, and swap, with nothing in between.
            m.switching = true; s.move = m; try await man.save(db); try await keep(s); try await point("ready")
            let after = afterSwap
            let done = try await work(id, job) { () -> Bool? in
                guard try t.checkDestination() == 0 else { return false }; var d = try t.delta()
                for _ in 0..<2 { guard d.files.isEmpty, try t.halfway(d) == nil, man.all.count == d.count, man.all.values.allSatisfy(\.verified) else { return false }; d = try t.delta() }
                try t.bound?.check(writing: false); try t.src.check(); try t.dst.check()
                guard OpenFiles.under(mv.src, writing: true)?.isEmpty == true, d.files.isEmpty, try t.unchanged(d) else { return false }
                // If anything goes wrong from here, what is on disk stays as it is, and recover() goes by that. Only a clear no puts it back.
                try job.change { try Switch.perform(now, mv) }; after?()
                if try Switch.opens(now, mv, rows: man.all, job: job) { return true }
                try job.change { try Switch.undo(now, mv) }; return nil
            }
            guard let done else {
                Switch.tidy(m); s.move = nil; s.problem = "The new place did not open properly after the switch, so it was switched back at once. The unused copy is at \(m.partial)."; try await keep(s); throw oops(.failed, s.problem!)
            }
            if done { try await point("swapped") }
            try await recover(&s)
            guard s.move == nil else { m = s.move!; try await catchUpCopy(); continue }
            try await point("switched"); await catchUp(&s, all: true)
            tell("storage", "\(spec.title) moved to \(await root(s.rootID)?.title ?? "its original place"). The original is kept."); return true
        }
        m.switching = false; m.note = why; s.move = m; try await keep(s); return false
    }
    func finishWaiting(_ spec: StoreSpec, _ s: inout StoreState) async throws {
        do { _ = try await finish(spec, &s, tries: 3) } catch is Crash { throw Crash() } catch {
            s = state(spec); if s.move?.switching == true { try await recover(&s) }
            if s.move != nil { s.move!.note = "Copied, but not switched yet. \(Text.safe((error as? Failure)?.message ?? "\(error)", max: 140)) It will try again by itself."; try await keep(s) } else { throw error }
        }
    }

    /// Settles a switch from what is really on disk. Safe to call again at any time.
    func recover(_ s: inout StoreState) async throws {
        guard var m = s.move else { return }
        guard jobs[s.id]?.harmless != false else { throw oops(.notMet, "The switch is not confirmed yet, because a drive has not answered.") }
        if try Switch.swapped(s, m) {
            if !s.asides.contains(where: { $0.set == m.set }) { s.asides.append(.init(set: m.set, path: m.asidePath, original: true, rootID: m.fromRoot, since: Date(), folder: m.source, unconfirmed: true)) }
            s.rootID = m.rootID; s.live = m.dst; s.move = nil; s.problem = nil
            let rows = try await manifest(m.set).all
            s.counted(bytes: rows.values.reduce(0) { $0 + $1.size }, files: rows.count)
            countPause[s.id] = nil
            try await keep(s)
            Switch.tidy(m, switched: true); let id = s.id, r = s.rootID; try await config.update { $0.storeRoots[id] = r }
            return
        }
        Switch.tidy(m)
        if !m.ready {
            // The copy may have had its final name when we stopped. It is not in use, so the next try carries on from it.
            if m.partial != m.dst, let to = await root(m.rootID), await reach(to) == .yes { let x = m; m.partial = try await Work.block { try x.ours() ?? x.partial } }
            s.problem = "A move was interrupted. Nothing was lost. Start it again to carry on."
        }
        m.switching = false; s.move = m; try await keep(s)
    }

    /// Looks for work that still reached a set-aside folder, through a file opened just before the switch. `all` ignores the schedule.
    func catchUp(_ s: inout StoreState, all: Bool = false) async {
        guard s.standIn == nil, s.move?.switching != true else { return }; var problem: String?
        for i in s.asides.indices {
            let a = s.asides[i], age = Date().timeIntervalSince(a.since), since = a.checked.map { Date().timeIntervalSince($0) } ?? .infinity
            guard all || watchAll || since > (age < 900 ? (a.rootID == nil ? 0 : 300) : age < 172_800 ? 300 : 3600) else { continue }
            if let r = await root(a.rootID) { guard await reach(r, folder: a.path) == .yes else { continue } } else if FS.lstat(a.path)?.kind != .dir { continue }
            s.asides[i].checked = Date()
            do {
                let id = s.id, job = Job(), b = try await work(id, job, bringer(a.set, from: a.path, into: s.live, a.original ? "late" : "from", job, folder: a.folder))
                if a.unconfirmed == true { try await work(id, job) { try b.confirm() } }
                if let who = try await work(id, job, { try b.stage() }) { problem = "Late work in the kept folder is waiting for \(who). It is safe there."; continue }
                try await b.manifest.save(db); try await point("late-copied"); let names = try await work(id, job) { try b.place() }; try await b.manifest.save(db); s.asides[i].unconfirmed = nil
                if !names.isEmpty { s.asides[i].late = (a.late ?? []) + names; tell("storage-kept", "\(id): \(names.count) chats changed after the switch. A whole copy of each was put beside the one in use, for example \(Text.safe((names[0] as NSString).lastPathComponent, max: 60)).") }
            } catch { manifests[a.set] = nil; problem = "Late work in the kept folder could not be copied yet: \(Text.safe((error as? Failure)?.message ?? "\(error)", max: 120)). It is safe there." }
        }
        s.problem = problem
        do { try await keep(s) } catch { states[s.id] = s; tell("storage-error", "Could not save storage notes: \(error)") }
    }
    func bringer(_ set: String, from: String, into live: String, _ word: String, _ job: Job, folder: FolderID? = nil) async throws -> @Sendable () throws -> Bring {
        let man = try await manifest(set), r = await config.value.roots.first { (live + "/").hasPrefix($0.path + "/") }, floor = await limits(r), mac = macID
        return { Bring(aside: try Folder(from, is: folder), live: try Folder(live), manifest: man, job: job, mac: mac, word: word, bound: try Bound(r, dir: live, floor: floor)) }
    }
}
