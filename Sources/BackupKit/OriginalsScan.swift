import Foundation
import HelperCore

/// One file for the readable folders. Only its name, size and time were looked at.
struct OriginalItem: Sendable {
    enum Form: Sendable { case lines, document, picture, database }         // lines: one JSON object each, only ever added to
    let tool: String, path: String, url: URL, form: Form, kind: HistoryKind, stamp: Stamp        // path: `<tool>/<as in the tool's own folder>`
    /// A database can change in the file beside it alone.
    let beside: Stamp?
    var size: Int64 { stamp.size + (beside?.size ?? 0) }
    var mark: String { "\(stamp.size) \(stamp.inode) \(stamp.modified.timeIntervalSince1970) \(stamp.changed.timeIntervalSince1970) \(beside.map { "\($0.size) \($0.modified.timeIntervalSince1970)" } ?? "")" }
}

/// Where every known tool keeps its chats and what goes with them. Only the folders named here are opened, links are not followed, and files for signing in never count.
struct OriginalsScan {
    private(set) var items: [OriginalItem] = [], tools: [OriginalsTool] = []
    private let level: HistoryLevel, plan: HistoryPlan
    static let pictures: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff", "mp4", "mov", "webm", "pdf"]
    static let databases: Set = ["db", "db3", "sqlite", "sqlite3", "vscdb"]
    /// Settings that can hold keys, by name, wherever they are.
    private static let settings: Set = ["settings.json", "settings.local.json", ".mcp.json", "mcp_config.json", ".claude.json", "config.toml", "config.json", "oauth_creds.json", "google_accounts.json", "auth.json", "credentials"]
    private static let caches: Set = ["cache", "caches", "code cache", "gpucache", "node_modules", ".sync", "log", "logs", "bin"]
    /// Below `projects`: every chat and sub-agent, what their tools returned as text, what a workflow noted, and the list that says which folder a project is.
    private static func coreClaude(_ p: [String]) -> Bool {
        guard let n = p.last, p.count > 1 else { return false }; let e = (n as NSString).pathExtension.lowercased()
        return e == "jsonl" || n.contains(".jsonl.superseded-") || p.count == 2 && n == "sessions-index.json" || p.contains("subagents") && (e == "json" || n.hasSuffix(".jsonl.record")) || p.count > 3 && p[2] == "workflows" && e == "json" || p.contains("tool-results") && ["txt", "json", "html", "md", "csv", "log"].contains(e)
    }
    /// Below `brain`: the transcript of a chat and the text its tools returned.
    private static func coreBrain(_ p: [String]) -> Bool { p.count > 2 && !isChunk(p) && p[1] == ".system_generated" && ["jsonl", "txt", "json"].contains(((p.last ?? "") as NSString).pathExtension.lowercased()) }
    /// Pieces that together are the transcript beside them once more.
    private static func isChunk(_ p: [String]) -> Bool { p.count > 3 && p[1] == ".system_generated" && p[2] == "logs" && p[3] == "chunks" }
    static func isPrivate(_ name: String) -> Bool { let n = name.lowercased(); return CopyScan.isPrivate(n) || settings.contains(n) || n.hasPrefix("credentials") || n.hasPrefix("oauth") }

    init(home: URL, claude more: [String], plan: HistoryPlan) {
        self.plan = plan; level = plan.level; let isAll = plan.level == .all, fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).sorted()
        func others(_ prefix: String, _ inside: [String]) -> [URL] { names.filter { $0.hasPrefix(prefix) }.map { home.appending(path: $0) }.filter { u in inside.contains { !absent(u.appending(path: $0)) } } }
        // The usual homes, each further one under its own name.
        var claude = ([home.appending(path: ".claude")] + others(".claude-", ["projects"])).map { ($0, String($0.lastPathComponent.dropFirst())) }
        for p in more { let u = URL(fileURLWithPath: p.hasPrefix("~/") ? home.path + p.dropFirst(1) : p).standardizedFileURL; if !claude.contains(where: { $0.0.path == u.path }) { claude.append((u, "claude-" + Text.shortHash(u.path))) } }
        for (r, id) in claude { tool(id, id == "claude" ? "Claude Code" : "Claude Code (\(Text.safe(id, max: 40)))", at: r) { s in
            s.walk(r, "projects", .chats, keeps: isAll ? nil : Self.coreClaude) { p in p.contains("subagents") || p.last?.hasPrefix("agent-") == true ? .subagents : p.count > 2 && p[1] == "memory" ? .memories : .chats }
            s.whole(r, ["agent-memory"], .memories); s.whole(r, ["file-history"], .fileHistory); s.whole(r, ["plans"], .plans); s.whole(r, ["image-cache"], .pictures); s.whole(r, ["paste-cache", "uploads", "tasks", "todos", "history.jsonl"], .chats) } }
        // Beside its chats a session of Cowork has the person's own files. Those stay where they are, at every level.
        let desktop = home.appending(path: CoworkPlace.app); if plan.cowork { tool("claude-cowork", "Claude Cowork", at: desktop.appending(path: CoworkPlace.folder)) { s in
            s.walk(desktop, CoworkPlace.folder, .chats, into: { CoworkPlace.allows($0, directory: true) }, keeps: { p in p.last.map(CoworkPlace.isAudit) != true && CoworkPlace.inside(p).map { isAll || Self.coreClaude($0.parts) } == true }) { p in p.contains("subagents") || p.last?.hasPrefix("agent-") == true ? .subagents : CoworkPlace.inside(p).map { $0.parts.count > 2 && $0.parts[1] == "memory" } == true ? .memories : .chats } } }
        for r in [home.appending(path: ".codex")] + others(".codex-", ["sessions", "archived_sessions"]) { let id = String(r.lastPathComponent.dropFirst()); tool(id, id == "codex" ? "Codex" : "Codex (\(Text.safe(id, max: 40)))", at: r) { s in
            s.walk(r, "sessions", .chats); s.walk(r, "archived_sessions", .archived); s.whole(r, ["generated_images"], .pictures); s.whole(r, ["memories", "memories_v2"], .memories); s.walk(r, "session_index.jsonl", .chats); s.whole(r, ["history.jsonl", "thread_history_1.sqlite"], .chats) } }
        let gravity = Source.variants.map { ($0, home.appending(path: ".gemini/" + $0)) } + Source.further.map { ($0.name, home.appending(path: $0.path)) }.filter { !absent($0.1.appending(path: "brain")) }
        for (n, r) in gravity { tool(n, ["antigravity": "Antigravity", "antigravity-cli": "Antigravity CLI", "antigravity-ide": "Antigravity IDE"][n] ?? "Antigravity (\(n))", at: r) { s in
            s.walk(r, "brain", .chats, keeps: isAll ? { !Self.isChunk($0) } : Self.coreBrain) { p in plan.narrows && p.count == 2 && CopyScan.isPlan(r.appending(path: "brain/" + p.joined(separator: "/"))) ? .plans : .chats }; s.whole(r, ["conversations", "implicit", "conversation_summaries.db"], .chats); s.whole(r, ["knowledge"], .memories); s.whole(r, ["html_artifacts"], .plans) } }
        let t3 = home.appending(path: ".t3"); tool("t3", "T3 Code", at: t3) { s in
            // The chats it holds with Antigravity lie in a folder of their own for each account. The rest is in its database, and in the folders of Claude Code and Codex.
            s.walk(t3, "userdata/providers/antigravity", .t3, into: { $0.count != 2 || $0[1].hasPrefix("antigravity") }, keeps: isAll ? { $0.count > 2 && ["brain", "conversations", "implicit"].contains($0[2]) && !Self.isChunk(Array($0.dropFirst(3))) } : { $0.count > 2 && $0[2] == "brain" && Self.coreBrain(Array($0.dropFirst(3))) })
            s.whole(t3, ["userdata/statev2.sqlite", "userdata/state.sqlite", "userdata/attachments"], .t3) }
        let cursor = home.appending(path: ".cursor"), app = home.appending(path: "Library/Application Support/Cursor"); tool("cursor", "Cursor and Grok Build", at: absent(cursor) ? app : cursor) { s in
            s.walk(cursor, "projects", .chats, into: { p in p.count != 2 || (isAll ? p[1] != "mcps" : p[1] == "agent-transcripts") })
            s.walk(app, "User/globalStorage/state.vscdb", .chats); s.whole(app, ["User/globalStorage/conversation-search.db"], .chats)
            s.walk(app, "User/workspaceStorage", .chats, only: { ["state.vscdb", "workspace.json"].contains($0) }) }
        let gemini = home.appending(path: ".gemini"); tool("gemini", "Gemini CLI", at: gemini.appending(path: "tmp")) { s in s.walk(gemini, "tmp", .chats, into: { $0.count != 2 || $0[1] == "chats" }, only: { $0.hasSuffix(".json") || $0.hasSuffix(".jsonl") || $0 == ".project_root" }) }
        let open = home.appending(path: ".local/share/opencode"); tool("opencode", "OpenCode", at: open) { s in for n in ((try? fm.contentsOfDirectory(atPath: open.path)) ?? []).sorted() where n.hasPrefix("opencode") && n.hasSuffix(".db") { s.walk(open, n, .chats) }; s.whole(open, ["storage", "snapshot"], .chats) }
        // Grok Bot keeps a folder for each of its agents, with what its tools returned as text. Grok Build still keeps its chats where it did when it was Cursor.
        let grok = home.appending(path: ".grok"); tool("grok-bot", "Grok Bot", at: grok.appending(path: "agent-host-daemon")) { s in
            s.walk(grok, "agent-host-daemon/cursor_agent_stores", .chats, keeps: isAll ? nil : { p in p.count > 5 && p[1] == "files" && p[2] == "grok-bot" && p[3] == "agents" && p.last?.lowercased().hasSuffix(".txt") == true }); s.whole(grok, ["agent-host-daemon/data.sqlite"], .chats) }
        if absent(cursor), absent(app), !absent(grok.appending(path: "build-desktop")) { tools.append(OriginalsTool(id: "grok-build", title: "Grok Build", state: "unsupported")) }
    }

    private mutating func tool(_ id: String, _ title: String, at root: URL, _ look: (inout OriginalsScan) -> Void) {
        guard !absent(root) else { tools.append(OriginalsTool(id: id, title: title, state: "none")); return }
        tools.append(OriginalsTool(id: id, title: title)); look(&self); if tools[tools.count - 1].found == 0 { tools[tools.count - 1].state = "none" }
    }
    private mutating func left(_ why: String) { tools[tools.count - 1].left[why, default: 0] += 1 }
    /// Only at the level all.
    private mutating func whole(_ r: URL, _ subs: [String], _ kind: HistoryKind) { if level == .all { for s in subs { walk(r, s, kind) } } }
    private func provider() -> Provider? { let id = tools[tools.count - 1].id; return id.hasPrefix("claude") ? .claude : id.hasPrefix("codex") ? .codex : id.hasPrefix("antigravity") ? .antigravity : nil }

    private func isChosen(_ k: HistoryKind, _ sub: String, _ form: OriginalItem.Form) -> Bool {
        guard plan.narrows else { return true }
        // T3 Code keeps the chats of every provider in one database. It is saved whole or not at all.
        if tools[tools.count - 1].id == "t3" { let who = sub.hasPrefix("userdata/providers/antigravity") ? [Provider.antigravity] : Provider.allCases; return who.allSatisfy { p in plan.keeps(p, .t3) && (k != .pictures || plan.keeps(p, .pictures)) } }
        guard let p = provider() else { return plan.others.contains(k) }
        // Which chat of Codex is a sub-agent's is only known from the file itself: see `codex`.
        return plan.keeps(p, k) || p == .codex && k == .chats && form != .database && plan.keeps(p, .subagents)
    }
    /// Asked of the file, as for the ordinary copies, and only where the answer matters. A sub-agent's chat that was archived needs both. Nil: it could not be read.
    private func codex(_ u: URL, _ k: HistoryKind, _ form: OriginalItem.Form, _ stamp: Stamp) -> Bool? {
        let own = plan.keeps(.codex, k), child = plan.keeps(.codex, .subagents); if form == .database { return own && child && plan.keeps(.codex, .archived) }
        if own == child || k == .archived && !own { return own }; guard u.lastPathComponent.hasPrefix("rollout-") else { return own }
        guard let f = try? CopyWriter.peek(CopyItem(provider: .codex, kind: k, form: .chat, url: u, name: u.lastPathComponent, stamp: stamp)) else { return nil }
        return f.isChild || f.parent != nil && f.parent != f.chat ? child : own
    }

    /// Everything below one folder, or that one file. `into`: which folders are followed, by the parts of their path below `sub`.
    private mutating func walk(_ root: URL, _ sub: String, _ kind: HistoryKind, into: (([String]) -> Bool)? = nil, only: ((String) -> Bool)? = nil, keeps: (([String]) -> Bool)? = nil, _ told: (([String]) -> HistoryKind)? = nil) {
        let first = root.appending(path: sub); if absent(first) { return }
        // The folder itself may lead to another drive, because the owner can move it.
        let top = first.resolvingSymlinksInPath(); if [first, top].contains(where: { $0.pathComponents.contains(where: CopyScan.isPrivatePlace) }) { left("private"); return }
        func file(_ s: inout OriginalsScan, _ path: String, _ part: [String]) {
            let name = part.last ?? (sub as NSString).lastPathComponent; if name.hasPrefix("._") || name == ".DS_Store" || ["-wal", "-shm", "-journal", ".lock", ".sock", ".pid"].contains(where: name.hasSuffix) || only?(name) == false || !part.isEmpty && keeps?(part) == false { return }
            if Self.isPrivate(name) { s.left("private"); return }
            let e = (name as NSString).pathExtension.lowercased(), form: OriginalItem.Form = Self.databases.contains(e) ? .database : name.hasSuffix(".jsonl") ? .lines : Self.pictures.contains(e) ? .picture : .document
            var k = told?(part) ?? kind; if form == .picture, k != .fileHistory { k = .pictures }
            if s.level == .core, form == .picture { return }
            // What to keep, chosen after the level, holds here too.
            let u = URL(fileURLWithPath: path); guard s.isChosen(k, sub, form) else { return }; guard let stamp = try? Stamp(u) else { s.left("unreadable"); return }
            if s.plan.narrows, s.provider() == .codex, [.chats, .archived].contains(k) { switch s.codex(u, k, form, stamp) { case true?: break; case false?: return; case nil: s.left("unreadable"); return } }
            let i = OriginalItem(tool: s.tools[s.tools.count - 1].id, path: ([s.tools[s.tools.count - 1].id, sub] + part).joined(separator: "/"), url: u, form: form, kind: k, stamp: stamp, beside: form == .database ? try? Stamp(URL(fileURLWithPath: path + "-wal")) : nil)
            s.items.append(i); s.tools[s.tools.count - 1].found += 1; s.tools[s.tools.count - 1].bytes += i.size
        }
        func folder(_ s: inout OriginalsScan, _ dir: String, _ part: [String]) {
            guard let list = try? FileManager.default.contentsOfDirectory(atPath: dir) else { s.left("unreadable"); return }
            for n in list.sorted() {
                let path = dir + "/" + n, now = part + [n]; var info = stat(); guard component(n), lstat(path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: if CopyScan.isPrivatePlace(n) { s.left("private") } else if part.count < 40, !Self.caches.contains(n.lowercased()) || part.isEmpty && sub == "projects" || n == "logs" && part.last == ".system_generated", into?(now) != false { folder(&s, path, now) }
                case S_IFREG: file(&s, path, now)
                case S_IFLNK: s.left("link")
                default: break } }
        }
        var info = stat(); guard lstat(top.path, &info) == 0 else { left("unreadable"); return }
        if info.st_mode & S_IFMT == S_IFREG { file(&self, top.path, []) } else { folder(&self, top.path, []) }
    }
}
