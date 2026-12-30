import Foundation
import HelperCore

/// Clearing saved history on one place. Everything here works from our own lists: a file that no list names, or that is not what the list says, is never touched.
struct KeptClear: Sendable {
    let run: CopyRun, drive: CopyDrive, title: String
    static let kept: TimeInterval = 30 * 86400
    var ledger: CopyLedger { run.ledger }; var notes: KeptLedger { KeptLedger(db: run.ledger.db) }; var place: String { drive.root.id }; var root: URL { URL(fileURLWithPath: drive.root.path) }

    /// One thing that can go: a version of a copy, or a readable file.
    struct Thing: Sendable { var level: HistoryLevel, kind: String, name: String, path: String, bytes: Int64, sum: String, record: String?, copy: Copy?
        var what: ClearChoice.What, tool: String, chat: String?, project: String?, at: Date?, isLast = false, title: String?
        /// Things that go together: a chat with all its files, or one file alone.
        var group: String { chat ?? "\(level.rawValue)/\(kind)/\(name)" } }
    struct Mark: Sendable { var what: String, name: String, mark: String }
    struct Picked: Sendable { var plan: ClearPlan, things: [Thing], parts: [Part], notes: [Mark] }

    // MARK: What there is
    /// The chat a readable file belongs to, by the names the tools give. Sub-agents and tool output go with their chat.
    static func chat(_ path: String) -> String? {
        let p = path.split(separator: "/").map(String.init); guard p.count > 2 else { return nil }
        func stem(_ s: String) -> String { var s = s; for e in [".zst", ".jsonl"] where s.hasSuffix(e) { s.removeLast(e.count) }; return s.components(separatedBy: ".jsonl.").first ?? s }
        if let i = p.firstIndex(of: "projects"), p.count > i + 2, p[0].hasPrefix("claude") { return p[i + 2].contains(".jsonl") || p.count > i + 3 ? stem(p[i + 2]) : nil }
        if p[0].hasPrefix("claude"), p[1] == "file-history" { return p[2] }
        if p.contains("sessions") || p.contains("archived_sessions") { let s = stem(p.last!); return s.count > 36 && UUID(uuidString: String(s.suffix(36))) != nil ? String(s.suffix(36)) : s }
        if let i = p.firstIndex(of: "brain"), p.count > i + 1 { return p[i + 1] }; if let i = p.firstIndex(of: "conversations"), p.count > i + 1 { return (p[i + 1] as NSString).deletingPathExtension }
        return nil
    }
    static func isDatabase(_ path: String) -> Bool { OriginalsScan.databases.contains((path as NSString).pathExtension.lowercased()) }
    static func what(_ path: String, chat: String?) -> ClearChoice.What {
        if path.contains("/tool-results/") || path.contains("/.system_generated/") && path.hasSuffix(".txt") { return .toolOutput }
        if chat != nil { return .chats }; return isDatabase(path) ? .databases : .other
    }
    /// `claude`, also for a second home of it: `claude-work`.
    static func fits(_ tool: String, _ named: [String]) -> Bool { named.isEmpty || named.contains { let n = $0.lowercased(), t = tool.lowercased(); return t == n || t.hasPrefix(n + "-") } }
    /// Everything a tool can have, so that a choice about what to save never makes an original look gone.
    static let everything: HistoryPlan = { var p = HistoryPlan(); for x in Provider.allCases { p.keep[x] = HistoryKind.kept(by: x) }; p.level = .all; return p }()

    func things() async throws -> [Thing] {
        var out: [Thing] = []; let rows = try await run.sound(drive), sound = Set(rows.map(\.id)), all = try await ledger.all(place: place, mac: drive.mac, waiting: false), newest = rows.reduce(into: [String: String]()) { $0[$1.key] = $1.id }, whole = Set(try await ledger.shorts().values)
        // Whether the tool still has its own. Where that cannot be told, this copy counts as the last one.
        let scan = CopyScan(home: run.home, claude: run.config.extraClaudeConfigDirs, plan: Self.everything), here = Set((scan.items + scan.blank).map(CopyRun.key)).union(scan.covered), there = Set(OriginalsScan(home: run.home, claude: run.config.extraClaudeConfigDirs, plan: Self.everything).items.map(\.path))
        let ambiguous = Copy.ambiguous(all)
        for var c in all {
            // The item survives removal of the last ledger row. The protection follows this copy through its change of ID.
            c.protectedWhole = whole.contains(c.id) ? true : c.protectedWhole
            let unsure = ambiguous.contains(c.key), isOld = !unsure && newest[c.key] != c.id, json = String(decoding: try CopyCode.write.encode(c), as: UTF8.self), isLast = unsure || sound.contains(c.id) && (c.protectedWhole == true || !isOld && !here.contains(c.key))
            out.append(Thing(level: .light, kind: "version", name: c.id, path: c.key, bytes: c.bytes, sum: c.hash, record: json, copy: c, what: isOld ? .older : c.kind.isChat ? .chats : .other, tool: c.provider.rawValue, chat: c.kind.isChat ? c.chat : nil, project: c.project, at: c.last ?? c.modified, isLast: isLast, title: c.title)) }
        let projects = all.reduce(into: [String: String]()) { $0[$1.chat] = $1.project ?? $0[$1.chat] }, titles = all.reduce(into: [String: String]()) { if $1.kind.isChat { $0[$1.chat] = $1.title } }
        for l in CopyRun.trees {
            let list = OriginalsLedger(db: ledger.db, place: place, mac: drive.mac, level: l), mine = try await list.files().filter { $0.value.left == nil }, e = JSONEncoder()
            func thing(_ kind: String, _ name: String, _ path: String, _ bytes: Int64, _ sum: String, _ at: Double, _ record: Data, _ what: ClearChoice.What?, _ isLast: Bool) -> Thing {
                let c = Self.chat(path), p = path.split(separator: "/").map(String.init), project = c.flatMap { projects[$0] } ?? (p.count > 2 && p[1] == "projects" ? p[2] : nil)
                return Thing(level: l, kind: kind, name: name, path: path, bytes: bytes, sum: sum, record: String(decoding: record, as: UTF8.self), copy: nil, what: what ?? Self.what(path, chat: c), tool: p.first ?? "", chat: c, project: project, at: Date(timeIntervalSince1970: at), isLast: isLast, title: c.flatMap { titles[$0] }) }
            for (p, s) in mine { out.append(thing("file", p, p, s.dst, s.dstSum, s.modified, try e.encode(s), nil, !there.contains(p))) }
            // An earlier state that was longer than the one that followed holds what that one has not.
            for a in try await list.asides() { let old = Old(path: a.path, name: a.name, bytes: a.bytes, sum: a.sum, modified: a.modified, at: a.at); out.append(thing("aside", a.name, a.path, a.bytes, a.sum, a.modified, try e.encode(old), .older, !Self.isDatabase(a.path) && a.bytes > (mine[a.path]?.dst ?? 0))) }
        }
        return out
    }
    struct Old: Codable { var path: String, name: String, bytes: Int64, sum: String, modified: Double, at: Double }
    /// The chats that were named, with their sub-agents and those these started.
    static func family(_ named: [String], _ rows: [Copy]) -> Set<String> {
        var out = Set(named); for c in rows where out.contains(c.id) { out.insert(c.chat) }; guard !out.isEmpty else { return out }
        let children = rows.filter { ($0.kind == .subagents || $0.kind == .archived) && $0.parent != nil }; var n = 0
        repeat { n = out.count; for c in children where isOf(out, c.parent) { out.insert(c.chat) } } while out.count > n
        return out
    }
    /// Claude Code sets an earlier state of a chat aside under the chat's own name: `ID.superseded-…`, `ID.orphaned-…`.
    static func isOf(_ family: Set<String>, _ chat: String?) -> Bool {
        guard let chat else { return false }; if family.contains(chat) { return true }
        return [".superseded-", ".orphaned-"].contains { m in chat.range(of: m).map { family.contains(String(chat[..<$0.lowerBound])) } ?? false }
    }
    private static func isIn(_ project: String?, _ named: [String]) -> Bool {
        guard let p = project?.lowercased() else { return false }; let leaf = (p as NSString).lastPathComponent
        return named.contains { let n = $0.lowercased(), x = (n as NSString).lastPathComponent; return p == n || leaf == x || p.hasPrefix("-") && p.hasSuffix("-" + x.replacingOccurrences(of: " ", with: "-")) }
    }

    // MARK: What would go
    func pick(_ choice: ClearChoice) async throws -> Picked {
        let all = try await things(), stored = try await ledger.number("SELECT COALESCE(SUM(bytes),0) AS n FROM copies_part WHERE place=? AND mac=? AND waiting=0", [.text(place), .text(drive.mac)]), rows = all.compactMap(\.copy)
        var plan = ClearPlan(place: place, title: title, choice: choice); plan.total = Int64(stored); for t in all where t.copy == nil { plan.total += t.bytes }
        // A chat is as old as its last word, whichever of its files that is in.
        let age = all.reduce(into: [String: Date]()) { o, t in if let c = t.chat, let a = t.at { o[c] = max(o[c] ?? .distantPast, a) } }; func at(_ t: Thing) -> Date { t.chat.flatMap { age[$0] } ?? t.at ?? .distantFuture }
        let end = choice.days.map { run.now().addingTimeInterval(-Double($0) * 86400) }
        let family = Self.family(choice.chats, rows)
        func fits(_ t: Thing) -> Bool {
            if !choice.chats.isEmpty, !Self.isOf(family, t.chat ?? t.copy?.chat) { return false }; if choice.everything { return true }; if let end, at(t) >= end { return false }; guard Self.fits(t.tool, choice.tools), choice.projects.isEmpty || Self.isIn(t.project, choice.projects) else { return false }
            // Chats go whole, with what their tools returned and with their older versions. The other kinds are only themselves.
            return choice.what.isEmpty || choice.what.contains(t.what) || choice.what.contains(.chats) && t.chat != nil && t.what != .databases
        }
        var fit = all.filter(fits)
        // A chat is the last one as a whole: when the tool has deleted a part of it, the rest stays here as well.
        let lastChats = Set(fit.filter { $0.isLast && $0.what != .toolOutput }.compactMap(\.chat)); func isLast(_ t: Thing) -> Bool { t.isLast || t.what != .older && t.chat.map { lastChats.contains($0) } == true }
        let last = fit.filter(isLast); if !choice.lastOnes, !choice.everything { fit.removeAll(where: isLast) }
        if let down = choice.downTo, !choice.everything {
            var left = plan.total - down, ids = Set<String>(), groups: [(id: String, at: Date, bytes: Int64)] = []; for (k, v) in Dictionary(grouping: fit, by: \.group) { groups.append((k, v.map(at).max() ?? .distantPast, Self.weight(v, rows))) }
            groups.sort { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }; for g in groups { if left <= 0 { break }; ids.insert(g.id); left -= g.bytes }; fit = fit.filter { ids.contains($0.group) }
        }
        func sum(_ t: [Thing]) -> ClearPlan.Sum { var s = ClearPlan.Sum(); s.chats = Set(t.filter { $0.what != .older && $0.what != .toolOutput }.compactMap(\.chat)).count; s.files = t.count; s.bytes = Self.weight(t, rows); return s }
        plan.goes = sum(fit); plan.last = sum(last); let days = fit.filter { $0.what != .databases }.map(at).filter { $0 != .distantFuture }; plan.from = days.min(); plan.to = days.max()
        var named: [ClearPlan.Last] = []; for (c, t) in Dictionary(grouping: last.filter { $0.chat != nil }, by: \.group) { named.append(.init(title: Text.safe(t.compactMap(\.title).last ?? String(c.prefix(13)), max: 80), tool: t[0].tool, at: t.map(at).max(), bytes: Self.weight(t, rows))) }
        plan.named = Array(named.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.title < $1.title }.prefix(20)); plan.waiting = try await ledger.number("SELECT COUNT(*) AS n FROM copies_version WHERE place=? AND waiting=1", [.text(place)])
        // A piece that a copy still needs, one that waits for this place too, stays where it is.
        let ids = Set(fit.compactMap(\.copy?.id)), stay = Set((rows + (try await ledger.all(place: place, mac: drive.mac, waiting: true))).filter { !ids.contains($0.id) }.flatMap(\.pieces).map(\.part.name)); var parts: [String: Part] = [:]; for c in rows where ids.contains(c.id) { for p in c.pieces where !stay.contains(p.part.name) { parts[p.part.name] = p.part } }
        // The originals as they were when they were saved: until somebody goes on with one, it is not saved again. What was added since counts as new, whether it was seen here or not.
        var marks: [Mark] = []; if isInUse { let d = JSONDecoder()
            let current = fit.filter { $0.copy != nil && $0.what != .older }, byKey = Dictionary(current.map { ($0.path, $0.copy!) }, uniquingKeysWith: { a, b in Copy.earlier(a, b) ? b : a })
            for k in byKey.keys { marks.append(Mark(what: "chat", name: k, mark: "")) }; for t in fit where t.copy != nil && t.what == .older { marks.append(Mark(what: "version", name: t.path + "\n" + t.sum, mark: "")) }
            for (p, x) in try await ledger.seen() where x.version.map({ ids.contains($0) }) == true && byKey.values.contains(where: { $0.id == x.version }) { marks.append(Mark(what: "file", name: p, mark: CopyRun.mark(x.stamp))) }
            let known = Set(marks.filter { $0.what == "file" }.map(\.name))
            if !byKey.isEmpty { for i in CopyScan(home: run.home, claude: run.config.extraClaudeConfigDirs, plan: Self.everything).items where !known.contains(i.path) { if let c = byKey[CopyRun.key(i)], c.size == i.stamp.size, c.inode == i.stamp.inode, abs(c.modified.timeIntervalSince(i.stamp.modified)) < 0.001 { marks.append(Mark(what: "file", name: i.path, mark: CopyRun.mark(i.stamp))) } } }
            for t in fit where t.kind == "file" { if let x = t.record.flatMap({ try? d.decode(SavedOriginal.self, from: Data($0.utf8)) }) { marks.append(Mark(what: "tree", name: t.level.rawValue + "/" + t.name, mark: x.mark)) } }; for t in fit where t.kind == "aside" { marks.append(Mark(what: "aside", name: t.level.rawValue + "/" + t.name, mark: t.sum)) }
        }
        var words = [place, drive.mac, String(decoding: (try? CopyCode.write.encode(choice)) ?? Data(), as: UTF8.self)]; words += fit.map { "\($0.level.rawValue) \($0.kind) \($0.name) \($0.sum)" }.sorted(); plan.mark = String(digest(Data(words.joined(separator: "\n").utf8)).prefix(12))
        return Picked(plan: plan, things: fit, parts: parts.values.sorted { $0.name < $1.name }, notes: marks)
    }
    /// The room that comes back: pieces that another copy uses as well stay.
    static func weight(_ t: [Thing], _ rows: [Copy]) -> Int64 { var n = CopyRun.space(t.compactMap(\.copy), of: rows); for x in t where x.copy == nil { n += x.bytes }; return n }
    /// Whether anything is saved here from now on. An old place that was moved away from needs no notes, and must not hold any against its new one.
    private var isInUse: Bool { run.plan.on && (run.plan.place == place || run.plan.backup == place) }
    func strangers() async throws -> Int {
        var n = 0; for l in HistoryLevel.allCases { guard let f = try KeptFolder(root, level: l, mac: drive.mac, writer: run.writer) else { continue }; var known = Set<String>()
            if l == .light { for r in try await ledger.db.run("SELECT name FROM copies_part WHERE place=? AND mac=?", [.text(place), .text(drive.mac)]) { if let p = r["name"]?.string { known.insert("parts/" + p) } }; for p in try await ledger.lists(place: place, mac: drive.mac) { known.insert("lists/" + p) } }
            else { let o = OriginalsLedger(db: ledger.db, place: place, mac: drive.mac, level: l); for (p, s) in try await o.files() where s.left == nil { known.insert(p.precomposedStringWithCanonicalMapping) }; for a in try await o.asides() { known.insert(a.name.precomposedStringWithCanonicalMapping) } }
            n += f.strangers(known) }; return n
    }

    // MARK: Setting aside
    func begin(_ p: Picked, now isNow: Bool) async throws -> ClearedHistory {
        let at = run.now(), id = "k_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased(), e = JSONEncoder()
        let c = ClearedHistory(id: id, place: place, title: title, at: at, until: at.addingTimeInterval(Self.kept), state: isNow ? "going" : "moving", chats: p.plan.goes.chats, files: p.plan.goes.files, bytes: p.plan.goes.bytes)
        var items = p.things.map { KeptLedger.Item(level: $0.level, kind: $0.kind, name: $0.name, path: $0.path, bytes: $0.bytes, sum: $0.sum, record: $0.record) }
        for x in p.parts { items.append(.init(level: .light, kind: "part", name: x.name, path: x.name, bytes: Int64(x.bytes), sum: x.hash, record: String(decoding: try e.encode(x), as: UTF8.self))) }
        // Where the tool had these chats. One that has no file here any more is known by its id, or by the end of its path.
        var words: [(name: String, key: String)] = []
        if p.plan.choice.words { let keys = Set(p.things.filter { $0.copy != nil && $0.what != .older }.map(\.path)); var known = Set<String>()
            for (path, x) in try await ledger.seen() where keys.contains(x.key) && !path.contains("#") { words.append((path, x.key)); known.insert(x.key) }
            for k in keys.subtracting(known) { let end = k.split(separator: "/").dropFirst(2).joined(separator: "/"); if !end.isEmpty { words.append((end, k)) } } }
        try await notes.begin(c, mac: drive.mac, items, notes: p.notes.map { ($0.what, $0.name, $0.mark) }, words: words); return c
    }
    private enum Went: Sendable { case yes, at(String), other, missing, stop(CopyStop); var isYes: Bool { switch self { case .yes, .at: true; default: false } }; var place: String? { if case .at(let p) = self { p } else { nil } }; var isOther: Bool { if case .other = self { true } else { false } } }
    typealias Folders = [HistoryLevel: KeptFolder]
    /// Finishes whatever was begun, from wherever it was cut off. Every step can be done twice.
    func go(_ c: ClearedHistory) async throws {
        let items = try await notes.items(c.id); var folders: Folders = [:]
        for l in HistoryLevel.allCases where items.contains(where: { $0.level == l }) { do { folders[l] = try KeptFolder(root, level: l, mac: drive.mac, writer: run.writer) } catch ArchiveError.taken { throw ArchiveError.taken } catch { throw CopyStop.away } }
        switch c.state {
        case "moving", "going": try await aside(c, items, folders); if let n = try await notes.one(c.id)?.0, n.state == "deleting" { try await go(n) }
        case "deleting": try await delete(c, items, folders)
        case "restoring": try await back(c, items, folders)
        default: break }
        if items.contains(where: { $0.level == .light }) { try run.journal.compact() }
    }
    private static func home(_ i: KeptLedger.Item) -> String { i.kind == "part" ? "parts/" + i.name : i.name }
    private static func away(_ id: String, _ i: KeptLedger.Item) -> String { KeptFolder.deleted + "/" + id + "/" + home(i) }
    /// A piece of a copy is known by what is in it once it is unpacked, everything else by the file itself. A drive that does not answer is an error, never a file that is not there.
    private static func fits(_ f: KeptFolder, _ path: String, _ i: KeptLedger.Item) throws -> KeptFolder.Fit {
        guard i.kind == "part" else { return try f.fits(path, bytes: i.bytes, sum: i.sum) }; guard try f.has(path) else { return .missing }
        guard let p = i.record.flatMap({ try? JSONDecoder().decode(Part.self, from: Data($0.utf8)) }) else { return .other }; let d: Data; do { d = try f.data(path, limit: Part.limit + 65536) } catch ArchiveError.unsafePath { return .other }
        return (try? CopyFolder.Open.unpack(d, p)) != nil ? .yes : .other
    }
    private func each(_ items: [KeptLedger.Item], _ folders: Folders, _ step: String, _ f: @escaping @Sendable (KeptFolder, KeptLedger.Item) throws -> Went) async throws -> [(KeptLedger.Item, Went)] {
        var out: [(KeptLedger.Item, Went)] = [], looked = Date.distantPast; let flag = run.flag, began = run.now(), answers = run.answers, root = drive.root
        for start in stride(from: 0, to: items.count, by: 200) {
            if flag.isSet { throw CopyStop.stopped }; if Date().timeIntervalSince(looked) > 5 { guard await answers(root, 5) else { throw CopyStop.away }; looked = Date() }
            let part = Array(items[start..<min(start + 200, items.count)])
            let one: @Sendable (Int) -> Went = { n in
                guard let k = folders[part[n].level] else { return .missing }
                do { if flag.isSet { return .stop(.stopped) }; guard k.isStill() else { return .stop(.away) }; return try f(k, part[n]) } catch ArchiveError.unsafePath { return .other } catch ArchiveError.unreadable { return .missing } catch { return .stop(.away) } }
            let r = await KeptLanes.run(part.count, asked: true, moved: { 0 }, answers: { await answers(root, 5) }, isLast: { if case .stop = $0 { true } else { false } }, one)
            if r.hangs { throw CopyStop.away }; for (n, w) in r.done { if case .stop(let s) = w { throw s }; out.append((part[n], w)) }; run.tell(CopyProgress(step: step, done: out.count, of: items.count, startedAt: began))
        }
        return out
    }
    private func aside(_ c: ClearedHistory, _ items: [KeptLedger.Item], _ folders: Folders) async throws {
        let id = c.id; let put: @Sendable (KeptFolder, KeptLedger.Item) throws -> Went = { f, i in let to = Self.away(id, i)
            if try f.has(to) { return .yes }                       // set aside already, before this was cut off. What has its name now is another one
            switch try Self.fits(f, Self.home(i), i) { case .yes: try f.move(Self.home(i), to: to); return .yes; case .missing: return .missing; case .other: return .other } }
        let done = try await each(items.filter { $0.kind == "file" || $0.kind == "aside" }, folders, KeptWords.clearing, put)
        // First the list on the drive says that they are gone, then ours, then the pieces go. Cut off in between, the pieces are nobody's any more, and are still in this clear.
        let gone = Set(items.filter { $0.kind == "version" }.map(\.name)), place = place, mac = drive.mac
        if !gone.isEmpty { let still = try await ledger.ids(place: place, mac: mac).intersection(gone); if !still.isEmpty {
            guard let open = try? drive.folder.open(create: false, journal: run.journal) else { throw CopyStop.away }; let n = try open.write(CopyList(mac: mac, at: run.now(), copies: [], removed: gone.sorted()))
            _ = try await ledger.remove(still, place: place, mac: mac) { d in try d.run("INSERT OR IGNORE INTO copies_list VALUES(?,?,?)", [.text(place), .text(mac), .text(n)]); return true } } }
        let more = try await each(items.filter { $0.kind == "part" }, folders, KeptWords.clearing, put)
        // One that has gone by itself is off the list too. One that is something else now stays, and so does what our list says about it.
        try await notes.stayed(id, (done + more).filter { !$0.1.isYes }.map(\.0))
        try await notes.finish(id, c.state == "going" ? "deleting" : "held", place: place, mac: mac, done.filter { !$0.1.isOther }.map(\.0)); try await lists(items)
    }
    /// The lists for other programs, made anew.
    private func lists(_ items: [KeptLedger.Item]) async throws {
        for l in CopyRun.trees where items.contains(where: { $0.level == l }) { let o = OriginalsLedger(db: ledger.db, place: place, mac: drive.mac, level: l); guard let f = try? OriginalsFolderOnDrive(root, level: l, mac: drive.mac, writer: run.writer) else { continue }; let d = try await OriginalsRun.list(try await o.files(), o); try? f.write(list: d) }
    }
    /// The names of all pieces that a version here is made of. A repaired database can be from before this clear was put back, so the lists on the drive are asked too. nil: one could not be read, and nobody can say.
    private func listed() async throws -> Set<String>? {
        var o = Set(try await ledger.db.run("SELECT name FROM copies_part WHERE place=? AND mac=?", [.text(place), .text(drive.mac)]).compactMap { $0["name"]?.string }); let waits = run.staging(place)
        for (f, mac) in [(drive.folder, drive.mac as String?)] + (absent(waits.lists) ? [] : [(waits, nil)]) {
            guard let l = (try? f.open(create: false)).flatMap({ try? CopyRun.onDrive($0, mac) }), l.broken.isEmpty, l.incomplete.isEmpty else { return nil }
            for c in l.copies { o.formUnion(c.pieces.map(\.part.name)) }
        }
        return o
    }
    private func delete(_ c: ClearedHistory, _ items: [KeptLedger.Item], _ folders: Folders) async throws {
        let id = c.id, needed = try await notes.wanted(place, drive.mac, besides: id), parts = items.filter { $0.kind == "part" && !$0.stayed && needed[$0.name] != nil }
        // A piece that another clear needs as well goes over to that one.
        for i in parts { guard let to = needed[i.name], let f = folders[.light] else { continue }; try await notes.give(i, to: to); do { if try f.has(Self.away(id, i)), try !f.has(Self.away(to, i)) { try f.move(Self.away(id, i), to: Self.away(to, i)) } } catch ArchiveError.exists {} catch { throw CopyStop.away } }
        // A piece that came to this clear when its last version expired may still lie where it was, when the helper was stopped just then.
        let listed = items.contains { $0.kind == "part" } ? try await self.listed() : nil
        _ = try await each(items.filter { i in i.kind != "version" && !i.stayed && !(i.kind == "part" && needed[i.name] != nil) }, folders, KeptWords.deleting) { f, i in let p = Self.away(id, i)
            switch try Self.fits(f, p, i) { case .yes: try f.delete(p); return .yes; case .other: return .other
                case .missing: if i.kind == "part", let listed, !listed.contains(i.name), try Self.fits(f, Self.home(i), i) == .yes { try f.move(Self.home(i), to: p); try f.delete(p) }; return .yes } }
        for (l, f) in folders { f.tidy(KeptFolder.deleted + "/" + id); f.tidy(KeptFolder.deleted); if l != .light { for t in Set(items.filter { $0.level == l }.compactMap { $0.path.split(separator: "/").first.map(String.init) }) { f.tidy(t) } } }
        if items.contains(where: { $0.kind == "version" }) { try await shorten() }
        try await notes.forget(id, notes: false)            // the notes stay: they are why the same chats are not saved again
    }
    /// The lists on the drive still hold the titles of what was deleted. New ones with what is left, and the names of what went, take their place.
    private func shorten() async throws {
        guard let open = try? drive.folder.open(create: false, journal: run.journal) else { return }; try await run.gather(drive, open, forgets: true)
    }
    private func back(_ c: ClearedHistory, _ items: [KeptLedger.Item], _ folders: Folders) async throws {
        let id = c.id, live = items.filter { !$0.stayed }, f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; let day = f.string(from: c.at)
        // A chat that somebody went on with was saved again meanwhile. Then the one that comes back stands beside it, as an earlier version. Whatever has its name stays as it is.
        let names: @Sendable (KeptLedger.Item) -> [String] = { i in [i.name] + (1...50).map { i.name + ".before-" + day + ($0 == 1 ? "" : "-\($0)") } }
        let r = try await each(live.filter { $0.kind != "version" }, folders, KeptWords.puttingBack) { f, i in let from = Self.away(id, i), to = Self.home(i)
            if i.kind == "part" {
                switch try Self.fits(f, to, i) { case .yes: if try f.has(from), try Self.fits(f, from, i) == .yes { try f.delete(from) }; return .yes; case .missing: break
                    case .other: guard try Self.fits(f, from, i) == .yes else { return .other }; try f.move(to, to: to + ".before-" + day) }         // something else has its name: it goes beside, and nothing is lost
                switch try Self.fits(f, from, i) { case .yes: try f.move(from, to: to); return .yes; case .missing: return .missing; case .other: return .other }
            }
            guard try f.has(from) else { for n in names(i) { if try Self.fits(f, n, i) == .yes { return .at(n) } }; return .missing }
            guard try Self.fits(f, from, i) == .yes else { return .other }; for n in names(i) where try !f.has(n) { try f.move(from, to: n); return .at(n) }; return .other }
        let ok = r.filter { $0.1.isYes }.map(\.0), d = JSONDecoder(); var went: [KeptLedger.Item] = ok
        for l in CopyRun.trees { let o = OriginalsLedger(db: ledger.db, place: place, mac: drive.mac, level: l), now = try await o.files(); var rows: [(String, SavedOriginal)] = [], olds: [OriginalsLedger.Aside] = []
            for (i, w) in r where i.level == l { guard let n = w.place, let j = i.record.map({ Data($0.utf8) }) else { continue }
                if i.kind == "aside" { if let x = try? d.decode(Old.self, from: j) { olds.append(.init(path: x.path, name: n, bytes: x.bytes, sum: x.sum, modified: x.modified, at: x.at)) } }
                else if let s = try? d.decode(SavedOriginal.self, from: j) { if n == i.name { if now[n] == nil { rows.append((n, s)) } } else { olds.append(.init(path: i.name, name: n, bytes: i.bytes, sum: i.sum, modified: s.modified, at: c.at.timeIntervalSince1970)) } } }
            try await o.save(rows, asides: olds) }
        // A piece that two clears share lies with the later one. A copy is taken back from there, so that either can be put back on its own.
        var known = Set(ok.filter { $0.kind == "part" }.map(\.name))
        let versions = live.filter { $0.kind == "version" }.compactMap { i in i.record.flatMap { try? CopyCode.read.decode(Copy.self, from: Data($0.utf8)) }.map { (i, $0) } }
        // What our list says about a piece that another version uses as well proves nothing. It counts when the drive gives it back whole.
        var shared: [String: KeptLedger.Item] = [:]; for p in versions.flatMap(\.1.pieces).map(\.part) where !known.contains(p.name) { shared[p.name] = .init(level: .light, kind: "part", name: p.name, path: p.name, bytes: Int64(p.bytes), sum: p.hash, record: String(decoding: try JSONEncoder().encode(p), as: UTF8.self)) }
        known.formUnion(try await each(shared.values.sorted { $0.name < $1.name }, folders, KeptWords.puttingBack) { f, i in switch try Self.fits(f, Self.home(i), i) { case .yes: .yes; case .missing: .missing; case .other: .other } }.filter { $0.1.isYes }.map(\.0.name))
        if let f = folders[.light] { for (o, mac) in try await notes.all() where o.id != id && o.place == place && mac == drive.mac { for i in try await notes.items(o.id) where i.kind == "part" && !known.contains(i.name) && versions.contains(where: { $0.1.pieces.contains { $0.part.name == i.name } }) {
            do { if try Self.fits(f, Self.home(i), i) == .yes { known.insert(i.name) } else if try !f.has(Self.home(i)), try Self.fits(f, Self.away(o.id, i), i) == .yes { try f.move(Self.away(o.id, i), to: Self.home(i)); known.insert(i.name) } } catch { throw CopyStop.away } } } }
        // A version that was taken off the lists never comes back under its old name. The new one is the same each time, so that doing this twice makes no second one.
        let there = try await ledger.ids(place: place, mac: drive.mac); var copies: [Copy] = []
        for (i, v) in versions where v.pieces.allSatisfy({ known.contains($0.part.name) }) { var x = v; x.id = "v_" + digest(Data((x.id + id).utf8)).prefix(12); x.mac = drive.mac; went.append(i); if !there.contains(x.id) { copies.append(x) } }
        copies.sort(by: Copy.earlier)
        if !copies.isEmpty { guard let open = try? drive.folder.open(create: false, journal: run.journal) else { throw CopyStop.away }
            for s in stride(from: 0, to: copies.count, by: 64) { let b = Array(copies[s..<min(s + 64, copies.count)]), n = try open.write(CopyList(mac: drive.mac, at: run.now(), copies: b, removed: [])); try await ledger.add(b, place: place, waiting: false, list: n, mac: drive.mac, looked: run.now()) } }
        // What could not be put back stays in Recently deleted, and is counted. It is never forgotten as if it had been.
        if went.count < live.count { try await notes.partly(id, went); try await lists(items); return }
        for f in folders.values { f.tidy(KeptFolder.deleted + "/" + id); f.tidy(KeptFolder.deleted) }; try await notes.forget(id, notes: true); try await lists(items)
    }
}
