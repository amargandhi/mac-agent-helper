import Foundation
import HelperCore

extension HistoryEngine {
    public func projects(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> ProjectList {
        var q = q; q.by = .project; q.project = nil; q.compare = false
        let r = try await usage(q, prices: prices, macs: macs, now: now), store = await usageCounter().store
        return try await store.side.open(store.db).reading { [q] db in
            let all = try ProjectTables.entries(db), p = Placer(all, fits: [:]); var rows: [ProjectRow] = [], left = r.rows, last: [String: Double] = [:]
            for x in try db.run("SELECT n.text t,z.last FROM (SELECT p,max(h) last FROM (SELECT coalesce(l.p,u.project) p,max(u.hour) h FROM usage_work u LEFT JOIN project_place l ON l.c=u.chat AND l.w=u.project GROUP BY u.chat,u.project) GROUP BY p) z JOIN usage_name n ON n.id=z.p") { if let t = x["t"]?.string { last[t] = x["last"]?.double } }
            func date(_ id: String) -> Date? { last[id].map { Date(timeIntervalSince1970: $0) } }
            var folders: [String: [String]] = [:], rules: [String: [ProjectRule]] = [:]
            for (k, e) in all { guard let v = e.value else { continue }
                if let f = Placer.part(k, "folder/"), let id = p.end(v) { if !(folders[id] ?? []).contains(f.text) { folders[id, default: []].append(f.text) } }
                else if k.hasPrefix("rule/"), let x: Placer.RuleValue = Placer.read(v), let id = p.end(x.project) { rules[id, default: []].append(ProjectRule(id: String(k.dropFirst(5)), kind: x.kind, text: x.text, project: "project/" + id)) } }
            for (id, s) in p.specs where s.into == nil || p.specs[s.into!] == nil {
                let key = "project/" + id, at = left.firstIndex { $0.id == key }, u = at.map { left.remove(at: $0) }, e = all[key]
                rows.append(ProjectRow(id: key, name: s.name, colour: s.colour, symbol: s.symbol, archived: s.archived == true, folders: (folders[id] ?? []).sorted(), rules: (rules[id] ?? []).sorted { $0.id < $1.id }, joined: p.specs.filter { $0.key != id && p.end($0.key) == id }.map(\.value.name).sorted(),
                                       chosen: e.map { Chosen(by: $0.person ? .person : .agent, who: $0.who, at: Date(timeIntervalSince1970: $0.at), why: $0.why) }, figures: u?.figures ?? .init(), share: u?.share ?? 0, last: date(key)))
            }
            let none = left.first { $0.id.isEmpty }?.figures ?? .init(), rest = left.filter { !$0.id.isEmpty }
            // The number of chats is told for each, over the same time.
            let chats = try store.projectChats(q, now: now, db)
            for i in rows.indices { rows[i].figures.chats = chats[rows[i].id] ?? 0 }
            var empty = none; empty.chats = chats[""] ?? 0
            let stamp = Text.shortHash("\(all.count) \(try db.run("SELECT max(rev) r FROM project_entry").first?["r"]?.int ?? 0)")
            return ProjectList(projects: rows.sorted { ($0.figures.tokens.total, $1.name) > ($1.figures.tokens.total, $0.name) },
                               folders: rest.map { u in var f = u.figures; f.chats = chats[u.id] ?? 0; return ProjectRow(id: u.id, name: u.title, isFolder: true, figures: f, share: u.share, last: date(u.id)) }, foldersLeftOut: r.rowsLeftOut,
                               total: r.total, none: empty, from: r.from, to: r.to, coverage: r.coverage, stamp: stamp)
        }
    }

    public func projectChats(_ project: String, _ q: UsageQuery, prices: PriceBook?, after: String?, limit: Int, titles: Bool, now: Date) async throws -> UnsortedPage {
        try await prepare(); let store = await usageCounter().store
        var q = q; q.by = .chat; q.project = project; q.compare = false
        let r = try await usage(q, prices: prices, macs: [:], now: now), start = after.flatMap(Int.init) ?? 0, rows = r.rows.dropFirst(start).prefix(limit), all = r.rows.count + r.rowsLeftOut, next = start + rows.count
        let page = try await store.side.open(store.db).reading { db in try Self.chats(rows.map { ($0.id, $0.figures) }, titles: titles, guess: false, folder: nil, db) }
        return UnsortedPage(folders: [], chats: page, left: max(0, all - next), next: next < r.rows.count && !rows.isEmpty ? "\(next)" : nil)
    }

    /// The largest first, so whoever sorts them sorts most tokens with the fewest looks. `after` is a place in that order: "tokens_chat".
    public func unsorted(folder: String?, after: String?, limit: Int, titles: Bool, now: Date) async throws -> UnsortedPage {
        try await prepare(); let store = await usageCounter().store, n = min(200, max(1, limit))
        var place: (Int64, Int64)?
        if let after { let p = after.split(separator: "_").compactMap { Int64($0) }; guard p.count == 2 else { throw Failure(.usage, "That is not the start of a portion.", fix: "Copy it from the answer before, or leave out --after.") }; place = (p[0], p[1]) }
        return try await store.side.open(store.db).reading { db in
            guard try ProjectTables.isReady(db) else { throw Failure(.stale, "Older chats are still being put in order by project. Ask again in a minute.", retry: "safe") }
            // Peer requests are visible before the affected hours are rebuilt. Replace those
            // hours with their requests, so sorting, folder counts and pagination agree.
            let pending = try !db.run("SELECT 1 FROM usage_dirty LIMIT 1").isEmpty
            let columns = "chat,project,new_input,cache_read,write_5m,write_1h,output"
            let source = pending ? """
                (SELECT \(columns) FROM usage_work WHERE hour NOT IN (SELECT hour FROM usage_dirty)
                 UNION ALL SELECT \(columns) FROM usage_dirty d CROSS JOIN usage_request x
                 ON x.at>=d.hour AND x.at<d.hour+3600)
                """ : "usage_work"
            let mine = "SELECT u.chat c,u.project w,sum(u.new_input+u.cache_read+u.write_5m+u.write_1h+u.output) t FROM \(source) u WHERE u.chat<>0 AND NOT EXISTS (SELECT 1 FROM project_place l WHERE l.c=u.chat AND l.w=u.project)\(folder == nil ? "" : " AND u.project=(SELECT id FROM usage_name WHERE text=?1)") GROUP BY 1,2"
            let with: [Database.Value] = folder.map { [.text($0)] } ?? []
            let list = try db.run("SELECT c,sum(t) t FROM (\(mine)) GROUP BY c ORDER BY t DESC,c", with).compactMap { r in r["c"]?.int.map { (c: $0, t: r["t"]?.int ?? 0) } }
            let rest = place.map { p in list.filter { ($0.t, -$0.c) < (p.0, -p.1) } } ?? list, part = rest.prefix(n)
            let folders = place != nil ? [] : try db.run("SELECT n.text name,count(*) chats,sum(t) t FROM (\(mine)) x JOIN usage_name n ON n.id=x.w WHERE x.w<>0 GROUP BY x.w ORDER BY t DESC LIMIT 40", with).map { UnsortedPage.Folder(name: $0["name"]?.string ?? "", chats: Int($0["chats"]?.int ?? 0), tokens: Int($0["t"]?.int ?? 0)) }
            var ids: [(String, UsageFigures)] = []
            // Only the chats on this page need exact figures. A changed hour can also
            // change the gap to the next one, so count the chat in time order while pending.
            let figures = pending ? """
                SELECT count(*) n,sum(iif(gap<=\(ProjectTables.gap),gap,0.0)) s,\(UsageStore.sums) FROM (
                  SELECT new_input,cache_read,write_5m,write_1h,output,thinking,
                         at-lag(at) OVER (ORDER BY at,key) gap FROM usage_request WHERE chat=?1)
                """ : "SELECT sum(requests) n,sum(secs) s,\(UsageStore.sums) FROM usage_work WHERE chat=?1"
            for x in part {
                let r = try db.run("SELECT (SELECT text FROM usage_name WHERE id=?1) t,f.* FROM (\(figures)) f", [.int(x.c)]).first
                func v(_ k: String) -> Int { Int(r?[k]?.int ?? 0) }
                var f = UsageFigures(tokens: UsageTokens(newInput: v("new_input"), cacheRead: v("cache_read"), cacheWrite5m: v("write_5m"), cacheWrite1h: v("write_1h"), output: v("output"), thinking: v("thinking")), requests: v("n")); f.seconds = r?["s"]?.double
                ids.append((r?["t"]?.string ?? "", f))
            }
            return UnsortedPage(folders: folders, chats: try Self.chats(ids, titles: titles, guess: true, folder: folder, db), left: rest.count - part.count, next: rest.count > part.count ? part.last.map { "\($0.t)_\($0.c)" } : nil)
        }
    }

    private static func chats(_ list: [(id: String, figures: UsageFigures)], titles wanted: Bool, guess: Bool, folder: String?, _ db: isolated Database) throws -> [ProjectChat] {
        let titles = wanted ? try RunTitles.find(list.map(\.id), db) : [:]
        var chats: [ProjectChat] = [], waiting: [Int64: [Int]] = [:]
        for x in list where !x.id.isEmpty {
            guard let c = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(x.id)]).first?["id"] else { continue }
            let rows = try db.run("SELECT r.project w,(SELECT text FROM usage_name WHERE id=r.project) t,(SELECT text FROM usage_name WHERE id=r.provider) tool,(SELECT text FROM usage_name WHERE id=r.mac) mac,count(*) n,min(at) a,max(at) b FROM usage_request r WHERE chat=? GROUP BY r.project,r.provider,r.mac ORDER BY n DESC", [c])
            guard let first = rows.compactMap({ $0["a"]?.double }).min(), let last = rows.compactMap({ $0["b"]?.double }).max() else { continue }
            var folders: [String] = []; for r in rows { if let t = r["t"]?.string, !t.isEmpty, !folders.contains(t) { folders.append(t) } }
            var p = ProjectChat(id: x.id, title: titles[x.id], folders: folders, mac: rows.first?["mac"]?.string.flatMap { $0.isEmpty ? nil : $0 }, provider: rows.first?["tool"]?.string.flatMap(Provider.init(rawValue:)), first: Date(timeIntervalSince1970: first), last: Date(timeIntervalSince1970: last), figures: x.figures)
            let w: Int64?
            if let folder { w = rows.first { $0["t"]?.string == folder }?["w"]?.int }
            else { w = rows.first?["w"]?.int }
            let placed = try db.run("""
                SELECT l.w,l.how,n.text t,e.who,e.at,e.why FROM project_place l
                LEFT JOIN usage_name n ON n.id=l.p LEFT JOIN project_entry e ON e.k=l.k
                WHERE l.c=? ORDER BY l.w<>?,l.w LIMIT 1
                """, [c, w.map(Database.Value.int) ?? .null]).first
            if let l = placed {
                p.project = l["t"]?.string
                if let who = l["who"]?.string, let at = l["at"]?.double, let raw = l["how"]?.int, (0...2).contains(raw) {
                    let how: PlacedBy = [.person, .agent, .rule][Int(raw)]
                    p.chosen = Chosen(by: how, who: who, at: Date(timeIntervalSince1970: at), why: l["why"]?.string)
                }
            }
            if guess, let w, w != 0, placed?["w"]?.int != w { waiting[w, default: []].append(chats.count) }
            chats.append(p)
        }
        // One scan of placements for the page. Each (chat, folder) has one vote.
        // An explicit return to the folder is not a vote for a project.
        if !waiting.isEmpty {
            let folders = waiting.keys.map { Database.Value.int($0) }
            let marks = Array(repeating: "?", count: folders.count).joined(separator: ",")
            for r in try db.run("""
                WITH votes AS (
                    SELECT w,p,rank() OVER (PARTITION BY w ORDER BY count(*) DESC) position
                    FROM project_place WHERE w IN (\(marks)) AND p<>w AND p<>0 AND c<>0 GROUP BY w,p
                ), winners AS (
                    SELECT w,min(p) p FROM votes WHERE position=1 GROUP BY w HAVING count(*)=1
                )
                SELECT w,n.text t FROM winners JOIN usage_name n ON n.id=winners.p
                """, folders) {
                guard let w = r["w"]?.int, let indices = waiting[w] else { continue }
                for i in indices { chats[i].guess = r["t"]?.string }
            }
        }
        return chats
    }
}
