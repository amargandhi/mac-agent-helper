import Foundation
import HelperCore

/// Paths that lead nowhere, conflicting roles, copies, and what loads each time.
extension SetupScan {
    private static let ends: Set = ["md", "json", "js", "mjs", "cjs", "ts", "tsx", "py", "sh", "zsh", "swift", "toml", "yaml", "yml", "txt", "html", "css", "rs", "go", "plist", "sql"]
    private static let made: Set = ["node_modules", "build", "dist", "out", "tmp", "scratch", "cache", "artifacts", "results", "output", "outputs", "coverage", "target", "logs", ".build", "generated", "worktrees", "secrets"]
    /// Words for something that is not there yet, is made by the step, has gone, or is an example.
    private static let notYet = ["creat", "write ", "writes", "written to", "generat", "output", "save", "will ", "would", "used to", "formerly", "was ", "were ", "old ", "older", "removed", "deleted", "moved", "renamed", "if it exists", "if present", "if there", "when present", "optional", "example", "e.g.", "such as", "for instance", "never ", "don't add", "do not add", "→", "->", "not committed", "gitignore", "ignored", "does not exist", "doesn't exist", "no longer", "missing", "neither ", "when `", "ln -s", "mkdir", "git clone", "cp ", "any ", "each ", "new "]

    func paths(_ l: String, _ code: [String], _ x: SetupFile, _ n: Int, _ fenced: Bool, _ notChecked: inout Int) -> [SetupFinding] {
        var tokens: [String] = []
        for c in code { let w = c.split(separator: " ").map(String.init); if w.count == 1, !fenced { tokens.append(c) } else { tokens += w.filter { t in ["~/", "/Users/", "/Volumes/"].contains(where: t.hasPrefix) } } }
        if !fenced { var rest = l[...]; while let a = rest.range(of: "]("), let b = rest[a.upperBound...].firstIndex(of: ")") { tokens.append(String(rest[a.upperBound..<b])); rest = rest[rest.index(after: b)...] } }
        guard !tokens.isEmpty else { return [] }
        var out: [SetupFinding] = [], seen: Set<String> = []; let low = l.lowercased(), excused = Self.notYet.contains(where: low.contains)
        func add(_ g: SetupFinding.Group, _ t: String, _ why: String) { out.append(make(g, .path, x.path, n, t, why, file: x)) }
        for raw in tokens {
            guard let t = Self.path(raw), seen.insert(t).inserted else { continue }
            let parts = t.split(separator: "/").map(String.init)
            if t.hasPrefix("/Volumes/") {
                if let drives, parts.count > 1, !drives.contains(parts[1]) { add(.info, t, "Drive not connected, so this was not checked.") } else { notChecked += 1 }
                continue
            }
            if t.hasPrefix("~/") || t.hasPrefix("/") {
                let p = places.full(t); guard p.hasPrefix(places.home + "/") else { continue }      // system paths, addresses on a site, and other Macs
                switch eyes.there(p) { case .unknown: notChecked += 1; case .no: if !excused { add(.breaks, t, "Path not found on this Mac.") }; default: break }
                continue
            }
            guard x.project != nil || x.role == .skill || x.role == .skillPart else { continue }           // relative to whichever project is open
            let folder = t.hasSuffix("/"), rel = t.hasPrefix("./") ? String(t.dropFirst(2)) : t; guard folder || Self.ends.contains((t as NSString).pathExtension.lowercased()) else { continue }
            let bases = self.bases(x), seenAt = bases.map { eyes.there($0 + "/" + rel) }
            if seenAt.contains(.file) || seenAt.contains(.folder) || !rel.hasPrefix("..") && found(rel, in: bases) != nil { continue }
            if !eyes.going || seenAt.contains(.unknown) { notChecked += 1; continue }      // it may be behind a link or in a folder this scan leaves alone
            // Reported only on known ground: the path starts somewhere real, or the rest of it is found under another folder.
            let first = String(rel.split(separator: "/").first ?? ""), tail = rel.split(separator: "/").dropFirst().joined(separator: "/")
            let moved = tail.contains("/") ? found(tail, in: bases) : nil
            if let moved { if !l.contains(places.shown(moved)) { add(.breaks, t, "Not found. Possible location: \(places.shown(moved)).") } }
            else if !excused, !folder, first == ".." || bases.contains(where: { eyes.there($0 + "/" + first) == .folder }) { add(x.role == .skillPart ? .info : .breaks, t, "Not found from this file or its project.") }
        }
        return out
    }
    /// A path as written, tidied. Nil for placeholders, patterns, addresses and folders a step makes.
    static func path(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'(),;"))
        if let h = t.firstIndex(of: "#") { t = String(t[..<h]) }
        if let c = t.lastIndex(of: ":"), t[t.index(after: c)...].allSatisfy({ $0.isNumber || $0 == "-" }) { t = String(t[..<c]) }
        if t.hasSuffix("."), !t.hasSuffix("..") { t = String(t.dropLast()) }
        guard t.contains("/"), t.count > 3, !t.contains("://"), !t.hasPrefix("-"), !t.contains(where: { "<>{}[]*$|\\…@?=+,%&".contains($0) }), !["...", "YYYY", "XX", "NN", "path/to", "/foo", "/bar", "example"].contains(where: t.contains) else { return nil }
        let placeholder = t.split(separator: "/").contains { c in made.contains(String(c)) || c.count > 2 && !c.contains(".") && c.allSatisfy { $0.isUppercase || $0 == "_" || $0 == "-" } }
        return placeholder ? nil : t
    }
    /// The same path in one of these folders, or one folder further in.
    private func found(_ tail: String, in bases: [String]) -> String? {
        for b in bases {
            let inside = (eyes.list(b) ?? []).filter { $0.folder && !$0.name.hasPrefix(".") }.prefix(80).map { b + "/" + $0.name }
            for d in [b] + inside where [.file, .folder].contains(eyes.there(d + "/" + tail)) { return d + "/" + tail }
        }
        return nil
    }
    /// The file's own folder, then each folder above it inside the projects folder.
    private func bases(_ x: SetupFile) -> [String] {
        var o: [String] = []; let stops = Set((root == nil ? places.work : [(root! as NSString).deletingLastPathComponent]) + [places.home])
        for p in [x.path, eyes.allowed(x.path).real ?? x.path] {
            var d = (p as NSString).deletingLastPathComponent
            if x.project == nil { o += x.role == .skillPart ? [d, (d as NSString).deletingLastPathComponent] : [d]; continue }
            while !stops.contains(d), d.count > places.home.count { if !o.contains(d) { o.append(d) }; d = (d as NSString).deletingLastPathComponent }
        }
        return o
    }

    // MARK: Between projects
    func conflicts(_ claims: [RoleClaim]) -> [SetupFinding] {
        var out: [SetupFinding] = []
        // From the ids in the files. The price list's own names are somebody else's text.
        func label(_ ids: some Sequence<String>) -> String { Array(Set(ids)).sorted().map { id in id.hasPrefix("gpt-") ? "GPT-" + id.dropFirst(4) : id.contains("-") ? id : id.capitalized }.joined(separator: ", ") }
        func place(_ c: RoleClaim) -> String { "\(places.shown(c.path)):\(c.line)" }
        func named(_ s: String) -> String { SecretText.found(in: s) ? "(hidden)" : Text.safe(s, max: 60) }
        let numbered = { (s: String) in s.contains(where: \.isNumber) }
        /// "opus" and "claude-opus-5-6" agree; two versions do not.
        func same(_ a: String, _ b: String) -> Bool { a == b || !numbered(a) && b.contains(a) || !numbered(b) && a.contains(b) || b.hasPrefix(a + "-") || a.hasPrefix(b + "-") }
        for (role, all) in Dictionary(grouping: claims.filter { !$0.banned }, by: \.role).sorted(by: { $0.key < $1.key }) {
            // By the project's folder: two projects may share a name.
            let who = Dictionary(grouping: all, by: \.root).map { ($0.value[0].project, Set($0.value.flatMap(\.models)), $0.value[0]) }.sorted { ($0.0, $0.2.path) < ($1.0, $1.2.path) }
            let apart = who.indices.contains { i in who[(i + 1)...].contains { b in !who[i].1.contains { m in b.1.contains { same(m, $0) } } } }
            guard apart else { continue }
            var f = make(.conflict, .roles, who[0].2.path, who[0].2.line, role, who.map { "\(named($0.0)) says \(label($0.1))" }.joined(separator: "; ") + ". Is that intentional?")
            f.also = who.dropFirst().map { place($0.2) }; out.append(f)
        }
        for b in claims where b.banned { for m in b.models {
            // A ban on a version is not broken by a file that names only the family. A project can also contradict itself, in another file.
            let users = claims.filter { !$0.banned && $0.path != b.path && $0.models.contains { same(m, $0) && (numbered($0) || !numbered(m)) } }; guard !users.isEmpty else { continue }
            var f = make(.conflict, .roles, b.path, b.line, "\(label([m])) ruled out", "\(named(b.project)) rules it out, but \(Set(users.map { $0.root == b.root ? "another of its files" : named($0.project) }).sorted().joined(separator: ", ")) gives it work. Is that intentional?")
            f.also = Set(users.map(place)).sorted(); out.append(f)
        } }
        return out
    }
    /// The name in the skill's own first lines, or its folder's.
    private static func skillName(_ f: SetupFile) -> String {
        if f.text.hasPrefix("---"), let l = f.text.components(separatedBy: "\n---")[0].components(separatedBy: "\n").first(where: { $0.hasPrefix("name:") }) { let n = l.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")); if !n.isEmpty { return n } }
        return ((f.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
    }
    func copies(_ files: [SetupFile]) -> [SetupFinding] {
        // The skill this app installs is in two places on purpose.
        let whole = files.filter { [.rules, .agent, .skill, .command, .models].contains($0.role) && $0.text.count > ($0.role == .skill ? 20 : 200) && !($0.role == .skill && ["agent-history-accounts-and-macs", "check-mac-usage-space-and-keep-awake"].contains(Self.skillName($0))) }
        func one(_ g: SetupFinding.Group, _ same: [SetupFile], _ what: String, _ why: String) -> SetupFinding {
            let s = same.sorted { $0.path < $1.path }; var f = make(g, .copy, s[0].path, nil, what, why, file: s[0]); f.everywhere = s.contains { $0.project == nil }; f.also = s.dropFirst().map { places.shown($0.path) }; return f
        }
        let exact = Dictionary(grouping: whole, by: \.text).values.filter { $0.count > 1 }.map { one(.info, $0, "\($0.count) exact copies", "An edit to one leaves the \($0.count == 2 ? "other" : "others") behind.") }
        // The same skill twice with different words is worse than a copy: each tool follows its own.
        let apart = Dictionary(grouping: whole.filter { $0.role == .skill && $0.project == nil }, by: Self.skillName).filter { Set($0.value.map(\.text)).count > 1 }.map { one(.conflict, $0.value, "Skill \(Text.safe($0.key, max: 40))", "Copies with this name differ. Which one is right?") }
        return (exact + apart).sorted { $0.path < $1.path }
    }

    // MARK: What loads each time
    /// Bytes of rules files that could load in a folder. Claude Code reads its files in and above it with their imports, or AGENTS.md where there are none. Codex reads one file a folder from the top of the repository.
    func loaded(_ dir: String) -> Loaded {
        func size(_ p: String, _ met: inout Set<String>, project: String?) -> Int {
            ([p] + SetupFinder.imported(by: p, eyes, project: project)).reduce(0) { n, q in guard let f = eyes.text(q), met.insert(f.real).inserted else { return n }; return n + f.text.utf8.count }
        }
        let stop = root.map { ask.shared ? places.home : ($0 as NSString).deletingLastPathComponent } ?? places.home, shared = root == nil || ask.shared
        var up: [String] = [], d = dir; while d.hasPrefix(places.home + "/"), d != stop { up.append(d); d = (d as NSString).deletingLastPathComponent }
        var met: Set<String> = []; let top = up.firstIndex { eyes.there($0 + "/.git") != .no } ?? 0, project = up.isEmpty ? dir : up[top]
        var claude = up.reduce(0) { n, d in ["/CLAUDE.md", "/.claude/CLAUDE.md", "/CLAUDE.local.md"].reduce(n) { $0 + size(d + $1, &met, project: project) } }
        if claude == 0 { claude = up.reduce(0) { $0 + size($1 + "/AGENTS.md", &met, project: project) } }
        if shared { claude += size(places.home + "/.claude/CLAUDE.md", &met, project: nil) }
        let codex = up.prefix(top + 1).reduce(shared ? codexText(places.home + "/.codex") : 0) { $0 + codexText($1) }
        return Loaded(folder: places.shown(dir), claude: claude, codex: codex)
    }
    /// Codex reads one file in a folder: the override, or AGENTS.md where there is none or it is empty.
    func codexText(_ d: String) -> Int { for n in ["AGENTS.override.md", "AGENTS.md"] { if let f = eyes.text(d + "/" + n), !f.text.isEmpty { return f.text.utf8.count } }; return 0 }
    /// The name and description of each skill, which load even when the skill is not used.
    func described(_ dirs: [String]) -> Int {
        var size: [String: Int] = [:], seen: Set<String> = []      // by name: a second account's copy of a skill does not load twice
        func look(_ dir: String, _ deeper: Int) {
            for e in eyes.list(dir) ?? [] where !e.name.hasPrefix(".") && (e.folder || e.link) {
                let p = dir + "/" + e.name
                if eyes.there(p + "/SKILL.md") == .file { if let f = eyes.text(p + "/SKILL.md"), seen.insert(f.real).inserted, f.text.hasPrefix("---") { size[e.name] = max(size[e.name] ?? 0, f.text.components(separatedBy: "\n---")[0].utf8.count) } }
                else if e.name == "synced" || deeper > 0 { look(p, e.name == "synced" ? 2 : deeper - 1) }
            }
        }
        for d in dirs { look(places.home + d, 0) }; return size.values.reduce(0, +)
    }
}
