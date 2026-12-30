import Foundation
import HelperCore

/// Runs git in a folder that somebody else may have written. A repository can name programs in its own settings that git then starts: a file watcher, hooks,
/// filters, a pager, the way to reach a server. Two walls: macOS lets this git start no other
/// program, reach no network, write nothing and open neither the person's guarded folders nor other drives. That one holds alone, and without it nothing is run.
/// The settings that name a program are overruled too, as far as they are known by name when git is asked.
struct GitLook: Sendable {
    var git: String, home = NSHomeDirectory()
    var launch: @Sendable (String, [String], TimeInterval, [String: String]) -> Abandon.Result = { Abandon.run($0, $1, limit: $2, group: true, env: $3, errors: false) }

    static let wall = "/usr/bin/sandbox-exec"
    /// Folders git never needs here. A repository can point at any of them.
    static func closed(_ home: String) -> [String] { ["/Volumes", "/Network"] + SafePath.away() + (SafePath.personal + [".ssh", ".config/gh", "Library/Keychains"]).map { home + "/" + $0 } }
    var rules: String {
        func q(_ s: String) -> String { "\"" + s.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
        return "(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (literal \"/dev/null\"))(deny process-exec*)(allow process-exec* (literal \(q(git))))"
            + "(deny file-read* \(Self.closed(home).map { "(subpath \(q($0)))" }.joined(separator: " ")))"
    }
    /// None of the helper's own settings. An empty list of allowed ways means that git fetches nothing, also not a part that a partial copy lacks.
    func surroundings(_ folder: String, filters: [String]) -> [String: String] {
        var set = [("core.fsmonitor", "false"), ("core.hooksPath", "/dev/null"), ("core.pager", "cat"), ("core.sshCommand", "/usr/bin/false"), ("core.gitProxy", ""), ("core.attributesFile", "/dev/null"),
                   ("protocol.allow", "never"), ("safe.bareRepository", "explicit"), ("submodule.recurse", "false"), ("status.submoduleSummary", "false"), ("diff.ignoreSubmodules", "all"), ("gc.auto", "0"), ("maintenance.auto", "false")]
        for f in filters { set += [("filter.\(f).clean", ""), ("filter.\(f).smudge", ""), ("filter.\(f).process", ""), ("filter.\(f).required", "false")] }
        var e = ["PATH": "/usr/bin:/bin", "HOME": home, "LANG": "en_GB.UTF-8", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/false", "SSH_ASKPASS": "/usr/bin/false", "GIT_SSH_COMMAND": "/usr/bin/false",
                 "GIT_ALLOW_PROTOCOL": "", "GIT_NO_LAZY_FETCH": "1", "GIT_PAGER": "cat", "GIT_CEILING_DIRECTORIES": (folder as NSString).deletingLastPathComponent, "GIT_CONFIG_COUNT": "\(set.count)"]
        for (i, x) in set.enumerated() { e["GIT_CONFIG_KEY_\(i)"] = x.0; e["GIT_CONFIG_VALUE_\(i)"] = x.1 }
        return e
    }
    func run(_ args: [String], in folder: String, filters: [String] = [], limit: TimeInterval = 5) -> String? {
        let r = launch(Self.wall, ["-p", rules, git, "-C", folder] + args, limit, surroundings(folder, filters: filters)); return r.ok ? r.out : nil
    }

    // MARK: One folder
    struct Seen: Sendable { var remote: GitHubName.Remote, way: GitHubRepo.Way, copy: GitHubRepo.Copy, head: String? }
    enum Look: Sendable { case seen(Seen), notGitHub, noAddress, unread }
    /// `folder` is the top of a checkout.
    func look(_ folder: String, known: Set<String>, name: String? = nil) -> Look {
        guard let all = run(["remote", "-v"], in: folder) else { return .unread }
        if all.isEmpty { return .noAddress }
        let remotes = Self.remotes(all, known: known); guard !remotes.isEmpty else { return .notGitHub }
        guard let names = run(["config", "--list", "--name-only", "-z"], in: folder) else { return .unread }
        let filters = Self.filters(names); var copy = GitHubRepo.Copy(folder: Text.safe(name ?? (folder as NSString).lastPathComponent, max: 60)), up: String?, head: String?
        // Too many to overrule by name, or a name that is no text and so cannot be overruled. macOS would still start nothing, but what git then says would not be right.
        if filters.count <= 100, !filters.contains(where: { $0.contains("\u{FFFD}") }), let s = run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal", "--ignore-submodules=all"], in: folder, filters: filters, limit: 8) {
            let x = Self.status(s); copy.branch = x.branch; copy.uncommitted = x.files; up = x.upstream; head = x.isNew ? nil : x.head
            if !filters.isEmpty, !x.changed.isEmpty {
                // Without its filter a file kept elsewhere, as with Git LFS, always looks changed.
                let some = Array(x.changed.prefix(500)), kept = run(["check-attr", "-z", "filter", "--"] + some, in: folder, filters: filters).map(Self.filtered)
                if let kept, x.changed.count <= 500 { if !kept.isEmpty { copy.uncommitted = max(0, x.files - kept.count); copy.notCompared = kept.count } } else { copy.uncommitted = nil }
            }
            copy.unpushed = x.isNew ? 0 : run(["rev-list", "--count", "HEAD", "--not", "--remotes"], in: folder).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        // Where a push goes: what is set for the branch, else for the repository, else where the branch comes from.
        let set = Self.settings(run(["config", "-z", "--get-regexp", "^(credential\\..*|remote\\.pushdefault|branch\\..*\\.pushremote)$"], in: folder) ?? ""), named = copy.branch.flatMap { b in set.last { $0.key == "branch.\(b).pushremote" } } ?? set.last { $0.key == "remote.pushdefault" }
        let main = named.flatMap { n in remotes.first { $0.name == n.value } } ?? up.flatMap { u in remotes.first { u.hasPrefix($0.name + "/") } } ?? remotes.first { $0.name == "origin" } ?? remotes[0], r = main.remote
        // One that pushes elsewhere, or to several places at once, is never a plain yes.
        let isClear = (named == nil || named?.value == main.name) && remotes.filter { $0.name == main.name }.count == 1
        return .seen(Seen(remote: r, way: r.ssh ? .ssh : r.hasLogin ? .address : isClear ? Self.way(set, r) : .other, copy: copy, head: head))
    }
    /// Commits that are on no branch of a remote known here, on any branch and in any of the open copies, and those among them that no open copy leads to. Many copies of one repository share them, so they are counted by name.
    func ahead(_ heads: [String], in folder: String) -> (all: Set<String>, open: Set<String>)? {
        let most = 60_000; func list(_ a: [String]) -> Set<String>? { run(["rev-list", "--max-count=\(most)"] + a + heads + ["--not", "--remotes", "--"], in: folder, limit: 8).map { Set($0.split(separator: "\n").map(String.init)) } }
        guard let all = list(["--branches"]), all.count < most, let open = heads.isEmpty ? [] : list([]) else { return nil }; return (all, open)
    }
    /// Where each remote pushes to, after the person's own rewriting of addresses.
    static func remotes(_ out: String, known: Set<String>) -> [(name: String, remote: GitHubName.Remote)] {
        out.split(separator: "\n").compactMap { l in
            guard let tab = l.firstIndex(of: "\t"), let end = l.range(of: " (push)", options: .backwards), end.lowerBound > tab else { return nil }
            return GitHubName.remote(String(l[l.index(after: tab)..<end.lowerBound]), hosts: known).map { (String(l[..<tab]), $0) }
        }
    }
    static func filters(_ names: String) -> [String] {
        Array(Set(names.split(separator: "\0").compactMap { n in guard n.lowercased().hasPrefix("filter."), let dot = n.lastIndex(of: "."), n.index(n.startIndex, offsetBy: 7) < dot else { return nil }; return String(n[n.index(n.startIndex, offsetBy: 7)..<dot]) })).sorted()
    }
    static func filtered(_ out: String) -> [String] {
        let p = out.components(separatedBy: "\0"); return stride(from: 0, to: p.count - 2, by: 3).compactMap { ["unspecified", "unset"].contains(p[$0 + 2]) ? nil : p[$0] }
    }
    static func status(_ out: String) -> (branch: String?, upstream: String?, head: String?, isNew: Bool, files: Int, changed: [String]) {
        var x: (branch: String?, upstream: String?, head: String?, isNew: Bool, files: Int, changed: [String]) = (nil, nil, nil, false, 0, []), skip = false
        for l in out.components(separatedBy: "\0") where !l.isEmpty {
            if skip { skip = false; continue }       // the old name of a renamed file
            if l.hasPrefix("# branch.oid ") { x.isNew = l.hasSuffix("(initial)"); let h = l.dropFirst(13); x.head = h.count >= 40 && h.allSatisfy(\.isHexDigit) ? String(h) : nil }
            else if l.hasPrefix("# branch.head ") { let b = Text.safe(String(l.dropFirst(14)), max: 80); x.branch = b == "(detached)" ? nil : b }
            else if l.hasPrefix("# branch.upstream ") { x.upstream = String(l.dropFirst(18)) }
            else if let c = l.first, "12u?".contains(c) {
                x.files += 1; skip = c == "2"
                // 1 and 2: XY, then a fixed number of fields before the name. Only what differs from the index is compared through a filter.
                let f = l.split(separator: " ", maxSplits: c == "1" ? 8 : 9, omittingEmptySubsequences: false); if c == "1" || c == "2", f.count == (c == "1" ? 9 : 10), f[1].hasSuffix("M") { x.changed.append(String(f.last!)) }
            }
        }
        return x
    }
    static func settings(_ out: String) -> [(key: String, value: String)] { out.split(separator: "\0").map { l in let p = l.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false); return (String(p[0]), p.count > 1 ? String(p[1]) : "") } }
    /// Who git asks for a login, in its own order: an empty one forgets those before it. Only which kind it is comes out. The settings can hold anything, and are not kept.
    static func way(_ set: [(key: String, value: String)], _ r: GitHubName.Remote) -> GitHubRepo.Way {
        var all: [GitHubRepo.Way] = []
        for (k, v) in set where k.hasPrefix("credential.") {
            let word = k.split(separator: ".").last ?? "", url = k == "credential.\(word)" ? "" : String(k.dropFirst(11).dropLast(word.count + 1))
            guard word == "helper" || word == "username", url.isEmpty || fits(url, r) else { continue }; if word == "username" { return .other }       // it asks for one account by name, which may not be the one in use
            let h = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if h.isEmpty { all = [] } else { all.append(h.wholeMatch(of: #/!\s*(?:[A-Za-z0-9_.\/-]*\/)?gh auth git-credential/#) != nil ? .gh : h.hasPrefix("osxkeychain") || h.hasSuffix("git-credential-osxkeychain") ? .keychain : .other) }
        }
        return all.isEmpty ? .other : all.allSatisfy { $0 == .gh } ? .gh : all.contains(.keychain) ? .keychain : .other
    }
    /// A pattern with a star is taken to fit: at worst a yes becomes "likely".
    private static func fits(_ url: String, _ r: GitHubName.Remote) -> Bool {
        if url.contains("*") { return true }; var u = url[...]; if let s = u.range(of: "://") { guard u[..<s.lowerBound].lowercased() == "https" else { return false }; u = u[s.upperBound...] }
        let p = u.split(separator: "/", maxSplits: 1), host = p.first.map { $0.split(separator: "@").last.map { $0.lowercased() } ?? "" } ?? ""; guard host == r.host || host == r.host + ":443" else { return false }
        return p.count < 2 || p[1].isEmpty || (r.name + "/").lowercased().hasPrefix(p[1].lowercased() + "/") || r.name.lowercased() + ".git" == p[1].lowercased()
    }

    // MARK: Which git
    /// Homebrew's, or the one in the chosen developer tools. Never /usr/bin/git: without the tools that one makes macOS offer to install them.
    static func find(_ bins: [String] = ["/opt/homebrew/bin", "/usr/local/bin"], developer: @autoclosure () -> String?, home: String = NSHomeDirectory()) -> (path: String?, state: GitHubMac.Program) {
        let safe = SafePath(home: home); var seen = false
        func program(_ path: String) -> String? {
            guard let r = try? safe.resolve(path), access(r, X_OK) == 0 else { return nil }
            seen = true
            return ToolReader.isProgram(r) ? r : nil
        }
        // Asking for the selected developer folder starts xcode-select. Only the fallback needs it.
        for bin in bins { if let git = program(bin + "/git") { return (git, .ready) } }
        if let dir = developer(), let git = program(dir + "/usr/bin/git") { return (git, .ready) }
        return (nil, seen ? .script : .absent)
    }
}

/// Finds the checkouts these folders are in, by the repository they belong to: one can have hundreds of worktrees, and they must not hide the others.
/// A folder on another drive, or in one that macOS guards, is not touched.
enum GitPlaces {
    struct Repo: Sendable, Equatable { var tops: [String], more = 0 }
    static func find(_ folders: [String], home: String = NSHomeDirectory(), limit: Int, each: Int = 8) -> (repos: [Repo], left: Int) {
        let safe = SafePath(home: home); var out: [Repo] = [], at: [String: Int] = [:], ids: Set<Checkout> = [], left = 0, looked: Set<String> = []
        for f in folders {
            let real: String
            do throws(SafePath.Refusal) { guard let r = try safe.resolve(f) else { continue }; real = r } catch { left += 1; continue }
            guard looked.insert(real).inserted, let c = WorkFolder.checkout(real, home: home), let id = c.id, ids.insert(id).inserted else { continue }
            // A `.git` that is a link may only lead to where the helper may look.
            do throws(SafePath.Refusal) { _ = try safe.resolve(c.folder.path + "/.git") } catch { left += 1; continue }
            let key = c.linked ? shared(c.folder.path) : c.folder.path + "/.git"
            if let i = at[key] { if out[i].tops.count < each { out[i].tops.append(c.folder.path) } else { out[i].more += 1 } }
            else if out.count < limit { at[key] = out.count; out.append(Repo(tops: [c.folder.path])) } else { left += 1 }
        }
        return (out, left)
    }
    /// Where a worktree says its repository is. Only compared, never opened here.
    private static func shared(_ top: String) -> String {
        guard let l = WorkFolder.gitFile(top)?.split(separator: "\n").first, l.hasPrefix("gitdir: ") else { return top }
        let p = l.dropFirst(8), full = URL(fileURLWithPath: p.hasPrefix("/") ? String(p) : top + "/" + p).standardizedFileURL.path; return full.range(of: "/worktrees/", options: .backwards).map { String(full[..<$0.lowerBound]) } ?? full
    }
}
