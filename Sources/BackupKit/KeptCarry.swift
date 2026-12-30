import Foundation
import HelperCore

/// Runs a few things at a time on threads of low priority. A network drive can hold a question for minutes: then this is over, and what still hangs ends by itself when the drive answers or lets go.
enum KeptLanes {
    static let quiet = DispatchQueue(label: "kept", qos: .background), sooner = DispatchQueue(label: "kept.asked", qos: .utility)
    private final class Board<T: Sendable>: @unchecked Sendable { let lock = NSLock(); var next = 0, out: [(Int, T)] = [], isOver = false, c: CheckedContinuation<[(Int, T)], Never>?
        func take(_ n: Int) -> Int? { lock.withLock { guard !isOver, next < n else { return nil }; next += 1; return next - 1 } }
        func put(_ i: Int, _ t: T, ends: Bool) { lock.withLock { out.append((i, t)); if ends { isOver = true } } }
        var count: Int { lock.withLock { out.count } }
        func end() { let (k, o) = lock.withLock { () -> (CheckedContinuation<[(Int, T)], Never>?, [(Int, T)]) in let k = c; c = nil; isOver = true; return (k, out.sorted { $0.0 < $1.0 }) }; k?.resume(returning: o) } }
    /// `moved`: any number that changes while bytes flow. `isLast`: nothing after this result is begun.
    static func run<T: Sendable>(_ n: Int, asked: Bool, lanes: Int = 3, moved: @escaping @Sendable () -> Int64, answers: @escaping @Sendable () async -> Bool, isLast: @escaping @Sendable (T) -> Bool, _ one: @escaping @Sendable (Int) -> T) async -> (done: [(Int, T)], hangs: Bool) {
        guard n > 0 else { return ([], false) }; let b = Board<T>(), hung = CopyFlag()
        let watch = Task { var last: (Int, Int64) = (-1, -1), still = 0; while !Task.isCancelled { try? await Task.sleep(for: .seconds(5)); let now = (b.count, moved()); still = now == last ? still + 1 : 0; last = now; if still >= 6, !Task.isCancelled, await !answers() { hung.isSet = true; b.end() } } }
        defer { watch.cancel() }
        let out = await withCheckedContinuation { c in b.lock.withLock { b.c = c }; (asked ? sooner : quiet).async { DispatchQueue.concurrentPerform(iterations: min(n, min(lanes, max(1, ProcessInfo.processInfo.activeProcessorCount / 3)))) { _ in while let i = b.take(n) { autoreleasepool { let t = one(i); b.put(i, t, ends: isLast(t)) } } }; b.end() } }
        return (out, hung.isSet)
    }
}

/// The readable files of this Mac at one level, from one place to another. Each one is read, written, read back and compared with the sum it was saved with.
/// It begins where it ended: what is on the new place's list was read back there.
struct TreeCarry: Sendable {
    let db: Database, from: CopyDrive, to: CopyDrive, level: HistoryLevel, writer: String, flag: CopyFlag, asked: Bool, most: Int64?
    /// A move: everything goes, whatever was once cleared on the new place, and what is on its list is read there again. Nil: a back-up.
    var since: Date? = nil
    var allowClone = true
    /// Other choices were made on the way, so a back-up ends here and begins again by those.
    var over = CopyFlag()
    let answers: @Sendable (StorageRoot, Double) async -> Bool, now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?, isBusy: @Sendable () -> Bool, tell: @Sendable (Int, Int) -> Void
    /// bad: not what was saved any more, so it stayed. nameless: its name cannot stand on the new place.
    struct Result: Sendable { var done = 0, of = 0, bad = 0, nameless = 0, sent: Int64 = 0, shared: Int64 = 0 }
    private enum Job: Sendable { case file(String, SavedOriginal, was: SavedOriginal?), aside(OriginalsLedger.Aside), look(String, Int64, String) }
    private enum Out: Sendable { case file(SavedOriginal, aside: String?), aside, same, bad, nameless, stop(CopyStop), failed }

    func ledgers() -> (OriginalsLedger, OriginalsLedger) { (OriginalsLedger(db: db, place: from.root.id, mac: from.mac, level: level), OriginalsLedger(db: db, place: to.root.id, mac: to.mac, level: level)) }
    private func jobs() async throws -> (todo: [Job], count: Int, bytes: Int64, known: [String: SavedOriginal]) {
        let (a, b) = ledgers(), mine = try await a.files().filter { $0.value.left == nil }, there = try await b.files(), notes = since == nil ? try await KeptLedger(db: db).notes(to.root.id, "tree") : [:], gone = since == nil ? try await KeptLedger(db: db).notes(to.root.id, "aside") : [:]; var todo: [Job] = [], bytes: Int64 = 0
        for (p, s) in mine.sorted(by: { $0.key < $1.key }) { let t = there[p].flatMap { $0.left == nil ? $0 : nil }; let n = notes[level.rawValue + "/" + p]; if t?.dstSum == s.dstSum || t == nil && n.map({ $0.mark == s.mark || $0.at >= s.at }) == true { continue }; todo.append(.file(p, s, was: t)); bytes += s.dst }
        let had = try await b.asides(), old = try await a.asides(); let has = Set(had.map(\.name))
        // A back-up puts its own earlier state beside the new one, under a name of its own. The same state is not brought there a second time, nor one that was cleared there.
        var same = Set<String>(); if since == nil { same = Set(had.map { $0.path + "\n" + $0.sum }); for (n, x) in gone { same.insert((n.components(separatedBy: ".before-").first ?? n).dropFirst(level.rawValue.count + 1) + "\n" + x.mark) }; for case .file(let p, _, let was?) in todo { same.insert(p + "\n" + was.dstSum) } }
        for x in old where !has.contains(x.name) && gone[level.rawValue + "/" + x.name]?.mark != x.sum && !same.contains(x.path + "\n" + x.sum) { todo.append(.aside(x)); bytes += x.bytes }
        return (todo, mine.count + old.count, bytes, there)
    }
    /// Without looking at the drive.
    func waits() async throws -> (files: Int, bytes: Int64, all: Int) { let j = try await jobs(); return (j.todo.count, j.bytes, j.count) }

    func go() async throws -> Result {
        var (todo, count, _, known) = try await jobs(), r = Result(); r.of = count; r.done = count - todo.count; guard !todo.isEmpty || since != nil && count > 0 else { return r }
        let (_, list) = ledgers(), source: OriginalsFolderOnDrive, target: OriginalsFolderOnDrive
        do { source = try OriginalsFolderOnDrive(URL(fileURLWithPath: from.root.path), level: level, mac: from.mac, writer: writer); target = try OriginalsFolderOnDrive(URL(fileURLWithPath: to.root.path), level: level, mac: to.mac, writer: writer) } catch ArchiveError.taken { throw ArchiveError.taken } catch { throw CopyStop.away }
        if target.isSame(source) { throw ArchiveError.exists }
        if since != nil { todo = try await recheck(target, todo, &r); known = try await list.files(); guard !todo.isEmpty else { return r } }
        var at = 0, looked = Date.distantPast, used = try await list.bytes(), fails = 0, changed = false; let sharing = target.isOnDisk(of: source)
        func end(_ s: CopyStop) async throws -> Never { if changed, s != .away { try? target.write(list: try await OriginalsRun.list(known, list)) }; throw s }
        while at < todo.count {
            if flag.isSet || over.isSet { try await end(.stopped) }; if Date().timeIntervalSince(looked) > 5 { guard await answers(to.root, 5), await answers(from.root, 5) else { try await end(.away) }; looked = Date() }
            func size(_ j: Job) -> Int64 { switch j { case .file(_, let s, _): s.dst; case .aside(let a): a.bytes; case .look: 0 } }
            var stop = at, need: Int64 = 0; while stop < todo.count, stop - at < 96, need < 256_000_000 { need += size(todo[stop]); stop += 1 }
            if let most, used + need > most { try await end(.limit) }; guard let f = free(target.url) else { try await end(.away) }; if !sharing, f - need < to.floor { try await end(.full(to.floor + need - f)) }
            let part = Array(todo[at..<stop]), day = now(), x = await KeptLanes.run(part.count, asked: asked, lanes: Pace.lanes(to.root.kind, isBusy: isBusy(), isHot: false, usual: 3), moved: { target.sent + target.shared + source.looked }, answers: { [answers, to] in await answers(to.root, 5) }, isLast: { (o: Out) in if case .stop = o { true } else { false } }) { [self] in Pace.rest(isBusy); return one(part[$0], source, target, day) }
            var rows: [(String, SavedOriginal)] = [], asides: [OriginalsLedger.Aside] = [], halt: CopyStop?
            for (i, o) in x.done { switch (part[i], o) {
                case (.file(let p, _, let was), .file(let s, let name)): rows.append((p, s)); used += s.dst - (name == nil ? was?.dst ?? 0 : 0); r.done += 1
                    if let name { asides.append(.init(path: p, name: name, bytes: target.info(name)?.st_size ?? was?.dst ?? 0, sum: was?.dstSum ?? "", modified: was?.modified ?? 0, at: day.timeIntervalSince1970)) }
                case (.aside(let a), .aside): asides.append(a); used += a.bytes; r.done += 1
                case (_, .bad): r.bad += 1; case (_, .nameless): r.nameless += 1; case (_, .stop(let s)): halt = halt ?? s; default: fails += 1 } }
            try await list.save(rows, asides: asides); for (p, s) in rows { known[p] = s }; changed = changed || !rows.isEmpty || !asides.isEmpty; tell(r.done, r.of)
            if x.hangs { target.leave(); throw CopyStop.away }; if let halt { try await end(halt) }; if fails >= 3 { try await end(.away) }; at = stop
        }
        if changed { do { try target.write(list: try await OriginalsRun.list(known, list)) } catch ArchiveError.full { throw CopyStop.full(0) } catch { throw CopyStop.away } }
        if fails > 0 { throw CopyStop.away }; r.sent = target.sent; r.shared = target.shared; return r
    }
    /// A recorded date cannot prove a file was checked during this move. Read every existing match.
    private func recheck(_ target: OriginalsFolderOnDrive, _ todo: [Job], _ r: inout Result) async throws -> [Job] {
        let (a, b) = ledgers(), mine = try await a.files().filter { $0.value.left == nil }, there = try await b.files().filter { $0.value.left == nil }, old = try await a.asides(), had = try await b.asides(); var looks: [(String, Int64, String)] = []
        for (p, s) in mine where there[p]?.dstSum == s.dstSum { looks.append((p, s.dst, s.dstSum)) }
        let names = Set(had.map(\.name)); for x in old where names.contains(x.name) { looks.append((x.name, x.bytes, x.sum)) }
        guard !looks.isEmpty else { return todo }; var bad = Set<String>(); let flag = flag, list = looks
        for k in stride(from: 0, to: list.count, by: 500) {
            guard await answers(to.root, 5) else { throw CopyStop.away }; let part = Array(list[k..<min(k + 500, list.count)])
            let x = await KeptLanes.run(part.count, asked: asked, moved: { target.looked }, answers: { [answers, to] in await answers(to.root, 5) }, isLast: { (o: Out) in if case .stop = o { true } else { false } }) { i -> Out in
                if flag.isSet { return .stop(.stopped) }; guard target.isStill() else { return .stop(.away) }; let (p, n, sum) = part[i]; guard let s = target.info(p), s.st_mode & S_IFMT == S_IFREG, s.st_size == n else { return target.isStill() ? .bad : .stop(.away) }
                var h = RunningHash(); do { try target.each(p) { if flag.isSet { throw CopyStop.stopped }; h.add($0) } } catch let e as CopyStop { return .stop(e) } catch { return .stop(.away) }; return h.text == sum ? .same : .bad }
            if x.hangs { throw CopyStop.away }; for (i, o) in x.done { if case .stop(let s) = o { throw s }; if case .bad = o { bad.insert(part[i].0) } }
        }
        guard !bad.isEmpty else { return todo }; try await b.lose(bad); r.done -= bad.count
        return todo + mine.filter { bad.contains($0.key) }.map { .file($0.key, $0.value, was: nil) } + old.filter { bad.contains($0.name) }.map { .aside($0) }
    }
    private struct NotIt: Error {}
    private func one(_ j: Job, _ source: OriginalsFolderOnDrive, _ target: OriginalsFolderOnDrive, _ day: Date) -> Out {
        do {
            if flag.isSet || over.isSet { return .stop(.stopped) }; guard target.isStill(), source.isStill() else { return .stop(.away) }
            func read(_ p: String, _ sum: String, _ put: (UnsafeRawBufferPointer) throws -> Void) throws { var h = RunningHash(); try source.each(p) { if flag.isSet { throw CopyStop.stopped }; h.add($0); try put($0) }; guard h.text == sum else { throw NotIt() } }
            switch j {
            case .look: return .same
            case .aside(let a):
                guard source.info(a.name)?.st_size == a.bytes else { return .bad }; let f = try source.hold(a.name); defer { close(f) }
                let x = try target.place(a.name, modified: a.modified, stamp: day, clone: f) { try read(a.name, a.sum, $0) }; return x.sum == a.sum ? .aside : .bad
            case .file(let p, var s, let was):
                guard source.info(p)?.st_size == s.dst else { return .bad }; let f = try source.hold(p); defer { close(f) }
                // One that only grew gets only what is new, when the copy there is still what was written.
                if let was, was.dst > 0, was.dst < s.dst, target.longer(p, was) == 0 {
                    var h = RunningHash(), n: Int64 = 0; try source.each(p) { d in let k = min(Int64(d.count), was.dst - n); if k > 0 { h.add(UnsafeRawBufferPointer(rebasing: d[..<Int(k)])); n += k } }
                    if h.text == was.dstSum { do {
                        let more: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void = { put in var at: Int64 = 0; try read(p, s.dstSum) { d in let skip = max(0, min(Int64(d.count), was.dst - at)); at += Int64(d.count); if skip < d.count { try put(UnsafeRawBufferPointer(rebasing: d[Int(skip)...])) } } }
                        let x = if allowClone, let y = try target.regrow(p, was, modified: s.modified, clone: f, more) { y } else { try target.extend(p, was, modified: s.modified, more) }
                        guard x.sum == s.dstSum else { return .failed }
                        // An append reused the recorded hash of the prefix. A move must prove those bytes on the new drive too.
                        if since != nil {
                            let back = try target.sum(p)
                            guard back.size == s.dst, back.text == s.dstSum, target.isStill() else { return .failed }
                        }
                        s.at = day.timeIntervalSince1970; return .file(s, aside: nil)
                    } catch ArchiveError.exists {} }                               // somebody changed the copy there: it stays, beside a good one
                }
                let x = try target.place(p, modified: s.modified, stamp: day, clone: f) { try read(p, s.dstSum, $0) }; s.at = day.timeIntervalSince1970; return .file(s, aside: x.aside)
            }
        } catch is NotIt { return .bad } catch let e as CopyStop { return .stop(e) } catch ArchiveError.nameless { return .nameless } catch ArchiveError.full { return .stop(.full(0)) } catch ArchiveError.unsafePath { return .bad }
        catch { return (try? CopyDrive.identify(to.root)) != nil && target.isStill() && (try? CopyDrive.identify(from.root)) != nil && source.isStill() ? .failed : .stop(.away) }
    }
}

extension CopyRun {
    func carry(_ from: CopyDrive, to: CopyDrive, _ level: HistoryLevel, _ step: String, _ base: (done: Int, of: Int) = (0, 0), since: Date? = nil) -> TreeCarry {
        let tell = tell, began = now(); var t = TreeCarry(db: ledger.db, from: from, to: to, level: level, writer: writer, flag: flag, asked: why == "asked", most: plan.maxBytes, since: since, answers: answers, now: now, free: free, isBusy: isBusy) { d, n in tell(CopyProgress(step: step, done: base.done + d, of: base.of + n, startedAt: began)) }
        if since == nil { t.over = over }; return t
    }
    static let trees: [HistoryLevel] = [.core, .all]

    /// Every sound copy that is not there yet, each piece read back there. `trusts`: what stands on our list for the new place was read back there once and is looked over in turn.
    func bring(_ sound: [Copy], from: CopyFolder.Open, _ new: CopyDrive, _ open: CopyFolder.Open, trusts: Bool, _ step: String, _ state: inout CopyState) async throws {
        let there = try await ledger.all(place: new.root.id, mac: new.mac, waiting: false), have = Set(there.map(\.id)), meter = try await self.meter(new, open), place = new.root.id; var fine = Set<String>(), todo: [Copy] = [], fresh: [String: Piece] = [:], bad = Set<String>()
        let damaged = trusts ? Set(try await ledger.db.run("SELECT id FROM copies_version WHERE place=? AND mac=? AND damaged=1", [.text(place), .text(new.mac)]).compactMap { $0["id"]?.string }) : [], same = trusts ? Set(there.filter { !damaged.contains($0.id) }.map { $0.key + "\n" + $0.hash }) : [], notes = trusts ? try await KeptLedger(db: ledger.db).notes(place, "chat") : [:], old = trusts ? try await KeptLedger(db: ledger.db).notes(place, "version") : [:]
        // An ID that was removed there never comes back. What comes under one gets another, the same each time, and stays the whole chat if it was.
        let isMore = !trusts || sound.contains { !same.contains($0.key + "\n" + $0.hash) }, removed = isMore ? try Self.onDrive(open, new.mac).removed : [], whole = removed.isEmpty ? [] : Set(try await ledger.shorts().values)
        let sound = sound.map { c in guard removed.contains(c.id) else { return c }
            var c = c; if whole.contains(c.id) { c.protectedWhole = true }; while removed.contains(c.id) { c.id = "v_" + digest(Data((c.id + place).utf8)).prefix(12) }; return c }
        for c in sound {
            if flag.isSet { throw CopyStop.stopped }; if old[c.key + "\n" + c.hash] != nil { continue }; if let n = notes[c.key], c.copied.timeIntervalSince1970 <= n.at { continue }
            if trusts { if !same.contains(c.key + "\n" + c.hash) { todo.append(c) }; continue }
            if have.contains(c.id), c.pieces.allSatisfy({ fine.contains($0.part.name) || (try? open.load($0.part)) != nil && fine.insert($0.part.name).inserted }) { continue }; try room(new, open); todo.append(c)
        }
        state.moveDone = sound.count - todo.count
        for start in stride(from: 0, to: todo.count, by: 16) {
            var batch: [Copy] = []
            for var c in todo[start..<min(start + 16, todo.count)] {
                for (i, p) in c.pieces.enumerated() where !fine.contains(p.part.name) {
                    if let f = fresh[p.part.name] { c.pieces[i].part = f.part; c.pieces[i].stored = f.stored; continue }
                    let has = open.parts.has(p.part.name); try meter.check(has ? 0 : p.stored)
                    if has, (try? open.load(p.part)) == nil {                 // something else is under that name. It stays, and the piece gets a new one
                        try room(new, open); try meter.check(p.stored); let (part, n) = try open.save(try from.load(p.part)); c.pieces[i].part = part; c.pieces[i].stored = n; fresh[p.part.name] = c.pieces[i]; bad.insert(p.part.name)
                    } else { try open.bring(p.part, from: from); fine.insert(p.part.name) }
                }
                c.mac = new.mac; c.checked = c.checked ?? now(); batch.append(c)          // the day it was first checked: a new folder does not make it newer, or let it expire
            }
            try await ledger.bad(bad, place: place, mac: new.mac); bad = []
            let list = try open.write(CopyList(mac: new.mac, at: now(), copies: batch, removed: [])); try meter.stays(); try await ledger.add(batch, place: place, waiting: false, list: list, mac: new.mac, looked: now())
            try journal.committed(batch, lists: [list])
            state.moveDone += batch.count; tell(CopyProgress(step: step, done: state.moveDone, of: state.moveOf, startedAt: now()))
        }
        // A move changes the place only when the lists there name everything that was to come.
        if !trusts { guard Set(sound.map(\.id)).isSubset(of: Set(try Self.onDrive(open, new.mac).copies.map(\.id))) else { throw ArchiveError.corrupt } }
    }

    /// What is kept on this Mac, once more on the drive that was chosen for it. `plan.place` is that drive here. Each of the two is checked on its own, and nothing the drive holds goes because it went here.
    func follow(from here: CopyDrive, _ state: inout CopyState) async throws {
        state.problems = []; state.wait = nil; guard let chosen = plan.place, let raw = config.roots.first(where: { $0.id == chosen }) else { state.connected = false; state.problems = [CopyProblem("place", "The folder for saved chats is not on the list any more. Nothing was saved. Choose a folder.", fix: "MacAgentHelper setup history.place")]; return }
        if let a = state.active, a != chosen, a == here.root.id || !config.roots.contains(where: { $0.id == a }) { state.active = nil }
        if let a = state.active, a != chosen, try await holds(a, state.names?[a] ?? config.macID) == false { state.active = nil }; if state.active == nil { state.active = chosen; state.move = nil }
        try await ledger.settle(base: base); guard let now = config.roots.first(where: { $0.id == state.active }), let root = try await placed(now), let wanted = try await placed(raw) else { state.connected = false; state.wait = HistoryWait("drive_unknown", "Which drive this folder was on cannot be confirmed. Choose the folder again."); return }
        var drive = drive(root, state); state.moveDone = 0; state.moveOf = 0
        do {
            guard await answers(root, 5) else { throw CopyStop.away }; state.connected = true; do { drive = try await claim(root, &state) } catch is ArchiveError { throw CopyStop.away }
            guard let open = try? drive.folder.open(journal: journal), let from = try? here.folder.open(create: false) else { throw CopyStop.away }
            let lists = try await readLists(drive, open, &state); try await adopt(drive); if lists.whole { try await ledger.isSure(root.id) }; _ = try await look(over: drive, open, &state); try await deliver(drive, open, try await self.meter(drive, open), &state, inventory: lists)
            let sound = try await self.sound(here); state.moveOf = sound.count; try await bring(sound, from: from, drive, open, trusts: true, "Saving to the drive", &state); state.moveDone = 0; state.moveOf = 0
            for l in backed { do { let r = try await carry(here, to: drive, l, "Saving to the drive").go(); if r.bad + r.nameless > 0 { state.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")) } } catch ArchiveError.taken { throw CopyStop.away } }
            state.free = free(drive.folder.url)
        } catch { guard let e = error as? CopyStop ?? (error as? ArchiveError == .full ? .full(Int64(Part.limit)) : nil) else { throw error }
            if e == .away { state.connected = false }; let n = try await self.behind(here, drive); state.uncopied = n; state.wait = Self.wait(e) ?? (e == .away ? HistoryWait("drive", "“\(Text.safe(root.title, max: 40))” disconnected. \(n == 1 ? "1 saved file" : "\(n) saved files") waiting on this Mac.") : nil); return }
        state.uncopied = try await behind(here, drive); if root.id != chosen { try await change(from: drive, to: wanted, &state) } else { state.move = nil }
        try journal.compact()
    }
    func holds(_ place: String, _ mac: String) async throws -> Bool {
        for t in ["copies_version", "originals_file"] where try await ledger.number("SELECT COUNT(*) AS n FROM (SELECT 1 FROM \(t) WHERE place=? AND mac=? LIMIT 1)", [.text(place), .text(mac)]) > 0 { return true }; return false
    }
    func sound(_ d: CopyDrive) async throws -> [Copy] {
        let bad = Set(try await ledger.db.run("SELECT id FROM copies_version WHERE place=? AND mac=? AND damaged=1", [.text(d.root.id), .text(d.mac)]).compactMap { $0["id"]?.string }); return try await ledger.all(place: d.root.id, mac: d.mac, waiting: false).filter { !bad.contains($0.id) }
    }
    /// Files that are kept here and not there yet.
    /// What was saved whole goes nowhere new after a smaller level was chosen.
    private var backed: [HistoryLevel] { Self.trees.filter { plan.level == .all || $0 == plan.level } }
    func behind(_ here: CopyDrive, _ there: CopyDrive) async throws -> Int {
        let have = Set(try await sound(there).map { $0.key + "\n" + $0.hash }), notes = try await KeptLedger(db: ledger.db).notes(there.root.id, "chat"), old = try await KeptLedger(db: ledger.db).notes(there.root.id, "version"); var n = try await sound(here).filter { c in !have.contains(c.key + "\n" + c.hash) && old[c.key + "\n" + c.hash] == nil && notes[c.key].map { c.copied.timeIntervalSince1970 <= $0.at } != true }.count
        for l in backed { n += try await carry(here, to: there, l, "").waits().files }; return n
    }
}
