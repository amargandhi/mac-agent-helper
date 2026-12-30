import Foundation
import HelperCore

/// Where the scan and the change log look. Tests use made-up folders.
struct SetupPlaces: Sendable {
    var home: String, apps: String, bins: [String], volumes = "/Volumes"
    static var real: SetupPlaces { let h = NSHomeDirectory(); return SetupPlaces(home: h, apps: "/Applications", bins: [h + "/.local/bin", "/opt/homebrew/bin", h + "/.npm-global/bin", "/usr/local/bin"]) }
    /// The folders people keep projects in. Documents, Desktop and Downloads are left out: macOS would stop and ask the owner.
    var work: [String] { ["Developer", "Projects", "Code", "code", "src", "dev"].map { home + "/" + $0 }.filter { Self.isRealFolder($0) }.reduce(into: []) { a, p in if !a.contains(where: { $0.lowercased() == p.lowercased() }) { a.append(p) } } }
    /// A label for a person, never a path to use. A part that looks like a key or an address is hidden.
    func shown(_ p: String) -> String {
        let t = p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
        return Text.safe(t.split(separator: "/", omittingEmptySubsequences: false).map { SecretText.found(in: String($0)) ? "(hidden)" : String($0) }.joined(separator: "/"), max: 400)
    }
    /// Not a link: one that leads to a protected folder must not be followed just to see what it is.
    private static func isRealFolder(_ p: String) -> Bool { Disk.info(p, follow: false).map { [S_IFDIR, S_IFLNK].contains($0.st_mode & S_IFMT) } ?? false }
    func full(_ p: String) -> String { p == "~" ? home : p.hasPrefix("~/") ? home + p.dropFirst(1) : p }
}

/// Plain file questions. Nothing here writes.
enum Disk {
    struct Entry { var name: String, folder: Bool, link: Bool }
    static func list(_ p: String) -> [Entry]? {
        guard let d = opendir(p) else { return nil }; defer { closedir(d) }
        var o: [Entry] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name == "." || name == ".." { continue }
            o.append(Entry(name: name, folder: e.pointee.d_type == DT_DIR, link: e.pointee.d_type == DT_LNK))
        }
        return o.sorted { $0.name < $1.name }
    }
    static func info(_ p: String, follow: Bool = true) -> stat? { var s = stat(); return (follow ? stat(p, &s) : lstat(p, &s)) == 0 ? s : nil }
    static func isFolder(_ p: String) -> Bool { info(p).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }
    static func isFile(_ p: String) -> Bool { info(p).map { $0.st_mode & S_IFMT == S_IFREG } ?? false }
    static func there(_ p: String) -> Bool { info(p) != nil }
    static func real(_ p: String) -> String? { guard let r = realpath(p, nil) else { return nil }; defer { free(r) }; return String(cString: r) }
    static func edited(_ s: stat) -> Date { Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec)) }
}

struct SetupFile: Sendable {
    enum Role: String, Sendable { case rules, models, agent, skill, skillPart, command, allowed, claudeSettings, codexSettings, automation }
    var path: String, role: Role
    var project: String?                  // nil: used by every project
    var root: String?                     // the project's own folder. Two projects can have the same name
    var text = "", edited: Date
    var picked: [Picker.Found] = []       // for a settings file: only the values the scan may see. The rest is never kept
    var broken = false
    var lines: [String] { text.components(separatedBy: "\n") }
}

/// Finds and reads instruction files. A file is read only if its name is one of these, so logins, histories and chats are never opened.
struct SetupFinder {
    let places: SetupPlaces, eyes: SetupReader
    private(set) var files: [SetupFile] = []
    private(set) var left: [String: Int] = [:]                              // why something was left out, and how many
    private(set) var projectFolders: [String] = []                          // folders with a rules file
    private var seen: Set<String> = []
    static let maxDepth = 6, packageSize = 40
    static let ruleNames = ["AGENTS.md", "AGENTS.override.md", "CLAUDE.md", "CLAUDE.local.md", "GEMINI.md"]
    static let skipped: Set = ["node_modules", "build", "dist", "out", "DerivedData", "Pods", "vendor", "third_party", "venv", "scratch", "worktrees", "archive", "archives", "Library", "target", "__pycache__", "site-packages"]
    private static let claude: [String: Picker.Want] = ["model": .text, "advisorModel": .text, "effortLevel": .text, "modelSettings": .inside(["*": .inside(["effortLevel": .text])])]
    static let modelKeys: Set = ["model", "review_model", "default_subagent_model", "consolidation_model", "extract_model"], effortKeys: Set = ["model_reasoning_effort", "reasoning_effort", "plan_mode_reasoning_effort", "default_subagent_reasoning_effort"]
    /// The tables of Codex's settings that can hold a model. Server, environment and provider tables are passed over.
    static func holdsModels(_ t: [String]) -> Bool { t.isEmpty || t == ["agents"] || t == ["memories"] || t.count == 2 && t[0] == "profiles" }

    init(_ e: SetupReader) { eyes = e; places = e.places }

    private mutating func add(_ p: String, _ role: SetupFile.Role, _ project: String?, _ root: String? = nil, kinds: [String] = ["md"]) {
        guard eyes.going else { return }
        guard [.claudeSettings, .codexSettings, .automation].contains(role) else {
            guard let f = eyes.text(p, kinds: kinds), seen.insert(f.real).inserted else { return }
            files.append(SetupFile(path: p, role: role, project: project, root: root, text: f.text, edited: f.edited)); return
        }
        guard case .data(let d, let real, let edited) = eyes.bytes(p, kinds: kinds), seen.insert(real).inserted else { return }
        var f = SetupFile(path: p, role: role, project: project, root: root, edited: edited)
        do { f.picked = role == .claudeSettings ? try Picker.json(d, Self.claude) : try Picker.toml(d, Self.modelKeys.union(Self.effortKeys).union(role == .automation ? ["status"] : []), tables: Self.holdsModels) } catch { f.broken = true }
        files.append(f)
    }
    private mutating func markdown(in dir: String, _ role: SetupFile.Role, _ project: String?, _ root: String?, depth: Int = 3) {
        for e in eyes.list(dir) ?? [] where !e.name.hasPrefix(".") {
            let p = dir + "/" + e.name
            if e.name.hasSuffix(".md") { add(p, role, project, root) } else if e.folder, depth > 0 { markdown(in: p, role, project, root, depth: depth - 1) }
        }
    }
    /// The skills in a folder, by looking for each SKILL.md. Nothing is read yet, so a large collection can be left out by its count.
    private mutating func skillFolders(in dir: String) -> [String] {
        var o: [String] = []
        for e in eyes.list(dir) ?? [] where !e.name.hasPrefix(".") && (e.folder || e.link) {
            let p = dir + "/" + e.name
            if eyes.there(p + "/SKILL.md") == .file { o.append(p) } else if e.name == "synced" { left["skills kept up to date by the maker", default: 0] += eyes.list(p)?.count ?? 0 }
        }
        return o
    }
    private mutating func skills(_ folders: [String], _ project: String?, _ root: String?) {
        for p in folders {
            add(p + "/SKILL.md", .skill, project, root)
            for x in eyes.list(p) ?? [] where x.folder && !x.name.hasPrefix(".") { markdown(in: p + "/" + x.name, .skillPart, project, root, depth: 1) }
        }
    }
    /// `.claude`, `.codex` or `.agents`, in the home folder or in a project. Its skills are found by the caller.
    private mutating func toolFolder(_ dir: String, _ project: String?, _ root: String?) {
        for n in ["agents", "commands", "prompts", "rules"] { markdown(in: dir + "/" + n, n == "agents" ? .agent : n == "rules" ? .rules : .command, project, root) }
        if dir.hasSuffix(".claude") {
            if project != nil { add(dir + "/CLAUDE.md", .rules, project, root) }
            for n in ["settings.json", "settings.local.json"] { add(dir + "/" + n, .claudeSettings, project, root, kinds: ["json"]) }
        }
        if dir.hasSuffix(".codex") {
            for e in eyes.list(dir) ?? [] where e.name == "config.toml" || e.name.hasSuffix(".config.toml") { add(dir + "/" + e.name, .codexSettings, project, root, kinds: ["toml"]) }
            for e in eyes.list(dir + "/agents") ?? [] where e.name.hasSuffix(".toml") { add(dir + "/agents/" + e.name, .codexSettings, project, root, kinds: ["toml"]) }
            for e in eyes.list(dir + "/rules") ?? [] where e.name.hasSuffix(".rules") { add(dir + "/rules/" + e.name, .allowed, project, root, kinds: ["rules"]) }
        }
    }
    /// What every project uses.
    mutating func everywhere() {
        let c = places.home + "/.claude", x = places.home + "/.codex", g = places.home + "/.gemini"
        add(c + "/CLAUDE.md", .rules, nil)
        for i in Self.imported(by: c + "/CLAUDE.md", eyes) { add(i, .rules, nil) }
        add(x + "/AGENTS.md", .rules, nil); add(x + "/AGENTS.override.md", .rules, nil); add(g + "/GEMINI.md", .rules, nil)
        for d in [c, x, places.home + "/.agents"] { toolFolder(d, nil, nil); let s = skillFolders(in: d + "/skills"); skills(s, nil, nil) }
        for d in ["/config/skills", "/antigravity-cli/skills", "/skills"] { let s = skillFolders(in: g + d); skills(s, nil, nil) }
        for e in eyes.list(c + "/scheduled-tasks") ?? [] where e.folder { add(c + "/scheduled-tasks/" + e.name + "/SKILL.md", .command, nil) }
        for e in eyes.list(x + "/automations") ?? [] where e.folder { add(x + "/automations/" + e.name + "/automation.toml", .automation, nil, kinds: ["toml"]) }
    }

    // MARK: Imports
    /// `@path` as Claude Code reads it: relative to the file it stands in, never inside code, and a space in the path has a backslash before it.
    static func imports(_ text: String, from file: String, _ places: SetupPlaces) -> [String] {
        var o: [String] = [], fenced = false
        for raw in text.components(separatedBy: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces); if l.hasPrefix("```") || l.hasPrefix("~~~") { fenced.toggle(); continue }; if fenced || !l.contains("@") { continue }
            let plain = l.components(separatedBy: "`").enumerated().map { $0.offset % 2 == 0 ? $0.element : " " }.joined().replacingOccurrences(of: "\\ ", with: "\u{1}")
            for w in plain.split(separator: " ") where w.hasPrefix("@") && w.hasSuffix(".md") {
                let p = w.dropFirst().replacingOccurrences(of: "\u{1}", with: " "); o.append(p.hasPrefix("~") || p.hasPrefix("/") ? places.full(p) : (file as NSString).deletingLastPathComponent + "/" + p)
            }
        }
        return o
    }
    /// Every file a Claude rules file brings in, four steps deep at most. `project`: files outside it need the owner's approval in Claude Code, so they are left out.
    static func imported(by file: String, _ eyes: SetupReader, project: String? = nil) -> [String] {
        var o: [String] = [], met: Set<String> = [], now = [file]; let own = project.map { eyes.allowed($0).real ?? $0 }
        for hop in 0...4 {
            var next: [String] = []
            for p in now {
                if let own, hop > 0, eyes.allowed(p).real?.hasPrefix(own + "/") != true { continue }
                guard let f = eyes.text(p), met.insert(f.real).inserted else { continue }
                if hop > 0 { o.append(p) }; if hop < 4 { next += imports(f.text, from: f.real, eyes.places) }
            }
            now = next
        }
        return o
    }

    // MARK: Projects
    mutating func projects(in root: String, named: Bool = false) {
        var found: [(String, SetupFile.Role, String)] = [], tools: [(String, String)] = [], folders: [String] = [], worktrees = 0, copies = 0
        /// The project's own folder.
        func project(_ dir: String) -> String { named || dir == root ? root : root + "/" + dir.dropFirst(root.count + 1).split(separator: "/")[0] }
        func walk(_ dir: String, _ depth: Int) {
            guard let list = eyes.list(dir) else { return }
            if dir != root, list.contains(where: { $0.name == ".git" && !$0.folder }) { worktrees += 1; return }      // a second checkout of a project that is read already
            let who = project(dir)
            for e in list {
                let p = dir + "/" + e.name
                if Self.ruleNames.contains(e.name) { found.append((p, .rules, who)); if folders.last != dir { folders.append(dir) }; continue }
                if e.name == "models.md" { found.append((p, .models, who)); continue }
                guard e.folder else { continue }
                if [".claude", ".codex", ".agents"].contains(e.name) { tools.append((p, who)); continue }
                if e.name.hasPrefix(".") || Self.skipped.contains(e.name) || depth >= Self.maxDepth { continue }
                if ["backup", "previous", "archived"].contains(where: e.name.lowercased().contains) { copies += 1; continue }
                if e.name == "skills" { tools.append((p, who)) }
                walk(p, depth + 1)
            }
        }
        walk(root, 0)
        func name(_ who: String) -> String { (who as NSString).lastPathComponent.trimmingCharacters(in: .whitespaces) }
        for (p, r, who) in found.sorted(by: { ($0.2, $0.0) < ($1.2, $1.0) }) { add(p, r, name(who), who) }
        var kept: [String: [String]] = [:]
        for (p, who) in tools { kept[who, default: []] += skillFolders(in: p.hasSuffix("/skills") ? p : p + "/skills"); if !p.hasSuffix("/skills") { toolFolder(p, name(who), who) } }
        for (who, all) in kept.sorted(by: { $0.key < $1.key }) {
            // A folder that is itself a collection of skills by somebody else would bury the owner's own files. Its rules are still read.
            if all.count > Self.packageSize, !named { left["large collection of skills (\(Say.short(places.shown(who), 60)), which can be scanned by name)", default: 0] += 1 } else { skills(all, name(who), who) }
        }
        projectFolders += folders
        if worktrees > 0 { left["second checkouts of a project", default: 0] += worktrees }; if copies > 0 { left["backups and earlier versions", default: 0] += copies }
    }
    /// Rules that load in a folder also come from the folders above it. Asked for only with the shared files.
    mutating func above(_ folder: String) {
        var d = (folder as NSString).deletingLastPathComponent
        while d.hasPrefix(places.home + "/") { for n in Self.ruleNames { add(d + "/" + n, .rules, (d as NSString).lastPathComponent, d) }; d = (d as NSString).deletingLastPathComponent }
    }
}
