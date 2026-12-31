import Foundation
import HelperCore

/// One file that may be copied. Nothing in it has been read yet.
struct CopyItem: Sendable {
    enum Form: Sendable, Equatable { case chat, document, settings, picture
        /// Pictures and plans that a tool keeps only inside its chats.
        case inside
        /// One chat of T3 Code, by its ID there. `url` is the database it is read from.
        case thread(String) }
    let provider: Provider, kind: HistoryKind, form: Form, url: URL, name: String, stamp: Stamp
    var chat: String?, parent: String?, project: String?
    /// home: set for a second settings folder. source: one file of a chat that can have several.
    var home = "", source: String?, title: String?
    /// What it is remembered by here. The same chat file can also be looked through for pictures, and one database holds many chats.
    var path: String { form == .inside ? url.path + "#" + kind.rawValue : kind == .t3 ? url.path + "#" + name : url.path }
}

/// Where each tool keeps what. Only the folders below are opened, and links inside them are not followed.
struct CopyScan {
    var items: [CopyItem] = [], skipped: [String: Int] = [:], unread: [Provider: Int] = [:]
    var blank: [CopyItem] = []              // chats that are there and have nothing in them
    /// T3 Code's database was there and could not be read. covered: chats of its first one that are all in the second one as well.
    var isT3Blind = false, covered = Set<String>(), troubles: [CopyProblem] = []
    /// The folders that were there and could be listed. What came from any other folder may still exist.
    private(set) var listed = Set<String>()
    private var seen = Set<String>(), home = ""        // home: names a second settings folder, so two files with one name stay apart

    /// Files nobody should ever open, whatever folder they are in.
    static func isPrivate(_ name: String) -> Bool {
        let n = name.lowercased()
        return PrivateNames.has(n) || n.contains("token") || ["auth.json", ".netrc", ".npmrc", ".pypirc", "credentials.json", "secrets"].contains(n) || [".env", ".credentials", "id_rsa", "id_ed25519", "id_ecdsa"].contains(where: n.hasPrefix) || [".pem", ".key", ".p12", ".pfx", ".keychain", ".keychain-db", ".mobileprovision"].contains(where: n.hasSuffix)
    }
    static func isPrivatePlace(_ name: String) -> Bool { let n = name.lowercased(); return n == "secrets" || n == "auth.json" || n.hasPrefix(".credentials") }
    private static func isPrivateDocument(_ name: String) -> Bool { let n = name.lowercased(); return isPrivate(n) || ["secret", "credential", "password"].contains(where: n.contains) }
    static func isShot(_ name: String) -> Bool { let n = name.lowercased().filter { $0.isLetter || $0.isNumber }; return ["screenshot", "screenshoot", "screengrab", "screenrecording", "recording", "browsershot"].contains(where: n.contains) }
    private static let live: Set<String> = ["sqlite", "sqlite3", "db", "sqlite-wal", "sqlite-shm", "db-wal", "db-shm", "db-journal", "pb", "ldb"]

    init(home: URL, claude more: [String], plan: HistoryPlan) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? { for p in Provider.allCases { unread[p, default: 0] += 1 }; return [] }()).sorted()
        func others(_ prefix: String, with sub: String...) -> [URL] { names.filter { $0.hasPrefix(prefix) }.map { home.appending(path: $0) }.filter { u in sub.contains { !absent(u.appending(path: $0)) } } }
        let extra = more.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        for r in [home.appending(path: ".claude")] + others(".claude-", with: "projects") + extra { claude(r, plan) }
        cowork(home.appending(path: CoworkPlace.path), plan)
        for r in [home.appending(path: ".codex")] + others(".codex-", with: "sessions", "archived_sessions") { codex(r, plan) }
        for n in Source.variants { antigravity(home.appending(path: ".gemini/" + n), n, plan) }
        for f in Source.further { antigravity(home.appending(path: f.path), f.name, plan) }
        if plan.keeps(.antigravity, .skills) { skills(home.appending(path: ".gemini/config/skills"), .antigravity) }
        if let p = [Provider.codex, .antigravity].first(where: { plan.keeps($0, .skills) }) { skills(home.appending(path: ".agents/skills"), p) }       // both read it, one copy is enough
        if Provider.allCases.contains(where: { plan.keeps($0, .t3) }) { t3(home, plan) }
    }

    // MARK: Each tool
    private mutating func claude(_ r: URL, _ plan: HistoryPlan) {
        home = r.lastPathComponent == ".claude" ? "" : Self.label(r); defer { home = "" }
        let p = Provider.claude; func on(_ k: HistoryKind) -> Bool { plan.keeps(p, k) }
        if on(.chats) || on(.subagents) || on(.memories) || on(.pictures) {
            each(in: r.appending(path: "projects"), p) { s, url, path, part in
                let project = part.first
                // An earlier version of a chat that Claude Code set aside is a chat too, under the name it was given.
                if path.hasSuffix(".jsonl") || part.last!.contains(".jsonl.superseded-") {
                    let child = part.contains("subagents") || part.last?.hasPrefix("agent-") == true, parent = part.firstIndex(of: "subagents").flatMap { $0 > 0 ? part[$0 - 1] : nil }, id = part.last!.replacingOccurrences(of: ".jsonl", with: "")
                    guard part.count == 2 || child else { return }
                    s.chat(p, plan, url, path, id, child: child, parent: parent, project: project)
                } else if on(.memories), part.count > 2, part[1] == "memory" { s.document(p, .memories, url, "projects/" + path, project: project) }
                else if on(.pictures), part.count > 3, part[2] == "images" { s.picture(p, url, path, chat: part[1]) }
            } into: { part in part.count < 2 || part.contains("subagents") || part[1] == "memory" || part.count == 2 || part.count == 3 && ["subagents", "images"].contains(part[2]) }
        }
        if on(.memories) { each(in: r.appending(path: "agent-memory"), p) { s, u, path, _ in s.document(p, .memories, u, "agent-memory/" + path) } }
        if on(.fileHistory) { each(in: r.appending(path: "file-history"), p) { s, u, path, part in s.add(p, .fileHistory, .document, u, "file-history/" + path, chat: part.first) } }
        if on(.plans) { each(in: r.appending(path: "plans"), p) { s, u, path, _ in s.document(p, .plans, u, "plans/" + path) } }
        if on(.pictures) { each(in: r.appending(path: "image-cache"), p) { s, u, path, part in s.picture(p, u, "image-cache/" + path, chat: part.first) } }
        if on(.settings) { settings(r, p, ["settings.json", "CLAUDE.md"]) }
        if on(.skills) { skills(r.appending(path: "skills"), p) }
    }
    private mutating func chat(_ p: Provider, _ plan: HistoryPlan, _ url: URL, _ name: String, _ id: String, child: Bool, parent: String?, project: String?) {
        let k = child ? HistoryKind.subagents : .chats; if plan.keeps(p, k) { add(p, k, .chat, url, name, chat: id, parent: parent, project: project) }
        if !child, plan.keeps(p, .pictures) { add(p, .pictures, .inside, url, name, chat: id, project: project) }
    }
    /// The Claude app gives each session of Cowork a home of its own. Its chats are like those of Claude Code. The folder in their path is one inside a virtual Mac, so the project is what the chat itself says, as everywhere else.
    private mutating func cowork(_ r: URL, _ plan: HistoryPlan) {
        home = "cowork/"; defer { home = "" }; let p = Provider.claude
        guard plan.cowork, [HistoryKind.chats, .subagents, .pictures].contains(where: { plan.keeps(p, $0) }) else { return }
        each(in: r, p, as: "projects", hidden: ".claude") { s, url, _, all in
            guard let (session, part) = CoworkPlace.inside(all), let last = part.last, last.hasSuffix(".jsonl"), !CoworkPlace.isAudit(last) else { return }
            let under = part.firstIndex(of: "subagents"), child = under != nil || last.hasPrefix("agent-"); guard part.count == 2 || child else { return }
            s.chat(p, plan, url, ([session] + part).joined(separator: "/"), String(last.dropLast(6)), child: child, parent: under.flatMap { $0 > 0 ? part[$0 - 1] : nil }, project: nil)
        } into: { part in CoworkPlace.allows(part, directory: true) && CoworkPlace.inside(part).map { $0.parts.count < 3 || $0.parts[2] == "subagents" } != false }
    }
    private mutating func codex(_ r: URL, _ plan: HistoryPlan) {
        home = r.lastPathComponent == ".codex" ? "" : Self.label(r); defer { home = "" }
        let p = Provider.codex; func on(_ k: HistoryKind) -> Bool { plan.keeps(p, k) }
        // Archived sub-agent chats need both choices. Which chats are sub-agents is only known from their first line.
        for (folder, k) in [("sessions", HistoryKind.chats), ("archived_sessions", .archived)] where on(k) || k == .chats && (on(.subagents) || on(.pictures) || on(.plans)) {
            each(in: r.appending(path: folder), p) { s, u, path, _ in
                guard path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst") else { return }
                let id = Self.thread(path)
                if on(k) || on(.subagents) { s.add(p, k, .chat, u, folder + "/" + path, chat: id.chat, source: id.source) }
                for x in [HistoryKind.pictures, .plans] where on(x) && k == .chats { s.add(p, x, .inside, u, folder + "/" + path, chat: id.chat) }
            }
        }
        if on(.pictures) { each(in: r.appending(path: "generated_images"), p) { s, u, path, part in s.picture(p, u, "generated_images/" + path, chat: part.count > 1 ? part[0] : nil) } }
        if on(.memories) { for f in ["memories_v2", "memories"] { each(in: r.appending(path: f), p) { s, u, path, _ in s.document(p, .memories, u, f + "/" + path) } } }
        if on(.settings) { settings(r, p, ["config.toml", "AGENTS.md"]) }
        if on(.skills) { skills(r.appending(path: "skills"), p) }
    }
    private mutating func antigravity(_ r: URL, _ name: String, _ plan: HistoryPlan) {
        home = name == "antigravity" ? "" : name + "/"; defer { home = "" }
        let p = Provider.antigravity; func on(_ k: HistoryKind) -> Bool { plan.keeps(p, k) }
        if on(.chats) || on(.subagents) || on(.plans) || on(.pictures) {
            each(in: r.appending(path: "brain"), p) { s, u, path, part in
                guard let id = part.first, part.count > 1 else { return }
                if part.suffix(3) == [".system_generated", "logs", "transcript.jsonl"], part.count == 4 { if on(.chats) || on(.subagents) { s.add(p, .chats, .chat, u, path, chat: id) } }
                else if part.count == 2 {
                    if on(.plans), Self.isPlan(u) { s.document(p, .plans, u, path, chat: id) } else if on(.pictures) { s.picture(p, u, path, chat: id) }
                }
            } into: { part in part.count < 2 || part[1] == ".system_generated" && (part.count == 2 || part[2] == "logs") }
        }
        if on(.memories) { each(in: r.appending(path: "knowledge"), p) { s, u, path, part in if part.count > 2, part[1] == "artifacts" { s.document(p, .memories, u, "knowledge/" + path) } } }
        if on(.settings), name == "antigravity-cli" { settings(r, p, ["settings.json"]) }
        // Its older store is a database per chat, often open. It is counted, never copied.
        if on(.chats) { each(in: r.appending(path: "conversations"), p) { s, _, _, _ in s.skipped["opaque", default: 0] += 1 } }
    }
    /// The conversation's own plan, by its name or by the label beside it.
    static func isPlan(_ u: URL) -> Bool {
        guard u.pathExtension == "md" else { return false }; if ["implementation_plan.md", "plan.md"].contains(u.lastPathComponent) { return true }
        guard let d = try? readFile(URL(fileURLWithPath: u.path + ".metadata.json"), limit: 65536), let o = try? JSONDepth.safeObject(with: d) as? [String: Any] else { return false }
        return (o["artifactType"] as? String)?.lowercased().contains("plan") == true
    }
    private static func label(_ r: URL) -> String { r.lastPathComponent + "-" + Text.shortHash(r.path) + "/" }
    static func stem(_ path: String) -> String {
        var s = (path as NSString).lastPathComponent; for e in [".zst", ".jsonl"] where s.hasSuffix(e) { s = String(s.dropLast(e.count)) }; return s
    }
    /// The chat a file belongs to, and that file among the others of the chat. One that was turned back goes on in a file named CHAT_FILE.
    static func thread(_ path: String) -> (chat: String, source: String) {
        let s = stem(path); func id(_ x: some StringProtocol) -> String? { UUID(uuidString: String(x)).map { $0.uuidString.lowercased() } }
        guard let last = id(s.suffix(36)) else { return (s, s) }
        if s.dropLast(36).last == "_", let first = id(s.dropLast(37).suffix(36)) { return (first, first + "_" + last) }; return (last, last)
    }

    /// Whether the folder a copy came from was listed this time, so that a file that is not in it is really gone.
    /// What is kept inside chats has no file of its own, and several folders give skills and settings: nothing says for certain that those are gone.
    func canTell(_ c: Copy) -> Bool {
        // A newer provider's folders are not listed this way yet, so nothing can be called gone.
        guard Provider.first.contains(c.provider), unread[c.provider] == nil, ![.pictures, .plans, .settings, .skills, .t3].contains(c.kind) else { return false }
        var p = c.name.split(separator: "/").map(String.init); let folders: Set = ["agent-memory", "file-history", "sessions", "archived_sessions", "memories_v2", "memories", "knowledge"]; var home = ""
        func isHere(_ s: String) -> Bool { switch c.provider { case .claude: s.hasPrefix("-") || s == "projects" || folders.contains(s); case .codex: folders.contains(s); case .antigravity: !s.hasPrefix("antigravity-"); case .grok, .gemini, .opencode, .copilot, .muse: false } }
        if let f = p.first, !isHere(f) { home = f + "/"; p.removeFirst() }; guard let f = p.first else { return false }
        return listed.contains("\(c.provider.rawValue)/\(home)\(folders.contains(f) ? f : c.provider == .antigravity ? "brain" : "projects")")
    }

    // MARK: Adding
    private mutating func add(_ p: Provider, _ k: HistoryKind, _ f: CopyItem.Form, _ u: URL, _ name: String, chat: String? = nil, parent: String? = nil, project: String? = nil, source: String? = nil) {
        guard let stamp = try? Stamp(u) else { unread[p, default: 0] += 1; return }
        let i = CopyItem(provider: p, kind: k, form: f, url: u, name: home + name, stamp: stamp, chat: chat, parent: parent, project: project, home: home, source: source)
        if seen.insert(i.path).inserted { if stamp.size > 0 { items.append(i) } else if f == .chat { blank.append(i) } }
    }
    private mutating func document(_ p: Provider, _ k: HistoryKind, _ u: URL, _ name: String, chat: String? = nil, project: String? = nil) {
        guard ["md", "mdx", "txt"].contains(u.pathExtension.lowercased()) else { return }
        if Self.isPrivateDocument(u.lastPathComponent) { skipped["private", default: 0] += 1; return }
        add(p, k, .document, u, name, chat: chat, project: project)
    }
    private mutating func picture(_ p: Provider, _ u: URL, _ name: String, chat: String?) {
        guard ["png", "jpg", "jpeg", "gif", "webp", "heic", "mp4", "mov", "webm"].contains(u.pathExtension.lowercased()) else { return }
        if Self.isShot(name) || ["mp4", "mov", "webm"].contains(u.pathExtension.lowercased()) { skipped["shot", default: 0] += 1; return }
        add(p, .pictures, .picture, u, name, chat: chat)
    }
    private mutating func settings(_ r: URL, _ p: Provider, _ names: [String]) {
        let top = r.resolvingSymlinksInPath(); if [r, top].contains(where: { $0.pathComponents.contains(where: Self.isPrivatePlace) }) { return }
        for n in names { let u = top.appending(path: n); if !absent(u) { add(p, .settings, n.hasSuffix(".md") ? .document : .settings, u, "settings/" + r.lastPathComponent + "/" + n) } }
    }
    private mutating func skills(_ r: URL, _ p: Provider) {
        each(in: r, p) { s, u, path, part in if part.last == "SKILL.md" { s.document(p, .skills, u, "skills/" + path) } } into: { $0.count <= 3 }
    }

    /// Every ordinary file below a folder. A folder that is not there is no fault: the tool may never have been used.
    /// `as`: the name its listing is known by. `hidden`: a folder with a dot before its name that is followed all the same.
    private mutating func each(in root: URL, _ p: Provider, as name: String? = nil, hidden: String? = nil, _ visit: (inout CopyScan, URL, String, [String]) -> Void, into: ([String]) -> Bool = { _ in true }) {
        if absent(root) { return }
        // The folder itself may lead to another drive, because the owner can move it. Never into a place that holds logins.
        let top = root.resolvingSymlinksInPath(); if [root, top].contains(where: { $0.pathComponents.contains(where: Self.isPrivatePlace) }) { skipped["private", default: 0] += 1; return }
        func walk(_ s: inout CopyScan, _ dir: String, _ part: [String]) {
            guard let list = try? FileManager.default.contentsOfDirectory(atPath: dir) else { s.unread[p, default: 0] += 1; return }
            if part.isEmpty { s.listed.insert("\(p.rawValue)/\(s.home)\(name ?? root.lastPathComponent)") }
            for n in list.sorted() {
                let path = dir + "/" + n, now = part + [n]; var info = stat(); guard lstat(path, &info) == 0 else { if errno != ENOENT { s.unread[p, default: 0] += 1 }; continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if Self.isPrivatePlace(n) || n.hasPrefix(".") && n != ".system_generated" && n != hidden || part.count > 12 || !into(now) { continue }
                    walk(&s, path, now)
                } else if info.st_mode & S_IFMT == S_IFREG {
                    if n.hasPrefix("._") || n == ".DS_Store" { continue }
                    if Self.isPrivate(n) { s.skipped["private", default: 0] += 1; continue }
                    if Self.live.contains((n as NSString).pathExtension.lowercased()), root.lastPathComponent != "conversations" { continue }      // a database is never copied while a tool may have it open
                    visit(&s, URL(fileURLWithPath: path), now.joined(separator: "/"), now)
                }
            }
        }
        walk(&self, top.path, [])
    }
}
