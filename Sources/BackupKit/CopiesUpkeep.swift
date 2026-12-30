import Foundation
import HelperCore

// What keeps the copies whole: reading the lists back, delivering what waited, looking pieces over, moving and expiring.
extension CopyRun {
    // MARK: The lists on the drive
    /// What the lists in a folder say. `dead`: what was removed for good. Its ID never comes back, whatever order the lists are read in.
    struct Listed { var copies: [Copy] = [], names: [String] = [], broken: [String] = [], unreadable = Set<String>(), incomplete = Set<String>(), dead: [String: Copy] = [:], removed = Set<String>() }
    /// Incomplete writes are kept apart from read failures. A nil Mac means what waits locally.
    static func onDrive(_ o: CopyFolder.Open, _ mac: String?) throws -> Listed {
        var out = Listed(), held: [String: Copy] = [:], order: [String] = []
        for n in try o.listNames() {
            let l: CopyList
            do { l = try o.read(n) }
            catch ArchiveError.corrupt { out.incomplete.insert(n); continue }
            catch { out.broken.append(n); out.unreadable.insert(n); continue }
            guard mac == nil || l.mac == mac, l.copies.allSatisfy({ $0.mac == l.mac && $0.isSensible }) else { out.broken.append(n); continue }
            out.names.append(n); for c in l.copies { if held[c.id] == nil { order.append(c.id) }; held[c.id] = c }; out.removed.formUnion(l.removed)
        }
        for i in order { guard let c = held[i] else { continue }; if out.removed.contains(i) { out.dead[i] = c } else { out.copies.append(c) } }
        out.copies.sort(by: Copy.earlier); return out
    }
    /// A failed exclusive write can leave an invalid fingerprint. Never discard it or ignore a known list.
    private func canMaintain(_ there: Listed, _ drive: CopyDrive) async throws -> Bool {
        guard there.broken.isEmpty else { return false }
        guard !there.incomplete.isEmpty else { return true }
        let known = try await ledger.lists(place: drive.root.id, mac: drive.mac)
        return there.incomplete.isDisjoint(with: known)
    }
    // Keep just the last ID and number when there are waiting copies to compare with the drive.
    struct Inventory {
        var whole: Bool, tips = [String: (id: String, sequence: Int64?)]()
    }
    /// The lists are read from the drive each time. What only this Mac remembers is not a copy until its pieces were read again and
    /// a new list is on the drive. `whole`: false when a list is broken that may name pieces nothing else does, so nothing may be removed.
    func readLists(_ drive: CopyDrive, _ open: CopyFolder.Open, _ state: inout CopyState) async throws -> Inventory {
        let place = drive.root.id, mac = drive.mac, there = try Self.onDrive(open, mac), known = try await ledger.lists(place: place, mac: mac)
        try await reconcile(drive, open, there)
        // Removed for good, even when this Mac's own list never heard of it.
        let ids = try await ledger.ids(place: place, mac: mac); _ = try await ledger.remove(ids.intersection(there.removed), place: place, mac: mac)
        let has = try await ledger.ids(place: place, mac: mac, waiting: false), on = Set(there.copies.map(\.id)); var trouble = false
        let new = there.copies.filter { !has.contains($0.id) }; if !new.isEmpty { try await ledger.add(new, place: place, waiting: false, list: nil, mac: mac, looked: .distantPast, recovering: true) }
        if let high = there.copies.compactMap(\.sequence).max() { try await ledger.advance(to: high) }
        let astray = has.subtracting(on), loose = astray.isEmpty ? [] : try await ledger.all(place: place, mac: mac, waiting: false).filter { astray.contains($0.id) }; var sound: [Copy] = [], bad = Set<String>()
        for c in loose { var ok = true; for p in c.pieces { try room(drive, open); do { _ = try open.load(p.part) } catch { try room(drive, open); ok = false; bad.insert(p.part.name) } }; if ok { sound.append(c) } }
        if !loose.isEmpty { trouble = true }
        if !sound.isEmpty { try await ledger.listed(try open.write(CopyList(mac: mac, at: now(), copies: sound, removed: [])), place: place, mac: mac) }
        try await ledger.bad(bad, place: place, mac: mac)
        for n in there.names where !known.contains(n) { try await ledger.listed(n, place: place, mac: mac) }
        try journal.committed(there.copies, lists: there.names)
        if !there.dead.isEmpty { try journal.committed(Array(there.dead.values), lists: []) }
        // A crash can leave a complete list that SQLite has never seen. A read failure proves nothing about its contents.
        var whole = true
        let partial = there.incomplete.subtracting(known)
        if !partial.isEmpty { state.skipped["partial_list", default: 0] += partial.count }
        for n in there.broken + Array(there.incomplete.intersection(known)) {
            if !there.unreadable.contains(n), !known.isEmpty, !known.contains(n), !known.contains("broken:" + n) { continue }
            whole = false; if !known.contains("broken:" + n) { trouble = true; try await ledger.listed("broken:" + n, place: place, mac: mac) }
        }
        if trouble { state.problems.append(CopyProblem("list", "A list of saved chats was missing or damaged. They were checked again. Check the drive.", fix: "MacAgentHelper backup")) }
        var checked = Inventory(whole: whole && !trouble)
        if ids != has || !absent(staging(place).lists) {
            for c in there.copies { checked.tips[c.key] = (c.id, c.sequence) }
        }
        return checked
    }
    /// Each run that saves something adds a list, and every run reads them all. Once a day, when there are many, they become a few.
    static let manyLists = 200, listHolds = 2000
    func gatherWhenMany(_ drive: CopyDrive, _ open: CopyFolder.Open, _ meter: Meter) async throws {
        let key = "copies.gathered.\(drive.root.id).\(drive.mac)", last = try await ledger.db.get(key).flatMap(Double.init) ?? 0, t = now().timeIntervalSince1970
        guard abs(t - last) >= 20 * 3600, let n = try? open.listNames().count, n > Self.manyLists else { return }
        // Noted first: when it cannot be done, it is not tried again each minute.
        try await ledger.db.set(key, "\(t)"); guard (try? meter.fits(Int64(Part.limit))) != nil else { return }
        do { try await gather(drive, open, forgets: false) } catch CopyStop.away { throw CopyStop.away } catch {}
    }
    /// Writes all that the lists say into new ones, which are read back. An old one goes only when everything in it is in the new ones, so a run that is cut off anywhere leaves some things
    /// listed twice and nothing unlisted. `forgets`: what was removed for good keeps only its ID. `step`: only in tests, after each file that was made or removed.
    func gather(_ drive: CopyDrive, _ open: CopyFolder.Open, forgets: Bool, step: () throws -> Void = {}) async throws {
        let place = drive.root.id, mac = drive.mac; guard let there = try? Self.onDrive(open, mac), try await canMaintain(there, drive), !there.names.isEmpty else { return }
        let mine = try await ledger.ids(place: place, mac: mac); guard Set(there.copies.map(\.id)).isSubset(of: mine) else { return }
        let all = (there.copies + (forgets ? [] : Array(there.dead.values))).sorted(by: Copy.earlier); guard forgets || there.names.count > all.count / Self.listHolds + 1 else { return }
        var made = Set<String>(), kept = Set<String>()
        for at in stride(from: 0, to: max(1, all.count), by: Self.listHolds) { try room(drive, open)
            let part = Array(all[at..<min(at + Self.listHolds, all.count)]), new = try open.write(CopyList(mac: mac, at: now(), copies: part, removed: at == 0 ? there.removed.sorted() : []))
            try step(); guard let back = try? open.read(new), back.copies.map(\.id) == part.map(\.id) else { return }; made.insert(new); kept.formUnion(back.copies.map(\.id)); kept.formUnion(back.removed); try await ledger.listed(new, place: place, mac: mac)
        }
        for n in there.names where !made.contains(n) { try room(drive, open); open.lists.remove(n) { let l = try open.read(n); guard Set(l.copies.map(\.id)).union(l.removed).isSubset(of: kept) else { throw ArchiveError.corrupt } }; try step() }
        let left = Set(try open.listNames()), gone = try await ledger.lists(place: place, mac: mac).filter { !left.contains($0) && !$0.hasPrefix("broken:") }
        try await ledger.db.transaction { d in for n in gone { try d.run("DELETE FROM copies_list WHERE place=? AND mac=? AND name=?", [.text(place), .text(mac), .text(n)]) } }
    }
    func room(_ drive: CopyDrive, _ open: CopyFolder.Open) throws { if flag.isSet { throw CopyStop.stopped }; guard (try? CopyDrive.identify(drive.root)) != nil, open.isStill() else { throw CopyStop.away } }
    /// Copies that wait on this Mac, when the database that knew them was lost. Whatever name this Mac had then, they are its own.
    func adopt(_ drive: CopyDrive) async throws {
        let place = drive.root.id, f = staging(place); guard !absent(f.lists), let open = try? f.open(create: false) else { return }
        let known = try await ledger.ids(place: place, mac: drive.mac), there = try Self.onDrive(open, nil), new = there.copies.filter { !known.contains($0.id) }.map { var c = $0; c.mac = drive.mac; return c }
        if !new.isEmpty { try await ledger.add(new, place: place, waiting: true, parts: Set(try open.sizes().keys), list: nil, mac: drive.mac, looked: now(), recovering: true) }
        try journal.committed(there.copies, lists: there.names)
    }

    // MARK: Looking pieces over
    /// Every piece is there with its size, and the ones not read for longest still match, about a gigabyte each time. Returns the names in the folder.
    func look(over drive: CopyDrive, _ open: CopyFolder.Open, _ state: inout CopyState) async throws -> [String] {
        let place = drive.root.id, mac = drive.mac, there = try open.sizes()
        let rows = try await ledger.db.run("SELECT name,bytes,looked FROM copies_part WHERE place=? AND mac=? AND waiting=0 AND bad=0 ORDER BY looked", [.text(place), .text(mac)])
        var bad = Set(rows.filter { there[$0["name"]?.string ?? ""] != $0["bytes"]?.int }.compactMap { $0["name"]?.string }), left: Int64 = 1_000_000_000, fine: [String] = []
        let old = now().addingTimeInterval(-86400).timeIntervalSince1970, last = why == "asked" ? now().addingTimeInterval(-OriginalsRun.justRead).timeIntervalSince1970 : old, from = Date(), due = rows.prefix { ($0["looked"]?.double ?? 0) < last }
        if !due.isEmpty {
            let parts = Dictionary(try await ledger.all(place: place, mac: mac, waiting: false).flatMap(\.pieces).map { ($0.part.name, $0.part) }, uniquingKeysWith: { a, _ in a })
            for r in due { guard left > 0, !flag.isSet, (r["looked"]?.double ?? 0) < old || Date().timeIntervalSince(from) < OriginalsRun.askedFor else { break }; guard let n = r["name"]?.string, !bad.contains(n), let p = parts[n] else { continue }; left -= r["bytes"]?.int ?? 0
                do { _ = try open.load(p); fine.append(n) } catch { try room(drive, open); bad.insert(n) } }
            let t = now().timeIntervalSince1970; try await ledger.db.transaction { [fine] d in for n in fine { try d.run("UPDATE copies_part SET looked=? WHERE place=? AND name=?", [.real(t), .text(place), .text(n)]) } }
        }
        if !bad.isEmpty { try room(drive, open); state.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")) }
        try await ledger.bad(bad, place: place, mac: mac); return Array(there.keys)
    }
    /// Pieces this Mac made and never finished, after a day, and pieces of copies the drive's own lists say were removed. Anything else in there is not ours to judge.
    func sweep(_ drive: CopyDrive, _ open: CopyFolder.Open, _ names: [String]) async throws {
        guard removes, expiry != nil, plan.days != nil, !flag.isSet else { return }; let there = try Self.onDrive(open, drive.mac)
        guard try await canMaintain(there, drive) else { return }
        let used = Set(try await ledger.db.run("SELECT name FROM copies_part WHERE place=? AND mac=?", [.text(drive.root.id), .text(drive.mac)]).compactMap { $0["name"]?.string }).union(there.copies.flatMap(\.pieces).map(\.part.name)).union(try await KeptLedger(db: ledger.db).wanted(drive.root.id, drive.mac).keys)
        let dead = there.dead.values.flatMap(\.pieces).map(\.part).reduce(into: [String: Part]()) { $0[$1.name] = $1 }, free = names.filter { !used.contains($0) && CopyFolder.isOurs($0) }
        for n in free { try room(drive, open); if let p = dead[n] { open.drop(p) } else { try open.parts.clear(n, before: now().addingTimeInterval(-86400)) } }
    }

    // MARK: Delivering what waited
    func deliver(_ drive: CopyDrive, _ open: CopyFolder.Open, _ meter: Meter, _ state: inout CopyState, inventory: Inventory) async throws {
        let place = drive.root.id, mac = drive.mac, waiting = try await ledger.all(place: place, mac: mac, waiting: true); guard !waiting.isEmpty else { return try await tidy(drive, open, []) }
        var checked = inventory
        let from = try? staging(place).open(create: false); var done = 0, refused = 0, fine = Set<String>(); tell(CopyProgress(step: "Saving waiting chats", done: 0, of: waiting.count, startedAt: now()))
        for start in stride(from: 0, to: waiting.count, by: 16) {
            var batch: [Copy] = [], rotten = Set<String>(), bad = Set<String>()
            for var c in waiting[start..<min(start + 16, waiting.count)] {
                do {
                    for p in c.pieces where !fine.contains(p.part.name) {
                        if let from, from.parts.has(p.part.name) { try meter.fits(p.stored); try open.bring(p.part, from: from) }
                        else { do { _ = try open.load(p.part) } catch { try meter.fits(0); bad.insert(p.part.name); throw error } }                      // a piece of an earlier copy: read again before this one counts
                        fine.insert(p.part.name)
                    }
                    let tip = checked.tips[c.key]
                    if !checked.whole || (c.sequence ?? 0) <= (tip?.sequence ?? 0) || (c.unordered == true && c.previous != tip?.id) {
                        c.unordered = true
                    } else { c.unordered = nil; c.previous = nil }
                    checked.tips[c.key] = (c.id, c.sequence); c.checked = now(); batch.append(c)
                } catch let e as CopyStop { throw e } catch {
                    // Whatever went wrong, what waits stays here. When its own files are at fault it is copied again from the original.
                    try meter.fits(Int64(Part.limit)); if c.pieces.contains(where: { p in !fine.contains(p.part.name) && (from?.parts.has(p.part.name) == true ? (try? from!.load(p.part)) == nil : bad.contains(p.part.name) || !open.parts.has(p.part.name)) }) { rotten.insert(c.id) } else { refused += 1 }
                }
            }
            if !batch.isEmpty { try meter.stays(); let list = try open.write(CopyList(mac: mac, at: now(), copies: batch, removed: [])); try meter.stays(); try await ledger.add(batch, place: place, waiting: false, list: list, mac: mac, looked: now()); try journal.committed(batch, lists: [list]) }
            if !rotten.isEmpty { try await ledger.spoil(rotten, place: place) }; try await ledger.bad(bad, place: place, mac: mac)
            done += batch.count; tell(CopyProgress(step: "Saving waiting chats", done: done, of: waiting.count, startedAt: now()))
        }
        if refused > 0 { state.problems.append(CopyProblem("waiting", "\(refused == 1 ? "1 waiting copy" : "\(refused) waiting copies") couldn’t be saved on the drive. \(refused == 1 ? "It stays" : "They stay") on this Mac. Check the drive.", fix: "MacAgentHelper backup")) }
        try await tidy(drive, open, fine)
    }
    /// What waited goes from this Mac only when the drive's own lists name it and its piece was read back from there. `fine`: read back just now.
    private func tidy(_ drive: CopyDrive, _ open: CopyFolder.Open, _ fine: Set<String>) async throws {
        let place = drive.root.id, f = staging(place); guard removes, !absent(f.url), let here = try? f.open(create: false, journal: journal), let mine = try? Self.onDrive(here, nil), mine.broken.isEmpty else { return }
        let there = try Self.onDrive(open, drive.mac), safe = Set(there.copies.map(\.id)).union(there.removed), still = try await ledger.all(place: place, mac: drive.mac, waiting: true); var held = Set(still.flatMap(\.pieces).map(\.part.name)), waits = Set(still.map(\.id)), done: [(String, [Part])] = []
        guard try await canMaintain(there, drive) else { return }
        waits.formUnion(mine.copies.map(\.id).filter { !safe.contains($0) })
        for n in mine.names { guard let l = try? here.read(n) else { return }; if l.copies.contains(where: { waits.contains($0.id) }) { held.formUnion(l.copies.flatMap(\.pieces).map(\.part.name)) } else { done.append((n, l.copies.flatMap(\.pieces).map(\.part))) } }
        let parts = (there.copies + there.dead.values).flatMap(\.pieces).map(\.part).reduce(into: [String: Part]()) { $0[$1.name] = $1 }, gone = Set(there.dead.values.flatMap(\.pieces).map(\.part.name)).subtracting(there.copies.flatMap(\.pieces).map(\.part.name))
        var kept = Set<String>()
        for n in try here.sizes().keys { try room(drive, open)
            guard !held.contains(n), let p = parts[n], fine.contains(n) || gone.contains(n) || (try? open.load(p)) != nil else { if !held.contains(n), parts[n] == nil, expiry != nil, plan.days != nil { try here.parts.clear(n, before: now().addingTimeInterval(-86400)) }; if here.parts.has(n) { kept.insert(n) }; continue }
            here.drop(p); if here.parts.has(n) { kept.insert(n) }
        }
        for (n, p) in done where !p.contains(where: { kept.contains($0.name) }) { here.lists.remove(n) { _ = try here.read(n) } }
        if mine.incomplete.isEmpty { for u in [f.parts, f.lists] { rmdir(u.path) }; let top = f.url.deletingLastPathComponent(); if rmdir(f.url.path) == 0 { (try? HeldFolder(top))?.remove("drive") { guard CopyLedger.noted(place, base) != nil else { throw ArchiveError.corrupt } }; rmdir(top.path) } }
    }

    // MARK: Another folder
    static let stopped = "Folder unchanged. Reconnect both drives to continue."
    func change(from old: CopyDrive, to root: StorageRoot, _ state: inout CopyState) async throws {
        let sinceKey = "history.move.began", way = old.root.id + "|" + root.id + "|"; let began = (try await ledger.db.get(sinceKey)).flatMap { $0.hasPrefix(way) ? Double($0.dropFirst(way.count)) : nil } ?? now().timeIntervalSince1970
        try await ledger.db.set(sinceKey, way + "\(began)")
        state.move = state.move ?? "m_" + Copy.newID().dropFirst(2).prefix(6); let since = Date(timeIntervalSince1970: began), oldID = old.root.id
        let sound = try await self.sound(old); var trees: [(HistoryLevel, Int)] = []; for l in Self.trees { let n = try await carry(old, to: drive(root, state), l, "", since: since).waits().all; if n > 0 { trees.append((l, n)) } }
        let all = sound.count + trees.reduce(0) { $0 + $1.1 }; state.moveOf = all
        guard state.wait == nil || state.wait?.what == "space", state.connected == true, await answers(root, 5) else { state.wait = state.wait ?? HistoryWait("move", Self.stopped); return }
        do {
            let new = try await claim(root, &state), from = try old.folder.open(create: false), open = try new.folder.open(journal: journal); guard try await readLists(new, open, &state).whole else { return }
            // A copy that is there already counts once every piece of it was read there. What this Mac remembers of it says nothing.
            try await bring(sound, from: from, new, open, trusts: false, "Changing folder", &state)
            var done = sound.count, lost = 0, nameless = 0
            for (l, n) in trees { let r = try await carry(old, to: new, l, "Changing folder", (done, all - n), since: since).go(); done += n; lost += r.bad; nameless += r.nameless; state.moveDone = done }
            // Some names cannot stand there. Nothing is left behind without a word: the folder stays the one it was, until somebody decides.
            guard nameless == 0 else { state.wait = HistoryWait("names", KeptWords.fill(KeptWords.moveNames, ["count": "\(nameless)"])); return }
            if lost > 0 { state.problems.append(CopyProblem("move", KeptWords.fill(KeptWords.moveDamaged, ["count": "\(lost)"]))) }
            // Only now is the new folder the one in use. The old copies stay where they are.
            try await KeptLedger(db: ledger.db).carryNotes(from: oldID, to: root.id)
            state.active = root.id; state.move = nil; state.moveDone = 0; state.moveOf = 0; state.free = free(new.folder.url); try await ledger.db.set("history.move.to", ""); try await ledger.db.run("DELETE FROM kv WHERE k=?", [.text(sinceKey)])
        } catch ArchiveError.exists { state.wait = HistoryWait("move", KeptWords.moveSame) } catch ArchiveError.taken { state.wait = HistoryWait("move", LevelWords.originalsTaken)
        // The new folder is the one that is full. It is named, or the free space of the old one would be read beside it.
        } catch ArchiveError.full { state.wait = Self.full(root, free(URL(fileURLWithPath: root.path)) ?? 0, config) } catch CopyStop.full { state.wait = Self.full(root, free(URL(fileURLWithPath: root.path)) ?? 0, config)
        } catch let e as CopyStop { state.wait = Self.wait(e) ?? (e == .away ? HistoryWait("move", Self.stopped) : nil) }
        catch { state.wait = HistoryWait("move", (try? CopyDrive.identify(old.root)) == nil || (try? CopyDrive.identify(root)) == nil ? Self.stopped : "Folder unchanged. A saved chat didn’t match. Check the drive.") }
        // Cut off: what has arrived, and not only the parts that are whole.
        if state.move != nil { var left = 0; for (l, _) in trees { left += (try? await carry(old, to: drive(root, state), l, "", since: since).waits().files) ?? 0 }; state.moveDone = max(state.moveDone, all - left) }
    }

    static func full(_ root: StorageRoot, _ free: Int64, _ c: Config) -> HistoryWait {
        HistoryWait("space", KeptWords.fill(KeptWords.planMoveFull, ["to": "“\(Text.safe(root.title, max: 40))”", "free": size(free), "keep": size(CopyDrive(root, mac: "", config: c).floor)]))
    }

    // MARK: Keeping for a number of days
    /// Only versions checked after a person chose the number of days, and only when a newer sound one of the same thing is on the drive. So the last copy
    /// stays, whatever its age and whatever became of the original. So does the last whole copy of a chat that got shorter. `before`: checked before then.
    static func due(_ rows: [Copy], damaged: Set<String>, whole: Set<String>, since: Date, before end: Date) -> [Copy] {
        let ambiguous = Copy.ambiguous(rows)
        var newest: [String: Int64] = [:]
        for c in rows {
            guard let n = c.sequence else { continue }
            if !damaged.contains(c.id) { newest[c.key] = max(n, newest[c.key] ?? 0) }
        }
        return rows.filter { c in
            guard !ambiguous.contains(c.key), let n = c.sequence, n < (newest[c.key] ?? 0),
                  let t = c.checked, t >= since, t < end else { return false }
            return c.protectedWhole != true && !whole.contains(c.id)
        }
    }
    /// The space that goes with them: pieces no other version uses.
    static func space(_ gone: [Copy], of rows: [Copy]) -> Int64 {
        let ids = Set(gone.map(\.id)), kept = Set(rows.filter { !ids.contains($0.id) }.flatMap(\.pieces).map(\.part.name))
        return gone.flatMap(\.pieces).reduce(into: [String: Int64]()) { if !kept.contains($1.part.name) { $0[$1.part.name] = $1.stored } }.values.reduce(0, +)
    }
    func expired(_ place: String, _ mac: String, since: Date, days: Int) async throws -> (rows: [Copy], due: [Copy], damaged: Set<String>) {
        let rows = try await ledger.all(place: place, mac: mac, waiting: false), damaged = Set(try await ledger.db.run("SELECT id FROM copies_version WHERE place=? AND mac=? AND damaged=1", [.text(place), .text(mac)]).compactMap { $0["id"]?.string })
        return (rows, Self.due(rows, damaged: damaged, whole: Set(try await ledger.shorts().values), since: since, before: now().addingTimeInterval(-Double(days) * 86400)), damaged)
    }
    /// The drive's ordinary, fingerprinted removal list is the point of no return. Store just enough to replay the audit
    /// if publication succeeds and SQLite never hears back. A proposal alone never authorises deletion after a restart.
    private struct Pending: Codable, Sendable {
        var name: String, at: Double, days: Int, who: String, bytes: [String: Int64]
        var staged = ".pending-" + UUID().uuidString
        var authorised: Bool? = nil
        static func key(_ place: String, _ mac: String) -> String { "copies.expiring.\(place.utf8.count).\(place).\(mac)" }
    }
    private func finish(_ pending: Pending, _ place: String, _ mac: String, _ value: String) async throws -> [Part] {
        let key = Pending.key(place, mac)
        // Older helpers did not distinguish these states. Their verified publication still counts.
        guard pending.authorised != false else { throw ArchiveError.changed }
        guard let parts = try await ledger.remove(Set(pending.bytes.keys), place: place, mac: mac, gives: try await KeptLedger(db: ledger.db).wanted(place, mac), if: { d in
            guard try d.get(key) == value else { return false }
            for (id, n) in pending.bytes {
                try d.run("""
                    INSERT OR IGNORE INTO copies_gone SELECT id,place,mac,key,title,copied,?,?,?,?
                    FROM copies_version WHERE place=? AND mac=? AND id=?
                    """, [.int(n), .real(pending.at), .int(Int64(pending.days)), .text(pending.who), .text(place), .text(mac), .text(id)])
            }
            try d.run("INSERT OR IGNORE INTO copies_list VALUES(?,?,?)", [.text(place), .text(mac), .text(pending.name)])
            try d.run("DELETE FROM kv WHERE k=?", [.text(key)]); return true
        }) else { throw ArchiveError.changed }
        return parts
    }
    private func reconcile(_ drive: CopyDrive, _ open: CopyFolder.Open, _ there: Listed) async throws {
        let place = drive.root.id, mac = drive.mac, key = Pending.key(place, mac)
        guard let value = try await ledger.db.get(key) else { return }
        let pending = try CopyCode.read.decode(Pending.self, from: Data(value.utf8))
        try room(drive, open)
        // A crash before publication can leave the inert proposal. Only its exact, verified bytes may go.
        if pending.staged.hasPrefix(".pending-"), CopyFolder.isList(pending.name) {
            open.lists.remove(pending.staged) {
                let data = try open.lists.read(pending.staged, limit: 256 * 1024 * 1024)
                guard pending.name.hasSuffix("-" + digest(data) + ".json") else { throw ArchiveError.corrupt }
            }
        }
        if there.names.contains(pending.name) {
            guard Set(pending.bytes.keys).isSubset(of: there.removed) else { throw ArchiveError.corrupt }
            _ = try await finish(pending, place, mac, value) // the ordinary sweep checks the pieces again
        } else if !there.broken.contains(pending.name) {
            // Even an authorised decision is re-evaluated if publication never completed.
            try await ledger.db.run("DELETE FROM kv WHERE k=? AND v=?", [.text(key), .text(value)])
        }
    }
    /// Check the choices again after the slow write, before publishing. No filesystem calls run on the database actor.
    func expire(_ drive: CopyDrive, _ open: CopyFolder.Open, _ state: inout CopyState, only: Int? = nil) async throws -> Int {
        guard removes, !journal.isDamaged, let expiry, let days = plan.days, let pass = state.pass else { return 0 }
        let place = drive.root.id, mac = drive.mac, byHand = why == "expire"; var (rows, due, damaged) = try await expired(place, mac, since: expiry, days: days)
        guard !due.isEmpty else { if state.told?.choice != expiry { state.told = nil }; return 0 }
        if !byHand {
            // The first ones after a choice are announced, with how many and how much, and go a day later at the earliest.
            guard let t = state.told, t.choice == expiry else { state.told = .init(choice: expiry, at: now(), count: due.count, bytes: Self.space(due, of: rows)); return 0 }
            guard now().timeIntervalSince(t.at) >= 86400 else { return 0 }
        }
        tell(CopyProgress(step: "Deleting expired versions", done: 0, of: due.count, startedAt: now())); try room(drive, open)
        // The one that stays is read from the drive first. When it is not sound, it was not the newest good copy, and nothing of that chat goes.
        let keys = Set(due.map(\.key)); var newest = [String: Copy](), bad = Set<String>(), fine = Set<String>()
        for c in rows where keys.contains(c.key) && !damaged.contains(c.id) { newest[c.key] = c }
        for (k, c) in newest { for p in c.pieces where !fine.contains(p.part.name) { try room(drive, open); if (try? open.load(p.part)) != nil { fine.insert(p.part.name) } else { try room(drive, open); bad.insert(p.part.name); due.removeAll { $0.key == k } } } }
        if !bad.isEmpty { try await ledger.bad(bad, place: place, mac: mac); state.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")); return 0 }
        guard only == nil || only == due.count, await answers(drive.root, 2) else { return 0 }
        let gone = Set(due.map(\.id)), at = now(), key = Pending.key(place, mac)
        var removal = CopyList(mac: mac, at: at, copies: [], removed: gone.sorted())
        while try open.lists.has(removal.file().0) { removal.at += 0.001 }
        let (name, data) = try removal.file()
        let kept = Set(rows.filter { !gone.contains($0.id) }.flatMap(\.pieces).map(\.part.name))
        var bytes: [String: Int64] = [:]
        for c in due { bytes[c.id] = c.pieces.reduce(into: [String: Int64]()) { if !kept.contains($1.part.name) { $0[$1.part.name] = $1.stored } }.values.reduce(0, +) }
        let pending = Pending(name: name, at: at.timeIntervalSince1970, days: days, who: byHand ? "owner" : "schedule", bytes: bytes, authorised: false)
        let value = String(decoding: try CopyCode.write.encode(pending), as: UTF8.self), flag = flag
        let before = try await ledger.policy()
        guard try await mark(drive) == pass, try await ledger.db.atomically({ d in
            let p = try HistoryPolicy.read(d)
            guard !flag.isSet, p.mark == before.mark, p.daysChosenAt == expiry, byHand || !p.paused, try d.get(key) == nil else { return false }
            try d.set(key, value); return true
        }) else { return 0 }
        let staged = pending.staged
        try open.lists.create(staged, data); defer { open.lists.undo(staged) }
        try room(drive, open)
        guard await answers(drive.root, 2) else { throw CopyStop.away }
        let survivors = String(decoding: try JSONEncoder().encode(newest.values.map(\.id)), as: UTF8.self)
        // Serialise the decision with changes to retention. A later choice applies to the next decision.
        var accepted = pending; accepted.authorised = true
        let authorised = String(decoding: try CopyCode.write.encode(accepted), as: UTF8.self)
        guard try await mark(drive) == pass, try await ledger.db.atomically({ d in
            let p = try HistoryPolicy.read(d)
            guard !flag.isSet, p.mark == before.mark, p.daysChosenAt == expiry, p.plan.days == days,
                  byHand || !p.paused, try d.get(key) == value else { return false }
            let count = try d.run("SELECT count(*) AS n FROM copies_version WHERE place=? AND mac=? AND damaged=0 AND waiting=0 AND id IN (SELECT value FROM json_each(?))", [.text(place), .text(mac), .text(survivors)]).first?["n"]?.int
            guard count == Int64(keys.count) else { return false }
            guard try !d.run("SELECT version FROM copies_short").contains(where: { gone.contains($0["version"]?.string ?? "") }) else { return false }
            try d.set(key, authorised); return true
        }) else {
            try await ledger.db.run("DELETE FROM kv WHERE k=? AND v=?", [.text(key), .text(value)]); return 0
        }
        try room(drive, open)
        try open.lists.publish(staged, as: name, data: data)
        guard try open.read(name).removed == gone.sorted(), open.isStill() else { throw ArchiveError.corrupt }
        try room(drive, open)
        // What was cleared can be put back for 30 days. A piece it shares with one that expires now goes over to it, and is deleted with it.
        let held = try await KeptLedger(db: ledger.db).wanted(place, mac), parts = try await finish(accepted, place, mac, authorised)
        try journal.compact(); let cleared = held.isEmpty ? nil : try? KeptFolder(URL(fileURLWithPath: drive.root.path), level: .light, mac: mac, writer: writer)
        for p in parts { try room(drive, open)
            if let clear = held[p.name] { try? cleared?.move("parts/" + p.name, to: KeptFolder.deleted + "/" + clear + "/parts/" + p.name) } else { open.drop(p) } }
        return gone.count
    }
}
