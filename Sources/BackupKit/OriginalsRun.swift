import Foundation
import HelperCore

/// What is noted here about the readable folders. The files themselves need none of it: they can be read without this app.
struct OriginalsLedger: Sendable {
    let db: Database, place: String, mac: String, level: HistoryLevel
    static func prepare(_ db: Database) async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS originals_file(place TEXT NOT NULL, mac TEXT NOT NULL, level TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL, record TEXT NOT NULL, PRIMARY KEY(place,mac,level,path))")
        try await db.run("CREATE TABLE IF NOT EXISTS originals_aside(place TEXT NOT NULL, mac TEXT NOT NULL, level TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL, bytes INTEGER NOT NULL, sum TEXT NOT NULL, modified REAL NOT NULL, at REAL NOT NULL, PRIMARY KEY(place,mac,level,name))")
    }
    private var here: [Database.Value] { [.text(place), .text(mac), .text(level.rawValue)] }
    func files() async throws -> [String: SavedOriginal] {
        let d = JSONDecoder(); return try await db.run("SELECT path,record FROM originals_file WHERE place=? AND mac=? AND level=?", here).reduce(into: [:]) { o, r in if let p = r["path"]?.string, let x = r["record"]?.string, let s = try? d.decode(SavedOriginal.self, from: Data(x.utf8)) { o[p] = s } }
    }
    struct Aside: Sendable { var path: String, name: String, bytes: Int64, sum: String, modified: Double, at: Double }
    func asides() async throws -> [Aside] {
        try await db.run("SELECT * FROM originals_aside WHERE place=? AND mac=? AND level=? ORDER BY at,rowid", here).compactMap { r in r["name"]?.string.map { Aside(path: r["path"]?.string ?? "", name: $0, bytes: r["bytes"]?.int ?? 0, sum: r["sum"]?.string ?? "", modified: r["modified"]?.double ?? 0, at: r["at"]?.double ?? 0) } }
    }
    func bytes() async throws -> Int64 {
        var n: Int64 = 0; for t in ["originals_file", "originals_aside"] { n += try await db.run("SELECT COALESCE(SUM(bytes),0) AS n FROM \(t) WHERE place=? AND mac=?", [.text(place), .text(mac)]).first?["n"]?.int ?? 0 }; return n       // both levels: it is one limit for the place
    }
    func save(_ rows: [(String, SavedOriginal)], asides: [Aside]) async throws {
        guard !rows.isEmpty || !asides.isEmpty else { return }; let e = JSONEncoder(), h = here, list = try rows.map { ($0.0, $0.1.dst, String(decoding: try e.encode($0.1), as: UTF8.self)) }
        try await db.transaction { d in for (p, n, r) in list { try d.run("INSERT OR REPLACE INTO originals_file VALUES(?,?,?,?,?,?)", h + [.text(p), .int(n), .text(r)]) }
            for a in asides { try d.run("INSERT OR REPLACE INTO originals_aside VALUES(?,?,?,?,?,?,?,?,?)", h + [.text(a.path), .text(a.name), .int(a.bytes), .text(a.sum), .real(a.modified), .real(a.at)]) } }
    }
    /// Files that are not there any more as they were written: they are off the list, and copied again.
    func lose(_ names: Set<String>) async throws {
        try await db.transaction { [here] d in for n in names { try d.run("DELETE FROM originals_file WHERE place=? AND mac=? AND level=? AND path=?", here + [.text(n)]); try d.run("DELETE FROM originals_aside WHERE place=? AND mac=? AND level=? AND name=?", here + [.text(n)]) } }
    }
    func forget(_ paths: [String]) async throws { let h = here; try await db.transaction { d in for p in paths { try d.run("DELETE FROM originals_file WHERE place=? AND mac=? AND level=? AND path=?", h + [.text(p)]) } } }
    func forget(aside n: String) async throws { try await db.run("DELETE FROM originals_aside WHERE place=? AND mac=? AND level=? AND name=?", here + [.text(n)]) }
}

/// One run of the readable folders. The tools' own files are only read.
struct OriginalsRun: Sendable {
    let ledger: OriginalsLedger, plan: HistoryPlan, config: Config, home: URL, base: URL, root: StorageRoot, writer: String, why: String, flag: CopyFlag
    let answers: @Sendable (StorageRoot, Double) async -> Bool, now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?, isBusy: @Sendable () -> Bool, tell: @Sendable (CopyProgress) -> Void
    /// The rest of a long first save follows at the next time. `pick`: only in measurements, a part of what is there.
    /// `over`: something else was chosen meanwhile.
    var over = CopyFlag(), isHot: @Sendable () -> Bool = { false }
    /// What was asked for and is not saved yet. With nothing that starts by itself, only that follows. Nil: everything.
    var only: Set<String>?
    private(set) var listed = Set<String>()
    private var isOver: Bool { flag.isSet || over.isSet }
    var slice: TimeInterval = 1200, readsAtLeast: Int64 = 1_000_000_000, pick: (@Sendable ([OriginalItem]) -> [OriginalItem])? = nil
    static let damaged = "originals.damaged", vanished = "originals.vanished"
    /// A saved file that is on the drive no more, with no original to save again. It is said for so long, or until it is back.
    struct Vanished: Codable, Sendable { var file: SavedOriginal, at: Double }
    static let told = 30.0 * 86400
    static let large: Int64 = 1_000_000_000, daily: TimeInterval = 20 * 3600, lanes = 3
    struct Result: Sendable { var status: OriginalsStatus, problems: [CopyProblem] = [], sent: Int64 = 0, saved = 0, left: [String] = [] }
    struct Aside { var name: String, next: OriginalsLedger.Aside? = nil }
    enum Outcome { case saved(SavedOriginal, aside: Aside?, was: SavedOriginal?), same(SavedOriginal), left(SavedOriginal), later(String), failed, stop(String) }
    private final class End: @unchecked Sendable { let lock = NSLock(); var c: CheckedContinuation<[(Int, Outcome)], Never>?
        func set(_ k: CheckedContinuation<[(Int, Outcome)], Never>) { lock.lock(); c = k; lock.unlock() }
        func say(_ o: [(Int, Outcome)]) { lock.lock(); let k = c; c = nil; lock.unlock(); k?.resume(returning: o) } }
    private final class Board: @unchecked Sendable { let lock = NSLock(); var next = 0, out: [(Int, Outcome)] = [], stop: String?
        func take(_ n: Int) -> Int? { lock.withLock { guard stop == nil, next < n else { return nil }; next += 1; return next - 1 } }
        func all() -> [(Int, Outcome)] { lock.withLock { out.sorted { $0.0 < $1.0 } } }
        func put(_ i: Int, _ o: Outcome) { lock.withLock { out.append((i, o)); if case .stop(let w) = o { stop = stop ?? w } } } }

    /// Chats that Claude Code may soon delete, then the other chats from the newest, then the rest. Databases last: each takes a while.
    static func isSoon(_ x: OriginalItem, _ now: Date) -> Bool { x.form != .database && x.tool.hasPrefix("claude") && now.timeIntervalSince(x.stamp.modified) > HistoryPlan.soon }
    static func ordered(_ i: [OriginalItem], _ now: Date) -> [OriginalItem] {
        func turn(_ x: OriginalItem) -> (Int, Double) { let t = x.stamp.modified.timeIntervalSince1970, isSoon = isSoon(x, now)
            return (x.form == .database ? 9 : (isSoon ? 0 : 2) + (x.form == .lines || x.path.hasSuffix(".jsonl.zst") ? 0 : 1), isSoon ? t : -t) }
        return i.map { (turn($0), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func go() async throws -> Result {
        try await KeptLedger.prepare(ledger.db); tell(CopyProgress(step: "Finding chats…", startedAt: now()))
        let scan = OriginalsScan(home: home, claude: config.extraClaudeConfigDirs, plan: plan); var known = try await ledger.files(), r = Result(status: OriginalsStatus(level: plan.level)); r.status.tools = scan.tools
        let items = pick?(scan.items) ?? scan.items, began = now()
        let notes = try await KeptLedger(db: ledger.db).notes(ledger.place, "tree")
        let packedRule = MaskedZstd.tool == nil ? 3 : 4          // raised when files that were left out before can be saved. Each of them is then tried again, once
        func isOld(_ why: String?, _ k: SavedOriginal) -> Bool { plan.level == .core && ["opaque", "too_big"].contains(why) && k.packedRule != packedRule }
        func isDone(_ i: OriginalItem) -> Bool {
            guard let k = known[i.path] else { return notes[plan.level.rawValue + "/" + i.path]?.mark == i.mark }
            if plan.level == .core, i.path.hasSuffix(".zst"), k.packedRule == nil { return false }; if isOld(k.left, k) { return false }
            if k.refused == i.mark { return !isOld(k.refusedWhy, k) }
            return k.mark == i.mark || i.form == .database && k.left == nil && began.timeIntervalSince1970 - k.at < Self.daily
        }
        var todo: [OriginalItem] = [], later: [String: Int] = [:], fails = 0, at = 0, looked = Date.distantPast, changed = false
        func stop(_ w: String) { r.status.waitingFor = r.status.waitingFor ?? w }
        if !items.isEmpty || !known.isEmpty {
            guard await answers(root, 5) else { stop("away"); return try await finish(r, scan, items, known) }
            let floor = Int64((root.driveID.flatMap { config.driveLabels[$0]?.keepFreeGB } ?? config.defaultKeepFreeGB) * 1e9), folder: OriginalsFolderOnDrive
            do { folder = try OriginalsFolderOnDrive(URL(fileURLWithPath: root.path), level: plan.level, mac: ledger.mac, writer: writer) }
            catch ArchiveError.taken { stop("taken"); return try await finish(r, scan, items, known) } catch { stop("away"); return try await finish(r, scan, items, known) }
            // Once a day, and whenever it was asked for, what is noted here is looked for on the drive. What is gone from there is not saved.
            // The list on the drive is older than what is noted here: it could not be written, or the run was cut off before it was. Then it is due, whether or not anything changes now.
            let stale = "originals.stale.\(root.id).\(plan.level.rawValue).\(ledger.mac)", wasStale = try await ledger.db.get(stale) == "1"; changed = wasStale; var isMarked = wasStale
            let seen = "originals.looked.\(root.id).\(plan.level.rawValue).\(ledger.mac)", last = try await ledger.db.get(seen).flatMap(Double.init) ?? 0
            let earlier = try await ledger.asides(); var worker = self; worker.listed = Set(earlier.map(\.name)).union(known.keys)
            if why == "asked" || folder.isGone(OriginalsFolderOnDrive.list) || abs(began.timeIntervalSince1970 - last) >= Self.daily {
                var gone: [String] = [], hurt: [String] = [], sides: [String] = [], isWhole = true
                let paths = known.filter { $0.value.left == nil }.map(\.key), long = folder.lengths(paths, lanes: root.kind == .network ? 8 : 1) { isOver }; isWhole = !isOver
                for (p, n) in zip(paths, long) { if n == -1 { gone.append(p) } else if let n, n < known[p]!.dst { hurt.append(p) } }
                var found: [OriginalsLedger.Aside] = []
                if isWhole {
                    for a in earlier where folder.isGone(a.name) { sides.append(a.name) }
                    do { for p in gone { let was = known[p]!; if let name = try folder.before(p, was, excluding: worker.listed) {
                        found.append(.init(path: p, name: name, bytes: was.dst, sum: was.dstSum, modified: was.modified, at: now().timeIntervalSince1970)); worker.listed.insert(name)
                    } } } catch { stop("away"); return try await finish(r, scan, items, known) }
                }
                guard folder.isStill(), await answers(root, 5) else { stop("away"); return try await finish(r, scan, items, known) }
                if isWhole { if !gone.isEmpty || !sides.isEmpty, !isMarked { try await ledger.db.set(stale, "1"); isMarked = true }
                    let t = began.timeIntervalSince1970, key = "\(Self.vanished).\(root.id).\(plan.level.rawValue).\(ledger.mac)", text = try await ledger.db.get(key) ?? "", there = Set(items.map(\.path)); var lost = (try? JSONDecoder().decode([String: Vanished].self, from: Data(text.utf8))) ?? [:], back: [String] = []
                    for (p, v) in lost { if known[p] != nil || there.contains(p) || abs(t - v.at) > Self.told { lost[p] = nil } else if let i = folder.info(p), i.st_size >= v.file.dst { known[p] = v.file; known[p]!.mark = ""; lost[p] = nil; back.append(p) } }          // read whole below, before it counts again
                    for p in gone where !there.contains(p) { lost[p] = Vanished(file: known[p]!, at: t) }
                    // Noted before they are forgotten: a run that is cut off here says it twice, never not at all.
                    if !lost.isEmpty || !text.isEmpty { try await ledger.db.set(key, lost.isEmpty ? "" : String(decoding: try JSONEncoder().encode(lost), as: UTF8.self)) }; try await ledger.db.set(Self.vanished, lost.isEmpty ? "" : "\(lost.count)")
                    try await ledger.save(back.map { ($0, known[$0]!) }, asides: found); changed = changed || !back.isEmpty || !found.isEmpty
                    try await ledger.forget(gone); for n in sides { try await ledger.forget(aside: n) }; for p in gone { known[p] = nil }; for p in hurt { known[p]!.mark = ""; known[p]!.at = 0 }
                    try await ledger.save(hurt.map { ($0, known[$0]!) }, asides: [])          // a run that ends early has not forgotten it
                    changed = changed || !gone.isEmpty || !sides.isEmpty; try await ledger.db.set(seen, "\(began.timeIntervalSince1970)")
                    // The length says nothing about what is in it. So some are read whole again each time, and all of them within a month.
                    let r2 = await readAgain(known, folder, began); guard folder.isStill(), await answers(root, 5) else { stop("away"); return try await finish(r, scan, items, known) }
                    let bad = r2.bad.filter { known[$0]?.mark.isEmpty == false }, has = Set(items.map(\.path)); for p in r2.fine { known[p]!.looked = began.timeIntervalSince1970; if known[p]!.mark.isEmpty { known[p]!.mark = "found whole" } }; for p in bad { known[p]!.mark = ""; known[p]!.at = 0 }
                    try await ledger.save((r2.fine + bad).map { ($0, known[$0]!) }, asides: [])
                    if bad.contains(where: has.contains) { r.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")) } }
            }
            todo = Self.ordered(items.filter { !isDone($0) && only?.contains($0.path) != false }, began); var used = try await ledger.bytes(); let shares = folder.canClone && folder.isOnDisk(of: home)
            while at < todo.count {
                if isOver { stop("stopped"); break }; if why != "asked", now().timeIntervalSince(began) > slice { stop("slice"); break }
                // A drive that does not answer in time is left alone. What is finished stays, and the rest follows.
                if Date().timeIntervalSince(looked) > 5 { guard await answers(root, 5) else { stop("away"); break }; looked = Date() }
                let hurries = why == "asked" || Self.isSoon(todo[at], began), isHeld = why != "asked" && isHot(); if isHeld, !hurries { stop("heat"); break }
                tell(CopyProgress(step: "Checking", done: items.count - todo.count + at, of: items.count, startedAt: began))
                var end = at, weight: Int64 = 0; while end < todo.count, end - at < 96, weight < 256_000_000, !isHeld || Self.isSoon(todo[end], began) { weight += todo[end].size; end += 1 }
                guard let f = free(folder.url) else { stop("away"); break }
                // With little room, or near the limit that was chosen, a smaller group still goes. On a full drive one large file waits, and what is smaller goes past it.
                func fits(_ part: ArraySlice<OriginalItem>) -> String? {
                    let old = part.map { known[$0.path] }, need = zip(part, old).reduce(Int64(0)) { n, x in let k = x.1?.src ?? 0; return n + (x.0.form == .database || x.0.size < k || plan.level == .core && x.0.form != .lines ? x.0.size : x.0.size - k) }
                    if let most = plan.maxBytes, need > most - used { return "limit" }
                    // A clone takes no room, so it is made however little is free. The last gigabyte stays for the Mac itself.
                    let cost = plan.level == .all && shares ? part.filter { $0.form == .database }.reduce(Int64(0)) { $0 + $1.size } : need; return (cost > 0 ? f - cost < floor : f < 1_000_000_000) ? "full" : nil
                }
                var no = fits(todo[at..<end]); while no != nil, end - at > 1 { end = at + (end - at) / 2; no = fits(todo[at..<end]) }
                if no == "full" { stop("full"); repeat { at += 1 } while at < todo.count && !isOver && fits(todo[at..<at + 1]) == "full"; continue }; if let no { stop(no); break }
                let part = Array(todo[at..<end]), old = part.map { known[$0.path] }
                let out = await worker.work(part, old, folder, hurries); var rows: [(String, SavedOriginal)] = [], asides: [OriginalsLedger.Aside] = [], halt: String?
                for (i, o) in out { let p = part[i].path; switch o {
                    case .saved(let s, let aside, let was): rows.append((p, s)); r.saved += 1; used += s.dst - (aside == nil ? was?.dst ?? 0 : 0); changed = true
                        if let aside { let bytes = aside.next == nil ? folder.info(aside.name)?.st_size : was?.dst
                            worker.listed.insert(aside.name); asides.append(.init(path: p, name: aside.name, bytes: bytes ?? was?.dst ?? 0, sum: was?.dstSum ?? "", modified: was?.modified ?? 0, at: aside.next?.at ?? now().timeIntervalSince1970))
                            if let a = aside.next { worker.listed.insert(a.name); asides.append(a); used += a.bytes } }
                    case .same(var s): s.refused = nil; s.refusedWhy = nil; rows.append((p, s))
                    // One that was saved before stands on the drive as it was. It stays on the list, and what cannot be saved now is noted beside it.
                    case .left(let s): if var k = known[p], k.left == nil { k.refused = s.mark; k.refusedWhy = s.left; rows.append((p, k)) } else { rows.append((p, s)) }
                    case .later(let w): later[w, default: 0] += 1
                    case .failed: fails += 1
                    case .stop(let w): halt = halt ?? w } }
                if changed, !isMarked { try await ledger.db.set(stale, "1"); isMarked = true }
                if plan.level == .core {
                    for j in rows.indices where rows[j].0.hasSuffix(".zst") || rows[j].1.left != nil || rows[j].1.refusedWhy != nil { rows[j].1.packedRule = packedRule }
                }
                try await ledger.save(rows, asides: asides); for (p, s) in rows { known[p] = s; worker.listed.insert(p) }
                // Of a very large database only the state before the newest one is kept beside it: each takes as much room again.
                let stores = Set(part.filter { $0.form == .database }.map(\.path)); for a in asides where a.bytes >= Self.large && stores.contains(a.path) { for x in try await ledger.asides().filter({ $0.path == a.path }).dropLast() where folder.removeAside(x.name, size: x.bytes, sum: x.sum) { try await ledger.forget(aside: x.name); used -= x.bytes } }
                if let halt { stop(halt); break }; if fails >= 3 { r.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")); stop("failed"); break }
                at = end
            }
            if fails > 0, r.problems.isEmpty { r.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")) }
            // Shorter on the drive than it was written, and no original to save again. `status` says so until it is whole or cleared. It is no reason to try again sooner.
            let here = Set(items.map(\.path)), lost = known.filter { $0.value.left == nil && $0.value.mark.isEmpty && !here.contains($0.key) }.count
            try await ledger.db.set(Self.damaged, lost == 0 ? "" : "\(lost)")
            r.sent = folder.sent
            if changed || folder.info(OriginalsFolderOnDrive.list) == nil, r.status.waitingFor != "away" { do { try folder.write(list: try await Self.list(known, ledger)); if isMarked { try await ledger.db.set(stale, "") } } catch ArchiveError.full { stop("full") } catch { stop("away") } }
        }
        if r.status.waitingFor == nil, let w = later.keys.sorted().first { r.status.waitingFor = w }
        return try await finish(r, scan, items, known)
    }
    private func finish(_ r: Result, _ scan: OriginalsScan, _ all: [OriginalItem], _ known: [String: SavedOriginal]) async throws -> Result {
        let refused = all.filter { known[$0.path]?.refused == $0.mark }, items = all.filter { known[$0.path]?.refused != $0.mark }
        var r = r; let notes = try await KeptLedger(db: ledger.db).notes(ledger.place, "tree"), at = Dictionary(uniqueKeysWithValues: r.status.tools.enumerated().map { ($1.id, $0) })
        for i in items { guard let n = at[i.tool] else { continue }; if let k = known[i.path], k.mark == i.mark || i.form == .database && now().timeIntervalSince1970 - k.at < Self.daily { if let l = k.left { r.status.tools[n].left[l, default: 0] += 1 } else { r.status.tools[n].saved += 1 } } else if known[i.path] == nil, notes[plan.level.rawValue + "/" + i.path]?.mark == i.mark { r.status.tools[n].left["cleared", default: 0] += 1 } else { r.status.tools[n].waiting += 1; r.left.append(i.path) } }
        r.status.bytes = try await ledger.bytes(); r.status.versions = try await ledger.asides().count; if r.status.waitingFor == nil, r.problems.isEmpty { r.status.lastChecked = now() }
        for i in refused { if let n = at[i.tool] { r.status.tools[n].left[known[i.path]?.refusedWhy ?? "opaque", default: 0] += 1 } }
        try await ledger.db.set("originals.state", String(decoding: try JSONEncoder().encode(r.status), as: UTF8.self)); return r
    }
    static func list(_ known: [String: SavedOriginal], _ ledger: OriginalsLedger) async throws -> Data {
        struct Line: Encodable { var path: String, size: Int64, modified: String, sha256: String }; let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; var d = Data()
        func day(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(.iso8601) }
        var all = known.filter { $0.value.left == nil }.map { Line(path: $0.key, size: $0.value.dst, modified: day($0.value.modified), sha256: $0.value.dstSum) }
        all += try await ledger.asides().map { Line(path: $0.name, size: $0.bytes, modified: day($0.modified), sha256: $0.sum) }
        for l in all.sorted(by: { $0.path < $1.path }) { d += try e.encode(l); d.append(10) }; return d
    }

    // MARK: One slice, on a few threads of low priority
    private static let quiet = DispatchQueue(label: "originals", qos: .background), sooner = DispatchQueue(label: "originals.asked", qos: .utility)
    private func work(_ part: [OriginalItem], _ old: [SavedOriginal?], _ folder: OriginalsFolderOnDrive, _ hurries: Bool) async -> [(Int, Outcome)] {
        await each(part.count, folder, lanes: Pace.lanes(root.kind, isBusy: isBusy(), isHot: isHot(), usual: min(Self.lanes, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))), hurries: hurries) { one(part[$0], old[$0], folder) }
    }
    static let month = 30.0
    /// Whoever asks wants to know now, so what was read earlier that day has its turn too, after the rest and for half a minute at most.
    static let justRead: TimeInterval = 600, askedFor: TimeInterval = 30
    /// Those that were not read for longest. What did not match the last time comes first, because it can be whole again, and takes nothing from the others' share.
    private func readAgain(_ known: [String: SavedOriginal], _ folder: OriginalsFolderOnDrive, _ began: Date) async -> (fine: [String], bad: [String]) {
        let all = known.filter { $0.value.left == nil }, due = began.timeIntervalSince1970 - Self.daily, old = why == "asked" ? began.timeIntervalSince1970 - Self.justRead : due; var share = max(readsAtLeast, Int64(Double(all.reduce(Int64(0)) { $0 + $1.value.dst }) / Self.month)), todo = all.filter { $0.value.mark.isEmpty }.map { ($0.key, $0.value) }
        for x in all.filter({ !$0.value.mark.isEmpty && $0.value.lastRead <= old }).sorted(by: { ($0.value.lastRead, $0.key) < ($1.value.lastRead, $1.key) }) { guard share > 0 else { break }; share -= x.value.dst; todo.append((x.key, x.value)) }
        guard !todo.isEmpty else { return ([], []) }; let list = todo, again = todo.firstIndex { !$0.1.mark.isEmpty && $0.1.lastRead > due } ?? todo.count; tell(CopyProgress(step: "Checking", startedAt: began))
        let from = Date()
        // On a busy Mac this takes two minutes at most, because what is not saved yet matters more. The rest has its turn on another day.
        let ends: @Sendable () -> Bool = { isOver || why != "asked" && (isHot() || isBusy() && Date().timeIntervalSince(from) > 120) }
        let out = await each(list.count, folder, lanes: 1, hurries: why == "asked") { n in let (p, k) = list[n]; if ends() || n >= again && Date().timeIntervalSince(from) > Self.askedFor { return .stop("stopped") }; Pace.rest(isBusy)
            do { guard let ok = try folder.matches(p, k, stops: ends) else { return .stop("stopped") }; return ok ? .same(k) : .failed }
            catch { return !folder.isStill() ? .stop("away") : began.timeIntervalSince1970 - k.lastRead > 2 * Self.month * 86400 ? .failed : .later(p) } }          // not opened for two months: that is said
        var r: (fine: [String], bad: [String]) = ([], []); for (n, o) in out { switch o { case .same: r.fine.append(list[n].0); case .failed: r.bad.append(list[n].0); default: break } }; return r
    }
    private func each(_ count: Int, _ folder: OriginalsFolderOnDrive, lanes: Int, hurries: Bool, _ job: @escaping @Sendable (Int) -> Outcome) async -> [(Int, Outcome)] {
        let b = Board(), end = End()
        // A network drive can hold a question for minutes. Then this run is over, and what still hangs ends by itself when the drive answers or lets go.
        let watch = Task { [root, answers] in var last: (Int, Int64) = (-1, -1), still = 0
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(5)); let now = (b.lock.withLock { b.out.count }, folder.moved); still = now == last ? still + 1 : 0; last = now
                if still >= 6, !Task.isCancelled, await !answers(root, 5) { folder.leave(); b.lock.withLock { b.stop = b.stop ?? "away" }; end.say(b.all() + [(0, .stop("away"))]) } } }
        defer { watch.cancel() }
        let out = await withCheckedContinuation { c in end.set(c); (hurries ? Self.sooner : Self.quiet).async {
            DispatchQueue.concurrentPerform(iterations: lanes) { _ in while let i = b.take(count) { autoreleasepool { b.put(i, job(i)) } } }
            end.say(b.all()) } }
        return out
    }
    func one(_ i: OriginalItem, _ old: SavedOriginal?, _ folder: OriginalsFolderOnDrive) -> Outcome {
        do { if isOver { return .stop("stopped") }; Pace.rest(isBusy); guard folder.isStill() else { return .stop("away") }
            if i.form == .database, OriginalsDatabase.isDatabase(i.url) { return try database(i, old, folder) }
            if plan.level == .core, i.form != .lines { return try document(i, old, folder) }; return try file(i, old, folder)
        } catch CopyStop.stopped { return .stop("stopped") } catch ArchiveError.changed { return .later("changing") } catch ArchiveError.full { return .stop("full") } catch ArchiveError.scratchFull { return .later("this_mac_full") }
        catch ZstdReader.Fault.timeout { return .later("unreadable") }
        catch ArchiveError.stuckDecoder { return .later("unreadable") }
        catch ArchiveError.unreadable { return .later(absent(i.url) ? "changing" : "unreadable") } catch ArchiveError.sensitiveSetup { return .left(left(i, "private")) } catch ArchiveError.missingDecoder { return .left(left(i, "opaque")) } catch ArchiveError.tooLong { return .left(left(i, "too_big")) }
        catch { return (try? CopyDrive.identify(root)) != nil && folder.isStill() ? .failed : .stop("away") }          // nothing matches on a drive that was pulled out
    }
    private func left(_ i: OriginalItem, _ why: String) -> SavedOriginal { SavedOriginal(mark: i.mark, src: 0, srcSum: "", dst: 0, dstSum: "", state: Data(), at: now().timeIntervalSince1970, modified: i.stamp.modified.timeIntervalSince1970, tail: "", left: why) }

    private func placed(_ path: String, _ s: SavedOriginal, _ aside: String?, _ was: SavedOriginal?, _ folder: OriginalsFolderOnDrive) throws -> Outcome {
        if let was, was.left == nil {
            if let aside, try !folder.isUntouched(aside, was), let found = try folder.before(path, was, excluding: listed.union([aside])) {
                let x = try folder.sum(aside); guard let i = folder.info(aside), i.st_size == x.size else { throw ArchiveError.changed }
                let modified = Double(i.st_mtimespec.tv_sec) + Double(i.st_mtimespec.tv_nsec) / 1e9
                let next = OriginalsLedger.Aside(path: path, name: aside, bytes: x.size, sum: x.text, modified: modified, at: now().timeIntervalSince1970)
                return .saved(s, aside: Aside(name: found, next: next), was: was)
            }
            if aside == nil, was.dstSum != s.dstSum { return .saved(s, aside: try folder.before(path, was, excluding: listed).map { Aside(name: $0) }, was: was) }
        }
        return .saved(s, aside: aside.map { Aside(name: $0) }, was: was)
    }

    /// A file as it is, or with its logins masked line by line. One that only grew gets only what is new.
    private func file(_ i: OriginalItem, _ old: SavedOriginal?, _ folder: OriginalsFolderOnDrive) throws -> Outcome {
        let isExact = plan.level == .all; if isExact, i.kind == .fileHistory { guard let d = try? readFile(i.url) else { return .left(left(i, "opaque")) }; if let s = String(data: d, encoding: .utf8), Redact.holdsSettings(s) { return .left(left(i, "private")) } }
        let h = try openReader(i.url), fd = h.fileDescriptor; defer { try? h.close() }; var info = stat(); guard fstat(fd, &info) == 0 else { throw ArchiveError.unreadable }; let size = info.st_size
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9, isSettled = now().timeIntervalSince1970 - modified > 600
        var src = RunningHash(), done: Int64 = 0, isWhole = true, isOpen = false
        let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16); defer { room.deallocate() }
        func each(to end: Int64, _ use: (UnsafeRawBufferPointer) throws -> Void) throws { var at = done; while at < end { if isOver { throw CopyStop.stopped }; Pace.rest(isBusy)
            let k = pread(fd, room.baseAddress!, min(room.count, Int(end - at)), off_t(at)); if k < 0, errno == EINTR { continue }; guard k > 0 else { throw k == 0 ? ArchiveError.changed : .unreadable }; at += Int64(k); try use(UnsafeRawBufferPointer(rebasing: room[..<k])) } }
        func rest(_ put: (UnsafeRawBufferPointer) throws -> Void) throws {
            if isExact { try each(to: size) { src.add($0); try put($0) }; done = size; return }
            var line = Data(), used = done
            func give(_ d: Data, _ end: Int) throws { src.add(d); used += Int64(d.count); var m = MaskedLine.mask(end == 1 ? d.dropLast() : d); if end == 1 { m.append(10) }; try m.withUnsafeBytes { try put($0) } }
            try each(to: size) { p in var from = 0
                while let q = memchr(p.baseAddress! + from, 10, p.count - from) { let e = q - UnsafeMutableRawPointer(mutating: p.baseAddress!) + 1; guard e - from <= MaskedZstd.lineLimit - line.count else { throw ArchiveError.tooLong }; line.append(contentsOf: p[from..<e]); try autoreleasepool { try give(line, 1) }; line = Data(); from = e }
                guard p.count - from <= MaskedZstd.lineLimit - line.count else { throw ArchiveError.tooLong }; line.append(contentsOf: p[from...]) }
            // A line without its end is still being written, or it is the last one there will ever be.
            if !line.isEmpty { if isSettled { try give(line, 0); isWhole = false } else { isOpen = true } }; done = used
        }
        func note(_ x: (size: Int64, sum: String, state: Data, tail: String)) throws -> SavedOriginal {
            var a = stat(), b = stat(); guard fstat(fd, &a) == 0, lstat(i.url.path, &b) == 0, a.st_ino == b.st_ino, a.st_size > size || a.st_size == size && a.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw ArchiveError.changed }
            return SavedOriginal(mark: i.mark + (isOpen ? " open" : ""), src: done, srcSum: src.text, dst: x.size, dstSum: x.sum, state: x.state, at: now().timeIntervalSince1970, modified: modified, tail: x.tail, isWhole: isWhole)
        }
        var old = old, found: Aside?; let was = old; if old?.mark.isEmpty == true { old = nil }          // damaged on the drive: written anew, whatever was noted
        // Longer than was noted: a run that ended before it could write it down, or half a line of one. What the original says is right goes on. Anything else is kept beside a good one.
        if let k = old, k.left == nil, let more = folder.longer(i.path, k), more > 0 { let x = try folder.sum(i.path); old = nil
            if isExact, x.size <= size { var h = RunningHash(); try each(to: x.size) { h.add($0) }; if h.text == x.text {
                guard let grew = try folder.matches(i.path, k, stops: { isOver }) else { throw CopyStop.stopped }
                if !grew { found = try folder.before(i.path, k, excluding: listed).map { Aside(name: $0) } }
                old = k; old!.src = x.size; old!.srcSum = x.text; old!.dst = x.size; old!.dstSum = x.text; old!.state = x.state; old!.tail = try folder.tail(i.path, x.size) } } }
        if let old, old.left == nil, size >= old.src, isExact || old.isWhole || size == old.src, folder.longer(i.path, old) == 0 {
            try each(to: old.src) { src.add($0) }
            if src.text == old.srcSum { done = old.src
                if size == old.src { var s = old; s.mark = i.mark; return found == nil ? .same(s) : .saved(s, aside: found, was: was) }
                do { var x: (size: Int64, sum: String, state: Data, tail: String) = (0, "", Data(), ""), s: SavedOriginal?
                    let more: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void = { put in try rest(put); s = try note((0, "", Data(), "")) }         // the original is looked at once more before the new bytes stay
                    if isExact, let y = try folder.regrow(i.path, old, modified: modified, clone: fd, more) { x = y } else { x = try folder.extend(i.path, old, modified: modified, more) }
                    guard var s else { throw ArchiveError.changed }; s.dst = x.size; s.dstSum = x.sum; s.state = x.state; s.tail = x.tail; s.looked = old.lastRead; return found == nil && s.dst == was?.dst ? .same(s) : .saved(s, aside: found, was: was)
                } catch ArchiveError.exists {} }       // the copy on the drive is not what was written: it stays, beside a good one
            src = RunningHash(); done = 0; isWhole = true; isOpen = false
        }
        var s: SavedOriginal?; let x = try folder.place(i.path, modified: modified, stamp: now(), clone: isExact ? fd : nil) { put in try rest(put); s = try note((0, "", Data(), "")) }
        guard var s else { throw ArchiveError.changed }; s.dst = x.size; s.dstSum = x.sum; s.state = x.state; s.tail = x.tail; return try placed(i.path, s, x.aside, was, folder)
    }
    /// At the level core: a whole text with its logins masked. Compressed chats are opened, masked and packed again, under the same name.
    private func document(_ i: OriginalItem, _ old: SavedOriginal?, _ folder: OriginalsFolderOnDrive) throws -> Outcome {
        if i.path.hasSuffix(".zst") {
            return try scratch { t in
                let checked = try MaskedZstd.write(i.url, to: t) { if isOver { throw CopyStop.stopped } }
                guard try Stamp(i.url) == i.stamp else { throw ArchiveError.changed }
                return try whole(i, checked, old, folder)
            }
        }
        guard i.stamp.size <= 64 << 20 else { throw ArchiveError.tooLong }; let d = try readFile(i.url); guard let s = String(data: d, encoding: .utf8) else { throw ArchiveError.missingDecoder }; let m = Redact.couldBe(d) ? Data(Redact.text(s).utf8) : d
        guard try Stamp(i.url) == i.stamp else { throw ArchiveError.changed }
        return try finished(i, digest(d), Int64(d.count), old, folder) { put in try m.withUnsafeBytes { try put($0) } } sum: { digest(m) }
    }
    private func database(_ i: OriginalItem, _ old: SavedOriginal?, _ folder: OriginalsFolderOnDrive) throws -> Outcome {
        // The passing copy lies on this Mac. A small one may, even where little is free, because it is gone again at once.
        let need = i.size * 2; guard let f = free(base), f - need >= Int64(config.defaultKeepFreeGB * 1e9) || need < f / 20 else { throw ArchiveError.scratchFull }
        return try scratch { t in try OriginalsDatabase.copy(i.url, to: t, mask: plan.level == .core) { if isOver { throw CopyStop.stopped } }; return try whole(i, openReader(t), old, folder) }
    }
    private func scratch<T>(_ f: (URL) throws -> T) throws -> T { try OriginalsScratch.use(base, f) }
    private func whole(_ i: OriginalItem, _ h: FileHandle, _ old: SavedOriginal?, _ folder: OriginalsFolderOnDrive) throws -> Outcome {
        defer { try? h.close() }
        func read(_ use: (UnsafeRawBufferPointer) throws -> Void) throws { try h.seek(toOffset: 0); while let d = try autoreleasepool(invoking: { try h.read(upToCount: 1 << 20) }), !d.isEmpty { if isOver { throw CopyStop.stopped }; try d.withUnsafeBytes { try use($0) } } }
        return try finished(i, "", i.stamp.size, old, folder, read) { var h = RunningHash(); try read { h.add($0) }; return h.text }
    }
    private func finished(_ i: OriginalItem, _ srcSum: String, _ src: Int64, _ old: SavedOriginal?, _ folder: OriginalsFolderOnDrive, _ write: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void, sum: () throws -> String) throws -> Outcome {
        let t = i.stamp.modified.timeIntervalSince1970; if var old, old.left == nil, !old.mark.isEmpty, folder.info(i.path)?.st_size == old.dst, try sum() == old.dstSum { old.mark = i.mark; old.looked = old.lastRead; old.at = now().timeIntervalSince1970; return .same(old) }
        let x = try folder.place(i.path, modified: t, stamp: now(), write)
        return try placed(i.path, SavedOriginal(mark: i.mark, src: src, srcSum: srcSum, dst: x.size, dstSum: x.sum, state: x.state, at: now().timeIntervalSince1970, modified: t, tail: x.tail), x.aside, old, folder)
    }
}
extension Redact { static func couldBe(_ d: Data) -> Bool { d.withUnsafeBytes { $0.withMemoryRebound(to: UInt8.self) { couldChange($0) } } } }

/// The place for a copy of a database, which holds its sign-ins until they are taken out of it.
enum OriginalsScratch {
    private static let lock = NSLock(), ends = ["", "-journal", "-wal", "-shm"]; nonisolated(unsafe) private static var inUse = Set<String>()
    private static func folder(_ base: URL) -> URL { base.appending(path: "originals-temp") }
    static func use<T>(_ base: URL, _ f: (URL) throws -> T) throws -> T {
        let d = folder(base), n = UUID().uuidString; try directory(d, create: true); lock.withLock { _ = inUse.insert(n) }
        defer { for e in ends { unlink(d.path + "/" + n + e) }; lock.withLock { _ = inUse.remove(n) } }; return try f(d.appending(path: n))
    }
    /// What a crash or a power cut left there goes. Nobody but the helper that keeps `base` works in it.
    static func tidy(_ base: URL) {
        let d = folder(base); var i = stat(); guard lstat(d.path, &i) == 0, i.st_mode & S_IFMT == S_IFDIR else { return }
        for n in (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [] { let id = String(n.prefix(36))
            if UUID(uuidString: id)?.uuidString == id, ends.contains(String(n.dropFirst(36))), !lock.withLock({ inUse.contains(id) }) { unlink(d.path + "/" + n) } }
    }
}

/// Only the private scratch file inspected or written here can be published.
enum MaskedZstd {
    /// A few pictures sent at once make one line of ten million letters and more. Longer than this no line is held in memory.
    static let lineLimit = 64 << 20
    static var tool: String? { ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: FileManager.default.isExecutableFile) }
    @discardableResult static func write(_ from: URL, to: URL, using tool: String? = MaskedZstd.tool, stops: () throws -> Void) throws -> FileHandle {
        let input = try openReader(from)
        defer { try? input.close() }
        let fd = Darwin.open(to.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArchiveError.scratchFull }
        let target = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let encoder = Process(), ended = DispatchSemaphore(value: 0)
        var writer: FileHandle?
        if let tool {
            guard let pipe = Pipe.whole() else { throw POSIXError(.EMFILE) }
            encoder.executableURL = URL(fileURLWithPath: tool); encoder.arguments = ["-qc"]; encoder.environment = [:]
            encoder.standardError = FileHandle.nullDevice; encoder.qualityOfService = .utility
            encoder.terminationHandler = { _ in ended.signal() }
            encoder.standardInput = pipe; encoder.standardOutput = target
            try encoder.run()
            writer = pipe.fileHandleForWriting
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        } else {
            // Inspect the exact bytes to be copied, never a second open of the source.
            var room = 1100 << 20
            while let d = try autoreleasepool(invoking: { try input.read(upToCount: 128 << 10) }), !d.isEmpty {
                try stops()
                guard d.count <= room else { throw ArchiveError.missingDecoder }
                room -= d.count
                do { try target.write(contentsOf: d) } catch { throw ArchiveError.scratchFull }
            }
            try target.seek(toOffset: 0)
        }
        let reader = ZstdReader(writer == nil ? target : input)
        var line = Data()
        func append(_ chunk: Data) throws {
            guard chunk.count <= lineLimit - line.count else { throw ArchiveError.tooLong }
            line.append(chunk)
        }
        func give(_ d: Data, _ end: Bool) throws {
            var m = MaskedLine.mask(end ? d.dropLast() : d)
            if end { m.append(10) }
            if writer == nil, m != d { throw ArchiveError.missingDecoder }
            try writer?.write(contentsOf: m)
        }
        do {
            while let d = try reader.read(upToCount: 128 << 10) {
                try stops(); var from = d.startIndex
                while let e = d[from...].firstIndex(of: 10) { try append(d[from...e]); try autoreleasepool { try give(line, true) }; line = Data(); from = e + 1 }
                try append(d[from...])
            }
            if writer == nil, reader.skipped { throw ArchiveError.missingDecoder }
            if !line.isEmpty { try give(line, false) }
            if let writer {
                try writer.close()
                guard ended.wait(timeout: .now() + 60) == .success else { throw ArchiveError.stuckDecoder }
                guard encoder.terminationStatus == 0 else { throw ArchiveError.scratchFull }
            }
        } catch {
            if encoder.isRunning { encoder.terminate() }
            try? writer?.close()
            if let fault = error as? ZstdReader.Fault, fault != .timeout { throw ArchiveError.missingDecoder }
            throw error
        }
        return target
    }
}
