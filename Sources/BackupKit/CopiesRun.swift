import Foundation
import HelperCore

/// What is remembered between runs, beside the list of copies.
struct CopyState: Codable, Sendable {
    var names: [String: String]? = [:]      // by place: the folder this Mac writes to
    var active: String?                     // where the copies are now. Differs from the chosen place while they are being moved
    var move: String?, moveDone = 0, moveOf = 0, found: [String: Int] = [:], foundAt: Date?
    var pass: String?, calm: String?        // folder, drive and choices of the pass that runs, and of the last one that saw everything
    var told: Told?                         // what the first removal will take, said at least a day before
    struct Told: Codable, Equatable { var choice: Date, at: Date, count: Int, bytes: Int64 }
    var short: Int?                         // chats that got shorter, or whose folder cannot be seen
    var uncopied = 0, waitingBy: [String: Int] = [:], gone = 0, shrank = 0, skipped: [String: Int] = [:], changing = 0
    var problems: [CopyProblem] = [], wait: HistoryWait?, lastStarted: Date?, lastChecked: Date?, failed = false, free: Int64?, connected: Bool?
    /// What a move to another folder can wait for. The old folder is the one in use until then, so everything goes on being saved there.
    static let moveWaits: Set = ["move", "space", "limit", "names"]
    var movesLater: Bool { move != nil && wait.map { Self.moveWaits.contains($0.what) } == true }
    /// Where the move stands, or what it waits for. With the drive of the old folder away nothing moves either.
    var moveText: String { movesLater ? wait!.text : wait?.what == "drive" ? CopyRun.stopped : "Changing folder · \(moveDone) of \(moveOf) checked." }
}

/// Where the parts of this run go: the chosen drive, or this Mac until the drive is back.
struct CopyTarget: Sendable { let folder: CopyFolder.Open, waiting: Bool, mac: String; var uncertain = false }

/// One run. It works away from the engine, so questions are answered while it copies.
struct CopyRun: Sendable {
    let ledger: CopyLedger, plan: HistoryPlan, config: Config, home: URL, base: URL, flag: CopyFlag, why: String, writer: String
    let expiry: Date?                       // when a person set how long copies are kept
    /// False: nothing this run finds is ever deleted, on the drive or on this Mac. Neither expired copies, nor pieces and lists that look like leftovers, nor what waited.
    let removes: Bool, journal: CopyJournal
    /// Whether the right drive answers within so many seconds.
    let answers: @Sendable (StorageRoot, Double) async -> Bool
    let now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?, isBusy: @Sendable () -> Bool, tell: @Sendable (CopyProgress) -> Void
    var over = CopyFlag(), isHot: @Sendable () -> Bool = { false }
    func drive(_ r: StorageRoot, _ s: CopyState) -> CopyDrive { CopyDrive(r, mac: s.names?[r.id] ?? config.macID, config: config) }
    /// When it is here: which folder on it is this Mac's.
    func claim(_ r: StorageRoot, _ s: inout CopyState) async throws -> CopyDrive {
        let was = s.names?[r.id] ?? config.macID, n = try CopyDrive.claim(r, [was, config.macID, config.macID + "-" + writer.prefix(6)], writer: writer)
        // What waits for this drive comes along under the name it has now. The rest is copied again under it.
        try await ledger.rename(waiting: r.id, to: n); if n != was { try await ledger.forgetSeen() }
        s.names = (s.names ?? [:]).merging([r.id: n]) { $1 }; return drive(r, s)
    }

    static func key(_ i: CopyItem) -> String {
        if i.kind == .t3 { return "t3/" + i.name }              // T3 Code can go on with another provider in the same chat
        guard i.form == .chat, i.provider != .claude, let c = i.source ?? i.chat else { return "\(i.provider.rawValue)/\(i.form == .chat ? "chat" : i.kind.rawValue)/\(i.name)" }
        return "\(i.provider.rawValue)/chat/\(i.provider == .antigravity ? i.name.split(separator: "/").dropLast(3).joined(separator: "/") : i.home + c)"       // the same chat when it is archived
    }
    /// A file as it was when a person cleared its copies.
    static func mark(_ s: Stamp) -> String { "\(s.size) \(s.inode) \(s.modified.timeIntervalSince1970) \(s.changed.timeIntervalSince1970)" }
    static func waiting(_ place: String, _ base: URL) -> URL { base.appending(path: "history-waiting").appending(path: Text.shortHash(place)).appending(path: "copies") }
    func staging(_ place: String) -> CopyFolder { CopyFolder(url: Self.waiting(place, base)) }
    private func openStaging(_ place: String) throws -> CopyFolder.Open { let f = staging(place); try directory(base.appending(path: "history-waiting"), create: true); try directory(f.url.deletingLastPathComponent(), create: true); return try f.open(journal: journal) }

    // MARK: The whole run
    /// `only`: the files that were asked for before, when nothing is copied without being asked. Nil: everything.
    func go(_ state: inout CopyState, only: Set<String>? = nil) async throws {
        journal.prepare()
        guard let chosen = plan.place else { state.wait = nil; return }
        guard let wanted = config.roots.first(where: { $0.id == chosen }) else { state.wait = nil; state.connected = false; state.problems = [CopyProblem("place", "The folder for saved chats is not on the list any more. Nothing was saved. Choose a folder.", fix: "MacAgentHelper setup history.place")]; return }
        let known = Set(config.roots.map(\.id))
        if let a = state.active, a != chosen, !known.contains(a) { state.active = nil }                    // that folder was taken off the list
        if let a = state.active, a != chosen, try await ledger.number("SELECT COUNT(*) AS n FROM copies_version WHERE place=? AND mac=?", [.text(a), .text(state.names?[a] ?? config.macID)]) == 0, try await !holds(a, state.names?[a] ?? config.macID) { state.active = nil }
        if state.active == nil { state.active = chosen; state.move = nil; try await ledger.forgetSeen() }
        // Every folder is the one that was chosen, on the drive it was chosen on. One that cannot be told is not written to.
        try await ledger.settle(base: base); var roots: [String: StorageRoot] = [:]
        for r in config.roots { if let k = try await placed(r) { roots[r.id] = k } }
        guard let wanted = roots[wanted.id], let root = roots[state.active ?? wanted.id] ?? (state.active == chosen ? wanted : nil) else {
            state.problems = []; state.connected = false; state.wait = HistoryWait("drive_unknown", "Which drive this folder was on cannot be confirmed. Choose the folder again."); return }
        var drive = drive(root, state)
        state.problems = []; state.wait = nil; state.uncopied = 0; state.changing = 0; state.shrank = 0
        if journal.isDamaged { state.problems.append(CopyProblem("journal", say("Backup.journal"))) }
        let isHere = await answers(root, 5); state.connected = isHere
        tell(CopyProgress(step: "Finding chats…", startedAt: state.lastStarted ?? now()))
        // Names only, on this Mac. What is in them is read later, one by one.
        var all = CopyScan(home: home, claude: config.extraClaudeConfigDirs, plan: plan); all.items = Self.ordered(all.items, now()); let scan = all, work = only.map { o in scan.items.filter { o.contains($0.path) } } ?? scan.items; state.skipped = scan.skipped
        if plan.onlyWhenAsked, only == nil { try await owe(work) }
        for (p, n) in scan.unread { state.skipped["unreadable", default: 0] += n; state.problems.append(CopyProblem("read_\(p.rawValue)", "Access denied. Check Files and Folders.", provider: p)) }
        state.problems += scan.troubles
        do {
            if isHere { do { drive = try await claim(root, &state) } catch is ArchiveError { throw CopyStop.away }; try await atDrive(drive, work, scan, whole: only == nil, &state) } else { throw CopyStop.away }
        } catch let e where e as? CopyStop == .away || !(e is CopyStop || e is CancellationError) && (try? CopyDrive.identify(root)) == nil {          // pulled out in the middle of a question it was asked
            state.connected = false; try await atHome(drive, work, scan, &state)
        }
        (state.gone, state.short) = try await gone(drive, scan); if plan.onlyWhenAsked { try await owe(work) }
        // Copies that waited for a folder that is no longer in use belong there still.
        for r in roots.values.sorted(by: { $0.id < $1.id }) where r.id != root.id && r.id != chosen { if try await ledger.number("SELECT COUNT(*) AS n FROM copies_version WHERE place=? AND waiting=1", [.text(r.id)]) > 0, await answers(r, 5) {
            let d = try await claim(r, &state), o = try d.folder.open(journal: journal), lists = try await readLists(d, o, &state)
            try await deliver(d, o, try await self.meter(d, o), &state, inventory: lists) } }
        if root.id != chosen { try await change(from: drive, to: wanted, &state) } else { state.move = nil }
        try journal.compact()
    }
    private func atDrive(_ drive: CopyDrive, _ work: [CopyItem], _ scan: CopyScan, whole: Bool, _ state: inout CopyState) async throws {
        guard let open = try? drive.folder.open(journal: journal) else { throw CopyStop.away }
        let place = drive.root.id, meter = try await self.meter(drive, open)
        state.pass = try await mark(drive); let lists = try await readLists(drive, open, &state); try await adopt(drive); if lists.whole { try await ledger.isSure(place) }; let names = try await look(over: drive, open, &state)
        try await deliver(drive, open, meter, &state, inventory: lists)
        try await copyAll(work, place: place, to: CopyTarget(folder: open, waiting: false, mac: drive.mac, uncertain: !lists.whole), blank: scan.blank, meter, &state)
        // Nothing is ever removed while something is wrong, was stopped, or is only half on its way. Nor before a person has chosen a number of days, nor on the
        // first pass after the folder, its drive or any choice changed, nor from a drive that is slow to answer.
        if removes, whole, plan.days != nil, expiry != nil, let pass = state.pass, pass == state.calm, state.problems.isEmpty, state.wait == nil, state.uncopied == 0, state.changing == 0, scan.unread.isEmpty, lists.whole, plan.place == place, !flag.isSet, await answers(drive.root, 2) {
            _ = try await expire(drive, open, &state)
            if state.problems.isEmpty, try await mark(drive) == pass { try await sweep(drive, open, names) }
        }
        // No copy goes here, only the many lists of it. So this needs no number of days, but everything has to be well.
        if removes, whole, lists.whole, state.problems.isEmpty, state.wait == nil, !flag.isSet { try await gatherWhenMany(drive, open, meter) }
        state.free = free(drive.folder.url)
    }
    /// Everything that decides what may be removed, and where. Nil: the choices are not the ones this run began with.
    func mark(_ drive: CopyDrive) async throws -> String? {
        let p = try await ledger.policy(), b = try await ledger.bound(drive.root.id); guard let b, p.plan.on == plan.on, p.plan.place == plan.place, p.plan.days == plan.days, p.daysChosenAt == expiry else { return nil }
        return digest(Data([drive.root.id, b.drive.lowercased(), b.path, drive.mac, p.mark, config.extraClaudeConfigDirs.joined(separator: ":")].joined(separator: "\n").utf8))
    }
    /// What was asked for and is not copied yet, so that it can follow when the drive is back, and nothing else with it.
    private func owe(_ work: [CopyItem]) async throws {
        let seen = try await ledger.seen(), left = work.filter { !isKnown($0, seen[$0.path]) }.map(\.path); try await ledger.db.set("copies.asked", String(decoding: try JSONEncoder().encode(left), as: UTF8.self))
    }
    private func atHome(_ drive: CopyDrive, _ work: [CopyItem], _ scan: CopyScan, _ state: inout CopyState) async throws {
        let place = drive.root.id, title = Text.safe(drive.root.title, max: 40)
        if plan.stages {
            let folder = try openStaging(place); if let b = try await ledger.bound(place) { try CopyLedger.note(b, place, base) }; try await adopt(drive)
            try await copyAll(work, place: place, to: CopyTarget(folder: folder, waiting: true, mac: drive.mac), blank: scan.blank, try await self.meter(drive, nil), &state)
            let n = try await ledger.number("SELECT COUNT(DISTINCT key) AS n FROM copies_version WHERE place=? AND mac=? AND waiting=1 AND damaged=0", [.text(place), .text(drive.mac)])
            if state.wait == nil { state.wait = HistoryWait("drive", "“\(title)” disconnected. \(n == 1 ? "1 saved file" : "\(n) saved files") waiting on this Mac.") }
        } else {
            let seen = try await ledger.seen(); let left = work.filter { !isKnown($0, seen[$0.path]) }; state.uncopied = Self.files(left); count(left, &state); let chats = left.filter { $0.kind.isChat }.count, n = chats > 0 ? chats : state.uncopied, one = chats > 0 ? "chat" : "file"
            state.wait = HistoryWait("drive", "Drive away. \(n == 1 ? "1 \(one) still needs" : "\(n) \(one)s still need") saving.")
        }
    }
    /// Whether Claude Code may soon delete it.
    static func isSoon(_ x: CopyItem, _ now: Date) -> Bool { x.provider == .claude && HistoryPlan.cleared.contains(x.kind) && now.timeIntervalSince(x.stamp.modified) > HistoryPlan.soon }
    /// What may soon be deleted comes first, the oldest before the rest and chats before other files. Then what people look for: chats, newest first.
    static func ordered(_ i: [CopyItem], _ now: Date) -> [CopyItem] {
        func turn(_ x: CopyItem) -> (Int, Double) {
            let t = x.stamp.modified.timeIntervalSince1970, isSoon = isSoon(x, now)
            return ((isSoon ? 0 : 2) + (x.form == .chat ? 0 : 1), isSoon ? t : -t)
        }
        var first = [String: CopyItem](), out: [CopyItem] = []
        for var x in i.map({ (turn($0), $0) }).sorted(by: { $0.0 < $1.0 }).map(\.1) {
            if x.form == .inside { out.append(x); continue }
            if let f = first[key(x)] {
                // Two files for one chat. The same bytes are one copy. Anything else is kept beside it, under a name that does not change.
                guard x.form == .chat, x.provider == .codex, let s = x.source, f.stamp.size != x.stamp.size || !FileManager.default.contentsEqual(atPath: f.url.path, andPath: x.url.path) else { continue }
                let a = CopyScan.stem(x.name); x.source = s + "+" + Text.shortHash(a == CopyScan.stem(f.name) ? x.name : a); if first[key(x)] != nil { continue }
            }
            first[key(x)] = x; out.append(x)
        }
        return out
    }
    /// How many files are not copied yet. A chat that is saved, and whose pictures are not looked for yet, counts only when nothing else is left.
    private static func files(_ i: [CopyItem], _ batch: [Copy] = []) -> Int {
        let whole = Set(i.filter { $0.form != .inside }.map(\.name)).union(batch.map(\.name)); return whole.isEmpty ? Set(i.map(\.name)).count : whole.count
    }
    private func count(_ i: [CopyItem], _ state: inout CopyState) { state.waitingBy = i.filter { $0.form == .chat }.reduce(into: [:]) { $0[$1.provider.rawValue, default: 0] += 1 } }
    /// Chats that were deleted for certain, and chats that got shorter or whose folder is not to be seen.
    private func gone(_ drive: CopyDrive, _ scan: CopyScan) async throws -> (Int, Int) {
        let here = Set((scan.items + scan.blank).map(Self.key)).union(scan.covered), away = try await ledger.latest(place: drive.root.id, mac: drive.mac).values.filter { $0.kind.isChat && plan.keeps($0.provider, $0.kind) && (plan.cowork || !$0.name.hasPrefix("cowork/")) && !here.contains($0.key) && scan.unread[$0.provider] == nil && !(scan.isT3Blind && $0.kind == .t3) }
        let sure = away.filter(scan.canTell), short = try await ledger.shorts().keys.filter(here.contains); return (sure.count, Set(short).union(away.filter { !scan.canTell($0) }.map(\.key)).count)
    }
    /// The place, tied to its drive. A folder that is not on a drive of its own is tied when it is first used.
    /// This Mac's own folder lies beside the helper's database, also when somebody's home is on an outside drive, so there is nothing to confirm.
    func placed(_ r: StorageRoot) async throws -> StorageRoot? {
        if try await ledger.bound(r.id) == nil, let n = CopyLedger.noted(r.id, base) { if n.path == r.path, r.driveID == nil || r.driveID!.lowercased() == n.drive.lowercased() { try await ledger.bind(r, n.drive, base: base) } }
        else if try await ledger.bound(r.id) == nil, absent(Self.waiting(r.id, base).deletingLastPathComponent()), r.driveID != nil || r.id == HistoryPlan.here || !r.path.hasPrefix("/Volumes/"), let v = r.driveID ?? CopyDrive.volume(r.path) { try await ledger.bind(r, v, base: base) }
        return try await ledger.known(r, base: base)
    }

    // MARK: Room
    /// `check` before every new piece. `fits`: the same without counting it again towards the owner's limit, because it was counted when it was saved on this Mac.
    final class Meter: @unchecked Sendable { let fits: (Int64) throws -> Void, stays: () throws -> Void, most: Int64?; private var used: Int64; private let lock = NSLock()
        init(used: Int64, most: Int64?, stays: @escaping () throws -> Void, _ f: @escaping (Int64) throws -> Void) { self.used = used; self.most = most; self.stays = stays; fits = f }
        func check(_ n: Int64) throws { try fits(n); try lock.withLock { if n > 0, let most, used + n > most { throw CopyStop.limit }; used += n } } }
    /// `open`: the folder on the drive, or nil while copies are saved on this Mac.
    func meter(_ drive: CopyDrive, _ open: CopyFolder.Open?) async throws -> Meter {
        let used = Int64(try await ledger.number("SELECT COALESCE(SUM(bytes),0) AS n FROM copies_part WHERE place=? AND mac=?", [.text(drive.root.id), .text(drive.mac)]))
        let flag = flag, free = free, base = base, floorHere = Int64(config.defaultKeepFreeGB * 1e9)
        // The same drive, and still the very folder that was checked.
        let stays: () throws -> Void = { if let open { guard (try? CopyDrive.identify(drive.root)) != nil, open.isStill() else { throw CopyStop.away } } }
        return Meter(used: used, most: plan.maxBytes, stays: stays) { n in
            if flag.isSet { throw CopyStop.stopped }; try Task.checkCancellation()
            if open != nil {
                try stays(); guard let f = free(drive.folder.url) else { throw CopyStop.away }
                if n > 0, f - n < drive.floor { throw CopyStop.full(drive.floor + n - f) }
            } else if n > 0 { guard let f = free(base), f - n >= floorHere else { throw CopyStop.thisMacFull(n) } }
        }
    }

    // MARK: Copying
    /// Old exclusions made by the external decoder get one fresh attempt.
    private func rules(_ i: CopyItem, _ reason: String?) -> Int {
        if i.url.pathExtension == "zst", reason == "opaque" || reason == "unreadable" { return ChatFilter.rules + 1_000_000 }
        return ChatFilter.rules
    }
    private func isKnown(_ i: CopyItem, _ s: CopyLedger.Seen?) -> Bool {
        guard let s, s.stamp == i.stamp, s.rules == rules(i, s.left) else { return false }
        // Not kept then, wanted now.
        if let l = s.left, l.hasPrefix("kind:") { return !Set(l.dropFirst(5).split(separator: "+").compactMap { HistoryKind(rawValue: String($0)) }).isSubset(of: plan.keep[i.provider] ?? []) }
        return s.kind == i.kind || i.form == .chat && s.kind.isChat && plan.keeps(i.provider, s.kind)
    }
    /// isSmaller: the copy before has something the original has not. isWhole: it has all of the copy that is kept for that. isUnsure: the copy before could not be read, so it is kept as if it had more.
    private struct Done: Sendable { var copy: Copy?, more: [Copy] = [], kind: HistoryKind, key: String, version: String?, isSmaller = false, isWhole = false, isUnsure = false, resume: Resume? = nil, left: String? = nil }

    /// A few files are read at a time, in the background, so that the Mac stays free for its owner. They are counted in the order they were asked for.
    static let workers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))
    private struct Work: @unchecked Sendable { let item: CopyItem, done: Task<(Result<Done, Error>, CopyWriter), Never> }
    // Queues, not tasks: a task that somebody waits for is hurried along. On a very busy Mac the first may get no turn for minutes, so what a person asked for,
    // and what may soon be deleted, goes to the second. That one gives way to everything a person is doing too.
    private static let lane = DispatchQueue(label: "copies", qos: .background, attributes: .concurrent, autoreleaseFrequency: .workItem)
    private static let sooner = DispatchQueue(label: "copies.sooner", qos: .utility, attributes: .concurrent, autoreleaseFrequency: .workItem)
    func hurries(_ i: CopyItem) -> Bool { why == "asked" || Self.isSoon(i, now()) }
    private func start(_ item: CopyItem, isLate: Bool, old: Copy?, whole: Copy?, resume: Resume?, all: Set<String>, _ target: CopyTarget, _ meter: Meter, _ quit: CopyFlag) -> Work {
        let flag = flag, lane = isLate || hurries(item) ? Self.sooner : Self.lane, stops: @Sendable () throws -> Void = { if flag.isSet || quit.isSet { throw CopyStop.stopped } }
        return Work(item: item, done: Task { await withCheckedContinuation { c in lane.async {
            var w = CopyWriter(target.folder, waiting: target.waiting, stops: stops) { try stops(); try meter.check($0) }
            let r = Result { try stops(); return try one(item, key: Self.key(item), old: old, whole: whole, resume: resume, all: all, target, &w) }; c.resume(returning: (r, w))
        } } })
    }

    private func copyAll(_ work: [CopyItem], place: String, to target: CopyTarget, blank: [CopyItem], _ meter: Meter, _ state: inout CopyState) async throws {
        let seen = try await ledger.seen(), resumes = try await ledger.resumes(); var latest = try await ledger.latest(place: place, mac: target.mac), all = Set(latest.keys)
        let notes = try await KeptLedger(db: ledger.db).notes(place, "file"), todo = work.filter { !isKnown($0, seen[$0.path]) && (notes.isEmpty || notes[$0.path]?.mark != Self.mark($0.stamp)) }; var left = todo[...], done = 0, checked = work.count - todo.count, fails = 0, late: [CopyItem] = []
        let start = now(); var batch: [Copy] = [], rows: [(String, CopyLedger.Seen)] = [], weight: Int64 = 0, parts = Set<String>(), flushed = start, releases = [String: String]()
        func flush() async throws {
            if !batch.isEmpty {
                batch = try await ledger.numbered(batch)
                let list = try target.folder.write(CopyList(mac: target.mac, at: now(), copies: batch, removed: []))
                if !target.waiting { try meter.stays() }                    // still the same drive, with the list on it. A stop does not undo what is finished
                try await ledger.add(batch, place: place, waiting: target.waiting, parts: target.waiting ? parts : [], list: target.waiting ? nil : list, mac: target.mac, looked: now(), releases: releases)
                try journal.committed(batch, lists: [list])
            }
            try await ledger.saw(rows); batch = []; rows = []; weight = 0; parts = []; releases = [:]; flushed = now()
        }
        func settle(_ e: CopyStop, _ s: inout CopyState) { let rest = Array(left) + late; s.uncopied = Self.files(rest, batch); count(rest, &s); s.wait = Self.wait(e) }
        var shorts = try await ledger.shorts(); let whole = shorts.isEmpty ? [:] : try await ledger.all(place: place, mac: target.mac).reduce(into: [String: Copy]()) { if shorts[$1.key] == $1.id { $0[$1.key] = $1 } }
        /// Before the shorter one is saved, so that the whole one can never be the older of two.
        func short(_ k: String) async throws { if let c = latest[k], c.kind.isChat, shorts[k] != c.id, c.protectedWhole != true { try await ledger.short(k, keep: c.id); if shorts[k] == nil { shorts[k] = c.id } else { latest[k]!.protectedWhole = true; if let n = batch.firstIndex(where: { $0.id == c.id }) { batch[n].protectedWhole = true } } } }
        for i in blank { try await short(Self.key(i)) }
        var going: [Work] = [], next = todo.startIndex; let quit = CopyFlag(), kind = target.waiting ? nil : config.roots.first { $0.id == place }?.kind
        /// Nothing goes on once this has returned. What was half done is cleared away, unless the drive has gone.
        func end(_ e: CopyStop) async { quit.isSet = true; for g in going { var w = await g.done.value.1; if e != .away { w.undo() } }; going = [] }
        tell(CopyProgress(step: "Checking", done: checked, of: work.count, startedAt: start))
        while let item = left.first {
            var writer = CopyWriter(target.folder, waiting: target.waiting, gate: meter.check)
            do {
                let isTooHot = isHot(), isLoaded = isBusy(), isSlow = isLoaded || isTooHot, lanes = Pace.lanes(kind, isBusy: isLoaded, isHot: isTooHot, usual: Self.workers); if flag.isSet { throw CopyStop.stopped }; if going.isEmpty, !hurries(item), isTooHot { throw CopyStop.hot }
                // At the lowest priority a busy Mac may give no turn for minutes. So after ten of them the rest is hurried too, and every run comes to its end.
                let isLate = isSlow && now().timeIntervalSince(start) > 600
                while next < todo.endIndex, going.count < lanes { let i = todo[next]; going.append(self.start(i, isLate: isLate, old: latest[Self.key(i)], whole: whole[Self.key(i)], resume: seen[i.path]?.rules == ChatFilter.rules ? resumes[i.path] : nil, all: all, target, meter, quit)); next += 1 }
                let (r, w) = await going.removeFirst().done.value; writer = w; var d = try r.get()
                // Two files may hold the same picture, and both were read at once.
                for c in d.more where all.contains(c.key) { for p in c.pieces { target.folder.parts.undo(p.part.name); writer.written.removeAll { $0 == p.part.name } } }; d.more.removeAll { all.contains($0.key) }
                var new = (d.copy.map { [$0] } ?? []) + d.more
                if target.waiting || target.uncertain {
                    for i in new.indices { new[i].unordered = true; new[i].previous = latest[new[i].key]?.id }
                }
                let k = Self.key(item)
                if d.isSmaller || d.isUnsure { try await short(k) }
                else if d.isWhole, let kept = whole[k], kept.id == shorts[k], let replacement = d.copy { releases[replacement.id] = kept.id }
                for c in new { latest[c.key] = c; all.insert(c.key); weight += c.bytes }
                if !writer.bad.isEmpty { try await ledger.bad(writer.bad, place: place, mac: target.mac) }
                batch += new; parts.formUnion(writer.written); if d.isSmaller { state.shrank += 1 }
                rows.append((item.path, .init(stamp: item.stamp, rules: ChatFilter.rules, version: d.version, left: d.left, key: d.key, kind: d.kind, provider: item.provider, resume: d.resume)))
                done += 1; fails = 0
            } catch LeftOut.because(let w) {
                writer.undo(); if item.kind.isChat { try await short(Self.key(item)) }; rows.append((item.path, .init(stamp: item.stamp, rules: rules(item, w), version: nil, left: w, key: Self.key(item), kind: item.kind, provider: item.provider)))
            } catch LeftOut.notKept(let k) {
                writer.undo(); let need = item.kind == .archived ? "archived+" + k.rawValue : k.rawValue
                rows.append((item.path, .init(stamp: item.stamp, rules: ChatFilter.rules, version: nil, left: "kind:" + need, key: Self.key(item), kind: k, provider: item.provider)))
            } catch ZstdReader.Fault.timeout { writer.undo(); late.append(item); state.skipped["unreadable", default: 0] += 1 }
            catch ArchiveError.changed { writer.undo(); state.changing += 1; late.append(item) }
            catch let e as CopyStop {
                await end(e); if e != .away { writer.undo(); try? await flush() }
                if e == .away { throw e }; settle(e, &state); return
            } catch ArchiveError.full {
                // Others were written at the same time, so there may be room again by now. The drive has said it: it is full.
                let e = Self.full(target, meter); await end(e); if e == .away { throw e }; writer.undo(); try? await flush(); settle(e, &state); return
            } catch is CancellationError { await end(.stopped); writer.undo(); try? await flush(); settle(.stopped, &state); return }
            catch {
                // The original could not be read, or the drive let go. The drive is asked, not guessed.
                if (try? openReader(item.url)) == nil {
                    writer.undo(); if !absent(item.url) { rows.append((item.path, .init(stamp: item.stamp, rules: -1, version: nil, left: "unreadable", key: Self.key(item), kind: item.kind, provider: item.provider))); state.skipped["unreadable", default: 0] += 1 }
                } else {
                    do { try meter.fits(Int64(Part.limit)) } catch let e as CopyStop { await end(e); if e == .away { throw e }; writer.undo(); try? await flush(); settle(e, &state); return }
                    writer.undo(); fails += 1; late.append(item)
                    if !state.problems.contains(where: { $0.provider == item.provider && $0.id == "copy" }) { state.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", provider: item.provider, fix: "MacAgentHelper backup")) }
                    if fails >= 3 { await end(.stopped); left.removeFirst(); break }
                }
            }
            left.removeFirst(); checked += 1; tell(CopyProgress(step: "Checking", done: checked, of: work.count, startedAt: start))
            if batch.count >= 32 || weight > 64_000_000 || rows.count >= 256 || now().timeIntervalSince(flushed) > 20 {
                do { try await flushing(flush, target, meter) } catch let e as CopyStop { await end(e); if e == .away { throw e }; settle(e, &state); return } catch { await end(.stopped); throw error }
            }
        }
        do { try await flushing(flush, target, meter) } catch let e as CopyStop where e != .away { settle(e, &state); return }
        let rest = Array(left) + late; state.uncopied = Self.files(rest); count(rest, &state)
        // Files that went are no longer remembered here. Their copies are.
        let here = Set(work.map(\.path)), gone = seen.keys.filter { p in !here.contains(p) && absent(URL(fileURLWithPath: p.hasSuffix("#pictures") ? String(p.dropLast(9)) : p.hasSuffix("#plans") ? String(p.dropLast(6)) : p)) }
        try await ledger.db.transaction { d in for p in gone { try d.run("DELETE FROM copies_seen WHERE path=?", [.text(p)]) } }
    }
    /// The list is a file too: when it cannot be written, the reason is the drive's.
    private func flushing(_ f: () async throws -> Void, _ t: CopyTarget, _ m: Meter) async throws {
        do { try await f() } catch ArchiveError.full { throw Self.full(t, m) } catch { try m.fits(Int64(Part.limit)); throw t.waiting ? error : CopyStop.away }
    }
    private static func full(_ t: CopyTarget, _ m: Meter) -> CopyStop {
        do { try m.fits(Int64(Part.limit)) } catch let e as CopyStop { return e } catch {}; return t.waiting ? .thisMacFull(Int64(Part.limit)) : .full(Int64(Part.limit))
    }
    private func one(_ i: CopyItem, key: String, old: Copy?, whole: Copy? = nil, resume: Resume? = nil, all: Set<String>, _ target: CopyTarget, _ w: inout CopyWriter) throws -> Done {
        // Size and time alone say nothing: a file can be changed and given both back. What is in it is always compared.
        func made(_ kind: HistoryKind, _ key: String, _ name: String, _ title: String, _ p: [Piece], facts: ChatFacts? = nil, left: [String: Int] = [:]) -> Copy {
            let t = now(), chat = i.chat ?? (facts?.isChild == true ? nil : facts?.chat)       // the file is named after the chat. Lines carried over from another chat keep that one's ID
            return Copy(id: Copy.newID(), mac: target.mac, provider: i.provider, kind: kind, key: key, chat: chat ?? key, parent: facts?.parent ?? i.parent, title: Text.safe(Redact.text(title), max: 80), project: (facts?.project ?? i.project).map { Text.safe(Redact.text($0), max: 60) }, name: name,
                        started: facts?.started, last: facts?.last ?? i.stamp.modified, copied: t, checked: target.waiting ? nil : t, size: i.stamp.size, modified: i.stamp.modified, inode: i.stamp.inode, rules: ChatFilter.rules, pieces: p, bytes: p.reduce(0) { $0 + Int64($1.part.bytes) }, hash: Copy.hash(p), left: left, shrank: (old?.size ?? 0) > i.stamp.size, facts: facts)
        }
        let leaf = (i.name as NSString).lastPathComponent
        switch i.form {
        case .chat:
            // Asked of the file as it is now, before anything of it is written, and again when all of it was read.
            if i.provider != .claude { _ = try allowed(i, CopyWriter.peek(i)) }
            func ends(_ c: Copy?) -> Piece? { c?.pieces.last.flatMap { $0.src == nil || $0.srcHash == nil ? nil : $0 } }
            let was = [ends(old), ends(whole)].compactMap { $0 }, r = try w.chat(i, old: old, resume: resume, watch: was.reduce(into: [:]) { $0[$1.src!] = $1.srcHash }, now: now()); guard try CopyWriter.isStill(i, r) else { throw ArchiveError.changed }
            let kind = i.provider == .claude ? i.kind : try allowed(i, r.facts)
            func has(_ c: Copy?) -> Bool { ends(c).map { r.holds.contains($0.src!) } ?? (c == nil) }; let isSmaller = !has(old), isWhole = has(whole)
            if let old, w.bad.isEmpty, old.hash == Copy.hash(r.pieces) { w.undo(); return Done(copy: nil, kind: old.kind, key: key, version: old.id, isWhole: isWhole, resume: r.resume) }
            var c = made(kind, key, i.name, r.facts.title ?? "Untitled chat", r.pieces, facts: r.facts, left: r.left); c.shrank = isSmaller; return Done(copy: c, kind: kind, key: key, version: c.id, isSmaller: isSmaller, isWhole: isWhole, resume: r.resume)
        case .thread(let id):
            let r = try w.thread(i, id: id, old: old, whole: whole), note = r.left["lines"] == nil ? nil : "t3_text"
            if let old, w.bad.isEmpty, old.hash == r.hash { return Done(copy: nil, kind: .t3, key: key, version: old.id, isWhole: r.isWhole, left: note) }
            var c = made(.t3, key, i.name, r.facts.title ?? "Untitled chat", r.pieces, facts: r.facts, left: r.left); c.size = r.size; if let m = r.modified { c.modified = m }; c.shrank = r.isSmaller
            return Done(copy: c, kind: .t3, key: key, version: c.id, isSmaller: r.isSmaller, isWhole: r.isWhole, isUnsure: r.isUnsure, left: note)
        case .document, .settings, .picture:
            let d = i.form == .picture ? try CopyWriter.picture(i) : try CopyWriter.document(i); guard try Stamp(i.url) == i.stamp else { throw ArchiveError.changed }
            let p = try w.save(whole: d); if let old, old.hash == Copy.hash(p) { w.undo(); return Done(copy: nil, kind: i.kind, key: key, version: old.id) }
            let c = made(i.kind, key, i.name, leaf, p); return Done(copy: c, kind: i.kind, key: key, version: c.id)
        case .inside:
            if i.provider == .codex, try CopyWriter.peek(i).isChild, !plan.keeps(i.provider, .subagents) { throw LeftOut.notKept(.subagents) }
            var more: [Copy] = []; let r = try CopyWriter.inside(i, resume: resume, now: now(), stops: w.stops) { name, d in
                let k = "\(i.provider.rawValue)/\(i.kind.rawValue)/\(i.home)\(i.chat ?? i.name)/\(name)"; if all.contains(k) { return }
                more.append(made(i.kind, k, "\(i.kind.rawValue)/\(i.chat ?? "chat")/\(name)", name, try w.save(whole: d)))
            }
            return Done(copy: nil, more: more, kind: i.kind, key: key, version: nil, resume: r)
        }
    }
    /// What kind of chat this is, when that kind was chosen. A sub-agent's chat that was archived needs both.
    private func allowed(_ i: CopyItem, _ f: ChatFacts) throws -> HistoryKind {
        let child = f.isChild || f.parent != nil && f.parent != i.chat, kind = child && i.kind != .archived ? .subagents : i.kind
        if child, !plan.keeps(i.provider, .subagents) { throw LeftOut.notKept(.subagents) }; if !plan.keeps(i.provider, kind) { throw LeftOut.notKept(kind) }; return kind
    }
    static func wait(_ e: CopyStop) -> HistoryWait? {
        switch e {
        case .full(let n): HistoryWait("space", "Drive full. \(size(n)) needed above the minimum. Free space or change folder.")
        case .limit: HistoryWait("limit", "Space limit reached. Raise the limit.")
        case .thisMacFull: HistoryWait("this_mac_full", "Saving on this Mac is paused. Free some space.")
        case .hot: HistoryWait("heat", "Waiting for this Mac to cool down.")
        case .stopped, .away: nil
        }
    }
    static func size(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
}
