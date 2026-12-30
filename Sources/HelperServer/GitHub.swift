import Foundation
import HelperCore

/// What this Mac can do on GitHub, kept from one look to the next. The folders are read again when somebody asks; GitHub is asked once a day at most by itself,
/// and when somebody asks and the last answer was a bad one, is over a day old or does not cover what was asked.
actor GitHubDesk {
    /// Only this Mac ever sees `folders`: where the copies of each repository are.
    struct Own: Codable, Sendable { var mac: GitHubMac, folders: [String: [String]] = [:] }
    private let db: Database, reader: (any GitHubReading)?, places: (any WorkFolderListing)?
    private var own: Own?, isLoaded = false, working: Task<Void, Never>?, far: [String: GitHubMac] = [:], one: [String: Date] = [:]      // one: when a single repository was last looked at
    init(db: Database, reader: (any GitHubReading)?, places: (any WorkFolderListing)?) { self.db = db; self.reader = reader; self.places = places }
    static let day: TimeInterval = 86400, mostAsked = 300, mostNoCopy = 50
    nonisolated var canLook: Bool { reader != nil }

    private func mine(_ id: String, _ title: String) async -> Own {
        if !isLoaded { let was = (try? await db.get("github.own")).flatMap { $0 }.flatMap { try? Wire.decoder().decode(Own.self, from: Data($0.utf8)) }; if !isLoaded { own = was; isLoaded = true } }
        var o = own ?? Own(mac: GitHubMac(id: id, title: title)); o.mac.id = id; o.mac.title = title; return o
    }
    func known(_ id: String, _ title: String) async -> GitHubMac { Self.judged(await mine(id, title).mac) }
    private func keep(_ o: Own) async { own = o; try? await db.set("github.own", String(decoding: Wire.encoder().encode(o), as: UTF8.self)) }
    /// What was last heard of another Mac.
    func last(_ id: String) async -> GitHubMac? {
        if far[id] == nil, let t = (try? await db.get("github.peer." + id)) ?? nil, far[id] == nil { far[id] = try? Wire.decoder().decode(GitHubMac.self, from: Data(t.utf8)) }; return far[id]
    }
    /// An answer about one repository goes into what is known of all of them, and the rest is judged again: its login may be another one now.
    func keep(far m: GitHubMac, whole: Bool) async {
        var all = m; if !whole, var was = await last(m.id) { let r = was.repos.filter { o in !m.repos.contains { $0.id == o.id } }, read = was.readAt; was = m; was.repos = r + m.repos; was.readAt = read; all = Self.judged(was) }
        all.saved = nil; far[m.id] = all; try? await db.set("github.peer." + m.id, String(decoding: Wire.encoder().encode(all), as: UTF8.self))
    }
    func forget(but ids: [String]) { far = far.filter { ids.contains($0.key) } }
    static func judged(_ m: GitHubMac) -> GitHubMac { var m = m; for i in m.repos.indices { m.repos[i].judge(m) }; return m }

    struct Want: Sendable { var repo: (host: String?, name: String)?, now = false, byItself = false }
    /// One look at a time. Whoever comes while one is under way waits for it, and then for its own if that is still needed.
    func look(_ id: String, _ title: String, _ want: Want, at: @escaping @Sendable () -> Date = { Date() }) async {
        while let w = working { await w.value }
        let t = Task { await self.work(id, title, want, at()); self.working = nil }; working = t; await t.value
    }
    private func work(_ id: String, _ title: String, _ want: Want, _ now: Date) async {
        guard let reader else { return }; var o = await mine(id, title)
        func age(_ d: Date?) -> TimeInterval { d.map { let a = now.timeIntervalSince($0); return a < 0 ? .infinity : a } ?? .infinity }       // a time still to come is from a clock that was put back
        // The logins first: they say which other servers are GitHub too.
        let isBad = o.mac.gh != .ready || o.mac.why != nil || o.mac.logins.isEmpty || o.mac.logins.contains { $0.active && $0.state != .works }, wait: TimeInterval = o.mac.why == .rateLimited ? 600 : 60
        let due = want.byItself ? age(o.mac.triedAt) >= Self.day : age(o.mac.triedAt) >= Self.day || age(o.mac.triedAt) >= wait && (want.now || isBad); var reached = false
        if due { let l = await reader.logins(); Self.take(l, into: &o.mac, now); o.mac.triedAt = now; reached = l.reached }
        // The folders.
        let hosts = Set(o.mac.logins.map(\.host)), asked = want.repo.map { w in o.mac.repos.first { Self.isSame($0, w) }?.id } ?? nil
        if let asked, !want.byItself, age(o.mac.readAt) < 6 * 3600, let some = o.folders[asked], !some.isEmpty {
            if min(age(one[asked]), age(o.mac.readAt)) > (want.now ? 15 : 60) { one[asked] = now; Self.put(await reader.copies(in: some, known: hosts), into: &o, only: asked) }
        } else if want.byItself || age(o.mac.readAt) > (want.now ? 15 : 300) {
            let folders = await places?.workFolders(days: 120, limit: 1500) ?? []
            Self.put(await reader.copies(in: folders, known: hosts), into: &o, only: nil); o.mac.readAt = now
        }
        // What the accounts may do: all of them after the logins were asked, else only one that was never asked about, such as one cloned since.
        let names = reached ? o.mac.repos : o.mac.why != nil ? [] : o.mac.repos.filter { $0.access == .unknown && $0.at == nil && $0.why == nil }
        if !names.isEmpty { await ask(reader, &o.mac, names.map(\.id), now, onlyNow: reached) }
        if o.mac.why == nil, let r = want.repo, !o.mac.repos.contains(where: { Self.isSame($0, r) }), let host = r.host ?? o.mac.logins.first(where: \.active)?.host, o.mac.logins.contains(where: { $0.host == host && $0.state == .works }) {
            // No copy here. Whether its account may push is still worth knowing before work is sent.
            let n = GitHubRepo(host: host, name: r.name); o.mac.repos.append(n); await ask(reader, &o.mac, [n.id], now, onlyNow: false)
        }
        await keep(o)
    }
    static func isSame(_ r: GitHubRepo, _ w: (host: String?, name: String)) -> Bool { [r.name.lowercased(), r.nameNow?.lowercased()].contains(w.name.lowercased()) && (w.host == nil || r.host == w.host) }

    /// `only`: one repository was looked at. The others stay as they were.
    static func put(_ f: GitHubFolders, into o: inout Own, only: String?) {
        o.mac.git = f.git; guard f.git == .ready else { return }
        let old = Dictionary(o.mac.repos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }); var new: [GitHubRepo] = [], at: [String: Int] = [:], folders: [String: [String]] = [:]
        for x in f.found {
            var r = GitHubRepo(host: x.host, name: x.name)
            if let i = at[r.id] { new[i].copies.append(x.copy); if new[i].way == .gh { new[i].way = x.way } }         // one that signs in otherwise takes the plain yes away
            else { if let was = old[r.id] { r = was; r.name = x.name }; r.copies = [x.copy]; r.way = x.way; let w = f.whole[r.id]; r.unpushed = w?.unpushed; r.elsewhere = w?.elsewhere; if only == nil { r.moreCopies = w.flatMap { $0.more > 0 ? $0.more : nil } }; at[r.id] = new.count; new.append(r) }
            folders[r.id, default: []].append(x.folder)
        }
        func bare(_ r: GitHubRepo) -> GitHubRepo { var r = r; r.copies = []; r.moreCopies = nil; r.unpushed = nil; r.elsewhere = nil; r.way = nil; return r }
        if let only {
            for i in o.mac.repos.indices where o.mac.repos[i].id == only { o.mac.repos[i] = new.first { $0.id == only } ?? bare(o.mac.repos[i]) }
            for r in new where r.id != only && old[r.id] == nil { o.mac.repos.append(r); o.folders[r.id] = folders[r.id] }       // the folder has another remote now
            o.folders[only] = folders[only] ?? []; return
        }
        // Ones somebody asked about that have no copy here, the latest few.
        new += o.mac.repos.filter { at[$0.id] == nil && $0.at != nil }.sorted { $0.at! > $1.at! }.prefix(mostNoCopy).map(bare)
        o.mac.repos = new; o.folders = folders; o.mac.notLooked = f.notLooked > 0 ? f.notLooked : nil; o.mac.noAddress = f.noAddress > 0 ? f.noAddress : nil
    }
    /// A login that could not be asked about keeps what was last known of it, with its date.
    static func take(_ l: GitHubLogins, into m: inout GitHubMac, _ now: Date) {
        m.gh = l.gh; m.why = l.why ?? l.logins.first { $0.active && $0.state == .unknown }?.why; guard l.gh == .ready else { if l.gh == .absent { m.logins = [] }; return }
        guard !l.logins.isEmpty || l.why == .noLogin else { return }
        let old = m.logins
        m.logins = l.logins.map { n in
            guard n.state == .unknown, let was = old.first(where: { $0.host == n.host && $0.name == n.name }), was.state != .unknown else { var n = n; n.at = now; return n }
            var w = was; w.active = n.active; return w
        }
        if l.reached { m.checkedAt = now }
        // What another account was allowed says nothing about this one.
        for i in m.repos.indices { let a = m.logins.first { $0.host == m.repos[i].host && $0.active }?.name; if let was = m.repos[i].account, let a, was != a { m.repos[i].access = .unknown; m.repos[i].at = nil; m.repos[i].why = nil; m.repos[i].archived = nil; m.repos[i].account = nil } }
    }
    private func ask(_ reader: any GitHubReading, _ m: inout GitHubMac, _ ids: [String], _ now: Date, onlyNow: Bool) async {
        var left = Self.mostAsked
        for l in m.logins where l.active && l.state == .works && (!onlyNow || l.at == now) {      // not a server that just did not answer
            let some = m.repos.indices.filter { m.repos[$0].host == l.host && ids.contains(m.repos[$0].id) }
            for start in stride(from: 0, to: min(left, some.count), by: 100) {
                let part = Array(some[start..<min(start + 100, some.count, left)]), a = await reader.access(host: l.host, names: part.map { m.repos[$0].name })
                if a.stopped, let i = m.logins.firstIndex(of: l) { m.logins[i].state = .stopped; m.logins[i].why = .loginStopped; m.logins[i].at = now; break }
                guard let found = a.found else { m.why = a.why ?? .unknown; m.triedAt = now; break }
                for i in part { m.repos[i].account = l.name; if let s = found[m.repos[i].name] { m.repos[i].access = s.access; m.repos[i].archived = s.archived; m.repos[i].nameNow = s.name; m.repos[i].why = s.why; m.repos[i].at = now } else { m.repos[i].access = .unknown; m.repos[i].why = .unknown } }
            }
            left -= min(left, some.count)
        }
    }
}

extension Router {
    func showGitHub() async { let c = await ctx.config.value, m = await github.known(c.macID, c.macTitle); if m.triedAt != nil { await hub.set(github: Self.canGitHub(m)) } }
    /// By itself: this Mac's folders and logins, once a day, and only while it is online.
    func lookAtGitHub(now: Date = Date()) async {
        guard github.canLook, await hub.network.value?.online == true else { return }
        let c = await ctx.config.value, was = await github.known(c.macID, c.macTitle)
        if was.triedAt.map({ now.timeIntervalSince($0) >= GitHubDesk.day || $0 > now }) ?? true { await github.look(c.macID, c.macTitle, .init(byItself: true)) }
        await hub.set(github: Self.canGitHub(await github.known(c.macID, c.macTitle)))
        await github.forget(but: c.peers.map(\.id)); let keep = c.peers.map { "github.peer." + $0.id }       // a Mac that was taken off the list is forgotten
        for r in (try? await ctx.db.run("SELECT k FROM kv WHERE k>='github.peer.' AND k<'github.peer/'")) ?? [] { if let k = r["k"]?.string, !keep.contains(k) { _ = try? await ctx.db.run("DELETE FROM kv WHERE k=?", [.text(k)]) } }
    }
    struct GitHubAsked: Sendable { var repo: (host: String?, name: String)?, now = false }
    static func githubAsked(_ args: Args) throws -> GitHubAsked {
        guard let s = try args.text("repo", max: 400) else { return GitHubAsked(now: try args.flag("now") ?? false) }
        guard let r = GitHubName.asked(s) else { throw Failure(.usage, "\(Say.quote(s, max: 60)) is not a repository.", fix: "MacAgentHelper github owner/repo") }
        return GitHubAsked(repo: r, now: try args.flag("now") ?? false)
    }
    /// This Mac answers for itself. The others are asked at the same time, and one that does not answer is shown as it was last known.
    func github(_ args: Args, _ who: Who) async throws -> Answer {
        let ask = try Self.githubAsked(args), c = await ctx.config.value
        // For a screen: what is known already, at once. Nobody is asked.
        if try args.flag("known") == true { var macs = [await github.known(c.macID, c.macTitle)]; if who.viaPeer == nil { for p in c.peers { if let m = await lastGitHub(p) { macs.append(m) } } }; return Self.githubAnswer(macs, silent: [], asked: nil, alone: false) }
        let alone = try who.viaPeer != nil || args.flag("local") == true
        async let me = ownGitHub(ask, c, wait: alone ? 11 : 13)
        let far = alone ? ([], []) : await farGitHub(ask, c.peers)
        var macs = [await me] + far.0; if let r = ask.repo { for i in macs.indices { macs[i].repos = macs[i].repos.filter { GitHubDesk.isSame($0, r) } } }
        return Self.githubAnswer(macs, silent: far.1, asked: ask.repo, alone: alone)
    }
    func ownGitHub(_ ask: GitHubAsked, _ c: Config, wait: Double) async -> GitHubMac {
        let g = github, isDone = (try? await within(wait, on: Lanes.work) { await g.look(c.macID, c.macTitle, .init(repo: ask.repo, now: ask.now)); return true }) ?? false      // one that takes longer goes on, and the next question has it
        var m = await g.known(c.macID, c.macTitle); await hub.set(github: Self.canGitHub(m)); if !isDone { m.saved = true }; return m
    }
    struct Silent: Sendable { var id: String, title: String, isOlder: Bool }
    /// What was last heard of the others, without asking.
    func lastGitHub(_ p: PeerSpec) async -> GitHubMac? {
        guard var m = await github.last(p.id) else { return nil }
        m.id = p.id; m.title = p.title; m.saved = true; return m
    }
    private func farGitHub(_ ask: GitHubAsked, _ peers: [PeerSpec]) async -> ([GitHubMac], [Silent]) {
        var args: Args = ["local": true]; if let r = ask.repo { args["repo"] = .string((r.host.map { $0 + "/" } ?? "") + r.name) }; if ask.now { args["now"] = true }
        let got = await withTaskGroup(of: (Int, GitHubMac?, Silent?).self) { g in
            for (i, p) in peers.enumerated() { g.addTask { [s, args] in
                do {
                    let a = try await within(14) { try await s.sync.call(peer: p.id, verb: "github", args: args, caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 13) }; if let e = a.error { throw e }
                    guard let d = a.data?["macs"], var m = try Wire.decode([GitHubMac].self, from: d).first else { throw Failure(.failed, "") }
                    m = Self.clean(m); m.id = p.id; m.title = p.title; await self.github.keep(far: m, whole: ask.repo == nil); return (i, m, nil)
                } catch { return (i, await self.lastGitHub(p), Silent(id: p.id, title: p.title, isOlder: (error as? Failure)?.code == .usage)) }
            } }
            return await g.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }
        }
        return (got.compactMap(\.1), got.compactMap(\.2))
    }
    /// Names from another Mac stand in answers and in a command the person is to run, so only what could be a name stays.
    static func clean(_ m: GitHubMac) -> GitHubMac {
        var m = m; m.logins = m.logins.filter { GitHubName.isHost($0.host) }.prefix(20).map { var l = $0; if !GitHubName.isAccount(l.name) { l.name = "" }; return l }
        m.repos = m.repos.filter { GitHubName.isHost($0.host) && ($0.nameNow == nil || GitHubName.asked($0.nameNow!)?.host == nil && GitHubName.asked($0.nameNow!) != nil) && GitHubName.asked($0.name)?.host == nil && GitHubName.asked($0.name) != nil }.prefix(1000).map { r in
            var r = r; if let a = r.account, !GitHubName.isAccount(a) { r.account = nil }; r.copies = r.copies.prefix(200).map { var c = $0; c.folder = Text.safe(c.folder, max: 60); c.branch = c.branch.map { Text.safe($0, max: 80) }; return c }; return r
        }
        return m
    }
}
extension Hub { func set(github v: [CanCheck]) { if v != github { github = v } } }
