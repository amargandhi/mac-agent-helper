import Foundation
import HelperCore

/// Hands saved chats that wait on this Mac to another one, and takes them from others. It has no copies of its own: what is sent is what `CopiesEngine`
/// put aside for the drive, piece by piece as it lies there, and the readable files as `OriginalsRun` makes them, with the same things left out.
/// The caller sees to it that nothing is being saved meanwhile.
public actor CarryEngine: CarryService {
    private let context: HelperContext, home: URL, base: URL, now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?, writer: String
    private let taker: CarryTaker, flag = CopyFlag(), board = Board(); private var isRunning = false
    private final class Board: @unchecked Sendable { private let lock = NSLock(); private var p: CarryProgress?; var progress: CarryProgress? { get { lock.withLock { p } } set { lock.withLock { p = newValue } } } }
    /// `home` and what follows are only given in tests.
    public init(context: HelperContext, home: URL? = nil, base: URL = Paths.base, now: @escaping @Sendable () -> Date = { Date() }, free: (@Sendable (URL) -> Int64?)? = nil, writer: String? = nil, answers: (@Sendable (StorageRoot, Double) async -> Bool)? = nil) {
        let free = free ?? { freeBytes($0) }; self.context = context; self.home = home ?? ProcessInfo.processInfo.environment["AGENTHELPER_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        self.base = base; self.now = now; self.free = free; self.writer = writer ?? copiesWriter; taker = CarryTaker(context: context, base: base, now: now, free: free, answers: answers ?? { await CopyDrive.answers($0, within: $1) })
    }

    /// Kept between runs. `held` are with the other Mac until its drive is back; `there`: in place on another drive than this Mac's own, so they stay here as well.
    /// `refused`: readable files that had no room over there, by path. They are not made again until there is.
    struct Memory: Codable, Sendable { var status = CarryStatus(), held: [String: Int64] = [:], there: Set<String> = [], looked: Date?, refused: [String: Refused]?, skipped: [String: Int64]? }
    /// `bytes`: what was to be sent, from `from` on. `mark`: the file as it was then.
    struct Refused: Codable, Sendable { var mark: String, from: Int64, bytes: Int64 }
    private static let key = "carry.state"
    private func memory() async -> Memory { ((try? await context.db.get(Self.key)) ?? nil).flatMap { try? CopyCode.read.decode(Memory.self, from: Data($0.utf8)) } ?? Memory() }
    private func save(_ m: Memory) async { if let d = try? CopyCode.write.encode(m) { try? await context.db.set(Self.key, String(decoding: d, as: UTF8.self)) } }
    public func status() async -> CarryStatus { var s = await memory().status; s.progress = board.progress; return s }
    public func stop() async { if isRunning { flag.isSet = true } }

    /// What this Mac would send now. Nil: saving is off, or its folder is not known.
    private func desk() async -> CarryRun? {
        guard (try? await HistoryTables.prepare(context.db)) != nil, (try? await OriginalsLedger.prepare(context.db)) != nil else { return nil }
        let store = SetupStore(context.db), c = await context.config.value; var plan = HistoryPlan((try? await store.choices()) ?? [:]); plan.narrow((try? await store.marks()) ?? [:]); plan.stages = true
        let ledger = CopyLedger(db: context.db), s = ((try? await context.db.get("copies.state")) ?? nil).flatMap { try? CopyCode.read.decode(CopyState.self, from: Data($0.utf8)) } ?? CopyState()
        guard plan.on, let id = s.active ?? plan.place, let raw = c.roots.first(where: { $0.id == id }), let root = try? await ledger.known(raw, base: base) else { return nil }
        return CarryRun(ledger: ledger, plan: plan, config: c, home: home, base: base, root: root, mac: s.names?[id] ?? c.macID, writer: writer, state: s, flag: flag, now: now, free: free)
    }
    public func look() async -> CarryStatus {
        var m = await memory(); guard !isRunning, let d = await desk() else { var s = m.status; s.progress = board.progress; return s }
        let seen = m; if let n = await Task.detached(priority: .utility, operation: { try? await d.left(seen) }).value { m = await memory(); m.status.left = n; m.looked = now(); await save(m) }; return m.status
    }
    public func send(to mac: String, limitMBps: Double?, slice: TimeInterval?, mayGo: @escaping @Sendable () async -> CarryWait?, progress: @escaping @Sendable (CarryProgress) -> Void, ask: @escaping Ask) async -> CarryStatus {
        guard !isRunning else { return await status() }; isRunning = true; flag.isSet = false; defer { isRunning = false; board.progress = nil }
        var m = await memory(); if m.status.to != mac { m = Memory(); m.status.to = mac }; m.status.lastTry = now(); m.status.wait = nil
        guard let d = await desk() else { m.status.wait = nil; m.status.left = CarryCount(); await save(m); return m.status }
        let board = board, line = CarryLine(ask: ask, limit: limitMBps.map { max(1000, $0 * 1e6) }, end: slice.map { Date().addingTimeInterval($0) }, flag: flag, mayGo: mayGo) { p in board.progress = p; progress(p) }, before = m
        m = await Task.detached(priority: .utility) { var m = before
            do { try await d.go(&m, line) } catch let h as CarryHalt { m.status.wait = h.why } catch CopyStop.stopped { m.status.wait = .stopped } catch CarryLine.Over.time {} catch CopyStop.thisMacFull { m.status.wait = .thisMacFull } catch { m.status.wait = .failed }
            if let n = try? await d.left(m) { m.status.left = n }; return m }.value
        m.looked = now(); m.status.held = CarryCount(files: m.held.count, bytes: m.held.values.reduce(0, +)); await save(m); return m.status
    }
    var space: CarryTaker.Space { taker.space }
    public func take(_ args: [String: JSONValue], from mac: String, spool: Int64) async throws -> JSONValue { try await taker.take(args, from: mac, spool: spool) }
    public func deliver() async -> Bool { await taker.deliver() }
    public func guests() async -> (macs: [String: CarryGuest], spool: CarryCount) { await taker.guests() }
}

/// The way to the other Mac: how fast, how long, and whether it may still be used.
final class CarryLine: @unchecked Sendable {
    enum Over: Error { case time }
    private let send: CarryService.Ask, limit: Double?, end: Date?, flag: CopyFlag, mayGo: @Sendable () async -> CarryWait?, tell: @Sendable (CarryProgress) -> Void
    private let lock = NSLock(), began = Date(); private var p = CarryProgress(), due = Date(), looked = Date.distantPast
    init(ask: @escaping CarryService.Ask, limit: Double?, end: Date?, flag: CopyFlag, mayGo: @escaping @Sendable () async -> CarryWait?, tell: @escaping @Sendable (CarryProgress) -> Void) { send = ask; self.limit = limit; self.end = end; self.flag = flag; self.mayGo = mayGo; self.tell = tell }
    /// So much in one question that a slow line can be stopped within seconds.
    var most: Int { limit.map { min(CarryTalk.most, max(16_000, Int($0 * 2))) } ?? CarryTalk.most }
    func plan(files: Int, bytes: Int64) { change { $0.ofFiles += files; $0.ofBytes += bytes } }
    func did(files: Int = 0, bytes: Int64 = 0) { change { $0.files += files; $0.bytes += bytes; let t = Date().timeIntervalSince(self.began); $0.bytesPerSecond = t > 1 ? Double($0.bytes) / t : nil } }
    private func change(_ f: (inout CarryProgress) -> Void) { let q = lock.withLock { p.startedAt = began; f(&p); return p }; tell(q) }
    private func due(after n: Int) -> TimeInterval { lock.withLock { let now = Date(); if due < now { due = now }; let wait = due.timeIntervalSince(now); if let limit { due += Double(n) / limit }; return wait } }

    func ask<A: Encodable, B: Decodable>(_ s: CarryTalk.Step, _ a: A, _ b: B.Type, bytes: Int = 0) async throws -> B {
        let args: [String: JSONValue] = ["step": .string(s.rawValue), "d": .string(try CarryTalk.pack(a))]; var tries = 0
        while true {
            if flag.isSet { throw CopyStop.stopped }; if let end, Date() > end { throw Over.time }
            if Date().timeIntervalSince(lock.withLock { looked }) > 2 { if let w = await mayGo() { throw CarryHalt(w) }; lock.withLock { looked = Date() } }
            // Slept in short turns, so that stopping is heard.
            var wait = tries == 0 ? due(after: bytes) : Double(tries) * 1.5; while wait > 0 { if flag.isSet { throw CopyStop.stopped }; try? await Task.sleep(for: .seconds(min(0.5, wait))); wait -= 0.5 }
            // A line that was cut for a moment is tried twice more. Every question may be asked again.
            do { return try CarryTalk.unpack(b, try await send(args)) } catch let h as CarryHalt { throw h } catch { tries += 1; guard tries < 3 else { throw CarryHalt(.macAway) } }
        }
    }
}

/// One turn of sending, away from the engine.
struct CarryRun: Sendable {
    let ledger: CopyLedger, plan: HistoryPlan, config: Config, home: URL, base: URL, root: StorageRoot, mac: String, writer: String, state: CopyState, flag: CopyFlag
    let now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?
    private var staging: CopyFolder { CopyFolder(url: CopyRun.waiting(root.id, base)) }
    private var files: OriginalsLedger { OriginalsLedger(db: ledger.db, place: root.id, mac: mac, level: plan.level) }
    private var isMoving: Bool { state.active != nil && state.active != plan.place }

    // MARK: What is left
    func left(_ m: CarryEngine.Memory) async throws -> CarryCount {
        let w = try await waiting(m); var n = CarryCount(files: w.count, bytes: Self.size(w)); let r = try await readable(m).todo; n.files += r.count; n.bytes += r.reduce(0) { $0 + $1.size }; return n
    }
    private static func size(_ c: [Copy]) -> Int64 { c.flatMap(\.pieces).reduce(into: [String: Int64]()) { $0[$1.part.name] = $1.stored }.values.reduce(0, +) }
    private func waiting(_ m: CarryEngine.Memory) async throws -> [Copy] { try await ledger.all(place: root.id, mac: mac, waiting: true).filter { m.held[$0.id] == nil && !m.there.contains($0.id) } }
    private func readable(_ m: CarryEngine.Memory) async throws -> (todo: [OriginalItem], known: [String: SavedOriginal]) {
        // On another drive than this Mac's own there is nothing to put a longer file after, so the readable files wait for their own.
        guard plan.level != .light, m.status.isSame != false, !isMoving else { return ([], [:]) }; let scan = OriginalsScan(home: home, claude: config.extraClaudeConfigDirs, plan: plan), known = try await files.files(), t = now().timeIntervalSince1970
        // What a person cleared on the drive is not brought there again, as with a save.
        try await KeptLedger.prepare(ledger.db); let notes = try await KeptLedger(db: ledger.db).notes(root.id, "tree")
        return (OriginalsRun.ordered(scan.items.filter { i in guard let k = known[i.path] else { return notes[plan.level.rawValue + "/" + i.path]?.mark != i.mark }; return !(k.mark == i.mark || i.form == .database && k.left == nil && t - k.at < OriginalsRun.daily) }, now()), known)
    }

    // MARK: Sending
    func go(_ m: inout CarryEngine.Memory, _ line: CarryLine) async throws {
        let lists = try await ledger.lists(place: root.id, mac: mac).filter(CopyFolder.isList).sorted()
        let hello = CarryTalk.Hello(writer: writer, names: Array(NSOrderedSet(array: [mac, config.macID, config.macID + "-" + writer.prefix(6)])) as? [String] ?? [mac], level: plan.level, drive: root.driveID, path: root.path, list: lists.last, held: Array((m.held.keys.sorted() + (m.status.isSame == true ? [] : m.there.sorted())).prefix(20_000)))
        let w = try await line.ask(.hello, hello, CarryTalk.Welcome.self); guard w.ready else { throw CarryHalt(w.why.flatMap(CarryWait.init(rawValue:)) ?? .notReady) }
        m.status.place = w.title.map { Text.safe($0, max: 40) }; if w.here { m.status.isSame = w.isSame }
        // It has turned out to be this Mac's own place after all, so what was put there counts as saved.
        if w.here, w.isSame, !m.there.isEmpty { let there = m.there.intersection(w.placed); m.there = []; m.status.placed.files -= there.count; try await landed(there, list: nil, as: w.mac ?? mac, &m) }
        if w.here, !m.held.isEmpty {
            let back = Set(w.placed).intersection(m.held.keys); try await landed(back, list: w.list, as: w.mac ?? mac, &m)
            // The other Mac has lost it, or never had it. It is still here, so it is sent again.
            let asked = Set(hello.held); for i in m.held.keys where asked.contains(i) && !back.contains(i) && !w.held.contains(i) { m.held[i] = nil }
        }
        m.there.formIntersection(try await ledger.all(place: root.id, mac: mac, waiting: true).map(\.id)); let todo = try await waiting(m); var r: (todo: [OriginalItem], known: [String: SavedOriginal]) = ([], [:]); if w.here { r = try await readable(m) }; line.plan(files: todo.count + r.todo.count, bytes: Self.size(todo) + r.todo.reduce(0) { $0 + $1.size })
        try await copies(todo, w, &m, line); if w.here { try await originals(r.todo, r.known, w, &m, line) }
        else if m.status.wait == nil, try await !readable(m).todo.isEmpty { m.status.wait = .driveAway }
    }

    /// The copies that wait here, sixteen at a time: first the pieces, then the word that they make a version.
    private func copies(_ all: [Copy], _ w: CarryTalk.Welcome, _ m: inout CarryEngine.Memory, _ line: CarryLine) async throws {
        let ids = Set(all.map(\.id)), old = (m.skipped ?? [:]).filter { ids.contains($0.key) }
        m.skipped = old
        guard !all.isEmpty, let from = try? staging.open(create: false) else { return }
        if !old.isEmpty {
            let sizes = old.sorted { $0.value < $1.value }.prefix(100)
            let has = try await line.ask(.put, sizes.map { Self.probe($0.value) }, [CarryTalk.Has].self)
            for (c, h) in zip(sizes, has) {
                if let why = h.why { guard why == CarryWait.carrierFull.rawValue else { throw CarryHalt(CarryWait(rawValue: why) ?? .failed) }; break }
                m.skipped?[c.key] = nil
            }
            if m.skipped?.isEmpty == false { m.status.wait = .carrierFull }
        }
        // A copy of a provider that Mac cannot read waits here for the drive, as it would if that Mac were away.
        let todo = all.filter { m.skipped?[$0.id] == nil && w.reads($0.provider) }
        var sent = Set<String>(), lacking = 0, at = 0, singles = 0
        while at < todo.count {
            var batch: [Copy] = [], weight = 0, bytes: Int64 = 0
            while at < todo.count, batch.count < 16 {
                let c = todo[at], n = try CopyCode.write.encode(c).count, size = c.pieces.reduce(Int64(0)) { $0 + $1.stored }
                if n > 600_000 { if batch.isEmpty { lacking += 1; at += 1 }; break }
                if !batch.isEmpty, weight + n > 400_000 || bytes + size > 64_000_000 { break }
                batch.append(c); weight += n; bytes += size; at += 1
                if at <= singles { break }
            }
            guard !batch.isEmpty else { continue }
            // A piece that is not here is on the drive already, or this version has to be made again from its chat.
            let parts = batch.flatMap(\.pieces).filter { !sent.contains($0.part.name) && from.parts.has($0.part.name) }.reduce(into: [String: Piece]()) { $0[$1.part.name] = $1 }.values.sorted { $0.part.name < $1.part.name }; var items: [(CarryTalk.Item, URL)] = []
            for p in parts { guard (try? from.load(p.part)) != nil else { try await ledger.spoil(Set(batch.filter { $0.pieces.contains { $0.part.name == p.part.name } }.map(\.id)), place: root.id); continue }
                let u = from.folder.parts.appending(path: p.part.name), s = try CarryTalk.sum(u); items.append((.init(name: p.part.name, bytes: s.bytes, sum: s.sum), u)) }
            do { try await put(items, check: batch.count > 1 || at <= singles ? .batch : .version, line) }
            catch let full as NoSpace {
                // A lost reply can make the probe count the first pieces twice. Check separately once.
                if batch.count > 1 || at > singles { singles = at; at -= batch.count }
                else { m.skipped?[batch[0].id] = full.bytes; m.status.wait = .carrierFull }
                continue
            }
            sent.formUnion(items.map(\.0.name))
            var r = try await line.ask(.land, batch, CarryTalk.Landed.self)
            if !r.lacking.isEmpty, r.why == nil {        // one more try with all of their pieces, for something that went wrong on the other disk
                let again = batch.filter { r.lacking.contains($0.id) }, names = Set(again.flatMap(\.pieces).map(\.part.name)), more = items.filter { names.contains($0.0.name) }
                if !more.isEmpty { try await put(more, line); let x = try await line.ask(.land, again, CarryTalk.Landed.self); r.placed += x.placed; r.held += x.held; r.lacking = x.lacking; r.list = x.list ?? r.list; r.why = x.why }
            }
            lacking += r.lacking.count; try await landed(Set(r.placed), list: r.list, as: r.mac ?? w.mac ?? mac, &m)
            for c in batch where r.held.contains(c.id) { m.held[c.id] = c.pieces.reduce(0) { $0 + $1.stored } }
            line.did(files: r.placed.count + r.held.count); if let why = r.why { throw CarryHalt(CarryWait(rawValue: why) ?? .failed) }
        }
        if lacking > 0 { m.status.wait = .failed }
    }
    /// In place over there, read back and compared. On this Mac's own drive that is what `CopiesEngine` would have noted; what waited here may go.
    private func landed(_ ids: Set<String>, list: String?, as name: String, _ m: inout CarryEngine.Memory) async throws {
        guard !ids.isEmpty else { return }; let mine = try await ledger.all(place: root.id, mac: mac, waiting: true).filter { ids.contains($0.id) }
        m.status.placed.files += mine.count; m.status.placed.bytes += Self.size(mine); m.status.lastPlaced = now(); for i in ids { m.held[i] = nil }
        guard m.status.isSame == true else { m.there.formUnion(ids); return }
        let t = now(); try await ledger.add(mine.map { var c = $0; c.checked = t; return c }, place: root.id, waiting: false, list: name == mac ? list : nil, mac: mac, looked: t); try await tidy()
    }
    /// As in `CopyRun`: a piece goes only when no version waits for it any more, and a list when all of its pieces went.
    private func tidy() async throws {
        guard CopiesEngine.removes, let here = try? staging.open(create: false) else { return }; let still = try await ledger.all(place: root.id, mac: mac, waiting: true), waits = Set(still.map(\.id)), held = Set(still.flatMap(\.pieces).map(\.part.name)), known = try await ledger.ids(place: root.id, mac: mac)
        for n in try here.listNames() { guard let l = try? here.read(n) else { continue }
            guard l.copies.allSatisfy({ known.contains($0.id) && !waits.contains($0.id) }) else { continue }; let parts = l.copies.flatMap(\.pieces).map(\.part)
            for p in parts where !held.contains(p.name) && here.parts.has(p.name) { here.drop(p) }
            if !parts.contains(where: { !held.contains($0.name) && here.parts.has($0.name) }) { here.lists.remove(n) { _ = try here.read(n) } } }
    }

    // MARK: Bytes
    private enum Check { case batch, version }
    private struct NoSpace: Error { let bytes: Int64 }
    private static func probe(_ bytes: Int64) -> CarryTalk.Piece {
        .init(item: .init(name: "00000000-0000-0000-0000-000000000000.raw", bytes: bytes, sum: ""), at: 0, data: Data())
    }
    /// Sends files, or what is missing of them. `from`: where in the file the part to send begins.
    private func put(_ all: [(CarryTalk.Item, URL)], from: Int64 = 0, check: Check? = nil, _ line: CarryLine) async throws {
        var todo: [(CarryTalk.Item, URL, at: Int64, fresh: Bool, tries: Int)] = [], present: Int64 = 0
        for start in stride(from: 0, to: all.count, by: 100) {
            let part = Array(all[start..<min(start + 100, all.count)]), there = try await line.ask(.ask, part.map(\.0), [CarryTalk.Has].self); if let w = there.first?.why { throw CarryHalt(CarryWait(rawValue: w) ?? .failed) }; guard there.count == part.count else { throw CarryHalt(.failed) }
            for ((i, u), h) in zip(part, there) { if h.done { present += i.bytes; continue }
                // What is there already counts only when it is the beginning of what is sent now.
                let fits = try h.at > 0 && h.at < i.bytes && Self.sum(u, from: from, h.at) == h.sum; todo.append((i, u, fits ? h.at : 0, !fits, 0)); if fits { present += h.at } }
        }
        var missing = todo.reduce(Int64(0)) { $0 + $1.0.bytes - $1.at }
        // Ask separately for a batch and each of its retries. For a lone version keep the first data question
        // in its usual place on a broken line: the carrier stops at the probe before writing any piece.
        var probe = check == .version && todo.count > 1 && missing > 0
        do {
            if check == .batch, missing > 0 {
                guard let h = try await line.ask(.put, [Self.probe(missing)], [CarryTalk.Has].self).first else { throw CarryHalt(.failed) }
                if let why = h.why { throw CarryHalt(CarryWait(rawValue: why) ?? .failed) }
            }
            if present > 0 { line.did(bytes: present) }
            while !todo.isEmpty {
                var pieces: [CarryTalk.Piece] = [], room = line.most, n = 0
                while n < min(probe ? 99 : 100, todo.count), room > 0 { let t = todo[n], k = Int(min(Int64(room), t.0.bytes - t.at)); let d = try Self.read(t.1, from + t.at, k); pieces.append(.init(item: t.0, at: t.at, data: d, fresh: t.fresh)); room -= max(k, 400); n += 1; if Int64(k) < t.0.bytes - t.at { break } }
                if probe { pieces.insert(Self.probe(missing), at: 0) }
                var has = try await line.ask(.put, pieces, [CarryTalk.Has].self, bytes: pieces.reduce(0) { $0 + $1.data.count }); var next: [(CarryTalk.Item, URL, at: Int64, fresh: Bool, tries: Int)] = []
                if probe {
                    if let why = has.first?.why { throw CarryHalt(CarryWait(rawValue: why) ?? .failed) }
                    guard !has.isEmpty else { throw CarryHalt(.failed) }; has.removeFirst(); pieces.removeFirst(); probe = false
                }
                guard !has.isEmpty else { throw CarryHalt(.failed) }
                for (j, h) in has.enumerated() where j < pieces.count { var t = todo[j]
                    if let w = h.why, w != CarryWait.failed.rawValue { throw CarryHalt(CarryWait(rawValue: w) ?? .failed) }
                    let n = Int64(pieces[j].data.count)
                    if h.done { missing -= t.0.bytes - t.at; line.did(bytes: n); continue }
                    if h.at == t.at + n, h.why == nil { missing -= n; line.did(bytes: n); t.at = h.at; t.fresh = false }
                    else { t.tries += 1; guard t.tries < 4 else { throw CarryHalt(.failed) }; let ok = try h.at > 0 && h.at < t.0.bytes && !h.sum.isEmpty && Self.sum(t.1, from: from, h.at) == h.sum; missing += t.at - (ok ? h.at : 0); t.at = ok ? h.at : 0; t.fresh = !ok }
                    next.append(t) }
                todo = next + todo[min(has.count, pieces.count)...]
            }
        } catch let h as CarryHalt where check != nil && h.why == .carrierFull { throw NoSpace(bytes: missing) }
    }
    private static func read(_ u: URL, _ at: Int64, _ n: Int) throws -> Data { guard n > 0 else { return Data() }; let h = try openReader(u); defer { try? h.close() }; try h.seek(toOffset: UInt64(at)); guard let d = try h.read(upToCount: n), d.count == n else { throw ArchiveError.changed }; return d }
    private static func sum(_ u: URL, from: Int64, _ n: Int64) throws -> String {
        let h = try openReader(u); defer { try? h.close() }; try h.seek(toOffset: UInt64(from)); var r = RunningHash(), left = n
        while left > 0, let d = try autoreleasepool(invoking: { try h.read(upToCount: Int(min(1 << 20, left))) }), !d.isEmpty { r.add(d); left -= Int64(d.count) }; guard left == 0 else { throw ArchiveError.changed }; return r.text
    }

    // MARK: Readable files
    /// Made here as they would be on the drive, one by one, and only what is new of each is sent.
    private func originals(_ todo: [OriginalItem], _ was: [String: SavedOriginal], _ w: CarryTalk.Welcome, _ m: inout CarryEngine.Memory, _ line: CarryLine) async throws {
        guard !todo.isEmpty, m.status.isSame != false else { return }
        let out = base.appending(path: "carry-out"); if !absent(out) { try FileManager.default.removeItem(at: out) }; try directory(out, create: true); defer { try? FileManager.default.removeItem(at: out) }
        let ledger = files, run = OriginalsRun(ledger: ledger, plan: plan, config: config, home: home, base: base, root: StorageRoot(id: "carry-out", title: "", kind: .local, driveID: nil, path: out.path), writer: writer, why: "asked", flag: flag, answers: { _, _ in true }, now: now, free: free, isBusy: { false }, tell: { _ in })
        let folder = try OriginalsFolderOnDrive(out, level: plan.level, mac: "out", writer: writer), least = Int64(config.defaultKeepFreeGB * 1e9); var used = try await ledger.bytes(), fails = 0, full = false, new = 0, known = was
        // What had no room there is asked about first, and neither made nor sent while there is none. The rest goes on.
        let old = (m.refused ?? [:]).filter { r in todo.contains { $0.path == r.key && $0.mark == r.value.mark } }, still = try await noRoom(old, line); var refusals = 0, none: CarryWait? = still.why
        m.refused = old.filter { still.paths.contains($0.key) }
        for i in todo where m.refused?[i.path] == nil { if flag.isSet { throw CopyStop.stopped }
            guard let f = free(base), f - i.size * 2 >= least else { full = true; continue }; if let most = plan.maxBytes, used + i.size > most { throw CarryHalt(.driveFull) }
            let made = await withCheckedContinuation { (c: CheckedContinuation<OriginalsRun.Outcome, Never>) in OwnThread.run { c.resume(returning: autoreleasepool { run.one(i, nil, folder) }) } }
            switch made {
            case .left(let s), .same(let s): try await ledger.save([(i.path, s)], asides: []); known[i.path] = s; line.did(files: 1)
            case .stop(let w): if w == "stopped" { throw CopyStop.stopped }; full = true
            case .failed: fails += 1
            case .later: break
            case .saved(let s, _, _):
                let u = folder.url.appending(path: i.path); defer { unlink(u.path) }; var from: Int64 = 0; let old = was[i.path]
                // Only the end of a chat that grew, when what is on the drive is still its beginning, here and there.
                if let old, old.left == nil, old.dst > 0, old.dst < s.dst, try Self.sum(u, from: 0, old.dst) == old.dstSum, try await line.ask(.file, [CarryTalk.File(path: i.path, item: .init(name: CarryTalk.name(plan.level, i.path, from: old.dst), bytes: -1, sum: ""), was: old, from: old.dst, modified: s.modified, sum: "", bytes: 0)], [CarryTalk.Put].self).first?.ok == true { from = old.dst }
                var r: CarryTalk.Put?
                do { r = try await send(i.path, u, s, old, from, line); if r?.ok != true, from > 0, r?.why == "moved" { from = 0; r = try await send(i.path, u, s, nil, 0, line) } }
                catch let h as CarryHalt where [.carrierFull, .driveFull].contains(h.why) { r = .init(path: i.path, ok: false, why: h.why.rawValue) }
                // One that is too large must not stand in the way of the others. After three there is no room for anything.
                if let w = r?.why.flatMap(CarryWait.init(rawValue:)), [.carrierFull, .driveFull].contains(w), s.dst > from {
                    m.refused = (m.refused ?? [:]).merging([i.path: .init(mark: i.mark, from: from, bytes: s.dst - from)]) { $1 }; none = w; refusals += 1; if refusals >= 3 { throw CarryHalt(w) }; continue
                }
                guard let r else { throw CarryHalt(.failed) }
                guard r.ok else { if r.why == "taken" { throw CarryHalt(.refused) }; if let w = r.why.flatMap(CarryWait.init(rawValue:)), w != CarryWait.failed { throw CarryHalt(w) }; fails += 1; if fails >= 3 { throw CarryHalt(.failed) }; continue }
                let side = r.aside.map { OriginalsLedger.Aside(path: i.path, name: $0, bytes: r.asideBytes, sum: old?.dstSum ?? "", modified: old?.modified ?? 0, at: now().timeIntervalSince1970) }
                try await ledger.save([(i.path, s)], asides: side.map { [$0] } ?? []); known[i.path] = s; new += 1; used += s.dst - (side == nil ? old?.dst ?? 0 : 0)
                m.status.placed.files += 1; m.status.placed.bytes += s.dst - from; m.status.lastPlaced = now(); m.status.isSame = true; line.did(files: 1, bytes: max(0, i.size - (s.dst - from)))
            }
        }
        if new > 0 { let u = out.appending(path: "list"), d = try await OriginalsRun.list(known, ledger); try d.write(to: u); let i = CarryTalk.Item(name: CarryTalk.name(plan.level, OriginalsFolderOnDrive.list, from: 0), bytes: Int64(d.count), sum: digest(d)); try await put([(i, u)], line); _ = try await line.ask(.list, i, CarryTalk.Fits.self) }
        if full { throw CopyStop.thisMacFull(0) }; if fails > 0 { throw CarryHalt(.failed) }; if let none { throw CarryHalt(none) }
    }
    /// Which of these still have no room there: one question with nothing in it but their sizes, the smallest first. The answer ends at the first that has none.
    private func noRoom(_ r: [String: CarryEngine.Refused], _ line: CarryLine) async throws -> (paths: Set<String>, why: CarryWait?) {
        guard !r.isEmpty else { return ([], nil) }; let all = r.sorted { ($0.value.bytes, $0.key) < ($1.value.bytes, $1.key) }.prefix(100)
        let has = try await line.ask(.put, all.map { CarryTalk.Piece(item: .init(name: CarryTalk.name(plan.level, $0.key, from: $0.value.from), bytes: $0.value.bytes, sum: ""), at: 0, data: Data()) }, [CarryTalk.Has].self)
        let fits = zip(all, has).prefix { $1.why == nil }.map(\.0.key); return (Set(r.keys).subtracting(fits), has.last?.why.flatMap(CarryWait.init(rawValue:)) ?? (fits.count < r.count ? .carrierFull : nil))
    }
    private func send(_ path: String, _ u: URL, _ s: SavedOriginal, _ old: SavedOriginal?, _ from: Int64, _ line: CarryLine) async throws -> CarryTalk.Put? {
        let i = CarryTalk.Item(name: CarryTalk.name(plan.level, path, from: from), bytes: s.dst - from, sum: try Self.sum(u, from: from, s.dst - from)); try await put([(i, u)], from: from, line)
        return try await line.ask(.file, [CarryTalk.File(path: path, item: i, was: from > 0 ? old : nil, from: from, modified: s.modified, sum: s.dstSum, bytes: s.dst)], [CarryTalk.Put].self).first
    }
}
