import Foundation
import HelperCore

extension StorageEngine {
    public func tick() async -> [EventItem] {
        do { try await ready() } catch { return [EventItem(mac: macID, kind: "storage-error", text: Text.safe("Storage notes could not be read: \(error)", max: 160))] }
        // Links first, for every store, so nothing waits for a slow copy to get a working place. That includes a store that is being moved.
        for r in await config.value.roots { do { try await follow(r) } catch { tell("storage-error", "\(r.title): \(error)") } }
        for spec in await specs() where states[spec.id] != nil {
            if busy.contains(spec.id) { do { try await leave(spec, moving: true) } catch { tell("storage-error", "\(spec.title): \(error)") }; continue }
            await guarded(spec) { s in
                if s.move?.switching == true { try await self.recover(&s) }
                if s.rootID != nil { try await self.checkDrive(spec, &s) }
            }
        }
        for spec in await specs() where !busy.contains(spec.id) && states[spec.id] != nil { await guarded(spec) { s in
            if s.standIn == nil, !s.asides.isEmpty, self.misses[s.id] == nil { await self.catchUp(&s) }
            if s.move?.ready == true, s.standIn == nil, s.move?.switching != true { try await self.finishWaiting(spec, &s) }
        } }
        defer { news = [] }; return news
    }
    private func guarded(_ spec: StoreSpec, _ f: (inout StoreState) async throws -> Void) async {
        busy.insert(spec.id); defer { busy.remove(spec.id) }; var s = state(spec)
        do { try await f(&s) } catch {
            let p = "Mac Agent Helper could not finish a check: \(Text.safe("\(error)", max: 120))."; s = state(spec)
            if s.problem != p { tell("storage-error", "\(spec.title): \(p)") }; s.problem = p; states[s.id] = s
        }
    }

    /// The same drive came back under another name: every path of every store that uses it changes over together.
    private func follow(_ r: StorageRoot) async throws {
        let using = states.values.filter { s in s.rootID == r.id || s.move?.rootID == r.id || s.asides.contains { $0.rootID == r.id } }
        guard !using.isEmpty, !using.contains(where: { busy.contains($0.id) }), await reach(r) == .no, let p = await Work.timed(probeSeconds, { Mounts.moved(r) }) ?? nil else { return }
        var n = r; n.path = p; if await reach(n, folder: p) == .yes, !using.contains(where: { busy.contains($0.id) }) { try await rebase(r, to: p) }
    }
    func rebase(_ r: StorageRoot, to p: String) async throws {
        func fix(_ x: inout String) { if (x + "/").hasPrefix(r.path + "/") { x = p + x.dropFirst(r.path.count) } }
        for (id, old) in states {
            var t = old; fix(&t.live); for i in t.asides.indices { fix(&t.asides[i].path) }
            if var m = t.move { fix(&m.src); fix(&m.partial); fix(&m.dst); fix(&m.entry); fix(&m.asidePath); t.move = m }
            states[id] = t
        }
        for t in states.values { try await t.save(db) }
        let id = r.id; try await config.update { c in if let i = c.roots.firstIndex(where: { $0.id == id }) { c.roots[i].path = p } }
        tell("storage", "\(r.title) is now at \(p).")
    }
    /// The drive does not answer: the tool's path leads to a folder on this Mac instead. True if it does now.
    /// Safe while the store is being moved, because the switch checks the link under the same lock.
    @discardableResult private func leave(_ spec: StoreSpec, moving: Bool) async throws -> Bool {
        guard let r = await root(states[spec.id]?.rootID), let live = states[spec.id]?.live, await reach(r, folder: live) != .yes else { return false }
        guard var s = states[spec.id], s.rootID == r.id, s.live == live else { return false }
        misses[s.id, default: 0] += 1; let link = FS.readlink(s.path), missing = try FS.look(s.path) == nil
        // Ours, even if the drive's own name in it is out of date.
        guard missing || link == s.live || link == s.standIn?.path || !moving && link?.hasSuffix(s.live.dropFirst(r.path.count)) == true else { return true }     // describe() says so
        if let here = s.standIn?.path { if link == here, try FS.look(here) != nil { return true } }
        else { s.standIn = .init(path: s.path + ".agenthelper-away-" + Self.stamp() + "-" + UUID().uuidString.prefix(4), set: s.id + "#away-" + UUID().uuidString, since: Date()); try await keepStandIn(s.id, s.standIn!) }
        try await point("away-noted")
        try FS.mkdir(s.standIn!.path); try Switch.point(s.path, from: link, at: s.standIn!.path); jobs[s.id]?.stop(); try await point("away-linked")
        tell("storage-away", "\(r.title) is not connected. \(spec.title) is saving on this Mac until it is back."); return true
    }
    private func checkDrive(_ spec: StoreSpec, _ s: inout StoreState) async throws {
        if try await leave(spec, moving: false) { s = state(spec); return }
        guard let r = await root(s.rootID) else { return }; misses[s.id] = nil
        let link = FS.readlink(s.path), missing = try FS.look(s.path) == nil
        guard missing || link == s.live || link == s.standIn?.path || link?.hasSuffix(s.live.dropFirst(r.path.count)) == true else { return }
        guard let away = s.standIn else {
            if link != s.live { try Switch.point(s.path, from: link, at: s.live); if missing { tell("storage", "The link for \(spec.title) was missing and has been put back.") } }
            return
        }
        // Back again. Every file gets a checked copy on the drive first. The link follows once nothing is being written here.
        var held = 0
        if try FS.look(away.path) != nil {
            let path = s.path, live = s.live, job = Job()
            let b = try await work(s.id, job, bringer(away.set, from: away.path, into: live, "from", job)); held = try await work(s.id, job) { try b.held() }
            if link != live {
                var why = try await work(s.id, job) { try b.stage() }; try await b.manifest.save(db); try await point("back-copied")
                if why == nil, try await !work(s.id, job, { guard try b.settled(), try b.settled() else { return false }; try job.change { try Switch.point(path, from: link, at: live) }; return true }) { why = "new work to pause" }
                if let why { s.standIn!.note = "\(r.title) is back. Waiting for \(why) before using it again."; return try await keep(s, away: true) }
                try await point("back-linked")
            }
            let names = try await work(s.id, job) { try b.place() }; try await point("back-placed"); try await b.manifest.save(db)
            if let n = names.first { tell("storage-kept", "\(spec.title): \(names.count) chats carried on while the drive was away. That part is beside each one, for example \(Text.safe((n as NSString).lastPathComponent, max: 60)).") }
            s.asides.append(.init(set: away.set, path: away.path, original: false, rootID: nil, since: Date()))
        } else if link != s.live { try Switch.point(s.path, from: link, at: s.live) }
        s.standIn = nil; s.needsRecount = true; try await keep(s, away: true)
        // A copy that was damaged before it got its name is made again now.
        await catchUp(&s, all: true); tell("storage-back", s.problem == nil ? "\(r.title) is back. Work saved on this Mac was copied to it." : "\(r.title) is back. \(s.problem!)")
        if held > 0 { tell("storage-kept", "\(spec.title): \(held) files that are databases or may hold logins stayed on this Mac, in \(Text.safe((away.path as NSString).lastPathComponent, max: 70)).") }
    }

    func deleteKeptOriginal(store: String) async throws -> Int64 { try await deleteKeptOriginal(store: store, acceptLosing: false) }
    /// The same, for the folder the owner saw and agreed to. If another one is next by now, nothing is deleted.
    public func deleteKeptOriginal(store: String, path: String) async throws -> Int64 { try await deleteKeptOriginal(store: store, acceptLosing: false, only: path) }
    /// One difference is enough to refuse. One confirmation deletes one original: the one that status() shows. Folders used while the drive was away are never deleted here.
    func deleteKeptOriginal(store: String, acceptLosing: Bool, only: String? = nil) async throws -> Int64 {
        try await ready(); let spec = try await spec(store); var s = state(spec)
        guard !busy.contains(spec.id) else { throw oops(.notMet, "\(spec.title) is busy. Nothing was deleted.", fix: "Try again in a minute.") }
        busy.insert(spec.id); defer { busy.remove(spec.id) }; s = state(spec)
        guard s.standIn == nil, s.move == nil else { throw oops(.notMet, "\(spec.title) is not settled in its new place. Nothing was deleted.") }
        guard let entry = await glance(spec.path)?.entry, entry.kind == (s.rootID == nil ? .dir : .link), s.rootID == nil || FS.readlink(s.path) == s.live else { throw oops(.notMet, "\(spec.title) does not point to its new place. Nothing was deleted.") }
        if let id = s.rootID {
            guard let r = await root(id), await reach(r, folder: s.live) == .yes else {
                throw oops(.notMet, "The new place could not be checked. Nothing was deleted.", fix: "Check the drive and the storage settings.")
            }
        }
        while let i = s.asides.firstIndex(where: \.original) {        // gone already, for example because we stopped just after removing it
            let a = s.asides[i]
            if let id = a.rootID {
                guard let r = await root(id), await reach(r) == .yes else {
                    throw oops(.notMet, "The drive holding the original could not be checked. Nothing was deleted.", fix: "Check the drive and the storage settings.")
                }
            }
            guard try await Work.block(stall: 20, { try FS.look(a.path) }) == nil else { break }
            s.asides.remove(at: i); try await keep(s)
        }
        guard let i = s.asides.firstIndex(where: \.original) else { throw oops(.notFound, "There is no kept original for \(spec.title). Nothing was deleted.") }
        guard only == nil || only == s.asides[i].path else { throw oops(.notMet, "The kept original is not the one you were shown any more. Nothing was deleted.", fix: "Look again, then choose.") }
        // A folder is only ever removed if this app set it aside, under one of its own names, and nothing has it open.
        let a = s.asides[i], ours = a.path.contains(".agenthelper-original-") || a.rootID != nil && a.path.contains("/" + macID + "/")
        guard ours, a.path != s.live, a.path != s.path, !(s.live + "/").hasPrefix(a.path + "/") else { throw oops(.failed, "The kept folder is not where it was left. Nothing was deleted.") }
        func unused() async throws {
            guard let open = await Work.timed(20, { OpenFiles.under(a.path, writing: false) }) ?? nil else { throw oops(.notMet, "Could not check whether the original is still in use. Nothing was deleted.") }
            guard open.isEmpty else { throw oops(.notMet, "\(OpenFiles.names(open)) still has \(open.count) files in the original open. Nothing was deleted.", fix: "Quit and reopen it, then try again.") }
        }
        try await unused()
        func names(_ x: [String]) -> String { "\(x.count) files, such as \(x.prefix(3).map { Text.safe(($0 as NSString).lastPathComponent, max: 60) }.joined(separator: ", "))" }
        let job = Job(), live = s.live
        let (mine, theirs, found) = try await work(spec.id, job) {
            let mine = try Folder(a.path), theirs = try Folder(live)
            guard a.folder == nil || a.folder == mine.id, mine.dev != theirs.dev || mine.id != theirs.id else {
                throw oops(.notMet, "The kept folder is no longer the original that was set aside. Nothing was deleted.")
            }
            return (mine, theirs, try Compare.check(mine, theirs, job))
        }
        guard found.different.isEmpty else { throw oops(.notMet, "The original does not match the new place: \(names(found.different)). Nothing was deleted.", fix: "They may have been changed or removed by a tool since the move. Look at \(a.path) before deciding.") }
        guard found.lost.isEmpty || acceptLosing else { throw oops(.notMet, "The drive does not keep the permissions, dates or tags of \(names(found.lost)). Nothing was deleted.", fix: "Keep the original if those matter.") }
        try await point("delete-checked"); try await unused(); try await point("delete-last")
        let (freed, stopped): (Int64, String?)
        do { (freed, stopped) = try await work(spec.id, job) { try Compare.remove(mine, theirs, found, job: job) } }
        catch { throw oops(.failed, "The original of \(spec.title) may be partly deleted. Each file that went was matched first. What is left is at \(a.path). \((error as? Failure)?.message ?? "\(error)")", fix: "Try again when the drive answers.") }
        if let stopped {
            let what = freed == 0 ? "Nothing was deleted." : "\(Text.bytes(freed)) had been deleted by then. Each of those files was matched first. The rest is kept at \(a.path)."
            throw oops(.notMet, "\(Text.safe((stopped as NSString).lastPathComponent, max: 60)) appeared or changed while the original was being deleted. \(what)", fix: "Try again.")
        }
        s.asides.remove(at: i); try await keep(s); manifests[a.set] = nil; try await Manifest.drop(db, set: a.set)
        let more = s.asides.filter(\.original).count
        tell("storage", "A kept original of \(spec.title) was checked and deleted, \(Text.bytes(freed))." + (more > 0 ? " \(more) more kept." : "")); return freed
    }
}
