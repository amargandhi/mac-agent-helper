import Foundation
import HelperCore

/// Projects by name and by id.
enum ProjectNames {
    static func specs(_ db: isolated Database) throws -> [String: ProjectSpec] {
        Dictionary(try db.run("SELECT k,v FROM project_entry WHERE k>='project/' AND k<'project0' AND v IS NOT NULL").compactMap { r in r["k"]?.string.flatMap { k in r["v"]?.string.flatMap { v in (Placer.read(v) as ProjectSpec?).map { (String(k.dropFirst(8)), $0) } } } }, uniquingKeysWith: { a, _ in a })
    }
    static func title(_ word: String, _ db: isolated Database) throws -> String {
        guard word.hasPrefix("project/"), let v = try db.run("SELECT v FROM project_entry WHERE k=?", [.text(word)]).first?["v"]?.string, let s: ProjectSpec = Placer.read(v) else { return word }; return s.name
    }
    /// What the counts are asked for when somebody names a project: its id, its name, or a folder that is in one.
    static func word(_ s: String, _ db: isolated Database) throws -> String {
        guard !s.isEmpty, try !db.run("SELECT 1 x FROM project_entry LIMIT 1").isEmpty else { return s }
        let p = Placer(try ProjectTables.entries(db), fits: [:])
        if let id = find(s, p) { return "project/" + id }
        return p.place(chat: "", folder: s)?.project.map { "project/" + $0 } ?? s
    }
    static func find(_ s: String, _ p: Placer) -> String? {
        let id = s.hasPrefix("project/") ? String(s.dropFirst(8)) : s
        if p.specs[id] != nil { return p.end(id) }
        let near = p.specs.filter { $0.value.into == nil && Placer.fold($0.value.name) == Placer.fold(s) }
        return (near.first { $0.value.archived != true } ?? near.first)?.key
    }
}

extension UsageStore {
    /// Which chats of this Mac each of these folders and rules fits. Their folders and titles are read here and never leave.
    func fits(_ keys: [String: String?], me: String, home: String) async throws -> [String: Set<String>] {
        var paths: [String: String] = [:], titles: [String: [String]] = [:]
        for (k, v) in keys {
            if let f = Placer.part(k, "folder/") { paths[k] = f.text }
            else if let v, let r: Placer.RuleValue = Placer.read(v) { if r.kind == .title { titles[k] = Placer.fold(r.text).split(separator: " ").map(String.init) } else { paths[k] = r.text } }
        }
        var out = keys.mapValues { _ in Set<String>() }
        if !paths.isEmpty {
            // A chat's folder stands in how far it was read. Only files that changed since are looked at again.
            try await change { db in
                try db.run("""
                    INSERT INTO project_where SELECT f.path,f.modified,iif(json_valid(CAST(f.mark AS TEXT)),json_extract(CAST(f.mark AS TEXT),'$.state.chat'),NULL),iif(json_valid(CAST(f.mark AS TEXT)),json_extract(CAST(f.mark AS TEXT),'$.state.cwd'),NULL)
                    FROM usage_file f LEFT JOIN project_where w ON w.path=f.path WHERE w.modified IS NOT f.modified ON CONFLICT(path) DO UPDATE SET modified=excluded.modified,chat=excluded.chat,cwd=excluded.cwd
                    """)
            }
            // Claude's chats say it only in their own lines, near the start. "" is a file that does not say.
            let blind = try await db.run("SELECT path FROM project_where WHERE chat IS NULL").compactMap { $0["path"]?.string }
            for start in stride(from: 0, to: blind.count, by: 500) {
                try Task.checkCancellation()
                let found = blind[start..<min(start + 500, blind.count)].map { ($0, Self.place(in: $0)) }
                try await change { db in for (p, x) in found { try db.run("UPDATE project_where SET chat=?,cwd=? WHERE path=?", [.text(x?.chat ?? ""), .optional(x?.cwd), .text(p)]) } }
            }
            let full = paths.mapValues { p -> String in let t = p.hasPrefix("~") ? home + p.dropFirst() : p; return t.count > 1 && t.hasSuffix("/") ? String(t.dropLast()) : t }
            for r in try await db.run("SELECT DISTINCT chat,cwd FROM project_where WHERE chat<>'' AND cwd IS NOT NULL") {
                guard let c = r["chat"]?.string, let d = r["cwd"]?.string else { continue }
                for (k, p) in full where d == p || d.hasPrefix(p + "/") { out[k]!.insert(c) }
            }
        }
        if !titles.isEmpty {
            let found = try await side.open(db).reading { db in
                let ids = try db.run("SELECT n.text t FROM usage_name n WHERE n.id IN (SELECT DISTINCT chat FROM usage_work WHERE mac=(SELECT id FROM usage_name WHERE text=?))", [.text(me)]).compactMap { $0["t"]?.string }
                return try RunTitles.find(ids, db)
            }
            for (c, t) in found { let t = Placer.fold(t); for (k, w) in titles where !w.isEmpty && w.allSatisfy({ t.contains($0) }) { out[k]!.insert(c) } }
        }
        return out
    }
    /// The chat and folder in the first lines of a chat's file. Nothing else of it is kept.
    static func place(in path: String) -> (chat: String, cwd: String)? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }; defer { try? h.close() }; var d = Data()
        for size in [24_000, 500_000] {
            guard let more = try? h.read(upToCount: size), !more.isEmpty else { return nil }; d += more
            for line in d.split(separator: 10).prefix(200) where line.range(of: Data("\"cwd\"".utf8)) != nil {
                struct Line: Decodable { var cwd: String?, sessionId: String? }
                if !JSONDepth.isTooDeep(line, limit: JSONDepth.object), let l = try? JSONDecoder().decode(Line.self, from: Data(line)), let c = l.cwd, let s = l.sessionId, !c.isEmpty, !s.isEmpty { return (s, c) }
            }
        }
        return nil
    }
    /// Looks again at what only this Mac can say of its chats. True when it says something else now.
    @discardableResult func refit(me: String, home: String) async throws -> Bool {
        let keys = try await db.run("SELECT k,v FROM project_entry WHERE v IS NOT NULL AND (k LIKE 'folder/%' OR k LIKE 'rule/%')").reduce(into: [String: String?]()) { if let k = $1["k"]?.string, Placer.needsFit(k, $1["v"]?.string) { $0[k] = $1["v"]?.string } }
        let old = try await db.run("SELECT k,chat FROM project_fit WHERE mac=?", [.text(me)]).reduce(into: [String: Set<String>]()) { if let k = $1["k"]?.string, let c = $1["chat"]?.string { $0[k, default: []].insert(c) } }
        if keys.isEmpty, old.isEmpty { return false }
        let new = keys.isEmpty ? [:] : try await fits(keys, me: me, home: home).filter { !$0.value.isEmpty }; guard new != old else { return false }
        let words = words; try await change { db in try Self.keep(new, of: me, db); try ProjectTables.settle(words, db) }; return true
    }
    static func keep(_ fits: [String: Set<String>], of mac: String, _ db: isolated Database) throws {
        try db.run("DELETE FROM project_fit WHERE mac=?", [.text(mac)])
        for (k, chats) in fits { for c in chats { try db.run("INSERT OR IGNORE INTO project_fit VALUES(?,?,?)", [.text(mac), .text(k), .text(c)]) } }
    }
}

extension HistoryEngine: Organising {
    private func book() async throws -> UsageStore { try await prepare(); return await usageCounter().store }
    var userFolder: String { NSHomeDirectory() }
    private static let label: Set<String> = ["account", "mac", "drive"]
    static func newID(_ p: String) -> String { p + "_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased() }

    public func organise(_ c: OrganiseChange, by: Chosen, isDry: Bool) async throws -> OrganiseDone {
        let store = try await book(), me = await usageCounter().me, words = store.words, act = Self.newID("a"), home = userFolder
        // Which chats a new rule fits is found first, over the connection that holds up nobody.
        let first = try await store.db.reading { db in try Plan(c, by: by, act: act, me: me, db) }
        let asks = first.changes.filter { Placer.needsFit($0.key, $0.value) }, fits = asks.isEmpty ? [:] : try await store.fits(asks, me: me, home: home)
        let work: @Sendable (isolated Database) throws -> OrganiseDone = { db in
            let plan = try Plan(c, by: by, act: act, me: me, db); var all = try ProjectTables.entries(db)
            let before = plan.changes.reduce(into: [String: OrganiseEntry?]()) { $0[$1.key] = .some(all[$1.key]) }
            var known = try ProjectTables.fits(db); let pairs = try ProjectTables.pairs(db), old = Placer(all, fits: known), was = try old.places(pairs, db)
            for (k, v) in plan.changes { all[k] = plan.restored[k] ?? OrganiseEntry(key: k, value: v, at: by.at.timeIntervalSince1970, person: by.by == .person, who: by.who, why: by.why, act: act) }
            for (k, f) in fits { known[k, default: []].formUnion(f) }
            let new = Placer(all, fits: known), now = try new.places(pairs, db)
            var out = try Self.compare(pairs, was, old, now, new, db); out.project = plan.project; out.stayed = plan.stayed
            guard !isDry, !plan.changes.isEmpty else { return out }
            for k in plan.changes.keys { try ProjectTables.save(all[k]!, db) }
            if !fits.isEmpty { for (k, chats) in fits { for x in chats { try db.run("INSERT OR IGNORE INTO project_fit VALUES(?,?,?)", [.text(me), .text(k), .text(x)]) } } }
            try db.run("INSERT INTO project_act(id,at,person,who,why,action,what,before) VALUES(?,?,?,?,?,?,?,?)", [.text(act), .real(by.at.timeIntervalSince1970), .int(by.by == .person ? 1 : 0), .text(by.who), .optional(by.why), .text(plan.action), .text(plan.what), .text(Placer.write(before))])
            if let u = plan.undoes { try db.run("UPDATE project_act SET undone=1 WHERE id=?", [.text(u)]) }
            try db.run("DELETE FROM project_act WHERE n<=(SELECT max(n) FROM project_act)-500")
            try ProjectTables.settle(words, db); out.act = act; return out
        }
        return isDry ? try await store.db.reading(work) : try await store.change(work)
    }
    private static func compare(_ pairs: [ProjectTables.Pair: (tokens: Int64, last: Double)], _ was: [ProjectTables.Pair: Placer.Place], _ old: Placer, _ now: [ProjectTables.Pair: Placer.Place], _ new: Placer, _ db: isolated Database) throws -> OrganiseDone {
        var out = OrganiseDone(), sums: [[String]: (chats: Set<Int64>, tokens: Int64)] = [:], all: Set<Int64> = [], names: [Int64: String] = [:]
        func title(_ p: Placer.Place?, _ x: Placer, _ w: Int64) throws -> String {
            if let id = p?.project { return x.specs[id]?.name ?? "" }
            if let n = names[w] { return n }; let n = w == 0 ? "" : try db.run("SELECT text FROM usage_name WHERE id=?", [.int(w)]).first?["text"]?.string ?? ""; names[w] = n; return n
        }
        for (at, x) in pairs where was[at]?.project != now[at]?.project {
            let k = [try title(was[at], old, at.w), try title(now[at], new, at.w)]; sums[k, default: ([], 0)].chats.insert(at.c); sums[k]!.tokens += x.tokens; all.insert(at.c); out.tokens += Int(x.tokens)
        }
        out.chats = all.count
        out.moved = sums.map { .init(from: $0.key[0], to: $0.key[1], chats: $0.value.chats.count, tokens: Int($0.value.tokens)) }.sorted { ($0.chats, $0.tokens, $1.from) > ($1.chats, $1.tokens, $0.from) }.prefix(50).map { $0 }
        return out
    }

    /// The entries one change writes. Worked out from what is there at that moment, and written nowhere yet.
    struct Plan: Sendable {
        var changes: [String: String?] = [:], restored: [String: OrganiseEntry] = [:], project: String?, stayed = 0, action = "", what = "", undoes: String?

        init(_ c: OrganiseChange, by: Chosen, act: String, me: String, _ db: isolated Database) throws {
            let all = try ProjectTables.entries(db), p = Placer(all, fits: [:]), person = by.by == .person
            var specs = p.specs, made = 0
            /// The same each time one change is worked out, because it is worked out twice: first to look which chats fit, then to save.
            func new(_ kind: String) -> String { made += 1; return "\(kind)_\(Text.shortHash("\(act) \(made)").prefix(8))" }
            func none(_ s: String) -> Failure { Failure(.notFound, "There is no project called \(Text.safe(s, max: 60)). Nothing was changed.", fix: "MacAgentHelper projects") }
            func isFolder(_ s: String) throws -> Bool { try !db.run("SELECT 1 x FROM usage_name n WHERE n.text=? AND (EXISTS (SELECT 1 FROM usage_hour WHERE project=n.id) OR EXISTS (SELECT 1 FROM usage_dirty JOIN usage_request ON at>=hour AND at<hour+3600 WHERE project=n.id))", [.text(s)]).isEmpty }
            func free(_ name: String, but id: String? = nil) throws {
                if specs.contains(where: { $0.key != id && $0.value.into == nil && $0.value.archived != true && Placer.fold($0.value.name) == Placer.fold(name) }) { throw Failure(.ambiguous, "There is already a project called \(Text.safe(name, max: 60)). Nothing was changed.", fix: "Join them, or choose another name.") }
            }
            func put(_ kind: String, _ text: String, _ value: String?) { let k = Placer.key(kind, text, person: person); if all[k]?.value != value { changes[k] = .some(value) } }
            /// A person's word about the same thing stays when an agent asks.
            func mayPut(_ kind: String, _ text: String) -> Bool { person || all[Placer.key(kind, text, person: true)]?.value == nil }
            func save(_ id: String, _ s: ProjectSpec) { specs[id] = s; changes["project/" + id] = .some(Placer.write(s)) }
            /// A project by id or name, or a new one made from a folder's own name.
            func pick(_ s: String, called name: String? = nil) throws -> String {
                if let id = ProjectNames.find(s, p) { return id }
                guard !s.hasPrefix("project/"), try isFolder(s) else { throw none(s) }
                if let id = p.place(chat: "", folder: s)?.project { return id }
                try free(name ?? s); let id = new("pr"); save(id, ProjectSpec(name: name ?? s)); put("folder", s, id); return id
            }
            func folder(_ s: String) -> String {
                guard Placer.isPath(s) else { return s }
                let home = NSHomeDirectory(), t = s.count > 1 && s.hasSuffix("/") ? String(s.dropLast()) : s
                return t == home ? "~" : t.hasPrefix(home + "/") ? "~" + t.dropFirst(home.count) : t         // the same on a Mac with another home
            }
            func place(_ chats: [String], _ folders: [String], _ to: String?) throws {
                // Out of every project is a choice too: "" stands against a rule, and the chat is not offered for sorting again.
                for c in try Self.chats(chats, db) { if mayPut("chat", c) { put("chat", c, to ?? "") } else { stayed += 1 } }
                for f in folders.map(folder) { if mayPut("folder", f) { put("folder", f, to ?? "") } else { stayed += 1 } }
            }
            func name(_ id: String) -> String { specs[id]?.name ?? "" }
            switch c {
            case .make(let s, let folders, let chats):
                try free(s.name); let id = new("pr"); save(id, s); try place(chats, folders, id); project = id; action = "make"; what = s.name
            case .change(let which, let fresh, let colour, let symbol):
                let id = try pick(which, called: fresh); guard var s = specs[id] else { throw none(which) }; let was = s.name
                if let fresh { try free(fresh, but: id); s.name = fresh }; if let colour { s.colour = colour.isEmpty ? nil : colour }; if let symbol { s.symbol = symbol.isEmpty ? nil : symbol }
                if s != p.specs[id] { save(id, s) }; project = id; action = "change"; what = fresh.map { $0 == was ? $0 : "\(was) → \($0)" } ?? was
            case .join(let list, let into):
                let to = try pick(into); project = to; action = "join"; var names: [String] = []
                for x in list {
                    if ProjectNames.find(x, p) == nil, !x.hasPrefix("project/"), try isFolder(x), p.place(chat: "", folder: x)?.project == nil {
                        guard mayPut("folder", x) else { stayed += 1; continue }; put("folder", x, to); names.append(x); continue }
                    let id = try pick(x); if id == to { continue }; guard var s = specs[id] else { throw none(x) }; names.append(s.name); s.into = to; save(id, s)
                }
                what = names.joined(separator: ", ") + " → " + name(to)
            case .archive(let which, let on):
                let id = try pick(which); guard var s = specs[id] else { throw none(which) }; if !on { try free(s.name, but: id) }; s.archived = on ? true : nil; if s != p.specs[id] { save(id, s) }; project = id; action = on ? "archive" : "restore"; what = s.name
            case .put(let chats, let folders, let into):
                let to = try into.map { try pick($0) }; try place(chats, folders, to); project = to; action = "put"; let n = Set(chats).count, f = folders.count
                what = [n > 0 ? "\(n) chat\(n == 1 ? "" : "s")" : nil, f > 0 ? folders.prefix(3).joined(separator: ", ") : nil].compactMap { $0 }.joined(separator: ", ") + " → " + (to.map(name) ?? "–")
            case .rule(let kind, let text, let into):
                let to = try pick(into), t = kind == .folder ? folder(text) : text
                if p.chosen.contains(where: { k, e in k.hasPrefix("rule/") && (e.value.flatMap { Placer.read($0) as Placer.RuleValue? }).map { $0.kind == kind && Placer.fold($0.text) == Placer.fold(t) && p.end($0.project) == to } == true }) { throw Failure(.usage, "That rule is there already. Nothing was changed.", fix: "MacAgentHelper projects") }
                changes["rule/" + new("r")] = .some(Placer.write(Placer.RuleValue(kind: kind, text: t, project: to, n: by.at.timeIntervalSince1970))); project = to; action = "rule"; what = "\(t) → \(name(to))"
            case .endRule(let id):
                let k = id.hasPrefix("rule/") ? id : "rule/" + id; guard let e = all[k], let v = e.value else { throw Failure(.notFound, "There is no such rule. Nothing was changed.", fix: "MacAgentHelper projects") }
                if e.person, !person { throw Failure(.ownerOnly, "A person made that rule. Nothing was changed.") }
                changes[k] = .some(nil); action = "end_rule"; what = (Placer.read(v) as Placer.RuleValue?)?.text ?? ""
            case .name(let kind, let ids, let fresh):
                guard kind != .project else { throw Failure(.usage, "A project is renamed with change.") }
                if kind == .chat {
                    // Its words are for the person: what was done says which chat, and not what it is called.
                    let ids = try Self.chats(ids, db)
                    for id in ids { let k = RunTitles.key + id, was = all[k]; if was?.value == fresh { continue }; if was?.person == true, was?.value != nil, !person { stayed += 1; continue }; changes[k] = .some(fresh) }
                    action = "name"; what = "chat: " + ids.prefix(3).map { String($0.prefix(8)) }.joined(separator: ", "); break
                }
                for id in ids { let k = "\(kind.rawValue)/\(id)"; if all[k] == nil || all[k]?.value != fresh { changes[k] = .some(fresh) } }; action = "name"; what = "\(kind.rawValue): \(fresh ?? "–")"
            case .undo(let id):
                let r = try db.run("SELECT * FROM project_act WHERE \(id == nil ? "undone=0 AND action<>'undo' AND person<=?1" : "id=?2") ORDER BY n DESC LIMIT 1", [.int(person ? 1 : 0)] + (id.map { [.text($0)] } ?? [])).first
                guard let r, let a = r["id"]?.string, let text = r["before"]?.string, let before: [String: OrganiseEntry?] = Placer.read(text) else { throw Failure(.notFound, "There is nothing to undo here.", fix: "MacAgentHelper projects log") }
                if r["undone"]?.int == 1 { throw Failure(.usage, "That was undone already. Nothing was changed.", fix: "MacAgentHelper projects log") }
                if r["person"]?.int == 1, !person { throw Failure(.ownerOnly, "A person made that change. Nothing was changed.") }
                for (k, old) in before {
                    // What was changed again since stays as it is now.
                    guard all[k]?.act == a else { stayed += 1; continue }
                    changes[k] = .some(old?.value); restored[k] = OrganiseEntry(key: k, value: old?.value, at: by.at.timeIntervalSince1970, person: old?.person ?? person, who: old?.who ?? by.who, why: old?.why, act: act)
                }
                guard !changes.isEmpty else { throw Failure(.notMet, "All of that was changed again since. Nothing was undone.", fix: "MacAgentHelper projects log") }
                undoes = a; action = "undo"; what = r["what"]?.string ?? ""
            }
        }
        /// Whole ids, the first eight letters or more of one, or the id of a run in the chat.
        static func chats(_ list: [String], _ db: isolated Database) throws -> [String] {
            var out: [String] = [], unknown = 0, seen: Set<String> = []
            for c in list {
                var id = try db.run("SELECT n.text t FROM usage_name n WHERE n.text=? AND EXISTS (SELECT 1 FROM usage_request WHERE chat=n.id)", [.text(c)]).first?["t"]?.string
                if id == nil { id = try db.run("SELECT (SELECT text FROM usage_name WHERE id=r.chat) t FROM usage_request r WHERE r.run=(SELECT id FROM usage_name WHERE text=?) LIMIT 1", [.text(c)]).first?["t"]?.string }
                if id == nil, c.count >= 8 { let near = try db.run("SELECT text t FROM usage_name n WHERE text>=? AND text<? AND EXISTS (SELECT 1 FROM usage_request WHERE chat=n.id) LIMIT 2", [.text(c), .text(c + "\u{FFFF}")]).compactMap { $0["t"]?.string }; if near.count == 1 { id = near[0] } }
                if let id, !id.isEmpty { if seen.insert(id).inserted { out.append(id) } } else { unknown += 1 }
            }
            guard unknown == 0 else { throw Failure(.notFound, "\(unknown) of \(list.count) chats are not known. Nothing was changed.", fix: "MacAgentHelper projects unsorted --json") }
            return out
        }
    }

    public func organised(limit: Int, person: Bool) async throws -> [OrganiseNote] {
        try await book().db.run("SELECT * FROM project_act ORDER BY n DESC LIMIT ?", [.int(Int64(limit))]).compactMap { r in
            guard let id = r["id"]?.string, let at = r["at"]?.double else { return nil }; let p = r["person"]?.int == 1, u = r["undone"]?.int == 1
            return OrganiseNote(id: id, action: r["action"]?.string ?? "", what: r["what"]?.string ?? "", chosen: Chosen(by: p ? .person : .agent, who: r["who"]?.string ?? "", at: Date(timeIntervalSince1970: at), why: r["why"]?.string), undone: u, mayUndo: !u && (person || !p))
        }
    }
    public func labels() async throws -> [String: OrganiseEntry] { try await book().db.reading { db in try ProjectTables.entries(db).filter { k, _ in Self.label.contains(String(k.prefix { $0 != "/" })) } } }

    public func noteLabels(_ list: [OrganiseEntry]) async throws {
        try await book().change { db in let all = try ProjectTables.entries(db); for e in list where Self.isEntry(e) && all[e.key].map({ $0.value != e.value && e.beats($0) }) ?? true { try ProjectTables.save(e, db) } }
    }

    // MARK: Between Macs
    private static func told(_ me: String, _ db: isolated Database) throws -> (mark: String, all: [String: [String]]) {
        var all: [String: [String]] = [:]; for r in try db.run("SELECT k,chat FROM project_fit WHERE mac=? ORDER BY k,chat", [.text(me)]) { if let k = r["k"]?.string, let c = r["chat"]?.string { all[k, default: []].append(c) } }
        return (Text.shortHash(Placer.write(all)), all)
    }
    public func organisePage(after: Int, book asked: String?, told: String?, limit: Int) async throws -> OrganisePage {
        let store = try await book(), me = await usageCounter().me; _ = try await store.refit(me: me, home: userFolder)
        return try await store.db.reading { db in
            let id = try db.get("usage_book") ?? "", from = asked == id ? max(0, after) : 0, n = min(5000, max(1, limit)), t = try Self.told(me, db)
            let rows = try db.run("SELECT * FROM project_entry WHERE rev>? ORDER BY rev LIMIT ?", [.int(Int64(from)), .int(Int64(n))])
            return OrganisePage(book: id, entries: rows.compactMap(ProjectTables.entry), next: Int(rows.last?["rev"]?.int ?? Int64(from)), more: rows.count == n, told: t.mark == told ? nil : t.all, toldMark: t.mark)
        }
    }
    public func organiseCursor(of mac: String) async throws -> (book: String?, after: Int, told: String?) {
        let r = try await book().db.run("SELECT * FROM project_peer WHERE mac=?", [.text(mac)]).first; return (r?["book"]?.string, Int(r?["after"]?.int ?? 0), r?["told"]?.string)
    }
    public func addOrganised(_ p: OrganisePage, from mac: String, now: Date) async throws -> Bool {
        let store = try await book(), me = await usageCounter().me, words = store.words, late = now.timeIntervalSince1970
        let changed = try await store.change { db in
            var changed = false; let all = try ProjectTables.entries(db)
            for var e in p.entries.prefix(5000) {
                guard Self.isEntry(e) else { continue }
                e.at = min(e.at, late); e.who = Text.safe(e.who, max: 40); e.why = e.why.map { Text.safe($0, max: 120) }      // a fast clock must not win for ever
                if let mine = all[e.key], mine == e || !e.beats(mine) { continue }
                try ProjectTables.save(e, db); changed = true
            }
            if let told = p.told, mac != me { try UsageStore.keep(told.filter { $0.key.count < 400 }.mapValues { Set($0.filter { $0.count <= 160 }) }, of: mac, db); changed = true }
            try db.run("INSERT OR REPLACE INTO project_peer VALUES(?,?,?,?)", [.text(mac), .text(p.book), .int(Int64(p.next)), .text(p.toldMark)])
            if changed { try ProjectTables.settle(words, db) }; return changed
        }
        // A rule made there may fit chats that only this Mac can look at.
        if changed { _ = try await store.refit(me: me, home: userFolder) }; return changed
    }
    private static func isEntry(_ e: OrganiseEntry) -> Bool {
        guard e.key.count < 400, Text.safe(e.key, max: 400) == e.key, (e.value?.count ?? 0) < 2000, let kind = e.key.split(separator: "/").first else { return false }
        guard let v = e.value else { return true }
        switch kind {
        case "project": guard let s: ProjectSpec = Placer.read(v) else { return false }; return Text.safe(s.name, max: 60) == s.name && !s.name.isEmpty
        case "rule": return (Placer.read(v) as Placer.RuleValue?) != nil
        case "chat", "folder": return v.isEmpty || v.hasPrefix("pr_") && v.count < 40
        case "account", "mac", "drive": return Text.safe(v, max: 60) == v
        case "title": return !v.isEmpty && Text.safe(v, max: Labelled.chat.most) == v
        default: return false
        }
    }
}
