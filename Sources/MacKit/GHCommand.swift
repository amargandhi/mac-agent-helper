import Darwin
import Foundation
import HelperCore

/// Asks GitHub through the person's own `gh`, and only to look: which accounts are signed in, and what the active one may do. No login is ever shown, read or passed on.
/// `gh` can renew a login while it answers. One that is stopped in the middle of that loses the login, so none of these is ever stopped.
struct GHCommand: Sendable {
    var gh: String, home = NSHomeDirectory()
    var launch: @Sendable (String, [String], TimeInterval, [String: String]) -> Abandon.Result = { Abandon.run($0, $1, limit: $2, env: $3, errors: false, leave: true) }
    var loud: @Sendable (String, [String], TimeInterval, [String: String]) -> Abandon.Result = { Abandon.run($0, $1, limit: $2, env: $3, leave: true) }

    var surroundings: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "LANG": "en_GB.UTF-8", "TMPDIR": NSTemporaryDirectory(), "NO_COLOR": "1", "CLICOLOR": "0", "GH_PAGER": "cat", "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
         "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "GH_TELEMETRY": "false", "DO_NOT_TRACK": "1", "GH_BROWSER": "/usr/bin/false", "BROWSER": "/usr/bin/false"]
    }
    private func ask(_ args: [String], _ limit: TimeInterval = 15) -> Abandon.Result { launch(gh, args, limit, surroundings) }

    // MARK: Logins
    func logins(now: Date = Date()) -> GitHubLogins {
        // A newer one renews a login that is about to end unless it is told not to. Older ones do not know the word, and the oldest have no JSON.
        var r = loud(gh, ["auth", "status", "--json", "hosts", "--no-refresh"], 20, surroundings)
        if r.out.contains("unknown flag: --no-refresh") { r = loud(gh, ["auth", "status", "--json", "hosts"], 20, surroundings) }
        if r.out.contains("unknown flag: --json") { r = loud(gh, ["auth", "status"], 20, surroundings); guard !r.timedOut else { return GitHubLogins(gh: .ready, why: .offline) }; let l = Self.words(r.out, now); return l.isEmpty && !r.out.lowercased().contains("not logged in") ? GitHubLogins(gh: .old, why: .oldGH) : Self.sum(l) }
        guard !r.timedOut else { return GitHubLogins(gh: .ready, why: .offline) }
        guard let l = Self.json(r.out, now) else { return GitHubLogins(gh: .unknown, why: .unknown) }
        return Self.sum(l)
    }
    private static func sum(_ l: [GitHubLogin]) -> GitHubLogins {
        let reached = l.contains { $0.state == .works || $0.state == .stopped }
        return GitHubLogins(gh: .ready, logins: l, reached: reached, why: l.isEmpty ? .noLogin : reached ? nil : l.lazy.compactMap(\.why).first ?? .unknown)
    }
    static func json(_ out: String, _ now: Date) -> [GitHubLogin]? {
        struct All: Decodable { struct One: Decodable { var state: String?, error: String?, active: Bool?, host: String?, login: String?, scopes: String? }; var hosts: [String: [One]] }
        guard let from = out.firstIndex(of: "{"), let to = out.lastIndex(of: "}"), from < to, let all = try? JSONDecoder().decode(All.self, from: Data(out[from...to].utf8)) else { return nil }
        return all.hosts.sorted { $0.key < $1.key }.flatMap { h, l in l.compactMap { made(h, $0.login ?? "", $0.active ?? (l.count == 1), $0.state == "success", ($0.state ?? "") + " " + ($0.error ?? ""), $0.scopes, now) } }
    }
    /// What older versions print for a person.
    static func words(_ out: String, _ now: Date) -> [GitHubLogin] {
        var all: [GitHubLogin] = [], host = "", at: (name: String, ok: Bool, active: Bool?, scopes: String?, error: String)?
        func close() { if let a = at, let l = made(host, a.name, a.active ?? true, a.ok, a.error, a.scopes, now) { all.append(l) }; at = nil }
        for l in out.split(separator: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if l.first?.isWhitespace == false, GitHubName.isHost(t) { close(); host = t.lowercased(); continue }
            if let m = t.firstMatch(of: #/Logged in to (\S+) (?:account|as) (\S+)/#) { close(); host = m.1.lowercased(); at = (String(m.2), true, nil, nil, "") }
            else if let m = t.firstMatch(of: #/(?:Failed to log in|Timeout trying to log in) to (\S+) (?:account|as|using token)\s*(\S*)/#) { close(); host = m.1.lowercased(); at = (String(m.2), false, nil, nil, t.contains("Timeout") ? "timeout" : "") }
            else if let m = t.firstMatch(of: #/(\S+): authentication failed/#) { close(); host = m.1.lowercased(); at = ("", false, nil, nil, "") }
            else if let m = t.firstMatch(of: #/Active account: (true|false)/#) { at?.active = m.1 == "true" }
            else if let m = t.firstMatch(of: #/Token scopes: (.*)/#) { at?.scopes = String(m.1).replacing("'", with: "") }
            else if at != nil, let m = t.firstMatch(of: #/(?:Error: )(.*)/#) { at?.error += String(m.1) }
        }
        close(); return all
    }
    private static func made(_ host: String, _ name: String, _ active: Bool, _ ok: Bool, _ error: String, _ scopes: String?, _ now: Date) -> GitHubLogin? {
        let h = host.lowercased(); guard GitHubName.isHost(h) else { return nil }; let name = GitHubName.isAccount(name) ? name : ""
        var l = GitHubLogin(host: h, name: name, active: active, state: .works, at: now)
        if ok {
            let s = Set((scopes ?? "").split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init))
            l.mayPush = s.contains("repo") ? true : s.isEmpty || s.contains("public_repo") ? nil : false
        } else if error.contains("expired") { l.state = .expired; l.why = .loginExpired }
        else if error.contains("HTTP 401") || error.contains("Bad credentials") { l.state = .stopped; l.why = .loginStopped }
        // Older versions call a login wrong whenever GitHub was not reached. Without GitHub's own word it is not known.
        else { l.state = .unknown; let e = error.trimmingCharacters(in: .whitespaces); l.why = isLimit(e) ? .rateLimited : e.isEmpty || e == "error" || e.contains("HTTP 403") ? .unknown : .offline }
        return l
    }
    static func isLimit(_ s: String) -> Bool { s.contains("HTTP 429") || s.lowercased().contains("rate limit") }
    /// GitHub's own word on the active login of a host, for a version that does not give it. Only the number of the answer is looked at.
    func confirm(_ host: String) -> GitHubWhy? {
        let r = ask(["api", "-i", "--hostname", host, "rate_limit"]); switch Self.status(r.out) { case 401: return .loginStopped; case 200..<300: return nil; case 429: return .rateLimited; case 403: return Self.isLimit(r.out) ? .rateLimited : .unknown; default: return .offline }
    }

    // MARK: What the account may do
    func access(_ host: String, _ names: [String]) -> GitHubAnswers {
        let names = Array(names.filter { GitHubName.asked($0)?.host == nil && GitHubName.asked($0) != nil }.prefix(100)); guard !names.isEmpty, GitHubName.isHost(host) else { return GitHubAnswers(why: .unknown) }
        let ask = names.enumerated().map { i, n in let p = n.split(separator: "/"); return "r\(i):repository(owner:\"\(p[0])\",name:\"\(p[1])\"){nameWithOwner viewerPermission isArchived}" }.joined(separator: " ")
        let r = self.ask(["api", "graphql", "-i", "--hostname", host, "-f", "query=query{\(ask)}"], 25)
        return Self.answers(r.out, names)
    }
    static func status(_ out: String) -> Int { out.firstMatch(of: #/^HTTP/[0-9.]+ ([0-9]{3})/#).flatMap { Int($0.1) } ?? 0 }
    /// Why there is no answer in what came back. nil: there is one.
    static func refusal(_ out: String) -> GitHubWhy? {
        switch status(out) { case 200: nil; case 401: .loginStopped; case 429: .rateLimited; case 403: isLimit(out) ? .rateLimited : out.contains("SAML") ? .sso : .unknown; case 0: .offline; default: .unknown }
    }
    /// The headers end at the first empty line. A line there ends in two signs that Swift takes for one letter, so they are made one first.
    static func body<T: Decodable>(_ out: String) -> T? {
        let out = out.replacing("\r\n", with: "\n"); guard let gap = out.firstRange(of: "\n\n"), let from = out[gap.upperBound...].firstIndex(of: "{"), let to = out.lastIndex(of: "}"), from < to else { return nil }; return try? JSONDecoder().decode(T.self, from: Data(out[from...to].utf8))
    }
    static func answers(_ out: String, _ names: [String]) -> GitHubAnswers {
        struct All: Decodable {
            struct Repo: Decodable { var nameWithOwner: String?, viewerPermission: String?, isArchived: Bool? }
            struct Wrong: Decodable { var type: String?, path: [Step]?, message: String? }
            struct Step: Decodable { var name: String?; init(from d: Decoder) throws { name = try? d.singleValueContainer().decode(String.self) } }
            var data: [String: Repo?]?, errors: [Wrong]?
        }
        if let w = refusal(out) { return GitHubAnswers(why: w, stopped: w == .loginStopped) }
        guard let all: All = body(out) else { return GitHubAnswers(why: .unknown) }
        let wrong = all.errors ?? []
        if wrong.contains(where: { $0.type == "RATE_LIMITED" || $0.type == "RATE_LIMIT" }) { return GitHubAnswers(why: .rateLimited) }
        var found: [String: GitHubAnswers.Said] = [:]
        for (i, n) in names.enumerated() {
            let k = "r\(i)", e = wrong.first { $0.path?.first?.name == k }
            if let x = all.data?[k] ?? nil {
                let a: GitHubRepo.Access = switch x.viewerPermission { case "ADMIN", "MAINTAIN", "WRITE": .push; case "TRIAGE", "READ": .read; default: .unknown }
                found[n] = .init(a, archived: x.isArchived, why: a == .unknown ? .unknown : nil, name: x.nameWithOwner.flatMap { $0.lowercased() == n.lowercased() || GitHubName.asked($0) == nil ? nil : $0 })
            } else if e?.type == "NOT_FOUND" { found[n] = .init(.none) }
            else if e?.type == "FORBIDDEN" { found[n] = .init(.unknown, why: e?.message?.contains("SAML") == true ? .sso : .unknown) }
        }
        return found.isEmpty ? GitHubAnswers(why: .unknown) : GitHubAnswers(found: found)
    }

    // MARK: Which gh
    /// `mayScript`: only for tests, which stand one in.
    static func find(_ bins: [String], home: String = NSHomeDirectory(), mayScript: Bool = false) -> (path: String?, state: GitHubMac.Program) {
        let safe = SafePath(home: home); var seen = false
        for b in bins { guard let r = try? safe.resolve(b + "/gh"), Darwin.access(r, X_OK) == 0 else { continue }; seen = true; if mayScript || ToolReader.isProgram(r) { return (r, .ready) } }
        return (nil, seen ? .script : .absent)
    }
}

/// The part of MacKit that the helper asks. Everything waits on threads of its own.
struct GitHubReader: GitHubReading {
    var home = NSHomeDirectory(), places = ToolPlaces(), mayScript = false, most = 120
    var developer: @Sendable () -> String? = { ToolReader().developer(ToolReader()) }
    private static let queue = DispatchQueue(label: "com.agenthelper.github", qos: .utility, attributes: .concurrent)
    func away<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T { await withCheckedContinuation { c in Self.queue.async { c.resume(returning: f()) } } }

    func copies(in folders: [String], known: Set<String>) async -> GitHubFolders {
        let me = self, bins = places.bins.filter { !$0.hasPrefix(home) }
        let (at, state) = await away { GitLook.find(bins, developer: me.developer(), home: me.home) }
        guard let at else { return GitHubFolders(git: state) }
        let git = GitLook(git: at, home: home), all = await away { GitPlaces.find(folders, home: me.home, limit: me.most) }
        // Two repositories at a time: a hostile one can make git use a gigabyte. A folder that hangs costs its own time only.
        typealias One = (at: Int, looks: [(String, GitLook.Look)], ahead: (all: Set<String>, open: Set<String>)?)
        let rows = await withTaskGroup(of: One.self) { g in
            var next = 0, out: [One] = []
            func start() {
                guard next < all.repos.count else { return }; let i = next, tops = all.repos[i].tops; next += 1
                g.addTask { await me.away {
                    let looks = tops.map { ($0, git.look($0, known: known, name: ProjectName.from($0, home: me.home))) }, seen = looks.compactMap { l -> GitLook.Seen? in if case .seen(let s) = l.1 { s } else { nil } }
                    return (i, looks, seen.isEmpty ? nil : git.ahead(seen.compactMap(\.head), in: looks.first { if case .seen = $0.1 { true } else { false } }!.0))
                } }
            }
            for _ in 0..<2 { start() }
            for await x in g { out.append(x); start() }
            return out.sorted { $0.at < $1.at }
        }
        var f = GitHubFolders(git: .ready, notLooked: all.left), sums: [String: (all: Set<String>, open: Set<String>, isRead: Bool)] = [:]
        for r in rows {
            var id: String?
            for (top, l) in r.looks { switch l {
                case .seen(let s): f.found.append(.init(folder: top, host: s.remote.host, name: s.remote.name, way: s.way, copy: s.copy)); id = id ?? GitHubRepo(host: s.remote.host, name: s.remote.name).id
                case .unread: f.notLooked += 1
                case .notGitHub, .noAddress: break
            } }
            if case .noAddress? = r.looks.first?.1 { f.noAddress += 1 }
            // Two copies that were cloned apart can hold the same commits.
            if let id { var s = sums[id] ?? ([], [], true); if let a = r.ahead { s.all.formUnion(a.all); s.open.formUnion(a.open) } else { s.isRead = false }; sums[id] = s; f.whole[id, default: .init()].more += all.repos[r.at].more }
        }
        for (id, s) in sums where s.isRead { f.whole[id]!.unpushed = s.all.count; f.whole[id]!.elsewhere = s.all.subtracting(s.open).count }
        return f
    }
    func logins() async -> GitHubLogins {
        let me = self; return await away {
            let (at, state) = GHCommand.find(me.places.bins, home: me.home, mayScript: me.mayScript); guard let at else { return GitHubLogins(gh: state, why: .noGH) }
            let c = GHCommand(gh: at, home: me.home); var l = c.logins()
            // An older one calls any trouble a wrong login. GitHub is asked itself, once for each server, so that a lost network is never called that.
            for h in Set(l.logins.filter { $0.active && $0.state == .unknown && $0.why == .unknown }.map(\.host)).sorted() {
                let w = c.confirm(h); for i in l.logins.indices where l.logins[i].host == h && l.logins[i].active { if w == .loginStopped { l.logins[i].state = .stopped }; l.logins[i].why = w ?? .unknown }
                if w == .loginStopped { l.reached = true; l.why = nil }
            }
            return l
        }
    }
    func access(host: String, names: [String]) async -> GitHubAnswers {
        let me = self; return await away { GHCommand.find(me.places.bins, home: me.home, mayScript: me.mayScript).path.map { GHCommand(gh: $0, home: me.home).access(host, names) } ?? GitHubAnswers(why: .noGH) }
    }
}
extension MacEngine: GitHubReading {
    public nonisolated func copies(in folders: [String], known: Set<String>) async -> GitHubFolders { await GitHubReader().copies(in: folders, known: known) }
    public nonisolated func logins() async -> GitHubLogins { await GitHubReader().logins() }
    public nonisolated func access(host: String, names: [String]) async -> GitHubAnswers { await GitHubReader().access(host: host, names: names) }
}
