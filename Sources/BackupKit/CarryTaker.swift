import Foundation
import HelperCore

/// The Mac that carries. What another Mac sends lands in a small folder of this app first, is compared there, and goes on to the drive at once.
/// While the drive is away it waits here, up to a limit. The other Mac keeps its own copy until this one says that it is in place, so nothing here is ever the only one.
actor CarryTaker {
    private let context: HelperContext, base: URL, now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?, answers: @Sendable (StorageRoot, Double) async -> Bool
    let space = Space()
    // Puts share one limit. A different Mac can be working on a drive meanwhile, so keep no count across that work.
    final class Space: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Int64?, walks = 0, running = 0, generation = 0
        var count: (bytes: Int64?, walks: Int) { lock.withLock { (bytes, walks) } }
        func change<T>(unless putting: Bool = false, _ work: () throws -> T) rethrows -> T {
            if putting { return try work() }
            lock.withLock { running += 1; generation += 1; bytes = nil }
            defer { lock.withLock { running -= 1 } }
            return try work()
        }
        func put<T>(_ top: URL, _ work: (inout Int64) throws -> T) rethrows -> T {
            let (kept, alone, start) = lock.withLock {
                running += 1; generation += 1
                if bytes == nil { walks += 1 }
                return (bytes, running == 1, generation)
            }
            let initial = kept ?? CarryTaker.size(top)
            // Only an uninterrupted walk can seed the count. While any put is
            // running, a forgotten count stays nil so its delta cannot be added twice.
            if kept == nil, alone {
                lock.withLock { if generation == start { bytes = initial } }
            }
            var used = initial
            do {
                let result = try work(&used)
                lock.withLock { bytes? += used - initial; running -= 1 }
                return result
            } catch {
                lock.withLock { bytes = nil; running -= 1 }
                throw error
            }
        }
    }
    private var busy = Set<String>()
    init(context: HelperContext, base: URL, now: @escaping @Sendable () -> Date, free: @escaping @Sendable (URL) -> Int64?, answers: @escaping @Sendable (StorageRoot, Double) async -> Bool) { self.context = context; self.base = base; self.now = now; self.free = free; self.answers = answers }

    /// What is kept about a Mac this one carries for. It lies beside what waits, so that it can go on after a restart.
    struct Guest: Codable, Sendable { var id: String, hello: CarryTalk.Hello, placed = CarryCount(), lastAt: Date? = nil }
    private static let failed = Failure(.failed, "This Mac is still busy with the last part.", retry: "safe")
    private var top: URL { base.appending(path: "carry") }
    private nonisolated static func folder(_ top: URL, _ mac: String) -> URL { top.appending(path: Text.shortHash(mac)) }

    // MARK: One question
    func take(_ args: [String: JSONValue], from mac: String, spool: Int64) async throws -> JSONValue {
        guard let step = args["step"]?.string.flatMap(CarryTalk.Step.init) else { throw Failure(.usage, "That was not part of carrying saved chats. Nothing was done.") }
        // One at a time for each Mac. One that hangs on a drive keeps its place, and the other Mac asks again later.
        guard busy.insert(mac).inserted else { throw Self.failed }; defer { busy.remove(mac) }
        let c = await context.config.value, v = JSONValue.object(args)
        let plan = HistoryPlan((try? await SetupStore(context.db).choices()) ?? [:]); var root: StorageRoot?
        try await HistoryTables.prepare(context.db)
        if let raw = c.roots.first(where: { $0.id == plan.drive }) { root = try await CopyLedger(db: context.db).known(raw, base: base) }
        guard let root else { return try Self.notReady(step, .notReady) }
        let here = await answers(root, 5), x = Desk(space: space, top: top, at: Self.folder(top, mac), root: root, config: c, here: here, spool: spool, base: base, now: now, free: free)
        return try await Task.detached(priority: .utility) { try x.space.change(unless: step == .put) { try x.answer(step, v, mac) } }.value
    }
    private static func notReady(_ s: CarryTalk.Step, _ w: CarryWait) throws -> JSONValue {
        switch s {
        case .hello: try CarryTalk.answer(CarryTalk.Welcome(ready: false, why: w.rawValue))
        case .ask, .put: try CarryTalk.answer([CarryTalk.Has(name: "", at: 0, why: w.rawValue)])
        case .land: try CarryTalk.answer(CarryTalk.Landed(why: w.rawValue))
        case .file: try CarryTalk.answer([CarryTalk.Put(path: "", ok: false, why: w.rawValue)])
        case .list: try CarryTalk.answer(CarryTalk.Fits(fits: [], why: w.rawValue))
        }
    }

    // MARK: What waited for the drive
    func deliver() async -> Bool {
        let c = await context.config.value, plan = HistoryPlan((try? await SetupStore(context.db).choices()) ?? [:]), all = Self.guests(top).filter { $0.waits }
        guard !all.isEmpty else { return true }
        guard (try? await HistoryTables.prepare(context.db)) != nil, let raw = c.roots.first(where: { $0.id == plan.drive }), let root = try? await CopyLedger(db: context.db).known(raw, base: base), await answers(root, 5) else { return false }
        var whole = true
        for g in all { guard busy.insert(g.guest.id).inserted else { whole = false; continue }; defer { busy.remove(g.guest.id) }
            let x = Desk(space: space, top: top, at: Self.folder(top, g.guest.id), root: root, config: c, here: true, spool: .max, base: base, now: now, free: free)
            if await Task.detached(priority: .utility, operation: { (try? x.space.change { try x.deliver() }) ?? false }).value == false { whole = false } }
        return whole
    }
    private struct Found { var guest: Guest, waits: Bool, waiting: CarryCount }
    private nonisolated static func guests(_ top: URL) -> [Found] {
        ((try? FileManager.default.contentsOfDirectory(atPath: top.path)) ?? []).compactMap { n in
            let u = top.appending(path: n); guard component(n), let d = try? readFile(u.appending(path: "guest.json"), limit: 8 << 20), let g = try? CopyCode.read.decode(Guest.self, from: d) else { return nil }
            let lists = (try? FileManager.default.contentsOfDirectory(atPath: u.appending(path: "copies/lists").path))?.filter(CopyFolder.isList) ?? []; var ids = Set<String>()
            if !lists.isEmpty, let o = try? CopyFolder(url: u.appending(path: "copies")).open(create: false) { for l in lists { if let r = try? o.read(l) { ids.formUnion(r.copies.map(\.id)) } } }
            return Found(guest: g, waits: !lists.isEmpty, waiting: CarryCount(files: ids.count, bytes: size(u.appending(path: "copies"))))
        }
    }
    nonisolated static func size(_ u: URL) -> Int64 {
        guard let w = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }; var n: Int64 = 0
        for case let f as URL in w { if let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true { n += Int64(v.fileSize ?? 0) } }; return n
    }
    func guests() async -> (macs: [String: CarryGuest], spool: CarryCount) {
        let top = top; return await Task.detached(priority: .utility) {
            let all = Self.guests(top), macs = all.reduce(into: [String: CarryGuest]()) { $0[$1.guest.id] = CarryGuest(id: $1.guest.id, title: $1.guest.id, on: false, lastAt: $1.guest.lastAt, placed: $1.guest.placed, waiting: $1.waiting) }
            return (macs, CarryCount(files: all.reduce(0) { $0 + $1.waiting.files }, bytes: Self.size(top)))
        }.value
    }

    // MARK: The work, away from the actor
    private struct Desk: Sendable {
        let space: Space, top: URL, at: URL, root: StorageRoot, config: Config, here: Bool, spool: Int64, base: URL, now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?
        private var inbox: URL { at.appending(path: "in") }
        private var copies: CopyFolder { CopyFolder(url: at.appending(path: "copies")) }
        private var floor: Int64 { CopyDrive(root, mac: "x", config: config).floor }

        func answer(_ s: CarryTalk.Step, _ v: JSONValue, _ mac: String) throws -> JSONValue {
            for u in [top, at, inbox] { try directory(u, create: true) }
            switch s {
            case .hello: return try CarryTalk.answer(try hello(try CarryTalk.unpack(CarryTalk.Hello.self, v), mac))
            case .ask: return try CarryTalk.answer(try CarryTalk.unpack([CarryTalk.Item].self, v).map { try has($0) })
            case .put: return try space.put(top) { used in try CarryTalk.answer(try put(try CarryTalk.unpack([CarryTalk.Piece].self, v), &used)) }
            case .land: return try CarryTalk.answer(try land(try CarryTalk.unpack([Copy].self, v)))
            case .file: return try CarryTalk.answer(try file(try CarryTalk.unpack([CarryTalk.File].self, v), try guest()))
            case .list: return try CarryTalk.answer(try list(try CarryTalk.unpack(CarryTalk.Item.self, v), try guest()))
            }
        }
        private func guest() throws -> Guest {
            guard let g = try? CopyCode.read.decode(Guest.self, from: readFile(at.appending(path: "guest.json"), limit: 8 << 20)) else { throw Failure(.notMet, "That Mac has not said yet whose chats these are.", retry: "safe") }; return g
        }
        private func save(_ g: Guest) throws { let u = at.appending(path: "guest.json"); try CopyCode.write.encode(g).write(to: u, options: .atomic); chmod(u.path, 0o600) }
        private func count(_ files: Int, _ bytes: Int64) throws { guard files > 0 else { return }; var g = try guest(); g.placed.files += files; g.placed.bytes += bytes; g.lastAt = now(); try save(g) }

        /// The folder on the drive that is this Mac's, by its own mark in it. Made when there is none.
        private func home(_ h: CarryTalk.Hello) throws -> (drive: CopyDrive, open: CopyFolder.Open) {
            try CopyDrive.identify(root); guard h.names.count <= 8, !h.writer.isEmpty else { throw ArchiveError.unavailable }
            let n = try CopyDrive.claim(root, h.names, writer: h.writer), d = CopyDrive(root, mac: n, config: config); return (d, try d.folder.open())
        }
        private func hello(_ h: CarryTalk.Hello, _ mac: String) throws -> CarryTalk.Welcome {
            var g = (try? guest()) ?? Guest(id: mac, hello: h); g.id = mac; g.hello = h; g.hello.held = []; try save(g)
            // Something nobody went on with for three days starts again from the beginning.
            for n in (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? [] where CarryTalk.isName(n.hasSuffix(".all") ? String(n.dropLast(4)) : n) { let u = inbox.appending(path: n); if let s = try? Stamp(u), now().timeIntervalSince(s.modified) > 3 * 86400 { unlink(u.path) } }
            var w = CarryTalk.Welcome(ready: true); w.here = here; w.title = Text.safe(root.title, max: 40); w.providers = Provider.allCases.map(\.rawValue)
            w.isSame = CarryTalk.isOne(root, drive: h.drive, path: h.path, mount: Self.mount(root.path))
            guard here else { let waits = try waiting(); w.held = h.held.filter { waits[$0] != nil }; return w }
            _ = try? deliver()
            let (d, open) = try home(h); w.mac = d.mac
            // The surest sign that both Macs mean one place: a list only that Mac could have written is there.
            if let l = h.list, CopyFolder.isList(l) { w.isSame = open.lists.has(l) }
            if !h.held.isEmpty { let there = try CopyRun.onDrive(open, d.mac), ids = Set(there.copies.map(\.id)).union(there.removed), waits = try waiting(); w.placed = h.held.filter(ids.contains); w.held = h.held.filter { !ids.contains($0) && waits[$0] != nil }; w.list = there.names.last }
            return w
        }
        private static func mount(_ p: String) -> String? { var s = statfs(); guard statfs(p, &s) == 0 else { return nil }; return withUnsafeBytes(of: s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        /// Every version that waits here, by its ID.
        private func waiting() throws -> [String: Copy] {
            guard !absent(copies.lists) else { return [:] }; let o = try copies.open(create: false)
            return try o.listNames().map { try o.read($0) }.flatMap(\.copies).reduce(into: [:]) { $0[$1.id] = $1 }
        }

        // MARK: Pieces that arrive
        private func ready(_ n: String) -> URL { CopyFolder.isOurs(n) ? copies.parts.appending(path: n) : inbox.appending(path: n + ".all") }
        private func has(_ i: CarryTalk.Item, removed: (Int64) -> Void = { _ in }) throws -> CarryTalk.Has {
            guard CarryTalk.isName(i.name), i.bytes >= 0 else { throw ArchiveError.unsafePath }
            let done = ready(i.name); if !absent(done) { let s = try CarryTalk.sum(done); if s.bytes == i.bytes, s.sum == i.sum { return .init(name: i.name, at: i.bytes, sum: i.sum, done: true) }; if unlink(done.path) == 0 { removed(s.bytes) } }
            // On the drive already, from a try whose answer was lost. What it holds is compared when the version is put together.
            if CopyFolder.isOurs(i.name), here, let g = try? guest(), let (_, open) = try? home(g.hello), open.parts.has(i.name), let s = try? CarryTalk.sum(open.folder.parts.appending(path: i.name), fresh: true), s.bytes == i.bytes, s.sum == i.sum { return .init(name: i.name, at: i.bytes, sum: i.sum, done: true) }
            let part = inbox.appending(path: i.name); guard !absent(part) else { return .init(name: i.name, at: 0) }
            let s = try CarryTalk.sum(part); return .init(name: i.name, at: s.bytes, sum: s.sum)
        }
        private func put(_ all: [CarryTalk.Piece], _ used: inout Int64) throws -> [CarryTalk.Has] {
            var out: [CarryTalk.Has] = []; let least = Int64(config.defaultKeepFreeGB * 1e9)
            for p in all {
                let i = p.item, n = Int64(p.data.count); guard CarryTalk.isName(i.name), i.bytes >= 0, p.at >= 0, n <= i.bytes, p.at <= i.bytes - n else { throw ArchiveError.unsafePath }
                // All that is still to come of it has to fit, so that no half of one fills this Mac and stands in the way of the others.
                let u = inbox.appending(path: i.name), gone = p.fresh && p.at == 0 ? (try? Stamp(u))?.size ?? 0 : 0, rest = i.bytes - p.at
                guard i.bytes <= spool, used - gone <= spool - rest, let f = free(base), f + gone - rest >= least else { out.append(.init(name: i.name, at: 0, why: CarryWait.carrierFull.rawValue)); break }
                if here, !CopyFolder.isOurs(i.name), let d = free(URL(fileURLWithPath: root.path)), d - rest < floor { out.append(.init(name: i.name, at: 0, why: CarryWait.driveFull.rawValue)); break }
                let f2 = Darwin.open(u.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600); guard f2 >= 0 else { throw ArchiveError.unavailable }; defer { close(f2) }
                var s = stat(); guard fstat(f2, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw ArchiveError.unavailable }
                if p.fresh, p.at == 0 { guard ftruncate(f2, 0) == 0 else { throw ArchiveError.unavailable }; used -= s.st_size; s.st_size = 0 }
                // Not where this one goes on: the other Mac is told how far it is, and asks for the rest of the way.
                guard s.st_size == p.at else { out.append(try has(i) { used -= $0 }); continue }
                var at = 0; let wrote = p.data.withUnsafeBytes { b in while at < b.count { let k = pwrite(f2, b.baseAddress! + at, b.count - at, off_t(p.at) + off_t(at)); if k < 0, errno == EINTR { continue }; guard k > 0 else { return false }; at += k }; return true }
                guard wrote else { let full = errno == ENOSPC || errno == EDQUOT; guard ftruncate(f2, off_t(p.at)) == 0 else { throw ArchiveError.unavailable }; if full { out.append(.init(name: i.name, at: p.at, why: CarryWait.carrierFull.rawValue)); break }; throw ArchiveError.unavailable }
                used += n; guard p.at + n == i.bytes else { out.append(.init(name: i.name, at: p.at + n)); continue }
                // All of it. It counts only when what is on this disk is what the other Mac has.
                guard fsync(f2) == 0, let g = try? CarryTalk.sum(u, fresh: true), g.bytes == i.bytes, g.sum == i.sum else { if unlink(u.path) == 0 { used -= i.bytes }; out.append(.init(name: i.name, at: 0, why: CarryWait.failed.rawValue)); continue }
                if CopyFolder.isOurs(i.name) { _ = try copies.open() }; let to = ready(i.name); let replaced = absent(to) ? 0 : try Stamp(to).size
                guard Darwin.rename(u.path, to.path) == 0 else { throw ArchiveError.unavailable }; used -= replaced; out.append(.init(name: i.name, at: i.bytes, sum: i.sum, done: true))
            }
            return out
        }

        // MARK: Putting versions in place
        private func land(_ all: [Copy]) throws -> CarryTalk.Landed {
            let g = try guest(); guard all.allSatisfy(\.isSensible) else { throw ArchiveError.unsafePath }
            let o = try copies.open()
            if here { do { return try place(all, g.hello, from: o) } catch let e as CopyStop { return CarryTalk.Landed(why: Self.why(e)) } catch ArchiveError.full { return CarryTalk.Landed(why: CarryWait.driveFull.rawValue) } catch ArchiveError.unavailable where (try? CopyDrive.identify(root)) == nil {} }
            // The drive is away. A version waits here only when every piece that was sent is here and sound; the others stay with that Mac.
            var out = CarryTalk.Landed(), keep: [Copy] = []; let known = try waiting()
            for c in all { if known[c.id] != nil { out.held.append(c.id); continue }
                if c.pieces.allSatisfy({ (try? o.load($0.part)) != nil }) { keep.append(c); out.held.append(c.id) } else { out.lacking.append(c.id) } }
            if !keep.isEmpty { for i in keep.indices { keep[i].checked = nil }; try o.write(CopyList(mac: "waiting", at: now(), copies: keep, removed: [])) }
            return out
        }
        private static func why(_ e: CopyStop) -> String { switch e { case .full, .limit: CarryWait.driveFull.rawValue; default: CarryWait.driveAway.rawValue } }
        /// As `CopyRun.deliver` does it on the Mac itself: piece by piece, read back from the drive, and the list last.
        private func place(_ all: [Copy], _ h: CarryTalk.Hello, from spool: CopyFolder.Open) throws -> CarryTalk.Landed {
            let (d, open) = try home(h); var out = CarryTalk.Landed(), done: [Copy] = [], fine = Set<String>(), bytes: Int64 = 0; out.mac = d.mac
            func still() throws { guard (try? CopyDrive.identify(root)) != nil, open.isStill() else { throw CopyStop.away } }
            for var c in all {
                do {
                    for p in c.pieces where !fine.contains(p.part.name) {
                        if spool.parts.has(p.part.name) {
                            try still(); guard let f = free(d.folder.url) else { throw CopyStop.away }; if f - p.stored < floor { throw CopyStop.full(p.stored) }
                            let isNew = !open.parts.has(p.part.name); try open.bring(p.part, from: spool); if isNew { bytes += p.stored }
                        } else { _ = try open.load(p.part) }                        // a piece of an earlier version: read again before this one counts
                        fine.insert(p.part.name)
                    }
                    c.mac = d.mac; c.checked = now(); done.append(c); out.placed.append(c.id)
                } catch let e as CopyStop { if case .full = e { out.why = CarryWait.driveFull.rawValue; break }; throw e } catch ArchiveError.full { out.why = CarryWait.driveFull.rawValue; break } catch { try still(); out.lacking.append(c.id) }
            }
            if !done.isEmpty {
                try still(); out.list = try open.write(CopyList(mac: d.mac, at: now(), copies: done, removed: [])); try still(); try count(done.count, bytes)
                // It is on the drive and was read back, so it need not stay here. A piece that something else here still waits for does.
                let held = Set(try waiting().values.filter { !out.placed.contains($0.id) }.flatMap(\.pieces).map(\.part.name))
                for p in done.flatMap(\.pieces) where fine.contains(p.part.name) && !held.contains(p.part.name) { spool.drop(p.part) }
            }
            return out
        }
        func deliver() throws -> Bool {
            guard !absent(copies.lists), here else { return absent(copies.lists) }; let o = try copies.open(create: false), h = try guest().hello; var whole = true
            for n in try o.listNames() {
                let l = try o.read(n)
                let r = try place(l.copies, h, from: o); if r.placed.count + r.lacking.count == l.copies.count { o.lists.remove(n) { _ = try o.read(n) } } else { whole = false }
            }
            // Pieces that no list here names any more, after a day.
            let used = Set(try waiting().values.flatMap(\.pieces).map(\.part.name)); for n in try o.sizes().keys where CopyFolder.isOurs(n) && !used.contains(n) { let u = copies.parts.appending(path: n); if let s = try? Stamp(u), now().timeIntervalSince(s.modified) > 86400 { unlink(u.path) } }
            return whole
        }

        // MARK: Readable files
        private func folder(_ g: Guest) throws -> OriginalsFolderOnDrive {
            let (d, _) = try home(g.hello); return try OriginalsFolderOnDrive(URL(fileURLWithPath: root.path), level: g.hello.level, mac: d.mac, writer: g.hello.writer)
        }
        /// `bytes` 0 and no item sent yet: only asked whether it can go on after what is there.
        private func file(_ all: [CarryTalk.File], _ g: Guest) throws -> [CarryTalk.Put] {
            guard here else { return all.map { .init(path: $0.path, ok: false, why: CarryWait.driveAway.rawValue) } }
            let f: OriginalsFolderOnDrive; do { f = try folder(g) } catch ArchiveError.taken { return all.map { .init(path: $0.path, ok: false, why: "taken") } } catch { return all.map { .init(path: $0.path, ok: false, why: CarryWait.driveAway.rawValue) } }
            var out: [CarryTalk.Put] = [], n = 0, bytes: Int64 = 0
            for x in all {
                guard x.path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ component(String($0)) }), !x.path.hasPrefix(".") , CarryTalk.isName(x.item.name) else { throw ArchiveError.unsafePath }
                if x.item.bytes < 0 { out.append(.init(path: x.path, ok: x.was.map { f.longer(x.path, $0) == 0 && (try? f.tail(x.path, $0.dst)) == $0.tail } ?? false)); continue }      // may it go on there
                let u = ready(x.item.name)
                do {
                    guard let s = free(f.url) else { throw ArchiveError.unavailable }; if s - x.item.bytes < floor { throw ArchiveError.full }
                    // Put there before, and the answer was lost.
                    if let i = f.info(x.path), i.st_size == x.bytes, try f.sum(x.path).text == x.sum { unlink(u.path); out.append(.init(path: x.path, ok: true)); continue }
                    guard let has = try? CarryTalk.sum(u), has.bytes == x.item.bytes, has.sum == x.item.sum else { out.append(.init(path: x.path, ok: false, why: CarryWait.failed.rawValue)); continue }
                    let h = try openReader(u); defer { try? h.close() }
                    func give(_ put: (UnsafeRawBufferPointer) throws -> Void) throws { while let d = try autoreleasepool(invoking: { try h.read(upToCount: 1 << 20) }), !d.isEmpty { try d.withUnsafeBytes { try put($0) } } }
                    var aside: String?, asideBytes: Int64 = 0, sum = ""
                    if x.from > 0, let was = x.was { guard was.dst == x.from, f.longer(x.path, was) == 0 else { out.append(.init(path: x.path, ok: false, why: "moved")); continue }; sum = try f.extend(x.path, was, modified: x.modified, give).sum }
                    else { let r = try f.place(x.path, modified: x.modified, stamp: now(), give); sum = r.sum; aside = r.aside; asideBytes = r.aside.flatMap { f.info($0)?.st_size } ?? 0 }
                    guard sum == x.sum else { out.append(.init(path: x.path, ok: false, aside: aside, why: CarryWait.failed.rawValue)); continue }
                    unlink(u.path); n += 1; bytes += x.item.bytes; out.append(.init(path: x.path, ok: true, aside: aside, asideBytes: asideBytes))
                } catch ArchiveError.full { out.append(.init(path: x.path, ok: false, why: CarryWait.driveFull.rawValue)); break }
                catch ArchiveError.exists { out.append(.init(path: x.path, ok: false, why: "moved")) }
                catch { if (try? CopyDrive.identify(root)) == nil || !f.isStill() { out.append(.init(path: x.path, ok: false, why: CarryWait.driveAway.rawValue)); break }; out.append(.init(path: x.path, ok: false, why: CarryWait.failed.rawValue)) }
            }
            try count(n, bytes); return out
        }
        private func list(_ i: CarryTalk.Item, _ g: Guest) throws -> CarryTalk.Fits {
            guard here, CarryTalk.isName(i.name) else { return .init(fits: [false], why: CarryWait.driveAway.rawValue) }; let u = ready(i.name); defer { unlink(u.path) }
            guard let d = try? readFile(u, limit: 256 << 20), Int64(d.count) == i.bytes, digest(d) == i.sum else { return .init(fits: [false], why: CarryWait.failed.rawValue) }
            try folder(g).write(list: d); return .init(fits: [true])
        }
    }
}
