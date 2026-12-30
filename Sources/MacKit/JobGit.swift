import Darwin
import Foundation
import HelperCore
import Synchronization

extension MacEngine: CheckoutLooking {
    // A card opened in the window waits its turn with the looks made for new chats.
    private static let jobGit = DispatchQueue(label: "com.agenthelper.jobgit", qos: .utility)
    nonisolated func askGit<T: Sendable>(_ ask: @escaping @Sendable (GitLook?) -> T) async -> T {
        await withCheckedContinuation { answer in
            Self.jobGit.async {
                let r = GitHubReader(), bins = r.places.bins.filter { !$0.hasPrefix(r.home) }
                let at = GitLook.find(bins, developer: r.developer(), home: r.home).path
                answer.resume(returning: ask(at.map { GitLook(git: $0, home: r.home) }))
            }
        }
    }
    public nonisolated func look(checkout folder: String, since: String?) async -> CheckoutLook? {
        await askGit { $0?.look(checkout: folder, since: since) }
    }
    public nonisolated func files(of commits: [String], in folder: String) async -> [JobCard.Commit] {
        await askGit { $0?.files(of: commits, in: folder) ?? [] }
    }
}

extension GitLook {
    private struct Stamp: Equatable {
        var file: UInt64, seconds: Int, nanos: Int
        init?(_ path: String, _ safe: SafePath) {
            var s = stat()
            guard let p = try? safe.resolve(path), lstat(p, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
            file = UInt64(s.st_ino); seconds = s.st_mtimespec.tv_sec; nanos = s.st_mtimespec.tv_nsec
        }
    }
    /// The settings that git reads for one checkout, as they were. One that comes or goes counts as well.
    private struct Names { var folder: String, home: String, stamps: [Stamp?], filters: [String] }
    private static let recent = Mutex<[Names]>([])
    private func names(in folder: String) -> [String]? {
        let safe = SafePath(home: home)
        guard let dot = try? safe.resolve(folder + "/.git") else { return nil }
        var common = dot, own = dot
        // A linked worktree normally has its own index and shares the main config.
        if let line = WorkFolder.gitFile(folder)?.split(separator: "\n").first, line.hasPrefix("gitdir: ") {
            let p = String(line.dropFirst(8)); own = p.hasPrefix("/") ? p : folder + "/" + p
            common = own.range(of: "/worktrees/", options: .backwards).map { String(own[..<$0.lowerBound]) } ?? own
        }
        let files = [common + "/config", own + "/config.worktree", home + "/.gitconfig", home + "/.config/git/config"], stamps = files.map { Stamp($0, safe) }
        // The main one is always there. Another that is there and cannot be followed, as on a drive that is not looked at, may change unseen.
        let isKnown = stamps[0] != nil && zip(files, stamps).allSatisfy { f, stamp in var s = stat(); return stamp != nil || lstat(f, &s) != 0 }
        if isKnown, let hit = Self.recent.withLock({ list in list.first { $0.folder == folder && $0.home == home && $0.stamps == stamps } }) { return hit.filters }
        guard let out = run(["config", "--list", "--name-only", "-z"], in: folder) else { return nil }
        let filters = Self.filters(out)
        guard filters.count <= 100, !filters.contains(where: { $0.contains("\u{FFFD}") }) else { return nil }
        // An included file has its own time, and which one it is can change with the branch. Those are asked every time.
        let includes = out.split(separator: "\0").contains { let k = $0.lowercased(); return k.hasPrefix("include.") || k.hasPrefix("includeif.") }
        if isKnown, !includes {
            Self.recent.withLock {
                $0.removeAll { $0.folder == folder }; if $0.count >= 64 { $0.removeFirst() }
                $0.append(Names(folder: folder, home: home, stamps: stamps, filters: filters))
            }
        }
        return filters
    }
    private static func complete(_ s: String) -> Bool { (s.utf8.count == 40 || s.utf8.count == 64) && s.allSatisfy(\.isHexDigit) }
    /// With `since`, the checkout was clean when it was looked at there, so every new file that git does not follow yet belongs to the work as well.
    func look(checkout folder: String, since: String?) -> CheckoutLook? {
        let since = since.flatMap { Self.complete($0) ? $0.lowercased() : nil }
        guard let filters = names(in: folder), let out = run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=" + (since == nil ? "normal" : "all"), "--ignore-submodules=all"], in: folder, filters: filters, limit: 5) else { return nil }
        let s = Self.status(out)
        guard s.isNew || s.head.map(Self.complete) == true else { return nil }
        var look = CheckoutLook(head: s.head, branch: s.branch, uncommitted: s.files), unsure: Set<String>? = []
        if !filters.isEmpty, !s.changed.isEmpty {
            look.uncommitted = nil; unsure = nil
            if s.changed.count <= 500, !s.changed.contains(where: { $0.contains("\u{FFFD}") }),
               let attrs = run(["check-attr", "-z", "filter", "--"] + s.changed, in: folder, filters: filters) {
                let kept = Self.filtered(attrs); unsure = Set(kept); look.uncommitted = max(0, s.files - kept.count)
            }
        }
        guard let since, let unsure else { return look }
        // Nobody has counted the lines of a new file. Without one the diff has them all.
        let new = Self.new(out)
        if since == s.head, s.files == new {
            look.files = new; look.added = new == 0 ? 0 : nil; look.removed = 0
        } else if let diff = run(["diff", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "--no-renames", "--ignore-submodules=all", since, "--"], in: folder, filters: filters) {
            var sum = Numstat()
            for line in diff.split(separator: "\0") {
                // Without its filter a file kept elsewhere, as with Git LFS, always looks changed. Whether it is, nobody knows.
                guard let name = sum.count(line), unsure.isEmpty || !unsure.contains(String(name)) else { return look }
            }
            look.files = sum.files + new; look.added = new == 0 ? sum.added : nil; look.removed = sum.removed
        }
        return look
    }
    /// Files that git does not follow yet. The old name of a renamed file stands by itself and may begin with anything.
    private static func new(_ out: String) -> Int {
        var n = 0, skip = false
        for l in out.split(separator: "\0") { if skip { skip = false } else if l.hasPrefix("? ") { n += 1 } else { skip = l.hasPrefix("2 ") } }
        return n
    }

    private struct Numstat {
        var files = 0, added: Int? = 0, removed: Int? = 0
        // Only the first two tabs belong to git. Every other byte up to the zero belongs to the name.
        mutating func count(_ line: Substring) -> Substring? {
            let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count == 3 else { return nil }
            if p[0] == "-", p[1] == "-" { added = nil; removed = nil }
            else if let a = Int(p[0]), let r = Int(p[1]) { added = added.map { $0 + a }; removed = removed.map { $0 + r } }
            else { return nil }
            files += 1; return p[2]
        }
    }
    func files(of commits: [String], in folder: String) -> [JobCard.Commit] {
        let ids = commits.filter { (7...64).contains($0.utf8.count) && $0.allSatisfy(\.isHexDigit) }.prefix(400).map { $0.lowercased() }
        guard !ids.isEmpty, let out = run(["-c", "log.showRoot=true", "log", "--no-walk=unsorted", "--ignore-missing", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-show-signature", "--format=#%H %ct %P"] + ids + ["--"], in: folder, limit: 8) else { return [] }
        var result: [JobCard.Commit] = [], sha: String?, at: Date?, isMerge = false, paths: [String] = [], sum = Numstat()
        func finish() {
            // Git has no list for a merge. That it changed nothing is not said by that.
            if let sha, isMerge { result.append(.init(sha: sha, at: at)) }
            else if let sha { result.append(.init(sha: sha, at: at, files: sum.files, added: sum.added, removed: sum.removed, paths: paths)) }
        }
        for part in out.split(separator: "\0") {
            let line = part.first == "\n" ? part.dropFirst() : part
            if line.first == "#" {
                finish(); sha = nil; paths = []; sum = Numstat()
                let p = line.dropFirst().split(separator: " ")
                // With no known id git can give HEAD instead.
                guard p.count >= 2, Self.complete(String(p[0])), ids.contains(where: { p[0].hasPrefix($0) }) else { continue }
                sha = String(p[0]); isMerge = p.count > 3; at = Double(p[1]).flatMap { (0...4_102_444_800).contains($0) ? Date(timeIntervalSince1970: $0) : nil }
            } else if sha != nil {
                guard let name = sum.count(line) else { sha = nil; continue }
                guard paths.count < 100, !SecretText.found(in: String(name)) else { continue }
                let safe = Text.safe(String(name), max: 240); if !safe.isEmpty { paths.append(safe) }
            }
        }
        finish(); return result
    }
}
