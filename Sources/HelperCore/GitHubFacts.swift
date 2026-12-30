import Foundation

/// What one Mac can do on GitHub, found with the person's own `git` and `gh`. It holds no login, no key and no folder's path.
/// Repository and account names go only between the owner's Macs. They are never in facts.json, the log or a note in iCloud.
public struct GitHubMac: Codable, Sendable, Hashable, Identifiable {
    /// `script`: a wrapper stands in its place, which is never started. `unknown`: it gave no answer that could be read.
    public enum Program: String, Codable, Sendable { case ready, absent, old, script, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var id: String, title: String
    public var git: Program = .unknown, gh: Program = .unknown
    public var logins: [GitHubLogin] = [], repos: [GitHubRepo] = []
    public var readAt: Date?              // when the folders were last looked at
    public var checkedAt: Date?           // when GitHub last answered
    public var triedAt: Date?             // when it was last asked, whether it answered or not
    public var why: GitHubWhy?            // why GitHub gave no answer then
    public var notLooked: Int?            // folders that were left out: on another drive, in a folder macOS guards, gone, or too many
    public var noAddress: Int?            // repositories without any remote: nothing in them was ever pushed
    public var saved: Bool?               // the Mac did not answer now. This is what it said last
    public init(id: String, title: String) { self.id = id; self.title = title }
}
public struct GitHubLogin: Codable, Sendable, Hashable {
    /// `stopped`: GitHub itself refused it. `expired`: its time has run out, and `gh` renews it when somebody next uses it.
    public enum State: String, Codable, Sendable { case works, stopped, expired, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var host: String, name: String, active: Bool, state: State
    public var at: Date?                  // when `state` was seen
    public var why: GitHubWhy?
    public var mayPush: Bool?             // whether the login itself may write code. nil: GitHub did not say, as for a login limited to some repositories
    public init(host: String, name: String, active: Bool, state: State, at: Date? = nil, why: GitHubWhy? = nil, mayPush: Bool? = nil) { self.host = host; self.name = name; self.active = active; self.state = state; self.at = at; self.why = why; self.mayPush = mayPush }
    /// The one command the person runs. Nobody runs it for them.
    public var fix: String? { guard GitHubName.isHost(host) else { return nil }; return switch state { case .stopped: "gh auth login --hostname \(host)"; case .expired: "gh auth status --hostname \(host)"; default: nil } }
}
/// Why something is not a plain yes.
public enum GitHubWhy: String, Codable, Sendable {
    case noGH, oldGH, noLogin, loginStopped, loginExpired, offline, rateLimited, sso, noScope, scopeUnknown, archived, readOnly, noAccess, otherLogin, noCopy, notAsked, noGit, unknown
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
}
public struct GitHubRepo: Codable, Sendable, Hashable, Identifiable {
    /// What GitHub says the account may do. `none`: GitHub says that there is no such repository for this account, which is all it ever says.
    public enum Access: String, Codable, Sendable { case push, read, none, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    /// How git signs in when it pushes from here. Only `gh` is the account above.
    public enum Way: String, Codable, Sendable { case gh, keychain, ssh, address, other
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .other } }
    /// `likely`: the account may push, but git here signs in some other way, or there is no copy here yet. Nothing was tried.
    public enum Push: String, Codable, Sendable { case yes, likely, no, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public struct Copy: Codable, Sendable, Hashable {
        public var folder: String         // its name only
        public var branch: String?        // nil: no branch is checked out
        public var uncommitted: Int?, unpushed: Int?       // files changed or new; commits that are on no branch of the remote known here. nil: not read
        public var notCompared: Int?      // changed files that only the repository's own program could compare. It was not started
        public init(folder: String, branch: String? = nil, uncommitted: Int? = nil, unpushed: Int? = nil, notCompared: Int? = nil) { self.folder = folder; self.branch = branch; self.uncommitted = uncommitted; self.unpushed = unpushed; self.notCompared = notCompared }
    }
    public var host: String, name: String // "github.com", "owner/repo", as git here has it
    public var nameNow: String?           // GitHub's own name for it, when it was renamed or moved since. The old one still leads there
    public var account: String?           // the account in `gh` that was asked
    public var access: Access = .unknown, why: GitHubWhy?
    public var archived: Bool?
    public var at: Date?                  // when GitHub said so
    public var way: Way?                  // nil: no copy here
    public var push: Push = .unknown, pushWhy: GitHubWhy?
    public var copies: [Copy] = [], moreCopies: Int?         // the newest eight, and how many more chats worked in
    public var unpushed: Int?, elsewhere: Int?       // commits of all its branches here, each counted once, and how many of them are on no branch that is open. nil: not read
    public var id: String { host.lowercased() + "/" + name.lowercased() }
    public init(host: String, name: String) { self.host = host; self.name = name }
    /// Loose work here: files not committed, and commits that were not sent.
    public var isLoose: Bool { (unpushed ?? 0) > 0 || copies.contains { ($0.uncommitted ?? 0) + ($0.unpushed ?? 0) > 0 } }
    /// An older version only says it for each copy. With one copy that is the same; with more the same commit may stand in several.
    public var commits: Int? { unpushed ?? (copies.count == 1 ? copies[0].unpushed : copies.compactMap(\.unpushed).max()) }

    /// Joins what GitHub allows with how git signs in here. A plain yes is only said when both are the same login.
    public mutating func judge(_ mac: GitHubMac) {
        let login = mac.logins.first { $0.host == host && $0.active }
        // git with a login of its own may do more or less than the account that was asked.
        func other(_ p: Push, _ w: GitHubWhy) { if way == nil || way == .gh { push = p; pushWhy = w } else { push = .unknown; pushWhy = w } }
        let asked = account; account = login?.name ?? account
        guard mac.gh == .ready else { push = .unknown; pushWhy = mac.gh == .old ? .oldGH : mac.gh == .unknown ? .notAsked : .noGH; return }
        guard mac.git == .ready else { push = .unknown; pushWhy = .noGit; return }
        guard let login else {
            // An empty list is only "not signed in" when gh said so.
            if mac.logins.contains(where: { $0.host == host }) || mac.logins.isEmpty && mac.why != .noLogin { push = .unknown; pushWhy = mac.why ?? .notAsked; return }
            return other(.no, .noLogin)
        }
        switch login.state {
        case .stopped: return other(.no, .loginStopped)
        case .expired: push = .unknown; pushWhy = .loginExpired; return
        case .unknown where access == .unknown: push = .unknown; pushWhy = why ?? login.why ?? mac.why ?? .notAsked; return
        default: break
        }
        if let asked, access != .unknown, asked != login.name { access = .unknown; at = nil; archived = nil; push = .unknown; pushWhy = .notAsked; return }      // that was another account's
        if archived == true, access != .none, access != .unknown { push = .no; pushWhy = .archived; return }
        switch access {
        case .unknown: push = .unknown; pushWhy = why ?? .notAsked
        case .none: other(.no, .noAccess)
        case .read: other(.no, .readOnly)
        case .push:
            if archived == nil { push = .unknown; pushWhy = .unknown; return }
            if login.mayPush == false { return other(.no, .noScope) }
            if way == nil { push = .likely; pushWhy = .noCopy } else if way != .gh { push = .likely; pushWhy = .otherLogin }
            else if login.mayPush == nil { push = .unknown; pushWhy = .scopeUnknown } else { push = .yes; pushWhy = nil }
        }
    }
}

/// Reads "owner/repo" and the address of a remote. A login in an address is dropped here and goes no further.
public enum GitHubName {
    static let letters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
    static func isPart(_ s: some StringProtocol, _ most: Int = 100) -> Bool { (1...most).contains(s.utf8.count) && s != "." && s != ".." && s.first != "-" && s.allSatisfy(letters.contains) }
    public static func isHost(_ s: String) -> Bool { s.contains(".") && s.first != "." && s.first != "-" && !s.contains("..") && (4...253).contains(s.utf8.count) && s.allSatisfy { letters.contains($0) && $0 != "_" } }
    public static func isAccount(_ s: String) -> Bool { isPart(s) }
    public struct Remote: Equatable, Sendable { public var host: String, name: String, ssh: Bool, hasLogin: Bool }

    /// `hosts`: GitHub servers `gh` is signed in to. nil: not GitHub, or not an address this can read.
    public static func remote(_ url: String, hosts: Set<String> = []) -> Remote? {
        guard url.utf8.count <= 1000 else { return nil }
        var rest = Substring(url), ssh = false, login = false
        if let r = rest.range(of: "://") {
            let kind = rest[..<r.lowerBound].lowercased(); guard ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(kind) else { return nil }
            ssh = kind.contains("ssh"); rest = rest[r.upperBound...]; guard let slash = rest.firstIndex(of: "/") else { return nil }
            var place = rest[..<slash]; if let at = place.lastIndex(of: "@") { login = !ssh; place = place[place.index(after: at)...] }
            if let c = place.lastIndex(of: ":") { place = place[..<c] }
            return made(String(place), rest[rest.index(after: slash)...], ssh, login, hosts)
        }
        // git@github.com:owner/repo, the short form of ssh.
        guard let c = rest.firstIndex(of: ":"), !rest[..<c].contains("/") else { return nil }; ssh = true
        var place = rest[..<c]; if let at = place.lastIndex(of: "@") { place = place[place.index(after: at)...] }; rest = rest[rest.index(after: c)...]
        return made(String(place), rest, ssh, false, hosts)
    }
    private static func made(_ host: String, _ path: Substring, _ ssh: Bool, _ login: Bool, _ hosts: Set<String>) -> Remote? {
        var h = host.lowercased(); if h == "ssh.github.com" || h == "www.github.com" || ssh && h.hasPrefix("github.com-") { h = "github.com" }      // the last is the usual name for a second account in ssh's settings
        guard isHost(h), h == "github.com" || h.hasSuffix(".ghe.com") || h.hasPrefix("github.") && !h.hasPrefix("github.com.") || hosts.contains(h), let n = name(path) else { return nil }
        return Remote(host: h, name: n, ssh: ssh, hasLogin: login)
    }
    private static func name(_ path: Substring) -> String? {
        let p = path.split(separator: "/", omittingEmptySubsequences: true); guard p.count == 2 else { return nil }
        let r = p[1].lowercased().hasSuffix(".git") ? p[1].dropLast(4) : p[1]; return isPart(p[0]) && isPart(r) ? "\(p[0])/\(r)" : nil
    }
    /// What somebody typed: owner/repo, host/owner/repo or an address. Host nil: not said.
    public static func asked(_ s: String) -> (host: String?, name: String)? {
        let s = s.trimmingCharacters(in: .whitespaces); if s.contains(":") { return remote(s).map { ($0.host, $0.name) } }
        let p = s.split(separator: "/", omittingEmptySubsequences: false)
        if p.count == 3, isHost(String(p[0])), let n = name(p[1] + "/" + p[2]) { return (p[0].lowercased(), n) }
        return p.count == 2 ? name(s[...]).map { (nil, $0) } : nil
    }
}

/// What the helper asks of the kit. Every one of these only looks.
public protocol GitHubReading: Sendable {
    /// Looks in these folders, the newest first. `known`: servers `gh` is signed in to.
    func copies(in folders: [String], known: Set<String>) async -> GitHubFolders
    /// Which accounts are signed in, and whether GitHub takes each login now. One question for each account.
    func logins() async -> GitHubLogins
    /// What the active account of `host` may do. One question for up to 100 names. nil in `found`: no answer about any.
    func access(host: String, names: [String]) async -> GitHubAnswers
}
public struct GitHubFolders: Sendable { public var git: GitHubMac.Program, found: [Found], notLooked: Int
    public var noAddress = 0, whole: [String: Whole] = [:]      // whole: of each repository, by `GitHubRepo.id`
    public struct Whole: Sendable, Equatable { public var unpushed: Int?, elsewhere: Int?, more: Int; public init(unpushed: Int? = nil, elsewhere: Int? = nil, more: Int = 0) { self.unpushed = unpushed; self.elsewhere = elsewhere; self.more = more } }
    public struct Found: Sendable { public var folder: String, host: String, name: String, way: GitHubRepo.Way, copy: GitHubRepo.Copy
        public init(folder: String, host: String, name: String, way: GitHubRepo.Way, copy: GitHubRepo.Copy) { self.folder = folder; self.host = host; self.name = name; self.way = way; self.copy = copy } }
    public init(git: GitHubMac.Program, found: [Found] = [], notLooked: Int = 0) { self.git = git; self.found = found; self.notLooked = notLooked } }
public struct GitHubLogins: Sendable { public var gh: GitHubMac.Program, logins: [GitHubLogin], reached: Bool, why: GitHubWhy?
    public init(gh: GitHubMac.Program, logins: [GitHubLogin] = [], reached: Bool = false, why: GitHubWhy? = nil) { self.gh = gh; self.logins = logins; self.reached = reached; self.why = why } }
public struct GitHubAnswers: Sendable { public var found: [String: Said]?, why: GitHubWhy?, stopped = false      // by the name as it was asked. stopped: GitHub refused the login itself
    public struct Said: Sendable, Equatable { public var access: GitHubRepo.Access, archived: Bool?, why: GitHubWhy?, name: String?       // name: GitHub's own, when it is another one
        public init(_ access: GitHubRepo.Access, archived: Bool? = nil, why: GitHubWhy? = nil, name: String? = nil) { self.access = access; self.archived = archived; self.why = why; self.name = name } }
    public init(found: [String: Said]? = nil, why: GitHubWhy? = nil, stopped: Bool = false) { self.found = found; self.why = why; self.stopped = stopped } }
/// Folders that chats on this Mac ran in, the newest first. They stay on this Mac.
public protocol WorkFolderListing: Sendable { func workFolders(days: Double, limit: Int) async -> [String] }
